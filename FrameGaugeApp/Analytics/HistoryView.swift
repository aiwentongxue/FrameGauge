import SwiftUI
import FrameGaugeCore

struct AnalyticsHistoryView: View {
    @EnvironmentObject var appModel: AppModel
    @State private var selectedID: UUID?
    @State private var search = ""

    private var items: [SessionHistoryItem] {
        guard !search.isEmpty else { return appModel.historyItems }
        return appModel.historyItems.filter { item in
            item.displayName.localizedCaseInsensitiveContains(search)
                || item.session.target.name.localizedCaseInsensitiveContains(search)
                || item.session.chip.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("历史记录").font(.title2.bold())
                    Spacer()
                    Button {
                        Task { await appModel.loadHistory() }
                    } label: { Image(systemName: "arrow.clockwise") }
                        .help("刷新会话列表")
                }
                TextField("搜索游戏或芯片", text: $search)
                    .textFieldStyle(.roundedBorder)
                List(selection: $selectedID) {
                    ForEach(items) { item in
                        Button {
                            selectedID = item.id
                            open(item)
                        } label: {
                            HistoryRow(item: item)
                        }
                        .buttonStyle(.plain)
                        .tag(item.id)
                    }
                }
                .listStyle(.sidebar)
                if appModel.historyItems.isEmpty {
                    Text("暂无历史会话").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(minWidth: 250, idealWidth: 280, maxWidth: 330)

            if let analyticsModel = appModel.analyticsModel, let analytics = analyticsModel.current {
                AnalyticsDashboardView(model: analyticsModel, analytics: analytics)
            } else {
                ContentUnavailableView("选择一条会话", systemImage: "chart.xyaxis.line",
                                       description: Text("选择左侧历史会话查看性能摘要、可信分段与曲线。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await appModel.loadHistory() }
        .onChange(of: selectedID) { _, id in
            guard let id, let item = appModel.historyItems.first(where: { $0.id == id }) else { return }
            open(item)
        }
    }

    private func open(_ item: SessionHistoryItem) {
        appModel.selectedSession = item.session
        Task { await appModel.analyticsModel?.open(sessionID: item.id) }
    }
}

private struct HistoryRow: View {
    let item: SessionHistoryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(item.displayName).font(.headline).lineLimit(1)
                Spacer(minLength: 4)
                if item.session.state == .failed {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .help("录制中断")
                }
            }
            Text("\(AnalyticsFormat.dateTime(item.session.startedAt)) · \(AnalyticsFormat.duration(item.durationSeconds))")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                if let level = item.evidenceLevel {
                    Text(level.title).font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary.opacity(0.6), in: Capsule())
                } else {
                    Text("旧版数据").font(.caption2).foregroundStyle(.secondary)
                }
                Text("\(AnalyticsFormat.integer(item.frameCount)) 帧").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}
