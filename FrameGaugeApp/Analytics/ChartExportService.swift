import SwiftUI
import Charts
import AppKit
import FrameGaugeCore

@MainActor
enum ChartExportService {
    enum Target: String, CaseIterable, Identifiable {
        case fps, frameTime, utilization, power, memory, windowFPS
        var id: String { rawValue }
        var title: String {
            switch self {
            case .fps: "FPS 曲线"
            case .frameTime: "Frame Time 曲线"
            case .utilization: "CPU / GPU 占用"
            case .power: "CPU / GPU 功率"
            case .memory: "内存占用"
            case .windowFPS: "窗口 FPS"
            }
        }
        var unit: String {
            switch self {
            case .fps, .windowFPS: "fps"
            case .frameTime: "ms"
            case .utilization: "%"
            case .power: "W"
            case .memory: "B"
            }
        }
    }

    static func render(analytics: SessionAnalytics, scope: StatisticsScope, statistics: FrameStatistics?,
                       frameChart: FrameChartSeries?, metricSeries: [MetricChartSeries],
                       target: Target, theme: ReportTheme, width: Int, to url: URL) throws {
        let height = Int(Double(width) * 9.0 / 16.0)
        let designWidth: CGFloat = 1600
        let designHeight: CGFloat = 900
        let content = ChartExportView(analytics: analytics, scope: scope, statistics: statistics,
                                      frameChart: frameChart, metricSeries: metricSeries,
                                      target: target, theme: theme,
                                      designSize: CGSize(width: designWidth, height: designHeight))
            .frame(width: designWidth, height: designHeight)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: designWidth, height: designHeight)
        renderer.scale = CGFloat(width) / designWidth
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw ExportError.render
        }
        try png.write(to: url)
        _ = height
    }

    enum ExportError: LocalizedError {
        case render
        var errorDescription: String? { "无法按目标分辨率渲染图表" }
    }
}

private struct ChartExportView: View {
    let analytics: SessionAnalytics
    let scope: StatisticsScope
    let statistics: FrameStatistics?
    let frameChart: FrameChartSeries?
    let metricSeries: [MetricChartSeries]
    let target: ChartExportService.Target
    let theme: ReportTheme
    let designSize: CGSize

    private var palette: ExportPalette { ExportPalette(theme: theme) }

    private var filteredMetricSeries: [MetricChartSeries] {
        switch target {
        case .utilization:
            metricSeries.filter { [.systemCPU, .processCPU, .gpuUtilization].contains($0.metric) && !$0.isEmpty }
        case .power:
            metricSeries.filter { [.cpuPower, .gpuPower, .cpuSensorPower, .gpuSensorPower].contains($0.metric) && !$0.isEmpty }
        case .memory:
            metricSeries.filter { [.systemMemoryUsed, .processMemory, .swapUsed].contains($0.metric) && !$0.isEmpty }
        case .windowFPS:
            metricSeries.filter { $0.metric == .fps && !$0.isEmpty }
        case .fps, .frameTime:
            []
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(analytics.conditions.gameName.value).font(.system(size: 40, weight: .bold))
                        .foregroundStyle(palette.text)
                    Text("\(target.title) · \(scope.label) · \(AnalyticsFormat.dateTime(analytics.session.startedAt))")
                        .font(.system(size: 16, weight: .medium)).foregroundStyle(palette.secondary)
                    if let statistics {
                        Text(headerStats(statistics))
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(palette.secondary)
                    }
                }
                Spacer()
                Text("FrameGauge 0.4.0").font(.system(size: 15, weight: .semibold)).foregroundStyle(palette.accent)
            }
            Divider().overlay(palette.grid)
            chart
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Text(scope.detail).font(.system(size: 12)).foregroundStyle(palette.secondary).lineLimit(2)
                Spacer()
                Text("缺失值不插值；缺口处断线 · \(statistics.map { "\($0.validCount) 有效帧" } ?? "无逐帧统计")")
                    .font(.system(size: 12)).foregroundStyle(palette.secondary)
            }
        }
        .padding(42)
        .background(palette.background)
    }

    @ViewBuilder
    private var chart: some View {
        if target == .fps || target == .frameTime {
            if let frameChart, !frameChart.isEmpty {
                FrameExportChart(series: frameChart, statistics: statistics, kind: target,
                                 theme: theme, palette: palette)
            } else {
                empty("没有可绘制的逐帧数据")
            }
        } else if !filteredMetricSeries.isEmpty {
            MetricExportChart(series: filteredMetricSeries, theme: theme, palette: palette)
        } else {
            empty("没有可靠的对应采样")
        }
    }

    private func empty(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text).font(.system(size: 20)).foregroundStyle(palette.secondary)
            Spacer()
        }
    }

    private func headerStats(_ statistics: FrameStatistics) -> String {
        if target == .fps {
            return "平均 \(AnalyticsFormat.number(statistics.averageFPS, decimals: 2)) fps · 1% Low \(AnalyticsFormat.number(statistics.onePercentLowFPS, decimals: 2)) · \(statistics.validCount) 有效帧"
        }
        return "平均 \(AnalyticsFormat.number(statistics.averageIntervalMS, decimals: 2)) ms · P95 \(AnalyticsFormat.number(statistics.p95MS, decimals: 2)) · P99 \(AnalyticsFormat.number(statistics.p99MS, decimals: 2)) · \(statistics.validCount) 有效帧"
    }
}
private struct FrameExportChart: View {
    let series: FrameChartSeries
    let statistics: FrameStatistics?
    let kind: ChartExportService.Target
    let theme: ReportTheme
    let palette: ExportPalette

