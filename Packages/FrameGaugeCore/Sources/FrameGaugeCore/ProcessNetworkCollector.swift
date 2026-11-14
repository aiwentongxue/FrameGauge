import Foundation

public struct ProcessNetworkCounters: Sendable {
    public let received: UInt64
    public let sent: UInt64
    public init(received: UInt64, sent: UInt64) { self.received = received; self.sent = sent }
}

public enum NettopParser {
    public static func parse(_ text: String, pid: Int32) -> ProcessNetworkCounters? {
        let rows = text.split(whereSeparator: \.isNewline).map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        guard let header = rows.first,
              let received = header.firstIndex(of: "bytes_in"),
              let sent = header.firstIndex(of: "bytes_out") else { return nil }
        for row in rows.dropFirst() where row.count > max(received, sent) {
            guard row[0].hasSuffix(".\(pid)"),
                  let rx = UInt64(row[received]),
                  let tx = UInt64(row[sent]) else { continue }
            return ProcessNetworkCounters(received: rx, sent: tx)
        }
        return nil
    }
}

public final class ProcessNetworkCollector: @unchecked Sendable {
    private let target: ProcessIdentity
    private let lock = NSLock()
    private var process: Process?
    public init(target: ProcessIdentity) { self.target = target }
    public func poll() -> ProcessNetworkCounters? {
        guard ProcessCatalog.stillRunning(target) else { return nil }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        task.arguments = ["-P", "-t", "loopback", "-t", "external", "-t", "undefined",
                          "-L", "1", "-n", "-x", "-p", String(target.pid),
                          "-k", "time,interface,state,rx_dupe,rx_ooo,re-tx,rtt_avg,rcvsize,tx_win,tc_class,tc_mgt,cc_algo,P,C,R,W,arch"]
        task.environment = ["LC_ALL": "en_US.UTF-8", "NSUnbufferedIO": "YES"]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = Pipe()
        lock.lock(); process = task; lock.unlock()
        defer { lock.lock(); process = nil; lock.unlock() }
        do { try task.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return nil }
        guard ProcessCatalog.stillRunning(target) else { return nil }
        return NettopParser.parse(text, pid: target.pid)
    }
    public func stop() {
        lock.lock(); let task = process; lock.unlock()
        if task?.isRunning == true { task?.terminate() }
    }
}
