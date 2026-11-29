import XCTest
@testable import FrameGaugeCore

final class AnalyticsTests: XCTestCase {
    private let source = FrameStatisticsEngine.hudSourceID

    private func session(layer: String? = "CAMetalLayer: GameView", state: RecordingState = .completed) -> SessionRecord {
        let target = ProcessIdentity(pid: 4242, startMicroseconds: 100, name: "TestGame", path: "/Applications/TestGame.app")
        var record = SessionRecord(target: target, configuration: RecordingConfiguration(), system: "Version 27.3.0 (26C5047e)",
                                   chip: "Apple M2 Max", memoryBytes: 34_359_738_368, display: "3024 × 1964 @ 120 Hz")
        record.state = state
        record.endedAt = Date()
        record.verifiedFrameLayer = layer
        record.gameIdentity = GameIdentity(key: "mac:com.test.game", displayName: "测试游戏", platform: "mac",
                                           windowsExecutable: nil, nativeBundleID: "com.test.game", nativeExecutablePath: nil,
                                           crossoverAppName: nil, crossoverAppVersion: nil, bottleName: nil, bottlePath: nil,
                                           graphicsBackend: nil, gameVersion: nil, source: .nativeBundle,
                                           confidence: .verified, confirmedByUser: false, evidence: [])
        return record
    }

    private func frames(session: SessionRecord, intervals: [Double], startSequence: Int64,
                        batchOrdinal: Int64, batchTime: Date, batchID: UUID = UUID(), epoch: Int = 0) -> [FrameSample] {
        intervals.enumerated().map { offset, interval in
            FrameSample(sessionID: session.id, sourceID: source, process: session.target,
                        layerID: session.verifiedFrameLayer, epoch: epoch,
                        sequence: startSequence + Int64(offset), presentIntervalMS: interval,
                        gpuTimeMS: interval / 2, logBatchTime: batchTime, precision: .logBatchOnly,
                        batchID: batchID, batchOrdinal: batchOrdinal)
        }
    }

    private func twoBatchFrames(session: SessionRecord, startSequence: Int64, countPerBatch: Int = 60,
                                interval: Double = 16.67, ordinalStart: Int64 = 0,
                                begin: Date = Date(timeIntervalSince1970: 1_000), epoch: Int = 0) -> [FrameSample] {
        let first = frames(session: session, intervals: [Double](repeating: interval, count: countPerBatch),
                           startSequence: startSequence, batchOrdinal: ordinalStart,
                           batchTime: begin, batchID: UUID(), epoch: epoch)
        let second = frames(session: session, intervals: [Double](repeating: interval, count: countPerBatch),
                            startSequence: startSequence + Int64(countPerBatch), batchOrdinal: ordinalStart + 1,
                            batchTime: begin.addingTimeInterval(1), batchID: UUID(), epoch: epoch)
        return first + second
    }

    func testCompleteSessionUsesFullSessionScope() throws {
        let record = session()
        let allFrames = twoBatchFrames(session: record, startSequence: 1)
        let analysis = FrameAnalyzer.analyze(session: record, frames: allFrames)
        XCTAssertEqual(analysis.level, .completeFrames)
        XCTAssertEqual(analysis.segments.count, 1)
        let analytics = SessionAnalyticsBuilder.build(session: record, samples: [], markers: [], issues: [],
                                                      scenes: [], batches: [], analysis: analysis)
        XCTAssertEqual(analytics.defaultScope.kind, .fullSession)
        XCTAssertNil(analytics.overviewNote)
        let cards = analytics.frameCards(for: analytics.defaultScope, statistics: analytics.statistics(for: analytics.defaultScope))
        XCTAssertEqual(cards.first?.scope.kind, .fullSession)
        XCTAssertEqual(cards.first?.numericValue ?? 0, 60, accuracy: 0.05)
    }

    func testSegmentOnlySessionNeverLabelsItselfFullSession() throws {
        let record = session()
        let segmentA = twoBatchFrames(session: record, startSequence: 1)
        // A sequence reset after a gap produces a second trusted segment.
        let segmentB = twoBatchFrames(session: record, startSequence: 200, interval: 10,
                                      begin: Date(timeIntervalSince1970: 1_010))
        let analysis = FrameAnalyzer.analyze(session: record, frames: segmentA + segmentB)
        XCTAssertEqual(analysis.level, .trustedSegments)
        XCTAssertTrue(analysis.segments.count >= 2)
        let analytics = SessionAnalyticsBuilder.build(session: record, samples: [], markers: [], issues: [],
                                                      scenes: [], batches: [], analysis: analysis)
        XCTAssertEqual(analytics.defaultScope.kind, .verifiedSegment)
        XCTAssertNotNil(analytics.overviewNote)
        XCTAssertTrue(analytics.overviewNote?.contains("不代表整场会话") == true)
        let cards = analytics.frameCards(for: analytics.defaultScope, statistics: analytics.statistics(for: analytics.defaultScope))
        XCTAssertTrue(cards.allSatisfy { $0.scope.kind == .verifiedSegment })
        XCTAssertFalse(cards.contains { $0.title == "平均 FPS" && $0.scope.kind == .fullSession })
    }

