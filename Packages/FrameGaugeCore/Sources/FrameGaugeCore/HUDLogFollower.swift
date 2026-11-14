import Foundation

/// Reads HUD lines from a log owned by an external launcher. No bytes from
/// other Wine processes are passed to the recorder, and the file is never
/// truncated or removed by FrameGauge.
public final class HUDLogFollower: @unchecked Sendable, FrameDataProvider {
    public let sourceID = FrameStatisticsEngine.crossOverHUDSourceID
    public let capabilities: Set<FrameCapability> = [.perFrameInterval, .perFrameGPUTime, .processAssociation]
    private let lock = NSLock()
    private let pollLock = NSLock()
    private var reader: FileHandle?
    private var logURL: URL?
    private var fileNumber: UInt64?
    private var offset: UInt64 = 0
    private var partial = Data()
    private var partialStartOffset: UInt64 = 0
    private var batchOrdinal: Int64 = 0
    private var timer: DispatchSourceTimer?
    private var target: ProcessIdentity?
    private var onBatch: (@Sendable (HUDFrameBatch) -> Void)?
    private var onIssue: (@Sendable (String) -> Void)?
    private var lostTargetReported = false

    public init() {}
    deinit { stopReading() }

    public static func taggedPID(in line: String) -> Int32? {
        taggedProcess(in: line)?.pid
    }

    public static func taggedProcess(in line: String) -> (pid: Int32, thread: String)? {
        guard let marker = line.range(of: "metal-HUD:") else { return nil }
        let prefix = line[..<marker.lowerBound].trimmingCharacters(in: .whitespaces)
        guard prefix.last == "]", let opening = prefix.lastIndex(of: "[") else { return nil }
        let tag = prefix[prefix.index(after: opening)..<prefix.index(before: prefix.endIndex)]
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty, let pid = Int32(parts[0]) else { return nil }
        return (pid, String(parts[1]))
    }

    private static func attributes(_ url: URL) throws -> (number: UInt64, size: UInt64) {
        let values = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let number = values[.systemFileNumber] as? NSNumber,
              let size = values[.size] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
        return (number.uint64Value, size.uint64Value)
    }

