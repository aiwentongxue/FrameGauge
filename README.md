# FrameGauge（帧衡）

**简体中文** | [English](README.en.md)

FrameGauge v0.4.0 是面向 Apple Silicon 的独立 macOS 游戏遥测与性能分析工具。它记录 CPU、GPU、内存、磁盘、网络、电池、温度和风扇样本，并保留来源与设备范围。在已测试的 macOS 27 机器上，它可记录 Metal 实际上屏 FPS 窗口；当存在经过验证的 HUD stderr 流时，还可记录逐帧 Present Interval。缺失的读数保持为不可用。

## 构建

要求：macOS 14+、Xcode 27.2 或兼容的 Swift 6 工具链，以及用于重新生成已提交工程的 XcodeGen。

```sh
xcodebuild -project FrameGauge.xcodeproj -scheme FrameGauge -configuration Debug CODE_SIGNING_ALLOWED=NO build
cd Packages/FrameGaugeCore && swift test
```

本地签名的 arm64 DMG：运行 `Scripts/package-local.sh OUTPUT_DIRECTORY`，当前产物为 `build/Dist/FrameGauge-0.4.0-Dev-arm64.dmg`。脚本从 `FRAMEGAUGE_SIGNING_IDENTITY` 读取 Apple Development 身份，或使用当前开发 Mac 的身份。产物是**本地开发构建**，不是已公证的公开版本。

## 录制会话

1. 对已运行的进程，可按名称/PID 选择游戏，或手动输入准确 PID。此模式保留聚合的 Metal FPS 窗口；无法回溯开启逐帧 HUD 日志。
2. 对尚未运行的 macOS App，使用 **受控启动 App…** 并确认每次启动。FrameGauge 会用 `MTL_HUD_ENABLED=1` 和 `MTL_HUD_LOG_ENABLED=1` 启动其可执行文件，读取 HUD stderr 并开始录制。停止录制不会结束 App。某些 App 需要 LaunchServices，不能使用这种直接启动模式。
3. 对已经由用户启动、且设置了 `MTL_HUD_ENABLED=1 MTL_HUD_LOG_ENABLED=1` 并勾选 **Create log file** 的 CrossOver 游戏，选择实际的 Wine 游戏 PID，然后选择 **附加 HUD 日志…** 和当前活动的 `.cxlog`。FrameGauge 只读取该准确 PID 和进程启动时间对应的新 HUD 行；它不会启动或停止游戏，也不会修改 CrossOver 日志。未命名的启动图层在出现名称前保持未验证。图层变化会切断可信区间。
4. 检查采集配置，并手动补充无法可靠读取的游戏输出/渲染分辨率、图形后端、缩放、帧生成和质量预设。
5. 在仪表盘开始和停止录制，或使用可配置的全局快捷键（默认 `⌃⌥⌘R`）。录制期间可添加事件标记，或开始/结束命名场景。
6. 在历史记录中重新打开会话，查看完整会话/可信分段的 KPI、分段表、FPS 与 Frame Time 曲线、CPU/GPU/内存曲线，并导出指标 CSV、逐帧 CSV、JSON、单图 PNG 或 3840×2160 完整报告。
7. 勾选 2–4 条会话进入 **性能对比**：柱状图、逐项表、条件/硬件差异与不可比 warning；只有指标、单位、来源、范围和样本量一致时才显示排名。

第四阶段的统计与图表模型位于 `Packages/FrameGaugeCore/Sources/FrameGaugeCore/Analytics/`，App 侧位于 `FrameGaugeApp/Analytics/`。详细约束见 `Docs/PHASE4_REPORT.md`、`Docs/ANALYTICS_ARCHITECTURE.md`、`Docs/REPORT_EXPORT.md`。

数据以增量方式存储在 `~/Library/Application Support/com.iven.framegauge/telemetry.sqlite`。中断的会话会标记为失败，并在下次启动时保留以供检查。帧和窗口指标使用独立的表和导出字段。HUD 批次证据和版本化分析使用追加式表，因此旧数据库仍可读取。逐帧 CSV 包含统计资格和可信分段 ID。外部日志监视器每秒采样文件大小、已分配磁盘块、增长速率和卷剩余空间，并每五秒保存带来源的读数。App 在 1 GiB 或持续快速增长时警告，2.5 GiB 时升级警告；达到 3 GiB 或剩余空间低于 5 GiB 时只停止 FrameGauge 录制。监视器会持续到所选游戏进程退出。CrossOver 仍拥有其日志；收到提示时请正常退出游戏。

