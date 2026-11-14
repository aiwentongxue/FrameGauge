import XCTest
@testable import FrameGaugeCore

final class SequenceRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Int64] = []
    func append(_ value: Int64) { lock.lock(); items.append(value); lock.unlock() }
    func values() -> [Int64] { lock.lock(); defer { lock.unlock() }; return items }
}

final class SessionIntegrityTests: XCTestCase {
    private func makeStore() throws -> (TelemetryStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FrameGauge-Session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (try TelemetryStore(url: root.appendingPathComponent("telemetry.sqlite")), root)
    }

    private func target() throws -> ProcessIdentity {
        try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
    }

    private func batch(first: Int64, count: Int, ordinal: Int64, interval: Double = 16.67,
                       fileNumber: UInt64 = 7, offset: UInt64 = 100, generation: Int = 0) -> HUDFrameBatch {
        HUDFrameBatch(firstSequence: first, intervalsMS: Array(repeating: interval, count: count),
                      gpuTimesMS: Array(repeating: 1, count: count), threadTag: "1",
                      fileOffset: offset, fileNumber: fileNumber, ordinal: ordinal,
                      logPath: "/tmp/test.cxlog", byteLength: 120, generation: generation)
    }

    // MARK: - Finalization

    func testCompletedSessionRejectsOrdinaryAndFrameWrites() async throws {
        let (store, root) = try makeStore()
        let coordinator = RecordingCoordinator(store: store)
        let process = try target()
        try await coordinator.start(target: process, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        await coordinator.ingestHUD(batch(first: 1, count: 60, ordinal: 1), from: process,
                                    sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
        await coordinator.stop()
        let status = await coordinator.status()
        XCTAssertEqual(status.state, .completed)
        let id = try XCTUnwrap(status.session?.id)

        let sample = MetricSample(sessionID: id, metric: .processCPU, value: 1, windowSeconds: 1,
                                  source: "ps", scope: "PID")
        do {
            try await store.append([sample])
            XCTFail("Late sample must be rejected")
        } catch let error as StoreError {
            guard case .sessionFinalized = error else { return XCTFail("Unexpected error \(error)") }
        }
        do {
            try await store.appendFrames([]) // empty writes stay a no-op
        } catch { XCTFail("Empty write should not throw: \(error)") }
        do {
            try await store.appendHUDBatches([HUDBatchEvidence(batch: batch(first: 61, count: 5, ordinal: 3),
                                                               sessionID: id, sourceID: "x", process: process)])
            XCTFail("Late batch must be rejected")
        } catch let error as StoreError {
            guard case .sessionFinalized = error else { return XCTFail("Unexpected error \(error)") }
        }
        try? FileManager.default.removeItem(at: root)
    }

    func testLogMonitoringContinuesWithoutGrowingFinalizedSession() async throws {
        let (store, _) = try makeStore()
        let coordinator = RecordingCoordinator(store: store)
        let process = try target()
        try await coordinator.start(target: process, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        let starting = await coordinator.status()
        let id = try XCTUnwrap(starting.session?.id)
        let run = UUID()
        let health = ExternalLogHealth(observedAt: Date(), fileNumber: 9, logicalBytes: 4096, allocatedBytes: 8192,
                                       growthBytesPerSecond: 1024, volumeFreeBytes: 100 * ExternalLogPolicy.gib,
                                       windowSeconds: 1, alert: .normal)
        await coordinator.ingestExternalLogHealth(health, path: "/tmp/yuanshen.cxlog", sessionID: id, monitorRun: run)
        await coordinator.stop()
        let snapshot = try await store.snapshot(id: id)
        let frozenSamples = snapshot.samples.count
        XCTAssertEqual(frozenSamples, 4)
        XCTAssertTrue(snapshot.samples.allSatisfy { $0.metric.category == "磁盘" })

        // The game keeps running; monitoring keeps running; the session must not.
        for index in 0..<5 {
            let later = ExternalLogHealth(observedAt: Date().addingTimeInterval(Double(index + 1)), fileNumber: 9,
                                          logicalBytes: 100_000, allocatedBytes: 120_000, growthBytesPerSecond: 2048,
                                          volumeFreeBytes: 90 * ExternalLogPolicy.gib, windowSeconds: 5, alert: .warning)
            await coordinator.ingestExternalLogHealth(later, path: "/tmp/yuanshen.cxlog", sessionID: id, monitorRun: run)
        }
        let reopened = try await store.snapshot(id: id)
        XCTAssertEqual(reopened.samples.count, frozenSamples)
        let diagnostics = try await store.logMonitorRecords(monitorRun: run)
        XCTAssertEqual(diagnostics.count, 5)
        let status = await coordinator.status()
        XCTAssertEqual(status.state, .completed)
    }

    func testStopDrainsPendingSamplesFramesAndBatches() async throws {
        let (store, _) = try makeStore()
        let coordinator = RecordingCoordinator(store: store)
        let process = try target()
        try await coordinator.start(target: process, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        let starting = await coordinator.status()
        let id = try XCTUnwrap(starting.session?.id)
        await coordinator.ingestMetal(MetalWindowReading(pid: process.pid, fps: 60, meanDisplayIntervalMS: 16.67,
                                                         frameCount: 60, windowSeconds: 1, wallTime: Date(),
                                                         layer: "main", layerCount: 1))
        let health = ExternalLogHealth(observedAt: Date(), fileNumber: 5, logicalBytes: 8192, allocatedBytes: 8192,
                                       growthBytesPerSecond: 256, volumeFreeBytes: 60 * ExternalLogPolicy.gib,
                                       windowSeconds: 1, alert: .normal)
        await coordinator.ingestExternalLogHealth(health, path: "/tmp/h.cxlog", sessionID: id, monitorRun: UUID())
        await coordinator.ingestHUD(batch(first: 1, count: 30, ordinal: 1, offset: 100), from: process,
                                    sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
        await coordinator.ingestHUD(batch(first: 31, count: 30, ordinal: 2, offset: 200), from: process,
                                    sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
        // Deliberately below the flush threshold: stop must write everything.
        await coordinator.stop()
        let snapshot = try await store.snapshot(id: id)
        XCTAssertEqual(snapshot.frames.count, 60)
        XCTAssertEqual(snapshot.hudBatches.count, 2)
        XCTAssertGreaterThan(snapshot.samples.count, 0)
        XCTAssertEqual(snapshot.frameAnalysis.level, .completeFrames)
    }

    func testRepeatedStopIsIdempotentAndLateHUDIsCountedNotWritten() async throws {
        let (store, _) = try makeStore()
        let coordinator = RecordingCoordinator(store: store)
        let process = try target()
        try await coordinator.start(target: process, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        let starting = await coordinator.status()
        let id = try XCTUnwrap(starting.session?.id)
        await coordinator.ingestHUD(batch(first: 1, count: 60, ordinal: 1), from: process,
                                    sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
        await coordinator.stop()
        let beforeSecondStop = await coordinator.status()
        let firstEnd = try XCTUnwrap(beforeSecondStop.session?.endedAt)
        await coordinator.stop()
        let afterSecondStop = await coordinator.status()
        XCTAssertEqual(firstEnd, afterSecondStop.session?.endedAt ?? Date.distantPast)
        await coordinator.ingestHUD(batch(first: 61, count: 10, ordinal: 3), from: process,
                                    sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
        let status = await coordinator.status()
        XCTAssertGreaterThan(status.lateWriteAttempts, 0)
        let after = try await store.snapshot(id: id)
        XCTAssertEqual(after.frames.count, 60)
    }

    func testStopRacingWithMonitorCallbacksKeepsSampleCountStable() async throws {
        let (store, _) = try makeStore()
        let coordinator = RecordingCoordinator(store: store)
        let process = try target()
        try await coordinator.start(target: process, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        let starting = await coordinator.status()
        let id = try XCTUnwrap(starting.session?.id)
        let run = UUID()
        let before = Date()
        let racing = Task {
            for index in 0..<40 {
                let health = ExternalLogHealth(observedAt: before.addingTimeInterval(Double(index) * 0.01),
                                               fileNumber: 3, logicalBytes: 10_000, allocatedBytes: 12_000,
                                               growthBytesPerSecond: 10, volumeFreeBytes: 50 * ExternalLogPolicy.gib,
                                               windowSeconds: 1, alert: .normal)
                await coordinator.ingestExternalLogHealth(health, path: "/tmp/x", sessionID: id, monitorRun: run)
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        await coordinator.stop()
        _ = await racing.value
        let snapshot = try await store.snapshot(id: id)
        let endedAt = try XCTUnwrap(snapshot.session.endedAt)
        XCTAssertTrue(snapshot.samples.allSatisfy { $0.wallTime <= endedAt.addingTimeInterval(1.0) })
        let frozen = snapshot.samples.count
        for _ in 0..<3 {
            let health = ExternalLogHealth(observedAt: Date(), fileNumber: 3, logicalBytes: 20_000, allocatedBytes: 22_000,
                                           growthBytesPerSecond: 10, volumeFreeBytes: 40 * ExternalLogPolicy.gib,
                                           windowSeconds: 1, alert: .normal)
            await coordinator.ingestExternalLogHealth(health, path: "/tmp/x", sessionID: id, monitorRun: run)
        }
        let final = try await store.snapshot(id: id)
        XCTAssertEqual(final.samples.count, frozen)
    }

    func testConsecutiveSessionsKeepTheirOwnCounts() async throws {
        let (store, _) = try makeStore()
        let coordinator = RecordingCoordinator(store: store)
        let process = try target()
        var identifiers: [UUID] = []
        for index in 0..<3 {
            try await coordinator.start(target: process, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
            let starting = await coordinator.status()
        let id = try XCTUnwrap(starting.session?.id)
            identifiers.append(id)
            let first = Int64(index * 200 + 1)
            await coordinator.ingestHUD(batch(first: first, count: 60, ordinal: 1, offset: 10 * UInt64(index + 1)),
                                        from: process, sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
            await coordinator.stop()
        }
        XCTAssertEqual(identifiers.count, 3)
        for (index, id) in identifiers.enumerated() {
            let snapshot = try await store.snapshot(id: id)
            XCTAssertEqual(snapshot.frames.count, 60, "session \(index)")
            XCTAssertEqual(snapshot.hudBatches.count, 1)
            XCTAssertEqual(snapshot.session.state, .completed)
        }
        let all = try await store.sessions()
        XCTAssertEqual(all.count, 3)
    }

    func testStorageFailureDuringFinalizeMarksSessionFailed() async throws {
        let (store, _) = try makeStore()
        let coordinator = RecordingCoordinator(store: store)
        let process = try target()
        try await coordinator.start(target: process, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        guard var record = await coordinator.status().session else { return XCTFail("missing session") }
        // Simulate another writer sealing the session first: the coordinator's
        // finalize must fail loudly instead of silently appending.
        record.state = .completed
        record.endedAt = Date()
        try await store.saveSession(record)
        await coordinator.ingestMetal(MetalWindowReading(pid: process.pid, fps: 60, meanDisplayIntervalMS: 16.67,
                                                         frameCount: 60, windowSeconds: 1, wallTime: Date(),
                                                         layer: "main", layerCount: 1))
        await coordinator.stop()
        let status = await coordinator.status()
        XCTAssertEqual(status.state, .failed)
        let stored = try await store.sessions().first { $0.id == record.id }
        XCTAssertEqual(stored?.state, .failed)
    }

    func testFinalizedSessionIsIdenticalWhenReopened() async throws {
        let (store, root) = try makeStore()
        let coordinator = RecordingCoordinator(store: store)
        let process = try target()
        try await coordinator.start(target: process, configuration: RecordingConfiguration(enabled: []), expectsHUD: true)
        let starting = await coordinator.status()
        let id = try XCTUnwrap(starting.session?.id)
        await coordinator.ingestHUD(batch(first: 1, count: 60, ordinal: 1), from: process,
                                    sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
        await coordinator.stop()
        let first = try await store.snapshot(id: id)
        let reopened = try await TelemetryStore(url: root.appendingPathComponent("telemetry.sqlite"))
        let second = try await reopened.snapshot(id: id)
        XCTAssertEqual(first.frames.count, second.frames.count)
        XCTAssertEqual(first.hudBatches.count, second.hudBatches.count)
        XCTAssertEqual(first.samples.count, second.samples.count)
        XCTAssertEqual(first.frameAnalysis.eligibleFrames, second.frameAnalysis.eligibleFrames)
        XCTAssertEqual(first.session.endedAt, second.session.endedAt)
    }

    // MARK: - Queue ordering

    func testIngestQueueKeepsOrderAndDrains() async throws {
        let received = SequenceRecorder()
        let queue = FrameIngestQueue { item in
            received.append(item.batch.firstSequence)
            try? await Task.sleep(for: .milliseconds(5))
        }
        let process = try target()
        for index in 0..<50 {
            let item = FrameIngestQueue.Item(batch: batch(first: Int64(index), count: 1, ordinal: Int64(index)),
                                             process: process, sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
            queue.post(item)
        }
        queue.close()
        await queue.drain()
        XCTAssertEqual(received.values(), (0..<50).map(Int64.init))
        queue.post(FrameIngestQueue.Item(batch: batch(first: 99, count: 1, ordinal: 99), process: process,
                                         sourceID: FrameStatisticsEngine.crossOverHUDSourceID))
        XCTAssertEqual(queue.statistics.droppedAfterClose, 1)
    }
}

