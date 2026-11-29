import Foundation

public enum FrameEvidenceLevel: String, Codable, Sendable {
    case completeFrames, trustedSegments, windowFPS, hardwareOnly, unassociated
    public var title: String {
        switch self {
        case .completeFrames: "完整可信逐帧"
        case .trustedSegments: "可信分段逐帧"
        case .windowFPS: "仅窗口 FPS"
        case .hardwareOnly: "仅硬件监测"
        case .unassociated: "无法关联游戏"
        }
    }
}

public struct HUDBatchEvidence: Codable, Sendable, Identifiable {
    public let version: Int
    public let id: UUID
    public let sessionID: UUID
    public let sourceID: String
    public let process: ProcessIdentity
    public let layerID: String?
    public let threadTag: String?
    public let fileNumber: UInt64?
    public let fileOffset: UInt64?
    public let ordinal: Int64?
    public let firstSequence: Int64
    public let frameCount: Int
    public let receivedAt: Date
    /// Added in v0.3.3; optional so v0.3.2 batches still decode.
    public let logPath: String?
    public let generation: Int?
    public let byteLength: Int?
    public let nativeLayerProof: NativeHUDLayerProof?

    public init(batch: HUDFrameBatch, sessionID: UUID, sourceID: String, process: ProcessIdentity,
                nativeLayerProof: NativeHUDLayerProof? = nil) {
        version = 2; id = batch.id; self.sessionID = sessionID; self.sourceID = sourceID
        self.process = process; layerID = batch.layerID; threadTag = batch.threadTag
        fileNumber = batch.fileNumber; fileOffset = batch.fileOffset; ordinal = batch.ordinal
        firstSequence = batch.firstSequence; frameCount = batch.intervalsMS.count; receivedAt = batch.loggedAt
        logPath = batch.logPath; generation = batch.generation
        byteLength = batch.provenance.byteLength == 0 ? nil : batch.provenance.byteLength
        self.nativeLayerProof = nativeLayerProof
    }
    public var hasFileLocation: Bool { fileNumber != nil && fileOffset != nil }
}

/// One physical log file generation observed during a session. A rotation
/// creates a new row instead of overwriting the previous inode.
public struct HUDLogSource: Codable, Sendable, Identifiable {
    public let id: UUID
    public let sessionID: UUID
    public let path: String?
    public let fileNumber: UInt64?
    public let generation: Int?
    public let firstOffset: UInt64?
    public let firstOrdinal: Int64?
    public let observedAt: Date
    public init(sessionID: UUID, path: String?, fileNumber: UInt64?, generation: Int?, firstOffset: UInt64?,
                firstOrdinal: Int64?, observedAt: Date = Date()) {
        id = UUID(); self.sessionID = sessionID; self.path = path; self.fileNumber = fileNumber
        self.generation = generation; self.firstOffset = firstOffset; self.firstOrdinal = firstOrdinal; self.observedAt = observedAt
    }
}

public struct VerifiedFrameSegment: Codable, Sendable, Identifiable {
    public let id: UUID
    public let firstFrameID: UUID
    public let lastFrameID: UUID
    public let firstSequence: Int64
    public let lastSequence: Int64
    public let batchCount: Int
    public let statistics: FrameStatistics
    public init(frames: [FrameSample], batchCount: Int, statistics: FrameStatistics) {
        let first = frames[0], last = frames[frames.count - 1]
        id = first.id; firstFrameID = first.id; lastFrameID = last.id
        firstSequence = first.sequence; lastSequence = last.sequence
        self.batchCount = batchCount; self.statistics = statistics
    }
}

public struct FrameAnalysisResult: Codable, Sendable {
    static let currentVersion = 3

    public let version: Int
    public let level: FrameEvidenceLevel
    public let sourceID: String?
    public let process: ProcessIdentity
    public let layerID: String?
    public let verifiedLayerIDs: [String]?
    public let totalFrames: Int
    public let eligibleFrames: Int
    public let coverage: Double?
    public let exclusions: [String: Int]
    public let boundaries: [String: Int]
    public let reason: String?
    public let fullStatistics: FrameStatistics?
    public let segments: [VerifiedFrameSegment]

    public var layerDescription: String? {
        if let verifiedLayerIDs, verifiedLayerIDs.count > 1 {
            return "\(verifiedLayerIDs.count) 个已验证 Metal 图层配置"
        }
        return layerID
    }