    func testWindowFPSOnlySessionHasNoLowOrFrameTime() {
        let record = session(layer: nil)
        let samples = (0..<12).map { index in
            MetricSample(sessionID: record.id, metric: .fps, value: 58 + Double(index % 3),
                         wallTime: Date(timeIntervalSince1970: 1_000 + Double(index)),
                         windowSeconds: 1, source: "Metal Performance HUD window", scope: "Window")
        }
        let analysis = FrameAnalyzer.analyze(session: record, frames: [], samples: samples)
        XCTAssertEqual(analysis.level, .windowFPS)
        XCTAssertEqual(analysis.reason, "本次未采集到原生游戏进程的 Metal HUD 逐帧日志")
        let legacyAnalysis = FrameAnalysisResult(
            level: .windowFPS, sourceID: nil, process: record.target, layerID: nil,
            totalFrames: 0, eligibleFrames: 0, exclusions: [:], boundaries: [:],
            reason: "没有目标进程的 HUD 逐帧记录（未附加 .cxlog，或日志中没有该 PID 的 metal-HUD 行）",
            fullStatistics: nil, segments: [])
        let analytics = SessionAnalyticsBuilder.build(session: record, samples: samples, markers: [], issues: [],
                                                      scenes: [], batches: [], analysis: legacyAnalysis)
        XCTAssertEqual(analytics.quality.unavailableReason, analysis.reason)
        XCTAssertEqual(analytics.defaultScope.kind, .aggregateWindow)
        XCTAssertFalse(analytics.windowFPS.isEmpty)
        let cards = analytics.frameCards(for: analytics.defaultScope, statistics: nil)
        XCTAssertTrue(cards.isEmpty)
        XCTAssertFalse(analytics.windowFPS.contains { $0.title.contains("Low") || $0.title.contains("Frame Time") })
        for card in analytics.windowFPS {
            XCTAssertEqual(card.quality, .windowAggregate)
            XCTAssertFalse(card.note?.contains("逐帧") == false)
        }
    }

    func testShortSegmentMarksLowSampleAndKeepsNumbers() throws {
        let record = session()
        let allFrames = twoBatchFrames(session: record, startSequence: 1, countPerBatch: 60)
        var analysis = FrameAnalyzer.analyze(session: record, frames: allFrames)
        // Simulate a short trusted segment of 60 frames: one batch of 60 cannot
        // qualify on its own in production, so build the analysis directly.
        let run = FrameStatisticsEngine.calculate(allFrames)!
        let segment = VerifiedFrameSegment(frames: allFrames, batchCount: 2, statistics: run)
        analysis = FrameAnalysisResult(level: .trustedSegments, sourceID: source, process: record.target,
                                       layerID: record.verifiedFrameLayer, totalFrames: allFrames.count,
                                       eligibleFrames: allFrames.count, exclusions: [:], boundaries: [:],
                                       reason: "test segment", fullStatistics: nil, segments: [segment])
        let analytics = SessionAnalyticsBuilder.build(session: record, samples: [], markers: [], issues: [],
                                                      scenes: [], batches: [], analysis: analysis)
        let cards = analytics.frameCards(for: analytics.defaultScope, statistics: run)
        let low = try XCTUnwrap(cards.first { $0.title == "1% Low FPS" })
        XCTAssertEqual(low.quality, .lowSample)
        XCTAssertTrue(low.note?.contains("低于 10 帧") == true)
        XCTAssertNotNil(low.numericValue)
    }

