import Foundation
import FrameGaugeCore

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "recover" {
    guard arguments.count >= 2 else { fputs("Usage: FrameGaugeProbe recover RECORDING.sqlite [REASON]\n", stderr); exit(2) }
    do {
        let store = try TelemetryStore(url: URL(fileURLWithPath: arguments[1]).standardizedFileURL)
        let reason = arguments.count > 2 ? arguments.dropFirst(2).joined(separator: " ") : "Probe interrupted"
        var recovered = 0
        for var session in try await store.sessions() where session.state == .recording || session.state == .preparing || session.state == .stopping {
            session.state = .failed; session.endedAt = Date(); session.stopReason = reason
            try await store.saveSession(session)
            recovered += 1
        }
        print("interrupted sessions recovered: \(recovered)")
    } catch { fputs("Recovery failed: \(error)\n", stderr); exit(2) }
    exit(0)
}
if arguments.first == "inspect" {
    guard arguments.count >= 2 else { fputs("Usage: FrameGaugeProbe inspect RECORDING.sqlite\n", stderr); exit(2) }
    do {
        let store = try TelemetryStore(url: URL(fileURLWithPath: arguments[1]).standardizedFileURL)
        guard let session = try await store.sessions().first else { exit(2) }
        let snapshot = try await store.snapshot(id: session.id)
        let analysis = snapshot.frameAnalysis
        print("frames=\(snapshot.frames.count) samples=\(snapshot.samples.count) verified_layer=\(session.verifiedFrameLayer ?? "none")")
        print("level=\(analysis.level.rawValue) source=\(analysis.sourceID ?? "none") valid=\(analysis.eligibleFrames)/\(analysis.totalFrames) coverage=\(analysis.coverage.map(String.init(describing:)) ?? "none") segments=\(analysis.segments.count) exclusions=\(analysis.exclusions) boundaries=\(analysis.boundaries)")
        if let statistics = analysis.fullStatistics ?? analysis.segments.max(by: { $0.statistics.validCount < $1.statistics.validCount })?.statistics {
            print("range=\(statistics.firstBatchTime)...\(statistics.lastBatchTime) source=\(statistics.sourceID) valid=\(statistics.validCount) coverage=\(statistics.coverage.map(String.init(describing:)) ?? "none") " +
                  "fps=\(statistics.averageFPS.map(String.init(describing:)) ?? "none") " +
                  "low1=\(statistics.onePercentLowFPS.map(String.init(describing:)) ?? "none") " +
                  "p99ms=\(statistics.p99MS.map(String.init(describing:)) ?? "none")")
        } else { print("verified_frame_statistics_unavailable=\(analysis.reason ?? "unknown reason")") }
    } catch { fputs("Inspect failed: \(error)\n", stderr); exit(2) }
    exit(0)
}
if arguments.first == "record-crossover-hud" {
    guard arguments.count >= 4, let pid = Int32(arguments[1]) else {
        fputs("Usage: FrameGaugeProbe record-crossover-hud PID LOG.cxlog SECONDS\n", stderr); exit(2)
    }
    let seconds = Double(arguments[3]) ?? 10
    let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let logURL = URL(fileURLWithPath: arguments[2]).standardizedFileURL
    do {
        guard let target = ProcessCatalog.identity(pid: pid) else { throw RecordingError.targetMissing }
        let store = try TelemetryStore(url: folder.appendingPathComponent("recording.sqlite"))
        let coordinator = RecordingCoordinator(store: store)
        let follower = HUDLogFollower()
        let logMonitor = ExternalLogMonitor()
        let logState = ProbeLogState()
        var configuration = RecordingConfiguration()
        configuration.enabled.formUnion([.cpuTemperature, .gpuTemperature, .fanRPM, .cpuEFrequency, .cpuPFrequency,
                                         .cpuFrequency, .gpuFrequency, .cpuSensorPower, .gpuSensorPower, .batteryPower,
                                         .processNetworkReceived, .processNetworkSent])
        try await coordinator.start(target: target, configuration: configuration, expectsHUD: true)
        do {
            try follower.start(logURL: logURL, target: target, onBatch: { batch in
                Task { await coordinator.ingestHUD(batch, from: target,
                                                   sourceID: FrameStatisticsEngine.crossOverHUDSourceID) }
            }, onIssue: { issue in
                Task { await coordinator.recordCollectorIssue(issue, source: FrameStatisticsEngine.crossOverHUDSourceID) }
            })
        } catch { await coordinator.stop(reason: "External HUD log attach failed"); throw error }
        guard let monitoringSessionID = await coordinator.status().session?.id else { throw StoreError.sessionMissing }
        logMonitor.start(url: logURL, target: target, onReading: { health, save in
            Task {
                await logState.update(health)
                if save { try? await store.append(health.samples(sessionID: monitoringSessionID, path: logURL.path)) }
            }
        }, onIssue: { issue in
            Task { await coordinator.recordCollectorIssue(issue, source: "CrossOver log filesystem metadata") }
        })
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, ProcessCatalog.stillRunning(target), !(await logState.quotaReached) {
            try await Task.sleep(for: .seconds(1))
        }
        let quotaReached = await logState.quotaReached
        if quotaReached {
            fputs("CrossOver log reached 3 GiB or volume free space fell below 5 GiB. FrameGauge recording stops; please exit the game normally.\n", stderr)
        }
        follower.stopReading()
        try await Task.sleep(for: .milliseconds(200))
        await coordinator.stop(reason: quotaReached ? "External log quota reached; game remains running" : "CrossOver HUD probe duration reached")
        if ProcessCatalog.stillRunning(target) {
            fputs("FrameGauge recording ended; external log monitoring continues until the game exits normally.\n", stderr)
        }
        var quotaReminderSent = quotaReached
        while ProcessCatalog.stillRunning(target) {
            try await Task.sleep(for: .seconds(5))
            if let health = await logState.latest, health.alert == .stopRecording, !quotaReminderSent {
                fputs("External log reached 3 GiB or volume free space fell below 5 GiB. Please exit the game normally.\n", stderr)
                quotaReminderSent = true
            }
        }
        logMonitor.stop()
        // Let metadata samples already queued by the timer reach the store.
        try await Task.sleep(for: .milliseconds(250))
        let status = await coordinator.status()
        guard let id = status.session?.id else { exit(2) }
        let snapshot = try await store.snapshot(id: id)
        try await store.exportFramesCSV(id: id, to: folder.appendingPathComponent("frames.csv"))
        try await store.exportSessionJSON(id: id, to: folder.appendingPathComponent("recording.json"))
        try await store.exportSamplesCSV(id: id, to: folder.appendingPathComponent("recording.csv"))
        print("CrossOver HUD frames: \(snapshot.frames.count); metric samples: \(snapshot.samples.count); " +
              "target PID: \(target.pid); verified layer: \(snapshot.session.verifiedFrameLayer ?? "none"); " +
              "blocked: \(snapshot.session.frameStatisticsUnavailableReason ?? "none")")
    } catch { fputs("CrossOver HUD record failed: \(error)\n", stderr); exit(2) }
    exit(0)
}
if arguments.first == "record-hud" {
    guard arguments.count >= 3 else { fputs("Usage: FrameGaugeProbe record-hud APP.app SECONDS\n", stderr); exit(2) }
    let appURL = URL(fileURLWithPath: arguments[1]).standardizedFileURL
    let seconds = Double(arguments[2]) ?? 10
    let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    do {
        let store = try TelemetryStore(url: folder.appendingPathComponent("recording.sqlite"))
        let coordinator = RecordingCoordinator(store: store)
        let launcher = HUDProcessLauncher()
        let targetState = HUDTargetState()
        let target = try launcher.launch(appURL: appURL, onBatch: { batch in
            Task {
                if let identity = await targetState.identity {
                    await coordinator.ingestHUD(batch, from: identity)
                }
            }
        }, onIssue: { issue in
            Task { await coordinator.recordCollectorIssue(issue, source: "Metal Performance HUD") }
        })
        await targetState.set(target)
        try await coordinator.start(target: target, configuration: RecordingConfiguration(), expectsHUD: true)
        try await Task.sleep(for: .seconds(seconds))
        launcher.stopReading()
        try await Task.sleep(for: .milliseconds(200))
        await coordinator.stop(reason: "HUD probe duration reached")
        guard let id = await coordinator.status().session?.id else { exit(2) }
        let snapshot = try await store.snapshot(id: id)
        try await store.exportFramesCSV(id: id, to: folder.appendingPathComponent("frames.csv"))
        try await store.exportSessionJSON(id: id, to: folder.appendingPathComponent("recording.json"))
        print("HUD frames: \(snapshot.frames.count); metric samples: \(snapshot.samples.count); target PID: \(target.pid)")
    } catch { fputs("HUD record failed: \(error)\n", stderr); exit(2) }
    exit(0)
}
if arguments.first == "export" {
    guard arguments.count > 1 else { fputs("Usage: FrameGaugeProbe export RECORDING.sqlite\n", stderr); exit(2) }
    let database = URL(fileURLWithPath: arguments[1]).standardizedFileURL
    do {
        let store = try TelemetryStore(url: database)
        guard let session = try await store.sessions().first else { fputs("No session in database\n", stderr); exit(2) }
        let folder = database.deletingLastPathComponent()
        try await store.exportSamplesCSV(id: session.id, to: folder.appendingPathComponent("recording.csv"))
        try await store.exportSessionJSON(id: session.id, to: folder.appendingPathComponent("recording.json"))
        try await store.exportFramesCSV(id: session.id, to: folder.appendingPathComponent("frames.csv"))
        print("exported streaming CSV and JSON for session \(session.id)")
    } catch { fputs("Export failed: \(error)\n", stderr); exit(2) }
    exit(0)
}

