import Foundation
import FrameGaugeCore
import SwiftUI

/// Session-scoped analytics state shared by all charts. One load per session
/// and one chart query per scope/viewport prevents several Swift Charts views
/// from re-reading the same frames.
@MainActor
final class AnalyticsModel: ObservableObject {
    let service: AnalyticsQueryService
    let store: TelemetryStore

    @Published var historyItems: [SessionHistoryItem] = []
    @Published var groups: [BenchmarkGroup] = []
    @Published var current: SessionAnalytics?
    @Published var scope: StatisticsScope?
    @Published var statistics: FrameStatistics?
    @Published var chart: FrameChartSeries?
    @Published var axisMode: ChartAxisMode = .frameSequence
    @Published var metricSeries: [MetricChartSeries] = []
    @Published var selection: SelectedRangeStatistics?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var statusText: String?
    @Published var chartRevision = 0
    @Published var longFrameThresholdMS: Double = 33.33
    @Published var hiddenMetricSeries: Set<String> = []

    private var currentSessionID: UUID?
    private var chartTask: Task<Void, Never>?
    private var selectionRequest: UUID?
    private(set) var viewport: ClosedRange<Int>?

    init(service: AnalyticsQueryService, store: TelemetryStore) {
        self.service = service
        self.store = store
    }

    func loadHistory() async {
        do {
            historyItems = try await service.history()
            groups = try await service.benchmarkGroups()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func open(sessionID: UUID) async {
        guard currentSessionID != sessionID || current == nil else { return }
        currentSessionID = sessionID
        isLoading = true
        statusText = "正在读取会话分析…"
        clearSelection()
        viewport = nil
        chartTask?.cancel()
        defer { isLoading = false }
        do {
            let analytics = try await service.analytics(sessionID: sessionID)
            current = analytics
            longFrameThresholdMS = analytics.session.longFrameThresholdMS ?? 33.33
            scope = analytics.defaultScope
            statistics = analytics.statistics(for: analytics.defaultScope)
            axisMode = defaultAxis(for: analytics.defaultScope, analytics: analytics)
            metricSeries = try await service.metricChartSeries(sessionID: sessionID)
            hiddenMetricSeries = []
            await reloadChart(viewport: nil)
            statusText = nil
        } catch {
            errorMessage = error.localizedDescription
            current = nil
            statusText = nil
        }
    }

    private func defaultAxis(for scope: StatisticsScope, analytics: SessionAnalytics) -> ChartAxisMode {
        if scope.kind == .verifiedSegment || (scope.kind == .fullSession && analytics.analysis.segments.count <= 1) {
            return .relativeTime
        }
        return .frameSequence
    }

    func selectScope(_ newScope: StatisticsScope) async {
        guard let analytics = current else { return }
        scope = newScope
        statistics = analytics.statistics(for: newScope)
        axisMode = defaultAxis(for: newScope, analytics: analytics)
        clearSelection()
        viewport = nil
        await reloadChart(viewport: nil)
    }

    func setAxisMode(_ mode: ChartAxisMode) async {
        guard axisMode != mode else { return }
        axisMode = mode
        await reloadChart(viewport: nil)
    }

    func setLongFrameThreshold(_ value: Double) {
        guard value.isFinite, value > 0 else { return }
        longFrameThresholdMS = value
        Task { await reloadChart(viewport: viewport) }
    }

    func reloadChart(viewport newViewport: ClosedRange<Int>?) async {
        guard let sessionID = currentSessionID, let scope else { return }
        viewport = newViewport
        chartTask?.cancel()
        statusText = newViewport == nil ? "正在准备图表数据…" : "正在读取可视范围…"
        let mode = axisMode
        let threshold = longFrameThresholdMS
        let service = self.service
        let task = Task { [weak self] in
            do {
                let chart = try await service.frameChart(sessionID: sessionID, scope: scope,
                                                         axisMode: mode, longThresholdMS: threshold,
                                                         maxPoints: 1600, viewport: newViewport)
                if Task.isCancelled { return }
                await MainActor.run {
                    guard let self, self.currentSessionID == sessionID, self.scope?.fingerprint == scope.fingerprint else { return }
                    self.chart = chart
                    self.chartRevision += 1
                    self.statusText = nil
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    guard let self else { return }
                    self.errorMessage = error.localizedDescription
                    self.statusText = nil
                }
            }
        }
        chartTask = task
        await task.value
    }

    func selectRange(in chartScope: StatisticsScope, segmentID: UUID, startSequence: Int64, endSequence: Int64) async {
        guard currentSessionID == chartScope.sessionID, scope == chartScope, startSequence <= endSequence else { return }
        let request = UUID()
        selectionRequest = request
        do {
            let selection = try await service.selectedRangeStatistics(sessionID: chartScope.sessionID,
                                                                      startSequence: startSequence,
                                                                      endSequence: endSequence,
                                                                      segmentID: segmentID)
            guard selectionRequest == request else { return }
            self.selection = selection
        } catch {
            guard selectionRequest == request else { return }
            errorMessage = error.localizedDescription
        }
    }

    func clearSelection() {
        selectionRequest = nil
        selection = nil
    }

    func saveConditions(_ override: SessionConditionOverride) async {
        do {
            try await store.saveConditionOverride(override)
            guard let sessionID = currentSessionID else { return }
            let selectedKind = scope?.kind
            let selectedSegment = scope?.segmentID
            let analytics = try await service.analytics(sessionID: sessionID)
            current = analytics
            if let selectedKind, let matching = analytics.scopeOptions.first(where: {
                $0.kind == selectedKind && (selectedKind != .verifiedSegment || $0.segmentID == selectedSegment)
            }) {
                scope = matching
                statistics = analytics.statistics(for: matching)
            } else {
                scope = analytics.defaultScope
                statistics = analytics.statistics(for: analytics.defaultScope)
            }
            statusText = "测试条件已保存；原始采集数据未改变。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveGroup(name: String, notes: String, sessionIDs: [UUID]) async {
        let group = BenchmarkGroup(name: name, notes: notes, sessionIDs: sessionIDs)
        do {
            try await store.saveBenchmarkGroup(group)
            groups = try await service.benchmarkGroups()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteGroup(_ group: BenchmarkGroup) async {
        do {
            try await store.deleteBenchmarkGroup(id: group.id)
            groups = try await service.benchmarkGroups()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func renameGroup(_ group: BenchmarkGroup, name: String, notes: String) async {
        var updated = group
        updated.name = name
        updated.notes = notes
        updated.updatedAt = Date()
        do {
            try await store.saveBenchmarkGroup(updated)
            groups = try await service.benchmarkGroups()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
