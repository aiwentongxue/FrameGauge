# Data sources and measurement boundaries

Development Mac: **Mac14,6**, Apple M2 Max (12 CPU cores, 38 GPU cores), 32 GB, macOS 27.3 build 26C5035r, Xcode 27.2, Swift 6.4.2.

## CPU and memory

- `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` supplies per-processor user/system/nice/idle ticks. FrameGauge differences consecutive snapshots, divides busy by all ticks, and computes system total from the same deltas. The first reading is intentionally absent because a window needs two snapshots.
- `proc_pid_rusage(RUSAGE_INFO_V4)` supplies target CPU time and physical footprint. Its CPU time is in Mach absolute-time units on this Mac; FrameGauge converts with `mach_timebase_info` before dividing by elapsed monotonic nanoseconds. A one-core busy process measured 99.6–100.1% after correction. Process CPU can exceed 100% for multithreaded apps.
- The target's PID and `proc_bsdinfo` start time are checked together on every sample. A reused PID cannot silently become the same recording target.
- `host_statistics64(HOST_VM_INFO64)` and `hw.memsize` supply system memory components. “Used” is explicitly an estimate of active + wired + compressed pages; it is not presented as a byte-for-byte Activity Monitor equivalent. `vm.swapusage` can legitimately return zero.

## Metal FPS

On this macOS 27.3 build, `metalperftrace listen --json --pid <PID> --interval 1` produced per-layer `Frame-On-Glass Interval Stats` for 无限暖暖. FrameGauge requires a positive interval count and mean, then stores `1000 / mean interval ms` as a **window mean displayed FPS** plus the mean interval as a separate window metric. The raw PID, layer, source key and observed window duration are retained. Multiple layers choose the one with most on-glass intervals. Session mean FPS weights observed windows by their duration; gaps with no layer data are not silently filled.

`metalperftrace overview --json --json-include-timeline` produced a timeline of aggregate windows, not verified individual frame intervals. FrameGauge therefore leaves true frame time, 1% Low and frame-time percentiles unavailable. Metal HUD documentation describes per-frame logging when enabled for the target app; this version does not alter game launch settings or files to enable it. See [Apple's Metal HUD documentation](https://developer.apple.com/documentation/xcode/monitoring-your-metal-apps-graphics-performance).

## Power, battery, and thermal

- `ProcessInfo.thermalState` reports system thermal pressure (nominal/fair/serious/critical), not a temperature in °C.
- IOKit `AppleSmartBattery` supplies percent, voltage and current. Signed battery terminal power is only emitted when current is nonzero. During this test the Mac was on AC at 100%, with 0 mA; battery power was correctly unavailable. Adapter `Watts` in IOKit is a capability/tier, not actual input power and is never used as a reading.
- `powermetrics` requires root on this machine. The optional signed daemon parses only top-level `processor.cpu_power` and `processor.gpu_power` (mW to W) from its plist output. The daemon's actual authorized output has not yet been verified, so its power metric support remains conditional. CPU + GPU power is never labeled whole-machine power.
- Read-only AppleSMC keys `Tp*` and `Tg*` supply individually named CPU/GPU temperature sensors on the development M2 Max. `FNum`, `F0Ac` and `F1Ac` supply fan count and RPM. A zero fan RPM is retained as an actual sensor value. IOHID temperature enumeration yielded no named reading here. These are private interfaces and are only marked supported where a real sample was obtained.
- The attempted IOReport CPU performance-state subscription did not yield usable frequency readings on this Mac. The IOAccelerator GPU clock field was absent. AppleSMC candidate CPU/GPU power keys did not pass unit, counter-delta and load-response validation, so no sensor power is emitted as a number. Actual adapter input and whole-system internal consumption remain unavailable.

## GPU, disk, network and memory pressure

- `IOAccelerator.PerformanceStatistics` supplies **system GPU** utilization, renderer, tiler and driver-allocated system memory. The memory value is not game VRAM. GPU devices are identified by IORegistry entry ID.
- `host_statistics64` swap page counters yield swap-in/out bytes per second after differencing two samples. `kern.memorystatus_vm_pressure_level` supplies system memory pressure level. A reset or first sample is unavailable, while a genuine unchanged counter gives zero.
- `proc_pid_rusage` disk byte counters are scoped to the target PID and its start time. `IOBlockStorageDriver.Statistics` supplies per-driver read/write counters. Drivers can overlap logically and are never summed into a system total.
- `getifaddrs` supplies per-interface network byte counters. Optional `nettop -P -L 1` supplies target-process cumulative bytes when a matching PID row exists; target start time is checked before and after collection. A missing process row is unavailable. Process network collection is off by default.
- Counter rates retain their actual monotonic sample window and detect resets instead of interpreting them as enormous rates. Statistics group by metric, source and scope, keeping different cores, drivers, interfaces and sensors separate.

## Data quality

Every sample stores metric, value or nil, unit, wall clock and monotonic time, sample window, source, scope, estimation flag, validity and reason. Different collectors retain their own timing. “Not seen” is never encoded as `0`.

## v0.3.3 additions

- HUD frames now carry their own `log_file_number`, `log_file_offset` and `batch_id`, sourced from the reader's byte position. Frame CSV adds `log_path`, `batch_generation`, `offset_source` (`frame` / `batch` / `none`).
- `hud_log_sources` stores one row per `(inode, generation)` with first offset and ordinal; rotations and truncations increment generation.
- `log_monitor` stores post-recording CrossOver log health keyed by `monitor_run`; it is diagnostic data, not part of a completed session.
- Game identity columns (`session_game_key`, `session_game_name`) are appended to metric and frame CSV. Windows executable, Bottle, CrossOver version and graphics backend come from `KERN_PROCARGS2`, `WINEPREFIX`, the CrossOver app bundle and `CX_GRAPHICS_BACKEND`/`lsof`; missing values stay empty.
- `GameIdentity.key` is `wine:<bottle>:<windows exe path>` or `mac:<bundle id|path>`; it excludes PID, start time and bottle absolute path.


## v0.4.0 分析读取边界

- 历史分析通过 `AnalyticsQueryService` 只读打开 `telemetry.sqlite`；有 WAL 但缺少 `-shm` 时使用 READWRITE + `PRAGMA query_only=ON` 建 sidecar，随后所有查询只读，禁止写用户历史。
- 逐帧 FPS/Frame Time 只来自同一批合格 `Present Interval`；窗口 FPS 来自 `metalperftrace` 聚合并单独标记，永不参与 1% Low 或帧时间百分位。
- 图表硬件序列保留真实 `unit`、`source`、`scope`，按三元组分组；报告只选一条可信 CPU/GPU/内存来源并在标题写明“游戏进程/系统”。
- 统计范围标签固定写入报告 header；`trustedSegments` 默认取最长分段，不冒充完整会话。
