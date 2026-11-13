# Phase 2 · app and recording report

Date: 2026-11-13 (Asia/Shanghai).

## Delivered implementation

- Independent SwiftUI macOS app with dashboard, collection settings, editable global shortcut, process picker/manual PID, event markers and history detail. Game version, environment heuristic, system/chip/memory and desktop display are stored separately from manually labeled render conditions.
- `RecordingCoordinator` with idle/preparing/recording/stopping/completed/failed states, target-exit detection, independent fast/slow/Metal collectors and one-second/100-row SQLite WAL commits. Session, sample, event-marker and collector-error tables are persisted. The next launch marks interrupted sessions failed while retaining their samples.
- Verified system/process CPU, per-core system CPU, process physical footprint, memory, swap, battery percent, thermal state, and macOS 27 Metal on-glass window FPS/mean interval. Unsupported fields display unavailable. Basic valid-only min/mean/max/count statistics and raw CSV/JSON export are implemented.
- Optional user-registered `SMAppService` root daemon with fixed `powermetrics` command, signed XPC client requirement and typed CPU/GPU power messages. Its authorized runtime path has not been exercised because the system requires an interactive administrator approval. No power reading is claimed verified.
- A generated FG icon derived from the supplied image; the original MG PNG remains intact. A local arm64 App is signed with Apple Development and packaged in a DMG. The DMG is not notarized.

## Tests run

`swift test` passed **6 tests / 0 failures**, including duration-weighted FPS means, persisted collector errors, and two consecutive sessions with administrator power denied while ordinary process samples continued. `xcodebuild` Debug and Release builds succeeded. The locally signed DMG was mounted; its embedded App and daemon were arm64, the launchd plist passed `plutil -lint`, and `codesign --verify --strict --deep` passed. The App extracted from the DMG launched as a distinct process.

The CLI uses the same `RecordingCoordinator` as the App. It completed an eight-second self-process session (298 samples), a target-exit session (85 samples, ended automatically), and a 120-second native game process session (4,684 samples, including 105 valid Metal FPS windows and 229 valid game-CPU windows). `Samples/NikkiSessionFinal` contains the corrected final game sample and independent CSV/JSON exports. The earlier runs before the Mach timebase fix are kept under ignored `Samples/private/` and excluded from the deliverable.

Native UI accessibility initially showed the dashboard and controls. Subsequent computer-use reads of FrameGauge closed the UI bridge, so end-to-end button interaction, global hotkey collision, history reopening through the GUI and the administrator approval flow remain **unverified by UI automation**. The storage, parser, export and target-exit paths were tested directly through the shared core. The game screen could not be observed, so its process telemetry does not establish interactive gameplay.

## Next phase recommendation

Add a verified per-frame source (Metal HUD logging when the game can opt in, or another supported Metal trace export), then implement real 1% Low, frame-time percentiles and detailed Charts visualizations. Validate the optional daemon with user authorization and multiple macOS/Apple Silicon versions before treating CPU/GPU power as supported.
