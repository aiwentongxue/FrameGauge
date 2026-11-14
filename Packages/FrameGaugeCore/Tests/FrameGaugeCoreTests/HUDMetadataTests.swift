import XCTest
@testable import FrameGaugeCore

final class HUDMetadataTests: XCTestCase {
    private func session(target: ProcessIdentity, configuration: RecordingConfiguration = RecordingConfiguration(enabled: [])) -> SessionRecord {
        SessionRecord(target: target, configuration: configuration)
    }

    private func evidence(_ batch: HUDFrameBatch, session: SessionRecord, process: ProcessIdentity,
                          sourceID: String = FrameStatisticsEngine.crossOverHUDSourceID) -> HUDBatchEvidence {
        HUDBatchEvidence(batch: batch, sessionID: session.id, sourceID: sourceID, process: process)
    }

    private func frames(from batch: HUDFrameBatch, evidence: HUDBatchEvidence, session: SessionRecord,
                        process: ProcessIdentity, includeFilePosition: Bool = true,
                        sourceID: String = FrameStatisticsEngine.crossOverHUDSourceID) -> [FrameSample] {
        (0..<batch.intervalsMS.count).map { index in
            FrameSample(sessionID: session.id, sourceID: sourceID, process: process, layerID: "main", epoch: 0,
                        sequence: batch.firstSequence + Int64(index),
                        presentIntervalMS: batch.intervalsMS[index], gpuTimeMS: batch.gpuTimesMS[index],
                        logBatchTime: batch.loggedAt, batchID: evidence.id, batchOrdinal: evidence.ordinal,
                        logFileNumber: includeFilePosition ? evidence.fileNumber : nil,
                        logFileOffset: includeFilePosition ? evidence.fileOffset : nil)
        }
    }

    private func unquote(_ value: String?) -> String {
        guard let value else { return "" }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }

    private func batch(first: Int64, count: Int, offset: UInt64?, number: UInt64?, ordinal: Int64?,
                       path: String?, generation: Int? = 0) -> HUDFrameBatch {
        HUDFrameBatch(firstSequence: first, intervalsMS: Array(repeating: 16.67, count: count),
                      gpuTimesMS: Array(repeating: 1, count: count), threadTag: "1",
                      fileOffset: offset, fileNumber: number, ordinal: ordinal,
                      logPath: path, byteLength: 120, generation: generation)
    }

    func testCompleteLinkageCountsEveryFrameAsTraceable() throws {
        let process = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let record = session(target: process)
        let batch = batch(first: 1, count: 30, offset: 100, number: 1, ordinal: 1, path: "/tmp/a.cxlog")
        let item = evidence(batch, session: record, process: process)
        let samples = frames(from: batch, evidence: item, session: record, process: process)
        let audit = HUDMetadataAuditor.audit(session: record, frames: samples, batches: [item],
                                             sources: [HUDLogSource(sessionID: record.id, path: "/tmp/a.cxlog",
                                                                    fileNumber: 1, generation: 0,
                                                                    firstOffset: 100, firstOrdinal: 1)])
        XCTAssertTrue(audit.isComplete)
        XCTAssertEqual(audit.traceableFrames, 30)
        XCTAssertEqual(audit.offsetSources["frame"], 30)
        XCTAssertEqual(audit.filesObserved, 1)
        XCTAssertEqual(audit.sequenceOutsideBatch, 0)
        XCTAssertEqual(audit.processMismatch, 0)
        XCTAssertEqual(audit.offsetOrderViolations, 0)
        let row = SessionExporter.frameCSVRow(samples[0], game: nil, batch: item)
        let columns = row.trimmingCharacters(in: .newlines).components(separatedBy: ",")
        XCTAssertEqual(columns.count, 26)
        XCTAssertEqual(unquote(columns.last), "frame")
        XCTAssertEqual(unquote(columns[columns.count - 2]), "0")
        XCTAssertEqual(unquote(columns[columns.count - 3]), "/tmp/a.cxlog")
    }

    func testBatchPositionIsTheAuthorityWhenFrameHasNone() throws {
        let process = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let record = session(target: process)
        let batch = batch(first: 1, count: 4, offset: 220, number: 2, ordinal: 1, path: "/tmp/b.cxlog")
        let item = evidence(batch, session: record, process: process)
        let samples = frames(from: batch, evidence: item, session: record, process: process, includeFilePosition: false)
        let audit = HUDMetadataAuditor.audit(session: record, frames: samples, batches: [item], sources: [])
        XCTAssertEqual(audit.offsetSources["batch"], 4)
        XCTAssertEqual(audit.traceableFrames, 4)
        let row = SessionExporter.frameCSVRow(samples[0], game: nil, batch: item)
        XCTAssertEqual(unquote(row.trimmingCharacters(in: .newlines).components(separatedBy: ",").last), "batch")
    }

