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
- Hardware temperature, actual adapter input, and whole-system internal consumption have no validated public source in this phase.

## Data quality

Every sample stores metric, value or nil, unit, wall clock and monotonic time, sample window, source, scope, estimation flag, validity and reason. Different collectors retain their own timing. “Not seen” is never encoded as `0`.
