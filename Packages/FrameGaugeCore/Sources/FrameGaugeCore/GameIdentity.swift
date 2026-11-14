import Foundation

/// A stable, human-readable game label that survives PID changes, process
/// renames and bottle relocation. Process identity stays in `ProcessIdentity`.
public enum GameIdentitySource: String, Codable, Sendable {
    case wineExecutable, nativeBundle, userConfirmed, unresolved
    public var title: String {
        switch self {
        case .wineExecutable: "Wine 可执行文件"
        case .nativeBundle: "macOS App 包"
        case .userConfirmed: "用户确认"
        case .unresolved: "未解析"
        }
    }
}

public enum IdentityConfidence: String, Codable, Sendable {
    case verified, inferred, userConfirmed, unknown
    public var title: String {
        switch self {
        case .verified: "已验证"
        case .inferred: "据启动参数推断"
        case .userConfirmed: "用户确认"
        case .unknown: "未知"
        }
    }
}

public struct GameIdentity: Codable, Sendable, Hashable {
    public let key: String
    public let displayName: String
    public let platform: String
    public let windowsExecutable: String?
    public let nativeBundleID: String?
    public let nativeExecutablePath: String?
    public let crossoverAppName: String?
    public let crossoverAppVersion: String?
    public let bottleName: String?
    public let bottlePath: String?
    public let graphicsBackend: String?
    public let gameVersion: String?
    public let source: GameIdentitySource
    public let confidence: IdentityConfidence
    public let confirmedByUser: Bool
    public let evidence: [String]

    public init(key: String, displayName: String, platform: String, windowsExecutable: String?, nativeBundleID: String?,
                nativeExecutablePath: String?, crossoverAppName: String?, crossoverAppVersion: String?,
                bottleName: String?, bottlePath: String?, graphicsBackend: String?, gameVersion: String?,
                source: GameIdentitySource, confidence: IdentityConfidence, confirmedByUser: Bool, evidence: [String]) {
        self.key = key; self.displayName = displayName; self.platform = platform
        self.windowsExecutable = windowsExecutable; self.nativeBundleID = nativeBundleID
        self.nativeExecutablePath = nativeExecutablePath
        self.crossoverAppName = crossoverAppName; self.crossoverAppVersion = crossoverAppVersion
        self.bottleName = bottleName; self.bottlePath = bottlePath
        self.graphicsBackend = graphicsBackend; self.gameVersion = gameVersion
        self.source = source; self.confidence = confidence; self.confirmedByUser = confirmedByUser
        self.evidence = evidence
    }

    public var summary: String {
        var parts: [String] = [displayName]
        if let windowsExecutable { parts.append(windowsExecutable) }
        if let bottleName { parts.append("Bottle \(bottleName)") }
        if let graphicsBackend { parts.append(graphicsBackend) }
        parts.append(confidence.title)
        return parts.joined(separator: " · ")
    }

    /// Applies a user-confirmed name without changing the stable key, so later
    /// launches of the same game keep the same label.
    public func renamed(_ name: String) -> GameIdentity {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return self }
        return GameIdentity(key: key, displayName: trimmed, platform: platform, windowsExecutable: windowsExecutable,
                            nativeBundleID: nativeBundleID, nativeExecutablePath: nativeExecutablePath,
                            crossoverAppName: crossoverAppName, crossoverAppVersion: crossoverAppVersion,
                            bottleName: bottleName, bottlePath: bottlePath, graphicsBackend: graphicsBackend,
                            gameVersion: gameVersion, source: .userConfirmed, confidence: .userConfirmed,
                            confirmedByUser: true, evidence: evidence + ["Display name confirmed by user"])
    }

    public func withBackend(_ backend: String?) -> GameIdentity {
        guard let backend, !backend.isEmpty else { return self }
        return GameIdentity(key: key, displayName: displayName, platform: platform, windowsExecutable: windowsExecutable,
                            nativeBundleID: nativeBundleID, nativeExecutablePath: nativeExecutablePath,
                            crossoverAppName: crossoverAppName, crossoverAppVersion: crossoverAppVersion,
                            bottleName: bottleName, bottlePath: bottlePath, graphicsBackend: backend,
                            gameVersion: gameVersion, source: source, confidence: confidence,
                            confirmedByUser: confirmedByUser, evidence: evidence + ["Graphics backend observed at launch"])
    }
}

