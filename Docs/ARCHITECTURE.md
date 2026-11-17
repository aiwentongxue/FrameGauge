# Architecture

## v0.4.0 analytics layer

第四阶段在原有采集/存储之上增加只读分析层，不改变录制路径和数据库 schema：

- **Core Analytics**：`StatisticsScope` 定义完整会话、可信分段、窗口 FPS；`AnalyticsQueryService` 从 SQLite 读取原始帧/指标并生成 `SessionAnalytics`、`FrameChartSeries`、`MetricChartSeries`；`BenchmarkComparisonEngine` 只比较同单位、同来源、同范围的数据；`Reporting` 生成报告模型并做隐私清洗。
- **App Analytics**：`AnalyticsModel` 保持 UI 当前会话与范围；`HistoryView`/`AnalyticsDashboardView` 呈现 KPI、分段时间轴、质量与条件；`PerformanceChartsView` 用 Swift Charts 绘制真实帧点；`ComparisonView` 管理 2–4 会话；`ReportPNGRenderer`/`ChartExportService`/`ComparisonReportPNGRenderer` 以 1600×900 设计 + `ImageRenderer.scale` 输出 4K PNG。
- **CLI**：`framegauge-report` 复用同一批 renderer，支持单会话报告/单图与 `--sessions` 多会话对比，输出 JSON 摘要。
- **边界**：分析层只读数据库；缺失值不填 0，不插值，不把窗口 FPS 升级为逐帧 Low/百分位；4K 渲染不放大截图。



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

## v0.3.3 data integrity

- `SessionPipeline.swift` adds `FrameIngestQueue` (one FIFO consumer, explicit `close()`/`drain()` cut-off), `HUDBatchGate` for controlled launches and `LogMonitorRecord`.
- `TelemetryStore` keeps `openSessions`/`closedSessions`. Ordinary writes call `requireOpen`; `finalizeSession` writes the analysis and terminal session row in one `BEGIN IMMEDIATE` transaction. A sealed session can never be reopened by a stray `saveSession`.
- `RecordingCoordinator.stop()` is `stopping → cancel → drain → full analysis → finalize`. Analysis during recording is throttled (2 s, adaptive to 4× measured cost, max 10 s), while stop always recomputes.
- After stop, `ingestExternalLogHealth` routes disk monitoring to `log_monitor` instead of the finished session.
- `HUDLogProvenance` + `hud_log_sources` record log path, inode, generation, byte offset, ordinal. `HUDMetadataAuditor`/`audit-metadata` report traceability without fabricating missing positions.
- `GameIdentity.swift` and `ProcessIdentityProbe.swift` separate stable game identity from process identity; `gameIdentity` is an optional session field for backward compatibility.