    public init(level: FrameEvidenceLevel, sourceID: String?, process: ProcessIdentity, layerID: String?,
                totalFrames: Int, eligibleFrames: Int, exclusions: [String: Int], boundaries: [String: Int], reason: String?,
                fullStatistics: FrameStatistics?, segments: [VerifiedFrameSegment], verifiedLayerIDs: [String]? = nil) {
        version = Self.currentVersion; self.level = level; self.sourceID = sourceID; self.process = process
        self.layerID = layerID; self.totalFrames = totalFrames; self.eligibleFrames = eligibleFrames
        self.verifiedLayerIDs = verifiedLayerIDs
        coverage = totalFrames > 0 ? Double(eligibleFrames) / Double(totalFrames) : nil
        self.exclusions = exclusions; self.boundaries = boundaries
        self.reason = reason; self.fullStatistics = fullStatistics
        self.segments = segments
    }
}

public enum FrameAnalyzer {
    static func missingHUDReason(for process: ProcessIdentity) -> String {
        if process.environment == "native" { return "本次未采集到原生游戏进程的 Metal HUD 逐帧日志" }
        return "没有目标进程的 HUD 逐帧记录（未附加 .cxlog，或日志中没有该 PID 的 metal-HUD 行）"
    }

    private struct SequenceKey: Hashable {
        let source: String
        let process: String
        let epoch: Int
        let sequence: Int64
    }

    public static func eligibility(session: SessionRecord, frames: [FrameSample]) -> [UUID: UUID] {
        let analysis = analyze(session: session, frames: frames)
        let positions = Dictionary(uniqueKeysWithValues: frames.enumerated().map { ($0.element.id, $0.offset) })
        var result: [UUID: UUID] = [:]
        for segment in analysis.segments {
            guard let first = positions[segment.firstFrameID], let last = positions[segment.lastFrameID], first <= last else { continue }
            for frame in frames[first...last] { result[frame.id] = segment.id }
        }
        return result
    }

