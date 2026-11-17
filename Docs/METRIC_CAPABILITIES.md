# Metric capability matrix · v0.4.0 update (2026-11-17)

v0.4.0 在 v0.3.3 指标定义上增加“统计范围/来源/样本量”三元约束：同一指标只有在单位、来源和 Scope 一致时才可比较；窗口 FPS 不生成 1% Low/0.1% Low/Frame Time 百分位；缺失值保持不可用。下面保留 v0.3.3 真实样本快照。

v0.3.3 真实《原神》三分钟（CrossOver 25.1.1 / `yuanshen` / D3DMetal）复测：10,852 原始帧、181 个 HUD 批次、10,373 合格帧（95.59%）、5 个可信分段；逐帧文件位置 10,852/10,852 自带（`offset_source=frame`），批次关联 100%，无轮转/截断/畸形/偏移漂移。最大分段 3,538 帧，59.99 FPS、1% Low 59.99、P99 16.67 ms。会话封存后样本、帧、批次与统计不再变化；停止后的日志监测只写 `log_monitor` 诊断表。

旧 v0.3.2 十分钟样本：35,961 帧全部可由批次位置追溯（`offset_source=batch`），21 分段、34,579 合格帧，完整性与 CSV 行数一致。逐帧缺失来自旧版未持久化逐帧位置，不是读取失败。

游戏身份：Wine key 为 `wine:<bottle>:<windows exe>`，真实《原神》为 `wine:yuanshen:a:\genshin impact game\yuanshen.exe`；旧会话无身份字段时显示旧进程名，不自动改写。

采集开销（真实三分钟，`ps` 1 Hz，140 个有效样本）：FrameGauge Probe CPU 平均 4.14%、P95 14.10%、峰值 22.40%；RSS 平均 53.3 MiB、峰值 68.3 MiB；日志读取 1.67 MB/s。以上为观测值，未构造可重复场景，不作为确定性能损失。

## v0.3.2 实测快照
v0.3.2 的 CrossOver《原神》实测：HUD 逐帧来源能关联真实渲染进程 PID 8120 和命名 `WineMetalView` 图层。20 秒短录有 590 个合格帧；三分钟录制的 178 个 HUD 批次均从帧号 0 开始，降为仅窗口 FPS；连续十分钟录制有 35,961 个原始帧，34,579 个落在 21 个可信分段，覆盖率 96.16%。最长分段 3,538 帧，59.988 FPS、1% Low 59.986 FPS、P99 16.67 ms。十分钟会话没有跨边界的全程 Low。Metal HUD 仍无法证明原始帧和生成帧身份，也没有逐帧绝对墙钟时间；手动场景边界的逐帧归属仍不可用。日志文件大小、实际占用、增长速度和卷剩余空间来自只读文件系统元数据；3 GiB 停录阈值经单元测试，真实游戏未触发。

## v0.3.1 实测快照

下表为本机 macOS 27.3 / M2 Max 的第三阶段实测；下方旧表保留第二阶段快照。

