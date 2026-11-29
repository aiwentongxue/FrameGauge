import Foundation

// MARK: - Statistics method

/// One place for percentile and rounding definitions so PNG, CSV, JSON and the
/// in-app cards cannot disagree.
public enum StatisticsMethod {
    public static let percentile = "nearest-rank：位置 ceil(p·N)-1"
    public static let lowFPS = "1% Low = 1000 / 最慢 ceil(1%·N) 个帧间隔的平均值"
    public static let rounding = "内部保留完整 Double；界面与报告显示 1–2 位小数"
    public static let averageFPS = "平均 FPS = 1000·N / Σ有效 Present Interval(ms)"
    public static let description = "\(averageFPS)；\(lowFPS)；百分位 \(percentile)；\(rounding)"
}

// MARK: - Privacy

public enum ReportPrivacy {
    /// Removes home directories, mounted volume paths and long file paths
    /// while keeping a readable filename where possible.
    public static func sanitize(_ text: String) -> String {
        var value = text
        let home = NSHomeDirectory()
        value = value.replacingOccurrences(of: home, with: "<home>")
        let patterns = [
            #"/Users/[^\s",;]+"#,
            #"/Volumes/[^\s",;]+"#,
            #"/private/[^\s",;]+"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                value = regex.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value),
                                                      withTemplate: "<private path>")
            }
        }
        return value
    }

    public static func fileName(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

// MARK: - Report model

public enum ReportTheme: String, Codable, Sendable, CaseIterable, Identifiable {
    case darkProfessional
    case lightMinimal

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .darkProfessional: "Dark Professional"
        case .lightMinimal: "Light Minimal"
        }
    }
}

public struct ReportOptions: Sendable {
    public var theme: ReportTheme
    public var includeTechnicalSources: Bool
    public var customNote: String?

    public init(theme: ReportTheme = .darkProfessional, includeTechnicalSources: Bool = false, customNote: String? = nil) {
        self.theme = theme; self.includeTechnicalSources = includeTechnicalSources; self.customNote = customNote
    }
}

public struct ReportField: Sendable, Identifiable {
    public let id: String
    public let label: String
    public let value: String
    public let origin: FieldOrigin
    public let isTechnical: Bool
}

public struct ReportMetric: Sendable, Identifiable {
    public let id: String
    public let label: String
    public let displayText: String
    public let unit: String
    public let scopeLabel: String
    public let qualityNote: String?
    public let isAvailable: Bool
}

public enum ReportChartKind: String, Sendable {
    case fps
    case frameTime
    case gpuFrameTime
    case cpuUtilization
    case gpuUtilization
    case power
    case temperature
    case memory
    case diskNetwork
    case windowFPS
}

public struct ReportChartSpec: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let kind: ReportChartKind
    public let unit: String
    public let frameSeries: FrameChartSeries?
    public let metricSeries: [MetricChartSeries]
    public let longThresholdMS: Double?
    public let scopeLabel: String
}

public struct BenchmarkReport: Sendable {
    public let sessionID: UUID
    public let gameName: String
    public let scope: StatisticsScope
    public let theme: ReportTheme
    public let header: [ReportField]
    public let metrics: [ReportMetric]
    public let charts: [ReportChartSpec]
    public let footer: [ReportFooterItem]
    public let warnings: [String]
    public let generatedAt: Date
}

public struct ReportFooterItem: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let text: String
    public let isWarning: Bool
}

public enum BenchmarkReportBuilder {
    public static func makeReport(analytics: SessionAnalytics, frameChart: FrameChartSeries?,
                                  metricSeries: [MetricChartSeries], options: ReportOptions,
                                  generatedAt: Date = Date()) -> BenchmarkReport {
        makeReport(analytics: analytics, scope: analytics.defaultScope,
                   statistics: analytics.statistics(for: analytics.defaultScope),
                   frameChart: frameChart, metricSeries: metricSeries, options: options,
                   generatedAt: generatedAt)
    }

