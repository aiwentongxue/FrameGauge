import XCTest
@testable import FrameGaugeCore

final class FrameTelemetryTests: XCTestCase {
    private let process = ProcessIdentity(pid: 4242, startMicroseconds: 123_456, name: "Fixture", path: "/Fixture")

    func testVerifiedStatisticsRequireLayerSourceProcessAndValidity() {
        var session = SessionRecord(target: process, configuration: RecordingConfiguration(enabled: []))
        let unknown = FrameSample(sessionID: session.id, sourceID: FrameStatisticsEngine.hudSourceID,
                                  process: process, layerID: nil, epoch: 0, sequence: 1,
                                  presentIntervalMS: 16, gpuTimeMS: 1, logBatchTime: Date())
        XCTAssertNil(FrameStatisticsEngine.verifiedResult(session: session, frames: [unknown]).statistics)
        XCTAssertEqual(FrameStatisticsEngine.verifiedResult(session: session, frames: [unknown]).reason,
                       "图层未验证，无法生成可靠的逐帧统计")
        let named = FrameSample(sessionID: session.id, sourceID: FrameStatisticsEngine.hudSourceID,
                                process: process, layerID: "main", epoch: 0, sequence: 2,
                                presentIntervalMS: 20, gpuTimeMS: 1, logBatchTime: Date())
        XCTAssertNil(FrameStatisticsEngine.verifiedResult(session: session, frames: [unknown, named]).statistics)
        session.verifiedFrameLayer = "main"
        let otherLayer = FrameSample(sessionID: session.id, sourceID: FrameStatisticsEngine.hudSourceID,
                                     process: process, layerID: "other", epoch: 0, sequence: 3,
                                     presentIntervalMS: 100, gpuTimeMS: 1, logBatchTime: Date())
        let wrongProcess = ProcessIdentity(pid: process.pid, startMicroseconds: process.startMicroseconds + 1,
                                           name: "Reused PID", path: process.path)
        let reused = FrameSample(sessionID: session.id, sourceID: FrameStatisticsEngine.hudSourceID,
                                 process: wrongProcess, layerID: "main", epoch: 0, sequence: 4,
                                 presentIntervalMS: 100, gpuTimeMS: 1, logBatchTime: Date())
        let wrongSource = FrameSample(sessionID: session.id, sourceID: "metalperftrace", process: process,
                                      layerID: "main", epoch: 0, sequence: 5,
                                      presentIntervalMS: 100, gpuTimeMS: 1, logBatchTime: Date())
        let invalid = FrameSample(sessionID: session.id, sourceID: FrameStatisticsEngine.hudSourceID,
                                  process: process, layerID: "main", epoch: 0, sequence: 2,
                                  presentIntervalMS: 100, gpuTimeMS: 1, logBatchTime: Date(),
                                  validity: .invalid, reason: "Duplicate frame number")
        XCTAssertNil(FrameStatisticsEngine.verifiedResult(session: session, frames: [named, otherLayer]).statistics)
        let result = FrameStatisticsEngine.verifiedResult(session: session,
                                                          frames: [unknown, named, reused, wrongSource, invalid])
        XCTAssertEqual(result.statistics?.validCount, 1)
        XCTAssertEqual(result.statistics?.invalidCount, 1)
        XCTAssertEqual(result.statistics?.averageFPS ?? 0, 50, accuracy: 0.001)
        let crossOver = FrameSample(sessionID: session.id, sourceID: FrameStatisticsEngine.crossOverHUDSourceID,
                                    process: process, layerID: "main", epoch: 0, sequence: 10,
                                    presentIntervalMS: 16.67, gpuTimeMS: 1, logBatchTime: Date())
        XCTAssertEqual(FrameStatisticsEngine.verifiedResult(session: session, frames: [crossOver]).statistics?.sourceID,
                       FrameStatisticsEngine.crossOverHUDSourceID)
        XCTAssertNil(FrameStatisticsEngine.verifiedResult(session: session, frames: [named, crossOver]).statistics)
        session.frameStatisticsUnavailableReason = "多图层"
        XCTAssertNil(FrameStatisticsEngine.verifiedResult(session: session, frames: [named]).statistics)
    }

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

