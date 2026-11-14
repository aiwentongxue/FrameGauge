import Foundation

public enum RecordingError: Error, LocalizedError, Sendable {
    case targetMissing, alreadyRecording
    public var errorDescription: String? {
        switch self { case .targetMissing: "Target process is no longer running"; case .alreadyRecording: "A recording is already active" }
    }
}

public struct RecordingStatus: Sendable {
    public let state: RecordingState
    public let session: SessionRecord?
    public let latest: [String: MetricSample]
    public let sampleCount: Int
    public let error: String?
    public init(state: RecordingState, session: SessionRecord?, latest: [String: MetricSample], sampleCount: Int, error: String?) {
        self.state = state; self.session = session; self.latest = latest; self.sampleCount = sampleCount; self.error = error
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
    private var isFlushing = false
    private var flushWaiters: [CheckedContinuation<Void, Never>] = []
    private var latest: [String: MetricSample] = [:]
    private var count = 0
    private var lastFlush = DispatchTime.now().uptimeNanoseconds
    private var errorMessage: String?
    private var fatalStorageError = false
    public init(store: TelemetryStore) { self.store = store }
    public func status() -> RecordingStatus { RecordingStatus(state: state, session: session, latest: latest, sampleCount: count, error: errorMessage) }
    public func start(target: ProcessIdentity, configuration: RecordingConfiguration) async throws {
        guard state != .recording && state != .preparing && state != .stopping && !isFlushing else { throw RecordingError.alreadyRecording }
        guard ProcessCatalog.stillRunning(target) else { throw RecordingError.targetMissing }
        state = .preparing; errorMessage = nil; fatalStorageError = false; latest = [:]; count = 0; pending = []
        var new = SessionRecord(target: target, configuration: configuration)
        do {
            try await store.saveSession(new)
            new.state = .recording; try await store.saveSession(new)
            session = new; sampler = SystemSampler(target: target); state = .recording
            lastFlush = DispatchTime.now().uptimeNanoseconds
            if (configuration.enabled.contains(.fps) || configuration.enabled.contains(.displayIntervalMean)) && MetalPerformanceCollector.isAvailable {
                let collector = MetalPerformanceCollector(pid: target.pid, onReading: { [weak self] reading in
                    Task { await self?.ingestMetal(reading) }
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
    public func ingestProcessNetwork(_ reading: ProcessNetworkCounters?) async {
        guard state == .recording, let session, let sampler else { return }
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
        guard state == .recording, !samples.isEmpty else { return }
        for sample in samples { latest[sample.seriesID] = sample }
        pending.append(contentsOf: samples)
        let now = DispatchTime.now().uptimeNanoseconds
        if pending.count >= 100 || now - lastFlush >= 1_000_000_000 { await flush() }
    }
    private func flush() async {
        if isFlushing {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                flushWaiters.append(waiter)
            }
            return
        }
        guard !fatalStorageError, !pending.isEmpty else { return }
        isFlushing = true
        while !pending.isEmpty && !fatalStorageError {
            // Remove the batch before yielding to the store actor. Ingest can add more
            // samples during that await; they must remain queued for the next pass.
            let batch = pending
            pending.removeAll(keepingCapacity: true)
            do {
                try await store.append(batch)
                count += batch.count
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
    public func addMarker(_ note: String) async throws {
        guard state == .recording, let session else { return }
        try await store.addMarker(EventMarker(sessionID: session.id, note: note))
    }
    public func ingestPower(_ readings: [PowerMetricReading]) async {
        guard state == .recording, let session, session.configuration.privilegedEnabled else { return }
        let samples = readings.filter { session.configuration.enabled.contains($0.metric) }.map { reading in
            MetricSample(sessionID: session.id, metric: reading.metric, value: reading.value, windowSeconds: 2,
                         source: "powermetrics plist: \(reading.sourceKey)", scope: "system SoC subsystem",
                         boundary: "estimated subsystem power", estimated: true)
        }
        await ingest(samples)
    }
    public func ingestMetal(_ reading: MetalWindowReading) async {
        guard state == .recording, let session else { return }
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
        await ingest(samples)
    }
    public func recordCollectorIssue(_ issue: String, source: String) async { await setCollectorError(issue, source: source) }
    public func markPowerUnavailable(_ issue: String) async {
        guard state == .recording, let session else { return }
        await setCollectorError(issue, source: "powermetrics")
        let missing = [MetricID.cpuPower, .gpuPower].filter { session.configuration.enabled.contains($0) }.map { metric in
            MetricSample(sessionID: session.id, metric: metric, value: nil, windowSeconds: 0,
                         source: "powermetrics", scope: "system SoC subsystem", validity: .unavailable, reason: issue)
        }
        await ingest(missing)
    }
    private func setCollectorError(_ issue: String, source: String = "collector") async {
        guard state == .recording else { return }
        errorMessage = issue
        if let session { try? await store.addIssue(CollectorIssue(sessionID: session.id, source: source, message: issue)) }
    }
    public func stop(reason: String = "Stopped by user") async {
        guard state == .recording || state == .failed, var session else { return }
        state = .stopping; tasks.forEach { $0.cancel() }; tasks = []
        metal?.stop(); metal = nil
        processNetwork?.stop(); processNetwork = nil
        await flush()
        session.state = fatalStorageError ? .failed : .completed
        session.endedAt = Date(); session.stopReason = fatalStorageError ? errorMessage : reason
        do { try await store.saveSession(session) }
        catch { errorMessage = "Could not finalize session: \(error.localizedDescription)"; session.state = .failed }
        self.session = session; self.sampler = nil; state = session.state
    }
}
