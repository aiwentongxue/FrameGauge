# 会话封存与写入边界（v0.3.3）

## 问题

v0.3.2 的 `FrameGaugeProbe record-crossover-hud` 在 `coordinator.stop()` 之后继续运行 CrossOver 日志监测循环，回调直接 `store.append(health.samples(sessionID: ...))`。十分钟旧样本因此有 12 条样本晚于 `endedAt`，最晚约 14.4 秒。`AppModel.confirmCrossOverHUDAttach` 的 `onReading` 同样无条件写入，并以 250 ms 睡眠假定回调先于停止完成。

## 生命周期

```
preparing → recording → stopping → completed / failed
```

- `TelemetryStore.openSessions` 保存仍可写入的会话；`closedSessions` 保存已封存的会话。
- `saveSession` 对 `preparing / recording / stopping` 写入 open 集合；对 `completed / failed / idle` 转入 closed 集合。
- 已封存的会话不能被 `saveSession` 用旧状态重新打开：此时抛 `StoreError.sessionFinalized`。
- `append`、`appendFrames`、`appendHUDBatches`、`appendHUDLogSources`、`addMarker`、`saveScene`、`finalizeSession` 进入存储层前都执行 `requireOpen`。
- 打开数据库时会扫描 `sessions.state`，把历史终态会话装入 `closedSessions`，旧库不会因进程重启而重新变为可写。

## 停止顺序

`RecordingCoordinator.stop()`：

1. 状态置 `.stopping`，取消后台任务、停止 Metal 与网络采集器；
2. `drainPending()` 循环等待三队列（样本、帧、批次、日志来源）为空，并等待正在进行的 flush 完成；
3. 对完整 `recentFrames` 做一次全量分析；
4. `store.finalizeSession(session, analysis:)` 在同一个 `BEGIN IMMEDIATE` 事务中写 `frame_analysis` 与 `sessions` 终态；
5. 成功移出 open 集合；失败则置 `.failed` 并保存。

`finalizeSession` 自身也调用 `requireOpen`，外部已经封存的会话不会被覆盖。

`FrameIngestQueue` 是帧入队的唯一入口：`post` 同步入队，单消费者按 FIFO `await` handler；停止时 `close()` + `drain()` 构成确定性截断点，之后入队的项计入 `droppedAfterClose`，不再触达协调器。真实三分钟运行中 `delivered=181`、`dropped=0`。

## 录制结束后的日志监测

保留：游戏仍在运行时继续只读监测 `.cxlog` 大小、分配空间、增长速度、卷余量和风险等级。

改变：`RecordingCoordinator.ingestExternalLogHealth` 按会话状态分流：

- 录制中：作为会话的磁盘指标样本写入 `samples`；
- 已封存：写入独立诊断表 `log_monitor(id, monitor_run, session_id, timestamp, payload)`，不改动会话。

CLI 与 App 都走这一入口，不再直接调用 `store.append`。`lateWriteAttempts` 统计终态拒绝次数，界面显示“已拒绝 N 次晚到写入”。

## 真实运行证据

三分钟《原神》会话 `39D1E9C8-7FAF-4D95-B43B-D8DBEAA2EE08`：

- 录制结束时：`samples=16394`、`frames=10852`、`hud_batches=181`、`state=completed`；
- 游戏退出后再次读取：三个计数不变，`endedAt=1794675881799.5059 ms` 不变；
- 停止后监测记录写入 `log_monitor`，录制期间为 0 行，退出后累计 22 行；
- Probe 结束行打印 `late writes: 0`；
- `PRAGMA integrity_check=ok`，`foreign_key_check=0`。

## 测试

`SessionIntegrityTests`（9 项）：

1. 已完成会话拒绝样本、帧、批次写入；
2. 日志监测继续但会话样本不增长，诊断记录独立增长；
3. 停止时冲刷待写样本、HUD 批次与帧；
4. 重复停止幂等，晚到 HUD 计数不落库；
5. 停止与监测回调并发，事后样本数稳定；
6. 连续三场录制各自计数独立；
7. 外部先封存时最终化失败，会话置 `.failed`；
8. 重新打开数据库后会话内容一致；
9. 入队队列顺序与关闭后丢弃统计。

另有 v0.3.2 的 31 项测试全部保留通过。合计 61 项核心测试。