    /// Report for the scope currently selected in the UI. The statistics must
    /// come from the same scope; the renderer never recomputes or interpolates.
    public static func makeReport(analytics: SessionAnalytics, scope: StatisticsScope,
                                  statistics: FrameStatistics?, frameChart: FrameChartSeries?,
                                  metricSeries: [MetricChartSeries], options: ReportOptions,
                                  generatedAt: Date = Date()) -> BenchmarkReport {
        var header: [ReportField] = []
        for field in analytics.summary {
            guard field.isAvailable else { continue }
            header.append(ReportField(id: field.id, label: field.label,
                                      value: ReportPrivacy.sanitize(field.value),
                                      origin: field.origin, isTechnical: false))
        }
        header.append(ReportField(id: "scope", label: "统计范围", value: scope.label,
                                  origin: .detected, isTechnical: false))
        header.append(ReportField(id: "scopeDetail", label: "范围详情", value: scope.detail,
                                  origin: .detected, isTechnical: false))
        if options.includeTechnicalSources {
            for field in analytics.technical where field.id != "processPath" && field.id != "bottle" {
                header.append(ReportField(id: "tech-\(field.id)", label: field.label,
                                          value: ReportPrivacy.sanitize(field.value),
                                          origin: field.origin, isTechnical: true))
            }
            if let layer = analytics.analysis.layerDescription {
                header.append(ReportField(id: "layer", label: "Metal 图层", value: layer,
                                          origin: .detected, isTechnical: true))
            }

        }

        var metrics: [ReportMetric] = []
        let cards = analytics.frameCards(for: scope, statistics: statistics)
        if cards.isEmpty {
            if let window = analytics.windowFPS.first {
                metrics.append(ReportMetric(id: "averageFPS", label: "平均 FPS（窗口）",
                                            displayText: window.valueText, unit: "fps",
                                            scopeLabel: "窗口聚合", qualityNote: "窗口统计，不可生成 Low FPS",
                                            isAvailable: window.numericValue != nil))
            } else {
                metrics.append(ReportMetric(id: "averageFPS", label: "平均 FPS", displayText: "不可用",
                                            unit: "fps", scopeLabel: scope.label,
                                            qualityNote: analytics.quality.unavailableReason ?? "该会话没有逐帧 FPS 统计",
                                            isAvailable: false))
                metrics.append(ReportMetric(id: "onePercentLow", label: "1% Low FPS", displayText: "不可用",
                                            unit: "fps", scopeLabel: scope.label,
                                            qualityNote: "没有逐帧数据，不能生成 Low FPS", isAvailable: false))
                metrics.append(ReportMetric(id: "pointOnePercentLow", label: "0.1% Low FPS", displayText: "不可用",
                                            unit: "fps", scopeLabel: scope.label,
                                            qualityNote: "没有逐帧数据，不能生成 Low FPS", isAvailable: false))
            }
        } else {
            for card in cards where ["averageFPS", "onePercentLow", "pointOnePercentLow", "averageFrameTime", "p95FrameTime", "p99FrameTime", "gpuFrameTime"].contains(card.id) {
                metrics.append(ReportMetric(id: card.id, label: card.title, displayText: card.valueText,
                                            unit: card.unit, scopeLabel: scope.shortLabel,
                                            qualityNote: card.quality == .verified ? card.note : "\(card.quality.title)：\(card.note ?? "")",
                                            isAvailable: card.numericValue != nil))
            }
        }
        if let statistics {
            metrics.append(ReportMetric(id: "validFrames", label: "有效帧数", displayText: AnalyticsFormat.integer(statistics.validCount),
                                        unit: "帧", scopeLabel: scope.shortLabel, qualityNote: nil, isAvailable: true))
        }
        for id in ["systemCPU", "gpuUtilization", "cpuPower", "gpuPower", "processMemory", "systemMemoryUsed"] {
            guard let card = analytics.hardwareCards.first(where: { $0.id.hasPrefix(id + "|") || $0.id == id }) else {
                metrics.append(ReportMetric(id: id, label: fallbackTitle(id), displayText: "不可用",
                                            unit: fallbackUnit(id), scopeLabel: scope.label,
                                            qualityNote: "该会话没有可靠的对应采样", isAvailable: false))
                continue
            }
            metrics.append(ReportMetric(id: id, label: card.title, displayText: card.valueText, unit: card.unit,
                                        scopeLabel: card.scope.label,
                                        qualityNote: card.quality == .verified ? card.note : card.quality.title,
                                        isAvailable: card.numericValue != nil))
        }

        var charts: [ReportChartSpec] = []
        if let frameChart, !frameChart.isEmpty {
            charts.append(ReportChartSpec(id: "fps", title: "FPS 曲线", kind: .fps, unit: "fps",
                                          frameSeries: frameChart, metricSeries: [], longThresholdMS: nil,
                                          scopeLabel: scope.shortLabel))
            charts.append(ReportChartSpec(id: "frameTime", title: "Frame Time 曲线", kind: .frameTime, unit: "ms",
                                          frameSeries: frameChart, metricSeries: [],
                                          longThresholdMS: frameChart.longFrameThresholdMS,
                                          scopeLabel: scope.shortLabel))
            charts.append(ReportChartSpec(id: "gpuFrameTime", title: "GPU Frame Time", kind: .gpuFrameTime, unit: "ms",
                                          frameSeries: frameChart, metricSeries: [], longThresholdMS: nil,
                                          scopeLabel: scope.shortLabel))
        } else {
            let windowSeries = metricSeries.filter { $0.metric == .fps }
            if !windowSeries.isEmpty {
                charts.append(ReportChartSpec(id: "windowFPS", title: "窗口 FPS", kind: .windowFPS, unit: "fps",
                                              frameSeries: nil, metricSeries: windowSeries,
                                              longThresholdMS: nil, scopeLabel: "窗口聚合"))
            }
        }
        charts.append(contentsOf: metricChartSpecs(metricSeries))
        if !analytics.hardwareCards.isEmpty, charts.count == 0 {
            // Hardware-only sessions still get a chart note, but no fabricated FPS.
            charts.append(contentsOf: metricChartSpecs(metricSeries))
        }

        var footer: [ReportFooterItem] = []
        footer.append(ReportFooterItem(id: "scope", title: "统计范围", text: "\(scope.label)：\(scope.detail)", isWarning: false))
        footer.append(ReportFooterItem(id: "source", title: "数据来源",
                                       text: ReportPrivacy.sanitize(analytics.analysis.sourceID ?? "无逐帧来源；硬件采样仍按原始时间保存"),
                                       isWarning: false))
        footer.append(ReportFooterItem(id: "quality", title: "数据质量",
                                       text: "\(analytics.quality.summaryText)；合格帧比例 \(AnalyticsFormat.percent(analytics.quality.eligibleFrameRatio))（帧数量比例，不是时间覆盖率）",
                                       isWarning: analytics.quality.eligibleFrameRatio.map { $0 < 0.95 } ?? false))
        if !analytics.quality.exclusions.isEmpty {
            let top = analytics.quality.exclusions.sorted { $0.value > $1.value }.prefix(3)
                .map { "\($0.key) \($0.value)" }.joined(separator: "；")
            footer.append(ReportFooterItem(id: "exclusions", title: "排除原因", text: top, isWarning: false))
        }
        if analytics.quality.tailSampleWarning {
            footer.append(ReportFooterItem(id: "lowSample", title: "Low FPS 样本量",
                                           text: "1% 尾部仅 \(analytics.quality.lowTailSampleCount ?? 0) 帧，少于 10 帧；该值不用于排名。",
                                           isWarning: true))
        }
        footer.append(ReportFooterItem(id: "method", title: "统计口径", text: StatisticsMethod.description, isWarning: false))
        footer.append(ReportFooterItem(id: "limits", title: "测量限制",
                                       text: "HUD 逐帧日志只提供批次接收时间；相对时间轴由帧间隔重建，不代表每帧绝对上屏时间。CPU/GPU 采样时间不能精确对应到单个游戏帧。系统 GPU 占用不是游戏独占占用。缺失值不插值、不填 0。",
                                       isWarning: false))
        if !options.includeTechnicalSources {
            footer.append(ReportFooterItem(id: "privacy", title: "隐私",
                                           text: "已省略 Home 目录、Bottle 绝对路径、进程参数与日志路径；仅保留文件名与统计所需信息。",
                                           isWarning: false))
        }
        if let note = options.customNote, !note.isEmpty {
            footer.append(ReportFooterItem(id: "note", title: "备注", text: ReportPrivacy.sanitize(note), isWarning: false))
        }

        var warnings: [String] = []
        if scope.kind == .verifiedSegment || (analytics.analysis.fullStatistics == nil && !analytics.segments.isEmpty) {
            warnings.append("本报告使用可信分段成绩，不代表完整会话。")
        }
        if analytics.analysis.level == .windowFPS {
            warnings.append("本会话只有窗口 FPS，报告不含逐帧 Low FPS 与 Frame Time 百分位。")
        }
        if analytics.analysis.level == .hardwareOnly || analytics.analysis.level == .unassociated {
            warnings.append("本会话没有可关联的逐帧数据，FPS 相关指标不可用。")
        }

        return BenchmarkReport(sessionID: analytics.session.id,
                               gameName: analytics.conditions.gameName.value,
                               scope: scope, theme: options.theme,
                               header: header, metrics: metrics, charts: charts,
                               footer: footer, warnings: warnings, generatedAt: generatedAt)
    }