    func testDownsamplingKeepsGapAndLongFramePeak() {
        let record = session()
        let scope = StatisticsScope(kind: .verifiedSegment, sessionID: record.id, segmentID: UUID(),
                                    label: "分段 #1", detail: "synthetic", frameCount: 20_000,
                                    durationSeconds: nil, firstSequence: 1, lastSequence: 20_000)
        var builder = FrameChartBuilder(sessionID: record.id, scope: scope, axisMode: .frameSequence,
                                        maxPoints: 400, longThresholdMS: 33.33, expectedFrames: 20_000,
                                        ranges: [FrameChartRange(startFrameIndex: 0, endFrameIndex: 19_999, segmentID: scope.segmentID)])
        var sequence: Int64 = 0
        for index in 0..<20_000 {
            // Skip frame 3000: sequence discontinuity must cut the line.
            if index == 3_000 { sequence += 10 }
            sequence += 1
            let interval = index == 500 ? 250.0 : 16.67
            let frame = FrameSample(sessionID: record.id, sourceID: source, process: record.target,
                                    layerID: record.verifiedFrameLayer, epoch: 0, sequence: sequence,
                                    presentIntervalMS: interval, gpuTimeMS: 5, logBatchTime: Date(),
                                    batchID: UUID())
            builder.add(frame, frameIndex: index)
        }
        let series = builder.finish()
        XCTAssertLessThan(series.totalPlotPoints, 20_000)
        XCTAssertGreaterThan(series.runs.count, 1, "缺口必须切断曲线")
        XCTAssertEqual(series.peakIntervalMS ?? 0, 250, accuracy: 0.001)
        XCTAssertTrue(series.runs.flatMap(\.points).contains { abs($0.intervalMS - 250) < 0.001 })
        XCTAssertFalse(series.gaps.isEmpty)
        XCTAssertEqual(series.rawFrameCount, 20_000)
    }

    func testComparisonRejectsFullSessionAgainstSegmentForRanking() throws {
        let fullRecord = session()
        let fullFrames = twoBatchFrames(session: fullRecord, startSequence: 1)
        let fullAnalysis = FrameAnalyzer.analyze(session: fullRecord, frames: fullFrames)
        let fullAnalytics = SessionAnalyticsBuilder.build(session: fullRecord, samples: [], markers: [], issues: [],
                                                         scenes: [], batches: [], analysis: fullAnalysis)

        let segmentRecord = session()
        let segmentFrames = twoBatchFrames(session: segmentRecord, startSequence: 1)
        let run = FrameStatisticsEngine.calculate(segmentFrames)!
        let segmentAnalysis = FrameAnalysisResult(level: .trustedSegments, sourceID: source, process: segmentRecord.target,
                                                  layerID: segmentRecord.verifiedFrameLayer, totalFrames: segmentFrames.count,
                                                  eligibleFrames: segmentFrames.count, exclusions: [:], boundaries: ["b": 1],
                                                  reason: "segment", fullStatistics: nil,
                                                  segments: [VerifiedFrameSegment(frames: segmentFrames, batchCount: 2, statistics: run)])
        let segmentAnalytics = SessionAnalyticsBuilder.build(session: segmentRecord, samples: [], markers: [], issues: [],
                                                             scenes: [], batches: [], analysis: segmentAnalysis)
        let comparison = BenchmarkComparisonEngine.compare([fullAnalytics, segmentAnalytics])
        let row = try XCTUnwrap(comparison.rows.first { $0.metric == .averageFPS })
        XCTAssertEqual(row.verdict, .warning)
        XCTAssertFalse(row.rankingAllowed)
        XCTAssertTrue(row.reasons.joined().contains("不是等价"))
    }

    func testComparisonFlagsLowSampleAndWindowFPS() throws {
        let windowRecord = session(layer: nil)
        let samples = [MetricSample(sessionID: windowRecord.id, metric: .fps, value: 45, windowSeconds: 1,
                                    source: "Metal window", scope: "Window")]
        let windowAnalysis = FrameAnalyzer.analyze(session: windowRecord, frames: [], samples: samples)
        let windowAnalytics = SessionAnalyticsBuilder.build(session: windowRecord, samples: samples, markers: [], issues: [],
                                                           scenes: [], batches: [], analysis: windowAnalysis)

        let frameRecord = session()
        let frameData = twoBatchFrames(session: frameRecord, startSequence: 1)
        let frameAnalysis = FrameAnalyzer.analyze(session: frameRecord, frames: frameData)
        let frameAnalytics = SessionAnalyticsBuilder.build(session: frameRecord, samples: [], markers: [], issues: [],
                                                          scenes: [], batches: [], analysis: frameAnalysis)
        let comparison = BenchmarkComparisonEngine.compare([windowAnalytics, frameAnalytics])
        let average = try XCTUnwrap(comparison.rows.first { $0.metric == .averageFPS })
        XCTAssertEqual(average.verdict, .warning)
        XCTAssertFalse(average.rankingAllowed)
        let low = try XCTUnwrap(comparison.rows.first { $0.metric == .onePercentLowFPS })
        XCTAssertFalse(low.chartAllowed)
        XCTAssertEqual(low.verdict, .notComparable)
    }

