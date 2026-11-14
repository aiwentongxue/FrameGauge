# HUD 批次与逐帧元数据验证（v0.3.3）

## 数据链路

```
.cxlog → HUDLogFollower → HUDFrameBatch(+HUDLogProvenance) → HUDBatchEvidence
       → FrameSample(batchID, logFileNumber, logFileOffset) → SQLite → CSV/JSON
```

## 新增字段与表

`HUDLogProvenance`：`logPath`、`fileNumber`（inode）、`generation`（轮转/截断代际）、`byteOffset`、`byteLength`、`threadTag`、`batchOrdinal`、`receivedAt`。`HUDFrameBatch` 保留 `threadTag/fileOffset/fileNumber/ordinal/logPath/generation` 兼容访问器。

`HUDBatchEvidence` 升到 version 2，增加可选 `logPath`、`generation`、`byteLength`，并提供 `hasFileLocation`。

新表 `hud_log_sources(id, session_id, file_number, generation, timestamp, payload)`：每个 `(inode, generation)` 只写一行，记录首次偏移与批次序号。轮转与截断会增加 generation，不会把两个文件拼成一个连续区间。

`FrameSample` 增加 `logFileNumber`、`logFileOffset` 与 `batchID`。逐帧自带文件位置时导出 `offset_source=frame`；仅批次有位置时写 `offset_source=batch`；两者都没有时写 `none`，绝不补默认值。

## 审计

`HUDMetadataAuditor.audit(session:frames:batches:sources:issues:csvFrameCount:)` 输出：

- 总帧数、可追溯帧数、不可追溯帧数；
- 批次数、可追溯批次数、批次关联成功率；
- 文件数、轮转次数、截断次数；
- 缺失原因分桶（批次 ID 缺失、批次未找到、PID/启动时间不匹配、来源不一致、帧序号越界、来源无文件位置等）；
- `offset_source` 分桶；
- 序号越界、PID 不一致、来源不一致、偏移顺序违规；
- CSV 帧数（与数据库帧数对照）。

CLI：

```
FrameGaugeProbe audit-metadata RECORDING.sqlite [SESSION_UUID] [FRAMES.csv]
FrameGaugeProbe integrity RECORDING.sqlite
```

第一条同时写出 `metadata-audit.json`；第二条执行 `PRAGMA integrity_check`、`PRAGMA foreign_key_check`，并打印每会话 samples/frames/batches/segments/eligible。

## 真实旧样本（v0.3.2 十分钟）

- 35,961 帧、600 批次、21 分段、34,579 合格帧、54,514 样本；
- `integrity_check=ok`、外键违规 0；
- 35,961/35,961 帧可追溯，`offset_source=batch` 35,961；
- `files=1`（由批次 inode 推得）、越界 0、PID 不一致 0、来源不一致 0、偏移顺序违规 0；
- CSV 行数 35,961 与数据库一致。

结论：旧样本的空值来自 v0.3.2 **只持久化批次级文件位置，逐帧字段未写入**，读取器本身有 inode 与偏移；不是日志轮转或解析失败。旧数据保持 `batch` 来源，不伪造 `frame`。

## 真实新样本（v0.3.3 三分钟）

会话 `39D1E9C8-7FAF-4D95-B43B-D8DBEAA2EE08`：

- 10,852 帧、181 批次；
- 10,852/10,852 可追溯，`offset_source=frame` 10,852；
- `files=1`、轮转 0、截断 0、越界 0、PID 不一致 0、来源不一致 0、偏移顺序违规 0；
- `csv_frames=10852`；
- 读取器统计：`bytes=301226468 batches=181 with_file=181 malformed=0 offset_drift=0 rotations=0 truncations=0 backlog=0`；
- `queue: delivered=181 dropped=0`。

逐帧自带偏移后，即使批次行丢失，仍能定位原始字节；批次行则提供线程标记、序号与代际。

## 统计分层

`FrameAnalysisResult`（version 2）划分：完整可信逐帧、可信分段逐帧、仅窗口 FPS、仅硬件监测、无法关联游戏。真实三分钟会话为 `trustedSegments`：10,373/10,852 合格（95.59%），5 个分段，排除重复/冲突序号 14 帧、图层未验证或变化 239 帧、不足两个连续批次或 60 帧 226 帧，边界 4 处。最大分段 3,538 帧，平均 59.99 FPS，1% Low 59.99，P99 16.67 ms。

序号缺口、乱序、重复/冲突、重置都会切断分段；不跨轮转合并。

## 测试

`HUDMetadataTests`（8 项）：完整关联、批次位置回退、stderr Relay 无位置、轮转+截断+偏移回退、PID/来源/序号三类不一致、旧数据缺失不伪造、逐 (inode, generation) 来源表、JSON 审计保留 CSV 计数。

`ReaderStatisticsTests`（5 项）：字节/批次/畸形行计数、半行不提前解析、截断代际与告警、轮转只计一次且偏移归零、一万帧审计精确。