    private static func metricChartSpecs(_ series: [MetricChartSeries]) -> [ReportChartSpec] {
        let groups: [(String, String, ReportChartKind, [MetricID])] = [
            ("cpu", "CPU 占用", .cpuUtilization, [.systemCPU, .processCPU]),
            ("gpu", "GPU 占用", .gpuUtilization, [.gpuUtilization, .gpuRenderer, .gpuTiler]),
            ("power", "功率", .power, [.cpuPower, .gpuPower]),
            ("temperature", "温度", .temperature, [.cpuTemperature, .gpuTemperature]),
            ("memory", "内存", .memory, [.systemMemoryUsed, .processMemory, .swapUsed]),
            ("diskNetwork", "磁盘与网络", .diskNetwork, [.diskRead, .diskWrite, .networkReceived, .networkSent])
        ]
        return groups.compactMap { entry in
            var filtered = series.filter { entry.3.contains($0.metric) && !$0.isEmpty }
            // A chart owns exactly one source/scope. Prefer the game-process
            // metric for CPU/memory, and one GPU utilization metric, so a
            // 500% process CPU line is never put on the same axis as a
            // 60% whole-machine line.
            if entry.0 == "cpu" {
                let preferred = [MetricID.processCPU, .systemCPU]
                if let first = preferred.first(where: { id in filtered.contains { $0.metric == id } }) {
                    filtered = filtered.filter { $0.metric == first }
                }
            } else if entry.0 == "gpu" {
                let preferred = [MetricID.gpuUtilization, .gpuRenderer, .gpuTiler]
                if let first = preferred.first(where: { id in filtered.contains { $0.metric == id } }) {
                    filtered = filtered.filter { $0.metric == first }
                }
            } else if entry.0 == "memory" {
                let preferred = [MetricID.processMemory, .systemMemoryUsed]
                if let first = preferred.first(where: { id in filtered.contains { $0.metric == id } }) {
                    filtered = filtered.filter { $0.metric == first }
                }
            }
            guard !filtered.isEmpty else { return nil }
            var title = entry.1
            if entry.0 == "cpu" {
                title = filtered.first?.metric == .processCPU ? "CPU 占用（游戏进程）" : "CPU 占用（系统）"
            } else if entry.0 == "memory" {
                title = filtered.first?.metric == .processMemory ? "内存（游戏进程）" : "内存（系统）"
            }
            return ReportChartSpec(id: entry.0, title: title, kind: entry.2,
                                   unit: filtered.first?.unit ?? "",
                                   frameSeries: nil, metricSeries: filtered,
                                   longThresholdMS: nil, scopeLabel: "硬件采样（墙钟时间）")
        }
    }

