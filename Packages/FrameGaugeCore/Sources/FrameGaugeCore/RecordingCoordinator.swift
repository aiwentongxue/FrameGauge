import Foundation

public enum RecordingError: Error, LocalizedError, Sendable {
    case targetMissing, alreadyRecording, sessionFinalized
    public var errorDescription: String? {
        switch self {
        case .targetMissing: "Target process is no longer running"
        case .alreadyRecording: "A recording is already active"
        case .sessionFinalized: "Session is already finalized"
        }
    }
}

public struct RecordingStatus: Sendable {
    public let state: RecordingState
    public let session: SessionRecord?
    public let latest: [String: MetricSample]
    public let sampleCount: Int
    public let error: String?
    public let frameCount: Int
    public let frameStatistics: FrameStatistics?
    public let frameStatus: String
    public let frameAnalysis: FrameAnalysisResult?
    public let lateWriteAttempts: Int
    public init(state: RecordingState, session: SessionRecord?, latest: [String: MetricSample], sampleCount: Int, error: String?,
                frameCount: Int = 0, frameStatistics: FrameStatistics? = nil, frameStatus: String = "逐帧来源未启用",
                frameAnalysis: FrameAnalysisResult? = nil, lateWriteAttempts: Int = 0) {
        self.state = state; self.session = session; self.latest = latest; self.sampleCount = sampleCount; self.error = error
        self.frameCount = frameCount; self.frameStatistics = frameStatistics; self.frameStatus = frameStatus
        self.frameAnalysis = frameAnalysis
        self.lateWriteAttempts = lateWriteAttempts
    }
}

