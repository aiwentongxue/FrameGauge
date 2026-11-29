import SwiftUI
import Charts
import FrameGaugeCore

private struct MetricGroupKey: Hashable, Comparable {
    let unit: String
    let source: String
    let scope: String
    var sourceLabel: String {
        let cleaned = source.replacingOccurrences(of: "libproc", with: "process")
        return cleaned.count > 32 ? String(cleaned.prefix(30)) + "…" : cleaned
    }
    static func < (lhs: MetricGroupKey, rhs: MetricGroupKey) -> Bool {
        (lhs.unit, lhs.source, lhs.scope) < (rhs.unit, rhs.source, rhs.scope)
    }
}

struct PerformanceChartsView: View {
    @ObservedObject var model: AnalyticsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("性能曲线").font(.title3.bold())
                Spacer()
                if model.viewport != nil {
                    Badge(text: "视口读取 \(AnalyticsFormat.integer(model.viewport?.count)) 帧", color: .blue)
                    Button("恢复完整范围") {
                        Task { await model.reloadChart(viewport: nil) }
                    }
                    .accessibilityIdentifier("chart.reset")
                }
            }
            frameSection
            hardwareSection
        }
    }

    // MARK: frame charts

    @ViewBuilder
    private var frameSection: some View {
        if let analytics = model.current {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("帧级曲线").font(.headline)
                        Picker("X 轴", selection: Binding(
                            get: { model.axisMode },
                            set: { mode in Task { await model.setAxisMode(mode) } }
                        )) {
                            ForEach(ChartAxisMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 260)
                        Spacer()
                        longThresholdMenu
                    }
                    if let chart = model.chart, !chart.isEmpty {
                        Text(model.axisMode.explanation + " 长帧阈值仅用于当前分析标注。")
                            .font(.caption2).foregroundStyle(.secondary)
                        FrameMetricChart(model: model, series: chart, kind: .fps,
                                         statistics: model.statistics,
                                         sourceNote: chart.sourceNote)
                            .frame(height: 235)
                        FrameMetricChart(model: model, series: chart, kind: .frameTime,
                                         statistics: model.statistics,
                                         sourceNote: chart.sourceNote)
                            .frame(height: 235)
                    } else if analytics.analysis.level == .windowFPS {
                        Text("只有窗口 FPS：不会把它插值成逐帧 FPS，也不绘制假的 Frame Time。")
                            .font(.caption).foregroundStyle(.orange)
                        let windowSeries = model.metricSeries.filter { $0.metric == .fps }
                        if !windowSeries.isEmpty {
                            MetricChartGroupView(series: windowSeries, title: "窗口 FPS（每秒聚合）")
                                .frame(height: 210)
                        }
                    } else {
                        ContentUnavailableView("没有可绘制的逐帧数据", systemImage: "waveform.slash",
                                               description: Text(analytics.quality.unavailableReason ?? "仅硬件监测"))
                            .frame(height: 180)
                    }
                    if let status = model.statusText {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text(status).font(.caption) }
                    }
                }
                .padding(10)
            }
        }
    }

    private var longThresholdMenu: some View {
        Menu {
            ForEach([16.67, 33.33, 50.0], id: \.self) { value in
                Button("\(AnalyticsFormat.number(value, decimals: 2)) ms") {
                    model.setLongFrameThreshold(value)
                }
            }
        } label: {
            Label("长帧阈值 \(AnalyticsFormat.number(model.longFrameThresholdMS, decimals: 2)) ms", systemImage: "timer")
        }
        .fixedSize()
        .help("这是用户选择的分析阈值，不是所有刷新率的通用掉帧标准")
        .contextMenu {
            Button("16.67 ms · 60 Hz") { model.setLongFrameThreshold(16.67) }
            Button("33.33 ms · 30 Hz") { model.setLongFrameThreshold(33.33) }
            Button("50 ms") { model.setLongFrameThreshold(50) }
        }
    }

    // MARK: hardware

    @State private var category: MetricChartCategory = .cpu
    @State private var hidden: Set<String> = []

    private var hardwareSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("硬件曲线").font(.headline)
                    Picker("类别", selection: $category) {
                        ForEach(MetricChartCategory.allCases) { category in
                            Text(category.title).tag(category)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 520)
                    Spacer()
                    metricVisibilityMenu
                }
                let series = visibleSeries
                if series.isEmpty {
                    ContentUnavailableView("该类别没有可靠采样", systemImage: "chart.xyaxis.line")
                        .frame(height: 130)
                } else {
                    let groups = Dictionary(grouping: series) {
                        MetricGroupKey(unit: $0.unit, source: $0.source, scope: $0.scope)
                    }
                    ForEach(groups.keys.sorted(), id: \.self) { key in
                        let group = groups[key] ?? []
                        MetricChartGroupView(series: group,
                                             title: "\(category.title) · \(unitLabel(key.unit)) · \(key.sourceLabel)")
                            .frame(height: chartHeight(for: group.count))
                    }
                    Text(category.unitHint).font(.caption2).foregroundStyle(.secondary)
                    Text("硬件曲线使用真实采样墙钟时间；不与帧时间轴做虚假同步。不同来源、接口和 Scope 独立成线，不混合。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(10)
        }
        .onChange(of: category) { _, _ in hidden = [] }
    }

    private var visibleSeries: [MetricChartSeries] {
        model.metricSeries.filter { series in
            isInCategory(series.metric, category) && !hidden.contains(series.id)
        }
    }

    private var metricVisibilityMenu: some View {
        Menu {
            ForEach(model.metricSeries.filter { isInCategory($0.metric, category) }) { series in
                Button {
                    if hidden.contains(series.id) { hidden.remove(series.id) } else { hidden.insert(series.id) }
                } label: {
                    Label("\(series.displayName) · \(series.source)", systemImage: hidden.contains(series.id) ? "circle" : "checkmark.circle.fill")
                }
            }
            Divider()
            Button("全部显示") { hidden = [] }
            Button("隐藏每核心") { hidden.formUnion(model.metricSeries.filter { $0.metric == .coreCPU }.map(\.id)) }
        } label: {
            Label("指标显示", systemImage: "eye")
        }
        .fixedSize()
    }

    private func isInCategory(_ metric: MetricID, _ category: MetricChartCategory) -> Bool {
        switch category {
        case .cpu: metric.category == "CPU"
        case .gpu: metric.category == "GPU"
        case .power: metric.category == "电源"
        case .memory: metric.category == "内存"
        case .disk: metric.category == "磁盘"
        case .network: metric.category == "网络"
        case .battery: metric.category == "电源" && [.batteryPercent, .batteryPower, .batteryVoltage, .batteryCurrent, .onBattery, .batteryCharging].contains(metric)
        }
    }

    private func unitLabel(_ unit: String) -> String {
        switch unit {
        case "B": "字节"
        case "B/s": "速率"
        case "%": "占用率"
        case "W": "功率"
        case "°C": "温度"
        case "MHz": "频率"
        case "rpm": "风扇"
        case "级": "分级"
        case "fps": "窗口 FPS"
        default: unit
        }
    }

    private func chartHeight(for count: Int) -> CGFloat {
        min(300, max(170, CGFloat(120 + 16 * min(count, 8))))
    }
}

