# HUD stderr 日志生命周期（v0.3.1）

## 受控启动的日志所有权

FrameGauge 受控启动原生 App 时，把目标的 stderr 接到 `FrameGaugeHUDRelay` 的 stdin。Relay 是独立进程，录制停止或 FrameGauge 退出后仍保持读端打开，持续排空目标输出；它不结束目标 App。只有录制进行中才把内容写入私有临时文件。文件用 `O_APPEND` 打开，默认上限 8 MiB；到上限时先 `ftruncate(0)`，再从文件开头继续追加，并更新代际标记。读取器看到代际变化会丢弃不完整批次并记录问题。这样不会因普通文件偏移保留而形成稀疏文件。

录制停止时，FrameGauge 读取最后一批后移除 `.active` 标记。Relay 在下一次轮询内关闭并删除日志及代际文件，继续把 stderr 排入空处。FrameGauge 意外退出时，Relay 检测父 PID 变化并执行同样的清理。最后一个写入者退出后，Relay 收到 EOF 并自行退出。下次启动会清理没有活动标记且修改时间超过 60 秒的旧日志；不会删除仍标记活动的文件。

## 已运行 CrossOver 游戏

CrossOver 的“创建日志文件”由 CrossOver 自己管理。FrameGauge 的“附加 HUD 日志…”只读打开所选 `.cxlog`，从当前文件末尾读取新行，要求每行标记的 PID 与所选游戏进程 PID 一致，并在轮询时复核进程启动时间。FrameGauge 不截断、不删除 CrossOver 日志。CrossOver 的 Wine 调试频道也写入同一文件，因此日志大小取决于 CrossOver；测试结束后应在 CrossOver 中正常结束带日志的运行命令。原始 CrossOver 日志不进入交付样本，交付的 SQLite/CSV/JSON 只包含解析后的指标和 HUD 帧。

## 实测

`Scripts/test-hud-relay.py` 使用每 20 ms 写入约 50 KiB 混合 stderr 的无害程序。先运行 30 秒再停止录制并让写入者继续运行 300 秒：停止后日志文件大小和实际分配块均为 0，写入者与 Relay 均保持运行，写入者退出后 Relay 正常退出。测试中把上限调为 64 KiB，以频繁触发截断；活动时最后观测到文件 50,025 B、分配 53,248 B，未出现稀疏文件。

之后连续运行三轮短测试，最后一轮以 `SIGKILL` 结束写入者。每轮停止后文件大小和分配块均为 0，写入者在停止录制后仍能写入，Relay 在写入者退出后返回 0。另测 FrameGauge 父进程退出：目标写入者继续存活，Relay 移除活动标记和日志，实际分配块为 0。三轮及父进程测试输出保存在 `outputs/Phase3_1-2026-11-14/hud-relay-cycles.log`。

可控 Metal 测试程序用新 Relay 取得 534 条 HUD 帧，其中 526 对与 `MTLDrawable.presentedTime` 匹配；匹配对的绝对误差中位数为 0.00325 ms。测试数据在 `Samples/Phase3_1Fixture/`。这验证了 Relay 在正常采样速度下没有破坏逐帧内容；极端高于 Relay 排空能力的写入速率仍可能使系统管道反压。

## v0.3.3 · 代际、统计与队列

- `HUDLogFollower` 维护 `generation`，轮转或截断时 +1；批次与来源记录同一代际，分析不跨代际合并。
- 读取统计：`bytesRead`、`batchesEmitted`、`batchesWithFileLocation`、`malformedLines`、`offsetDriftBytes`、`rotations`、`truncations`、`backlogBytes`。真实三分钟运行：301,226,468 字节、181 批次、0 畸形、0 漂移、0 轮转、0 截断、0 积压。
- 半行保留到下次轮询，不提前解析；单次读满 1 MiB 时记录未读积压。
- 帧入队改为 `FrameIngestQueue`：`post` 同步入队，单消费者 FIFO；停止时先 `close()` 再 `drain()`，之后的批次计入 `droppedAfterClose`。
- 受控启动在 `recording` 建立前用 `HUDBatchGate` 缓存批次，attach 后按序同步放行。
- 录制结束后继续只读监测文件大小、增长与卷余量，但写入 `log_monitor` 诊断表，不再写会话。