    func testOneHUDCounterResetCanBeCombinedButRepeatedResetsBlockStatistics() {
        var session = SessionRecord(target: process, configuration: RecordingConfiguration(enabled: []))
        session.verifiedFrameLayer = "main"
        let now = Date()
        var validator = FrameSequenceValidator()
        let before = validator.validate(batch: HUDFrameBatch(firstSequence: 20, intervalsMS: [10, 20],
                                                               gpuTimesMS: [1, 1], loggedAt: now, layerID: "main"),
                                        sessionID: session.id, process: process)
        let after = validator.validate(batch: HUDFrameBatch(firstSequence: 0, intervalsMS: Array(repeating: 30, count: 12),
                                                              gpuTimesMS: Array(repeating: 1, count: 12),
                                                              loggedAt: now.addingTimeInterval(10), layerID: "main"),
                                       sessionID: session.id, process: process)
        let once = FrameStatisticsEngine.verifiedResult(session: session, frames: before + after)
        XCTAssertEqual(once.statistics?.validCount, 14)
        XCTAssertEqual(once.statistics?.averageFPS ?? 0, 1000 * 14 / 390, accuracy: 0.001)
        let repeated = validator.validate(batch: HUDFrameBatch(firstSequence: 0, intervalsMS: [16.67],
                                                                 gpuTimesMS: [1], loggedAt: now.addingTimeInterval(11),
                                                                 layerID: "main"), sessionID: session.id, process: process)
        let blocked = FrameStatisticsEngine.verifiedResult(session: session, frames: before + after + repeated)
        XCTAssertNil(blocked.statistics)
        XCTAssertEqual(blocked.reason, "HUD 帧号在相邻批次反复重置，无法确认唯一帧身份")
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

    func testLiveAndReopenedHistoryUseSameVerifiedStatistics() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try TelemetryStore(url: root.appendingPathComponent("telemetry.sqlite"))
        let target = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let coordinator = RecordingCoordinator(store: store)
        try await coordinator.start(target: target, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        await coordinator.ingestMetal(MetalWindowReading(pid: target.pid, fps: 60, meanDisplayIntervalMS: 16.67,
                                                          frameCount: 60, windowSeconds: 1, wallTime: Date(),
                                                          layer: "main", layerCount: 1))
        await coordinator.ingestHUD(HUDFrameBatch(firstSequence: 10, intervalsMS: [10, 20, 30],
                                                   gpuTimesMS: [1, 2, 3]), from: target)
        let liveStatus = await coordinator.status()
        let live = try XCTUnwrap(liveStatus.frameStatistics)
        await coordinator.stop()
        let sessionID = try XCTUnwrap(liveStatus.session?.id)
        let reopened = try TelemetryStore(url: root.appendingPathComponent("telemetry.sqlite"))
        let snapshot = try await reopened.snapshot(id: sessionID)
        let history = try XCTUnwrap(FrameStatisticsEngine.verifiedResult(session: snapshot.session,
                                                                          frames: snapshot.frames).statistics)
        XCTAssertEqual(history.averageFPS, live.averageFPS)
        XCTAssertEqual(history.onePercentLowFPS, live.onePercentLowFPS)
        XCTAssertEqual(history.p95MS, live.p95MS)
        XCTAssertEqual(history.validCount, live.validCount)
    }

    func testUnnamedStartupLayerDoesNotPretendToVerifyOrBlockNamedLayer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try TelemetryStore(url: root.appendingPathComponent("telemetry.sqlite"))
        let target = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let coordinator = RecordingCoordinator(store: store)
        try await coordinator.start(target: target, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        await coordinator.ingestMetal(MetalWindowReading(pid: target.pid, fps: 60, meanDisplayIntervalMS: 16.67,
                                                          frameCount: 60, windowSeconds: 1, wallTime: Date(), layer: "Metal layer",
                                                          layerCount: 1, hasExplicitLayerName: false))
        await coordinator.ingestHUD(HUDFrameBatch(firstSequence: 1, intervalsMS: [16.67], gpuTimesMS: [1]), from: target)
        let unverified = await coordinator.status()
        XCTAssertNil(unverified.frameStatistics)
        XCTAssertNil(unverified.session?.verifiedFrameLayer)
        XCTAssertNil(unverified.session?.frameStatisticsUnavailableReason)
        await coordinator.ingestMetal(MetalWindowReading(pid: target.pid, fps: 60, meanDisplayIntervalMS: 16.67,
                                                          frameCount: 60, windowSeconds: 1, wallTime: Date(),
                                                          layer: "CAMetalLayer: WineMetalView", layerCount: 1))
        await coordinator.ingestHUD(HUDFrameBatch(firstSequence: 2, intervalsMS: [16.67], gpuTimesMS: [1]), from: target)
        let verified = await coordinator.status()
        XCTAssertEqual(verified.session?.verifiedFrameLayer, "CAMetalLayer: WineMetalView")
        XCTAssertEqual(verified.frameStatistics?.validCount, 1)
        await coordinator.stop()
    }

    func testExternalHUDLogFollowerFiltersExactPIDAndLeavesLogUntouched() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let log = root.appendingPathComponent("yuanshen.cxlog")
        try Data("older[999:1] metal-HUD: 1,1,1,16.67,1\n".utf8).write(to: log)
        let target = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let follower = HUDLogFollower()
        let collector = HUDTestCollector()
        try follower.start(logURL: log, target: target, onBatch: { batch in
            Task { await collector.append(batch) }
        }, onIssue: { _ in })
        let writer = try FileHandle(forWritingTo: log)
        try writer.seekToEnd()
        let lines = "other[999:1] metal-HUD: 2,1,1,33.33,2\n" +
                    "YuanShen.exe[\(target.pid):42] metal-HUD: 3,1,1,16.67,1\n" +
                    "metal-HUD: 4,1,1,16.67,1\n"
        try writer.write(contentsOf: Data(lines.utf8))
        try writer.close()
        try await Task.sleep(for: .milliseconds(400))
        follower.stopReading()
        try await Task.sleep(for: .milliseconds(50))
        let batches = await collector.batches
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(batches.first?.firstSequence, 3)
        XCTAssertEqual(HUDLogFollower.taggedPID(in: "YuanShen.exe[\(target.pid):42] metal-HUD: 3,1,1,16.67,1"), target.pid)
        XCTAssertNil(HUDLogFollower.taggedPID(in: "metal-HUD: 3,1,1,16.67,1"))
        let saved = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(saved.contains("older[999:1]"))
        XCTAssertTrue(saved.contains("YuanShen.exe[\(target.pid):42]"))
    }
}

private actor HUDTestCollector {
    private(set) var batches: [HUDFrameBatch] = []
    func append(_ batch: HUDFrameBatch) { batches.append(batch) }
}
