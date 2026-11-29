import Foundation
import CoreGraphics
import Darwin

public enum HardwareProfile {
    public static func sysctlString(_ key: String) -> String? {
        var length = 0
        guard sysctlbyname(key, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: length)
        guard sysctlbyname(key, &bytes, &length, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
    public static var chip: String { sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon" }
    public static var system: String {
        let build = sysctlString("kern.osversion") ?? "unknown build"
        return "\(ProcessInfo.processInfo.operatingSystemVersionString) (\(build))"
    }
    public static var display: String {
        let id = CGMainDisplayID()
        let pixels = "\(CGDisplayPixelsWide(id)) × \(CGDisplayPixelsHigh(id))"
        let refresh = CGDisplayCopyDisplayMode(id)?.refreshRate ?? 0
        return refresh > 0 ? "\(pixels) @ \(refresh) Hz" : pixels
    }
}

public enum MetricID: String, Codable, CaseIterable, Sendable, Identifiable {
    case systemCPU, processCPU, coreCPU, systemMemoryUsed, systemMemoryPercent, physicalMemory, swapUsed, processMemory
    case memoryPressure, swapInRate, swapOutRate
    case processDiskRead, processDiskWrite, diskRead, diskWrite
    case networkReceived, networkSent, processNetworkReceived, processNetworkSent
    case thermalState, batteryPercent, batteryPower, onBattery, batteryCharging, batteryVoltage, batteryCurrent
    case gpuUtilization, gpuRenderer, gpuTiler, gpuDriverMemory
    case cpuPower, gpuPower, cpuSensorPower, gpuSensorPower, cpuFrequency, cpuEFrequency, cpuPFrequency, gpuFrequency, cpuTemperature, gpuTemperature, fanRPM
    case fps, displayIntervalMean, frameTime, gpuFrameTime
    case externalLogLogicalBytes, externalLogAllocatedBytes, externalLogGrowthBytesPerSecond, externalLogVolumeFreeBytes
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .systemCPU: "系统 CPU"
        case .processCPU: "游戏 CPU"
        case .coreCPU: "CPU 核心"
        case .systemMemoryUsed: "系统内存占用"
        case .systemMemoryPercent: "系统内存占用率"
        case .physicalMemory: "物理内存"
        case .swapUsed: "Swap 占用"
        case .processMemory: "游戏内存占用"
        case .memoryPressure: "内存压力"
        case .swapInRate: "Swap 换入"
        case .swapOutRate: "Swap 换出"
        case .processDiskRead: "游戏磁盘读取"
        case .processDiskWrite: "游戏磁盘写入"
        case .diskRead: "磁盘读取"
        case .diskWrite: "磁盘写入"
        case .networkReceived: "网卡接收"
        case .networkSent: "网卡发送"
        case .processNetworkReceived: "游戏网络接收"
        case .processNetworkSent: "游戏网络发送"
        case .thermalState: "系统热状态"
        case .batteryPercent: "电池电量"
        case .batteryPower: "电池充放电功率"
        case .onBattery: "使用电池供电"
        case .batteryCharging: "电池充电中"
        case .batteryVoltage: "电池电压"
        case .batteryCurrent: "电池电流"
        case .gpuUtilization: "GPU 占用"
        case .gpuRenderer: "GPU Renderer 占用"
        case .gpuTiler: "GPU Tiler 占用"
        case .gpuDriverMemory: "GPU 驱动内存"
        case .cpuPower: "CPU 估计功率"
        case .gpuPower: "GPU 估计功率"
        case .cpuSensorPower: "CPU 传感器功率"
        case .gpuSensorPower: "GPU 传感器功率"
        case .cpuFrequency: "CPU 频率"
        case .cpuEFrequency: "能效核心频率"
        case .cpuPFrequency: "性能核心频率"
        case .gpuFrequency: "GPU 频率"
        case .cpuTemperature: "CPU 温度"
        case .gpuTemperature: "GPU 温度"
        case .fanRPM: "风扇转速"
        case .fps: "显示 FPS"
        case .displayIntervalMean: "显示间隔均值"
        case .frameTime: "显示帧间隔"
        case .gpuFrameTime: "GPU 帧时间"
        case .externalLogLogicalBytes: "外部日志大小"
        case .externalLogAllocatedBytes: "外部日志磁盘占用"
        case .externalLogGrowthBytesPerSecond: "外部日志增长速度"
        case .externalLogVolumeFreeBytes: "日志所在卷可用空间"
        }
    }
    public var unit: String {
        switch self {
        case .systemCPU, .processCPU, .coreCPU, .systemMemoryPercent, .batteryPercent, .gpuUtilization, .gpuRenderer, .gpuTiler: "%"
        case .systemMemoryUsed, .physicalMemory, .swapUsed, .processMemory, .gpuDriverMemory,
             .externalLogLogicalBytes, .externalLogAllocatedBytes, .externalLogVolumeFreeBytes: "B"
        case .thermalState, .memoryPressure: "级"
        case .processDiskRead, .processDiskWrite, .diskRead, .diskWrite, .networkReceived, .networkSent, .processNetworkReceived, .processNetworkSent, .swapInRate, .swapOutRate, .externalLogGrowthBytesPerSecond: "B/s"
        case .onBattery, .batteryCharging: "状态"
        case .batteryCurrent: "mA"
        case .batteryVoltage: "mV"
        case .batteryPower, .cpuPower, .gpuPower, .cpuSensorPower, .gpuSensorPower: "W"
        case .cpuFrequency, .cpuEFrequency, .cpuPFrequency, .gpuFrequency: "MHz"
        case .cpuTemperature, .gpuTemperature: "°C"
        case .fanRPM: "rpm"
        case .fps: "fps"
        case .displayIntervalMean, .frameTime, .gpuFrameTime: "ms"
        }
    }
    public var category: String {
        switch self {
        case .systemCPU, .processCPU, .coreCPU, .thermalState, .cpuFrequency, .cpuEFrequency, .cpuPFrequency, .cpuTemperature: "CPU"
        case .gpuUtilization, .gpuRenderer, .gpuTiler, .gpuDriverMemory, .gpuPower, .gpuSensorPower, .gpuFrequency, .gpuTemperature, .gpuFrameTime: "GPU"
        case .fps, .displayIntervalMean, .frameTime: "FPS"
        case .batteryPercent, .batteryPower, .onBattery, .batteryCharging, .batteryVoltage, .batteryCurrent, .cpuPower, .cpuSensorPower, .fanRPM: "电源"
        case .systemMemoryUsed, .systemMemoryPercent, .physicalMemory, .swapUsed, .processMemory, .memoryPressure, .swapInRate, .swapOutRate: "内存"
        case .processDiskRead, .processDiskWrite, .diskRead, .diskWrite,
             .externalLogLogicalBytes, .externalLogAllocatedBytes, .externalLogGrowthBytesPerSecond, .externalLogVolumeFreeBytes: "磁盘"
        case .networkReceived, .networkSent, .processNetworkReceived, .processNetworkSent: "网络"
        }
    }
    public var defaultEnabled: Bool {
        switch self {
        case .systemCPU, .processCPU, .coreCPU, .systemMemoryUsed, .systemMemoryPercent, .physicalMemory, .swapUsed, .processMemory,
             .memoryPressure, .swapInRate, .swapOutRate, .processDiskRead, .processDiskWrite, .diskRead, .diskWrite,
             .networkReceived, .networkSent, .gpuUtilization, .gpuRenderer, .gpuTiler, .gpuDriverMemory,
             .thermalState, .batteryPercent, .onBattery, .batteryCharging, .batteryVoltage, .batteryCurrent: true
        default: false
        }
    }
}

public enum SampleValidity: String, Codable, Sendable { case valid, unavailable, invalid, error }

public struct MetricSample: Codable, Sendable, Identifiable {
    public let id: UUID
    public let sessionID: UUID
    public let metric: MetricID
    public let value: Double?
    public let unit: String
    public let wallTime: Date
    public let monotonicNanoseconds: UInt64
    public let windowSeconds: Double
    public let source: String
    public let scope: String
    public let boundary: String?
    public let estimated: Bool
    public let validity: SampleValidity
    public let reason: String?
    public var seriesID: String { "\(metric.rawValue)|\(source)|\(scope)" }
    public init(sessionID: UUID, metric: MetricID, value: Double?, wallTime: Date = Date(), monotonicNanoseconds: UInt64 = DispatchTime.now().uptimeNanoseconds, windowSeconds: Double, source: String, scope: String, boundary: String? = nil, estimated: Bool = false, validity: SampleValidity = .valid, reason: String? = nil) {
        self.id = UUID(); self.sessionID = sessionID; self.metric = metric; self.value = value; self.unit = metric.unit
        self.wallTime = wallTime; self.monotonicNanoseconds = monotonicNanoseconds; self.windowSeconds = windowSeconds
        self.source = source; self.scope = scope; self.boundary = boundary; self.estimated = estimated
        self.validity = validity; self.reason = reason
    }
}

public struct ProcessIdentity: Codable, Sendable, Identifiable, Hashable {
    public let pid: Int32
    public let startMicroseconds: UInt64
    public let name: String
    public let path: String
    public let bundleID: String?
    public let version: String?
    public let environment: String
    public var id: String { "\(pid)-\(startMicroseconds)" }
    public init(pid: Int32, startMicroseconds: UInt64, name: String, path: String, bundleID: String? = nil, version: String? = nil, environment: String = "native") {
        self.pid = pid; self.startMicroseconds = startMicroseconds; self.name = name; self.path = path; self.bundleID = bundleID; self.version = version; self.environment = environment
    }
}

public struct TestConditions: Codable, Sendable {
    public var gameOutputResolution = ""
    public var internalRenderResolution = ""
    public var graphicsBackend = ""
    public var upscalingMode = ""
    public var frameGeneration = ""
    public var qualityPreset = ""
    public init() {}
}

public struct RecordingConfiguration: Codable, Sendable {
    public var enabled: Set<MetricID>
    public var fastInterval: Double
    public var slowInterval: Double
    public var privilegedEnabled: Bool
    public var notes: String
    public var conditions: TestConditions
    public init(enabled: Set<MetricID> = Set(MetricID.allCases.filter { $0.defaultEnabled || (MetalPerformanceCollector.isAvailable && ($0 == .fps || $0 == .displayIntervalMean)) }), fastInterval: Double = 0.5, slowInterval: Double = 2.0, privilegedEnabled: Bool = false, notes: String = "") {
        self.enabled = enabled; self.fastInterval = fastInterval; self.slowInterval = slowInterval; self.privilegedEnabled = privilegedEnabled; self.notes = notes; self.conditions = TestConditions()
    }
}

public enum RecordingState: String, Codable, Sendable {
    case idle, preparing, recording, stopping, completed, failed

