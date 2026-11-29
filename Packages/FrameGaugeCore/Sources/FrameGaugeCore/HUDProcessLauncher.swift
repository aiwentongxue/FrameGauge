import Foundation

/// Metal HUD frame pairs are private in unified logging. A small independent
/// relay drains the target's stderr until the last writer exits.
public final class HUDProcessLauncher: @unchecked Sendable, FrameDataProvider {
    public let sourceID = "Metal Performance HUD stderr"
    public let capabilities: Set<FrameCapability> = [.perFrameInterval, .perFrameGPUTime, .processAssociation]
    private let lock = NSLock()
    private let pollLock = NSLock()
    private var task: Process?
    private var reader: FileHandle?
    private var logURL: URL?
    private var activeURL: URL?
    private var logGeneration = 0
    private var batchOrdinal: Int64 = 0
    private let relayExecutableURL: URL?
    private var timer: DispatchSourceTimer?
    private var partial = Data()
    private var onBatch: (@Sendable (HUDFrameBatch) -> Void)?
    private var onIssue: (@Sendable (String) -> Void)?
    public init(relayExecutableURL: URL? = nil) {
        self.relayExecutableURL = relayExecutableURL
        Self.cleanupStaleLogs()
    }
    deinit { stopReading() }

    private static func cleanupStaleLogs() {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory
        guard let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for file in files where file.lastPathComponent.hasPrefix("FrameGauge-HUD-") && file.pathExtension == "log" {
            let active = file.appendingPathExtension("active")
            guard !manager.fileExists(atPath: active.path),
                  let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  Date().timeIntervalSince(modified) > 60 else { continue }
            try? manager.removeItem(at: file)
            try? manager.removeItem(at: file.appendingPathExtension("generation"))
        }
    }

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
        let reading = try FileHandle(forReadingFrom: url)
        let active = url.appendingPathExtension("active")
        guard FileManager.default.createFile(atPath: active.path, contents: nil) else {
            try? reading.close(); try? FileManager.default.removeItem(at: url)
            throw CocoaError(.fileWriteUnknown)
        }
        let relayURL = relayExecutableURL ?? ProcessInfo.processInfo.environment["FRAMEGAUGE_HUD_RELAY_PATH"].map(URL.init(fileURLWithPath:))
            ?? Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("FrameGaugeHUDRelay")
        guard let relayURL, FileManager.default.isExecutableFile(atPath: relayURL.path) else {
            try? reading.close(); try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: active)
            throw CocoaError(.fileNoSuchFile)
        }
        let stream = Pipe()
        let relay = Process()
        relay.executableURL = relayURL
        relay.arguments = [url.path, active.path, String(ProcessInfo.processInfo.processIdentifier)]
        relay.standardInput = stream.fileHandleForReading
        relay.standardOutput = FileHandle.nullDevice
        relay.standardError = FileHandle.nullDevice
        do { try relay.run() }
        catch {
            try? reading.close(); try? stream.fileHandleForReading.close(); try? stream.fileHandleForWriting.close()
            try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: active)
            throw error
        }
        try? stream.fileHandleForReading.close()
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = appURL.deletingLastPathComponent()
        var environment = ProcessInfo.processInfo.environment
        environment["MTL_HUD_ENABLED"] = "1"
        environment["MTL_HUD_LOG_ENABLED"] = "1"
        process.environment = environment
        process.standardError = stream.fileHandleForWriting
        process.standardOutput = FileHandle.nullDevice
        do { try process.run() }
        catch {
            try? stream.fileHandleForWriting.close(); try? reading.close()
            try? FileManager.default.removeItem(at: active)
            throw error
        }
        try? stream.fileHandleForWriting.close()
        lock.lock()
        task = process; reader = reading; logURL = url; activeURL = active; logGeneration = 0
        self.onBatch = onBatch; self.onIssue = onIssue; partial = Data(); batchOrdinal = 0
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
        lock.lock(); let reader = reader; let url = logURL; let generation = logGeneration; lock.unlock()
        guard let reader else { return }
        do {
            if let url,
               let value = try? String(contentsOf: url.appendingPathExtension("generation"), encoding: .utf8),
               let current = Int(value), current != generation {
                try reader.seek(toOffset: 0)
                lock.lock(); logGeneration = current; partial = Data(); lock.unlock()
                batchOrdinal += 1
                report("HUD log exceeded its 8 MB limit; unread batches were dropped")
            }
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
        let pid = task?.processIdentifier
        lock.unlock()
        if tooLong { issue?("HUD stderr line exceeded 2 MB") }
        guard let pid else { return }
        for line in lines {
            guard let text = String(data: line, encoding: .utf8), text.contains("metal-HUD:") else { continue }
            // A child can inherit stderr. Its PID must never be ascribed to the game.
            let tag = HUDLogFollower.taggedProcess(in: text)
            guard tag == nil || tag?.pid == pid else { continue }
            batchOrdinal += 1
            if let batch = Self.parseBatch(text, expectedPID: pid, ordinal: batchOrdinal) { callback?(batch) }
            else { issue?("Malformed Metal HUD frame batch") }
        }
    }

    static func parseBatch(_ line: String, expectedPID: Int32, ordinal: Int64, receivedAt: Date = Date()) -> HUDFrameBatch? {
        let tag = HUDLogFollower.taggedProcess(in: line)
        guard tag == nil || tag?.pid == expectedPID,
              let batch = HUDLogParser.parse(line, loggedAt: receivedAt) else { return nil }
        let timestamp = tag.flatMap { _ in logTimestamp.date(from: String(line.prefix(23))) }
        let emittedAt = timestamp.flatMap { (-0.25...5).contains(receivedAt.timeIntervalSince($0)) ? $0 : nil }
        return HUDFrameBatch(firstSequence: batch.firstSequence, intervalsMS: batch.intervalsMS,
                             gpuTimesMS: batch.gpuTimesMS, loggedAt: receivedAt, id: batch.id,
                             threadTag: tag?.thread, ordinal: ordinal, graphicsMemory: batch.graphicsMemory,
                             processMemory: batch.processMemory, nativeEmittedAt: emittedAt)
    }

    private static let logTimestamp: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        format.isLenient = false
        return format
    }()

    public func stopReading() {
        poll()
        pollLock.lock()
        lock.lock()
        let timer = timer, reader = reader, active = activeURL
        self.timer = nil; self.reader = nil; self.logURL = nil; self.activeURL = nil
        task = nil; onBatch = nil; onIssue = nil; partial = Data()
        lock.unlock()
        timer?.cancel()
        try? reader?.close()
        if let active { try? FileManager.default.removeItem(at: active) }
        pollLock.unlock()
        // The launched application is deliberately left running.
    }

    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return task?.isRunning ?? false
    }
}
