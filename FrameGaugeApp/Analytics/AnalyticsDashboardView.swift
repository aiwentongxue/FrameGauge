import SwiftUI
import FrameGaugeCore

struct AnalyticsDashboardView: View {
    @ObservedObject var model: AnalyticsModel
    let analytics: SessionAnalytics

    @State private var showAllHardware = false
    @State private var showTechnical = false
    @State private var showConditionsEditor = false
    @State private var showExport = false
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let note = analytics.overviewNote {
                    Notice(text: note, isWarning: true)
                }
                scopeSection
                summarySection
                if let selection = model.selection {
                    SelectionSummaryView(analytics: analytics, selection: selection) {
                        model.clearSelection()
                        Task { await model.reloadChart(viewport: nil) }
                    }
                }
                PerformanceChartsView(model: model)
                qualitySection
                conditionsSection
                footerActions
            }
            .padding(16)
        }
        .sheet(isPresented: $showConditionsEditor) {
            ConditionsEditorView(analytics: analytics) { override in
                Task { await model.saveConditions(override) }
            }
        }
        .sheet(isPresented: $showExport) {
            ExportPanelView(model: model, analytics: analytics)
        }
    }

    // MARK: header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(analytics.conditions.gameName.value).font(.largeTitle.bold())
                Badge(text: analytics.analysis.level.title, color: evidenceColor(analytics.analysis.level))
                if analytics.session.state != .completed {
                    Badge(text: analytics.session.state == .failed ? "录制中断" : analytics.session.state.rawValue,
                          color: .orange)
                }
                Spacer()
                Button {
                    showExport = true
                } label: { Label("导出图表与报告", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.borderedProminent)
            }
            HStack(spacing: 16) {
                Label(AnalyticsFormat.dateTime(analytics.session.startedAt), systemImage: "calendar")
                Label(AnalyticsFormat.duration((analytics.session.endedAt ?? Date()).timeIntervalSince(analytics.session.startedAt)),
                      systemImage: "clock")
                Label(analytics.session.chip, systemImage: "cpu")
                if let version = analytics.summary.first(where: { $0.id == "macos" })?.value {
                    Label("macOS \(version)", systemImage: "desktopcomputer")
                }
                Label(analytics.conditions.runtimeVersion.value.isEmpty ? analytics.session.target.environment : analytics.conditions.runtimeVersion.value,
                      systemImage: "shippingbox")
            }
            .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                Text("统计范围：").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Badge(text: model.scope?.label ?? analytics.defaultScope.label,
                      color: (model.scope ?? analytics.defaultScope).kind == .fullSession ? .green : .orange)
                Text("帧 \(AnalyticsFormat.integer(model.statistics?.validCount)) · \(analytics.quality.segmentCount) 个可信分段 · 样本 \(AnalyticsFormat.integer(analytics.sampleCount))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: scope

    private var scopeSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("可信数据范围").font(.headline)
                    Text("所有数字必须带范围；分段不代表整场")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        if let full = analytics.scopeOptions.first(where: { $0.kind == .fullSession }) {
                            Button(full.label) { select(full) }
                        }
                        if !analytics.segments.isEmpty {
                            Divider()
                            ForEach(analytics.segments) { segment in
                                Button("\(segment.scope.label) · \(segment.frameCount) 帧 · \(AnalyticsFormat.number(segment.statistics.averageFPS, decimals: 1)) FPS") {
                                    select(segment.scope)
                                }
                            }
                        }
                        if let window = analytics.scopeOptions.first(where: { $0.kind == .aggregateWindow }) {
                            Divider()
                            Button(window.label) { select(window) }
                        }
                    } label: {
                        Label(model.scope?.label ?? analytics.defaultScope.label, systemImage: "scope")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityIdentifier("analytics.scopeMenu")
                }
                if !analytics.segments.isEmpty {
                    SegmentTimeline(segments: analytics.segments, selectedID: model.scope?.segmentID) { segment in
                        select(segment.scope)
                    }
                    segmentTable
                } else if analytics.analysis.level == .windowFPS {
                    Text("只有窗口 FPS，没有可选的逐帧可信分段。窗口统计不参与 Low FPS 与帧时间百分位。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("没有可信逐帧分段：\(analytics.quality.unavailableReason ?? "仅硬件监测")")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            .padding(8)
        }
    }

    private var segmentTable: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                Text("分段").frame(width: 78, alignment: .leading)
                Text("帧数").frame(width: 62, alignment: .trailing)
                Text("平均 FPS").frame(width: 78, alignment: .trailing)
                Text("1% Low").frame(width: 72, alignment: .trailing)
                Text("P95/P99 ms").frame(width: 120, alignment: .trailing)
                Text("时长").frame(width: 66, alignment: .trailing)
                Spacer()
            }
            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(analytics.segments) { segment in
                Button {
                    select(segment.scope)
                } label: {
                    HStack(spacing: 0) {
                        HStack(spacing: 4) {
                            Text("#\(segment.index + 1)")
                            if segment.lowSampleWarning {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption2).foregroundStyle(.orange)
                                    .help("1% 尾部少于 10 帧，低样本量")
                            }
                            if let full = analytics.analysis.fullStatistics, full.validCount == segment.frameCount,
                               analytics.analysis.segments.count == 1 {
                                Image(systemName: "checkmark.seal").font(.caption2).foregroundStyle(.green)
                            }
                        }.frame(width: 78, alignment: .leading)
                        Text("\(segment.frameCount)").frame(width: 62, alignment: .trailing)
                        Text(AnalyticsFormat.number(segment.statistics.averageFPS, decimals: 2)).frame(width: 78, alignment: .trailing)
                        Text(AnalyticsFormat.number(segment.statistics.onePercentLowFPS, decimals: 2)).frame(width: 72, alignment: .trailing)
                        Text("\(AnalyticsFormat.number(segment.statistics.p95MS, decimals: 1)) / \(AnalyticsFormat.number(segment.statistics.p99MS, decimals: 1))")
                            .frame(width: 120, alignment: .trailing)
                        Text(AnalyticsFormat.duration(segment.durationSeconds)).frame(width: 66, alignment: .trailing)
                        Spacer()
                    }
                    .font(.caption.monospacedDigit())
                    .padding(.vertical, 3)
                    .padding(.horizontal, 4)
                    .background(model.scope?.segmentID == segment.id ? Color.accentColor.opacity(0.16) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: summary

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("性能摘要").font(.title3.bold())
                Badge(text: model.scope?.kind.title ?? "汇总", color: (model.scope?.kind ?? .unavailable) == .fullSession ? .green : .orange)
                Spacer()
                Text(model.scope?.detail ?? "")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help(model.scope?.detail ?? "")
            }
            let frameCards = analytics.frameCards(for: model.scope ?? analytics.defaultScope, statistics: model.statistics)
            if frameCards.isEmpty {
                frameUnavailablePanel
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 172, maximum: 260), spacing: 10)], spacing: 10) {
                    ForEach(frameCards) { card in MetricTile(card: card) }
                }
            }
            if !analytics.windowFPS.isEmpty {
                if (model.scope ?? analytics.defaultScope).kind != .aggregateWindow {
                    HStack {
                        Text("窗口 FPS（独立口径）").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(analytics.windowFPSNote ?? "")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            .help(analytics.windowFPSNote ?? "")
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 172, maximum: 260), spacing: 10)], spacing: 10) {
                    ForEach(analytics.windowFPS) { card in MetricTile(card: card) }
                }
            }
            hardwareSummary
        }
    }

    private var frameUnavailablePanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("该统计范围没有逐帧 FPS 统计", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(.orange)
            Text(analytics.quality.unavailableReason ?? "没有跨两个连续 HUD 批次且达到 60 帧的可信区间。")
                .font(.caption).foregroundStyle(.secondary)
            Text("1% Low、0.1% Low 和帧时间百分位需要可信逐帧数据。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
    }

    private var hardwareSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("硬件采样").font(.subheadline.weight(.semibold))
                Text("全会话 · 按来源与 Scope 分列").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                if analytics.hardwareCards.count > 8 {
                    Button(showAllHardware ? "收起" : "全部 \(analytics.hardwareCards.count) 项") { showAllHardware.toggle() }
                        .buttonStyle(.link)
                }
            }
            let visible = showAllHardware ? analytics.hardwareCards : keyHardwareCards
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 172, maximum: 260), spacing: 10)], spacing: 10) {
                ForEach(visible) { card in MetricTile(card: card) }
            }
        }
    }

    private var keyHardwareCards: [AnalyticsMetricCard] {
        let preferred = ["systemCPU", "processCPU", "gpuUtilization", "processMemory", "systemMemoryUsed", "cpuPower", "gpuPower", "cpuTemperature", "gpuTemperature"]
        var result: [AnalyticsMetricCard] = []
        for id in preferred {
            if let card = analytics.hardwareCards.first(where: { $0.id.hasPrefix(id + "|") || $0.id == id }) {
                result.append(card)
            }
        }
        if result.isEmpty { return Array(analytics.hardwareCards.prefix(6)) }
        return result
    }

    // MARK: quality

    private var qualitySection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("数据质量").font(.headline)
                    Spacer()
                    Text(analytics.quality.dataSource ?? "无逐帧来源")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        .help(analytics.quality.dataSource ?? "")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 200), spacing: 8)], spacing: 8) {
                    QualityStat(label: "原始 HUD 帧", value: AnalyticsFormat.integer(analytics.quality.totalFrames))
                    QualityStat(label: "合格帧", value: AnalyticsFormat.integer(analytics.quality.eligibleFrames))
                    QualityStat(label: "不合格帧", value: AnalyticsFormat.integer(analytics.quality.excludedFrames))
                    QualityStat(label: "合格帧比例", value: AnalyticsFormat.percent(analytics.quality.eligibleFrameRatio),
                                note: "帧数量比例，非时间覆盖率")
                    QualityStat(label: "可信分段", value: "\(analytics.quality.segmentCount)")
                    QualityStat(label: "HUD 批次", value: "\(analytics.quality.batchCount)")
                    QualityStat(label: "缺失帧号", value: analytics.quality.missingSequenceCount.map(String.init) ?? "—")
                    QualityStat(label: "图层验证", value: analytics.quality.layerVerified ? "已验证" : "未验证",
                                note: analytics.quality.layerName)
                    QualityStat(label: "1% Low 尾部样本", value: analytics.quality.lowTailSampleCount.map(String.init) ?? "—",
                                note: analytics.quality.tailSampleWarning ? "少于 10 帧" : "满足样本量")
                }
                if !analytics.quality.exclusions.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("排除原因").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(analytics.quality.exclusions.sorted { $0.value > $1.value }, id: \.key) { reason, count in
                            HStack {
                                Text(reason).font(.caption)
                                Spacer()
                                Text("\(count) 帧").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !analytics.quality.boundaries.isEmpty {
                    Text("边界：" + analytics.quality.boundaries.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: "；"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                ForEach(analytics.quality.notes, id: \.self) { note in
                    Text(note).font(.caption2).foregroundStyle(.secondary)
                }
                if let reason = analytics.quality.unavailableReason, analytics.quality.segmentCount == 0 {
                    Text(reason).font(.caption).foregroundStyle(.orange)
                }
            }
            .padding(8)
        }
    }

    // MARK: conditions

    private var conditionsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("测试条件").font(.headline)
                    Text("自动检测 · 用户标注 · 推断 · 不可用")
                        .font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Button("编辑测试条件") { showConditionsEditor = true }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 360), spacing: 10)], spacing: 10) {
                    ForEach(analytics.summary) { field in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(field.label).font(.caption).foregroundStyle(.secondary)
                                OriginBadge(origin: field.origin)
                            }
                            Text(field.value).font(.callout).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
                        .help(field.detail ?? field.value)
                    }
                }
                DisclosureGroup("技术详情（进程、图层、来源、日志）", isExpanded: $showTechnical) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 420), spacing: 8)], spacing: 8) {
                        ForEach(analytics.technical) { field in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(field.label).font(.caption2).foregroundStyle(.secondary)
                                Text(field.value).font(.caption).textSelection(.enabled)
                                    .lineLimit(2).help(field.detail ?? field.value)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(.top, 6)
                }
                if !analytics.scenes.isEmpty {
                    Text("场景区间：" + analytics.scenes.map { scene in
                        "\(scene.label)（\(scene.endedAt == nil ? "未结束" : "批次时间无法精确分配")）"
                    }.joined(separator: "；"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if analytics.markerCount > 0 || analytics.issueCount > 0 {
                    Text("事件标记 \(analytics.markerCount) 个 · 采集问题 \(analytics.issueCount) 条")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                ForEach(analytics.issues.prefix(4)) { issue in
                    Text("\(issue.source)：\(issue.message)").font(.caption2).foregroundStyle(.orange)
                }
            }
            .padding(8)
        }
    }

    // MARK: footer actions

    private var footerActions: some View {
        HStack(spacing: 10) {
            Text("统计口径：\(StatisticsMethod.description)")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                .help(StatisticsMethod.description)
            Spacer()
            Menu("导出数据") {
                Button("导出指标 CSV") { appModel.export("csv", sessionID: analytics.session.id) }
                Button("导出逐帧 CSV") { appModel.export("frames.csv", sessionID: analytics.session.id) }
                Button("导出 JSON") { appModel.export("json", sessionID: analytics.session.id) }
            }
            .fixedSize()
        }
    }

    private func select(_ scope: StatisticsScope) {
        Task { await model.selectScope(scope) }
    }

    private func evidenceColor(_ level: FrameEvidenceLevel) -> Color {
        switch level {
        case .completeFrames: .green
        case .trustedSegments: .orange
        case .windowFPS: .blue
        case .hardwareOnly, .unassociated: .gray
        }
    }
}

// MARK: - Reusable views

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }
}

