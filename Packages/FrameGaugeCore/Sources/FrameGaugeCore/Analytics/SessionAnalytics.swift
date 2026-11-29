import Foundation

// MARK: - Formatting helpers shared by UI, comparison and reports

public enum AnalyticsFormat {
    public static func number(_ value: Double?, decimals: Int = 2) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.\(decimals)f", value)
    }

    public static func integer(_ value: Int?) -> String {
        guard let value else { return "—" }
        return NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }

    public static func bytes(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

    public static func rate(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .binary) + "/s"
    }

    public static func percent(_ value: Double?, decimals: Int = 1) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.\(decimals)f%%", value * 100)
    }

    public static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        if total >= 3600 { return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60) }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    public static func clock(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
        return String(format: "%.2f s", seconds)
    }

    public static func dateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}

public extension MetricSample {
    /// Status metrics are booleans/levels, not measurements. Never show them
    /// as `0`/`1`, and never average them as percentages.
    var displayText: String {
        guard validity == .valid, let value, value.isFinite else {
            return reason ?? "不可用"
        }
        switch metric {
        case .onBattery: return value >= 0.5 ? "使用电池" : "接通电源"
        case .batteryCharging: return value >= 0.5 ? "充电中" : "未充电"
        case .thermalState:
            switch Int(value.rounded()) {
            case 0: return "正常"
            case 1: return "偏热"
            case 2: return "严重"
            case 3: return "临界"
            default: return "级别 \(Int(value))"
            }
        case .memoryPressure:
            switch Int(value.rounded()) {
            case 1: return "正常"
            case 2: return "警告"
            case 4: return "临界"
            default: return "级别 \(Int(value))"
            }
        default:
            if unit == "B" { return AnalyticsFormat.bytes(value) }
            if unit == "B/s" { return AnalyticsFormat.rate(value) }
            if unit == "%" { return String(format: "%.1f%%", value) }
            if unit == "fps" { return String(format: "%.1f fps", value) }
            if unit == "ms" { return String(format: "%.2f ms", value) }
            if unit == "W" { return String(format: "%.2f W", value) }
            if unit == "MHz" { return String(format: "%.0f MHz", value) }
            if unit == "°C" { return String(format: "%.1f °C", value) }
            if unit == "rpm" { return String(format: "%.0f rpm", value) }
            return String(format: "%.2f %@", value, unit)
        }
    }
}

public extension FrameStatistics {
    /// Wall time represented by the measured intervals, not the batch receive
    /// time and not a summed absolute timeline.
    var durationSeconds: Double? {
        guard let averageIntervalMS, validCount > 0 else { return nil }
        return averageIntervalMS * Double(validCount) / 1000
    }

    var lowTailSampleCount: Int { max(1, Int(ceil(Double(max(1, validCount)) * 0.01))) }
    var pointOneTailSampleCount: Int { max(1, Int(ceil(Double(max(1, validCount)) * 0.001))) }
}

// MARK: - Session analytics

/// Everything a single session can honestly say, grouped by scope. Hardware
/// cards carry their own scope. Frame cards are only produced from frame
/// statistics or from window aggregates, never mixed.
public struct SessionAnalytics: Sendable {
    public let session: SessionRecord
    public let analysis: FrameAnalysisResult
    public let quality: DataQualityReport
    public let conditions: TestConditionProfile
    public let summary: [SessionSummaryField]
    public let technical: [SessionSummaryField]
    public let segments: [SegmentSummary]
    public let scopeOptions: [StatisticsScope]
    public let defaultScope: StatisticsScope
    public let windowFPS: [AnalyticsMetricCard]
    public let hardwareCards: [AnalyticsMetricCard]
    public let markers: [EventMarker]
    public let issues: [CollectorIssue]
    public let scenes: [SceneSegment]
    public let sampleCount: Int
    public let markerCount: Int
    public let issueCount: Int
    public let overviewNote: String?
    public let windowFPSNote: String?

    public var isRecordingOpen: Bool {
        session.state == .recording || session.state == .preparing || session.state == .stopping
    }