    public func start(logURL: URL, target: ProcessIdentity,
                      onBatch: @escaping @Sendable (HUDFrameBatch) -> Void,
                      onIssue: @escaping @Sendable (String) -> Void) throws {
        guard ProcessCatalog.stillRunning(target) else { throw RecordingError.targetMissing }
        lock.lock(); let occupied = reader != nil; lock.unlock()
        guard !occupied else { throw RecordingError.alreadyRecording }
        let url = logURL.standardizedFileURL
        let handle = try FileHandle(forReadingFrom: url)
        do {
            let info = try Self.attributes(url)
            // The selected process is already running. Starting at EOF avoids
            // importing pre-session or previous-launch frames from a reused log.
            try handle.seek(toOffset: info.size)
            lock.lock()
            reader = handle; self.logURL = url; fileNumber = info.number; offset = info.size
            partial = Data(); partialStartOffset = info.size; batchOrdinal = 0
            self.target = target; self.onBatch = onBatch; self.onIssue = onIssue
            lostTargetReported = false
            let monitor = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "FrameGauge.ExternalHUDLogReader"))
            monitor.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
            monitor.setEventHandler { [weak self] in self?.poll() }
            timer = monitor
            lock.unlock()
            monitor.resume()
        } catch { try? handle.close(); throw error }
    }

    private func report(_ message: String) {
        lock.lock(); let callback = onIssue; lock.unlock()
        callback?(message)
    }

    private func poll() {
        pollLock.lock()
        defer { pollLock.unlock() }
        lock.lock()
        let url = logURL, target = target
        lock.unlock()
        guard let url, let target else { return }
        guard ProcessCatalog.stillRunning(target) else {
            lock.lock(); let reportOnce = !lostTargetReported; lostTargetReported = true; lock.unlock()
            if reportOnce { report("HUD target PID or start time changed; external log reading stopped") }
            return
        }
        do {
            let info = try Self.attributes(url)
            lock.lock()
            let oldNumber = fileNumber, oldOffset = offset
            lock.unlock()
            if oldNumber != info.number {
                let replacement = try FileHandle(forReadingFrom: url)
                lock.lock()
                let old = reader; reader = replacement; fileNumber = info.number; offset = 0; partial = Data(); partialStartOffset = 0
                lock.unlock()
                try? old?.close()
                report("External HUD log was replaced; unread bytes may be missing")
            } else if info.size < oldOffset {
                lock.lock(); let handle = reader; offset = 0; partial = Data(); partialStartOffset = 0; lock.unlock()
                try handle?.seek(toOffset: 0)
                report("External HUD log was truncated; unread bytes may be missing")
            }
            lock.lock(); let handle = reader; lock.unlock()
            guard let handle else { return }
            var budget = 1_048_576
            while budget > 0, let bytes = try handle.read(upToCount: min(65_536, budget)), !bytes.isEmpty {
                lock.lock(); offset += UInt64(bytes.count); lock.unlock()
                receive(bytes, expectedPID: target.pid)
                budget -= bytes.count
                if bytes.count < 65_536 { break }
            }
        } catch { report("External HUD log read failed: \(error.localizedDescription)") }
    }

    private func receive(_ bytes: Data, expectedPID: Int32) {
        lock.lock()
        partial.append(bytes)
        var lines: [(Data, UInt64)] = []
        let marker = Data("metal-HUD:".utf8)
        let baseOffset = partialStartOffset
        if let lastNewline = partial.lastIndex(of: 10) {
            let completeEnd = partial.index(after: lastNewline)
            var searchStart = partial.startIndex
            while searchStart < completeEnd,
                  let found = partial[searchStart..<completeEnd].range(of: marker) {
                let lineStart = partial[..<found.lowerBound].lastIndex(of: 10)
                    .map { partial.index(after: $0) } ?? partial.startIndex
                guard let lineEnd = partial[found.upperBound..<completeEnd].firstIndex(of: 10) else { break }
                lines.append((Data(partial[lineStart...lineEnd]),
                              baseOffset + UInt64(lineStart - partial.startIndex)))
                searchStart = partial.index(after: lineEnd)
            }
            partialStartOffset += UInt64(completeEnd - partial.startIndex)
            partial = Data(partial[completeEnd...])
        }
        let tooLong = partial.count > 2_000_000
        if tooLong { partialStartOffset += UInt64(partial.count); partial = Data() }
        let callback = onBatch, issue = onIssue
        let number = fileNumber
        lock.unlock()
        if tooLong { issue?("External HUD log line exceeded 2 MB") }
        for (line, lineOffset) in lines {
            guard let text = String(data: line, encoding: .utf8), text.contains("metal-HUD:") else { continue }
            guard let tagged = Self.taggedProcess(in: text), tagged.pid == expectedPID else { continue }
            lock.lock(); batchOrdinal += 1; let ordinal = batchOrdinal; lock.unlock()
            if let batch = HUDLogParser.parse(text) {
                callback?(HUDFrameBatch(firstSequence: batch.firstSequence, intervalsMS: batch.intervalsMS,
                                        gpuTimesMS: batch.gpuTimesMS, loggedAt: batch.loggedAt,
                                        layerID: batch.layerID, id: batch.id, threadTag: tagged.thread,
                                        fileOffset: lineOffset, fileNumber: number, ordinal: ordinal,
                                        graphicsMemory: batch.graphicsMemory, processMemory: batch.processMemory))
            } else { issue?("Malformed Metal HUD frame batch for PID \(expectedPID), file \(number.map(String.init) ?? "unknown") offset \(lineOffset)") }
        }
    }

    public func stopReading() {
        poll()
        pollLock.lock()
        lock.lock()
        let monitor = timer, handle = reader
        timer = nil; reader = nil; logURL = nil; fileNumber = nil; target = nil
        onBatch = nil; onIssue = nil; partial = Data()
        lock.unlock()
        monitor?.cancel()
        try? handle?.close()
        pollLock.unlock()
    }
}