    var isFinalized: Bool {
        switch self {
        case .idle, .completed, .failed: true
        case .preparing, .recording, .stopping: false
        }
    }
}

public struct SessionRecord: Codable, Sendable, Identifiable {
    public let id: UUID
    public let target: ProcessIdentity
    public let startedAt: Date
    public var endedAt: Date?
    public var state: RecordingState
    public let system: String
    public let chip: String
    public let memoryBytes: UInt64
    public let display: String
    public let configuration: RecordingConfiguration
    public var stopReason: String?
    public var verifiedFrameLayer: String?
    public var verifiedNativeFrameLayers: [String]?
    public var frameStatisticsUnavailableReason: String?
    public var longFrameThresholdMS: Double?
    public var gameIdentity: GameIdentity?
    public init(id: UUID = UUID(), target: ProcessIdentity, configuration: RecordingConfiguration, system: String = HardwareProfile.system, chip: String = HardwareProfile.chip, memoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory, display: String = HardwareProfile.display, gameIdentity: GameIdentity? = nil) {
        self.id = id; self.target = target; self.startedAt = Date(); self.endedAt = nil; self.state = .preparing
        self.system = system; self.chip = chip; self.memoryBytes = memoryBytes; self.display = display; self.configuration = configuration
        self.stopReason = nil; self.verifiedFrameLayer = nil; self.frameStatisticsUnavailableReason = nil
        self.longFrameThresholdMS = nil; self.gameIdentity = gameIdentity
    }
}

public struct EventMarker: Codable, Sendable, Identifiable {
    public let id: UUID
    public let sessionID: UUID
    public let wallTime: Date
    public let monotonicNanoseconds: UInt64
    public let note: String
    public init(sessionID: UUID, note: String) {
        self.id = UUID(); self.sessionID = sessionID; self.wallTime = Date(); self.monotonicNanoseconds = DispatchTime.now().uptimeNanoseconds; self.note = note
    }
}

public struct CollectorIssue: Codable, Sendable, Identifiable {
    public let id: UUID
    public let sessionID: UUID
    public let wallTime: Date
    public let source: String
    public let message: String
    public init(sessionID: UUID, source: String, message: String) {
        self.id = UUID(); self.sessionID = sessionID; self.wallTime = Date()
        self.source = source; self.message = message
    }
}

public struct MetricStatistics: Codable, Sendable, Identifiable {
    public let metric: MetricID
    public let source: String
    public let scope: String
    public var id: String { "\(metric.rawValue)|\(source)|\(scope)" }
    public let minimum: Double?
    public let maximum: Double?
    public let average: Double?
    public let totalCount: Int
    public let validCount: Int
    public let missingCount: Int
}

public struct SessionSnapshot: Codable, Sendable {
    public let session: SessionRecord
    public let samples: [MetricSample]
    public let markers: [EventMarker]
    public let issues: [CollectorIssue]
    public let frames: [FrameSample]
    public let scenes: [SceneSegment]
    public let hudBatches: [HUDBatchEvidence]
    public let frameAnalysis: FrameAnalysisResult
    public let frameStatisticsMethod: String
    public init(session: SessionRecord, samples: [MetricSample], markers: [EventMarker], issues: [CollectorIssue], frames: [FrameSample] = [], scenes: [SceneSegment] = [],
                hudBatches: [HUDBatchEvidence] = [], frameAnalysis: FrameAnalysisResult? = nil) {
        self.session = session; self.samples = samples; self.markers = markers; self.issues = issues
        self.frames = frames; self.scenes = scenes; self.hudBatches = hudBatches
        self.frameAnalysis = frameAnalysis ?? FrameAnalyzer.analyze(session: session, frames: frames, samples: samples)
        self.frameStatisticsMethod = "v3: average FPS = 1000*N/sum(valid present intervals ms); lows = 1000/mean(slowest ceil(p*N) intervals), p=0.01 or 0.001; percentiles=nearest-rank; batch-only timestamps"
    }
}
