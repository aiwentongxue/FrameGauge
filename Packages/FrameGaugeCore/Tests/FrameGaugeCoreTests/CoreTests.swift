import XCTest
@testable import FrameGaugeCore

final class CoreTests: XCTestCase {
    func testStatisticsExcludeMissingValues() {
        let id = UUID()
        let samples = [
            MetricSample(sessionID: id, metric: .systemCPU, value: 20, windowSeconds: 0.5, source: "test", scope: "system"),
            MetricSample(sessionID: id, metric: .systemCPU, value: nil, windowSeconds: 0.5, source: "test", scope: "system", validity: .unavailable, reason: "missing"),
            MetricSample(sessionID: id, metric: .systemCPU, value: 40, windowSeconds: 0.5, source: "test", scope: "system")
        ]
        let result = StatisticsEngine.calculate(samples)[0]
        XCTAssertEqual(result.average, 30)
        XCTAssertEqual(result.validCount, 2)
        XCTAssertEqual(result.missingCount, 1)
    }
    func testOnePercentLowUsesFrameIntervals() {
        let intervals = [Double](repeating: 16, count: 99) + [100]
        XCTAssertEqual(StatisticsEngine.onePercentLow(frameIntervalsMS: intervals), 10)
        XCTAssertNil(StatisticsEngine.onePercentLow(frameIntervalsMS: []))
    }
    func testFPSMeanWeightsObservedWindowDuration() {
        let id = UUID()
        let samples = [
            MetricSample(sessionID: id, metric: .fps, value: 30, windowSeconds: 1, source: "metal", scope: "layer"),
            MetricSample(sessionID: id, metric: .fps, value: 60, windowSeconds: 2, source: "metal", scope: "layer")
        ]
        XCTAssertEqual(StatisticsEngine.calculate(samples)[0].average ?? 0, 50, accuracy: 0.001)
    }
    func testStoreRecoveryAndExport() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("telemetry.sqlite")
        let store = try TelemetryStore(url: path)
        let target = ProcessIdentity(pid: 1, startMicroseconds: 1, name: "test", path: "/test")
        var session = SessionRecord(target: target, configuration: RecordingConfiguration())
        session.state = .recording
        try await store.saveSession(session)
        let sample = MetricSample(sessionID: session.id, metric: .processCPU, value: 12, windowSeconds: 0.5, source: "test", scope: "PID 1")
        try await store.append([sample])
        try await store.addIssue(CollectorIssue(sessionID: session.id, source: "test", message: "collector failed"))
        try await store.recoverInterruptedSessions()
        let snapshot = try await store.snapshot(id: session.id)
        XCTAssertEqual(snapshot.session.state, .failed)
        XCTAssertEqual(snapshot.samples.count, 1)
        XCTAssertEqual(snapshot.issues.first?.message, "collector failed")
        XCTAssertTrue(SessionExporter.csv(snapshot).contains("processCPU"))
        XCTAssertFalse(try SessionExporter.json(snapshot).isEmpty)
    }
    func testConsecutiveSessionsContinueWhenPowerIsDenied() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("telemetry.sqlite")
        let store = try TelemetryStore(url: path)
        let target = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let recorder = RecordingCoordinator(store: store)
        var configuration = RecordingConfiguration(enabled: [.processCPU, .processMemory, .cpuPower], fastInterval: 0.2, slowInterval: 2, privilegedEnabled: true)
        configuration.notes = "power-denial test"
        for _ in 0..<2 {
            try await recorder.start(target: target, configuration: configuration)
            await recorder.markPowerUnavailable("authorization denied")
            try await Task.sleep(for: .milliseconds(450))
            await recorder.stop()
            let state = await recorder.status().state
            XCTAssertEqual(state, .completed)
        }
        let sessions = try await store.sessions()
        XCTAssertEqual(sessions.count, 2)
        for session in sessions {
            let snapshot = try await store.snapshot(id: session.id)
            XCTAssertTrue(snapshot.samples.contains { $0.metric == .processMemory && $0.validity == .valid })
            XCTAssertTrue(snapshot.samples.contains { $0.metric == .cpuPower && $0.validity == .unavailable })
            XCTAssertEqual(snapshot.issues.first?.message, "authorization denied")
        }
    }
    func testMetalWindowParserRequiresOnGlassIntervals() throws {
        let fixture = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "metal-window", withExtension: "json")))
        let reading = try XCTUnwrap(MetalPerformanceParser.parse(fixture, expectedPID: 17693))
        XCTAssertEqual(reading.frameCount, 60)
        XCTAssertEqual(reading.fps, 60, accuracy: 0.01)
        XCTAssertNil(MetalPerformanceParser.parse(fixture, expectedPID: 1))
    }
}