// MARK: - Frame metric chart

private enum FrameMetricKind {
    case fps
    case frameTime

    var title: String { self == .fps ? "FPS" : "Frame Time" }
    var unit: String { self == .fps ? "fps" : "ms" }
}

private struct FrameMetricChart: View {
    @ObservedObject var model: AnalyticsModel
    let series: FrameChartSeries
    let kind: FrameMetricKind
    let statistics: FrameStatistics?
    let sourceNote: String

    @State private var visibleDomain: ClosedRange<Double>?
    @State private var hovered: FrameChartPoint?
    @State private var hoverLocation: CGPoint?
    @State private var selectionMode = false
    @State private var selectionStart: Double?
    @State private var selectionCurrent: Double?
    @State private var panBase: ClosedRange<Double>?
    @State private var zoomBase: ClosedRange<Double>?
    @State private var revision = 0

    private var allPoints: [FrameChartPoint] { series.runs.flatMap(\.points) }

    private var fullDomain: ClosedRange<Double> {
        let values = allPoints.map(\.x)
        guard let lower = values.min(), let upper = values.max() else { return 0...1 }
        guard upper > lower else { return (lower - 0.5)...(lower + 0.5) }
        let padding = (upper - lower) * 0.02
        return (lower - padding)...(upper + padding)
    }

