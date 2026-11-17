import Foundation
import FrameGaugeCore
import SwiftUI

@MainActor
final class ComparisonModel: ObservableObject {
    let service: AnalyticsQueryService
    let store: TelemetryStore

    @Published var items: [SessionHistoryItem] = []
    @Published var groups: [BenchmarkGroup] = []
    @Published var selectedIDs: Set<UUID> = []
    @Published var comparison: BenchmarkComparison?
    @Published var analyses: [UUID: SessionAnalytics] = [:]
    @Published var isLoading = false
    @Published var statusText: String?
    @Published var selectedMetric: BenchmarkMetricID = .averageFPS
    @Published var onlyDifferences = true

    init(service: AnalyticsQueryService, store: TelemetryStore) {
        self.service = service; self.store = store
    }

    func loadHistory() async {
        do {
            items = try await service.history()
            groups = try await service.benchmarkGroups()
        } catch { statusText = error.localizedDescription }
    }

    func toggle(_ item: SessionHistoryItem) async {
        if selectedIDs.contains(item.id) {
            selectedIDs.remove(item.id)
        } else {
            guard selectedIDs.count < 4 else {
                statusText = "最多同时比较 4 条会话。"
                return
            }
            selectedIDs.insert(item.id)
        }
        await reload()
    }

    func loadGroup(_ group: BenchmarkGroup) async {
        let available = Set(items.map(\.id))
        selectedIDs = Set(group.sessionIDs.filter { available.contains($0) }.prefix(4))
        await reload()
    }

    func reload() async {
        guard selectedIDs.count >= 2 else {
            comparison = nil
            analyses = [:]
            statusText = selectedIDs.isEmpty ? nil : "再选择至少一条会话开始对比。"
            return
        }
        isLoading = true
        statusText = "正在读取 \(selectedIDs.count) 条会话…"
        defer { isLoading = false }
        do {
            var loaded: [SessionAnalytics] = []
            for id in selectedIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                let analytics = try await service.analytics(sessionID: id)
                loaded.append(analytics)
                analyses[id] = analytics
            }
            let result = BenchmarkComparisonEngine.compare(loaded)
            comparison = result
            if !result.rows.contains(where: { $0.metric == selectedMetric && $0.chartAllowed && $0.availableCount >= 2 }) {
                selectedMetric = result.rows.first(where: { $0.chartAllowed && $0.availableCount >= 2 })?.metric ?? .averageFPS
            }
            statusText = nil
        } catch {
            statusText = error.localizedDescription
            comparison = nil
        }
    }

    func saveGroup(name: String, notes: String) async {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !selectedIDs.isEmpty else { return }
        let group = BenchmarkGroup(name: name, notes: notes, sessionIDs: Array(selectedIDs).sorted { $0.uuidString < $1.uuidString })
        do {
            try await store.saveBenchmarkGroup(group)
            groups = try await service.benchmarkGroups()
        } catch { statusText = error.localizedDescription }
    }

    func deleteGroup(_ group: BenchmarkGroup) async {
        do {
            try await store.deleteBenchmarkGroup(id: group.id)
            groups = try await service.benchmarkGroups()
        } catch { statusText = error.localizedDescription }
    }

    func renameGroup(_ group: BenchmarkGroup, name: String, notes: String) async {
        var updated = group
        updated.name = name
        updated.notes = notes
        updated.updatedAt = Date()
        do {
            try await store.saveBenchmarkGroup(updated)
            groups = try await service.benchmarkGroups()
        } catch { statusText = error.localizedDescription }
    }

    func row(for metric: BenchmarkMetricID) -> ComparisonRow? {
        comparison?.rows.first { $0.metric == metric }
    }
}