    /// Frame cards for a given scope. When the scope is not frame-derived the
    /// frame metrics are *absent*, not zero.
    public func frameCards(for scope: StatisticsScope, statistics: FrameStatistics?) -> [AnalyticsMetricCard] {
        guard scope.kind.isFrameDerived, let statistics else { return [] }
        var cards: [AnalyticsMetricCard] = []
        let quality: MetricCardQuality = statistics.onePercentLowLowSample || statistics.pointOnePercentLowLowSample
            ? .lowSample : .verified
        let lowNote = statistics.onePercentLowLowSample
            ? "1% Low 尾部仅 \(statistics.lowTailSampleCount) 帧，低于 10 帧不具可比性"
            : nil
        let pointOneNote = statistics.pointOnePercentLowLowSample
            ? "0.1% Low 尾部仅 \(statistics.pointOneTailSampleCount) 帧，低于 10 帧不具可比性"
            : nil
        cards.append(AnalyticsMetricCard(
            id: "averageFPS", title: "平均 FPS",
            valueText: AnalyticsFormat.number(statistics.averageFPS, decimals: 1), unit: "fps",
            numericValue: statistics.averageFPS, scope: scope, quality: .verified,
            source: statistics.sourceID,
            note: "由 \(statistics.validCount) 个有效 Present Interval 计算"))
        cards.append(AnalyticsMetricCard(
            id: "onePercentLow", title: "1% Low FPS",
            valueText: AnalyticsFormat.number(statistics.onePercentLowFPS, decimals: 1), unit: "fps",
            numericValue: statistics.onePercentLowFPS, scope: scope,
            quality: statistics.onePercentLowLowSample ? .lowSample : .verified,
            source: statistics.sourceID, note: lowNote))
        cards.append(AnalyticsMetricCard(
            id: "pointOnePercentLow", title: "0.1% Low FPS",
            valueText: AnalyticsFormat.number(statistics.pointOnePercentLowFPS, decimals: 1), unit: "fps",
            numericValue: statistics.pointOnePercentLowFPS, scope: scope,
            quality: statistics.pointOnePercentLowLowSample ? .lowSample : .verified,
            source: statistics.sourceID, note: pointOneNote))
        cards.append(AnalyticsMetricCard(
            id: "averageFrameTime", title: "平均 Frame Time",
            valueText: AnalyticsFormat.number(statistics.averageIntervalMS, decimals: 2), unit: "ms",
            numericValue: statistics.averageIntervalMS, scope: scope, quality: .verified,
            source: statistics.sourceID, note: "Present Interval 均值"))
        cards.append(AnalyticsMetricCard(
            id: "p95FrameTime", title: "P95 Frame Time",
            valueText: AnalyticsFormat.number(statistics.p95MS, decimals: 2), unit: "ms",
            numericValue: statistics.p95MS, scope: scope, quality: .verified,
            source: statistics.sourceID, note: "nearest-rank 百分位"))
        cards.append(AnalyticsMetricCard(
            id: "p99FrameTime", title: "P99 Frame Time",
            valueText: AnalyticsFormat.number(statistics.p99MS, decimals: 2), unit: "ms",
            numericValue: statistics.p99MS, scope: scope, quality: .verified,
            source: statistics.sourceID, note: "nearest-rank 百分位"))
        if let gpu = statistics.meanGPUTimeMS {
            cards.append(AnalyticsMetricCard(
                id: "gpuFrameTime", title: "GPU Frame Time",
                valueText: AnalyticsFormat.number(gpu, decimals: 2), unit: "ms", numericValue: gpu,
                scope: scope, quality: .verified, source: statistics.sourceID,
                note: "HUD GPU Time；不是 GPU 利用率"))
        }
        _ = quality
        return cards
    }

    public func statistics(for scope: StatisticsScope) -> FrameStatistics? {
        switch scope.kind {
        case .fullSession: analysis.fullStatistics
        case .verifiedSegment: analysis.segments.first { $0.id == scope.segmentID }?.statistics
        case .selectedRange, .aggregateWindow, .unavailable: nil
        }
    }

    public var hasFrameStatistics: Bool { analysis.fullStatistics != nil || !analysis.segments.isEmpty }
}