    private var domain: ClosedRange<Double> { visibleDomain ?? fullDomain }

    private var yDomain: ClosedRange<Double> {
        switch kind {
        case .fps:
            let values = allPoints.map(\.fps).filter(\.isFinite)
            let lower = 0.0
            let upper = max((values.max() ?? 60) * 1.15, 1)
            return lower...upper
        case .frameTime:
            let values = allPoints.map(\.intervalMS)
            let upper = max((values.max() ?? 33.33) * 1.12, 33.34)
            return 0...upper
        }
    }

    private var averageReference: Double? {
        switch kind {
        case .fps: statistics?.averageFPS
        case .frameTime: statistics?.averageIntervalMS
        }
    }

    private var percentileReferences: [Double] {
        switch kind {
        case .fps: []
        case .frameTime: [statistics?.p95MS, statistics?.p99MS].compactMap { $0 }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(kind == .fps ? "FPS 曲线" : "Frame Time 曲线").font(.subheadline.weight(.semibold))
                if let statistics {
                    Text(kind == .fps
                         ? "\(AnalyticsFormat.number(statistics.averageFPS, decimals: 1)) fps · \(statistics.validCount) 帧"
                         : "平均 \(AnalyticsFormat.number(statistics.averageIntervalMS, decimals: 1)) ms · P95 \(AnalyticsFormat.number(statistics.p95MS, decimals: 1)) · P99 \(AnalyticsFormat.number(statistics.p99MS, decimals: 1)) · \(statistics.validCount) 帧")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("框选统计", isOn: $selectionMode)
                    .toggleStyle(.button).controlSize(.small)
                Button {
                    visibleDomain = nil
                    hovered = nil
                    selectionStart = nil; selectionCurrent = nil
                    if model.viewport != nil { Task { await model.reloadChart(viewport: nil) } }
                } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .help("恢复完整范围")
            }
            Chart {
                ForEach(series.runs) { run in
                    ForEach(run.points) { point in
                        LineMark(x: .value("x", point.x), y: .value(kind.title, value(point)),
                                 series: .value("连续区间", run.index))
                            .foregroundStyle(kind == .fps ? Color.blue : Color.teal)
                    }
                    ForEach(run.points.filter(\.isLongFrame)) { point in
                        PointMark(x: .value("x", point.x), y: .value(kind.title, value(point)))
                            .foregroundStyle(.orange)
                            .symbolSize(5)
                    }
                }
                if let threshold = thresholdValue {
                    RuleMark(y: .value("长帧阈值", threshold))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(.orange.opacity(0.8))
                        .annotation(position: .bottom, alignment: .trailing, spacing: 2) {
                            Text("阈值 \(AnalyticsFormat.number(threshold, decimals: 1)) \(kind.unit)")
                                .font(.caption2).foregroundStyle(.orange)
                        }
                }
                if let averageReference {
                    RuleMark(y: .value("平均", averageReference))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [6, 4]))
                        .foregroundStyle(.secondary)
                        .annotation(position: .top, alignment: .trailing, spacing: 2) {
                            Text("平均 \(AnalyticsFormat.number(averageReference, decimals: 2)) \(kind.unit)")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                }
                ForEach(percentileReferences.indices, id: \.self) { index in
                    RuleMark(y: .value("百分位", percentileReferences[index]))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
                        .foregroundStyle(index == 0 ? Color.purple.opacity(0.7) : Color.pink.opacity(0.7))
                }
                ForEach(series.gaps.filter { domain.contains($0.x) }) { gap in
                    RuleMark(x: .value("缺口", gap.x))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 5]))
                        .foregroundStyle(.orange.opacity(0.45))
                }
                if let start = selectionStart, let current = selectionCurrent {
                    RectangleMark(xStart: .value("start", min(start, current)),
                                  xEnd: .value("end", max(start, current)),
                                  yStart: .value("low", yDomain.lowerBound),
                                  yEnd: .value("high", yDomain.upperBound))
                        .foregroundStyle(Color.accentColor.opacity(0.12))
                }
                if let hovered {
                    RuleMark(x: .value("hover", hovered.x))
                        .foregroundStyle(.secondary.opacity(0.6))
                    PointMark(x: .value("hover", hovered.x), y: .value(kind.title, value(hovered)))
                        .foregroundStyle(.primary)
                        .symbolSize(26)
                    PointMark(x: .value("hover", hovered.x), y: .value(kind.title, value(hovered)))
                        .foregroundStyle(kind == .fps ? Color.blue : Color.teal)
                        .symbolSize(16)
                        .annotation(position: .top, spacing: 4) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(AnalyticsFormat.number(kind == .fps ? hovered.fps : hovered.intervalMS, decimals: kind == .fps ? 1 : 2)) \(kind.unit)")
                                Text("帧 #\(hovered.sequence) · \(hovered.segmentID == nil ? "选区" : "可信分段")")
                                Text(timeLabel(hovered.x))
                            }
                            .font(.caption2)
                            .padding(4)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                        }
                }
            }
            .chartXScale(domain: domain)
            .chartYScale(domain: yDomain)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { value in
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel {
                        if let x = value.as(Double.self) {
                            Text(axisLabel(x)).font(.caption2)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel {
                        if let y = value.as(Double.self) {
                            Text(String(format: "%.0f", y)).font(.caption2)
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    let rect = plotRect(proxy: proxy, geometry: geometry)
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                guard !selectionMode else { return }
                                hoverLocation = location
                                hovered = nearestPoint(at: location, rect: rect, proxy: proxy)
                            case .ended:
                                hovered = nil; hoverLocation = nil
                            }
                        }
                        .gesture(dragGesture(proxy: proxy, rect: rect))
                        .simultaneousGesture(zoomGesture(proxy: proxy, rect: rect))
                }
            }
            .onChange(of: revision) { _, _ in
                hovered = nil; visibleDomain = nil; selectionStart = nil; selectionCurrent = nil
            }
            .onChange(of: model.chartRevision) { _, newValue in revision = newValue }
            Text(sourceNote).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var thresholdValue: Double? {
        guard kind == .frameTime else { return nil }
        return model.longFrameThresholdMS
    }

    private func value(_ point: FrameChartPoint) -> Double {
        kind == .fps ? point.fps : point.intervalMS
    }

    private func timeLabel(_ x: Double) -> String {
        if model.axisMode == .relativeTime { return "重建 \(AnalyticsFormat.number(x, decimals: 2)) s" }
        return "帧序号 \(Int(x.rounded()))"
    }

    private func axisLabel(_ x: Double) -> String {
        if model.axisMode == .relativeTime { return String(format: "%.1fs", x) }
        return String(format: "%.0f", x)
    }

    private func plotRect(proxy: ChartProxy, geometry: GeometryProxy) -> CGRect {
        guard let anchor = proxy.plotFrame else { return .zero }
        return geometry[anchor]
    }

    private func nearestPoint(at location: CGPoint, rect: CGRect, proxy: ChartProxy) -> FrameChartPoint? {
        guard rect.width > 1, rect.contains(location) else { return nil }
        let value = proxy.value(atX: location.x - rect.minX, as: Double.self)
        guard let value else { return nil }
        let candidates = allPoints.filter { domain.contains($0.x) }
        guard let nearest = candidates.min(by: { abs($0.x - value) < abs($1.x - value) }) else { return nil }
        let span = domain.upperBound - domain.lowerBound
        let tolerance = span / Double(rect.width) * 12
        return abs(nearest.x - value) <= max(tolerance, 0.001) ? nearest : nil
    }

    private func dragGesture(proxy: ChartProxy, rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { gesture in
                guard rect.width > 1 else { return }
                let x = proxy.value(atX: min(max(gesture.location.x - rect.minX, 0), rect.width), as: Double.self)
                guard let x else { return }
                if selectionMode {
                    if selectionStart == nil {
                        let startX = min(max(gesture.startLocation.x - rect.minX, 0), rect.width)
                        selectionStart = proxy.value(atX: startX, as: Double.self)
                    }
                    selectionCurrent = x
                } else {
                    if panBase == nil { panBase = domain }
                    guard let base = panBase else { return }
                    let span = base.upperBound - base.lowerBound
                    let shift = -Double(gesture.translation.width / rect.width) * span
                    visibleDomain = clamp(base.lowerBound + shift, base.upperBound + shift)
                }
            }
            .onEnded { gesture in
                if selectionMode, let start = selectionStart {
                    let endX = min(max(gesture.location.x - rect.minX, 0), rect.width)
                    if let end = proxy.value(atX: endX, as: Double.self) {
                        finishSelection(start: start, current: end)
                    }
                    selectionStart = nil
                    selectionCurrent = nil
                } else {
                    panBase = nil
                    notifyViewportIfNeeded()
                }
            }
    }

    private func zoomGesture(proxy: ChartProxy, rect: CGRect) -> some Gesture {
        MagnifyGesture()
            .onChanged { gesture in
                if zoomBase == nil { zoomBase = domain }
                guard let base = zoomBase else { return }
                let span = (base.upperBound - base.lowerBound) / max(0.05, gesture.magnification)
                let center = (base.lowerBound + base.upperBound) / 2
                visibleDomain = clamp(center - span / 2, center + span / 2)
            }
            .onEnded { _ in
                zoomBase = nil
                notifyViewportIfNeeded()
            }
    }

    private func clamp(_ lower: Double, _ upper: Double) -> ClosedRange<Double> {
        let full = fullDomain
        let fullSpan = full.upperBound - full.lowerBound
        let minSpan = max(0.02, fullSpan / 2000)
        var span = max(minSpan, upper - lower)
        span = min(span, fullSpan)
        var newLower = lower
        if newLower < full.lowerBound { newLower = full.lowerBound }
        if newLower + span > full.upperBound { newLower = full.upperBound - span }
        return newLower...(newLower + span)
    }

    private func finishSelection(start: Double, current: Double) {
        let lower = min(start, current), upper = max(start, current)
        let scope = series.scope
        guard let firstPoint = allPoints.first, let lastPoint = allPoints.last,
              let segmentID = firstPoint.segmentID, segmentID == lastPoint.segmentID else { return }
        let firstSequence: Int64
        let lastSequence: Int64
        if series.axisMode == .frameSequence {
            guard upper >= firstPoint.x, lower <= lastPoint.x,
                  let startFrame = lower <= firstPoint.x ? firstPoint.sequence : Int64(exactly: lower.rounded(.up)),
                  let endFrame = upper >= lastPoint.x ? lastPoint.sequence : Int64(exactly: upper.rounded(.down)) else { return }
            firstSequence = startFrame
            lastSequence = endFrame
        } else {
            let points = allPoints.filter { $0.x >= lower && $0.x <= upper }
            guard let first = points.first, let last = points.last else { return }
            firstSequence = first.sequence
            lastSequence = last.sequence
        }
        Task {
            await model.selectRange(in: scope, segmentID: segmentID, startSequence: firstSequence, endSequence: lastSequence)
        }
    }

    private func notifyViewportIfNeeded() {
        guard model.axisMode == .frameSequence,
              let visibleDomain, series.rawFrameCount > 5_000 else { return }
        let points = allPoints.filter { visibleDomain.contains($0.x) }
        guard let first = points.first, let last = points.last else { return }
        let count = last.frameIndex - first.frameIndex + 1
        guard count > 100, count < series.rawFrameCount * 9 / 10 else { return }
        Task { await model.reloadChart(viewport: first.frameIndex...last.frameIndex) }
    }
}

