import Foundation

// MARK: - Test conditions

/// Display-only localization for well-known game identities. It never changes
/// the stored session payload or the measured data.
public enum GameDisplayNames {
    public static func localized(_ name: String) -> String {
        switch name.lowercased() {
        case "zenlesszonezero", "zenless zone zero": return "绝区零"
        case "genshinimpact", "genshin impact", "yuanshen": return "原神"
        case "infinitynikki", "infinity nikki": return "无限暖暖"
        case "honkaistarrail", "honkai star rail": return "崩坏：星穹铁道"
        case "wutheringwaves", "wuthering waves": return "鸣潮"
        case "finder": return "访达"
        default: return name
        }
    }
}

/// A single condition field with its provenance. A value read from a bottle
/// path is `inferred`; a value typed by the user is `userConfirmed`; a value
/// that cannot be observed stays `unknown` and is never fabricated.
public struct ConditionField: Sendable, Hashable, Codable {
    public var value: String
    public var origin: FieldOrigin
    public var detail: String?

    public init(value: String = "", origin: FieldOrigin = .unknown, detail: String? = nil) {
        self.value = value; self.origin = origin; self.detail = detail
    }

    public var isEmpty: Bool { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// User-supplied condition corrections. Stored separately from the immutable
/// session payload so editing metadata cannot rewrite measured data.
public struct SessionConditionOverride: Codable, Sendable, Identifiable {
    public var sessionID: UUID
    public var gameName: String?
    public var gameVersion: String?
    public var runtimeVersion: String?
    public var backend: String?
    public var gameOutputResolution: String?
    public var internalRenderResolution: String?
    public var upscalingMode: String?
    public var frameGeneration: String?
    public var qualityPreset: String?
    public var testScene: String?
    public var notes: String?
    public var updatedAt: Date

    public var id: UUID { sessionID }

    public init(sessionID: UUID, gameName: String? = nil, gameVersion: String? = nil,
                runtimeVersion: String? = nil, backend: String? = nil,
                gameOutputResolution: String? = nil, internalRenderResolution: String? = nil,
                upscalingMode: String? = nil, frameGeneration: String? = nil,
                qualityPreset: String? = nil, testScene: String? = nil, notes: String? = nil,
                updatedAt: Date = Date()) {
        self.sessionID = sessionID; self.gameName = gameName; self.gameVersion = gameVersion
        self.runtimeVersion = runtimeVersion; self.backend = backend
        self.gameOutputResolution = gameOutputResolution; self.internalRenderResolution = internalRenderResolution
        self.upscalingMode = upscalingMode; self.frameGeneration = frameGeneration
        self.qualityPreset = qualityPreset; self.testScene = testScene; self.notes = notes
        self.updatedAt = updatedAt
    }

    public static func from(_ profile: TestConditionProfile, sessionID: UUID) -> SessionConditionOverride {
        SessionConditionOverride(
            sessionID: sessionID,
            gameName: profile.gameName.value,
            gameVersion: profile.gameVersion.value,
            runtimeVersion: profile.runtimeVersion.value,
            backend: profile.backend.value,
            gameOutputResolution: profile.gameOutputResolution.value,
            internalRenderResolution: profile.internalRenderResolution.value,
            upscalingMode: profile.upscalingMode.value,
            frameGeneration: profile.frameGeneration.value,
            qualityPreset: profile.qualityPreset.value,
            testScene: profile.scene.value,
            notes: profile.notes.value)
    }
}

public struct TestConditionProfile: Sendable {
    public let sessionID: UUID
    public let gameName: ConditionField
    public let gameVersion: ConditionField
    public let runtimeVersion: ConditionField
    public let backend: ConditionField
    public let gameOutputResolution: ConditionField
    public let internalRenderResolution: ConditionField
    public let upscalingMode: ConditionField
    public let frameGeneration: ConditionField
    public let qualityPreset: ConditionField
    public let scene: ConditionField
    public let notes: ConditionField
    public let chip: ConditionField
    public let macOSVersion: ConditionField
    public let memoryBytes: UInt64
    public let display: ConditionField

    public init(session: SessionRecord, override: SessionConditionOverride?) {
        let identity = session.gameIdentity
        let manual = override
        func choose(_ manualValue: String?, _ detected: String?, _ detectedOrigin: FieldOrigin,
                    detail: String? = nil) -> ConditionField {
            if let value = manualValue?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                return ConditionField(value: value, origin: .userConfirmed, detail: detail)
            }
            if let detected = detected?.trimmingCharacters(in: .whitespacesAndNewlines), !detected.isEmpty {
                return ConditionField(value: detected, origin: detectedOrigin, detail: detail)
            }
            return ConditionField(value: "", origin: .unknown)
        }
        sessionID = session.id
        let detectedGame = identity?.displayName ?? session.target.name
        gameName = choose(manual?.gameName, GameDisplayNames.localized(detectedGame),
                          identity?.confirmedByUser == true ? .userConfirmed : .inferred)
        gameVersion = choose(manual?.gameVersion, identity?.gameVersion ?? session.target.version,
                             identity?.gameVersion == nil && session.target.version == nil ? .unknown : .inferred)
        runtimeVersion = choose(manual?.runtimeVersion,
                                [identity?.crossoverAppName, identity?.crossoverAppVersion].compactMap { $0 }.joined(separator: " "),
                                .inferred)
        let inferredBackend = identity?.graphicsBackend
        let configuredBackend = session.configuration.conditions.graphicsBackend
        backend = choose(manual?.backend,
                         inferredBackend ?? (configuredBackend.isEmpty ? nil : configuredBackend),
                         inferredBackend == nil ? .userConfirmed : .inferred)
        gameOutputResolution = choose(manual?.gameOutputResolution, session.configuration.conditions.gameOutputResolution, .userConfirmed)
        internalRenderResolution = choose(manual?.internalRenderResolution, session.configuration.conditions.internalRenderResolution, .userConfirmed)
        upscalingMode = choose(manual?.upscalingMode, session.configuration.conditions.upscalingMode, .userConfirmed)
        frameGeneration = choose(manual?.frameGeneration, session.configuration.conditions.frameGeneration, .userConfirmed)
        qualityPreset = choose(manual?.qualityPreset, session.configuration.conditions.qualityPreset, .userConfirmed)
        scene = choose(manual?.testScene, nil, .unknown)
        notes = choose(manual?.notes, session.configuration.notes, .userConfirmed)
        chip = ConditionField(value: session.chip, origin: .detected)
        let parsed = SessionAnalyticsBuilder.parseMacOSVersion(session.system)
        macOSVersion = ConditionField(value: parsed?.version ?? "不可用",
                                      origin: parsed == nil ? .unknown : .detected,
                                      detail: parsed?.build.map { "Build \($0)" })
        memoryBytes = session.memoryBytes
        display = ConditionField(value: session.display, origin: .detected,
                                 detail: "桌面显示器模式；不代表游戏内输出分辨率")
    }

    /// Conditions that can differ between runs of the same game. Used by the
    /// comparison screen to explain why two results are not equal.
    public var comparisonFields: [(id: String, label: String, value: String)] {
        [
            ("game", "游戏", gameName.value),
            ("gameVersion", "游戏版本", gameVersion.value),
            ("runtime", "运行环境", runtimeVersion.value),
            ("backend", "图形后端", backend.value),
            ("output", "游戏输出分辨率", gameOutputResolution.value),
            ("internal", "内部渲染分辨率", internalRenderResolution.value),
            ("upscaling", "超分辨率", upscalingMode.value),
            ("frameGeneration", "插帧", frameGeneration.value),
            ("quality", "画质预设", qualityPreset.value),
            ("scene", "测试场景", scene.value),
            ("chip", "芯片", chip.value),
            ("macOS", "macOS", macOSVersion.value),
            ("display", "显示器", display.value)
        ]
    }
}

// MARK: - Benchmark groups

public struct BenchmarkGroup: Codable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var notes: String
    public var sessionIDs: [UUID]
    public let createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, notes: String = "", sessionIDs: [UUID], createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id; self.name = name; self.notes = notes; self.sessionIDs = sessionIDs
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}
