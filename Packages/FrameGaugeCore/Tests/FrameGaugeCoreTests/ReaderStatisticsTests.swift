import XCTest
@testable import FrameGaugeCore

final class ReaderStatisticsTests: XCTestCase {
    private func makeLog() throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FrameGauge-Reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let log = root.appendingPathComponent("game.cxlog")
        try Data().write(to: log)
        return (root, log)
    }

    private func line(_ sequence: Int, pid: Int32, thread: Int = 1) -> String {
        "YuanShen.exe[\(pid):\(thread)] metal-HUD: \(sequence),1,1,16.67,1\n"
    }

    private func startFollower(log: URL, target: ProcessIdentity, collector: HUDTestCollector,
                               issues: IssueBox = IssueBox()) throws -> HUDLogFollower {
        let follower = HUDLogFollower()
        try follower.start(logURL: log, target: target, onBatch: { batch in
            Task { await collector.append(batch) }
        }, onIssue: { issue in issues.append(issue) })
        return follower
    }

    func testReaderStatisticsCountBytesBatchesAndMalformedLines() async throws {
        let (root, log) = try makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let collector = HUDTestCollector()
        let follower = try startFollower(log: log, target: target, collector: collector)
        let writer = try FileHandle(forWritingTo: log)
        try writer.seekToEnd()
        let payload = line(1, pid: target.pid) + line(2, pid: target.pid) +
            "YuanShen.exe[\(target.pid):1] metal-HUD: 3,1,1,not-a-number,1\n" + line(3, pid: target.pid)
        try writer.write(contentsOf: Data(payload.utf8))
        try writer.close()
        try await Task.sleep(for: .milliseconds(400))
        follower.stopReading()
        try await Task.sleep(for: .milliseconds(50))
        let batches = await collector.batches
        XCTAssertEqual(batches.count, 3)
        let stats = follower.statistics()
        XCTAssertEqual(stats.batchesEmitted, 3)
        XCTAssertEqual(stats.malformedLines, 1)
        XCTAssertGreaterThan(stats.bytesRead, 0)
        XCTAssertEqual(stats.rotations, 0)
        XCTAssertEqual(stats.truncations, 0)
        XCTAssertEqual(stats.offsetDriftBytes, 0)
        XCTAssertEqual(stats.batchesWithFileLocation, 3)
    }

    func testHalfWrittenLineIsNotEmittedUntilComplete() async throws {
        let (root, log) = try makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let collector = HUDTestCollector()
        let follower = try startFollower(log: log, target: target, collector: collector)
        let partial = "YuanShen.exe[\(target.pid):1] metal-HUD: 1,1,1,16.6"
        let writer = try FileHandle(forWritingTo: log)
        try writer.seekToEnd()
        try writer.write(contentsOf: Data(partial.utf8))
        try await Task.sleep(for: .milliseconds(300))
        var batches = await collector.batches
        XCTAssertEqual(batches.count, 0, "an incomplete record must not become a frame batch")
        try writer.write(contentsOf: Data("7,1\n".utf8))
        try await Task.sleep(for: .milliseconds(300))
        batches = await collector.batches
        XCTAssertEqual(batches.count, 1)
        XCTAssertEqual(batches.first?.firstSequence, 1)
        try writer.close()
        follower.stopReading()
    }

    func testTruncationIncrementsGenerationAndKeepsReaderAlive() async throws {
        let (root, log) = try makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let collector = HUDTestCollector()
        let issues = IssueBox()
        let follower = try startFollower(log: log, target: target, collector: collector, issues: issues)
        let writer = try FileHandle(forWritingTo: log)
        try writer.seekToEnd()
        try writer.write(contentsOf: Data(line(1, pid: target.pid).utf8))
        try await Task.sleep(for: .milliseconds(300))
        try writer.truncate(atOffset: 0)
        try await Task.sleep(for: .milliseconds(300))
        try writer.write(contentsOf: Data(line(2, pid: target.pid).utf8))
        try await Task.sleep(for: .milliseconds(300))
        try writer.close()
        follower.stopReading()
        try await Task.sleep(for: .milliseconds(50))
        let batches = await collector.batches
        XCTAssertEqual(batches.count, 2)
        XCTAssertEqual(batches[0].generation, 0)
        XCTAssertEqual(batches[1].generation, 1, "post-truncation bytes belong to a new generation")
        let stats = follower.statistics()
        XCTAssertEqual(stats.truncations, 1)
        XCTAssertGreaterThanOrEqual(issues.values.count, 1)
        XCTAssertTrue(issues.values.contains { $0.localizedCaseInsensitiveContains("truncat") })
    }

    func testRotationIsCountedOnceAndResetsOffset() async throws {
        let (root, log) = try makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let collector = HUDTestCollector()
        let follower = try startFollower(log: log, target: target, collector: collector)
        try Data(line(1, pid: target.pid).utf8).write(to: log)
        try await Task.sleep(for: .milliseconds(300))
        let rotated = root.appendingPathComponent("game.cxlog.1")
        try FileManager.default.moveItem(at: log, to: rotated)
        try Data(line(2, pid: target.pid).utf8).write(to: log)
        try await Task.sleep(for: .milliseconds(300))
        follower.stopReading()
        try await Task.sleep(for: .milliseconds(50))
        let batches = await collector.batches
        XCTAssertEqual(batches.count, 2)
        XCTAssertEqual(batches[1].fileOffset, 0)
        XCTAssertNotEqual(batches[0].fileNumber, batches[1].fileNumber)
        XCTAssertEqual(batches[1].generation, 1)
        let stats = follower.statistics()
        XCTAssertEqual(stats.rotations, 1)
        XCTAssertEqual(stats.batchesWithFileLocation, 2)
    }

    func testTenThousandFrameAuditStaysExact() throws {
        let process = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let record = SessionRecord(target: process, configuration: RecordingConfiguration(enabled: []))
        let batch = HUDFrameBatch(firstSequence: 1, intervalsMS: Array(repeating: 16.67, count: 10_000),
                                  gpuTimesMS: Array(repeating: 1, count: 10_000), threadTag: "1",
                                  fileOffset: 4_096, fileNumber: 3, ordinal: 1, logPath: "/tmp/long.cxlog",
                                  byteLength: 200_000, generation: 0)
        let evidence = HUDBatchEvidence(batch: batch, sessionID: record.id, sourceID: "hud", process: process)
        let frames = (0..<10_000).map { index in
            FrameSample(sessionID: record.id, sourceID: "hud", process: process, layerID: "main", epoch: 0,
                        sequence: Int64(index + 1), presentIntervalMS: 16.67, gpuTimeMS: 1,
                        logBatchTime: batch.loggedAt, batchID: evidence.id, batchOrdinal: 1,
                        logFileNumber: 3, logFileOffset: 4_096)
        }
        let audit = HUDMetadataAuditor.audit(session: record, frames: frames, batches: [evidence], sources: [])
        XCTAssertEqual(audit.totalFrames, 10_000)
        XCTAssertEqual(audit.traceableFrames, 10_000)
        XCTAssertTrue(audit.isComplete)
        XCTAssertEqual(audit.offsetSources["frame"], 10_000)
    }
}

final class IssueBox: @unchecked Sendable {
    private let lock = NSLock()
    private var issues: [String] = []
    func append(_ issue: String) { lock.lock(); issues.append(issue); lock.unlock() }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return issues }
}