actor HUDTargetState {
    private(set) var identity: ProcessIdentity?
    func set(_ value: ProcessIdentity) { identity = value }
}
actor ProbeLogState {
    private(set) var latest: ExternalLogHealth?
    private(set) var quotaReached = false
    func update(_ reading: ExternalLogHealth) {
        latest = reading
        if reading.alert == .stopRecording { quotaReached = true }
    }
}
let recording = arguments.first == "record" || arguments.first == "record-full"
let pid = (recording ? arguments.dropFirst().first : arguments.first).flatMap(Int32.init) ?? ProcessInfo.processInfo.processIdentifier
guard let target = ProcessCatalog.identity(pid: pid) else {
    fputs("Cannot inspect PID \(pid)\n", stderr)
    exit(1)
}
if recording {
    let seconds = arguments.count > 2 ? (Double(arguments[2]) ?? 8) : 8
    let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let database = folder.appendingPathComponent("recording.sqlite")
    do {
        let store = try TelemetryStore(url: database)
        let coordinator = RecordingCoordinator(store: store)
        var configuration = RecordingConfiguration()
        if arguments.first == "record-full" {
            configuration.enabled.formUnion([.cpuTemperature, .gpuTemperature, .fanRPM, .cpuEFrequency, .cpuPFrequency, .cpuFrequency,
                                             .gpuFrequency, .cpuSensorPower, .gpuSensorPower, .batteryPower,
                                             .processNetworkReceived, .processNetworkSent])
        }
        try await coordinator.start(target: target, configuration: configuration)
        try await Task.sleep(for: .seconds(seconds))
        await coordinator.stop(reason: "Probe duration reached")
        guard let sessionID = await coordinator.status().session?.id else { exit(2) }
        let snapshot = try await store.snapshot(id: sessionID)
        try SessionExporter.csv(snapshot).write(to: folder.appendingPathComponent("recording.csv"), atomically: true, encoding: .utf8)
        try SessionExporter.json(snapshot).write(to: folder.appendingPathComponent("recording.json"))
        print("recorded \(snapshot.samples.count) samples for \(target.name) in \(database.path)")
    } catch { fputs("Record failed: \(error)\n", stderr); exit(2) }
} else {
    let sampler = SystemSampler(target: target)
    let id = UUID()
    let selected = arguments.first == "sensors"
        ? Set([MetricID.cpuTemperature, .gpuTemperature, .fanRPM, .cpuSensorPower, .gpuSensorPower, .cpuFrequency, .cpuEFrequency, .cpuPFrequency, .gpuFrequency])
        : Set(MetricID.allCases.filter(\.defaultEnabled)).union([.batteryPower])
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    for _ in 0..<5 {
        let results = sampler.cpu(sessionID: id, enabled: selected) + sampler.memory(sessionID: id, enabled: selected) + sampler.slow(sessionID: id, enabled: selected)
        for sample in results {
            if let data = try? encoder.encode(sample), let line = String(data: data, encoding: .utf8) { print(line) }
        }
        try? await Task.sleep(for: .seconds(0.5))
    }
}
