import Foundation

// MARK: - Comparison metrics

public enum BenchmarkMetricID: String, CaseIterable, Sendable, Identifiable {
    case averageFPS
    case onePercentLowFPS
    case pointOnePercentLowFPS
    case averageFrameTimeMS
    case p95FrameTimeMS
    case p99FrameTimeMS
    case gpuFrameTimeMS
    case cpuAveragePercent
    case gpuAveragePercent
    case cpuPowerW
    case gpuPowerW
    case processMemoryBytes
    case systemMemoryUsedBytes

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .averageFPS: "平均 FPS"
        case .onePercentLowFPS: "1% Low FPS"
        case .pointOnePercentLowFPS: "0.1% Low FPS"
        case .averageFrameTimeMS: "平均 Frame Time"
        case .p95FrameTimeMS: "P95 Frame Time"
        case .p99FrameTimeMS: "P99 Frame Time"
        case .gpuFrameTimeMS: "GPU Frame Time"
        case .cpuAveragePercent: "CPU 平均占用"
        case .gpuAveragePercent: "系统 GPU 平均占用"
        case .cpuPowerW: "CPU 平均功率"
        case .gpuPowerW: "GPU 平均功率"
        case .processMemoryBytes: "游戏内存占用"
        case .systemMemoryUsedBytes: "系统内存占用"
        }
    }

    public var unit: String {
        switch self {
        case .averageFPS, .onePercentLowFPS, .pointOnePercentLowFPS: "fps"
        case .averageFrameTimeMS, .p95FrameTimeMS, .p99FrameTimeMS, .gpuFrameTimeMS: "ms"
        case .cpuAveragePercent, .gpuAveragePercent: "%"
        case .cpuPowerW, .gpuPowerW: "W"
        case .processMemoryBytes, .systemMemoryUsedBytes: "B"
        }
    }

    public var isFrameMetric: Bool {
        switch self {
        case .averageFPS, .onePercentLowFPS, .pointOnePercentLowFPS, .averageFrameTimeMS,
             .p95FrameTimeMS, .p99FrameTimeMS, .gpuFrameTimeMS: true
        default: false
        }
    }

    public var isLowMetric: Bool { self == .onePercentLowFPS || self == .pointOnePercentLowFPS }
}

public enum ComparisonVerdict: String, Sendable, Codable {
    case comparable
    case warning
    case notComparable

    public var title: String {
        switch self {
        case .comparable: "可直接比较"
        case .warning: "仅供参照"
        case .notComparable: "不可比"
        }
    }
}

public struct ComparisonCell: Sendable, Identifiable {
    public let sessionID: UUID
    public let value: Double?
    public let displayText: String
    public let scope: StatisticsScope?
    public let source: String?
    public let quality: MetricCardQuality
    public let note: String?
    public var id: String { "\(sessionID.uuidString)|\(displayText)" }

    public init(sessionID: UUID, value: Double?, displayText: String, scope: StatisticsScope?,
                source: String?, quality: MetricCardQuality, note: String?) {
        self.sessionID = sessionID; self.value = value; self.displayText = displayText
        self.scope = scope; self.source = source; self.quality = quality; self.note = note
    }
}

public struct ComparisonRow: Sendable, Identifiable {
    public let metric: BenchmarkMetricID
    public let title: String
    public let unit: String
    public let cells: [ComparisonCell]
    public let verdict: ComparisonVerdict
    public let reasons: [String]
    public let rankingAllowed: Bool
    public let chartAllowed: Bool
    public var id: String { metric.rawValue }

    public var hasValues: Bool { cells.contains { $0.value != nil } }
    public var availableCount: Int { cells.filter { $0.value != nil }.count }
}

public struct ComparisonColumn: Sendable, Identifiable {
    public let sessionID: UUID
    public let name: String
    public let startedAt: Date
    public let durationSeconds: Double
    public let defaultScope: StatisticsScope
    public let conditions: TestConditionProfile
    public let evidenceLevel: FrameEvidenceLevel
    public var id: UUID { sessionID }
}

public struct ConditionDifference: Sendable, Identifiable {
    public let id: String
    public let label: String
    public let values: [String]
    public let isDifferent: Bool
}

public struct BenchmarkComparison: Sendable {
    public let columns: [ComparisonColumn]
    public let rows: [ComparisonRow]
    public let sameGame: Bool
    public let conditionDifferences: [ConditionDifference]
    public let hardwareDifferences: [ConditionDifference]
    public let warnings: [String]
    public let notes: [String]

