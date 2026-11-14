import Foundation
import FrameGaugeSystem

enum CounterRate {
    static func calculate(previous: UInt64?, current: UInt64, elapsedNanoseconds: UInt64, multiplier: Double = 1) -> Double? {
        guard let previous, current >= previous, elapsedNanoseconds > 0 else { return nil }
        return Double(current - previous) * multiplier * 1e9 / Double(elapsedNanoseconds)
    }
}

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
    private var counters: [String: (value: UInt64, time: UInt64)] = [:]
    private var seenTemperatureSensors: Set<String> = []
    private let target: ProcessIdentity
    public init(target: ProcessIdentity) { self.target = target }
    private func sample(_ sessionID: UUID, _ metric: MetricID, _ value: Double?, _ window: Double, _ source: String, _ scope: String, estimated: Bool = false, reason: String? = nil, boundary: String? = nil) -> MetricSample {
        MetricSample(sessionID: sessionID, metric: metric, value: value, windowSeconds: window, source: source, scope: scope, boundary: boundary, estimated: estimated, validity: value == nil ? .unavailable : .valid, reason: reason)
    }
    private func counterSample(_ sessionID: UUID, _ metric: MetricID, _ value: UInt64, _ key: String, _ source: String, _ scope: String, multiplier: Double = 1) -> MetricSample {
        let now = DispatchTime.now().uptimeNanoseconds
        let old = counters.updateValue((value, now), forKey: key)
        guard let old, let rate = CounterRate.calculate(previous: old.value, current: value, elapsedNanoseconds: now - old.time, multiplier: multiplier) else {
            return sample(sessionID, metric, nil, 0, source, scope, reason: old == nil ? "waiting for second counter sample" : "counter reset")
        }
        let window = Double(now - old.time) / 1e9
        return sample(sessionID, metric, rate, window, source, scope)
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
                var busyTotal: UInt64 = 0; var allTotal: UInt64 = 0; var resetOccurred = false
                for index in current.indices {
                    let now = current[index]; let old = previousCPUs[index]
                    guard now.user >= old.user, now.system >= old.system, now.nice >= old.nice, now.idle >= old.idle else {
                        resetOccurred = true
                        if enabled.contains(.coreCPU) { samples.append(sample(sessionID, .coreCPU, nil, window, "Mach host_processor_info", "physical core \(index)", reason: "counter reset")) }
                        continue
                    }
                    let busy = (now.user - old.user) + (now.system - old.system) + (now.nice - old.nice)
                    let idle = now.idle - old.idle
                    busyTotal += busy; allTotal += busy + idle
                    if enabled.contains(.coreCPU), busy + idle > 0 {
                        samples.append(sample(sessionID, .coreCPU, Double(busy) / Double(busy + idle) * 100, window, "Mach host_processor_info", "physical core \(index)"))
                    }
                }
                if enabled.contains(.systemCPU) { samples.append(sample(sessionID, .systemCPU, !resetOccurred && allTotal > 0 ? Double(busyTotal) / Double(allTotal) * 100 : nil, window, "Mach host_processor_info", "system", reason: resetOccurred ? "core counter reset" : nil)) }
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
                    guard current.user_ns >= old.user_ns, current.system_ns >= old.system_ns else {
                        previousProcess = current; previousProcessTime = now
                        return samples + [sample(sessionID, .processCPU, nil, 0, "libproc proc_pid_rusage", "PID \(target.pid)", reason: "counter reset")]
                    }
                    let cpuDelta = (current.user_ns - old.user_ns) + (current.system_ns - old.system_ns)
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
            if enabled.contains(.memoryPressure) {
                samples.append(sample(sessionID, .memoryPressure, memory.has_pressure != 0 ? Double(memory.pressure) : nil, 0, "sysctl kern.memorystatus_vm_pressure_level", "system", reason: memory.has_pressure != 0 ? nil : "pressure level unavailable", boundary: "1 normal, 2 warning, 4 critical"))
            }
            if enabled.contains(.swapInRate) {
                samples.append(counterSample(sessionID, .swapInRate, memory.swapins, "swap.in", "Mach host_statistics64", "system", multiplier: Double(memory.page_bytes)))
            }
            if enabled.contains(.swapOutRate) {
                samples.append(counterSample(sessionID, .swapOutRate, memory.swapouts, "swap.out", "Mach host_statistics64", "system", multiplier: Double(memory.page_bytes)))
            }
        } else {
            for metric in [MetricID.systemMemoryUsed, .systemMemoryPercent, .physicalMemory, .swapUsed, .memoryPressure, .swapInRate, .swapOutRate] where enabled.contains(metric) {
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
        samples += deviceSamples(sessionID: sessionID, enabled: enabled)
        samples += ioSamples(sessionID: sessionID, enabled: enabled)
        samples += sensorSamples(sessionID: sessionID, enabled: enabled)
        if enabled.contains(.thermalState) {
            let value: Double = switch ProcessInfo.processInfo.thermalState { case .nominal: 0; case .fair: 1; case .serious: 2; case .critical: 3; @unknown default: 4 }
            samples.append(sample(sessionID, .thermalState, value, 0, "ProcessInfo.thermalState", "system"))
        }
        var battery = FGBattery()
        if fg_battery(&battery) == 0 {
            if enabled.contains(.batteryPercent) { samples.append(sample(sessionID, .batteryPercent, battery.has_percent != 0 ? Double(battery.percent) : nil, 0, "IOKit AppleSmartBattery", "battery", reason: battery.has_percent != 0 ? nil : "capacity unavailable")) }
            if enabled.contains(.onBattery) { samples.append(sample(sessionID, .onBattery, battery.has_connected != 0 ? (battery.connected == 0 ? 1 : 0) : nil, 0, "IOKit AppleSmartBattery.ExternalConnected", "battery", reason: battery.has_connected != 0 ? nil : "power source unavailable", boundary: "1 battery, 0 AC")) }
            if enabled.contains(.batteryCharging) { samples.append(sample(sessionID, .batteryCharging, battery.has_charging != 0 ? Double(battery.charging) : nil, 0, "IOKit AppleSmartBattery.IsCharging", "battery", reason: battery.has_charging != 0 ? nil : "charging state unavailable", boundary: "1 charging, 0 not charging")) }
            if enabled.contains(.batteryVoltage) { samples.append(sample(sessionID, .batteryVoltage, battery.has_voltage != 0 ? Double(battery.voltage_mv) : nil, 0, "IOKit AppleSmartBattery.Voltage", "battery", reason: battery.has_voltage != 0 ? nil : "voltage unavailable")) }
            if enabled.contains(.batteryCurrent) { samples.append(sample(sessionID, .batteryCurrent, battery.has_amperage != 0 ? Double(battery.amperage_ma) : nil, 0, "IOKit AppleSmartBattery.InstantAmperage", "battery", reason: battery.has_amperage != 0 ? nil : "current unavailable")) }
            if enabled.contains(.batteryPower) {
                let measured: Double? = battery.has_amperage != 0 && battery.has_voltage != 0 && battery.amperage_ma != 0 && battery.voltage_mv > 0 ? Double(battery.voltage_mv) * Double(battery.amperage_ma) / 1_000_000 : nil
                samples.append(sample(sessionID, .batteryPower, measured, 0, "IOKit AppleSmartBattery", "battery terminal", reason: measured == nil ? "no nonzero current reading" : nil, boundary: "battery voltage × instantaneous current"))
            }
        } else {
            for metric in [MetricID.batteryPercent, .batteryPower, .onBattery, .batteryCharging, .batteryVoltage, .batteryCurrent] where enabled.contains(metric) {
                samples.append(sample(sessionID, metric, nil, 0, "IOKit AppleSmartBattery", "battery", reason: "battery query unavailable"))
            }
        }
        return samples
    }
    private func deviceSamples(sessionID: UUID, enabled: Set<MetricID>) -> [MetricSample] {
        let requested: [MetricID] = [.gpuUtilization, .gpuRenderer, .gpuTiler, .gpuDriverMemory, .gpuFrequency]
        guard requested.contains(where: enabled.contains) else { return [] }
        var devices = [FGGPU](repeating: FGGPU(), count: 8)
        let count = Int(fg_gpu(&devices, Int32(devices.count)))
        guard count > 0 else {
            return requested.filter { enabled.contains($0) }.map { sample(sessionID, $0, nil, 0, "IOKit IOAccelerator.PerformanceStatistics", "system GPU", reason: "GPU statistics unavailable") }
        }
        var result: [MetricSample] = []
        for gpu in devices.prefix(count) {
            let name = withUnsafeBytes(of: gpu.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let source = "IOKit IOAccelerator.PerformanceStatistics"
            let scope = "system GPU: \(name)"
            if enabled.contains(.gpuUtilization) { result.append(sample(sessionID, .gpuUtilization, gpu.has_utilization != 0 && (0...100).contains(gpu.utilization) ? Double(gpu.utilization) : nil, 0, source + ".Device Utilization %", scope, reason: gpu.has_utilization != 0 ? nil : "field unavailable")) }
            if enabled.contains(.gpuRenderer) { result.append(sample(sessionID, .gpuRenderer, gpu.has_renderer != 0 && (0...100).contains(gpu.renderer) ? Double(gpu.renderer) : nil, 0, source + ".Renderer Utilization %", scope, reason: gpu.has_renderer != 0 ? nil : "field unavailable")) }
            if enabled.contains(.gpuTiler) { result.append(sample(sessionID, .gpuTiler, gpu.has_tiler != 0 && (0...100).contains(gpu.tiler) ? Double(gpu.tiler) : nil, 0, source + ".Tiler Utilization %", scope, reason: gpu.has_tiler != 0 ? nil : "field unavailable")) }
            if enabled.contains(.gpuDriverMemory) { result.append(sample(sessionID, .gpuDriverMemory, gpu.has_driver_memory != 0 ? Double(gpu.driver_memory) : nil, 0, source + ".In use system memory", scope, reason: gpu.has_driver_memory != 0 ? nil : "field unavailable", boundary: "driver allocation, not game VRAM")) }
            if enabled.contains(.gpuFrequency) { result.append(sample(sessionID, .gpuFrequency, gpu.has_clock != 0 ? Double(gpu.clock_mhz) : nil, 0, source + ".Core Clock(MHz)", scope, reason: gpu.has_clock != 0 ? nil : "GPU clock field unavailable")) }
        }
        return result
    }
    private func ioSamples(sessionID: UUID, enabled: Set<MetricID>) -> [MetricSample] {
        var result: [MetricSample] = []
        if enabled.contains(.processDiskRead) || enabled.contains(.processDiskWrite) {
            var process = FGProcess()
            let valid = fg_process(target.pid, &process) == 0 && process.start_us == target.startMicroseconds
            let scope = "PID \(target.pid), start \(target.startMicroseconds)"
            if enabled.contains(.processDiskRead) { result.append(valid ? counterSample(sessionID, .processDiskRead, process.disk_read_bytes, "process.disk.read", "libproc proc_pid_rusage.ri_diskio_bytesread", scope) : sample(sessionID, .processDiskRead, nil, 0, "libproc proc_pid_rusage", scope, reason: "process exited or inaccessible")) }
            if enabled.contains(.processDiskWrite) { result.append(valid ? counterSample(sessionID, .processDiskWrite, process.disk_write_bytes, "process.disk.write", "libproc proc_pid_rusage.ri_diskio_byteswritten", scope) : sample(sessionID, .processDiskWrite, nil, 0, "libproc proc_pid_rusage", scope, reason: "process exited or inaccessible")) }
        }
        if enabled.contains(.networkReceived) || enabled.contains(.networkSent) {
            var interfaces = [FGNetworkInterface](repeating: FGNetworkInterface(), count: 64)
            let count = Int(fg_network_interfaces(&interfaces, Int32(interfaces.count)))
            if count >= 0 {
                for item in interfaces.prefix(count) {
                    let name = withUnsafeBytes(of: item.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                    let scope = "network interface \(name)"
                    if enabled.contains(.networkReceived) { result.append(counterSample(sessionID, .networkReceived, item.received, "net.\(name).rx", "getifaddrs if_data.ifi_ibytes", scope)) }
                    if enabled.contains(.networkSent) { result.append(counterSample(sessionID, .networkSent, item.sent, "net.\(name).tx", "getifaddrs if_data.ifi_obytes", scope)) }
                }
            } else {
                for metric in [MetricID.networkReceived, .networkSent] where enabled.contains(metric) { result.append(sample(sessionID, metric, nil, 0, "getifaddrs", "network interface", reason: "interface query failed")) }
            }
        }
        if enabled.contains(.diskRead) || enabled.contains(.diskWrite) {
            var disks = [FGDisk](repeating: FGDisk(), count: 32)
            let count = Int(fg_disks(&disks, Int32(disks.count)))
            if count >= 0 {
                for disk in disks.prefix(count) {
                    let name = withUnsafeBytes(of: disk.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                    let scope = "storage driver \(name) #\(disk.registry_id)"
                    if enabled.contains(.diskRead) { result.append(disk.has_read != 0 ? counterSample(sessionID, .diskRead, disk.read_bytes, "disk.\(disk.registry_id).read", "IOKit IOBlockStorageDriver.Statistics.Bytes (Read)", scope) : sample(sessionID, .diskRead, nil, 0, "IOKit IOBlockStorageDriver", scope, reason: "read counter unavailable")) }
                    if enabled.contains(.diskWrite) { result.append(disk.has_write != 0 ? counterSample(sessionID, .diskWrite, disk.write_bytes, "disk.\(disk.registry_id).write", "IOKit IOBlockStorageDriver.Statistics.Bytes (Write)", scope) : sample(sessionID, .diskWrite, nil, 0, "IOKit IOBlockStorageDriver", scope, reason: "write counter unavailable")) }
                }
            } else {
                for metric in [MetricID.diskRead, .diskWrite] where enabled.contains(metric) { result.append(sample(sessionID, metric, nil, 0, "IOKit IOBlockStorageDriver", "storage driver", reason: "disk query failed")) }
            }
        }
        return result
    }
    public func processNetwork(sessionID: UUID, counters reading: ProcessNetworkCounters?) -> [MetricSample] {
        let scope = "PID \(target.pid), start \(target.startMicroseconds)"
        let source = "nettop -P -L 1 per-process cumulative bytes"
        guard let reading else {
            return [.processNetworkReceived, .processNetworkSent].map {
                sample(sessionID, $0, nil, 0, source, scope, reason: "nettop process row unavailable")
            }
        }
        return [
            counterSample(sessionID, .processNetworkReceived, reading.received, "process.net.rx", source, scope),
            counterSample(sessionID, .processNetworkSent, reading.sent, "process.net.tx", source, scope)
        ]
    }
    private func sensorSamples(sessionID: UUID, enabled: Set<MetricID>) -> [MetricSample] {
        var result: [MetricSample] = []
        if enabled.contains(.cpuEFrequency) || enabled.contains(.cpuPFrequency) || enabled.contains(.cpuFrequency) {
            var e = Double.nan, p = Double.nan, window = 0.0
            let status = fg_cpu_frequencies(&e, &p, &window)
            let source = "IOReport CPU Stats.Core Performance States + pmgr voltage-states"
            if enabled.contains(.cpuEFrequency) { result.append(sample(sessionID, .cpuEFrequency, status > 0 && e.isFinite && e > 0 ? e : nil, window, source, "system E-cluster", reason: status > 0 ? "E-cluster active residency unavailable" : "frequency sample unavailable", boundary: "mean frequency while active")) }
            if enabled.contains(.cpuPFrequency) { result.append(sample(sessionID, .cpuPFrequency, status > 0 && p.isFinite && p > 0 ? p : nil, window, source, "system P-cluster", reason: status > 0 ? "P-cluster active residency unavailable" : "frequency sample unavailable", boundary: "mean frequency while active")) }
            if enabled.contains(.cpuFrequency) {
                let combined = HardwareProfile.sysctlString("hw.model") == "Mac14,6" && e.isFinite && p.isFinite && e > 0 && p > 0 ? (4 * e + 8 * p) / 12 : nil
                result.append(sample(sessionID, .cpuFrequency, combined, window, source, "system CPU", estimated: true, reason: combined == nil ? "both cluster readings required" : nil, boundary: "4 E + 8 P core-count weighted active frequency; M2 Max only"))
            }
        }
        if enabled.contains(.cpuTemperature) || enabled.contains(.gpuTemperature) {
            var sensors = [FGTemperature](repeating: FGTemperature(), count: 128)
            let count = Int(fg_hid_temperatures(&sensors, Int32(sensors.count)))
            var foundCPU = false, foundGPU = false
            if count > 0 {
                for sensor in sensors.prefix(count) {
                    let name = withUnsafeBytes(of: sensor.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                    let metric: MetricID?
                    if name.hasPrefix("pACC MTR Temp") || name.hasPrefix("eACC MTR Temp") { metric = .cpuTemperature }
                    else if name.hasPrefix("GPU MTR Temp") { metric = .gpuTemperature }
                    else { metric = nil }
                    guard let metric, enabled.contains(metric), sensor.celsius >= 10, sensor.celsius <= 115 else { continue }
                    result.append(sample(sessionID, metric, sensor.celsius, 0, "IOHIDEventSystemClient temperature", "sensor \(name)"))
                    if metric == .cpuTemperature { foundCPU = true } else { foundGPU = true }
                }
            }
            for (metric, found, keys) in [(MetricID.cpuTemperature, foundCPU, ["Tp1h", "Tp1t", "Tp1p", "Tp1l", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j", "TC0D", "TC0E", "TC0F", "TC0P"]),
                                          (.gpuTemperature, foundGPU, ["Tg0f", "Tg0j", "TG0D", "TG0P"])] where enabled.contains(metric) && !found {
                var valueFound = false
                for key in keys {
                    var value = 0.0
                    if fg_smc_read(key, &value) == 0, (10...115).contains(value) {
                        result.append(sample(sessionID, metric, value, 0, "AppleSMC.\(key)", "sensor \(key)"))
                        seenTemperatureSensors.insert(key)
                        valueFound = true
                    } else if seenTemperatureSensors.contains(key) {
                        result.append(sample(sessionID, metric, nil, 0, "AppleSMC.\(key)", "sensor \(key)", reason: "sensor reading unavailable"))
                    }
                }
                if !valueFound { result.append(sample(sessionID, metric, nil, 0, "IOHIDEventSystemClient / AppleSMC", "system sensor", reason: "named temperature sensor unavailable")) }
            }
        }
        if enabled.contains(.fanRPM) {
            var rawCount = 0.0
            if fg_smc_read("FNum", &rawCount) == 0, rawCount.isFinite, (1...8).contains(rawCount) {
                for index in 0..<Int(rawCount) {
                    let key = "F\(index)Ac"
                    var value = 0.0
                    let available = fg_smc_read(key, &value) == 0 && (0...10000).contains(value)
                    result.append(sample(sessionID, .fanRPM, available ? value : nil, 0, "AppleSMC.\(key)", "fan \(index)", reason: available ? nil : "fan speed unavailable"))
                }
            } else {
                result.append(sample(sessionID, .fanRPM, nil, 0, "AppleSMC.FNum", "system fans", reason: "fan count unavailable"))
            }
        }
        if enabled.contains(.cpuSensorPower) || enabled.contains(.gpuSensorPower) {
            for metric in [MetricID.cpuSensorPower, .gpuSensorPower] where enabled.contains(metric) {
                result.append(sample(sessionID, metric, nil, 0, "AppleSMC / IOReport probe", "system subsystem", reason: "no power sensor passed delta, unit and load-response validation"))
            }
        }
        return result
    }
}