    func testSegmentComparisonNeverRanksLowSampleRowsWithMissingSession() throws {
        func shortSegment() -> SessionAnalytics {
            let record = session()
            let run = twoBatchFrames(session: record, startSequence: 1)
            let tail = twoBatchFrames(session: record, startSequence: 200, countPerBatch: 2)
            let analysis = FrameAnalyzer.analyze(session: record, frames: run + tail)
            return SessionAnalyticsBuilder.build(session: record, samples: [], markers: [], issues: [],
                                                  scenes: [], batches: [], analysis: analysis)
        }
        let missing = session(layer: nil)
        let analysis = FrameAnalyzer.analyze(session: missing, frames: [])
        let missingAnalytics = SessionAnalyticsBuilder.build(session: missing, samples: [], markers: [], issues: [],
                                                              scenes: [], batches: [], analysis: analysis)
        let comparison = BenchmarkComparisonEngine.compare([shortSegment(), shortSegment(), missingAnalytics])
        for metric in [BenchmarkMetricID.onePercentLowFPS, .pointOnePercentLowFPS] {
            let row = try XCTUnwrap(comparison.rows.first { $0.metric == metric })
            XCTAssertEqual(row.verdict, .warning)
            XCTAssertEqual(row.cells.filter { $0.quality == .lowSample }.count, 2)
            XCTAssertEqual(row.availableCount, 2)
            XCTAssertTrue(row.reasons.contains { $0.contains("尾部样本少于 10 帧") })
            XCTAssertFalse(row.rankingAllowed)
        }
    }

    func testReportMetricsMatchFrameStatisticsAndNeverFakeZero() throws {
        let record = session()
        let allFrames = twoBatchFrames(session: record, startSequence: 1)
        let analysis = FrameAnalyzer.analyze(session: record, frames: allFrames)
        let analytics = SessionAnalyticsBuilder.build(session: record, samples: [], markers: [], issues: [],
                                                     scenes: [], batches: [], analysis: analysis)
        let stats = try XCTUnwrap(analytics.statistics(for: analytics.defaultScope))
        let chart = try XCTUnwrap(frameChartFor(analytics: analytics, frames: allFrames))
        let report = BenchmarkReportBuilder.makeReport(analytics: analytics, frameChart: chart,
                                                       metricSeries: [], options: ReportOptions())
        let average = try XCTUnwrap(report.metrics.first { $0.id == "averageFPS" })
        XCTAssertEqual(average.displayText, AnalyticsFormat.number(stats.averageFPS, decimals: 1))
        XCTAssertTrue(report.footer.contains { $0.id == "method" })
        let bare = session(layer: nil)
        let bareAnalysis = FrameAnalyzer.analyze(session: bare, frames: [])
        let unavailable = BenchmarkReportBuilder.makeReport(
            analytics: SessionAnalyticsBuilder.build(session: bare, samples: [], markers: [], issues: [],
                                                     scenes: [], batches: [], analysis: bareAnalysis),
            frameChart: nil, metricSeries: [], options: ReportOptions())
        let low = try XCTUnwrap(unavailable.metrics.first { $0.id == "onePercentLow" })
        XCTAssertEqual(low.displayText, "不可用")
        XCTAssertFalse(unavailable.metrics.contains { $0.displayText == "0.0" })
    }

    func testPrivacyStripsPaths() {
        let sanitized = ReportPrivacy.sanitize("path /Users/iven/Library/Application Support/com.iven.framegauge/telemetry.sqlite and /Volumes/External/bottle")
        XCTAssertFalse(sanitized.contains("/Users/iven"))
        XCTAssertFalse(sanitized.contains("/Volumes/External"))
        XCTAssertTrue(sanitized.contains("<home>") || sanitized.contains("<private path>"))
    }

    private func frameChartFor(analytics: SessionAnalytics, frames: [FrameSample]) -> FrameChartSeries? {
        let scope = analytics.defaultScope
        guard let segment = analytics.analysis.segments.first else { return nil }
        var builder = FrameChartBuilder(sessionID: analytics.session.id, scope: scope, axisMode: .frameSequence,
                                        maxPoints: 500, longThresholdMS: 33.33,
                                        expectedFrames: frames.count,
                                        ranges: [FrameChartRange(startFrameIndex: 0, endFrameIndex: frames.count - 1,
                                                                 segmentID: segment.id)])
        for (index, frame) in frames.enumerated() { builder.add(frame, frameIndex: index) }
        return builder.finish()
    }

