import Foundation
import FrameGaugeSystem

/// Reads the launch arguments and environment of a running process. This is a
/// read-only sysctl copy; FrameGauge never writes into the target process.
public enum ProcessLaunchProbe {
    public static func launchInfo(pid: Int32, capacity: Int = 262_144) -> ProcessLaunchInfo? {
        guard capacity > 8 else { return nil }
        var buffer = [CChar](repeating: 0, count: capacity)
        let size = fg_process_arguments(pid, &buffer, Int32(capacity))
        guard size > 8 else { return nil }
        return parse(Data(buffer.prefix(Int(size)).map { UInt8(bitPattern: $0) }))
    }

    /// Layout returned by `KERN_PROCARGS2`: `argc`, executable path, NUL
    /// padding, then `argc` arguments followed by environment entries.
    static func parse(_ data: Data) -> ProcessLaunchInfo? {
        guard data.count > 4 else { return nil }
        let argc = Int(data[data.startIndex..<data.startIndex.advanced(by: 4)].withUnsafeBytes { $0.load(as: Int32.self) })
        var strings: [String] = []
        var current = Data()
        var index = data.startIndex.advanced(by: 4)
        while index < data.endIndex {
            let byte = data[index]
            if byte == 0 {
                if !current.isEmpty {
                    strings.append(String(decoding: current, as: UTF8.self))
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(byte)
            }
            index = data.index(after: index)
        }
        if !current.isEmpty { strings.append(String(decoding: current, as: UTF8.self)) }
        guard !strings.isEmpty else { return nil }
        let argumentCount = min(max(argc, 1), strings.count)
        let arguments = Array(strings.prefix(argumentCount))
        var environment: [String: String] = [:]
        for entry in strings.dropFirst(argumentCount) {
            guard let separator = entry.firstIndex(of: "="), separator != entry.startIndex else { continue }
            environment[String(entry[..<separator])] = String(entry[entry.index(after: separator)...])
        }
        return ProcessLaunchInfo(arguments: arguments, environment: environment)
    }
}

/// Reports a graphics backend only when it can name the evidence. Missing
/// evidence stays "未识别" rather than being guessed from the bottle name.
public enum GraphicsBackendProbe {
    public static func backend(pid: Int32, launch: ProcessLaunchInfo?) -> String? {
        if let explicit = launch?.environment["CX_GRAPHICS_BACKEND"] ?? launch?.environment["FRAMEGAUGE_GRAPHICS_BACKEND"],
           !explicit.isEmpty { return explicit }
        return loadedLibraries(pid: pid)
    }

    static func loadedLibraries(pid: Int32, timeout: TimeInterval = 3) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-p", String(pid), "-F", "n"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning { process.terminate() }
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? nil
        guard let data, let text = String(data: data, encoding: .utf8) else { return nil }
        let names = text.split(separator: "\n").filter { $0.hasPrefix("n") }.map { $0.dropFirst() }
        func contains(_ needle: String) -> Bool { names.contains { $0.localizedCaseInsensitiveContains(needle) } }
        if contains("D3DMetal") { return "D3DMetal" }
        if contains("dxvk") { return "DXVK" }
        if contains("MoltenVK") { return "MoltenVK" }
        return nil
    }
}

public enum GameIdentityProbe {
    /// Resolves identity for a running process using a single launch probe.
    public static func resolve(process: ProcessIdentity, launch: ProcessLaunchInfo? = nil,
                               detectBackend: Bool = false) -> GameIdentity {
        let info = launch ?? ProcessLaunchProbe.launchInfo(pid: process.pid)
        let backend = detectBackend ? GraphicsBackendProbe.backend(pid: process.pid, launch: info) : nil
        return GameIdentityResolver.resolve(process: process, launch: info,
                                            bundleVersion: process.version, backend: backend)
    }
}