    /// Frames must arrive in log order. SQLite readers use insertion rowid, not
    /// sequence order, so a reset or reordered batch cannot be hidden by sorting.
    public static func analyze(session: SessionRecord, frames: [FrameSample], samples: [MetricSample] = []) -> FrameAnalysisResult {
        let relevant = frames.filter { $0.sessionID == session.id }
        let sources = Set(relevant.map(\.sourceID))
        let namedLayer = session.verifiedFrameLayer?.trimmingCharacters(in: .whitespacesAndNewlines)
        var verifiedLayers = Set(namedLayer.flatMap { $0.isEmpty ? nil : [$0] } ?? [])
        if session.target.environment == "native", sources == [FrameStatisticsEngine.hudSourceID] {
            verifiedLayers.formUnion(session.verifiedNativeFrameLayers ?? [])
        }
        let layer = verifiedLayers.count == 1 ? verifiedLayers.first : nil
        let multipleLayers = verifiedLayers.count > 1 ? verifiedLayers.sorted() : nil
        var exclusions: [String: Int] = [:]
        var boundaries: [String: Int] = [:]
        func fallback(_ reason: String) -> FrameAnalysisResult {
            let level: FrameEvidenceLevel = samples.contains(where: { $0.metric == .fps && $0.validity == .valid && $0.value != nil })
                ? .windowFPS : (ProcessCatalog.stillRunning(session.target) || !samples.isEmpty ? .hardwareOnly : .unassociated)
            return FrameAnalysisResult(level: level, sourceID: relevant.first?.sourceID, process: session.target,
                                       layerID: layer, totalFrames: relevant.count, eligibleFrames: 0,
                                       exclusions: exclusions, boundaries: boundaries, reason: reason, fullStatistics: nil, segments: [],
                                       verifiedLayerIDs: multipleLayers)
        }
        guard !relevant.isEmpty else { return fallback(missingHUDReason(for: session.target)) }
        guard sources.count == 1, let source = sources.first else { return fallback("逐帧来源混合") }
        guard source == FrameStatisticsEngine.hudSourceID || source == FrameStatisticsEngine.crossOverHUDSourceID else {
            return fallback("来源不是经过识别的 Metal HUD 逐帧日志")
        }
        guard relevant.allSatisfy({ $0.process.id == session.target.id }) else { return fallback("PID 启动实例不一致") }
        guard !verifiedLayers.isEmpty else { return fallback("图层未验证，无法生成可靠的逐帧统计") }
        // A permanent layer-identity failure cannot be repaired by number continuity.
        if let blocked = session.frameStatisticsUnavailableReason,
           blocked.contains("图层") { return fallback(blocked) }

        let groups = Dictionary(grouping: relevant, by: { SequenceKey(source: $0.sourceID, process: $0.process.id,
                                                                       epoch: $0.epoch, sequence: $0.sequence) })
        let conflicted = Set(groups.values.filter { $0.count > 1 }.flatMap { $0.map(\.id) })
        var runs: [[FrameSample]] = []
        var current: [FrameSample] = []
        func finish() { if !current.isEmpty { runs.append(current); current = [] } }
        for frame in relevant {
            var exclusion: String?
            if frame.layerID.map(verifiedLayers.contains) != true { exclusion = "未验证或变化的图层" }
            else if conflicted.contains(frame.id) { exclusion = "重复或冲突序号" }
            else if frame.validity != .valid || !(frame.presentIntervalMS?.isFinite ?? false) || (frame.presentIntervalMS ?? 0) <= 0 {
                exclusion = frame.reason ?? "无效帧"
            }
            if let exclusion {
                exclusions[exclusion, default: 0] += 1; finish(); continue
            }
            if let previous = current.last {
                let newBatch = frame.batchID != previous.batchID
                let boundary: Bool
                let layerChanged = frame.layerID != previous.layerID
                if layerChanged || frame.epoch != previous.epoch {
                    boundary = true
                } else if !newBatch {
                    boundary = frame.sequence != previous.sequence + 1
                } else {
                    // HUD lines can leave a few frames between batches at less
                    // than 60 FPS. A small forward gap is a batch seam, not a
                    // reason to discard the surrounding seconds. A reset or a
                    // large gap still cuts the segment.
                    let smallForwardGap = frame.sequence > previous.sequence &&
                        frame.sequence <= previous.sequence + 5
                    boundary = !smallForwardGap ||
                        frame.logBatchTime < previous.logBatchTime ||
                        (frame.batchOrdinal != nil && previous.batchOrdinal != nil &&
                         frame.batchOrdinal != previous.batchOrdinal! + 1) ||
                        (frame.logFileNumber != nil && previous.logFileNumber != nil &&
                         frame.logFileNumber != previous.logFileNumber) ||
                        (frame.logFileNumber == previous.logFileNumber &&
                         frame.logFileOffset != nil && previous.logFileOffset != nil &&
                         frame.logFileOffset! <= previous.logFileOffset!)
                }
                if boundary {
                    boundaries[layerChanged ? "Metal 图层配置变化" : "序号、批次或日志文件边界", default: 0] += 1
                    finish()
                }
            }
            current.append(frame)
        }
        finish()
        var segments: [VerifiedFrameSegment] = []
        var qualifiedIDs: Set<UUID> = []
        for run in runs {
            let batchKeys = Set(run.map { $0.batchID?.uuidString ?? String($0.logBatchTime.timeIntervalSince1970) })
            guard run.count >= 60, batchKeys.count >= 2,
                  let statistics = FrameStatisticsEngine.calculate(run, longThresholdMS: session.longFrameThresholdMS ?? 33.33) else {
                exclusions["不足两个连续批次或 60 帧", default: 0] += run.count
                continue
            }
            segments.append(VerifiedFrameSegment(frames: run, batchCount: batchKeys.count, statistics: statistics))
            qualifiedIDs.formUnion(run.map(\.id))
        }
        let eligible = qualifiedIDs.count
        let full = segments.count == 1 && eligible == relevant.count ? segments[0].statistics : nil
        let level: FrameEvidenceLevel = full != nil ? .completeFrames : (segments.isEmpty
            ? (samples.contains(where: { $0.metric == .fps && $0.validity == .valid && $0.value != nil }) ? .windowFPS : .hardwareOnly)
            : .trustedSegments)
        let reason: String? = full != nil ? nil : (segments.isEmpty ? "没有跨两个连续 HUD 批次且达到 60 帧的可信区间" : "存在序号或图层边界，仅提供分段统计")
        return FrameAnalysisResult(level: level, sourceID: source, process: session.target, layerID: layer,
                                   totalFrames: relevant.count, eligibleFrames: eligible, exclusions: exclusions, boundaries: boundaries,
                                   reason: reason, fullStatistics: full, segments: segments, verifiedLayerIDs: multipleLayers)
    }
}