public enum SessionAnalyticsBuilder {
    public static func build(session: SessionRecord, samples: [MetricSample], markers: [EventMarker],
                             issues: [CollectorIssue], scenes: [SceneSegment], batches: [HUDBatchEvidence],
                             analysis: FrameAnalysisResult, override: SessionConditionOverride? = nil) -> SessionAnalytics {
        let conditions = TestConditionProfile(session: session, override: override)
        let quality = DataQualityReport(analysis: analysis, batchCount: batches.count)
        let summary = makeSummary(session: session, conditions: conditions, markers: markers, scenes: scenes)
        let technical = makeTechnical(session: session, analysis: analysis, batches: batches)
        let segments = analysis.segments.enumerated().map { SegmentSummary(index: $0.offset, segment: $0.element, sessionID: session.id) }
        var scopes: [StatisticsScope] = []
        if let full = analysis.fullStatistics {
            scopes.append(StatisticsScope(
                kind: .fullSession, sessionID: session.id, label: "完整可信会话",
                detail: "\(full.validCount) 个有效帧覆盖全部原始帧 · 单一批次序列无缺口",
                frameCount: full.validCount, durationSeconds: full.durationSeconds,
                firstSequence: analysis.segments.first?.firstSequence,
                lastSequence: analysis.segments.first?.lastSequence))
        }
        scopes.append(contentsOf: segments.map(\.scope))
        let windowCards = makeWindowFPSCards(samples: samples, session: session)
        if !windowCards.isEmpty {
            let totalWindows = samples.filter { $0.metric == .fps && $0.validity == .valid }.count
            scopes.append(StatisticsScope(
                kind: .aggregateWindow, sessionID: session.id, label: "窗口 FPS",
                detail: "\(totalWindows) 个 Metal 窗口采样；每秒级聚合，无逐帧尾部",
                frameCount: nil, durationSeconds: nil))
        }
        let defaultScope: StatisticsScope
        if analysis.fullStatistics != nil {
            defaultScope = scopes[0]
        } else if let longest = segments.max(by: { $0.frameCount < $1.frameCount }) {
            defaultScope = longest.scope
        } else if !windowCards.isEmpty {
            defaultScope = StatisticsScope(kind: .aggregateWindow, sessionID: session.id, label: "窗口 FPS",
                                           detail: "\(windowCards.first?.source ?? "Metal window") 采样")
        } else {
            defaultScope = StatisticsScope.unavailable(
                sessionID: session.id,
                reason: quality.unavailableReason ?? "没有可用的帧统计或窗口 FPS")
        }
        var overviewNote: String? = nil
        if analysis.fullStatistics == nil, let longest = segments.max(by: { $0.frameCount < $1.frameCount }) {
            overviewNote = "此会话没有完整可信逐帧统计。默认展示最长可信分段 #\(longest.index + 1)（\(longest.frameCount) 帧）的成绩，它不代表整场会话平均 FPS。"
        } else if analysis.fullStatistics == nil, windowCards.isEmpty {
            overviewNote = "此会话没有可信逐帧统计：\(quality.unavailableReason ?? "只有硬件采样")。"
        }
        let hardware = makeHardwareCards(samples: samples, session: session)
        let windowNote = windowCards.isEmpty ? nil
            : "窗口 FPS 是 Metal 每秒聚合，只用于总体趋势；不能生成 1% Low、0.1% Low 或 Frame Time 百分位。"
        return SessionAnalytics(
            session: session, analysis: analysis, quality: quality, conditions: conditions,
            summary: summary, technical: technical, segments: segments, scopeOptions: scopes,
            defaultScope: defaultScope, windowFPS: windowCards, hardwareCards: hardware,
            markers: markers, issues: issues, scenes: scenes,
            sampleCount: samples.count, markerCount: markers.count, issueCount: issues.count,
            overviewNote: overviewNote, windowFPSNote: windowNote)
    }

    // MARK: summary

