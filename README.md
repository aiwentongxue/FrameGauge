# FrameGauge（帧衡）

FrameGauge is an independent macOS game telemetry recorder for Apple Silicon. It records CPU, GPU, memory, disk, network, battery, temperature and fan samples with source and device scope. On the tested macOS 27 machine it records both Metal on-glass FPS windows and, for explicitly controlled launches, Metal HUD Present Intervals. Missing readings remain unavailable.

## Build

Requirements: macOS 14+, Xcode 27.2 or a compatible Swift 6 toolchain, and XcodeGen for regenerating the checked-in project.

```sh
xcodebuild -project FrameGauge.xcodeproj -scheme FrameGauge -configuration Debug CODE_SIGNING_ALLOWED=NO build
cd Packages/FrameGaugeCore && swift test
```

For a locally signed arm64 DMG, run `Scripts/package-local.sh OUTPUT_DIRECTORY`. The script expects the Apple Development identity in `FRAMEGAUGE_SIGNING_IDENTITY` or uses the current development Mac's identity. The output is a **local development build**, not a notarized public release.

## Record a session

1. For existing processes, select the game by name/PID or enter the exact PID manually. This mode keeps aggregate Metal FPS windows; it cannot retroactively enable per-frame HUD logging.
2. For a macOS App that is not running, use **受控启动 App…** and confirm each launch. FrameGauge starts its executable with `MTL_HUD_ENABLED=1` and `MTL_HUD_LOG_ENABLED=1`, reads its HUD stderr, and starts recording. Stopping recording leaves the App running. Some Apps require LaunchServices and cannot use this direct-launch mode.
3. Check the collection configuration and manually label any game output/render resolution, graphics backend, scaling, frame generation, and quality preset that cannot be read reliably.
4. Start and stop recording in the dashboard, or use the configurable global shortcut (default `⌃⌥⌘R`). Add event markers or begin/end a named scene during recording.
5. Reopen the session in History and export metric CSV, per-frame CSV or JSON.

Data is stored incrementally in `~/Library/Application Support/com.iven.framegauge/telemetry.sqlite`. An interrupted session is marked failed and kept for inspection on next launch. Frames and window metrics use separate tables and export fields. CSV has one row per recorded sample, including validity, source and scope.

The bundled command-line probe can collect a self-process sample with `swift run --package-path Packages/FrameGaugeCore FrameGaugeProbe record-full`. It also supports `record-hud APP.app SECONDS` for a test App. Use `FrameGaugeProbe export Samples/NikkiSessionFinal/recording.sqlite` to regenerate CSV/JSON from a stored session.

## Optional administrator metrics

Copy the App from the DMG to `/Applications` before using the optional administrator mode. The configuration page has an explicit button to register an `SMAppService` daemon. System approval is required. Only then may the daemon run the fixed `powermetrics` CPU/GPU power samplers during recording. If approval is denied or the sampler fails, ordinary recording continues. The app does not request SIP changes or modify game files.

## Current limits

- `metalperftrace listen` provides roughly one-second per-layer on-glass interval summaries. Its FPS is a **window statistic** and never contributes to 1% Low. HUD per-frame logs are available only when FrameGauge directly starts a compatible macOS App and captures its stderr. Unified logging redacts the frame pairs.
- HUD records have ordered frame numbers and interval/GPU durations, but only a **log-batch timestamp**. A single Metal layer must be confirmed separately before the UI shows per-frame FPS and Low FPS. Original versus generated frame identity remains unknown. Scene intervals from HUD cannot be assigned to manual boundaries reliably and are reported unavailable.
- SMC CPU/GPU temperature sensors and both fan speed sensors were read on the development Mac. CPU/GPU frequency and sensor power were not validated and remain unavailable. CPU/GPU power from the optional daemon still requires a real system authorization test. Total-system power, adapter input, and internal game render resolution remain unavailable.
- Wine/CrossOver process identity uses a path heuristic and manual PID selection. The actual renderer PID and HUD environment propagation must be checked for each CrossOver game; selecting the CrossOver parent does not establish a per-frame source.
- The first version supports local development signing. It has not been notarized or tested on older macOS versions.

See `Docs/PHASE3_2026-11-14.md` for Phase 3 capabilities and actual tests. Earlier phase reports remain historical test records.
