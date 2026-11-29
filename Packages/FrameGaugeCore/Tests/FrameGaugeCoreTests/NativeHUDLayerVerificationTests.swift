import XCTest
@testable import FrameGaugeCore

final class NativeHUDLayerVerificationTests: XCTestCase {
    private let configuration = MetalLayerConfiguration(startMachContinuousTime: 154_814_225_132, width: 5120, height: 2880)

    func testParserOnlyOffersAnUnnamedIdentityForTheEntireSingletonLayerArray() throws {
        let layer: [String: Any] = [
            "Configuration": [
                "Name": "", "Start Mach Continuous Time": configuration.startMachContinuousTime,
                "Width (pixels)": configuration.width, "Height (pixels)": configuration.height
            ],
            "Performance Stats": ["Frame-On-Glass Interval Stats": ["Count": 30, "Average (ms)": 33.33]]
        ]
        func parse(_ layers: [[String: Any]], time: Double = 1_795_925_000) throws -> MetalWindowReading {
            let data = try JSONSerialization.data(withJSONObject: ["PID": 42, "Timestamp": time, "Layers": layers])
            return try XCTUnwrap(MetalPerformanceParser.parse(data, expectedPID: 42))
        }
        let singleton = try parse([layer])
        XCTAssertEqual(singleton.unnamedConfiguration, configuration)
        XCTAssertFalse(singleton.hasExplicitLayerName)
        let secondaryIdleLayer: [String: Any] = ["Configuration": ["Name": "Overlay"]]
        let multiple = try parse([layer, secondaryIdleLayer])
        XCTAssertEqual(multiple.frameCount, 30, "Window FPS remains available")
        XCTAssertNil(multiple.unnamedConfiguration)
        XCTAssertNil(try parse([layer], time: 0).unnamedConfiguration)
        var missingIdentity = layer
        missingIdentity["Configuration"] = ["Name": "", "Width (pixels)": 5120, "Height (pixels)": 2880]
        XCTAssertNil(try parse([missingIdentity]).unnamedConfiguration)
    }

    func testNativeHUDRelayUsesOnlyMatchingPIDTimestampForLayerProof() throws {
        let date = Date()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let prefix = formatter.string(from: date)
        let line = "\(prefix) Game[42:77] metal-HUD: 30,1,2,33.33,24.10"
        let batch = try XCTUnwrap(HUDProcessLauncher.parseBatch(line, expectedPID: 42, ordinal: 2, receivedAt: date))
        XCTAssertEqual(batch.threadTag, "77")
        XCTAssertEqual(batch.ordinal, 2)
        XCTAssertEqual(try XCTUnwrap(batch.nativeEmittedAt).timeIntervalSince(date), 0, accuracy: 0.002)
        XCTAssertNil(HUDProcessLauncher.parseBatch(line, expectedPID: 43, ordinal: 2, receivedAt: date))
        let untagged = try XCTUnwrap(HUDProcessLauncher.parseBatch("metal-HUD: 30,1,2,33.33,24.10",
                                                                 expectedPID: 42, ordinal: 3, receivedAt: date))
        XCTAssertNil(untagged.nativeEmittedAt)
        XCTAssertNil(HUDProcessLauncher.parseBatch(line, expectedPID: 42, ordinal: 4,
                                                   receivedAt: date.addingTimeInterval(6))?.nativeEmittedAt)
    }

    func testNativeLayerProofRejectsMissingPollAcrossBatch() {
        let start = Date()
        var verifier = NativeHUDLayerVerification()
        verifier.observe(reading(pid: 42, at: start.addingTimeInterval(0.1), configuration: configuration))
        verifier.observe(reading(pid: 42, at: start.addingTimeInterval(2.1), configuration: configuration))
        XCTAssertNil(verifier.proof(for: batch(1, emittedAt: start.addingTimeInterval(1.6)), sessionStart: start))
    }

