import Foundation

public struct MetalLayerConfiguration: Codable, Equatable, Sendable {
    public let startMachContinuousTime: UInt64
    public let width: Int
    public let height: Int

    var identifier: String { "未命名 Metal 图层（\(width) × \(height)，配置起点 MCT \(startMachContinuousTime)）" }

    init(startMachContinuousTime: UInt64, width: Int, height: Int) {
        self.startMachContinuousTime = startMachContinuousTime
        self.width = width
        self.height = height
    }
}

public struct MetalWindowReading: Sendable {
    public let pid: Int32
    public let fps: Double
    public let meanDisplayIntervalMS: Double
    public let frameCount: Int
    public let windowSeconds: Double
    public let wallTime: Date
    public let layer: String
    public let layerCount: Int
    public let hasExplicitLayerName: Bool
    public let unnamedConfiguration: MetalLayerConfiguration?
    public init(pid: Int32, fps: Double, meanDisplayIntervalMS: Double, frameCount: Int, windowSeconds: Double,
                wallTime: Date, layer: String, layerCount: Int, hasExplicitLayerName: Bool = true,
                unnamedConfiguration: MetalLayerConfiguration? = nil) {
        self.pid = pid; self.fps = fps; self.meanDisplayIntervalMS = meanDisplayIntervalMS
        self.frameCount = frameCount; self.windowSeconds = windowSeconds; self.wallTime = wallTime
        self.layer = layer; self.layerCount = layerCount; self.hasExplicitLayerName = hasExplicitLayerName
        self.unnamedConfiguration = unnamedConfiguration
    }
}

public enum MetalPerformanceParser {
    public static func parse(_ data: Data, expectedPID: Int32) -> MetalWindowReading? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (root["PID"] as? NSNumber)?.int32Value == expectedPID,
              let layers = root["Layers"] as? [[String: Any]] else { return nil }
        let timestamp = (root["Timestamp"] as? NSNumber)?.doubleValue
        let observedAt = timestamp.flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        var best: MetalWindowReading?
        var validLayerCount = 0
        for layer in layers {
            guard let stats = layer["Performance Stats"] as? [String: Any],
                  let glass = stats["Frame-On-Glass Interval Stats"] as? [String: Any],
                  let count = (glass["Count"] as? NSNumber)?.intValue, count > 0,
                  let mean = (glass["Average (ms)"] as? NSNumber)?.doubleValue,
                  mean.isFinite, mean > 0 else { continue }
            let active = (stats["Time Active (sec)"] as? NSNumber)?.doubleValue ?? 1
            guard active.isFinite && active > 0 else { continue }
            validLayerCount += 1
            let configuration = layer["Configuration"] as? [String: Any]
            let name = (configuration?["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var unnamedConfiguration: MetalLayerConfiguration?
            if name.isEmpty, layers.count == 1, observedAt != nil,
               let rawStart = configuration?["Start Mach Continuous Time"] as? NSNumber,
               let start = UInt64(rawStart.stringValue), start > 0,
               let width = configuration?["Width (pixels)"] as? Int, width > 0,
               let height = configuration?["Height (pixels)"] as? Int, height > 0 {
                unnamedConfiguration = MetalLayerConfiguration(startMachContinuousTime: start, width: width, height: height)
            }
            let reading = MetalWindowReading(pid: expectedPID, fps: 1000 / mean, meanDisplayIntervalMS: mean,
                                             frameCount: count, windowSeconds: active, wallTime: observedAt ?? Date(),
                                             layer: name.isEmpty ? "Metal layer" : name, layerCount: 0,
                                             hasExplicitLayerName: !name.isEmpty, unnamedConfiguration: unnamedConfiguration)
            if best == nil || count > best!.frameCount { best = reading }
        }
        guard let best else { return nil }
        return MetalWindowReading(pid: best.pid, fps: best.fps, meanDisplayIntervalMS: best.meanDisplayIntervalMS,
                                  frameCount: best.frameCount, windowSeconds: best.windowSeconds, wallTime: best.wallTime,
                                  layer: best.layer, layerCount: validLayerCount, hasExplicitLayerName: best.hasExplicitLayerName,
                                  unnamedConfiguration: best.unnamedConfiguration)
    }
}

public final class MetalPerformanceCollector: @unchecked Sendable {
    public static var isAvailable: Bool {
        if #available(macOS 27, *) { return FileManager.default.isExecutableFile(atPath: "/usr/bin/metalperftrace") }
        return false
    }
    private let pid: Int32
    private let onReading: @Sendable (MetalWindowReading) -> Void
    private let onError: @Sendable (String) -> Void
    private let lock = NSLock()
    private var process: Process?
    private var buffer = Data()
    private var depth = 0
    private var inString = false
    private var escaped = false
    public init(pid: Int32, onReading: @escaping @Sendable (MetalWindowReading) -> Void, onError: @escaping @Sendable (String) -> Void) {
        self.pid = pid; self.onReading = onReading; self.onError = onError
    }
    public func start() throws {
        guard Self.isAvailable else { onError("metalperftrace unavailable on this macOS version"); return }
        let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/bin/metalperftrace")
        task.arguments = ["listen", "--json", "--pid", String(pid), "--interval", "1"]
        let pipe = Pipe(); task.standardOutput = pipe; task.standardError = Pipe()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.consume(data)
        }
        task.terminationHandler = { [weak self] terminated in
            guard let self else { return }
            if terminated.terminationStatus != 0 { self.onError("metalperftrace exited (\(terminated.terminationStatus))") }
        }
        try task.run(); lock.lock(); process = task; lock.unlock()
    }
    public func stop() {
        lock.lock(); let task = process; process = nil; lock.unlock()
        if task?.isRunning == true { task?.terminate() }
    }
    private func consume(_ bytes: Data) {
        var finished: [Data] = []
        lock.lock()
        for byte in bytes {
            if depth == 0 {
                if byte != 123 { continue }
                buffer = Data(); depth = 1; inString = false; escaped = false; buffer.append(byte); continue
            }
            buffer.append(byte)
            if inString {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { inString = false }
            } else {
                if byte == 34 { inString = true }
                else if byte == 123 { depth += 1 }
                else if byte == 125 {
                    depth -= 1
                    if depth == 0 { finished.append(buffer); buffer = Data() }
                }
            }
            if buffer.count > 4_000_000 { buffer = Data(); depth = 0; onError("metalperftrace JSON object too large") }
        }
        lock.unlock()
        for data in finished { if let value = MetalPerformanceParser.parse(data, expectedPID: pid) { onReading(value) } }
    }
}
