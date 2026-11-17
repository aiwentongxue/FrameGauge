import SwiftUI
import Charts
import AppKit
import FrameGaugeCore

/// Renders a single-page 16:9 report at the exact requested pixel size.
/// The SwiftUI tree is laid out at 1600×900 and rasterised at `width/1600`
/// scale, so 4K text and lines are vector-rendered rather than upscaled.
@MainActor
enum ReportPNGRenderer {
    static func render(_ report: BenchmarkReport, to url: URL, width: Int, includeCharts: Bool = true) throws {
        let designWidth: CGFloat = 1600
        let designHeight: CGFloat = 900
        let content = ReportExportView(report: report, includeCharts: includeCharts)
            .frame(width: designWidth, height: designHeight)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: designWidth, height: designHeight)
        renderer.scale = CGFloat(width) / designWidth
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw RenderError.render
        }
        try png.write(to: url)
    }

    enum RenderError: LocalizedError {
        case render
        var errorDescription: String? { "无法按目标分辨率渲染报告" }
    }
}

private struct ReportExportView: View {
    let report: BenchmarkReport
    let includeCharts: Bool
    private var p: ReportPalette { ReportPalette(theme: report.theme) }

    private var kpiMetrics: [ReportMetric] {
        let ids = ["averageFPS", "onePercentLow", "pointOnePercentLow", "averageFrameTime",
                   "p95FrameTime", "p99FrameTime", "gpuFrameTime", "validFrames"]
        return ids.compactMap { id in report.metrics.first { $0.id == id } }
    }

    private var metadata: [ReportField] {
        let ids = ["date", "chip", "macos", "runtime", "backend", "memory"]
        return ids.compactMap { id in report.header.first { $0.id == id } }
    }

    private var conditionFields: [ReportField] {
        let ids = ["scope", "scopeDetail", "display", "gameOutput", "quality", "scene", "upscaling", "frameGeneration"]
        return ids.compactMap { id in report.header.first { $0.id == id } }.filter { !$0.value.isEmpty }
    }

