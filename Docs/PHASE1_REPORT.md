# Phase 1 · feasibility and real collection report

Date: 2026-11-13 (Asia/Shanghai). Test machine: MacBook Pro Mac14,6, M2 Max (8 performance + 4 efficiency CPU cores, 38 GPU cores), 32 GiB unified memory, arm64, macOS 27.3 (26C5035r), SIP enabled. Toolchain: Xcode 27.2, macOS 27.2 SDK, Swift 6.4.2. User is in the admin group but `powermetrics` refused unprivileged execution: `powermetrics must be invoked as the superuser`; `sudo -n` reported a password is required.

## Observed sources

- A standalone `FrameGaugeProbe` produced real idle samples from Mach `host_processor_info`, `host_statistics64`, `libproc proc_pid_rusage`, `sysctl`, IOKit battery registry and `ProcessInfo.thermalState`. `Samples/idle.ndjson` contains the raw rows. On AC at 100%, the battery current was 0 mA and battery power remained unavailable.
- A controlled busy process initially exposed a CPU time-unit mistake: raw `ri_user_time`/`ri_system_time` were being compared to nanoseconds. After conversion with `mach_timebase_info`, four valid process CPU windows averaged **99.864%** (range 99.641–100.147%) in `Samples/high-cpu-corrected.ndjson`. The pre-fix trace is retained only as regression evidence.
- A later parallel check against macOS `top` used the same `yes` PID. `top` reported 79.4% in its second display interval; four `FrameGaugeProbe` half-second windows reported 99.75–99.80% (`Samples/high-cpu-top.txt` and `Samples/high-cpu-top-compare.ndjson`). Both identify a sustained busy process. Their values are not treated as identical because the sampling windows and startup timing differ.
- The native macOS 无限暖暖 process (`X6Game-Mac-Shipping`, bundle `com.papegames.infinitynikki`, installed version 2.11.1) yielded `metalperftrace listen --json --pid` on-glass interval windows. Raw live output is in `Samples/nikki-live-json-stream.txt`; the always-on `.atrc` capture and JSON overview are in `Samples/MetalTraces` and `Samples/nikki-trace-overview.json`. FPS values came from positive on-glass interval count and mean—not a screen-capture cadence.
- `metalperftrace overview --json-include-timeline` exposed aggregate window entries. Individual frame intervals, interpolation identity and a valid full-session 1% Low were not established. Metal HUD per-frame logging remains an evaluated but unintegrated game-side opt-in route.
- CPU/GPU estimated power and frequency could not be tested without administrator authorization. IOKit adapter `Watts` is rated capability and was not interpreted as measured input. No maintainable temperature or whole-system input source was verified.

## Validation and limits

The probe was run at idle, against a busy CPU process, and against the live native game process. Values remained finite and the selected PID was checked against its process start time. A separate target-exit run completed automatically with reason `Target process exited` after roughly three seconds. The core test suite covers missing-value statistics, true frame-interval 1% Low math, session recovery/export and the Metal window parser.

The user interface bridge did not expose the game's screen during this run. The game process and Metal layer were active, but login state and interactive gameplay were not established. GPU load was present in the Metal trace but was not compared with a second GPU monitoring tool. Battery discharge and privileged power remain untested conditions. See the full per-metric status in `METRIC_CAPABILITIES.md`.
