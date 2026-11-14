import Foundation

/// Metal HUD frame pairs are private in unified logging. An explicitly launched
/// target can write stderr to a regular file, safe when FrameGauge stops reading.
public final class HUDProcessLauncher: @unchecked Sendable, FrameDataProvider {
    public let sourceID = "Metal Performance HUD stderr"
    public let capabilities: Set<FrameCapability> = [.perFrameInterval, .perFrameGPUTime, .reliableFrameIdentity, .processAssociation]
    private let lock = NSLock()
    private let pollLock = NSLock()
    private var task: Process?
    private var reader: FileHandle?
    private var writer: FileHandle?
    private var logURL: URL?
    private var timer: DispatchSourceTimer?
    private var partial = Data()
    private var onBatch: (@Sendable (HUDFrameBatch) -> Void)?
    private var onIssue: (@Sendable (String) -> Void)?
    public init() {}
    deinit { stopReading() }

    public func launch(appURL: URL, onBatch: @escaping @Sendable (HUDFrameBatch) -> Void,
                       onIssue: @escaping @Sendable (String) -> Void) throws -> ProcessIdentity {
        guard appURL.pathExtension.lowercased() == "app", let bundle = Bundle(url: appURL),
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        lock.lock(); let occupied = task != nil; lock.unlock()
        guard !occupied else { throw RecordingError.alreadyRecording }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("FrameGauge-HUD-\(UUID().uuidString).log")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let writing = try FileHandle(forWritingTo: url)
        let reading = try FileHandle(forReadingFrom: url)
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = appURL.deletingLastPathComponent()
        var environment = ProcessInfo.processInfo.environment
        environment["MTL_HUD_ENABLED"] = "1"
        environment["MTL_HUD_LOG_ENABLED"] = "1"
        process.environment = environment
        process.standardError = writing
        process.standardOutput = FileHandle.nullDevice
        do { try process.run() }
        catch { try? writing.close(); try? reading.close(); try? FileManager.default.removeItem(at: url); throw error }
        lock.lock()
        task = process; reader = reading; writer = writing; logURL = url
        self.onBatch = onBatch; self.onIssue = onIssue; partial = Data()
        let monitor = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "FrameGauge.HUDLogReader"))
        monitor.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        monitor.setEventHandler { [weak self] in self?.poll() }
        timer = monitor
        lock.unlock()
        monitor.resume()
        for _ in 0..<20 {
            if let identity = ProcessCatalog.identity(pid: process.processIdentifier,
                                                       name: bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
                                                       bundleID: bundle.bundleIdentifier) { return identity }
            Thread.sleep(forTimeInterval: 0.05)
        }
        stopReading()
        throw RecordingError.targetMissing
    }

    private func poll() {
        pollLock.lock()
        defer { pollLock.unlock() }
        lock.lock(); let reader = reader; lock.unlock()
        guard let reader else { return }
        do {
            var remaining = 1_048_576
            while remaining > 0, let bytes = try reader.read(upToCount: min(65_536, remaining)), !bytes.isEmpty {
                receive(bytes)
                remaining -= bytes.count
                if bytes.count < 65_536 { break }
            }
        } catch { report("HUD log read failed: \(error.localizedDescription)") }
    }

    private func report(_ message: String) {
        lock.lock(); let callback = onIssue; lock.unlock(); callback?(message)
    }

    private func receive(_ bytes: Data) {
        lock.lock()
        partial.append(bytes)
        var lines: [Data] = []
        while let end = partial.firstIndex(of: 10) {
            lines.append(partial.prefix(through: end))
            partial.removeSubrange(...end)
        }
        let tooLong = partial.count > 2_000_000
        if tooLong { partial = Data() }
        let callback = onBatch
        let issue = onIssue
        lock.unlock()
        if tooLong { issue?("HUD stderr line exceeded 2 MB") }
        for line in lines {
            guard let text = String(data: line, encoding: .utf8), text.contains("metal-HUD:") else { continue }
            if let batch = HUDLogParser.parse(text) { callback?(batch) }
            else { issue?("Malformed Metal HUD frame batch") }
        }
    }

    public func stopReading() {
        poll()
        lock.lock()
        let timer = timer, reader = reader, writer = writer, url = logURL
        self.timer = nil; self.reader = nil; self.writer = nil; self.logURL = nil
        task = nil; onBatch = nil; onIssue = nil; partial = Data()
        lock.unlock()
        timer?.cancel()
        try? reader?.close(); try? writer?.close()
        if let url { try? FileManager.default.removeItem(at: url) }
        // The launched application is deliberately left running.
    }

    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return task?.isRunning ?? false
    }
}