    private var rangeCard: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("统计边界").font(.system(size: 9, weight: .semibold)).foregroundStyle(p.text)
                Text(report.warnings.first ?? "本报告仅使用当前统计范围与原始帧，不外推至整场会话。")
                    .font(.system(size: 8)).foregroundStyle(report.warnings.isEmpty ? p.secondary : p.orange)
                    .lineLimit(1)
                Text(report.scope.detail).font(.system(size: 8)).foregroundStyle(p.secondary).lineLimit(1)
            }
            Spacer()
            Text(report.scope.label).font(.system(size: 8.5, weight: .semibold)).foregroundStyle(p.accent)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(p.accent.opacity(0.14), in: Capsule())
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background(p.chip.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
    }

    private var footerItems: [ReportFooterItem] {
        let ids = ["source", "scope", "quality", "lowSample", "limits"]
        return ids.compactMap { id in report.footer.first { $0.id == id } }
    }

    private var selectedCharts: [ReportChartSpec] {
        var result: [ReportChartSpec] = []
        for kind in [ReportChartKind.fps, .frameTime, .cpuUtilization, .gpuUtilization, .power, .memory] {
            if let spec = report.charts.first(where: { $0.kind == kind }) { result.append(spec) }
        }
        if result.isEmpty, let first = report.charts.first { result = [first] }
        return Array(result.prefix(6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            HStack(alignment: .top, spacing: 18) {
                leftColumn.frame(width: 610, alignment: .topLeading)
                rightColumn
            }
            footer
        }
        .padding(40)
        .frame(width: 1600, height: 900, alignment: .topLeading)
        .background(p.background)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("FrameGauge 性能报告").font(.system(size: 15, weight: .semibold)).foregroundStyle(p.secondary)
                    Text(report.gameName.isEmpty ? "未命名会话" : report.gameName)
                        .font(.system(size: 42, weight: .bold)).foregroundStyle(p.text).lineLimit(1)
                    Text("\(report.generatedAt.formatted(date: .abbreviated, time: .shortened)) · \(report.scope.label)")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(p.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("BENCHMARK REPORT").font(.system(size: 11, weight: .semibold)).foregroundStyle(p.accent)
                    Text("FrameGauge 0.4.0").font(.system(size: 12, weight: .medium)).foregroundStyle(p.secondary)
                }
            }
            HStack(spacing: 7) {
                ForEach(metadata) { field in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(field.label).font(.system(size: 8)).foregroundStyle(p.secondary)
                        Text(field.value).font(.system(size: 10, weight: .medium)).foregroundStyle(p.text).lineLimit(1)
                    }
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(p.chip, in: RoundedRectangle(cornerRadius: 5))
                }
                Spacer(minLength: 0)
                if let warning = report.warnings.first {
                    Text(warning).font(.system(size: 9, weight: .medium)).foregroundStyle(p.orange)
                        .lineLimit(1).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(p.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            .frame(height: 36)
        }
        .frame(height: 118, alignment: .topLeading)
    }

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("关键指标")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(kpiMetrics) { metric in
                    metricCard(metric)
                }
            }
            sectionTitle("测试条件")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 6) {
                ForEach(conditionFields.prefix(6)) { field in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(field.label).font(.system(size: 8)).foregroundStyle(p.secondary)
                        Text(field.value).font(.system(size: 9.5, weight: .medium)).foregroundStyle(p.text).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            rangeCard
            sectionTitle("统计口径与限制")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(footerItems) { item in
                    HStack(alignment: .top, spacing: 5) {
                        Text(item.title).font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(item.isWarning ? p.orange : p.text).frame(width: 72, alignment: .leading)
                        Text(item.text).font(.system(size: 8.5)).foregroundStyle(p.secondary)
                            .lineLimit(item.id == "limits" ? 3 : 2)
                    }
                }
            }
            sectionTitle("报告说明")
            VStack(alignment: .leading, spacing: 3) {
                noteLine("FPS 与 Frame Time 来自同一批有效帧；Low FPS 是帧区间统计，不是时间覆盖。")
                noteLine("硬件曲线按真实采样墙钟时间绘制，不与帧序号或重建时间轴做虚假同步。")
                noteLine("排名与“更优”高亮仅在同指标、同单位、同来源、同范围、同样本量时成立。")
            }
            sectionTitle("可复现性")
            VStack(alignment: .leading, spacing: 3) {
                noteLine("会话 ID：\(report.sessionID.uuidString.prefix(8))；同一统计范围内的数值与界面使用同一份原始帧。")
                noteLine("报告只读原始记录，不修改帧、不填补缺口、不把分段结果外推为完整会话。")
            }
            Spacer(minLength: 0)
        }
    }

    private var rightColumn: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(selectedCharts) { spec in
                ReportChartBox(spec: spec, palette: p)
                    .frame(height: selectedCharts.count >= 6 ? 112 : 135)
            }
            if selectedCharts.isEmpty {
                ContentUnavailableView("没有可绘制的曲线", systemImage: "chart.xyaxis.line")
                    .foregroundStyle(p.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var footer: some View {
        HStack {
            Text("数据来源可审计；缺失值不填 0、不插值。HUD 批次时间不代表逐帧绝对上屏时间。")
                .font(.system(size: 8.5)).foregroundStyle(p.secondary)
            Spacer()
            Text("统计范围：\(report.scope.label)").font(.system(size: 8.5, weight: .medium)).foregroundStyle(p.secondary)
        }
        .frame(height: 14)
    }

    private func noteLine(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Text("•").font(.system(size: 8)).foregroundStyle(p.accent)
            Text(text).font(.system(size: 8)).foregroundStyle(p.secondary).lineLimit(2)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased()).font(.system(size: 9, weight: .semibold)).tracking(0.6).foregroundStyle(p.secondary)
    }

    private func metricCard(_ metric: ReportMetric) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(metric.label).font(.system(size: 8.5, weight: .medium)).foregroundStyle(p.secondary).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(metric.displayText).font(.system(size: 22, weight: .bold)).foregroundStyle(metric.isAvailable ? p.text : p.secondary)
                Text(metric.unit).font(.system(size: 8)).foregroundStyle(p.secondary)
            }.lineLimit(1)
            Text(metric.qualityNote ?? metric.scopeLabel).font(.system(size: 7.5)).foregroundStyle(p.secondary).lineLimit(1)
        }
        .padding(.horizontal, 7).padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 63, alignment: .leading)
        .background(p.card, in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .topLeading) {
            Rectangle().fill(metric.isAvailable ? p.accent : p.secondary.opacity(0.35))
                .frame(width: 2).clipShape(RoundedRectangle(cornerRadius: 1))
        }
    }
}

