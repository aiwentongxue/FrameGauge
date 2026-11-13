# FrameGauge（帧衡）

FrameGauge is an early, independent macOS game telemetry recorder for Apple Silicon. It records real CPU, memory, battery, thermal, and—on this tested macOS 27 machine—Metal on-glass FPS window measurements. Unsupported readings remain unavailable.

## Build

Requirements: macOS 14+, Xcode 27.2 or a compatible Swift 6 toolchain, and XcodeGen for regenerating the checked-in project.

```sh
xcodebuild -project FrameGauge.xcodeproj -scheme FrameGauge -configuration Debug CODE_SIGNING_ALLOWED=NO build
cd Packages/FrameGaugeCore && swift test
```

For a locally signed arm64 DMG, run `Scripts/package-local.sh OUTPUT_DIRECTORY`. The script expects the Apple Development identity in `FRAMEGAUGE_SIGNING_IDENTITY` or uses the current development Mac's identity. The output is a **local development build**, not a notarized public release.

## Record a session

1. Open FrameGauge and launch the game.
2. Select its process by name/PID, or enter the exact PID manually for a Wine process.
3. Check the collection configuration and manually label any game output/render resolution, graphics backend, scaling, frame generation, and quality preset that cannot be read reliably.
4. Start and stop recording in the dashboard, or use the configurable global shortcut (default `⌃⌥⌘R`). Add scene markers during recording.
5. Reopen the session in History and export CSV or JSON.

Data is stored incrementally in `~/Library/Application Support/com.iven.framegauge/telemetry.sqlite`. An interrupted session is marked failed and kept for inspection on next launch. CSV has one row per recorded sample, including missing status and source.

The bundled command-line probe can collect a short self-process sample with `swift run --package-path Packages/FrameGaugeCore FrameGaugeProbe record self 8`. Use `FrameGaugeProbe export Samples/NikkiSessionFinal/recording.sqlite` to regenerate CSV/JSON from a stored session.

## Optional administrator metrics

Copy the App from the DMG to `/Applications` before using the optional administrator mode. The configuration page has an explicit button to register an `SMAppService` daemon. System approval is required. Only then may the daemon run the fixed `powermetrics` CPU/GPU power samplers during recording. If approval is denied or the sampler fails, ordinary recording continues. The app does not request SIP changes or modify game files.

## Current limits

- macOS 27 `metalperftrace listen` was verified against the native macOS game 无限暖暖 on the development Mac. It provides roughly one-second per-layer on-glass interval summaries. The resulting FPS and mean display interval are **window statistics**, not individual frames; this version does not calculate 1% Low or per-frame P95/P99.
- CPU/GPU power from the optional daemon still requires a real system authorization test. Frequency, temperature, total-system power, adapter input, and internal game render resolution remain unavailable unless a source is separately verified.
- Wine/CrossOver process identity uses a path heuristic and manual PID selection; no Wine game was runtime-tested in this phase.
- The first version supports local development signing. It has not been notarized or tested on older macOS versions.

See `Docs/METRIC_CAPABILITIES.md`, `Docs/DATA_SOURCES.md`, and the two phase reports for exact verification results.