    func testRelaySourceWithoutFilePositionStaysUntraceable() throws {
        let process = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let record = session(target: process)
        let batch = batch(first: 1, count: 10, offset: nil, number: nil, ordinal: 1, path: nil, generation: nil)
        let item = evidence(batch, session: record, process: process, sourceID: FrameStatisticsEngine.hudSourceID)
        let samples = frames(from: batch, evidence: item, session: record, process: process,
                             includeFilePosition: false, sourceID: FrameStatisticsEngine.hudSourceID)
        let audit = HUDMetadataAuditor.audit(session: record, frames: samples, batches: [item], sources: [])
        XCTAssertFalse(audit.isComplete)
        XCTAssertEqual(audit.traceableFrames, 0)
        XCTAssertEqual(audit.untraceableFrames, 10)
        XCTAssertEqual(audit.offsetSources["none"], 10)
        XCTAssertEqual(audit.missingReasons["来源无文件位置（stderr Relay）"], 10)
    }

    func testRotationsTruncationsAndOrderViolationsAreCounted() throws {
        let process = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let record = session(target: process)
        let first = batch(first: 1, count: 3, offset: 100, number: 1, ordinal: 1, path: "/tmp/a.cxlog")
        let second = batch(first: 4, count: 3, offset: 500, number: 2, ordinal: 2, path: "/tmp/b.cxlog")
        let third = batch(first: 7, count: 3, offset: 400, number: 2, ordinal: 3, path: "/tmp/b.cxlog")
        let items = [evidence(first, session: record, process: process),
                     evidence(second, session: record, process: process),
                     evidence(third, session: record, process: process)]
        let samples = [first, second, third].enumerated().flatMap { index, batch in
            frames(from: batch, evidence: items[index], session: record, process: process)
        }
        let sources = [HUDLogSource(sessionID: record.id, path: "/tmp/a.cxlog", fileNumber: 1, generation: 0,
                                    firstOffset: 100, firstOrdinal: 1),
                       HUDLogSource(sessionID: record.id, path: "/tmp/b.cxlog", fileNumber: 2, generation: 1,
                                    firstOffset: 500, firstOrdinal: 2)]
        let issue = CollectorIssue(sessionID: record.id, source: "HUD log", message: "External HUD log was truncated")
        let audit = HUDMetadataAuditor.audit(session: record, frames: samples, batches: items, sources: sources, issues: [issue])
        XCTAssertEqual(audit.fileRotations, 1)
        XCTAssertEqual(audit.truncations, 1)
        XCTAssertEqual(audit.filesObserved, 2)
        XCTAssertEqual(audit.offsetOrderViolations, 1, "later batch offset went backwards inside the same file/generation")
        XCTAssertEqual(audit.traceableFrames, 9)
    }

    func testProcessSourceAndRangeMismatchesAreReported() throws {
        let process = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let record = session(target: process)
        let foreign = ProcessIdentity(pid: process.pid, startMicroseconds: process.startMicroseconds + 1,
                                      name: process.name, path: process.path, environment: process.environment)
        let foreignBatch = batch(first: 10, count: 5, offset: 100, number: 1, ordinal: 1, path: "/tmp/a.cxlog")
        let foreignItem = evidence(foreignBatch, session: record, process: foreign)
        let foreignFrames = frames(from: foreignBatch, evidence: foreignItem, session: record, process: foreign)

        let cleanBatch = batch(first: 20, count: 2, offset: 200, number: 1, ordinal: 2, path: "/tmp/a.cxlog")
        let cleanItem = evidence(cleanBatch, session: record, process: process)
        var cleanFrames = frames(from: cleanBatch, evidence: cleanItem, session: record, process: process)
        cleanFrames.append(FrameSample(sessionID: record.id, sourceID: FrameStatisticsEngine.hudSourceID,
                                       process: process, layerID: "main", epoch: 0, sequence: 20,
                                       presentIntervalMS: 16.67, gpuTimeMS: 1, logBatchTime: Date(),
                                       batchID: cleanItem.id, batchOrdinal: 2, logFileNumber: 1, logFileOffset: 200))
        cleanFrames.append(FrameSample(sessionID: record.id, sourceID: FrameStatisticsEngine.crossOverHUDSourceID,
                                       process: process, layerID: "main", epoch: 0, sequence: 99,
                                       presentIntervalMS: 16.67, gpuTimeMS: 1, logBatchTime: Date(),
                                       batchID: cleanItem.id, batchOrdinal: 2, logFileNumber: 1, logFileOffset: 200))
        let audit = HUDMetadataAuditor.audit(session: record, frames: foreignFrames + cleanFrames,
                                             batches: [foreignItem, cleanItem], sources: [])
        XCTAssertEqual(audit.processMismatch, 5)
        XCTAssertEqual(audit.sourceMismatch, 1)
        XCTAssertEqual(audit.sequenceOutsideBatch, 1)
        XCTAssertEqual(audit.traceableFrames, 2)
    }