    private static func makeSummary(session: SessionRecord, conditions: TestConditionProfile,
                                    markers: [EventMarker], scenes: [SceneSegment]) -> [SessionSummaryField] {
        var fields: [SessionSummaryField] = []
        let name = session.gameIdentity?.displayName ?? session.target.name
        let nameOrigin: FieldOrigin = session.gameIdentity?.confirmedByUser == true ? .userConfirmed
            : (session.gameIdentity == nil ? .detected : .inferred)
        fields.append(SessionSummaryField(id: "game", label: "游戏名称", value: name, origin: nameOrigin,
                                          detail: session.gameIdentity?.key))
        fields.append(SessionSummaryField(id: "date", label: "测试时间",
                                          value: AnalyticsFormat.dateTime(session.startedAt), origin: .detected))
        let duration = (session.endedAt ?? Date()).timeIntervalSince(session.startedAt)
        fields.append(SessionSummaryField(id: "duration", label: "测试时长",
                                          value: AnalyticsFormat.duration(duration), origin: .detected,
                                          detail: "按开始与结束时间计算，包含未采到帧的时间"))
        if let version = parseMacOSVersion(session.system) {
            fields.append(SessionSummaryField(id: "macos", label: "macOS 版本", value: version.version,
                                              origin: .detected, detail: version.build.map { "Build \($0)" }))
        } else {
            fields.append(SessionSummaryField(id: "macos", label: "macOS 版本", value: "不可用", origin: .unknown))
        }
        fields.append(SessionSummaryField(id: "chip", label: "芯片型号", value: session.chip, origin: .detected))
        fields.append(SessionSummaryField(id: "memory", label: "物理内存",
                                          value: ByteCountFormatter.string(fromByteCount: Int64(session.memoryBytes), countStyle: .memory),
                                          origin: .detected))
        fields.append(SessionSummaryField(id: "runtime", label: "运行环境", value: session.target.environment,
                                          origin: .inferred))
        fields.append(SessionSummaryField(id: "backend", label: "图形后端",
                                          value: conditions.backend.value.isEmpty ? "不可用" : conditions.backend.value,
                                          origin: conditions.backend.origin,
                                          detail: "D3DMetal / DXMT 等由启动参数推断；手动标注优先"))
        fields.append(SessionSummaryField(id: "display", label: "显示器（桌面）", value: session.display,
                                          origin: .detected, detail: "这是桌面显示器模式，不是游戏内输出分辨率"))
        fields.append(SessionSummaryField(id: "gameOutput", label: "游戏输出分辨率",
                                          value: conditions.gameOutputResolution.value.isEmpty ? "未标注" : conditions.gameOutputResolution.value,
                                          origin: conditions.gameOutputResolution.origin))
        fields.append(SessionSummaryField(id: "internalRender", label: "内部渲染分辨率",
                                          value: conditions.internalRenderResolution.value.isEmpty ? "未标注（软件无法检测）" : conditions.internalRenderResolution.value,
                                          origin: conditions.internalRenderResolution.origin))
        fields.append(SessionSummaryField(id: "upscaling", label: "超分辨率模式",
                                          value: conditions.upscalingMode.value.isEmpty ? "未标注" : conditions.upscalingMode.value,
                                          origin: conditions.upscalingMode.origin))
        fields.append(SessionSummaryField(id: "frameGeneration", label: "插帧模式",
                                          value: conditions.frameGeneration.value.isEmpty ? "未标注" : conditions.frameGeneration.value,
                                          origin: conditions.frameGeneration.origin))
        fields.append(SessionSummaryField(id: "quality", label: "画质预设",
                                          value: conditions.qualityPreset.value.isEmpty ? "未标注" : conditions.qualityPreset.value,
                                          origin: conditions.qualityPreset.origin))
        fields.append(SessionSummaryField(id: "scene", label: "测试场景",
                                          value: conditions.scene.value.isEmpty
                                            ? (scenes.map(\.label).joined(separator: "、").isEmpty ? "未标注" : scenes.map(\.label).joined(separator: "、"))
                                            : conditions.scene.value,
                                          origin: conditions.scene.origin))
        fields.append(SessionSummaryField(id: "notes", label: "测试备注",
                                          value: conditions.notes.value.isEmpty ? "无" : conditions.notes.value,
                                          origin: conditions.notes.origin))
        if let gameVersion = conditions.gameVersion.value.isEmpty ? nil : conditions.gameVersion.value {
            fields.append(SessionSummaryField(id: "gameVersion", label: "游戏版本", value: gameVersion,
                                              origin: conditions.gameVersion.origin))
        }
        if let crossOver = conditions.runtimeVersion.value.isEmpty ? nil : conditions.runtimeVersion.value {
            fields.append(SessionSummaryField(id: "runtimeVersion", label: "CrossOver 版本", value: crossOver,
                                              origin: conditions.runtimeVersion.origin))
        }
        return fields
    }

