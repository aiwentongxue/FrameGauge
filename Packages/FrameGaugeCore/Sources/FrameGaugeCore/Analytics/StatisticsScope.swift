import Foundation

// MARK: - Statistics scope

/// The statistical population a number was computed from. A value is never
/// allowed to travel without this label: `59.54 FPS` from a 531-frame trusted
/// segment is not `59.54 FPS` for a 99-second session.
public enum StatisticsScopeKind: String, Codable, Sendable, CaseIterable {
    case fullSession
    case verifiedSegment
    case selectedRange
    case aggregateWindow
    case unavailable

    public var title: String {
        switch self {
        case .fullSession: "完整可信会话"
        case .verifiedSegment: "可信分段"
        case .selectedRange: "用户选区"
        case .aggregateWindow: "窗口聚合"
        case .unavailable: "不可用"
        }
    }

    /// Frame-derived scopes may produce frame time and Low FPS. Window FPS
    /// may not: a one-second aggregate has no per-frame tail.
    public var isFrameDerived: Bool {
        switch self {
        case .fullSession, .verifiedSegment, .selectedRange: true
        case .aggregateWindow, .unavailable: false
        }
    }

    public var isCompleteSession: Bool { self == .fullSession }
}

public struct StatisticsScope: Codable, Sendable, Hashable {
    public let kind: StatisticsScopeKind
    public let sessionID: UUID
    public let segmentID: UUID?
    public let label: String
    public let detail: String
    public let frameCount: Int?
    public let durationSeconds: Double?
    public let firstSequence: Int64?
    public let lastSequence: Int64?

    public init(kind: StatisticsScopeKind, sessionID: UUID, segmentID: UUID? = nil, label: String,
                detail: String, frameCount: Int? = nil, durationSeconds: Double? = nil,
                firstSequence: Int64? = nil, lastSequence: Int64? = nil) {
        self.kind = kind
        self.sessionID = sessionID
        self.segmentID = segmentID
        self.label = label
        self.detail = detail
        self.frameCount = frameCount
        self.durationSeconds = durationSeconds
        self.firstSequence = firstSequence
        self.lastSequence = lastSequence
    }

    public static func unavailable(sessionID: UUID, reason: String) -> StatisticsScope {
        StatisticsScope(kind: .unavailable, sessionID: sessionID, label: "不可用", detail: reason)
    }

    public var fingerprint: String {
        "\(kind.rawValue)|\(segmentID?.uuidString ?? "session")|\(firstSequence.map(String.init) ?? "-")|\(lastSequence.map(String.init) ?? "-")"
    }

    public var shortLabel: String {
        switch kind {
        case .fullSession: "完整会话"
        case .verifiedSegment: segmentID == nil ? "可信分段" : label
        case .selectedRange: label
        case .aggregateWindow: "窗口 FPS"
        case .unavailable: "不可用"
        }
    }

    /// Two values may be placed side by side only if their scopes are
    /// equivalent. A segment scope is never equal to a full-session scope.
    public func isDirectlyComparable(to other: StatisticsScope) -> Bool {
        kind == other.kind && segmentID == other.segmentID
            && firstSequence == other.firstSequence && lastSequence == other.lastSequence
    }
}

// MARK: - Data quality

public struct DataQualityReport: Codable, Sendable {
    public let totalFrames: Int
    public let eligibleFrames: Int
    public let excludedFrames: Int
    /// Eligible frames / raw frames. Deliberately named as a *frame ratio*;
    /// this is not a time coverage and must never be labelled one.
    public let eligibleFrameRatio: Double?
    public let segmentCount: Int
    public let batchCount: Int
    public let missingSequenceCount: Int?
    public let exclusions: [String: Int]
    public let boundaries: [String: Int]
    public let layerVerified: Bool
    public let layerName: String?
    public let dataSource: String?
    public let unavailableReason: String?
    public let lowTailSampleCount: Int?
    public let notes: [String]

    public init(analysis: FrameAnalysisResult, batchCount: Int) {
        totalFrames = analysis.totalFrames
        eligibleFrames = analysis.eligibleFrames
        excludedFrames = max(0, analysis.totalFrames - analysis.eligibleFrames)
        eligibleFrameRatio = analysis.totalFrames > 0 ? Double(analysis.eligibleFrames) / Double(analysis.totalFrames) : nil
        segmentCount = analysis.segments.count
        self.batchCount = batchCount
        let full = analysis.fullStatistics
        let longest = analysis.segments.max { $0.statistics.validCount < $1.statistics.validCount }?.statistics
        missingSequenceCount = (full ?? longest)?.missingSequenceCount
        exclusions = analysis.exclusions
        boundaries = analysis.boundaries
        layerVerified = analysis.layerDescription != nil
        layerName = analysis.layerDescription
        dataSource = analysis.sourceID
        unavailableReason = analysis.totalFrames == 0 && analysis.process.environment == "native"
            ? FrameAnalyzer.missingHUDReason(for: analysis.process) : analysis.reason
        let tail = (full ?? longest).map { max(1, Int(ceil(Double($0.validCount) * 0.01))) }
        lowTailSampleCount = tail
        var notes: [String] = []
        if analysis.level != .completeFrames, analysis.totalFrames > 0 {
            notes.append("合格帧比例是帧数量比例，不是精确时间覆盖率；缺口时长未知。")
        }
        if !analysis.segments.isEmpty, analysis.level != .completeFrames {
            notes.append("分段统计只代表各自可信区间，不能自动合并为全会话成绩。")
        }
        if analysis.level == .windowFPS {
            notes.append("仅窗口 FPS：不能生成逐帧 Frame Time、1% Low 或 0.1% Low。")
        }
        self.notes = notes
    }

