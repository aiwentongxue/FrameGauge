import Foundation
import FrameGaugeSystem

public enum ProcessCatalog {
    public static func identity(pid: Int32, name: String? = nil, bundleID: String? = nil) -> ProcessIdentity? {
        var info = FGProcess()
        guard fg_process(pid, &info) == 0 else { return nil }
        var path = [CChar](repeating: 0, count: 4096)
        guard fg_process_path(pid, &path, Int32(path.count)) > 0 else { return nil }
        let fullPath = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let environment: String = fullPath.localizedCaseInsensitiveContains("CrossOver") ? "CrossOver (path heuristic)" : (fullPath.localizedCaseInsensitiveContains("wine") ? "Wine (path heuristic)" : "native")
        var version: String?
        var resolvedBundleID = bundleID
        if let range = fullPath.range(of: ".app/", options: .backwards) {
            let bundlePath = String(fullPath[..<range.lowerBound]) + ".app"
            let bundle = Bundle(path: bundlePath)
            version = bundle?.infoDictionary?["CFBundleShortVersionString"] as? String
            resolvedBundleID = resolvedBundleID ?? bundle?.bundleIdentifier
        }
        return ProcessIdentity(pid: pid, startMicroseconds: info.start_us, name: name ?? URL(fileURLWithPath: fullPath).lastPathComponent, path: fullPath, bundleID: resolvedBundleID, version: version, environment: environment)
    }
    public static func stillRunning(_ identity: ProcessIdentity) -> Bool {
        var info = FGProcess()
        return fg_process(identity.pid, &info) == 0 && info.start_us == identity.startMicroseconds
    }
    public static func allReadable() -> [ProcessIdentity] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = fg_list_pids(&pids, Int32(pids.count))
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).filter { $0 > 0 }.compactMap { identity(pid: $0) }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