public struct ProcessLaunchInfo: Sendable {
    public let arguments: [String]
    public let environment: [String: String]
    public init(arguments: [String], environment: [String: String]) {
        self.arguments = arguments; self.environment = environment
    }
    /// The leading argument is the loader itself; later ones describe the app.
    public var launchArguments: [String] { arguments.count > 1 ? Array(arguments.dropFirst()) : arguments }
}

public enum GameIdentityResolver {
    /// Pure resolution from observable launch data. System probes are kept
    /// outside so this can be exercised with synthetic wine/native inputs.
    public static func resolve(process: ProcessIdentity, launch: ProcessLaunchInfo?, bundleVersion: String?,
                               backend: String? = nil) -> GameIdentity {
        let path = process.path
        let evidence: [String] = ["process path: \(path)"]
        if let wine = wineIdentity(process: process, launch: launch, backend: backend) { return wine }
        return nativeIdentity(process: process, bundleVersion: bundleVersion, backend: backend, evidence: evidence)
    }

    private static func wineIdentity(process: ProcessIdentity, launch: ProcessLaunchInfo?, backend: String?) -> GameIdentity? {
        let candidates = executableCandidates(process: process, launch: launch)
        guard let exe = preferredExecutable(from: candidates, processName: process.name) else { return nil }
        let bottle = bottleInfo(exePath: exe, launch: launch)
        var evidence = ["windows executable: \(exe)"]
        if let bottleName = bottle.name { evidence.append("bottle: \(bottleName)") }
        if let prefix = bottle.path { evidence.append("WINEPREFIX: \(prefix)") }
        let relative = bottle.driveRelative ?? exe
        let normalizedRelative = relative.replacingOccurrences(of: "\\", with: "/")
        let stem = (normalizedRelative as NSString).lastPathComponent
            .replacingOccurrences(of: ".exe", with: "", options: .caseInsensitive)
        let crossover = crossoverApp(processPath: process.path)
        if let crossover { evidence.append("CrossOver app: \(crossover.name) \(crossover.version ?? "")") }
        // The bottle name, not its absolute path, keeps the key stable when a
        // bottle is moved or restored elsewhere.
        let key = "wine:\(bottle.name?.lowercased() ?? "unknown"):\(relative.lowercased())"
        return GameIdentity(key: key, displayName: stem, platform: "windows", windowsExecutable: relative,
                            nativeBundleID: nil, nativeExecutablePath: nil,
                            crossoverAppName: crossover?.name, crossoverAppVersion: crossover?.version,
                            bottleName: bottle.name, bottlePath: bottle.path,
                            graphicsBackend: backend, gameVersion: nil,
                            source: .wineExecutable, confidence: .inferred, confirmedByUser: false, evidence: evidence)
    }

    private static func nativeIdentity(process: ProcessIdentity, bundleVersion: String?, backend: String?, evidence: [String]) -> GameIdentity {
        let bundleID = process.bundleID
        let key = "mac:\(bundleID ?? process.path)"
        return GameIdentity(key: key, displayName: process.name, platform: "macos", windowsExecutable: nil,
                            nativeBundleID: bundleID, nativeExecutablePath: process.path,
                            crossoverAppName: nil, crossoverAppVersion: nil, bottleName: nil, bottlePath: nil,
                            graphicsBackend: backend, gameVersion: process.version ?? bundleVersion,
                            source: bundleID == nil ? .unresolved : .nativeBundle,
                            confidence: bundleID == nil ? .unknown : .verified,
                            confirmedByUser: false, evidence: evidence)
    }

