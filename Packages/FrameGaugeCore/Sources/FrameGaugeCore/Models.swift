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
    case thermalState, batteryPercent, batteryPower, gpuUtilization, cpuPower, gpuPower, cpuFrequency, gpuFrequency, cpuTemperature, gpuTemperature
    case fps, displayIntervalMean, frameTime, gpuFrameTime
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
        case .thermalState: "系统热状态"
        case .batteryPercent: "电池电量"
        case .batteryPower: "电池充放电功率"
        case .gpuUtilization: "GPU 占用"
        case .cpuPower: "CPU 估计功率"
        case .gpuPower: "GPU 估计功率"
        case .cpuFrequency: "CPU 频率"
        case .gpuFrequency: "GPU 频率"
        case .cpuTemperature: "CPU 温度"
        case .gpuTemperature: "GPU 温度"
        case .fps: "显示 FPS"
        case .displayIntervalMean: "显示间隔均值"
        case .frameTime: "显示帧间隔"
        case .gpuFrameTime: "GPU 帧时间"
        }
    }
    public var unit: String {
        switch self {
        case .systemCPU, .processCPU, .coreCPU, .systemMemoryPercent, .batteryPercent, .gpuUtilization: "%"
        case .systemMemoryUsed, .physicalMemory, .swapUsed, .processMemory: "B"
        case .thermalState: "级"
        case .batteryPower, .cpuPower, .gpuPower: "W"
        case .cpuFrequency, .gpuFrequency: "MHz"
        case .cpuTemperature, .gpuTemperature: "°C"
        case .fps: "fps"
        case .displayIntervalMean, .frameTime, .gpuFrameTime: "ms"
        }
    }
    public var category: String {
        switch self {
        case .systemCPU, .processCPU, .coreCPU, .thermalState, .cpuFrequency, .cpuTemperature: "CPU"
        case .gpuUtilization, .gpuPower, .gpuFrequency, .gpuTemperature, .gpuFrameTime: "GPU"
        case .fps, .displayIntervalMean, .frameTime: "FPS"
        case .batteryPercent, .batteryPower, .cpuPower: "电源"
        case .systemMemoryUsed, .systemMemoryPercent, .physicalMemory, .swapUsed, .processMemory: "内存"
        }
    }
    public var defaultEnabled: Bool {
        switch self {
        case .systemCPU, .processCPU, .coreCPU, .systemMemoryUsed, .systemMemoryPercent, .physicalMemory, .swapUsed, .processMemory, .thermalState, .batteryPercent: true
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

public enum RecordingState: String, Codable, Sendable { case idle, preparing, recording, stopping, completed, failed }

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
    public init(id: UUID = UUID(), target: ProcessIdentity, configuration: RecordingConfiguration, system: String = HardwareProfile.system, chip: String = HardwareProfile.chip, memoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory, display: String = HardwareProfile.display) {
        self.id = id; self.target = target; self.startedAt = Date(); self.endedAt = nil; self.state = .preparing
        self.system = system; self.chip = chip; self.memoryBytes = memoryBytes; self.display = display; self.configuration = configuration; self.stopReason = nil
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
    public var id: MetricID { metric }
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
}