    private static func fallbackTitle(_ id: String) -> String {
        switch id {
        case "systemCPU": "系统 CPU 占用"
        case "gpuUtilization": "系统 GPU 占用"
        case "cpuPower": "CPU 功率"
        case "gpuPower": "GPU 功率"
        case "processMemory": "游戏内存占用"
        case "systemMemoryUsed": "系统内存占用"
        default: id
        }
    }

    private static func fallbackUnit(_ id: String) -> String {
        switch id {
        case "systemCPU", "gpuUtilization": "%"
        case "cpuPower", "gpuPower": "W"
        default: "B"
        }
    }
}

// MARK: - Comparison report

public struct ComparisonReport: Sendable {
    public let columns: [ComparisonColumn]
    public let rows: [ComparisonRow]
    public let conditions: [ConditionDifference]
    public let hardware: [ConditionDifference]
    public let warnings: [String]
    public let notes: [String]
    public let theme: ReportTheme
    public let generatedAt: Date
}

public enum ComparisonReportBuilder {
    public static func make(_ comparison: BenchmarkComparison, theme: ReportTheme = .darkProfessional,
                            generatedAt: Date = Date()) -> ComparisonReport {
        ComparisonReport(columns: comparison.columns, rows: comparison.rows,
                         conditions: comparison.conditionDifferences,
                         hardware: comparison.hardwareDifferences,
                         warnings: comparison.warnings, notes: comparison.notes,
                         theme: theme, generatedAt: generatedAt)
    }
}