| 指标 | 来源与边界 | v0.3.1 实测状态 |
| --- | --- | --- |
| 游戏进程 CPU、物理内存 | `libproc proc_pid_rusage`，精确 PID/启动时间 | CrossOver `YuanShen.exe` 三分钟基线 348/349 个有效样本；其他 Wine 进程不计入 |
| 系统 GPU 利用率/显存 | `IOAccelerator`，整机 GPU | CrossOver 基线 85 个有效利用率样本；不能称为游戏独占 GPU |
| CPU/GPU 温度、风扇 | 本机 AppleSMC 传感器，系统硬件 | CrossOver 基线有有效读数，保留传感器 ID；跨机型可用性未测试 |
| CPU/GPU 功耗与频率 | 管理员 `powermetrics` 或本机传感器 | 本次游戏测试未主动启用管理员采集；没有可验证的游戏 GPU 功耗值 |
| Metal 窗口 FPS、平均窗口间隔 | `metalperftrace listen --pid`，约 1 秒窗口、所选 Metal 图层 | CrossOver 基线 157 个明确命名 `WineMetalView` 窗口；不参与 Low FPS 或逐帧百分位 |
| HUD Present Interval / GPU Time | 原生 App 的 stderr Relay，或只读 CrossOver `.cxlog` 中精确 PID 的 HUD 行 | 可控程序对照 `presentedTime`；CrossOver《原神》短录 1,199 条，900 条在单一明确命名图层后可统计；三分钟样本的后段帧号反复重置，原始值保留 |
| 平均逐帧 FPS、1%/0.1% Low、P50/P95/P99 | 已验证 PID、图层、来源、帧号连续性及有效帧的 HUD 间隔 | CrossOver 20 秒短录可算，尾部少于 10 帧标低样本量；三分钟会话因帧号异常整段不可用 |
| 原始帧/生成帧区分 | 需要能证明身份的逐帧来源 | 当前 HUD 日志不提供；均标 `presented`，不推断生成帧比例 |
| 场景分段逐帧统计 | 需要每帧绝对时间戳 | HUD 只有日志批次时间，手动场景边界无法可靠归属帧；不可用 |

## 第二阶段历史快照

此文档保留第二阶段测试快照。2026-11-14 Stats 指标补充后的状态见 [STATS_UPDATE_2026-11-14.md](STATS_UPDATE_2026-11-14.md)。

Machine: Mac14,6 / M2 Max / macOS 27.3 (26C5035r). “Verified” means an actual reading on this machine. `~` indicates a measured or derived estimate. Intervals are initial settings; monitor overhead is low for Mach/libproc, medium for Metal trace, and unmeasured for privileged power.

