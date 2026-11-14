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
        let verified = FrameStatisticsEngine.verifiedResult(session: snapshot.session, frames: snapshot.frames)
        print("frames=\(snapshot.frames.count) samples=\(snapshot.samples.count) verified_layer=\(session.verifiedFrameLayer ?? "none")")
        if let statistics = verified.statistics {
            print("source=\(statistics.sourceID) valid=\(statistics.validCount) coverage=\(statistics.coverage.map(String.init(describing:)) ?? "none") " +
                  "fps=\(statistics.averageFPS.map(String.init(describing:)) ?? "none") " +
                  "low1=\(statistics.onePercentLowFPS.map(String.init(describing:)) ?? "none") " +
                  "p99ms=\(statistics.p99MS.map(String.init(describing:)) ?? "none")")
        } else { print("verified_frame_statistics_unavailable=\(verified.reason ?? "unknown reason")") }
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
        try await Task.sleep(for: .seconds(seconds))
        follower.stopReading()
        try await Task.sleep(for: .milliseconds(200))
        await coordinator.stop(reason: "CrossOver HUD probe duration reached")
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
        let snapshot = try await store.snapshot(id: session.id)
        let folder = database.deletingLastPathComponent()
        try SessionExporter.csv(snapshot).write(to: folder.appendingPathComponent("recording.csv"), atomically: true, encoding: .utf8)
        try SessionExporter.json(snapshot).write(to: folder.appendingPathComponent("recording.json"), options: .atomic)
        try await store.exportFramesCSV(id: session.id, to: folder.appendingPathComponent("frames.csv"))
        print("exported \(snapshot.samples.count) samples and \(snapshot.issues.count) collector issues")
    } catch { fputs("Export failed: \(error)\n", stderr); exit(2) }
    exit(0)
}

actor HUDTargetState {
    private(set) var identity: ProcessIdentity?
    func set(_ value: ProcessIdentity) { identity = value }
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
