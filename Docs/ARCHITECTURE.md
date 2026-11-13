# Architecture

`FrameGaugeApp` owns the SwiftUI dashboard, configuration, history, hotkey, process picker and optional helper registration. `FrameGaugeCore` owns data types, a C shim for Mach/libproc/IOKit, samplers, the Metal stream parser, recording coordination, statistics, SQLite storage and exports. The app polls immutable coordinator status; collectors and storage do not depend on view refresh.

## Recording data flow

1. Resolve target PID, executable path, bundle identity/version and process start time.
2. Persist a session in `preparing`, then `recording` state before collectors start.
3. Independent 0.5 s and 2 s loops read CPU/memory and thermal/battery. On macOS 27, a separate `metalperftrace listen` subprocess streams process/layer windows. The optional root daemon samples `powermetrics` after explicit user registration.
4. Tag each sample with the collector's own timestamp, duration, source and scope. Flush up to 100 samples or one second to SQLite WAL with `synchronous=FULL`.
5. On stop or target process exit, stop subprocesses, flush, set end time and save terminal state. On next launch, any session left preparing/recording/stopping is marked failed but retained.

`MetricSample.value` is optional; unavailable/error rows carry a reason. CSV is one row per sample. JSON contains the full session metadata, samples, event markers and collector errors. Statistics exclude invalid and missing rows. Window FPS averages are weighted by the observed window duration. The formula reserved for true frame-level 1% Low is `1000 / mean(slowest ceil(1% × N) individual frame intervals in ms)` and is unused until individual intervals are verified.

## Privileged boundary

`FrameGaugeDaemon` is embedded in the app bundle with a `Contents/Library/LaunchDaemons` plist and registered only from the explicit configuration button. `NSXPCConnection.setCodeSigningRequirement` restricts connections to the expected signed FrameGauge bundle/team. The daemon launches `/usr/bin/powermetrics` with fixed arguments, parses NUL-delimited plists, and transmits only recognized typed readings. It does not accept paths or command arguments from the app. It stops the subprocess on recording stop or XPC invalidation. The main app remains unprivileged and usable if the daemon is denied.

The helper bundle ID and developer Team ID are development identifiers; update both the Xcode project configuration and the daemon signing requirement together for another team. The local development DMG is not notarized.