| Metric / unit | Candidate source and scope | Actual status here | Permission | Interval / confidence and boundary | Phase 2 |
|---|---|---|---|---|---|
| System CPU / % | Mach processor ticks, system | Verified | User | 0.5 s; per-core busy ticks / all ticks; low cost | Enabled |
| Game CPU / % | `proc_pid_rusage`, selected PID | Verified | Same-user process | 0.5 s; Mach-time conversion; may exceed 100%; low cost | Enabled |
| CPU core busy / % | Mach processor ticks, system core | Verified, 12 cores | User | 0.5 s; **not game per-core**; low cost | Enabled |
| Game CPU per-core / % | Thread-to-core accounting | Unsupported | — | No reliable game-core attribution | No |
| CPU estimated power / W | `powermetrics processor.cpu_power`, SoC CPU | Needs administrator test | Root | 2 s; estimated mW; privilege and overhead pending | Optional conditional |
| CPU frequency / MHz | `powermetrics` cluster frequency | Experimental | Root | Cluster aggregation and units need output validation | No |
| P/E-core frequency / MHz | `powermetrics` cluster fields | Experimental | Root | Must preserve P/E cluster identity | No |
| CPU temperature / °C | SMC or supported sensor API | Unsupported | Varies | No maintainable validated source | No |
| System thermal pressure / level | `ProcessInfo.thermalState`, system | Verified: nominal | User | 2 s; state, not °C; low cost | Enabled |
| GPU total usage / % | `powermetrics gpu_power` activity | Needs administrator test | Root | 2 s; system total, source schema unverified | No |
| Game GPU activity | `metalperftrace` layer statistics | Partial: layer stats observed | User | ~1 s; process/layer, not GPU utilization | Metadata only |
| GPU estimated power / W | `powermetrics processor.gpu_power`, SoC GPU | Needs administrator test | Root | 2 s; estimated mW; privilege/overhead pending | Optional conditional |
| GPU frequency / MHz | `powermetrics` GPU sampler | Experimental | Root | Current vs requested frequency must be distinguished | No |
| GPU temperature / °C | SMC or supported sensor API | Unsupported | Varies | No validated source | No |
| On-glass window FPS / fps | `metalperftrace listen`, selected PID/layer | Verified on native 无限暖暖 process | User; macOS 27 | ~1 s; 1000/mean on-glass interval; medium cost | Enabled when tool exists |
| Full-session 1% Low / fps | Individual frame intervals | Unsupported | — | Aggregate windows cannot yield true 1% Low | No |
| Full-session 0.1% Low / fps | Individual frame intervals | Unsupported | — | Same limitation | No |
| Pre-interpolation original FPS / fps | Game/MetalFX frame classification | Unsupported | Game cooperation | No validated frame identity | No |
| FPS time curve / fps | `metalperftrace` window samples | Verified process data | User; macOS 27 | ~1 s windows; not frame-level | Raw samples; chart later |
| Individual display frame time / ms | Metal HUD per-frame logs or trace | Unverified | Game-side opt-in | Current trace exports window summaries only | No |
| Mean display interval window / ms | `Frame-On-Glass Interval Stats` | Verified | User; macOS 27 | ~1 s; mean of observed intervals | Enabled |
| GPU frame time / ms | Metal trace `On-GPU Walltime Stats` | Partial window aggregate | User; macOS 27 | Per-frame GPU timing unavailable | No |
| Frame time P95/P99 / ms | Individual frame intervals | Unsupported | — | Cannot compute from window mean | No |
| CPU/GPU power sum / W | Two subsystem estimates | Unsupported as whole-machine power | Root | Boundaries do not establish whole-machine consumption | No |
| SoC power / W | `powermetrics` combined estimate | Needs administrator test | Root | Estimated SoC subsystem boundary | No |
| Internal whole-system power / W | Battery/adapter measurement | Unsupported | — | No validated comparable source | No |
| Adapter actual input / W | Power adapter telemetry | Unsupported | — | Adapter rated watts are not measured input | No |
| Input minus internal load / W | Compatible measured boundaries | Unsupported | — | Inputs unavailable/incompatible | No |
| Battery terminal power / W | IOKit voltage × signed current | Partial: 0 mA on AC at 100% | User | 2 s; only emitted on nonzero current | Conditional |
| Battery percent / % | IOKit AppleSmartBattery | Verified: 100% | User | 2 s; low cost | Enabled |
| System memory used / B, % | Mach active+wired+compressed / physical | Verified, derived estimate | User | 0.5 s; Apple unified memory, low cost | Enabled |
| Physical memory / B | `sysctl hw.memsize` | Verified: 32 GiB | User | Session/static | Enabled |
| Game physical footprint / B | `proc_pid_rusage`, selected PID | Verified | Same-user process | 0.5 s; footprint, not RSS | Enabled |
| Swap used / B | `sysctl vm.swapusage` | Verified: 0 B | User | 0.5 s; zero is a real value | Enabled |
| Game name, version, environment | Bundle metadata/path heuristic/manual PID | Partial: 无限暖暖 2.11.1 native | User | Session/static; Wine heuristic not runtime-verified | Enabled |
| OS, chip, memory | `ProcessInfo`, `sysctl` | Verified | User | Session/static | Enabled |
| Desktop display pixels/refresh | CoreGraphics display mode | Partial: 5120×2880; refresh pending run output | User | Desktop only, not game render resolution | Enabled |
| Game output/internal resolution | Game telemetry or manual label | Manual only | User | Source marked manual; never copied from desktop | Enabled manual |
| Upscaler/framegen/quality/scene | Game telemetry or manual label | Manual only | User | Source marked manual | Enabled manual |

Evidence: `Samples/idle.ndjson`, `Samples/high-cpu-corrected.ndjson`, `Samples/high-cpu-top.txt`, `Samples/high-cpu-top-compare.ndjson`, `Samples/nikki-live-json-stream.txt`, `Samples/MetalTraces`, and `Samples/NikkiSessionFinal`. Actual gameplay was not observable through the computer UI bridge, so the game process trace is labeled as process activity rather than confirmed gameplay.
