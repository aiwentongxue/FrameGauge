import SwiftUI
import FrameGaugeCore

struct ExportPanelView: View {
    private enum Target: String, CaseIterable, Identifiable {
        case report, fps, frameTime, utilization, power, memory
        var id: String { rawValue }
        var title: String {
            switch self {
            case .report: "完整性能报告"
            case .fps: "FPS 曲线"
            case .frameTime: "Frame Time 曲线"
            case .utilization: "CPU / GPU 占用"
            case .power: "CPU / GPU 功率"
            case .memory: "内存占用"
            }
        }
    }

    @ObservedObject var model: AnalyticsModel
    let analytics: SessionAnalytics
    @Environment(\.dismiss) private var dismiss
    @State private var target: Target = .report
    @State private var theme: ReportTheme = .darkProfessional
    @State private var width: Int = 3840
    @State private var customWidth = false
    @State private var customWidthText = "3840"
    @State private var includeTechnical = false
    @State private var errorMessage: String?
    @State private var isExporting = false

    private var effectiveWidth: Int {
        if customWidth, let value = Int(customWidthText) {
            return min(7680, max(1280, value))
        }
        return width
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("导出图表与报告").font(.title2.bold())
            Text("按目标分辨率直接渲染，不放大低分辨率截图。数值来自当前统计范围与原始帧，不使用降采样点重算。")
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                settingMenu("导出内容", selection: target.title) {
                    ForEach(Target.allCases) { item in
                        Button(item.title) { target = item }
                    }
                }
                .accessibilityIdentifier("export.target")

                settingMenu("主题", selection: theme.title) {
                    ForEach(ReportTheme.allCases) { item in
                        Button(item.title) { theme = item }
                    }
                }
                .accessibilityIdentifier("export.theme")

                settingMenu("16:9 分辨率", selection: "\(width) × \(width * 9 / 16)") {
                    Button("1920 × 1080") { width = 1920 }
                    Button("2560 × 1440") { width = 2560 }
                    Button("3840 × 2160 · 4K") { width = 3840 }
                }
                .disabled(customWidth)
                .accessibilityIdentifier("export.resolution")

                Toggle("自定义宽度（16:9）", isOn: $customWidth)
                if customWidth {
                    TextField("宽度 1280–7680 px", text: $customWidthText)
                    Text("输出 \(effectiveWidth) × \(effectiveWidth * 9 / 16) px")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if target == .report {
                    Toggle("报告中包含图表", isOn: .constant(true)).disabled(true)
                    Toggle("包含技术来源字段", isOn: $includeTechnical)
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
            HStack {
                Text(model.scope?.label ?? analytics.defaultScope.label)
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }
                Button(isExporting ? "正在导出…" : "导出") { export() }
                    .buttonStyle(.borderedProminent)
                    .disabled(isExporting)
                    .accessibilityIdentifier("export.confirm")
            }
        }
        .padding(18)
        .frame(width: 580, height: target == .report ? 520 : 460)
    }

    private func settingMenu<Content: View>(_ title: String, selection: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title)
            Spacer()
            Menu {
                content()
            } label: {
                HStack(spacing: 5) {
                    Text(selection)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private func export() {
        errorMessage = nil
        let panel = NSSavePanel()
        let scope = model.scope ?? analytics.defaultScope
        let prefix = target == .report ? "report" : "\(target.rawValue)-\(effectiveWidth)x\(effectiveWidth * 9 / 16)"
        panel.nameFieldStringValue = "FrameGauge-\(analytics.conditions.gameName.value)-\(prefix).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            switch target {
            case .report:
                let options = ReportOptions(theme: theme, includeTechnicalSources: includeTechnical)
                let report = BenchmarkReportBuilder.makeReport(
                    analytics: analytics, scope: scope, statistics: model.statistics,
                    frameChart: model.chart, metricSeries: model.metricSeries, options: options)
                try ReportPNGRenderer.render(report, to: url, width: effectiveWidth, includeCharts: true)
            case .fps:
                try ChartExportService.render(analytics: analytics, scope: scope, statistics: model.statistics,
                                              frameChart: model.chart, metricSeries: model.metricSeries,
                                              target: .fps, theme: theme, width: effectiveWidth, to: url)
            case .frameTime:
                try ChartExportService.render(analytics: analytics, scope: scope, statistics: model.statistics,
                                              frameChart: model.chart, metricSeries: model.metricSeries,
                                              target: .frameTime, theme: theme, width: effectiveWidth, to: url)
            case .utilization:
                try ChartExportService.render(analytics: analytics, scope: scope, statistics: model.statistics,
                                              frameChart: model.chart, metricSeries: model.metricSeries,
                                              target: model.chart == nil ? .windowFPS : .utilization,
                                              theme: theme, width: effectiveWidth, to: url)
            case .power:
                try ChartExportService.render(analytics: analytics, scope: scope, statistics: model.statistics,
                                              frameChart: model.chart, metricSeries: model.metricSeries,
                                              target: .power, theme: theme, width: effectiveWidth, to: url)
            case .memory:
                try ChartExportService.render(analytics: analytics, scope: scope, statistics: model.statistics,
                                              frameChart: model.chart, metricSeries: model.metricSeries,
                                              target: .memory, theme: theme, width: effectiveWidth, to: url)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
