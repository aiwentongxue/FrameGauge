# Metric capability matrix · 2026-11-13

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