    public var tailSampleWarning: Bool { (lowTailSampleCount ?? 0) < 10 }

    public var summaryText: String {
        "原始 \(totalFrames) 帧 · 合格 \(eligibleFrames) 帧 · 排除 \(excludedFrames) 帧 · 可信分段 \(segmentCount) 个"
    }
}

// MARK: - Summary fields

public enum FieldOrigin: String, Codable, Sendable, CaseIterable {
    case detected
    case userConfirmed
    case inferred
    case unknown

    public var title: String {
        switch self {
        case .detected: "系统检测"
        case .userConfirmed: "用户标注"
        case .inferred: "推断"
        case .unknown: "不可用"
        }
    }
}

public struct SessionSummaryField: Identifiable, Sendable, Hashable {
    public let id: String
    public let label: String
    public let value: String
    public let origin: FieldOrigin
    public let detail: String?

    public init(id: String, label: String, value: String, origin: FieldOrigin, detail: String? = nil) {
        self.id = id; self.label = label; self.value = value; self.origin = origin; self.detail = detail
    }

    public var isAvailable: Bool { origin != .unknown && !value.isEmpty }
}

// MARK: - Cards

public enum MetricCardQuality: String, Sendable, Codable {
    case verified
    case windowAggregate
    case lowSample
    case unavailable
    case informational

    public var title: String {
        switch self {
        case .verified: "可信"
        case .windowAggregate: "窗口统计"
        case .lowSample: "低样本量"
        case .unavailable: "不可用"
        case .informational: "说明"
        }
    }

    public var isRankable: Bool { self == .verified }
}

public struct AnalyticsMetricCard: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let valueText: String
    public let unit: String
    public let numericValue: Double?
    public let scope: StatisticsScope
    public let quality: MetricCardQuality
    public let source: String
    public let note: String?

    public init(id: String, title: String, valueText: String, unit: String, numericValue: Double?,
                scope: StatisticsScope, quality: MetricCardQuality, source: String, note: String? = nil) {
        self.id = id; self.title = title; self.valueText = valueText; self.unit = unit
        self.numericValue = numericValue; self.scope = scope; self.quality = quality
        self.source = source; self.note = note
    }

    public static func unavailable(id: String, title: String, unit: String, scope: StatisticsScope, reason: String) -> AnalyticsMetricCard {
        AnalyticsMetricCard(id: id, title: title, valueText: "—", unit: unit, numericValue: nil,
                            scope: scope, quality: .unavailable, source: reason, note: reason)
    }
}

public struct SegmentSummary: Identifiable, Sendable {
    public let id: UUID
    public let index: Int
    public let frameCount: Int
    public let batchCount: Int
    public let durationSeconds: Double?
    public let firstSequence: Int64
    public let lastSequence: Int64
    public let statistics: FrameStatistics
    public let scope: StatisticsScope
    public let lowTailCount: Int
    public let isCompleteEligible: Bool

    public init(index: Int, segment: VerifiedFrameSegment, sessionID: UUID) {
        id = segment.id
        self.index = index
        frameCount = segment.statistics.validCount
        batchCount = segment.batchCount
        durationSeconds = segment.statistics.durationSeconds
        firstSequence = segment.firstSequence
        lastSequence = segment.lastSequence
        statistics = segment.statistics
        lowTailCount = max(1, Int(ceil(Double(max(1, segment.statistics.validCount)) * 0.01)))
        isCompleteEligible = segment.statistics.validCount >= 60 && !segment.statistics.onePercentLowLowSample
        scope = StatisticsScope(
            kind: .verifiedSegment, sessionID: sessionID, segmentID: segment.id,
            label: "分段 #\(index + 1)",
            detail: "序号 \(segment.firstSequence)–\(segment.lastSequence) · \(segment.batchCount) 个批次 · \(segment.statistics.validCount) 帧",
            frameCount: segment.statistics.validCount,
            durationSeconds: segment.statistics.durationSeconds,
            firstSequence: segment.firstSequence,
            lastSequence: segment.lastSequence)
    }

    public var lowSampleWarning: Bool { lowTailCount < 10 }
}
