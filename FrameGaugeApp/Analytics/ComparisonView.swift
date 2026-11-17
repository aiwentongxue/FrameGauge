import SwiftUI
import Charts
import FrameGaugeCore

struct BenchmarkComparisonView: View {
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        if let model = appModel.comparisonModel {
            ComparisonContentView(model: model)
        } else {
            ContentUnavailableView("数据库不可用", systemImage: "database")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ComparisonContentView: View {
    @ObservedObject var model: ComparisonModel
    @State private var saveName = ""
    @State private var saveNotes = ""
    @State private var showSaveGroup = false
    @State private var editingGroup: BenchmarkGroup?
    @State private var editName = ""
    @State private var editNotes = ""
    @State private var showEditGroup = false

    var body: some View {
        HSplitView {
            sidebar
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let comparison = model.comparison {
                        if !comparison.warnings.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(comparison.warnings, id: \.self) { warning in
                                    Notice(text: warning, isWarning: true)
                                }
                            }
                        }
                        chartSection(comparison)
                        tableSection(comparison)
                        differencesSection(comparison)
                    } else {
                        ContentUnavailableView("选择 2–4 条会话", systemImage: "chart.bar.xaxis",
                                               description: Text("在左侧勾选会话；只有相同范围/来源的指标才允许排名。"))
                            .frame(maxWidth: .infinity, minHeight: 380)
                    }
                }
                .padding(16)
            }
        }
        .task { await model.loadHistory() }
        .alert("保存为 Benchmark 分组", isPresented: $showSaveGroup) {
            TextField("分组名称", text: $saveName)
            TextField("备注", text: $saveNotes)
            Button("取消", role: .cancel) {}
            Button("保存") {
                Task {
                    await model.saveGroup(name: saveName, notes: saveNotes)
                    saveName = ""; saveNotes = ""
                }
            }
        } message: {
            Text("保存当前勾选的 \(model.selectedIDs.count) 条会话，不复制原始数据。")
        }
        .sheet(isPresented: $showEditGroup) {
            VStack(alignment: .leading, spacing: 12) {
                Text("编辑 Benchmark 分组").font(.title2.bold())
                TextField("名称", text: $editName).textFieldStyle(.roundedBorder)
                TextField("备注", text: $editNotes, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(3...5)
                HStack {
                    Spacer()
                    Button("取消") { showEditGroup = false }
                    Button("保存") {
                        if let editingGroup {
                            Task { await model.renameGroup(editingGroup, name: editName, notes: editNotes) }
                        }
                        showEditGroup = false
                    }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(18).frame(width: 440)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("对比会话").font(.title2.bold())
                Spacer()
                Button { Task { await model.loadHistory() } } label: { Image(systemName: "arrow.clockwise") }
            }
            Text("勾选 2–4 条；不同范围/来源会标注，不会静默混算。")
                .font(.caption).foregroundStyle(.secondary)
            List {
                Section("会话") {
                    ForEach(model.items) { item in
                        Toggle(isOn: Binding(
                            get: { model.selectedIDs.contains(item.id) },
                            set: { _ in Task { await model.toggle(item) } })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.displayName).font(.callout.weight(.medium)).lineLimit(1)
                                    Text("\(AnalyticsFormat.dateTime(item.session.startedAt)) · \(item.frameCount) 帧")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        .toggleStyle(.checkbox)
                        .disabled(!model.selectedIDs.contains(item.id) && model.selectedIDs.count >= 4)
                    }
                }
                if !model.groups.isEmpty {
                    Section("Benchmark 分组") {
                        ForEach(model.groups) { group in
                            HStack {
                                Button {
                                    Task { await model.loadGroup(group) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(group.name).font(.callout)
                                        Text("\(group.sessionIDs.count) 条会话").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }.buttonStyle(.plain)
                                Spacer()
                                Menu {
                                    Button("编辑") {
                                        editingGroup = group; editName = group.name; editNotes = group.notes
                                        showEditGroup = true
                                    }
                                    Button("删除", role: .destructive) { Task { await model.deleteGroup(group) } }
                                } label: { Image(systemName: "ellipsis.circle") }
                                    .menuStyle(.borderlessButton).fixedSize()
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            Button("保存当前为分组") {
                saveName = model.items.first(where: { model.selectedIDs.contains($0.id) })?.displayName ?? ""
                showSaveGroup = true
            }
            .disabled(model.selectedIDs.isEmpty)
            if let status = model.statusText ?? (model.isLoading ? "加载中…" : nil) {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(minWidth: 280, idealWidth: 320, maxWidth: 380)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Benchmark 对比").font(.largeTitle.bold())
                if let comparison = model.comparison {
                    Badge(text: "\(comparison.columns.count) 条会话", color: .blue)
                    Badge(text: comparison.sameGame ? "同游戏" : "跨游戏", color: comparison.sameGame ? .green : .orange)
                }
                Spacer()
                if model.selectedIDs.count >= 2 {
                    Button("导出对比报告") { exportReport() }
                        .accessibilityIdentifier("compare.export")
                    Button("重新读取") { Task { await model.reload() } }
                }
            }
            if let comparison = model.comparison {
                Text(comparison.columns.map { "\($0.name) · \(AnalyticsFormat.dateTime($0.startedAt)) · \($0.defaultScope.shortLabel)" }.joined(separator: "  |  "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if model.selectedIDs.count < 2 {
                Text("已选 \(model.selectedIDs.count) 条，至少需要 2 条。")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func exportReport() {
        guard let comparison = model.comparison else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "FrameGauge-Comparison-Report.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let report = ComparisonReportBuilder.make(comparison)
        do {
            try ComparisonReportPNGRenderer.render(report, columns: comparison.columns, to: url)
        } catch {
            model.statusText = error.localizedDescription
        }
    }

    // MARK: chart

    private func chartSection(_ comparison: BenchmarkComparison) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("指标柱状图").font(.headline)
                    Picker("指标", selection: $model.selectedMetric) {
                        ForEach(BenchmarkMetricID.allCases) { metric in
                            if let row = comparison.rows.first(where: { $0.metric == metric }), row.availableCount >= 2 {
                                Text(metric.title).tag(metric)
                            }
                        }
                    }
                    .labelsHidden().frame(width: 220)
                    Spacer()
                    if let row = model.row(for: model.selectedMetric) {
                        Badge(text: row.verdict.title, color: verdictColor(row.verdict))
                        if !row.rankingAllowed { Badge(text: "不排名", color: .orange) }
                    }
                }
                if let row = model.row(for: model.selectedMetric) {
                    if row.chartAllowed, row.availableCount >= 2 {
                        ComparisonBarChart(comparison: comparison, row: row)
                            .frame(height: 260)
                        ForEach(row.reasons, id: \.self) { reason in
                            Text("• \(reason)").font(.caption).foregroundStyle(.orange)
                        }
                    } else {
                        Text("该指标被禁用图表：\(row.reasons.joined(separator: "；"))")
                            .font(.callout).foregroundStyle(.orange)
                    }
                }
            }
            .padding(10)
        }
    }

    // MARK: table

    private func tableSection(_ comparison: BenchmarkComparison) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("逐项对比").font(.headline)
                    Spacer()
                    Text("排名仅在完全同口径时显示").font(.caption2).foregroundStyle(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: true) {
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                        GridRow {
                            Text("指标").font(.caption.weight(.semibold)).frame(width: 170, alignment: .leading)
                            ForEach(Array(comparison.columns.enumerated()), id: \.element.id) { index, column in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(columnLabel(column, index: index)).font(.caption.weight(.semibold)).lineLimit(1)
                                    Text(column.defaultScope.shortLabel).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(width: 160, alignment: .leading)
                            }
                            Text("判定").font(.caption.weight(.semibold)).frame(width: 74, alignment: .leading)
                        }
                        Divider().gridCellColumns(comparison.columns.count + 2)
                        ForEach(comparison.rows) { row in
                            GridRow {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(row.title).font(.callout.weight(.medium))
                                    Text(row.unit).font(.caption2).foregroundStyle(.secondary)
                                }.frame(width: 170, alignment: .leading)
                                ForEach(Array(comparison.columns.enumerated()), id: \.element.id) { index, column in
                                    let cell = row.cells.first(where: { $0.sessionID == column.sessionID })
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text(cell?.displayText ?? "—")
                                                .font(.callout.monospacedDigit().weight(.medium))
                                                .foregroundStyle(cell?.value == nil ? .secondary : .primary)
                                            if let cell, cell.value != nil, row.rankingAllowed,
                                               let rank = rank(of: column, in: row) {
                                                Text("#\(rank)").font(.caption2.weight(.bold))
                                                    .foregroundStyle(rank == 1 ? .green : .secondary)
                                            }
                                        }
                                        HStack(spacing: 4) {
                                            if let cell { QualityBadge(quality: cell.quality) }
                                            Text(cell?.scope?.shortLabel ?? cell?.note ?? "")
                                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }.frame(width: 160, alignment: .leading)
                                }
                                Badge(text: row.verdict.title, color: verdictColor(row.verdict))
                                    .frame(width: 74, alignment: .leading)
                            }
                            if row.verdict != .comparable || !row.reasons.isEmpty {
                                GridRow {
                                    Text(row.reasons.prefix(2).joined(separator: "；"))
                                        .font(.caption2).foregroundStyle(.orange)
                                        .gridCellColumns(comparison.columns.count + 2)
                                }
                            }
                        }
                    }
                }
                Text("“—”表示缺失或没有对应采样，不填 0、不补估计值。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(10)
        }
    }

    // MARK: conditions

    private func differencesSection(_ comparison: BenchmarkComparison) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("条件与硬件差异").font(.headline)
                    Toggle("只看差异", isOn: $model.onlyDifferences)
                    Spacer()
                    Text("差异不等于性能因果").font(.caption2).foregroundStyle(.secondary)
                }
                ForEach(comparison.conditionDifferences.filter { !model.onlyDifferences || $0.isDifferent }) { difference in
                    differenceRow(difference)
                }
                Divider()
                ForEach(comparison.hardwareDifferences.filter { !model.onlyDifferences || $0.isDifferent }) { difference in
                    differenceRow(difference)
                }
                ForEach(comparison.notes, id: \.self) { note in
                    Text("• \(note)").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(10)
        }
    }

    private func differenceRow(_ difference: ConditionDifference) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(difference.label).font(.caption.weight(.medium)).frame(width: 110, alignment: .leading)
            ForEach(Array(difference.values.enumerated()), id: \.offset) { _, value in
                Text(value.isEmpty ? "未知" : value)
                    .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(difference.isDifferent ? .orange : .secondary)
            }
            if difference.isDifferent {
                Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func columnLabel(_ column: ComparisonColumn, index: Int) -> String {
        "\(column.name) #\(index + 1)"
    }

    private func rank(of column: ComparisonColumn, in row: ComparisonRow) -> Int? {
        let values = row.cells.compactMap { cell -> (UUID, Double)? in
            guard let value = cell.value else { return nil }
            return (cell.sessionID, value)
        }
        guard values.count >= 2 else { return nil }
        let lowerIsBetter = row.unit == "ms"
        let sorted = values.sorted { lowerIsBetter ? $0.1 < $1.1 : $0.1 > $1.1 }
        return sorted.firstIndex(where: { $0.0 == column.sessionID }).map { $0 + 1 }
    }

    private func verdictColor(_ verdict: ComparisonVerdict) -> Color {
        switch verdict {
        case .comparable: .green
        case .warning: .orange
        case .notComparable: .gray
        }
    }
}

private struct ComparisonBarChart: View {
    let comparison: BenchmarkComparison
    let row: ComparisonRow

    var body: some View {
        Chart {
            ForEach(Array(comparison.columns.enumerated()), id: \.element.id) { index, column in
                if let cell = row.cells.first(where: { $0.sessionID == column.sessionID }), let value = cell.value {
                    BarMark(x: .value("会话", "\(column.name) #\(index + 1)"),
                            y: .value(row.title, value))
                        .foregroundStyle(by: .value("会话", "\(column.name) #\(index + 1)"))
                        .annotation(position: .top) {
                            Text(AnalyticsFormat.number(value, decimals: row.unit == "fps" ? 1 : 2))
                                .font(.caption2)
                        }
                }
            }
        }
        .chartYAxisLabel(row.unit)
        .chartXAxis { AxisMarks { AxisGridLine(); AxisValueLabel() } }
        .chartLegend(.hidden)
    }
}

private struct QualityBadge: View {
    let quality: MetricCardQuality
    var body: some View {
        Text(quality.title)
            .font(.caption2)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
    private var color: Color {
        switch quality {
        case .verified: .green
        case .windowAggregate: .blue
        case .lowSample: .orange
        case .unavailable: .gray
        case .informational: .secondary
        }
    }
}