内置命令行探针可用 `swift run --package-path Packages/FrameGaugeCore FrameGaugeProbe record-full` 采集自身进程样本。它还支持 `record-hud APP.app SECONDS`（测试 App）和 `record-crossover-hud PID LOG.cxlog SECONDS`（已运行的游戏）。使用 `FrameGaugeProbe export Samples/NikkiSessionFinal/recording.sqlite` 可从已保存会话重新生成 CSV/JSON。

## 可选管理员指标

在启用可选管理员模式前，先将 App 从 DMG 复制到 `/Applications`。配置页有明确的按钮用于注册 `SMAppService` 守护进程，需要系统批准。只有批准后，守护进程才可在录制期间运行固定的 `powermetrics` CPU/GPU 功耗采样器。若批准被拒绝或采样器失败，普通录制仍会继续。App 不会请求更改 SIP，也不会修改游戏文件。

## 当前限制

- `metalperftrace listen` 提供约每秒一次的分图层上屏间隔摘要。其 FPS 是**窗口统计**，永远不会参与 1% Low。HUD 逐帧日志来自 FrameGauge 的受控原生 App stderr 中继，或来自明确选择且游戏 PID 匹配的外部 CrossOver 日志。统一日志会脱敏帧对。
- HUD 记录有有序帧号和间隔/GPU 时长，但只有**日志批次时间戳**。必须单独确认单一 Metal 图层。至少两个连续 HUD 批次且达到 60 帧的连续帧号构成可信分段；批次交界允许最多 5 帧的向前序号空隙，同批次内仍要求严格连续。序号回退/重置、较大缺口、乱序记录、日志文件切换、文件偏移不递增或图层变化都会切断可信分段。重复帧号的两份记录都不具备资格。仪表盘、历史、CLI 和 JSON 报告五种证据等级之一：完整帧、可信分段、窗口 FPS、仅硬件或无关联。窗口 FPS 永远不会变成 Low FPS 或帧时间百分位。原始帧与生成帧的身份仍然未知。HUD 的场景区间无法可靠分配给手动边界，因此报告为不可用。
- 开发 Mac 上读取了 SMC CPU/GPU 温度传感器和两个风扇转速传感器。CPU/GPU 频率和传感器功耗未经验证，保持不可用。可选守护进程提供的 CPU/GPU 功耗仍需真实系统授权测试。整机功耗、电源适配器输入和内部游戏渲染分辨率仍不可用。
- CrossOver 进程身份与游戏身份分离：`ProcessIdentity` 保留采集所需的 PID/启动时间；`GameIdentity` 从 `KERN_PROCARGS2`、`WINEPREFIX` 和非临时可执行文件路径推导稳定的 `wine:<bottle>:<exe>` 键。实际渲染进程 PID、HUD 日志标记和具名 Metal 图层仍必须针对每个游戏验证；选择 CrossOver 父进程并不能建立逐帧来源。CrossOver 拥有其 `.cxlog`，只要日志选项仍启用，文件就可能增长。
- 首个版本支持本地开发签名。尚未公证，也未在较旧 macOS 版本上测试。

v0.3.3 的证据见 `Docs/PHASE3_3_REPORT.md`，v0.3.2 见 `Docs/PHASE3_2_REPORT.md`，上一阶段见 `Docs/PHASE3_1_REPORT.md`。更早的报告保留为历史测试记录。

v0.3.3 增加了会话封存（`SESSION_FINALIZATION.md`）、逐帧 HUD 来源与审计 CLI（`HUD_METADATA_VALIDATION.md`）、与进程身份分离的稳定游戏身份（`GAME_IDENTITY.md`），以及真实游戏开销复测（`REAL_GAME_OVERHEAD.md`）。已完成的会话会拒绝迟到的样本、帧和批次；录制后的磁盘监测写入 `log_monitor` 诊断，而不是写入已完成的会话。