    func testLegacySessionWithoutBatchMetadataNeverFabricatesPositions() throws {
        let process = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let record = session(target: process)
        let legacy = batch(first: 1, count: 2, offset: nil, number: nil, ordinal: nil, path: nil, generation: nil)
        let samples = (0..<2).map { index in
            FrameSample(sessionID: record.id, sourceID: FrameStatisticsEngine.crossOverHUDSourceID,
                        process: process, layerID: nil, epoch: 0, sequence: Int64(index + 1),
                        presentIntervalMS: 16.67, gpuTimeMS: nil, logBatchTime: Date(),
                        batchID: nil, batchOrdinal: nil, logFileNumber: nil, logFileOffset: nil)
        }
        let item = evidence(legacy, session: record, process: process)
        let audit = HUDMetadataAuditor.audit(session: record, frames: samples, batches: [item], sources: [])
        XCTAssertEqual(audit.untraceableFrames, 2)
        XCTAssertEqual(audit.offsetSources["none"], 2)
        XCTAssertEqual(audit.missingReasons["missing batch id"], 2)
        XCTAssertNil(audit.csvFrameCount)
        let row = SessionExporter.frameCSVRow(samples[0], game: nil, batch: nil)
        XCTAssertEqual(unquote(row.trimmingCharacters(in: .newlines).components(separatedBy: ",").last), "none")
        XCTAssertFalse(row.contains("/tmp"))
    }

    func testCoordinatorStoresEveryObservedLogFileGeneration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FrameGauge-Meta-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try TelemetryStore(url: root.appendingPathComponent("telemetry.sqlite"))
        let coordinator = RecordingCoordinator(store: store)
        let process = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        try await coordinator.start(target: process, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        let starting = await coordinator.status()
        let id = try XCTUnwrap(starting.session?.id)
        let first = batch(first: 1, count: 10, offset: 100, number: 1, ordinal: 1, path: "/tmp/a.cxlog", generation: 0)
        await coordinator.ingestHUD(first, from: process, sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
        let second = batch(first: 11, count: 10, offset: 260, number: 1, ordinal: 2, path: "/tmp/a.cxlog", generation: 0)
        await coordinator.ingestHUD(second, from: process, sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
        let rotated = batch(first: 21, count: 10, offset: 20, number: 2, ordinal: 3, path: "/tmp/b.cxlog", generation: 1)
        await coordinator.ingestHUD(rotated, from: process, sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
        await coordinator.stop()
        let sources = try await store.hudLogSources(id: id)
        XCTAssertEqual(sources.count, 2, "one row per (file number, generation), not per batch")
        XCTAssertEqual(Set(sources.compactMap(\.fileNumber)), [1, 2])
        let snapshot = try await store.snapshot(id: id)
        let audit = HUDMetadataAuditor.audit(session: snapshot.session, frames: snapshot.frames,
                                             batches: snapshot.hudBatches, sources: sources, issues: snapshot.issues)
        XCTAssertEqual(audit.filesObserved, 2)
        XCTAssertEqual(audit.traceableFrames, 30)
        XCTAssertEqual(audit.offsetSources["frame"], 30)
        let csv = root.appendingPathComponent("frames.csv")
        try await store.exportFramesCSV(id: id, to: csv)
        let text = try String(contentsOf: csv, encoding: .utf8)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 31)
        XCTAssertTrue(lines.dropFirst().allSatisfy { $0.contains(",\"frame\"") })
    }

    func testAuditJSONReportsCSVCountMismatchInsteadOfHidingIt() throws {
        let process = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let record = session(target: process)
        let batch = batch(first: 1, count: 5, offset: 10, number: 1, ordinal: 1, path: "/tmp/a.cxlog")
        let item = evidence(batch, session: record, process: process)
        let samples = frames(from: batch, evidence: item, session: record, process: process)
        let audit = HUDMetadataAuditor.audit(session: record, frames: samples, batches: [item], sources: [],
                                             csvFrameCount: 4)
        XCTAssertEqual(audit.csvFrameCount, 4)
        let encoded = try JSONEncoder().encode(audit)
        let decoded = try JSONDecoder().decode(HUDMetadataAudit.self, from: encoded)
        XCTAssertEqual(decoded.csvFrameCount, 4)
        XCTAssertEqual(decoded.traceableFrames, 5)
    }
}
