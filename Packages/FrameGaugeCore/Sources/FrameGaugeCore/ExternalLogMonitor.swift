import Foundation
import Darwin

public enum ExternalLogAlert: String, Codable, Sendable { case normal, warning, critical, stopRecording }

public struct ExternalLogHealth: Sendable {
    public let observedAt: Date
    public let fileNumber: UInt64
    public let logicalBytes: UInt64
    public let allocatedBytes: UInt64
    public let growthBytesPerSecond: Double
    public let volumeFreeBytes: UInt64
    public let windowSeconds: Double
    public let alert: ExternalLogAlert

    public init(observedAt: Date, fileNumber: UInt64, logicalBytes: UInt64, allocatedBytes: UInt64,
                growthBytesPerSecond: Double, volumeFreeBytes: UInt64, windowSeconds: Double, alert: ExternalLogAlert) {
        self.observedAt = observedAt; self.fileNumber = fileNumber; self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes; self.growthBytesPerSecond = growthBytesPerSecond
        self.volumeFreeBytes = volumeFreeBytes; self.windowSeconds = windowSeconds; self.alert = alert
    }

    public func samples(sessionID: UUID, path: String) -> [MetricSample] {
        let source = "CrossOver external log filesystem metadata"
        let scope = "file \(path); inode \(fileNumber)"
        let boundary = "read-only file and volume metadata"
        return [(.externalLogLogicalBytes, Double(logicalBytes)),
                (.externalLogAllocatedBytes, Double(allocatedBytes)),
                (.externalLogGrowthBytesPerSecond, growthBytesPerSecond),
                (.externalLogVolumeFreeBytes, Double(volumeFreeBytes))].map { metric, value in
            MetricSample(sessionID: sessionID, metric: metric, value: value, wallTime: observedAt,
                         windowSeconds: windowSeconds, source: source, scope: scope, boundary: boundary)
        }
    }
}

public enum ExternalLogPolicy {
    public static let gib: UInt64 = 1_073_741_824
    public static func alert(logicalBytes: UInt64, freeBytes: UInt64, sustainedGrowthBytesPerSecond: Double) -> ExternalLogAlert {
        if logicalBytes >= 3 * gib || freeBytes < 5 * gib { return .stopRecording }
        if logicalBytes >= 5 * gib / 2 || freeBytes < 10 * gib { return .critical }
        if logicalBytes >= gib || sustainedGrowthBytesPerSecond >= 100 * 1_048_576 / 60 { return .warning }
        return .normal
    }
}

/// A metadata-only monitor. It never opens, truncates, or removes the log.
public final class ExternalLogMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var previous: (bytes: UInt64, time: Date, inode: UInt64)?
    private var rates: [Double] = []
    private var lastSaved = Date.distantPast
    public init() {}
    deinit { stop() }

    public func start(url: URL, target: ProcessIdentity,
                      onReading: @escaping @Sendable (ExternalLogHealth, Bool) -> Void,
                      onIssue: @escaping @Sendable (String) -> Void,
                      onExit: @escaping @Sendable () -> Void = {}) {
        stop()
        let source = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "FrameGauge.ExternalLogMonitor"))
        source.schedule(deadline: .now(), repeating: .seconds(1))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            guard ProcessCatalog.stillRunning(target) else { self.stop(); onExit(); return }
            do {
                let reading = try self.read(url: url)
                self.lock.lock()
                let save = reading.observedAt.timeIntervalSince(self.lastSaved) >= 5
                if save { self.lastSaved = reading.observedAt }
                self.lock.unlock()
                onReading(reading, save)
            } catch { onIssue("External log metadata read failed: \(error.localizedDescription)") }
        }
        lock.lock(); timer = source; lock.unlock()
        source.resume()
    }

    public func stop() {
        lock.lock(); let source = timer; timer = nil; previous = nil; rates = []; lastSaved = .distantPast; lock.unlock()
        source?.cancel()
    }

    private func read(url: URL) throws -> ExternalLogHealth {
        var file = stat()
        guard lstat(url.path, &file) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let volume = try FileManager.default.attributesOfFileSystem(forPath: url.deletingLastPathComponent().path)
        guard let free = volume[.systemFreeSize] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
        let now = Date()
        let bytes = UInt64(max(0, file.st_size))
        let inode = UInt64(file.st_ino)
        lock.lock()
        let previous = self.previous
        let elapsed = previous.map { max(0.001, now.timeIntervalSince($0.time)) } ?? 1
        let rate = previous?.inode == inode && bytes >= (previous?.bytes ?? 0)
            ? Double(bytes - (previous?.bytes ?? 0)) / elapsed : 0
        self.previous = (bytes, now, inode)
        rates.append(rate)
        if rates.count > 10 { rates.removeFirst() }
        let sustained = rates.count >= 5 ? rates.suffix(5).reduce(0, +) / 5 : 0
        lock.unlock()
        return ExternalLogHealth(observedAt: now, fileNumber: inode, logicalBytes: bytes,
                                 allocatedBytes: UInt64(max(0, file.st_blocks)) * 512,
                                 growthBytesPerSecond: rate, volumeFreeBytes: free.uint64Value,
                                 windowSeconds: elapsed,
                                 alert: ExternalLogPolicy.alert(logicalBytes: bytes, freeBytes: free.uint64Value,
                                                                sustainedGrowthBytesPerSecond: sustained))
    }
}
