import Foundation
import FrameGaugeCore

final class PowerDaemon: NSObject, NSXPCListenerDelegate, PowerMetricsXPC, @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var partial = Data()
    private var readings: [PowerMetricReading] = []
    private var lastError: String?
    private var connection: NSXPCConnection?
    private let listener = NSXPCListener(machServiceName: "com.iven.framegauge.powermetrics")
    override init() { super.init(); listener.delegate = self }
    func run() { listener.resume(); RunLoop.main.run() }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.setCodeSigningRequirement("identifier \"com.iven.framegauge\" and anchor apple generic and certificate leaf[subject.OU] = \"HP5WBFL9G3\"")
        newConnection.exportedInterface = NSXPCInterface(with: PowerMetricsXPC.self)
        newConnection.exportedObject = self
        newConnection.invalidationHandler = { [weak self] in self?.stopProcess() }
        lock.lock(); connection = newConnection; lock.unlock()
        newConnection.resume()
        return true
    }
    func start(_ reply: @escaping (Bool, String?) -> Void) {
        lock.lock()
        if process != nil { lock.unlock(); reply(true, nil); return }
        lock.unlock()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/powermetrics")
        task.arguments = ["-f", "plist", "-i", "2000", "-s", "cpu_power,gpu_power,thermal,battery", "-b", "1"]
        let pipe = Pipe(); task.standardOutput = pipe; task.standardError = Pipe()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.consume(data)
        }
        task.terminationHandler = { [weak self] process in
            self?.lock.lock(); self?.lastError = "powermetrics exited (\(process.terminationStatus))"; self?.process = nil; self?.lock.unlock()
        }
        do {
            try task.run()
            lock.lock(); process = task; lastError = nil; lock.unlock()
            reply(true, nil)
        } catch { reply(false, error.localizedDescription) }
    }
    private func consume(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        partial.append(data)
        while let split = partial.firstIndex(of: 0) {
            let record = Data(partial[..<split]); partial.removeSubrange(...split)
            readings.append(contentsOf: PowerMetricsParser.parse(record))
        }
        if partial.count > 2_000_000 { partial.removeAll(); lastError = "powermetrics record too large" }
        if readings.count > 1000 { readings.removeFirst(readings.count - 1000) }
    }
    func drain(_ reply: @escaping (Data, String?) -> Void) {
        lock.lock(); let values = readings; readings = []; let issue = lastError; lock.unlock()
        reply((try? JSONEncoder().encode(values)) ?? Data("[]".utf8), issue)
    }
    func stop(_ reply: @escaping () -> Void) { stopProcess(); reply() }
    private func stopProcess() {
        lock.lock(); let task = process; process = nil; readings = []; partial = Data(); lock.unlock()
        if task?.isRunning == true { task?.terminate() }
    }
}

PowerDaemon().run()