    /// Wine launchers keep the game executable in the argument list; some
    /// helpers put it in the process path instead. The last `.exe` wins because
    /// wrappers prepend their own loader paths.
    static func executableCandidates(process: ProcessIdentity, launch: ProcessLaunchInfo?) -> [String] {
        var values: [String] = []
        if process.path.lowercased().hasSuffix(".exe") { values.append(process.path) }
        if let launch {
            for argument in launch.launchArguments where argument.lowercased().hasSuffix(".exe") {
                values.append(argument)
            }
        }
        return values
    }

    /// CrossOver copies launchers into `winetemp-*` and may expose a browser
    /// helper as the OS process path while the game executable sits in argv.
    /// Prefer the stable, non-temporary Windows path so the key survives
    /// relaunches. Nothing is rewritten: the chosen path is stored verbatim.
    static func preferredExecutable(from candidates: [String], processName: String) -> String? {
        guard !candidates.isEmpty else { return nil }
        func basename(_ path: String) -> String {
            let normalized = path.replacingOccurrences(of: "\\", with: "/")
            return (normalized as NSString).lastPathComponent.lowercased()
        }
        let named = candidates.filter { basename($0) == processName.lowercased() }
        let nonTemp = candidates.filter {
            let lower = $0.lowercased()
            return !lower.contains("/winetemp-") && !lower.contains("\\winetemp-") && !lower.contains("\\temp\\")
        }
        if let match = nonTemp.last(where: { basename($0) == processName.lowercased() }) { return match }
        if let drive = nonTemp.last(where: { $0.lowercased().contains("/drive_c/") }) { return drive }
        if let stable = nonTemp.last { return stable }
        return named.last ?? candidates.last
    }

    struct BottleInfo { let name: String?; let path: String?; let driveRelative: String? }

    static func bottleInfo(exePath: String, launch: ProcessLaunchInfo?) -> BottleInfo {
        var prefix = launch?.environment["WINEPREFIX"]
        if prefix?.isEmpty == true { prefix = nil }
        var bottleName: String?
        var bottlePath = prefix
        var relative: String?
        if let range = exePath.range(of: "/drive_c/") {
            relative = String(exePath[range.upperBound...])
            let root = String(exePath[..<range.lowerBound])
            if bottlePath == nil { bottlePath = root }
        }
        if let prefix {
            bottleName = URL(fileURLWithPath: prefix).lastPathComponent
            if bottlePath == nil { bottlePath = prefix }
        }
        if bottleName == nil, let root = bottlePath {
            bottleName = wineBottleName(for: root)
        }
        if relative == nil, let prefix, exePath.hasPrefix(prefix) {
            let tail = String(exePath.dropFirst(prefix.count))
            relative = tail.hasPrefix("/drive_c/") ? String(tail.dropFirst("/drive_c/".count)) : tail
        }
        return BottleInfo(name: bottleName, path: bottlePath, driveRelative: relative)
    }

    private static func wineBottleName(for path: String) -> String? {
        if let range = path.range(of: "/Bottles/") {
            let tail = path[range.upperBound...]
            return tail.split(separator: "/").first.map(String.init)
        }
        return URL(fileURLWithPath: path).lastPathComponent.isEmpty ? nil : URL(fileURLWithPath: path).lastPathComponent
    }

    static func crossoverApp(processPath: String) -> (name: String, version: String?)? {
        guard let range = processPath.range(of: ".app/", options: .backwards) else { return nil }
        let appPath = String(processPath[..<range.lowerBound]) + ".app"
        let name = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
        guard name.localizedCaseInsensitiveContains("CrossOver") else { return nil }
        let bundle = Bundle(path: appPath)
        return (name, bundle?.infoDictionary?["CFBundleShortVersionString"] as? String)
    }
}