    public var comparableRows: [ComparisonRow] { rows.filter { $0.verdict == .comparable } }
    public var warningRows: [ComparisonRow] { rows.filter { $0.verdict == .warning } }
    public var unavailableRows: [ComparisonRow] { rows.filter { $0.verdict == .notComparable } }
}

public enum BenchmarkComparisonEngine {
    public static func compare(_ columns: [SessionAnalytics]) -> BenchmarkComparison {
        guard let first = columns.first else {
            return BenchmarkComparison(columns: [], rows: [], sameGame: true, conditionDifferences: [],
                                       hardwareDifferences: [], warnings: [], notes: [])
        }
        let columnModels = columns.map { analytics in
            ComparisonColumn(sessionID: analytics.session.id,
                             name: analytics.conditions.gameName.value,
                             startedAt: analytics.session.startedAt,
                             durationSeconds: (analytics.session.endedAt ?? analytics.session.startedAt).timeIntervalSince(analytics.session.startedAt),
                             defaultScope: analytics.defaultScope,
                             conditions: analytics.conditions,
                             evidenceLevel: analytics.analysis.level)
        }
        let gameKeys = Set(columns.map { $0.session.gameIdentity?.key ?? $0.session.target.name.lowercased() })
        let sameGame = gameKeys.count == 1
        let conditionDifferences = makeDifferences(columns: columns, fields: \.comparisonFields)
        let hardwareDifferences = makeDifferences(columns: columns, fields: {
            [("chip", "芯片", $0.chip.value), ("macOS", "macOS", $0.macOSVersion.value),
             ("memory", "物理内存", ByteCountFormatter.string(fromByteCount: Int64($0.memoryBytes), countStyle: .memory)),
             ("display", "显示器", $0.display.value)]
        })
        var rows: [ComparisonRow] = []
        for metric in BenchmarkMetricID.allCases {
            let cells = columns.map { cell(for: metric, analytics: $0) }
            let evaluation = evaluate(metric: metric, cells: cells, columns: columns)
            rows.append(ComparisonRow(metric: metric, title: metric.title, unit: metric.unit,
                                      cells: cells, verdict: evaluation.verdict, reasons: evaluation.reasons,
                                      rankingAllowed: evaluation.rankingAllowed, chartAllowed: evaluation.chartAllowed))
        }
        var warnings: [String] = []
        if !sameGame {
            warnings.append("跨游戏对比：不同游戏的渲染负载与场景不可比，不构成公平的硬件性能比较。")
        }
        if columns.contains(where: { $0.analysis.fullStatistics == nil && !$0.analysis.segments.isEmpty }) {
            warnings.append("部分会话只有可信分段，没有完整会话统计；其 FPS 只代表该分段。")
        }
        if columns.contains(where: { $0.analysis.level == .windowFPS }) {
            warnings.append("部分会话只有窗口 FPS；不能参与 1% Low、0.1% Low 或 Frame Time 百分位比较。")
        }
        if Set(columns.map { $0.session.chip }).count > 1 {
            warnings.append("芯片型号不同：这属于不同硬件平台，不是同一条件下的性能差异。")
        }
        let notes = [
            "仅当指标、单位、来源、统计范围和样本量均一致时才允许排名。",
            "低样本量 Low FPS、分段与全会话混用、窗口与逐帧混用均不会显示排名。",
            "缺失值保持为空，不生成估计值补齐图表。"
        ]
        return BenchmarkComparison(columns: columnModels, rows: rows, sameGame: sameGame,
                                   conditionDifferences: conditionDifferences,
                                   hardwareDifferences: hardwareDifferences, warnings: warnings, notes: notes)
    }

    // MARK: reading