    func testCoordinatorPersistsBracketedBatchesAcrossConfigurationChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TelemetryStore(url: directory.appendingPathComponent("telemetry.sqlite"))
        let target = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let recorder = RecordingCoordinator(store: store)
        try await recorder.start(target: target, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        let initial = await recorder.status()
        let session = try XCTUnwrap(initial.session)
        let start = session.startedAt
        let replacement = MetalLayerConfiguration(startMachContinuousTime: configuration.startMachContinuousTime + 1,
                                                  width: configuration.width, height: configuration.height)

        await recorder.ingestMetal(reading(pid: target.pid, at: start.addingTimeInterval(0.1), configuration: configuration))
        await recorder.ingestMetal(reading(pid: target.pid, at: start.addingTimeInterval(1.1), configuration: configuration))
        await recorder.ingestHUD(batch(1, emittedAt: start.addingTimeInterval(1.6)), from: target)
        await recorder.ingestMetal(reading(pid: target.pid + 1, at: start.addingTimeInterval(2.1), configuration: configuration))
        let waiting = await recorder.status()
        XCTAssertNil(waiting.session?.verifiedNativeFrameLayers)
        await recorder.ingestMetal(reading(pid: target.pid, at: start.addingTimeInterval(2.1), configuration: configuration))
        await recorder.ingestHUD(batch(31, emittedAt: start.addingTimeInterval(2.6)), from: target)
        await recorder.ingestMetal(reading(pid: target.pid, at: start.addingTimeInterval(3.1), configuration: configuration))
        let live = await recorder.status()
        XCTAssertEqual(live.frameAnalysis?.eligibleFrames, 60)
        XCTAssertEqual(live.session?.verifiedNativeFrameLayers, [configuration.identifier])

        await recorder.ingestHUD(batch(61, emittedAt: start.addingTimeInterval(3.6)), from: target)
        await recorder.ingestMetal(reading(pid: target.pid, at: start.addingTimeInterval(4.1), configuration: nil))
        for second in 5...7 {
            await recorder.ingestMetal(reading(pid: target.pid, at: start.addingTimeInterval(Double(second) + 0.1),
                                              configuration: replacement))
        }
        await recorder.ingestHUD(batch(91, emittedAt: start.addingTimeInterval(6.6)), from: target)
        await recorder.ingestHUD(batch(121, emittedAt: start.addingTimeInterval(7.6)), from: target)
        await recorder.ingestMetal(reading(pid: target.pid, at: start.addingTimeInterval(8.1), configuration: replacement))
        await recorder.ingestHUD(batch(151, emittedAt: start.addingTimeInterval(8.6)), from: target)
        await recorder.stop()

        let reopened = try TelemetryStore(url: directory.appendingPathComponent("telemetry.sqlite"))
        let snapshot = try await reopened.snapshot(id: session.id)
        XCTAssertEqual(snapshot.frames.count, 180)
        XCTAssertEqual(snapshot.frameAnalysis.level, .trustedSegments)
        XCTAssertEqual(snapshot.frameAnalysis.eligibleFrames, 120)
        XCTAssertEqual(snapshot.frameAnalysis.segments.compactMap { $0.statistics.layerID },
                       [configuration.identifier, replacement.identifier])
        XCTAssertEqual(snapshot.frameAnalysis.verifiedLayerIDs, [configuration.identifier, replacement.identifier])
        XCTAssertEqual(snapshot.hudBatches.count, 6)
        XCTAssertEqual(snapshot.hudBatches.compactMap(\.nativeLayerProof).map(\.configuration),
                       [configuration, configuration, replacement, replacement])
        XCTAssertEqual(snapshot.frames.filter { $0.layerID != nil }.map(\.sequence), Array(1...60) + Array(91...150))
    }

    func testAdjacentVerifiedConfigurationsNeverShareAStatisticsSegment() {
        let target = ProcessIdentity(pid: 42, startMicroseconds: 100, name: "Game", path: "/Game")
        let layers = ["first configuration", "second configuration"]
        var session = SessionRecord(target: target, configuration: RecordingConfiguration(enabled: []))
        session.verifiedNativeFrameLayers = layers
        var validator = FrameSequenceValidator()
        var frames: [FrameSample] = []
        for index in 0..<4 {
            let batch = HUDFrameBatch(firstSequence: Int64(index) * 30 + 1,
                                      intervalsMS: Array(repeating: 33.33, count: 30),
                                      gpuTimesMS: Array(repeating: 24, count: 30), layerID: layers[index / 2])
            frames += validator.validate(batch: batch, sessionID: session.id, process: target)
        }
        let analysis = FrameAnalyzer.analyze(session: session, frames: frames)
        XCTAssertNil(analysis.fullStatistics)
        XCTAssertEqual(analysis.eligibleFrames, 120)
        XCTAssertEqual(analysis.boundaries["Metal 图层配置变化"], 1)
        XCTAssertEqual(analysis.segments.map { $0.statistics.validCount }, [60, 60])
    }

    private func reading(pid: Int32, at date: Date, configuration: MetalLayerConfiguration?) -> MetalWindowReading {
        MetalWindowReading(pid: pid, fps: 30, meanDisplayIntervalMS: 33.33, frameCount: 30,
                           windowSeconds: 1, wallTime: date, layer: "Metal layer", layerCount: configuration == nil ? 2 : 1,
                           hasExplicitLayerName: false, unnamedConfiguration: configuration)
    }

    private func batch(_ sequence: Int64, emittedAt: Date) -> HUDFrameBatch {
        HUDFrameBatch(firstSequence: sequence, intervalsMS: Array(repeating: 33.33, count: 30),
                      gpuTimesMS: Array(repeating: 24, count: 30), nativeEmittedAt: emittedAt)
    }
}