// MARK: - Hardware chart

private struct MetricChartGroupView: View {
    let series: [MetricChartSeries]
    let title: String
    @State private var hovered: MetricChartPoint?

    private var allPoints: [MetricChartPoint] { series.flatMap { $0.runs.flatMap { $0 } } }
    private var timeDomain: ClosedRange<Date> {
        let dates = allPoints.map(\.date)
        guard let lower = dates.min(), let upper = dates.max() else {
            let now = Date(); return now.addingTimeInterval(-30)...now
        }
        guard upper > lower else { return lower.addingTimeInterval(-0.5)...lower.addingTimeInterval(0.5) }
        return lower...upper
    }

    private var unit: String { series.first?.unit ?? "" }
    private var isPercent: Bool { unit == "%" }
    private var isBytes: Bool { unit == "B" }
    private var isRate: Bool { unit == "B/s" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold))
            Chart {
                ForEach(series) { line in
                    ForEach(Array(line.runs.enumerated()), id: \.offset) { runIndex, run in
                        ForEach(run) { point in
                            LineMark(x: .value("时间", point.date),
                                     y: .value("值", normalized(point.value)),
                                     series: .value("系列", "\(line.id)|\(runIndex)"))
                                .foregroundStyle(by: .value("指标", line.displayName))
                        }
                    }
                }
                if let hovered {
                    RuleMark(x: .value("hover", hovered.date))
                        .foregroundStyle(.secondary.opacity(0.4))
                    PointMark(x: .value("hover", hovered.date), y: .value("值", normalized(hovered.value)))
                        .foregroundStyle(.primary).symbolSize(22)
                        .annotation(position: .top, overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(hovered.metric.title) · \(display(hovered.value))")
                                Text("\(hovered.scope) · \(hovered.source)").lineLimit(1)
                                Text(hovered.date.formatted(date: .omitted, time: .standard))
                            }
                            .font(.caption2)
                            .padding(4)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                        }
                }
            }
            .chartXScale(domain: timeDomain)
            .chartYScale(domain: yDomain)
            .chartPlotStyle { $0.clipped() }
            .chartLegend(position: .bottom, alignment: .leading, spacing: 6)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { value in
                    AxisGridLine(); AxisTick()
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(date.formatted(date: .omitted, time: .standard)).font(.caption2)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: unit == "级" ? .stride(by: 1) : .automatic) { value in
                    AxisGridLine(); AxisTick()
                    AxisValueLabel {
                        if let y = value.as(Double.self) { Text(axisText(y)).font(.caption2) }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    let rect = plotRect(proxy: proxy, geometry: geometry)
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                guard rect.width > 1, rect.contains(location) else { hovered = nil; return }
                                guard let date = proxy.value(atX: location.x - rect.minX, as: Date.self) else { return }
                                hovered = allPoints.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
                            case .ended:
                                hovered = nil
                            }
                        }
                }
            }
            Text(series.map { $0.sourceLabel + " · " + $0.scope }.prefix(3).joined(separator: "；"))
                .font(.caption2).foregroundStyle(.tertiary).lineLimit(2)
        }
    }

    private var yDomain: ClosedRange<Double> {
        let isProcessCPU = series.contains { $0.metric == .processCPU }
        if isPercent && !isProcessCPU { return 0...100 }
        let values = allPoints.map { normalized($0.value) }.filter(\.isFinite)
        let upper = values.max() ?? 0
        if isPercent {
            return 0...max(100, (upper / 100).rounded(.up) * 100)
        }
        if unit == "级" {
            let highestKnownLevel = series.first?.metric == .thermalState ? 3.0 : 4.0
            return 0...max(highestKnownLevel, upper)
        }
        guard let lower = values.min() else { return 0...1 }
        if lower == upper { return (lower - 1)...(upper + 1) }
        return min(0, lower)...(upper * 1.08)
    }

    private func normalized(_ value: Double) -> Double {
        if isBytes { return value / 1_073_741_824 }
        if isRate { return value / 1_048_576 }
        return value
    }

    private func display(_ value: Double) -> String {
        if isBytes { return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory) }
        if isRate { return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .binary) + "/s" }
        if isPercent { return String(format: "%.1f%%", value) }
        return String(format: "%.2f %@", value, unit)
    }

    private func axisText(_ value: Double) -> String {
        if isBytes { return String(format: "%.1f GB", value) }
        if isRate { return String(format: "%.1f MB/s", value) }
        if isPercent { return String(format: "%.0f%%", value) }
        return String(format: "%.0f", value)
    }

    private func plotRect(proxy: ChartProxy, geometry: GeometryProxy) -> CGRect {
        guard let anchor = proxy.plotFrame else { return .zero }
        return geometry[anchor]
    }
}