    private static func cell(for metric: BenchmarkMetricID, analytics: SessionAnalytics) -> ComparisonCell {
        switch metric {
        case .averageFPS:
            if let stats = analytics.statistics(for: analytics.defaultScope) {
                return frameCell(sessionID: analytics.session.id, value: stats.averageFPS,
                                 scope: analytics.defaultScope, source: stats.sourceID,
                                 quality: .verified, note: nil, decimals: 1)
            }
            if let window = analytics.windowFPS.first(where: { $0.numericValue != nil }) {
                return ComparisonCell(sessionID: analytics.session.id, value: window.numericValue,
                                      displayText: window.numericValue.map { AnalyticsFormat.number($0, decimals: 1) } ?? "—",
                                      scope: window.scope, source: window.source, quality: .windowAggregate,
                                      note: "窗口 FPS，不是逐帧平均")
            }
            return missingCell(analytics.session.id, "没有 FPS 统计")
        case .onePercentLowFPS, .pointOnePercentLowFPS:
            guard let stats = analytics.statistics(for: analytics.defaultScope) else {
                return missingCell(analytics.session.id, "没有逐帧统计，不能生成 Low FPS")
            }
            let value = metric == .onePercentLowFPS ? stats.onePercentLowFPS : stats.pointOnePercentLowFPS
            let lowSample = metric == .onePercentLowFPS ? stats.onePercentLowLowSample : stats.pointOnePercentLowLowSample
            return frameCell(sessionID: analytics.session.id, value: value, scope: analytics.defaultScope,
                             source: stats.sourceID, quality: lowSample ? .lowSample : .verified,
                             note: lowSample ? "尾部样本少于 10 帧" : nil, decimals: 1)
        case .averageFrameTimeMS, .p95FrameTimeMS, .p99FrameTimeMS, .gpuFrameTimeMS:
            guard let stats = analytics.statistics(for: analytics.defaultScope) else {
                return missingCell(analytics.session.id, "没有逐帧统计，不能生成 Frame Time 百分位")
            }
            let value: Double?
            switch metric {
            case .averageFrameTimeMS: value = stats.averageIntervalMS
            case .p95FrameTimeMS: value = stats.p95MS
            case .p99FrameTimeMS: value = stats.p99MS
            case .gpuFrameTimeMS: value = stats.meanGPUTimeMS
            default: value = nil
            }
            return frameCell(sessionID: analytics.session.id, value: value, scope: analytics.defaultScope,
                             source: stats.sourceID, quality: .verified, note: nil, decimals: 2)
        case .cpuAveragePercent:
            return hardwareCell(analytics: analytics, metric: .processCPU, preferSystemNote: false)
        case .gpuAveragePercent:
            return hardwareCell(analytics: analytics, metric: .gpuUtilization, preferSystemNote: true)
        case .cpuPowerW:
            return hardwareCell(analytics: analytics, metric: .cpuPower, preferSystemNote: false)
        case .gpuPowerW:
            return hardwareCell(analytics: analytics, metric: .gpuPower, preferSystemNote: false)
        case .processMemoryBytes:
            return hardwareCell(analytics: analytics, metric: .processMemory, preferSystemNote: false)
        case .systemMemoryUsedBytes:
            return hardwareCell(analytics: analytics, metric: .systemMemoryUsed, preferSystemNote: false)
        }
    }

    private static func frameCell(sessionID: UUID, value: Double?, scope: StatisticsScope, source: String,
                                  quality: MetricCardQuality, note: String?, decimals: Int) -> ComparisonCell {
        ComparisonCell(sessionID: sessionID, value: value,
                       displayText: value.map { AnalyticsFormat.number($0, decimals: decimals) } ?? "—",
                       scope: scope, source: source, quality: value == nil ? .unavailable : quality, note: note)
    }

    private static func missingCell(_ sessionID: UUID, _ reason: String) -> ComparisonCell {
        ComparisonCell(sessionID: sessionID, value: nil, displayText: "—", scope: nil, source: nil,
                       quality: .unavailable, note: reason)
    }

    private static func hardwareCell(analytics: SessionAnalytics, metric: MetricID, preferSystemNote: Bool) -> ComparisonCell {
        let candidates = analytics.hardwareCards.filter { $0.id.hasPrefix(metric.rawValue + "|") }
        let chosen: AnalyticsMetricCard?
        if preferSystemNote {
            chosen = candidates.first { ($0.note ?? "").contains("系统级") } ?? candidates.first
        } else {
            chosen = candidates.first { $0.note != "系统级 GPU 数据，不是目标游戏独占占用" } ?? candidates.first
        }
        guard let card = chosen, let value = card.numericValue else {
            return missingCell(analytics.session.id, "该会话没有可靠的\(metric.title)采样")
        }
        return ComparisonCell(sessionID: analytics.session.id, value: value, displayText: card.valueText,
                              scope: card.scope, source: card.source,
                              quality: card.quality == .verified ? .verified : card.quality,
                              note: card.note)
    }