public actor RecordingCoordinator {
    private let store: TelemetryStore
    private var state: RecordingState = .idle
    private var session: SessionRecord?
    private var sampler: SystemSampler?
    private var metal: MetalPerformanceCollector?
    private var processNetwork: ProcessNetworkCollector?
    private var tasks: [Task<Void, Never>] = []
    private var pending: [MetricSample] = []
    private var pendingFrames: [FrameSample] = []
    private var pendingBatches: [HUDBatchEvidence] = []
    private var pendingSources: [HUDLogSource] = []
    private var seenSourceKeys: Set<String> = []
    private var recentFrames: [FrameSample] = []
    private var analysis: FrameAnalysisResult?
    private var validator = FrameSequenceValidator()
    private var frameCount = 0
    private var frameStatus = "逐帧来源未启用"
    private var longFrameThresholdMS = 33.33
    private var verifiedLayerCount: Int?
    private var verifiedLayerName: String?
    private var frameStatisticsBlocked = false
    private var verifyUnnamedNativeLayer = false
    private var nativeLayerVerification = NativeHUDLayerVerification()
    private var waitingNativeBatches: [HUDFrameBatch] = []
    private var lastHUDResetBatchTime: Date?
    private var isFlushing = false
    private var flushWaiters: [CheckedContinuation<Void, Never>] = []
    private var latest: [String: MetricSample] = [:]
    private var count = 0
    private var lastFlush = DispatchTime.now().uptimeNanoseconds
    private var lastAnalysisUptime: UInt64 = 0
    private var analysisInterval: TimeInterval = 2
    private var errorMessage: String?
    private var fatalStorageError = false
    private var lateWriteAttempts = 0
    private var lastLateWriteReason: String?

    public init(store: TelemetryStore) { self.store = store }

    public func status() -> RecordingStatus {
        let currentAnalysis = analysis ?? session.map { FrameAnalyzer.analyze(session: $0, frames: recentFrames, samples: Array(latest.values)) }
        return RecordingStatus(state: state, session: session, latest: latest, sampleCount: count, error: errorMessage,
                        frameCount: frameCount,
                        frameStatistics: currentAnalysis?.fullStatistics ?? currentAnalysis?.segments.max(by: { $0.statistics.validCount < $1.statistics.validCount })?.statistics,
                        frameStatus: frameStatus, frameAnalysis: currentAnalysis, lateWriteAttempts: lateWriteAttempts)
    }

    public func setLongFrameThreshold(_ milliseconds: Double) async {
        guard milliseconds.isFinite && milliseconds > 0 else { return }
        longFrameThresholdMS = milliseconds
        if var record = session, state == .recording {
            record.longFrameThresholdMS = milliseconds
            session = record
            try? await store.saveSession(record)
        }
    }

    public func start(target: ProcessIdentity, configuration: RecordingConfiguration, expectsHUD: Bool = false,
                      gameIdentity: GameIdentity? = nil) async throws {
        guard state != .recording && state != .preparing && state != .stopping && !isFlushing else { throw RecordingError.alreadyRecording }
        guard ProcessCatalog.stillRunning(target) else { throw RecordingError.targetMissing }
        state = .preparing; errorMessage = nil; fatalStorageError = false; latest = [:]; count = 0; pending = []
        pendingFrames = []; pendingBatches = []; pendingSources = []; seenSourceKeys = []
        recentFrames = []; analysis = nil; lateWriteAttempts = 0; lastLateWriteReason = nil
        validator = FrameSequenceValidator(); frameCount = 0
        frameStatus = expectsHUD ? "等待 Metal HUD 逐帧数据及单图层核对" : "未附加 Metal HUD 日志；逐帧不可用（Wine/CrossOver 可在录制中附加 .cxlog）"
        verifiedLayerCount = nil; verifiedLayerName = nil; frameStatisticsBlocked = false
        verifyUnnamedNativeLayer = expectsHUD && target.environment == "native"
        nativeLayerVerification = NativeHUDLayerVerification()
        waitingNativeBatches.removeAll(keepingCapacity: true)
        lastHUDResetBatchTime = nil; lastAnalysisUptime = 0; analysisInterval = 2
        var new = SessionRecord(target: target, configuration: configuration, gameIdentity: gameIdentity)
        new.longFrameThresholdMS = longFrameThresholdMS
        do {
            try await store.saveSession(new)
            new.state = .recording; try await store.saveSession(new)
            session = new; sampler = SystemSampler(target: target); state = .recording
            lastFlush = DispatchTime.now().uptimeNanoseconds
            if MetalPerformanceCollector.isAvailable {
                let collectingSession = new.id
                let collector = MetalPerformanceCollector(pid: target.pid, onReading: { [weak self] reading in
                    Task { await self?.ingestMetal(reading, sessionID: collectingSession) }
                }, onError: { [weak self] issue in
                    Task { await self?.setCollectorError(issue, source: "metalperftrace") }
                })
                do { try collector.start(); metal = collector }
                catch { await setCollectorError("metalperftrace: \(error.localizedDescription)", source: "metalperftrace") }
            }
            if configuration.enabled.contains(.processNetworkReceived) || configuration.enabled.contains(.processNetworkSent) {
                let collector = ProcessNetworkCollector(target: target)
                processNetwork = collector
                tasks.append(Task.detached { [weak self, weak collector] in
                    while !Task.isCancelled {
                        let reading = collector?.poll()
                        await self?.ingestProcessNetwork(reading)
                        try? await Task.sleep(for: .seconds(max(2, configuration.slowInterval)))
                    }
                })
            }
            let unsupported = configuration.enabled.filter { metric in
                if metric == .cpuPower || metric == .gpuPower { return !configuration.privilegedEnabled }
                if metric == .fps || metric == .displayIntervalMean { return metal == nil }
                if metric == .processNetworkReceived || metric == .processNetworkSent { return processNetwork == nil }
                return !metric.defaultEnabled && metric != .batteryPower && !Self.sensorMetrics.contains(metric)
            }
            let absent = unsupported.map { metric in
                MetricSample(sessionID: new.id, metric: metric, value: nil, windowSeconds: 0, source: "capability detection", scope: "unavailable", validity: .unavailable, reason: "No verified source active for this metric")
            }
            pending.append(contentsOf: absent)
            let fast = max(0.2, configuration.fastInterval)
            let slow = max(1.0, configuration.slowInterval)
            let slowSampler = SystemSampler(target: target)
            let slowSessionID = new.id
            tasks += [
                Task { [weak self] in
                    while !Task.isCancelled {
                        await self?.fastTick()
                        try? await Task.sleep(for: .seconds(fast))
                    }
                },
                Task.detached { [weak self] in
                    while !Task.isCancelled {
                        let samples = slowSampler.slow(sessionID: slowSessionID, enabled: configuration.enabled)
                        await self?.ingest(samples)
                        try? await Task.sleep(for: .seconds(slow))
                    }
                }
            ]
        } catch {
            state = .failed; errorMessage = error.localizedDescription
            throw error
        }
    }

    private static let sensorMetrics: Set<MetricID> = [.cpuFrequency, .cpuEFrequency, .cpuPFrequency, .gpuFrequency, .cpuTemperature, .gpuTemperature, .fanRPM, .cpuSensorPower, .gpuSensorPower]

    private func noteLateWrite(_ source: String) {
        lateWriteAttempts += 1
        lastLateWriteReason = "\(source) rejected after \(state.rawValue)"
    }

    public func ingestProcessNetwork(_ reading: ProcessNetworkCounters?) async {
        guard state == .recording, let session, let sampler else { noteLateWrite("process network"); return }
        await ingest(sampler.processNetwork(sessionID: session.id, counters: reading).filter {
            session.configuration.enabled.contains($0.metric)
        })
    }

    private func fastTick() async {
        guard state == .recording, let session, let sampler else { return }
        guard ProcessCatalog.stillRunning(session.target) else { await stop(reason: "Target process exited"); return }
        let enabled = session.configuration.enabled
        await ingest(sampler.cpu(sessionID: session.id, enabled: enabled) + sampler.memory(sessionID: session.id, enabled: enabled))
    }

    private func ingest(_ samples: [MetricSample]) async {
        guard state == .recording, !samples.isEmpty, let session else {
            if !samples.isEmpty { noteLateWrite("performance samples") }
            return
        }
        for sample in samples { latest[sample.seriesID] = sample }
        pending.append(contentsOf: samples)
        let now = DispatchTime.now().uptimeNanoseconds
        if pending.count >= 100 || now - lastFlush >= 1_000_000_000 { await flush() }
        // Actor reentrancy: `flush` yields to the store; a stop can land inside
        // that window. Anything queued after a terminal state is reported, not
        // written.
        if state != .recording && !samples.isEmpty { noteLateWrite("performance samples after flush") }
    }

    private func flush() async {
        if isFlushing {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                flushWaiters.append(waiter)
            }
            return
        }
        guard !fatalStorageError else { return }
        guard !pending.isEmpty || !pendingFrames.isEmpty || !pendingBatches.isEmpty || !pendingSources.isEmpty else { return }
        isFlushing = true
        while (!pending.isEmpty || !pendingFrames.isEmpty || !pendingBatches.isEmpty || !pendingSources.isEmpty) && !fatalStorageError {
            // Remove the batch before yielding to the store actor. Ingest can add more
            // samples during that await; they must remain queued for the next pass.
            let batch = pending
            let frameBatch = pendingFrames
            let evidenceBatch = pendingBatches
            let sourceBatch = pendingSources
            pending.removeAll(keepingCapacity: true)
            pendingFrames.removeAll(keepingCapacity: true)
            pendingBatches.removeAll(keepingCapacity: true)
            pendingSources.removeAll(keepingCapacity: true)
            do {
                try await store.append(batch)
                try await store.appendHUDLogSources(sourceBatch)
                try await store.appendHUDBatches(evidenceBatch)
                try await store.appendFrames(frameBatch)
                count += batch.count
                frameCount += frameBatch.count
                lastFlush = DispatchTime.now().uptimeNanoseconds
            } catch {
                errorMessage = "Storage error: \(error.localizedDescription)"; fatalStorageError = true
                state = .failed; tasks.forEach { $0.cancel() }; tasks = []
                metal?.stop(); metal = nil
                processNetwork?.stop(); processNetwork = nil
                if var session {
                    session.state = .failed; session.endedAt = Date(); session.stopReason = errorMessage
                    try? await store.saveSession(session)
                    self.session = session
                }
            }
        }
        isFlushing = false
        let waiters = flushWaiters
        flushWaiters.removeAll(keepingCapacity: true)
        for waiter in waiters { waiter.resume() }
    }

    private func drainPending() async {
        while true {
            if isFlushing {
                await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                    flushWaiters.append(waiter)
                }
                continue
            }
            if pending.isEmpty && pendingFrames.isEmpty && pendingBatches.isEmpty && pendingSources.isEmpty { return }
            await flush()
        }
    }

    public func addMarker(_ note: String) async throws {
        guard state == .recording, let session else { noteLateWrite("marker"); return }
        try await store.addMarker(EventMarker(sessionID: session.id, note: note))
    }

    public func startScene(_ label: String) async throws -> SceneSegment? {
        guard state == .recording, let session else { noteLateWrite("scene"); return nil }
        let scene = SceneSegment(sessionID: session.id, label: label.isEmpty ? "自定义场景" : label)
        try await store.saveScene(scene)
        return scene
    }

    public func endScene(_ scene: SceneSegment) async throws {
        guard state == .recording, scene.endedAt == nil else { return }
        var ended = scene
        ended.endedAt = Date()
        try await store.saveScene(ended)
    }

    public func ingestHUD(_ batch: HUDFrameBatch, from process: ProcessIdentity,
                          sourceID: String = FrameStatisticsEngine.hudSourceID) async {
        guard state == .recording, let session, session.target.id == process.id else {
            noteLateWrite("HUD batch"); return
        }
        guard sourceID == FrameStatisticsEngine.hudSourceID || sourceID == FrameStatisticsEngine.crossOverHUDSourceID else { return }
        let namedLayer = !frameStatisticsBlocked && verifiedLayerCount == 1 ? verifiedLayerName : nil
        if verifyUnnamedNativeLayer, sourceID == FrameStatisticsEngine.hudSourceID,
           batch.layerID == nil, batch.nativeEmittedAt != nil, namedLayer == nil {
            waitingNativeBatches.append(batch)
            resolveNativeBatches()
        } else {
            resolveNativeBatches(force: true)
            appendHUD(batch, process: process, sourceID: sourceID, inferredLayer: namedLayer)
        }
        await persistLayerChanges(since: session)
        await flushFramesIfNeeded()
    }

    private func resolveNativeBatches(force: Bool = false) {
        guard let session else { return }
        while let batch = waitingNativeBatches.first, let emittedAt = batch.nativeEmittedAt {
            let hasFollowingObservation = nativeLayerVerification.latestObservation.map { $0 >= emittedAt } ?? false
            guard force || hasFollowingObservation || Date().timeIntervalSince(batch.loggedAt) > 3 ||
                    waitingNativeBatches.count > 64 else { break }
            waitingNativeBatches.removeFirst()
            let proof = nativeLayerVerification.proof(for: batch, sessionStart: session.startedAt)
            let layer = proof?.configuration.identifier
            if let layer {
                let verified = self.session?.verifiedNativeFrameLayers ?? []
                if !verified.contains(layer) {
                    self.session?.verifiedNativeFrameLayers = verified + [layer]
                }
            }
            appendHUD(batch, process: session.target, sourceID: FrameStatisticsEngine.hudSourceID,
                      inferredLayer: layer, nativeLayerProof: proof)
        }
    }

    private func appendHUD(_ batch: HUDFrameBatch, process: ProcessIdentity, sourceID: String,
                           inferredLayer: String?, nativeLayerProof: NativeHUDLayerProof? = nil) {
        guard let session else { return }
        let identified = HUDFrameBatch(firstSequence: batch.firstSequence, intervalsMS: batch.intervalsMS,
                                       gpuTimesMS: batch.gpuTimesMS, loggedAt: batch.loggedAt,
                                       layerID: batch.layerID ?? inferredLayer,
                                       id: batch.id, threadTag: batch.threadTag, fileOffset: batch.fileOffset,
                                       fileNumber: batch.fileNumber, ordinal: batch.ordinal,
                                       graphicsMemory: batch.graphicsMemory, processMemory: batch.processMemory,
                                       logPath: batch.logPath, byteLength: batch.provenance.byteLength,
                                       generation: batch.generation)
        let frames = validator.validate(batch: identified, sessionID: session.id, process: process, sourceID: sourceID)
        guard !frames.isEmpty else { return }
        if let number = identified.fileNumber, let generation = identified.generation {
            let key = "\(number)-\(generation)"
            if !seenSourceKeys.contains(key) {
                seenSourceKeys.insert(key)
                pendingSources.append(HUDLogSource(sessionID: session.id, path: identified.logPath, fileNumber: number,
                                                   generation: generation, firstOffset: identified.fileOffset,
                                                   firstOrdinal: identified.ordinal))
            }
        }
        pendingBatches.append(HUDBatchEvidence(batch: identified, sessionID: session.id, sourceID: sourceID,
                                              process: process, nativeLayerProof: nativeLayerProof))
        pendingFrames.append(contentsOf: frames)
        recentFrames.append(contentsOf: frames)
        let now = DispatchTime.now().uptimeNanoseconds
        let needsImmediate = analysis == nil
            || (frameStatisticsBlocked && analysis?.level == .completeFrames)
            || (analysis?.segments.isEmpty == true && recentFrames.count >= 60 && (analysis?.totalFrames ?? 0) < recentFrames.count)
        if needsImmediate || now - lastAnalysisUptime >= UInt64(analysisInterval * 1_000_000_000) {
            let started = DispatchTime.now().uptimeNanoseconds
            analysis = FrameAnalyzer.analyze(session: self.session ?? session, frames: recentFrames, samples: Array(latest.values))
            let took = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000_000
            analysisInterval = min(10, max(2, took * 4))
            lastAnalysisUptime = DispatchTime.now().uptimeNanoseconds
        }
        frameStatus = analysis.map { "逐帧等级：\($0.level.title)；有效 \($0.eligibleFrames)/\($0.totalFrames) 帧；\($0.reason ?? "连续区间可信")" } ?? "等待逐帧分析"
    }

    private func persistLayerChanges(since previous: SessionRecord) async {
        guard let session, session.id == previous.id,
              session.verifiedFrameLayer != previous.verifiedFrameLayer ||
                session.verifiedNativeFrameLayers != previous.verifiedNativeFrameLayers else { return }
        try? await store.saveSession(session)
    }

    private func flushFramesIfNeeded() async {
        guard state == .recording, !pendingFrames.isEmpty else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        if pendingFrames.count >= 100 || now - lastFlush >= 1_000_000_000 { await flush() }
    }

    public func ingestPower(_ readings: [PowerMetricReading]) async {
        guard state == .recording, let session, session.configuration.privilegedEnabled else {
            noteLateWrite("power readings"); return
        }
        let samples = readings.filter { session.configuration.enabled.contains($0.metric) }.map { reading in
            MetricSample(sessionID: session.id, metric: reading.metric, value: reading.value, windowSeconds: 2,
                         source: "powermetrics plist: \(reading.sourceKey)", scope: "system SoC subsystem",
                         boundary: "estimated subsystem power", estimated: true)
        }
        await ingest(samples)
    }

    public func ingestMetal(_ reading: MetalWindowReading, sessionID: UUID? = nil) async {
        guard state == .recording, let session else { noteLateWrite("metal window"); return }
        guard reading.pid == session.target.pid, sessionID == nil || sessionID == session.id else { return }
        if verifyUnnamedNativeLayer { nativeLayerVerification.observe(reading) }
        // A missing Configuration.Name is displayed as "Metal layer" by the
        // window collector. Only contemporaneous native configuration data
        // can support the unnamed-layer path.
        // It is common for a newly created Wine layer to acquire its name a
        // few seconds after startup. An unnamed window after verification is
        // ambiguous, so it still invalidates the session.
        if reading.layerCount != 1 ||
            (verifiedLayerName != nil && (!reading.hasExplicitLayerName || verifiedLayerName != reading.layer)) {
            frameStatisticsBlocked = true
        } else if reading.hasExplicitLayerName && !frameStatisticsBlocked,
                  var record = self.session, record.verifiedFrameLayer == nil {
            record.verifiedFrameLayer = reading.layer
            self.session = record
        }
        verifiedLayerCount = reading.hasExplicitLayerName ? reading.layerCount : 0
        verifiedLayerName = reading.layerCount == 1 && reading.hasExplicitLayerName ? reading.layer : nil
        resolveNativeBatches()
        if !recentFrames.isEmpty { analysis = FrameAnalyzer.analyze(session: self.session ?? session, frames: recentFrames, samples: Array(latest.values)) }
        var samples: [MetricSample] = []
        let scope = "PID \(reading.pid), \(reading.layer)"
        if session.configuration.enabled.contains(.fps) {
            samples.append(MetricSample(sessionID: session.id, metric: .fps, value: reading.fps, wallTime: reading.wallTime,
                                        windowSeconds: reading.windowSeconds, source: "metalperftrace listen: Frame-On-Glass Interval Stats",
                                        scope: scope, boundary: "window mean, \(reading.frameCount) display intervals"))
        }
        if session.configuration.enabled.contains(.displayIntervalMean) {
            samples.append(MetricSample(sessionID: session.id, metric: .displayIntervalMean, value: reading.meanDisplayIntervalMS,
                                        wallTime: reading.wallTime, windowSeconds: reading.windowSeconds,
                                        source: "metalperftrace listen: Frame-On-Glass Interval Stats", scope: scope,
                                        boundary: "window mean, not a per-frame interval"))
        }
        await persistLayerChanges(since: session)
        await ingest(samples)
        await flushFramesIfNeeded()
    }

    /// External CrossOver log health. During recording the reading is a session
    /// sample; after finalization it goes to the diagnostic table so a sealed
    /// session cannot grow.
    public func ingestExternalLogHealth(_ health: ExternalLogHealth, path: String,
                                        sessionID: UUID?, monitorRun: UUID) async {
        if state == .recording, let session, session.id == sessionID {
            await ingest(health.samples(sessionID: session.id, path: path))
            return
        }
        let record = LogMonitorRecord(monitorRunID: monitorRun, sessionID: sessionID, path: path, health: health)
        do { try await store.appendLogMonitor([record]) }
        catch { errorMessage = "Diagnostic log monitor write failed: \(error.localizedDescription)" }
    }

    public func recordCollectorIssue(_ issue: String, source: String) async { await setCollectorError(issue, source: source) }

    public func markPowerUnavailable(_ issue: String) async {
        guard state == .recording, let session else { noteLateWrite("power unavailable"); return }
        await setCollectorError(issue, source: "powermetrics")
        let missing = [MetricID.cpuPower, .gpuPower].filter { session.configuration.enabled.contains($0) }.map { metric in
            MetricSample(sessionID: session.id, metric: metric, value: nil, windowSeconds: 0,
                         source: "powermetrics", scope: "system SoC subsystem", validity: .unavailable, reason: issue)
        }
        await ingest(missing)
    }

    private func setCollectorError(_ issue: String, source: String = "collector") async {
        guard state == .recording else { noteLateWrite("collector issue"); return }
        errorMessage = issue
        if let session { try? await store.addIssue(CollectorIssue(sessionID: session.id, source: source, message: issue)) }
    }

    public func stop(reason: String = "Stopped by user") async {
        guard state == .recording || state == .failed, session != nil else {
            if state == .completed || state == .stopping { noteLateWrite("stop") }
            return
        }
        resolveNativeBatches(force: true)
        guard var session else { return }
        state = .stopping
        tasks.forEach { $0.cancel() }; tasks = []
        metal?.stop(); metal = nil
        processNetwork?.stop(); processNetwork = nil
        await drainPending()
        analysis = FrameAnalyzer.analyze(session: session, frames: recentFrames, samples: Array(latest.values))
        session.state = fatalStorageError ? .failed : .completed
        session.endedAt = Date(); session.stopReason = fatalStorageError ? errorMessage : reason
        do {
            try await store.finalizeSession(session, analysis: analysis)
        } catch {
            errorMessage = "Could not finalize session: \(error.localizedDescription)"
            session.state = .failed
            try? await store.saveSession(session)
        }
        self.session = session; self.sampler = nil; state = session.state
    }

    /// Frame metadata audit for a finished or active session.
    public func auditMetadata(sessionID: UUID) async throws -> HUDMetadataAudit {
        let snapshot = try await store.snapshot(id: sessionID)
        let sources = try await store.hudLogSources(id: sessionID)
        return HUDMetadataAuditor.audit(session: snapshot.session, frames: snapshot.frames,
                                        batches: snapshot.hudBatches, sources: sources, issues: snapshot.issues)
    }
}
