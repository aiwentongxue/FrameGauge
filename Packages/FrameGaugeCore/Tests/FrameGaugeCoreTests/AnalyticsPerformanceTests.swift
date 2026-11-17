import XCTest
import Darwin
@testable import FrameGaugeCore

/// Opt-in large-fixture test. It writes synthetic telemetry only to a temp
/// database and never touches the user's history.
final class AnalyticsPerformanceTests: XCTestCase {
    private let source = FrameStatisticsEngine.hudSourceID

    func testLargeFixtures() async throws {
        guard ProcessInfo.processInfo.environment["FRAMEGAUGE_PERF_TEST"] == "1" else {
            throw XCTSkip("Set FRAMEGAUGE_PERF_TEST=1 to run 10k/100k/500k fixtures")
        }
        for count in [10_000, 100_000, 500_000] {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("FrameGauge-Perf-\(count)-\(UUID().uuidString)")
            let dbURL = directory.appendingPathComponent("telemetry.sqlite")
            let store = try TelemetryStore(url: dbURL)
            var session = makeSession()
            try await store.saveSession(session)
            let started = Date()
            var frames: [FrameSample] = []
            frames.reserveCapacity(count)
            let batchTime = Date(timeIntervalSince1970: 1_000)
            var sequence: Int64 = 1
            var ordinal: Int64 = 0
            while frames.count < count {
                let remaining = count - frames.count
                let batchCount = min(1_000, remaining)
                let batchID = UUID()
                for offset in 0..<batchCount {
                    let isLong = (frames.count + offset) % 997 == 0
                    let interval = isLong ? 40.0 : (count == 100_000 ? 8.33 : 16.67)
                    frames.append(FrameSample(
                        sessionID: session.id, sourceID: source, process: session.target,
                        layerID: session.verifiedFrameLayer, epoch: 0,
                        sequence: sequence, presentIntervalMS: interval,
                        gpuTimeMS: interval / 2, logBatchTime: batchTime.addingTimeInterval(Double(ordinal)),
                        precision: .logBatchOnly, batchID: batchID, batchOrdinal: ordinal))
                    sequence += 1
                }
                ordinal += 1
                if ordinal % 100 == 0 { sequence += 120 } // sequence break -> gap/segment
            }
            let generated = Date()
            try await store.appendFrames(frames)
            let hardware = (0..<min(2_000, max(200, count / 500))).flatMap { index -> [MetricSample] in
                let time = batchTime.addingTimeInterval(Double(index) * 0.5)
                return [
                    MetricSample(sessionID: session.id, metric: .processCPU, value: Double(20 + index % 80),
                                 wallTime: time, windowSeconds: 0.5, source: "libproc", scope: "fixture process"),
                    MetricSample(sessionID: session.id, metric: .gpuUtilization, value: Double(30 + index % 70),
                                 wallTime: time, windowSeconds: 1, source: "IOKit", scope: "system GPU"),
                    MetricSample(sessionID: session.id, metric: .processMemory, value: Double(2_000_000_000 + index * 1000),
                                 wallTime: time.addingTimeInterval(0.25), windowSeconds: 2, source: "libproc", scope: "fixture process")
                ]
            }
            try await store.append(hardware)
            let appended = Date()
            session.state = .completed
            session.endedAt = Date()
            let analysis = FrameAnalyzer.analyze(session: session, frames: frames)
            let analyzed = Date()
            try await store.finalizeSession(session, analysis: analysis)
            let service = try AnalyticsQueryService(url: dbURL)
            let analytics = try await service.analytics(sessionID: session.id)
            let queried = Date()
            let scope = analytics.defaultScope
            let chart = try await service.frameChart(sessionID: session.id, scope: scope,
                                                     axisMode: .relativeTime, longThresholdMS: 33.33, maxPoints: 1600)
            let charted = Date()
            let metricSeries = try await service.metricChartSeries(sessionID: session.id)
            let hardwareCharted = Date()
            let rss = Self.residentMB()
            print(String(format: "PERF count=%d generate=%.2fs append=%.2fs analyze=%.2fs query=%.2fs chart=%.2fs rss=%.0fMB points=%d runs=%d level=%@",
                         count, generated.timeIntervalSince(started), appended.timeIntervalSince(generated),
                         analyzed.timeIntervalSince(appended), queried.timeIntervalSince(analyzed),
                         charted.timeIntervalSince(queried), rss, chart.totalPlotPoints, chart.runs.count,
                         String(describing: analytics.analysis.level)))
            print(String(format: "PERF-HW count=%d samples=%d metricSeries=%d query=%.2fs", count, hardware.count, metricSeries.count,
                         hardwareCharted.timeIntervalSince(charted)))
            XCTAssertLessThanOrEqual(chart.totalPlotPoints, 1603)
            XCTAssertFalse(chart.isEmpty)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func makeSession() -> SessionRecord {
        let target = ProcessIdentity(pid: 9001, startMicroseconds: 1, name: "PerfFixture",
                                     path: "/tmp/PerfFixture")
        var record = SessionRecord(target: target, configuration: RecordingConfiguration(),
                                   system: "Version 27.3.0", chip: "Apple M2 Max",
                                   memoryBytes: 34_359_738_368, display: "3024 × 1964 @ 120 Hz")
        record.state = .recording
        record.verifiedFrameLayer = "CAMetalLayer: GameView"
        record.gameIdentity = GameIdentity(key: "fixture:perf", displayName: "性能夹具", platform: "fixture",
                                           windowsExecutable: nil, nativeBundleID: nil, nativeExecutablePath: nil,
                                           crossoverAppName: nil, crossoverAppVersion: nil, bottleName: nil,
                                           bottlePath: nil, graphicsBackend: nil, gameVersion: nil,
                                           source: .userConfirmed, confidence: .verified,
                                           confirmedByUser: true, evidence: [])
        return record
    }

    private static func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Double(info.resident_size) / 1_048_576
    }
}