    // MARK: verdict

    private struct Evaluation {
        let verdict: ComparisonVerdict
        let reasons: [String]
        let rankingAllowed: Bool
        let chartAllowed: Bool
    }

    private static func evaluate(metric: BenchmarkMetricID, cells: [ComparisonCell],
                                 columns: [SessionAnalytics]) -> Evaluation {
        let available = cells.filter { $0.value != nil }
        guard available.count >= 2 else {
            return Evaluation(verdict: .notComparable,
                              reasons: [available.isEmpty ? "所有会话都没有该指标的有效数据。" : "只有一个会话具备该指标，无法比较。"],
                              rankingAllowed: false, chartAllowed: false)
        }
        var reasons: [String] = []
        var rankingAllowed = true
        var verdict: ComparisonVerdict = .comparable

        if available.count < cells.count {
            verdict = .warning
            reasons.append("部分会话缺少该指标，缺失位置保持为空，未生成估计值。")
            rankingAllowed = false
        }
        if metric.isLowMetric, cells.contains(where: { $0.quality == .lowSample }) {
            verdict = .warning
            reasons.append("至少一个会话的 Low FPS 尾部样本少于 10 帧，不构成可靠排名。")
            rankingAllowed = false
        }
        if metric.isFrameMetric {
            let scopeKinds = available.compactMap { $0.scope?.kind }
            if scopeKinds.contains(.aggregateWindow) {
                if metric == .averageFPS {
                    verdict = .warning
                    reasons.append("窗口 FPS 与逐帧平均不是同一口径；仅作总体参照，不用于排名。")
                } else {
                    verdict = .notComparable
                    reasons.append("窗口 FPS 与逐帧统计不是同一口径，不能参与逐帧帧时间/Low 比较。")
                }
                rankingAllowed = false
            }
            if scopeKinds.contains(.fullSession) && scopeKinds.contains(.verifiedSegment) {
                verdict = .warning
                reasons.append("完整会话与最长可信分段不是等价比较对象：分段成绩只代表该区间。")
                rankingAllowed = false
            }
            if scopeKinds.allSatisfy({ $0 == .verifiedSegment }) {
                let ids = Set(available.compactMap { $0.scope?.segmentID?.uuidString })
                if ids.count > 1 {
                    verdict = verdict == .notComparable ? verdict : .warning
                    reasons.append("两者均为可信分段，但来自不同区间；成绩只代表各自分段。")
                    rankingAllowed = false
                }
            }
            let sources = Set(available.compactMap(\.source))
            if sources.count > 1 {
                verdict = verdict == .notComparable ? verdict : .warning
                reasons.append("逐帧来源不同（\(sources.sorted().joined(separator: " / "))）。")
                rankingAllowed = false
            }
        } else {
            let sources = Set(available.compactMap(\.source))
            if sources.count > 1 {
                verdict = .warning
                reasons.append("硬件指标来源不同（\(sources.sorted().joined(separator: " / "))），传感器口径不一致。")
                rankingAllowed = false
            }
            let notes = Set(available.compactMap { $0.note })
            if notes.contains("系统级 GPU 数据，不是目标游戏独占占用") && metric == .gpuAveragePercent {
                reasons.append("系统级 GPU 占用包含其他进程，不能当作游戏独占 GPU 利用率。")
            }
        }
        if reasons.isEmpty {
            reasons.append(metric.isFrameMetric ? "范围、来源与样本量一致。" : "指标 ID、单位与来源一致。")
        }
        let chartAllowed = verdict != .notComparable && available.count >= 2
        return Evaluation(verdict: verdict, reasons: reasons, rankingAllowed: rankingAllowed, chartAllowed: chartAllowed)
    }

    // MARK: differences

    private static func makeDifferences(columns: [SessionAnalytics],
                                        fields: (TestConditionProfile) -> [(id: String, label: String, value: String)]) -> [ConditionDifference] {
        guard let first = columns.first else { return [] }
        return fields(first.conditions).map { field in
            let values = columns.map { analytics -> String in
                let matched = fields(analytics.conditions).first { $0.id == field.id }?.value ?? ""
                return matched.isEmpty ? "未标注" : matched
            }
            return ConditionDifference(id: field.id, label: field.label, values: values,
                                       isDifferent: Set(values).count > 1)
        }
    }
}