    func testAnalyticsQueryServiceReadsRealSessionAndComputesSelection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FrameGauge-Analytics-\(UUID().uuidString)")
        let path = directory.appendingPathComponent("telemetry.sqlite")
        let store = try TelemetryStore(url: path)
        var record = session(state: .recording)
        try await store.saveSession(record)
        let allFrames = twoBatchFrames(session: record, startSequence: 1) + twoBatchFrames(session: record, startSequence: 200, interval: 20)
        try await store.appendFrames(allFrames)
        let sample = MetricSample(sessionID: record.id, metric: .processCPU, value: 12, windowSeconds: 0.5,
                                  source: "test", scope: "PID 4242")
        try await store.append([sample])
        record.state = .completed
        record.endedAt = Date()
        record.verifiedFrameLayer = "CAMetalLayer: GameView"
        let analysis = FrameAnalyzer.analyze(session: record, frames: allFrames, samples: [sample])
        try await store.finalizeSession(record, analysis: analysis)

        let service = try AnalyticsQueryService(url: path)
        let history = try await service.history()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history[0].frameCount, allFrames.count)
        let analytics = try await service.analytics(sessionID: record.id)
        XCTAssertEqual(analytics.analysis.level, .trustedSegments)
        let chart = try await service.frameChart(sessionID: record.id, scope: analytics.defaultScope,
                                                 axisMode: .frameSequence, longThresholdMS: 33.33, maxPoints: 400)
        XCTAssertFalse(chart.isEmpty)
        XCTAssertLessThan(chart.totalPlotPoints, allFrames.count + 1)
        let selection = try await service.selectedRangeStatistics(sessionID: record.id, startSequence: 1, endSequence: 20)
        XCTAssertEqual(selection.statistics?.validCount, 20)
        let crossSegment = try await service.selectedRangeStatistics(sessionID: record.id, startSequence: 110, endSequence: 205)
        XCTAssertNil(crossSegment.statistics)
        XCTAssertEqual(crossSegment.rawFrameCount, 0)
        let viewport = try await service.frameChart(sessionID: record.id, scope: analytics.defaultScope,
                                                    axisMode: .frameSequence, longThresholdMS: 33.33, viewport: 10...29)
        let plotted = viewport.runs.flatMap(\.points)
        XCTAssertEqual(plotted.first?.frameIndex, 10)
        XCTAssertEqual(plotted.last?.frameIndex, 29)
        let override = SessionConditionOverride(sessionID: record.id, backend: "D3DMetal", qualityPreset: "高")
        try await store.saveConditionOverride(override)
        let reloaded = try await service.conditionOverride(sessionID: record.id)
        XCTAssertEqual(reloaded?.backend, "D3DMetal")
    }

    func testSelectionIsolatesTheChosenSegmentWhenHUDSequenceRestarts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("telemetry.sqlite")
        let store = try TelemetryStore(url: path)
        var record = session(state: .recording)
        try await store.saveSession(record)
        let firstRun = twoBatchFrames(session: record, startSequence: 1, interval: 10)
        let secondRun = twoBatchFrames(session: record, startSequence: 1, interval: 20,
                                       begin: Date(timeIntervalSince1970: 1_005), epoch: 1)
        let shortRun = twoBatchFrames(session: record, startSequence: 300, countPerBatch: 2, epoch: 2)
        let allFrames = firstRun + secondRun + shortRun
        try await store.appendFrames(allFrames)
        record.state = .completed
        let analysis = FrameAnalyzer.analyze(session: record, frames: allFrames)
        try await store.finalizeSession(record, analysis: analysis)
        XCTAssertEqual(analysis.segments.count, 2)
        XCTAssertEqual(analysis.eligibleFrames, 240)

        let service = try AnalyticsQueryService(url: path)
        let ambiguous = try await service.selectedRangeStatistics(sessionID: record.id, startSequence: 10, endSequence: 29)
        XCTAssertNil(ambiguous.statistics)
        let secondSegment = try XCTUnwrap(analysis.segments.last)
        let selected = try await service.selectedRangeStatistics(sessionID: record.id, startSequence: 10,
                                                                 endSequence: 29, segmentID: secondSegment.id)
        XCTAssertEqual(selected.scope.segmentID, secondSegment.id)
        XCTAssertEqual(selected.rawFrameCount, 20)
        XCTAssertEqual(selected.statistics?.validCount, 20)
        XCTAssertEqual(selected.statistics?.averageFPS, 50)
        let outside = try await service.selectedRangeStatistics(sessionID: record.id, startSequence: 110,
                                                                endSequence: 302, segmentID: secondSegment.id)
        XCTAssertNil(outside.statistics)
        let ineligible = try await service.selectedRangeStatistics(sessionID: record.id, startSequence: 300, endSequence: 303)
        XCTAssertNil(ineligible.statistics)
    }
}