private struct ReportChartBox: View {
    let spec: ReportChartSpec
    let palette: ReportPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(spec.title).font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.text)
                Text(spec.unit).font(.system(size: 7.5)).foregroundStyle(palette.secondary)
                Spacer()
                Text(spec.scopeLabel).font(.system(size: 7.5)).foregroundStyle(palette.secondary).lineLimit(1)
            }
            if let frame = spec.frameSeries, !frame.isEmpty {
                ReportFramePlot(spec: spec, series: frame, palette: palette)
            } else if !spec.metricSeries.isEmpty {
                ReportMetricPlot(spec: spec, palette: palette)
            } else {
                Text("不可用 · 该会话没有可靠对应采样")
                    .font(.system(size: 9)).foregroundStyle(palette.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(palette.card, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct ReportFramePlot: View {
    let spec: ReportChartSpec
    let series: FrameChartSeries
    let palette: ReportPalette

    var body: some View {
        Chart {
            ForEach(series.runs) { run in
                ForEach(run.points) { point in
                    LineMark(x: .value("x", point.x),
                             y: .value("y", value(point)),
                             series: .value("run", run.index))
                        .foregroundStyle(spec.kind == .fps ? palette.accent : palette.teal)
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            if let threshold = spec.longThresholdMS {
                RuleMark(y: .value("threshold", threshold))
                    .lineStyle(StrokeStyle(lineWidth: 0.8, dash: [3, 2]))
                    .foregroundStyle(palette.orange.opacity(0.75))
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(palette.grid)
                AxisTick().foregroundStyle(palette.grid)
                AxisValueLabel {
                    if let x = value.as(Double.self) {
                        Text(x < 100 && series.axisMode == .relativeTime ? String(format: "%.1fs", x) : String(format: "%.0f", x))
                            .font(.system(size: 7)).foregroundStyle(palette.secondary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(palette.grid)
                AxisValueLabel {
                    if let y = value.as(Double.self) { Text(String(format: "%.0f", y)).font(.system(size: 7)).foregroundStyle(palette.secondary) }
                }
            }
        }
        .chartPlotStyle { plot in plot.background(palette.plot).clipShape(RoundedRectangle(cornerRadius: 4)) }
    }

    private func value(_ point: FrameChartPoint) -> Double {
        switch spec.kind {
        case .fps, .windowFPS: point.fps
        case .gpuFrameTime: point.gpuTimeMS ?? .nan
        default: point.intervalMS
        }
    }
}

private struct ReportMetricPlot: View {
    let spec: ReportChartSpec
    let palette: ReportPalette
    @State private var nothing = false

    private var input: [MetricChartSeries] { spec.metricSeries }

    var body: some View {
        Chart {
            ForEach(input) { line in
                ForEach(Array(line.runs.enumerated()), id: \.offset) { runIndex, run in
                    ForEach(run) { point in
                        LineMark(x: .value("time", point.date),
                                 y: .value("value", normalized(point.value, unit: line.unit)),
                                 series: .value("series", "\(line.id)|\(runIndex)"))
                            .foregroundStyle(by: .value("series", legendName(line)))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                    }
                }
            }
        }
        .chartLegend(position: .bottom, alignment: .leading, spacing: 1)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(palette.grid)
                AxisTick().foregroundStyle(palette.grid)
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(date.formatted(date: .omitted, time: .shortened)).font(.system(size: 7)).foregroundStyle(palette.secondary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(palette.grid)
                AxisValueLabel {
                    if let y = value.as(Double.self) { Text(axisText(y, unit: input.first?.unit ?? "")).font(.system(size: 7)).foregroundStyle(palette.secondary) }
                }
            }
        }
        .chartLegend(.hidden)
        .chartPlotStyle { plot in plot.background(palette.plot).clipShape(RoundedRectangle(cornerRadius: 4)) }
    }

    private func legendName(_ line: MetricChartSeries) -> String {
        line.metric.title
    }
    private func normalized(_ value: Double, unit: String) -> Double {
        if unit == "B" { return value / 1_073_741_824 }
        if unit == "B/s" { return value / 1_048_576 }
        return value
    }
    private func axisText(_ value: Double, unit: String) -> String {
        switch unit {
        case "B": String(format: "%.1f GB", value)
        case "B/s": String(format: "%.0f MB/s", value)
        case "%": String(format: "%.0f%%", value)
        default: String(format: "%.0f %@", value, unit)
        }
    }
}

private struct ReportPalette {
    let theme: ReportTheme
    var background: Color { theme == .darkProfessional ? Color(red: 0.055, green: 0.063, blue: 0.075) : Color(white: 0.965) }
    var card: Color { theme == .darkProfessional ? Color(red: 0.095, green: 0.108, blue: 0.126) : .white }
    var chip: Color { theme == .darkProfessional ? Color(red: 0.14, green: 0.16, blue: 0.19) : Color(white: 0.90) }
    var plot: Color { theme == .darkProfessional ? Color(red: 0.075, green: 0.086, blue: 0.10) : Color(white: 0.975) }
    var text: Color { theme == .darkProfessional ? Color(red: 0.92, green: 0.94, blue: 0.96) : Color(white: 0.08) }
    var secondary: Color { theme == .darkProfessional ? Color(red: 0.58, green: 0.64, blue: 0.70) : Color(white: 0.38) }
    var grid: Color { theme == .darkProfessional ? Color.white.opacity(0.09) : Color.black.opacity(0.08) }
    var accent: Color { Color(red: 0.30, green: 0.56, blue: 0.98) }
    var teal: Color { Color(red: 0.20, green: 0.74, blue: 0.69) }
    var orange: Color { Color(red: 0.96, green: 0.65, blue: 0.18) }
}