    public static func parseMacOSVersion(_ system: String) -> (version: String, build: String?)? {
        let pattern = #"Version\s+([0-9]+(?:\.[0-9]+){1,3})(?:\s*\((\w+)\))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: system, range: NSRange(system.startIndex..., in: system)) else {
            // A stored string like "27.3.0 (26C5047e)" or bare OS version still
            // splits cleanly; a fully unknown string is reported unavailable.
            let pieces = system.split(separator: "(", maxSplits: 1)
            let head = pieces.first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            return head.isEmpty ? nil : (head, pieces.count > 1 ? pieces[1].replacingOccurrences(of: ")", with: "").trimmingCharacters(in: .whitespaces) : nil)
        }
        let version = (system as NSString).substring(with: match.range(at: 1))
        var build: String? = nil
        if match.range(at: 2).location != NSNotFound { build = (system as NSString).substring(with: match.range(at: 2)) }
        return (version, build)
    }

    private static func makeTechnical(session: SessionRecord, analysis: FrameAnalysisResult,
                                      batches: [HUDBatchEvidence]) -> [SessionSummaryField] {
        var fields: [SessionSummaryField] = []
        fields.append(SessionSummaryField(id: "process", label: "采集进程", value: "\(session.target.name) · PID \(session.target.pid)",
                                          origin: .detected, detail: "启动时间 \(session.target.startMicroseconds) µs"))
        fields.append(SessionSummaryField(id: "processPath", label: "进程路径", value: session.target.path, origin: .detected))
        fields.append(SessionSummaryField(id: "bundle", label: "Bundle ID", value: session.target.bundleID ?? "不可用",
                                          origin: session.target.bundleID == nil ? .unknown : .detected))
        fields.append(SessionSummaryField(id: "gameKey", label: "游戏稳定标识",
                                          value: session.gameIdentity?.key ?? "不可用",
                                          origin: session.gameIdentity == nil ? .unknown : .inferred))
        fields.append(SessionSummaryField(id: "bottle", label: "Bottle",
                                          value: session.gameIdentity?.bottleName ?? "不可用",
                                          origin: session.gameIdentity?.bottleName == nil ? .unknown : .inferred,
                                          detail: session.gameIdentity?.bottlePath))
        fields.append(SessionSummaryField(id: "frames", label: "原始 HUD 帧", value: "\(analysis.totalFrames)", origin: .detected))
        fields.append(SessionSummaryField(id: "batches", label: "HUD 批次", value: "\(batches.count)", origin: .detected))
        fields.append(SessionSummaryField(id: "layer", label: "已验证图层",
                                          value: analysis.layerDescription ?? "未验证",
                                          origin: analysis.layerDescription == nil ? .unknown : .detected))
        fields.append(SessionSummaryField(id: "source", label: "逐帧来源",
                                          value: analysis.sourceID ?? "无逐帧来源", origin: analysis.sourceID == nil ? .unknown : .detected))
        if let stop = session.stopReason {
            fields.append(SessionSummaryField(id: "stop", label: "结束原因", value: stop, origin: .detected))
        }
        let logPaths = Set(batches.compactMap(\.logPath))
        if !logPaths.isEmpty {
            fields.append(SessionSummaryField(id: "logPath", label: "HUD 日志",
                                              value: logPaths.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted().joined(separator: "、"),
                                              origin: .detected, detail: logPaths.sorted().first))
        }
        return fields
    }

    // MARK: cards

    private static func makeWindowFPSCards(samples: [MetricSample], session: SessionRecord) -> [AnalyticsMetricCard] {
        let fpsSamples = samples.filter { $0.metric == .fps && $0.validity == .valid && ($0.value?.isFinite ?? false) }
        let groups = Dictionary(grouping: fpsSamples, by: \.seriesID)
        return groups.values.compactMap { group -> AnalyticsMetricCard? in
            guard let first = group.first else { return nil }
            let totalWindow = group.reduce(0.0) { $0 + max($1.windowSeconds, 0) }
            let weighted = totalWindow > 0
                ? group.reduce(0.0) { $0 + ($1.value ?? 0) * max($1.windowSeconds, 0) } / totalWindow
                : group.compactMap(\.value).reduce(0, +) / Double(max(1, group.count))
            let scope = StatisticsScope(kind: .aggregateWindow, sessionID: session.id, label: "窗口 FPS",
                                        detail: "\(group.count) 个窗口 · \(first.source) · \(first.scope)")
            return AnalyticsMetricCard(
                id: "windowFPS|\(first.seriesID)", title: "窗口平均 FPS", valueText: AnalyticsFormat.number(weighted, decimals: 1),
                unit: "fps", numericValue: weighted, scope: scope, quality: .windowAggregate,
                source: first.source,
                note: "每秒级 Metal 窗口统计，不是逐帧 FPS；不参与 Low FPS")
        }.sorted { $0.id < $1.id }
    }

    private static func makeHardwareCards(samples: [MetricSample], session: SessionRecord) -> [AnalyticsMetricCard] {
        let statistics = StatisticsEngine.calculate(samples)
        let pairs = [MetricID.cpuPower, .gpuPower].sorted { $0.rawValue < $1.rawValue }
        var result: [AnalyticsMetricCard] = []
        let cardMetrics: Set<MetricID> = [.systemCPU, .processCPU, .gpuUtilization, .gpuRenderer, .gpuTiler,
                                          .systemMemoryUsed, .processMemory, .swapUsed, .cpuTemperature,
                                          .gpuTemperature, .cpuPower, .gpuPower, .fanRPM, .batteryPower,
                                          .batteryPercent, .cpuFrequency, .gpuFrequency,
                                          .processDiskRead, .processDiskWrite, .processNetworkReceived,
                                          .processNetworkSent]
        _ = pairs
        for stats in statistics where cardMetrics.contains(stats.metric) {
            guard stats.validCount > 0, let average = stats.average, average.isFinite else { continue }
            // Multi-device/interface metrics may not be silently averaged into
            // one number. Show each scope separately only if a small number.
            if [.processDiskRead, .processDiskWrite, .processNetworkReceived, .processNetworkSent].contains(stats.metric),
               statistics.filter({ $0.metric == stats.metric }).count > 3 { continue }
            let scopeKind: StatisticsScopeKind = stats.metric == .processCPU || stats.metric == .processMemory
                || stats.metric == .processDiskRead || stats.metric == .processDiskWrite
                || stats.metric == .processNetworkReceived || stats.metric == .processNetworkSent
                ? .fullSession : .fullSession
            let scope = StatisticsScope(kind: scopeKind, sessionID: session.id,
                                        label: stats.scope.isEmpty ? "系统" : stats.scope,
                                        detail: "\(stats.validCount) 个采样窗口 · \(stats.source)")
            let title: String
            let note: String
            switch stats.metric {
            case .gpuUtilization:
                title = "系统 GPU 占用"; note = "系统级 GPU 数据，不是目标游戏独占占用"
            case .gpuRenderer:
                title = "GPU Renderer 占用"; note = "系统级 Renderer 利用率"
            case .gpuTiler:
                title = "GPU Tiler 占用"; note = "系统级 Tiler 利用率"
            case .systemCPU:
                title = "系统 CPU 占用"; note = "整机 CPU 平均"
            case .processCPU:
                title = "游戏 CPU 占用"; note = "目标进程平均"
            case .cpuTemperature:
                title = "CPU 温度"; note = "SMC 传感器；采样时间与游戏帧无精确同步"
            case .gpuTemperature:
                title = "GPU 温度"; note = "SMC 传感器；采样时间与游戏帧无精确同步"
            case .cpuPower:
                title = "CPU 功率"; note = "powermetrics 估计值，需管理员采集"
            case .gpuPower:
                title = "GPU 功率"; note = "powermetrics 估计值，需管理员采集"
            default:
                title = stats.metric.title; note = "采样平均值"
            }
            let valueText: String
            switch stats.metric {
            case .systemMemoryUsed, .processMemory, .swapUsed:
                valueText = AnalyticsFormat.bytes(average)
            case .processDiskRead, .processDiskWrite, .processNetworkReceived, .processNetworkSent:
                valueText = AnalyticsFormat.rate(average)
            case .batteryPower:
                valueText = String(format: "%+.2f", average)
            default:
                valueText = AnalyticsFormat.number(average, decimals: stats.metric == .fanRPM || stats.metric.endsWithFrequency ? 0 : 1)
            }
            result.append(AnalyticsMetricCard(
                id: "\(stats.id)|\(stats.scope)", title: title, valueText: valueText, unit: stats.metric.unit,
                numericValue: average, scope: scope, quality: .verified, source: stats.source, note: note))
        }
        return result
    }
}

private extension MetricID {
    var endsWithFrequency: Bool {
        self == .cpuFrequency || self == .cpuEFrequency || self == .cpuPFrequency || self == .gpuFrequency
    }
}
