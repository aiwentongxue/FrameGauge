# FrameGauge

**English** | [简体中文](README.md)

FrameGauge v0.3.3 is an independent macOS game telemetry recorder for Apple Silicon. It records CPU, GPU, memory, disk, network, battery, temperature and fan samples with source and device scope. On the tested macOS 27 machine it records Metal on-glass FPS windows and, when a verified HUD stderr stream is available, individual Present Intervals. Missing readings remain unavailable.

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
3. For a CrossOver game already started by the user with `MTL_HUD_ENABLED=1 MTL_HUD_LOG_ENABLED=1` and **Create log file**, select the actual Wine game PID, then choose **附加 HUD 日志…** and the active `.cxlog`. FrameGauge reads new HUD lines for that exact PID and process start time. It does not start or stop the game or edit the CrossOver log. An unnamed startup layer remains unverified until a name appears. A layer change cuts a trusted interval.
4. Check the collection configuration and manually label any game output/render resolution, graphics backend, scaling, frame generation, and quality preset that cannot be read reliably.
5. Start and stop recording in the dashboard, or use the configurable global shortcut (default `⌃⌥⌘R`). Add event markers or begin/end a named scene during recording.
6. Reopen the session in History and export metric CSV, per-frame CSV or JSON.

Data is stored incrementally in `~/Library/Application Support/com.iven.framegauge/telemetry.sqlite`. An interrupted session is marked failed and kept for inspection on next launch. Frames and window metrics use separate tables and export fields. HUD batch evidence and versioned analysis use additive tables, so older databases remain readable. Frame CSV includes statistical eligibility and the trusted segment ID. The external log monitor samples file size, allocated disk blocks, growth rate and volume free space each second, and saves sourced readings every five seconds. The App warns at 1 GiB or sustained rapid growth, escalates at 2.5 GiB, and stops only FrameGauge recording at 3 GiB or under 5 GiB free. The monitor continues until the selected game process exits. CrossOver still owns its log; exit the game normally when asked.

The bundled command-line probe can collect a self-process sample with `swift run --package-path Packages/FrameGaugeCore FrameGaugeProbe record-full`. It also supports `record-hud APP.app SECONDS` for a test App and `record-crossover-hud PID LOG.cxlog SECONDS` for an already running game. Use `FrameGaugeProbe export Samples/NikkiSessionFinal/recording.sqlite` to regenerate CSV/JSON from a stored session.

## Optional administrator metrics

Copy the App from the DMG to `/Applications` before using the optional administrator mode. The configuration page has an explicit button to register an `SMAppService` daemon. System approval is required. Only then may the daemon run the fixed `powermetrics` CPU/GPU power samplers during recording. If approval is denied or the sampler fails, ordinary recording continues. The app does not request SIP changes or modify game files.

## Current limits

- `metalperftrace listen` provides roughly one-second per-layer on-glass interval summaries. Its FPS is a **window statistic** and never contributes to 1% Low. HUD per-frame logs come from FrameGauge's controlled native-App stderr relay or an explicitly selected external CrossOver log with matching game PID. Unified logging redacts the frame pairs.
- HUD records have ordered frame numbers and interval/GPU durations, but only a **log-batch timestamp**. A single Metal layer must be confirmed separately. Consecutive frame numbers across at least two HUD batches and 60 frames form a trusted segment; a forward sequence gap of up to five frames is allowed at a batch seam, while the same batch still requires strict continuity. A sequence rollback or reset, a larger gap, an out-of-order record, a log-file switch, a non-increasing file offset or a layer change cuts it. Both copies of a repeated number are ineligible. The dashboard, history, CLI and JSON report one of five evidence levels: complete frames, trusted segments, window FPS, hardware only, or unassociated. A window FPS never becomes a Low FPS or frame-time percentile. Original versus generated frame identity remains unknown. Scene intervals from HUD cannot be assigned to manual boundaries reliably and are reported unavailable.
- SMC CPU/GPU temperature sensors and both fan speed sensors were read on the development Mac. CPU/GPU frequency and sensor power were not validated and remain unavailable. CPU/GPU power from the optional daemon still requires a real system authorization test. Total-system power, adapter input, and internal game render resolution remain unavailable.
- CrossOver process identity and game identity are separate: `ProcessIdentity` keeps PID/start time for collection, while `GameIdentity` derives a stable `wine:<bottle>:<exe>` key from `KERN_PROCARGS2`, `WINEPREFIX` and a non-temporary executable path. The actual renderer PID, HUD log tag and named Metal layer must still be verified for each game; selecting the CrossOver parent does not establish a per-frame source. CrossOver owns its `.cxlog`, which may grow while its logging option remains active.
- The first version supports local development signing. It has not been notarized or tested on older macOS versions.

See `Docs/PHASE3_3_REPORT.md` for v0.3.3 evidence, `Docs/PHASE3_2_REPORT.md` for v0.3.2, and `Docs/PHASE3_1_REPORT.md` for the prior phase. Earlier reports remain historical test records.

v0.3.3 adds session sealing (`SESSION_FINALIZATION.md`), per-frame HUD provenance and an audit CLI (`HUD_METADATA_VALIDATION.md`), stable game identity separated from process identity (`GAME_IDENTITY.md`), and a real-game overhead retest (`REAL_GAME_OVERHEAD.md`). Completed sessions reject late samples, frames and batches; post-recording disk monitoring is written to `log_monitor` diagnostics instead of the finished session.
