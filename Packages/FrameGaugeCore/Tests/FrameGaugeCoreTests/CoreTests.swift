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
    func testConcurrentIngressCommitsEverySampleOnce() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("telemetry.sqlite")
        let store = try TelemetryStore(url: path)
        let target = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let recorder = RecordingCoordinator(store: store)
        let configuration = RecordingConfiguration(enabled: [.cpuPower], fastInterval: 5, slowInterval: 10, privilegedEnabled: true)
        try await recorder.start(target: target, configuration: configuration)

        await withTaskGroup(of: Void.self) { group in
            for value in 0..<600 {
                group.addTask {
                    await recorder.ingestPower([
                        PowerMetricReading(metric: .cpuPower, value: Double(value), unit: "W", sourceKey: "test")
                    ])
                }
            }
        }
        await recorder.stop()

        let status = await recorder.status()
        XCTAssertEqual(status.state, .completed, status.error ?? "")
        XCTAssertEqual(status.sampleCount, 600)
        let snapshot = try await store.snapshot(id: try XCTUnwrap(status.session).id)
        XCTAssertEqual(snapshot.samples.count, 600)
        XCTAssertEqual(Set(snapshot.samples.map(\.id)).count, 600)
        XCTAssertEqual(Set(snapshot.samples.compactMap(\.value)), Set((0..<600).map(Double.init)))
    }
    func testMetalWindowParserRequiresOnGlassIntervals() throws {
        let fixture = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "metal-window", withExtension: "json")))
        let reading = try XCTUnwrap(MetalPerformanceParser.parse(fixture, expectedPID: 17693))
        XCTAssertEqual(reading.frameCount, 60)
        XCTAssertEqual(reading.fps, 60, accuracy: 0.01)
        XCTAssertFalse(reading.hasExplicitLayerName)
        XCTAssertNil(MetalPerformanceParser.parse(fixture, expectedPID: 1))
        var named = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        var layers = try XCTUnwrap(named["Layers"] as? [[String: Any]])
        layers[0]["Configuration"] = ["Name": "CAMetalLayer: WineMetalView"]
        named["Layers"] = layers
        let namedReading = try XCTUnwrap(MetalPerformanceParser.parse(try JSONSerialization.data(withJSONObject: named), expectedPID: 17693))
        XCTAssertTrue(namedReading.hasExplicitLayerName)
        XCTAssertEqual(namedReading.layer, "CAMetalLayer: WineMetalView")
    }
    func testCountersRejectResetAndRetainRealZero() {
        XCTAssertNil(CounterRate.calculate(previous: nil, current: 5, elapsedNanoseconds: 1_000_000_000))
        XCTAssertNil(CounterRate.calculate(previous: 100, current: 5, elapsedNanoseconds: 1_000_000_000))
        XCTAssertEqual(CounterRate.calculate(previous: 5, current: 5, elapsedNanoseconds: 1_000_000_000), 0)
        XCTAssertEqual(CounterRate.calculate(previous: 5, current: 15, elapsedNanoseconds: 2_000_000_000), 5)
    }
    func testNettopParserRequiresMatchingPIDAndNumericCounters() {
        let output = ",bytes_in,bytes_out,other\nGame.42,101,202,x\nGame.43,303,404,x\n"
        XCTAssertEqual(NettopParser.parse(output, pid: 42)?.received, 101)
        XCTAssertEqual(NettopParser.parse(output, pid: 42)?.sent, 202)
        XCTAssertNil(NettopParser.parse(output, pid: 44))
        XCTAssertNil(NettopParser.parse(",bytes_in,bytes_out\nGame.42,-,202\n", pid: 42))
        XCTAssertNil(NettopParser.parse("broken header\nGame.42,1,2\n", pid: 42))
    }
    func testSeriesStaySeparateBySourceAndDevice() {
        let id = UUID()
        let samples = [
            MetricSample(sessionID: id, metric: .coreCPU, value: 10, windowSeconds: 1, source: "Mach", scope: "physical core 0"),
            MetricSample(sessionID: id, metric: .coreCPU, value: 90, windowSeconds: 1, source: "Mach", scope: "physical core 1"),
            MetricSample(sessionID: id, metric: .coreCPU, value: nil, windowSeconds: 1, source: "Other", scope: "physical core 0", validity: .unavailable),
            MetricSample(sessionID: id, metric: .diskRead, value: 3, windowSeconds: 1, source: "IOKit", scope: "disk A"),
            MetricSample(sessionID: id, metric: .diskRead, value: 9, windowSeconds: 1, source: "IOKit", scope: "disk B")
        ]
        let stats = StatisticsEngine.calculate(samples)
        XCTAssertEqual(stats.count, 5)
        XCTAssertEqual(stats.first { $0.scope == "physical core 0" && $0.source == "Mach" }?.average, 10)
        XCTAssertNil(stats.first { $0.scope == "physical core 0" && $0.source == "Other" }?.average)
        XCTAssertEqual(stats.first { $0.scope == "disk B" }?.average, 9)
    }
    func testPIDReuseIsRejectedBeforeProcessNetworkPolling() throws {
        let own = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let stale = ProcessIdentity(pid: own.pid, startMicroseconds: own.startMicroseconds &+ 1, name: own.name, path: own.path)
        XCTAssertFalse(ProcessCatalog.stillRunning(stale))
        XCTAssertNil(ProcessNetworkCollector(target: stale).poll())
    }
    func testLegacySessionCanBeReadAndExported() async throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Samples/NikkiSessionFinal/recording.sqlite")
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("legacy.sqlite")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: destination)
        let store = try TelemetryStore(url: destination)
        let sessions = try await store.sessions()
        let session = try XCTUnwrap(sessions.first)
        let snapshot = try await store.snapshot(id: session.id)
        XCTAssertFalse(snapshot.samples.isEmpty)
        XCTAssertTrue(SessionExporter.csv(snapshot).contains("window_seconds,source,scope"))
        XCTAssertFalse(try SessionExporter.json(snapshot).isEmpty)
    }
    func testUnavailableSensorDoesNotStopOtherSampling() throws {
        let own = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let sampler = SystemSampler(target: own)
        let values = sampler.memory(sessionID: UUID(), enabled: [.systemMemoryUsed]) +
            sampler.slow(sessionID: UUID(), enabled: [.cpuSensorPower])
        XCTAssertTrue(values.contains { $0.metric == .systemMemoryUsed && $0.validity == .valid })
        XCTAssertTrue(values.contains { $0.metric == .cpuSensorPower })
    }
}