    private var points: [FrameChartPoint] { series.runs.flatMap(\.points) }
    private var isFPS: Bool { kind == .fps }

    var body: some View {
        Chart {
            ForEach(series.runs) { run in
                ForEach(run.points) { point in
                    LineMark(x: .value("x", point.x),
                             y: .value("value", isFPS ? point.fps : point.intervalMS),
                             series: .value("run", run.index))
                        .foregroundStyle(isFPS ? palette.accent : palette.teal)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
            if !isFPS, let threshold = series.longFrameThresholdMS as Double? {
                RuleMark(y: .value("long", threshold))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(palette.orange)
                    .annotation(position: .top, alignment: .trailing) {
                        Text("长帧阈值 \(AnalyticsFormat.number(threshold, decimals: 2)) ms")
                            .font(.system(size: 12)).foregroundStyle(palette.orange)
                    }
            }
            // 平均值统一放在 header 统计行，避免在图内与阈值/百分位标注重叠。
            ForEach(series.gaps) { gap in
                RuleMark(x: .value("gap", gap.x))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    .foregroundStyle(palette.orange.opacity(0.45))
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 7)) { value in
                AxisGridLine().foregroundStyle(palette.grid)
                AxisTick().foregroundStyle(palette.grid)
                AxisValueLabel {
                    if let x = value.as(Double.self) { Text(axisText(x)).font(.system(size: 13)).foregroundStyle(palette.secondary) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine().foregroundStyle(palette.grid)
                AxisTick().foregroundStyle(palette.grid)
                AxisValueLabel {
                    if let y = value.as(Double.self) { Text(String(format: "%.0f", y)).font(.system(size: 13)).foregroundStyle(palette.secondary) }
                }
            }
        }
        .chartPlotStyle { plot in plot.background(palette.plot).clipShape(RoundedRectangle(cornerRadius: 8)) }
        .chartYAxisLabel(isFPS ? "FPS" : "ms")
    }

    private func axisText(_ x: Double) -> String {
        series.axisMode == .relativeTime ? String(format: "%.1fs", x) : "\(Int(x))"
    }
}

private struct MetricExportChart: View {
    let series: [MetricChartSeries]
    let theme: ReportTheme
    let palette: ExportPalette

    var body: some View {
        Chart {
            ForEach(series.prefix(6)) { line in
                ForEach(Array(line.runs.enumerated()), id: \.offset) { runIndex, run in
                    ForEach(run) { point in
                        LineMark(x: .value("time", point.date),
                                 y: .value("value", normalized(point.value)),
                                 series: .value("series", "\(line.id)|\(runIndex)"))
                            .foregroundStyle(by: .value("指标", line.displayName))
                    }
                }
            }
        }
        .chartLegend(position: .bottom, alignment: .leading)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 7)) { value in
                AxisGridLine().foregroundStyle(palette.grid)
                AxisTick().foregroundStyle(palette.grid)
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(date.formatted(date: .omitted, time: .shortened)).font(.system(size: 13)).foregroundStyle(palette.secondary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine().foregroundStyle(palette.grid)
                AxisTick().foregroundStyle(palette.grid)
                AxisValueLabel {
                    if let y = value.as(Double.self) { Text(axisText(y)).font(.system(size: 13)).foregroundStyle(palette.secondary) }
                }
            }
        }
        .chartPlotStyle { plot in plot.background(palette.plot).clipShape(RoundedRectangle(cornerRadius: 8)) }
    }

    private var unit: String { series.first?.unit ?? "" }
    private func normalized(_ value: Double) -> Double {
        switch unit {
        case "B": value / 1_073_741_824
        case "B/s": value / 1_048_576
        default: value
        }
    }
    private func axisText(_ value: Double) -> String {
        switch unit {
        case "B": String(format: "%.1f GB", value)
        case "B/s": String(format: "%.1f MB/s", value)
        case "%": String(format: "%.0f%%", value)
        default: String(format: "%.0f %@", value, unit)
        }
    }
}

private struct ExportPalette {
    let theme: ReportTheme
    var background: Color { theme == .darkProfessional ? Color(red: 0.055, green: 0.063, blue: 0.075) : Color(white: 0.97) }
    var plot: Color { theme == .darkProfessional ? Color(red: 0.095, green: 0.108, blue: 0.126) : .white }
    var text: Color { theme == .darkProfessional ? Color(red: 0.91, green: 0.93, blue: 0.95) : Color(white: 0.1) }
    var secondary: Color { theme == .darkProfessional ? Color(red: 0.57, green: 0.63, blue: 0.69) : Color(white: 0.38) }
    var grid: Color { theme == .darkProfessional ? Color.white.opacity(0.09) : Color.black.opacity(0.08) }
    var accent: Color { Color(red: 0.30, green: 0.56, blue: 0.98) }
    var teal: Color { Color(red: 0.20, green: 0.74, blue: 0.69) }
    var orange: Color { Color(red: 0.96, green: 0.65, blue: 0.18) }
}