public final class SystemSampler: @unchecked Sendable {
    private var previousCPUs: [FGCPUTicks] = []
    private var previousCPUTime: UInt64?
    private var previousProcess: FGProcess?
    private var previousProcessTime: UInt64?
    private let target: ProcessIdentity
    public init(target: ProcessIdentity) { self.target = target }
    private func sample(_ sessionID: UUID, _ metric: MetricID, _ value: Double?, _ window: Double, _ source: String, _ scope: String, estimated: Bool = false, reason: String? = nil, boundary: String? = nil) -> MetricSample {
        MetricSample(sessionID: sessionID, metric: metric, value: value, windowSeconds: window, source: source, scope: scope, boundary: boundary, estimated: estimated, validity: value == nil ? .unavailable : .valid, reason: reason)
    }
    public func cpu(sessionID: UUID, enabled: Set<MetricID>) -> [MetricSample] {
        var samples: [MetricSample] = []
        var cpuTicks = [FGCPUTicks](repeating: FGCPUTicks(), count: 64)
        let count = Int(fg_cpu_ticks(&cpuTicks, Int32(cpuTicks.count)))
        let cpuNow = DispatchTime.now().uptimeNanoseconds
        if count > 0 {
            let current = Array(cpuTicks.prefix(count))
            if previousCPUs.count == count {
                let window = previousCPUTime.map { Double(cpuNow - $0) / 1e9 } ?? 0
                var busyTotal: UInt64 = 0; var allTotal: UInt64 = 0
                for index in current.indices {
                    let now = current[index]; let old = previousCPUs[index]
                    let busy = (now.user &- old.user) + (now.system &- old.system) + (now.nice &- old.nice)
                    let idle = now.idle &- old.idle
                    busyTotal += busy; allTotal += busy + idle
                    if enabled.contains(.coreCPU), busy + idle > 0 {
                        samples.append(sample(sessionID, .coreCPU, Double(busy) / Double(busy + idle) * 100, window, "Mach host_processor_info", "physical core \(index)"))
                    }
                }
                if enabled.contains(.systemCPU) { samples.append(sample(sessionID, .systemCPU, allTotal > 0 ? Double(busyTotal) / Double(allTotal) * 100 : nil, window, "Mach host_processor_info", "system")) }
            }
            previousCPUs = current
            previousCPUTime = cpuNow
        } else if enabled.contains(.systemCPU) {
            samples.append(sample(sessionID, .systemCPU, nil, 0, "Mach host_processor_info", "system", reason: "host_processor_info failed"))
        }
        if enabled.contains(.processCPU) {
            var current = FGProcess()
            let now = DispatchTime.now().uptimeNanoseconds
            if fg_process(target.pid, &current) == 0 && current.start_us == target.startMicroseconds {
                if let old = previousProcess, let then = previousProcessTime, now > then {
                    let cpuDelta = (current.user_ns &- old.user_ns) + (current.system_ns &- old.system_ns)
                    let wallDelta = now - then
                    samples.append(sample(sessionID, .processCPU, Double(cpuDelta) / Double(wallDelta) * 100, Double(wallDelta) / 1e9, "libproc proc_pid_rusage", "PID \(target.pid)"))
                }
                previousProcess = current; previousProcessTime = now
            } else {
                samples.append(sample(sessionID, .processCPU, nil, 0, "libproc proc_pid_rusage", "PID \(target.pid)", reason: "process exited or inaccessible"))
            }
        }
        return samples
    }
    public func memory(sessionID: UUID, enabled: Set<MetricID>) -> [MetricSample] {
        var samples: [MetricSample] = []
        var memory = FGMemory()
        if fg_memory(&memory) == 0 {
            let used = memory.active + memory.wired + memory.compressed
            if enabled.contains(.systemMemoryUsed) { samples.append(sample(sessionID, .systemMemoryUsed, Double(used), 0, "Mach host_statistics64", "system", estimated: true, boundary: "active+wired+compressed")) }
            if enabled.contains(.systemMemoryPercent) { samples.append(sample(sessionID, .systemMemoryPercent, memory.physical > 0 ? Double(used) / Double(memory.physical) * 100 : nil, 0, "Mach host_statistics64", "system", estimated: true, boundary: "active+wired+compressed / physical")) }
            if enabled.contains(.physicalMemory) { samples.append(sample(sessionID, .physicalMemory, Double(memory.physical), 0, "sysctl hw.memsize", "system")) }
            if enabled.contains(.swapUsed) { samples.append(sample(sessionID, .swapUsed, Double(memory.swap_used), 0, "sysctl vm.swapusage", "system")) }
        } else {
            for metric in [MetricID.systemMemoryUsed, .systemMemoryPercent, .physicalMemory, .swapUsed] where enabled.contains(metric) {
                samples.append(sample(sessionID, metric, nil, 0, "Mach host_statistics64 / sysctl", "system", reason: "memory query failed"))
            }
        }
        if enabled.contains(.processMemory) {
            var process = FGProcess()
            let valid = fg_process(target.pid, &process) == 0 && process.start_us == target.startMicroseconds
            samples.append(sample(sessionID, .processMemory, valid ? Double(process.footprint) : nil, 0, "libproc proc_pid_rusage", "PID \(target.pid)", reason: valid ? nil : "process exited or inaccessible", boundary: "physical footprint"))
        }
        return samples
    }
    public func slow(sessionID: UUID, enabled: Set<MetricID>) -> [MetricSample] {
        var samples: [MetricSample] = []
        if enabled.contains(.thermalState) {
            let value: Double = switch ProcessInfo.processInfo.thermalState { case .nominal: 0; case .fair: 1; case .serious: 2; case .critical: 3; @unknown default: 4 }
            samples.append(sample(sessionID, .thermalState, value, 0, "ProcessInfo.thermalState", "system"))
        }
        var battery = FGBattery()
        if fg_battery(&battery) == 0 {
            if enabled.contains(.batteryPercent) { samples.append(sample(sessionID, .batteryPercent, Double(battery.percent), 0, "IOKit AppleSmartBattery", "battery")) }
            if enabled.contains(.batteryPower) {
                let measured: Double? = battery.amperage_ma != 0 && battery.voltage_mv > 0 ? Double(battery.voltage_mv) * Double(battery.amperage_ma) / 1_000_000 : nil
                samples.append(sample(sessionID, .batteryPower, measured, 0, "IOKit AppleSmartBattery", "battery terminal", reason: measured == nil ? "no nonzero current reading" : nil, boundary: "battery voltage × instantaneous current"))
            }
        } else {
            for metric in [MetricID.batteryPercent, .batteryPower] where enabled.contains(metric) {
                samples.append(sample(sessionID, metric, nil, 0, "IOKit AppleSmartBattery", "battery", reason: "battery query unavailable"))
            }
        }
        return samples
    }
}
