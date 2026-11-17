import SwiftUI
import AppKit
import FrameGaugeCore

@MainActor
enum ComparisonReportPNGRenderer {
    static func render(_ report: ComparisonReport, columns: [ComparisonColumn], to url: URL,
                       width: Int = 3840, theme: ReportTheme = .darkProfessional) throws {
        let designWidth: CGFloat = 1600
        let designHeight: CGFloat = 900
        let view = ComparisonReportView(report: report, columns: columns, theme: theme)
            .frame(width: designWidth, height: designHeight)
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(width: designWidth, height: designHeight)
        renderer.scale = CGFloat(width) / designWidth
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "FrameGauge", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法渲染对比报告"])
        }
        try png.write(to: url)
    }
}

private struct ComparisonReportView: View {
    let report: ComparisonReport
    let columns: [ComparisonColumn]
    let theme: ReportTheme

    private var palette: ComparisonPalette { ComparisonPalette(theme: theme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("FrameGauge Benchmark 对比").font(.system(size: 34, weight: .bold)).foregroundStyle(palette.text)
                    Text("\(columns.count) 条会话 · \(report.generatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 14)).foregroundStyle(palette.secondary)
                }
                Spacer()
                Text("v0.4.0").font(.system(size: 14, weight: .semibold)).foregroundStyle(palette.accent)
            }
            Divider().overlay(palette.grid)
            comparisonHeader
            table
            if !report.warnings.isEmpty {
                Text(report.warnings.prefix(3).joined(separator: "  |  "))
                    .font(.system(size: 11)).foregroundStyle(palette.orange).lineLimit(2)
            }
            differences
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(report.notes.enumerated()), id: \.offset) { _, note in
                    HStack(alignment: .top, spacing: 5) {
                        Text("•").font(.system(size: 11)).foregroundStyle(palette.accent)
                        Text(note).font(.system(size: 12)).foregroundStyle(palette.secondary).lineLimit(2)
                    }
                }
            }
            Spacer(minLength: 0)
            Text("排名仅在指标、单位、来源、统计范围与样本量完全一致时显示。缺失值不填 0。")
                .font(.system(size: 11)).foregroundStyle(palette.secondary)
        }
        .padding(36)
        .background(palette.background)
    }

    private var comparisonHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text("指标").font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.text)
                    .frame(width: 160, alignment: .topLeading)
                ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(column.name) #\(index + 1)").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.text)
                        Text(column.startedAt.formatted(date: .numeric, time: .shortened))
                            .font(.system(size: 9)).foregroundStyle(palette.secondary)
                        Text(column.defaultScope.shortLabel).font(.system(size: 9)).foregroundStyle(palette.secondary)
                    }.frame(width: 175, alignment: .topLeading)
                }
            }
            Divider().overlay(palette.grid)
        }
    }

    private var table: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(report.rows) { row in
                GridRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title).font(.system(size: 12, weight: .medium)).foregroundStyle(palette.text)
                        Text(row.unit).font(.system(size: 9)).foregroundStyle(palette.secondary)
                    }.frame(width: 160, alignment: .leading)
                    ForEach(Array(columns.enumerated()), id: \.element.id) { _, column in
                        let cell = row.cells.first(where: { $0.sessionID == column.sessionID })
                        VStack(alignment: .leading, spacing: 0) {
                            Text(cell?.displayText ?? "—")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(cell?.value == nil ? palette.secondary : palette.text)
                            Text(cell?.quality.title ?? "不可用")
                                .font(.system(size: 9)).foregroundStyle(qualityColor(cell?.quality))
                        }.frame(width: 175, alignment: .leading)
                    }
                }
            }
            }
        }
    }

    private var differences: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 2) {
                Text("测试条件差异").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.text)
                ForEach(report.conditions.filter(\.isDifferent).prefix(4)) { difference in
                    Text("\(difference.label)：\(difference.values.joined(separator: " / "))")
                        .font(.system(size: 9)).foregroundStyle(palette.orange).lineLimit(1)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("硬件差异").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.text)
                ForEach(report.hardware.filter(\.isDifferent).prefix(4)) { difference in
                    Text("\(difference.label)：\(difference.values.joined(separator: " / "))")
                        .font(.system(size: 9)).foregroundStyle(palette.orange).lineLimit(1)
                }
            }
        }
    }

    private func qualityColor(_ quality: MetricCardQuality?) -> Color {
        switch quality {
        case .verified: palette.teal
        case .lowSample, .windowAggregate: palette.orange
        default: palette.secondary
        }
    }
}

private struct ComparisonPalette {
    let theme: ReportTheme
    var background: Color { theme == .darkProfessional ? Color(red: 0.055, green: 0.063, blue: 0.075) : Color(white: 0.97) }
    var text: Color { theme == .darkProfessional ? Color(red: 0.91, green: 0.93, blue: 0.95) : Color(white: 0.1) }
    var secondary: Color { theme == .darkProfessional ? Color(red: 0.57, green: 0.63, blue: 0.69) : Color(white: 0.38) }
    var grid: Color { theme == .darkProfessional ? Color.white.opacity(0.1) : Color.black.opacity(0.1) }
    var accent: Color { Color(red: 0.30, green: 0.56, blue: 0.98) }
    var teal: Color { Color(red: 0.20, green: 0.74, blue: 0.69) }
    var orange: Color { Color(red: 0.96, green: 0.65, blue: 0.18) }
}
