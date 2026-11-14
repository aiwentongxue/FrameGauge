import XCTest
@testable import FrameGaugeCore

final class FrameTelemetryTests: XCTestCase {
    private let process = ProcessIdentity(pid: 4242, startMicroseconds: 123_456, name: "Fixture", path: "/Fixture")

    func testHUDParserUsesMillisecondsAndRejectsRedactedOrDamagedBatches() {
        let line = "metal-HUD: 60,9.53,37.80,16.67,0.02,33.33,1.50"
        let batch = HUDLogParser.parse(line)
        XCTAssertEqual(batch?.firstSequence, 60)
        XCTAssertEqual(batch?.intervalsMS, [16.67, 33.33])
        XCTAssertEqual(batch?.gpuTimesMS, [0.02, 1.50])
        XCTAssertNil(HUDLogParser.parse("metal-HUD: 60,9.53,37.80<private>"))
        XCTAssertNil(HUDLogParser.parse("metal-HUD: 60,9.53,37.80,16.67"))
    }

    func testSequenceOverlapGapResetAndLowSampleStatistics() {
        let session = UUID()
        var validator = FrameSequenceValidator()
        let one = validator.validate(batch: HUDFrameBatch(firstSequence: 10, intervalsMS: [10, 20, 30], gpuTimesMS: [1, 2, 3], layerID: "main"), sessionID: session, process: process)
        let overlap = validator.validate(batch: HUDFrameBatch(firstSequence: 12, intervalsMS: [30, 40, 50], gpuTimesMS: [3, 4, 5], layerID: "main"), sessionID: session, process: process)
        let gap = validator.validate(batch: HUDFrameBatch(firstSequence: 17, intervalsMS: [100], gpuTimesMS: [2], layerID: "main"), sessionID: session, process: process)
        XCTAssertEqual(overlap.map(\.validity), [.invalid, .valid, .valid])
        XCTAssertEqual(overlap.first?.reason, "Duplicate frame number")
        XCTAssertEqual(gap.first?.reason, "Missing 2 preceding frame numbers")
        let late = validator.validate(batch: HUDFrameBatch(firstSequence: 16, intervalsMS: [20], gpuTimesMS: [1], layerID: "main"), sessionID: session, process: process)
        XCTAssertEqual(late.first?.reason, "Out-of-order frame number")
        let stats = FrameStatisticsEngine.calculate(one + overlap + gap)!
        XCTAssertEqual(stats.validCount, 6)
        XCTAssertEqual(stats.missingSequenceCount, 2)
        XCTAssertEqual(stats.averageFPS!, 1000 * 6 / 250, accuracy: 0.001)
        XCTAssertEqual(stats.onePercentLowFPS!, 10, accuracy: 0.001)
        XCTAssertEqual(stats.p95MS, 100)
        XCTAssertEqual(stats.maximumConsecutiveLongFrames, 2)
        XCTAssertTrue(stats.onePercentLowLowSample)
        let reset = validator.validate(batch: HUDFrameBatch(firstSequence: 1, intervalsMS: [16], gpuTimesMS: [1], layerID: "main"), sessionID: session, process: process)
        XCTAssertEqual(reset.first?.epoch, 1)
        XCTAssertEqual(reset.first?.validity, .valid)
        XCTAssertEqual(reset.first?.reason, "Frame sequence reset; new epoch")
    }

    func testFrameSeriesAndScenesDoNotInventIdentityOrTime() {
        let session = UUID()
        let now = Date()
        let unknown = FrameSample(sessionID: session, sourceID: "HUD", process: process, layerID: nil, epoch: 0, sequence: 1,
                                  presentIntervalMS: 16.67, gpuTimeMS: 1, logBatchTime: now)
        let known = FrameSample(sessionID: session, sourceID: "HUD", process: process, layerID: "main", epoch: 0, sequence: 2,
                                presentIntervalMS: 20, gpuTimeMS: 1, logBatchTime: now)
        XCTAssertEqual(FrameStatisticsEngine.calculateAll([unknown, known]).count, 2)
        var scene = SceneSegment(sessionID: session, label: "test", startedAt: now.addingTimeInterval(-1))
        scene.endedAt = now.addingTimeInterval(1)
        XCTAssertTrue(FrameStatisticsEngine.sceneFrames([unknown, known], segment: scene).isEmpty)
        let precise = FrameSample(sessionID: session, sourceID: "fixture", process: process, layerID: "main", epoch: 0, sequence: 3,
                                  presentIntervalMS: 16, gpuTimeMS: nil, logBatchTime: now, precision: .original, frameWallTime: now)
        XCTAssertEqual(FrameStatisticsEngine.sceneFrames([precise], segment: scene).count, 1)
    }

    func testHighFrequencyFrameStoragePaginationAndStreamingExports() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try TelemetryStore(url: root.appendingPathComponent("telemetry.sqlite"))
        let session = SessionRecord(target: process, configuration: RecordingConfiguration())
        try await store.saveSession(session)
        let frames = (0..<2_200).map { index in
            FrameSample(sessionID: session.id, sourceID: "HUD", process: process, layerID: "main", epoch: 0,
                        sequence: Int64(index), presentIntervalMS: 8.33, gpuTimeMS: 1,
                        logBatchTime: Date(timeIntervalSince1970: Double(index) / 120))
        }
        for start in stride(from: 0, to: frames.count, by: 200) {
            try await store.appendFrames(Array(frames[start..<min(start + 200, frames.count)]))
        }
        let lastPage = try await store.framePage(id: session.id, offset: 2_000, limit: 1_000)
        XCTAssertEqual(lastPage.count, 200)
        let csv = root.appendingPathComponent("frames.csv")
        let json = root.appendingPathComponent("session.json")
        try await store.exportFramesCSV(id: session.id, to: csv)
        try await store.exportSessionJSON(id: session.id, to: json)
        XCTAssertEqual(try String(contentsOf: csv, encoding: .utf8).split(separator: "\n").count, 2_201)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: Any]
        XCTAssertEqual((object?["frames"] as? [[String: Any]])?.count, 2_200)
    }
    func testMultipleLayersInvalidateLiveAndHistoryStatistics() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try TelemetryStore(url: root.appendingPathComponent("telemetry.sqlite"))
        let target = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let coordinator = RecordingCoordinator(store: store)
        try await coordinator.start(target: target, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        await coordinator.ingestMetal(MetalWindowReading(pid: target.pid, fps: 60, meanDisplayIntervalMS: 16.67,
                                                          frameCount: 60, windowSeconds: 1, wallTime: Date(), layer: "main", layerCount: 1))
        await coordinator.ingestHUD(HUDFrameBatch(firstSequence: 10, intervalsMS: [16.67, 16.67], gpuTimesMS: [1, 1]), from: target)
        let before = await coordinator.status()
        XCTAssertNotNil(before.frameStatistics)
        await coordinator.ingestMetal(MetalWindowReading(pid: target.pid, fps: 60, meanDisplayIntervalMS: 16.67,
                                                          frameCount: 60, windowSeconds: 1, wallTime: Date(), layer: "other", layerCount: 2))
        let after = await coordinator.status()
        XCTAssertNil(after.frameStatistics)
        await coordinator.stop()
        let final = await coordinator.status()
        let id = try XCTUnwrap(final.session?.id)
        let snapshot = try await store.snapshot(id: id)
        XCTAssertNotNil(snapshot.session.frameStatisticsUnavailableReason)
    }
}