struct OriginBadge: View {
    let origin: FieldOrigin
    var body: some View {
        Text(origin.title)
            .font(.caption2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
    private var color: Color {
        switch origin {
        case .detected: .blue
        case .userConfirmed: .green
        case .inferred: .orange
        case .unknown: .gray
        }
    }
}

struct Notice: View {
    let text: String
    var isWarning: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isWarning ? .orange : .secondary)
            Text(text).font(.callout)
            Spacer()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((isWarning ? Color.orange : Color.secondary).opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct MetricTile: View {
    let card: AnalyticsMetricCard
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(card.title).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 4)
                Text(card.quality.title).font(.caption2)
                    .foregroundStyle(qualityColor)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(card.valueText).font(.title3.bold()).monospacedDigit()
                    .foregroundStyle(card.numericValue == nil ? .secondary : .primary)
                if card.numericValue != nil, !card.valueText.contains(card.unit) {
                    Text(card.unit).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(card.scope.shortLabel + " · " + card.source)
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            if let note = card.note {
                Text(note).font(.caption2).foregroundStyle(card.quality == .lowSample ? Color.orange : Color.secondary.opacity(0.75))
                    .lineLimit(2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10).fill(qualityColor.opacity(0.55)).frame(height: 2)
        }
        .help("\(card.title)：\(card.valueText) \(card.unit)\n范围：\(card.scope.label) — \(card.scope.detail)\n来源：\(card.source)\n\(card.note ?? "")")
    }

    private var qualityColor: Color {
        switch card.quality {
        case .verified: .green
        case .windowAggregate: .blue
        case .lowSample: .orange
        case .unavailable: .gray
        case .informational: .secondary
        }
    }
}

private struct QualityStat: View {
    let label: String
    let value: String
    var note: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.semibold)).monospacedDigit()
            if let note { Text(note).font(.caption2).foregroundStyle(.tertiary).lineLimit(2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(7)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct SegmentTimeline: View {
    let segments: [SegmentSummary]
    let selectedID: UUID?
    let onSelect: (SegmentSummary) -> Void
    var body: some View {
        let maxFrames = segments.map(\.frameCount).max() ?? 1
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(segments) { segment in
                    Button {
                        onSelect(segment)
                    } label: {
                        VStack(spacing: 2) {
                            Text("#\(segment.index + 1)").font(.caption2)
                            Text("\(segment.frameCount)").font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: max(34, min(110, CGFloat(segment.frameCount) / CGFloat(maxFrames) * 110)), height: 36)
                        .background(segment.id == selectedID ? Color.accentColor.opacity(0.28) : Color.secondary.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(segment.id == selectedID ? Color.accentColor : .clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("分段 #\(segment.index + 1)：\(segment.frameCount) 帧，\(AnalyticsFormat.number(segment.statistics.averageFPS, decimals: 2)) FPS")
                }
            }
            .padding(.vertical, 2)
        }
        .frame(height: 44)
    }
}

private struct SelectionSummaryView: View {
    let analytics: SessionAnalytics
    let selection: SelectedRangeStatistics
    let onClear: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("选区统计", systemImage: "selection.pin.in.out")
                        .font(.headline)
                    Text(selection.scope.detail).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if selection.gapCount > 0 {
                        Badge(text: "含 \(selection.gapCount) 个缺口", color: .orange)
                    }
                    Button("清除选区", action: onClear)
                }
                if let statistics = selection.statistics {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 240), spacing: 8)], spacing: 8) {
                        ForEach(analytics.frameCards(for: selection.scope, statistics: statistics)) { card in
                            MetricTile(card: card)
                        }
                    }
                    if let reason = selection.reason {
                        Text(reason).font(.caption).foregroundStyle(.orange)
                    }
                    Text("选区统计使用原始有效帧重新计算，不使用图表降采样点。")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text(selection.reason ?? "选区内没有有效帧").font(.callout).foregroundStyle(.orange)
                }
            }
            .padding(8)
        }
    }
}
