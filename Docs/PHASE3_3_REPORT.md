# FrameGauge v0.3.3 阶段报告：数据完整性与稳定性修复

日期：2026-11-15。版本：0.3.3 (37)。首次打包为 33；33 在开启管理员采集时点击开始录制会因 XPC 错误回调的 MainActor 断言闪退，34 修复该问题并补充了实际开始/停止录制验证；35 修复进程重选、身份卡外框和 CrossOver HUD 日志未自动附加三个回归问题；36 补充“日志已删除但仍被进程写入”的识别与诊断；37 修复低帧率 HUD 批次被错误切断导致 0 有效帧的问题，并让旧会话按新规则重分析。分支：`fix/v0.3.3-data-integrity`，基线提交 `9838505`（GitHub 历史清理后），标签 `backup/v0.3.2-pre-0.3.3`。

## 摘要

v0.3.3 修复了“录制结束后仍写入已完成会话”、补齐了 HUD 逐帧/批次文件元数据、把游戏身份从运行进程身份中分离，并在真实 CrossOver《原神》三分钟运行中完成封存、审计、导出与开销复测。核心测试 61/61、签名 UI 测试 1/1 通过；三分钟会话 `39D1E9C8-…` 的 10,852 帧全部可追溯，封存后计数与统计保持不变。本轮不进入第四阶段，不做 Swift Charts，未修改游戏、Bottle 或 hosts。

## 七步结果

### 1. 录制结束后的写入

`FrameGaugeProbe record-crossover-hud` 与 `AppModel` 的日志监测回调不再直接 `store.append`，统一走 `RecordingCoordinator.ingestExternalLogHealth`。协调器按状态分流：录制中写入会话，封存后写 `log_monitor` 诊断记录。删除了 `confirmCrossOverHUDAttach` 里 250 ms 睡眠的猜测式同步；停止顺序改为 `停止读取 → queue.close() → queue.drain() → coordinator.stop()`。

存储层新增 `openSessions`/`closedSessions` 与 `requireOpen`：`append`、`appendFrames`、`appendHUDBatches`、`appendHUDLogSources`、`addMarker`、`saveScene`、`finalizeSession` 均拒绝终态会话；已封存会话不能被 `saveSession` 以旧状态重新打开。`finalizeSession` 在单个 `BEGIN IMMEDIATE` 事务中同时写分析与终态会话。

真实证据：录制结束 `samples=16394 / frames=10852 / batches=181`，游戏退出后再读不变，`endedAt` 不变；停止后 `log_monitor` 由 0 增至 22 行，会话样本不增；`late writes: 0`。

### 2. HUD 元数据

`HUDLogProvenance` 与 `HUDBatchEvidence` v2 增加 `logPath`、`generation`、`byteLength`；`FrameSample` 增加 `batchID`、`logFileNumber`、`logFileOffset`；新表 `hud_log_sources` 按 `(inode, generation)` 记录来源。读取器统计新增字节数、带位置批次数、畸形行、偏移漂移、轮转、截断、积压。

新增 `HUDMetadataAuditor` 与 CLI `audit-metadata`、`integrity`。真实三分钟：10,852/10,852 可追溯，`offset_source=frame`，批次关联 100%，无越界/PID/来源/偏移顺序问题，`csv_frames=10852`。旧十分钟：35,961/35,961 可追溯，`offset_source=batch`，完整性 ok、CSV 行数一致。

真实旧样本空值的结论：v0.3.2 只持久化批次级文件位置，逐帧字段未写入；读取器有 inode 与偏移，缺失不是轮转或解析失败。旧数据保留 `batch` 来源，不伪造 `frame`。

### 3. 游戏身份

新增 `GameIdentity`、`GameIdentityResolver`、`ProcessLaunchProbe`、`GraphicsBackendProbe`。稳定 key 为 `wine:<bottle>:<windows exe>` 或 `mac:<bundle id|path>`，不含 PID、启动时间、Bottle 绝对路径与后端。真实《原神》：

```
wine:yuanshen:a:\genshin impact game\yuanshen.exe
YuanShen · A:\Genshin Impact Game\YuanShen.exe · Bottle yuanshen · d3dmetal · 据启动参数推断
```

真实运行发现并修复了一个关键问题：CrossOver 将启动副本放在 `winetemp-*`，`proc_pidpath` 暴露为 `ZFGameBrowser.exe`，最初 key 带随机临时目录。解析器改为优先选择非临时、与进程名匹配或 `drive_c` 内的 EXE，`winetemp` 不进入 key。修复后同一安装、不同 PID/临时目录得到同一 key。

### 4. 测试与兼容性

- 新增 30 项测试：会话生命周期 9、HUD 元数据 8、游戏身份 8、读取器与稳定性 5；保留原 31 项，合计 **61/61 通过**。
- 旧 v0.3.2 十分钟库可直接打开：`integrity_check=ok`、外键 0、35,961 帧、600 批次、21 分段、34,579 合格帧、54,514 样本；审计与 CSV 一致。
- 旧 payload 缺 `gameIdentity` 解码为 nil；旧会话显示旧进程名。
- 签名 UI 测试 1/1（最终代码）覆盖选择进程、录制、停止、历史与导出。

### 5. 真实《原神》复测

环境：CrossOver 25.1.1、Bottle `yuanshen`、D3DMetal、HUD 日志 `yuanshen.cxlog`。游戏由用户手动启动与退出。目标 PID 20349，HUD 标记 PID 一致，图层 `CAMetalLayer: WineMetalView`。

会话 `39D1E9C8-7FAF-4D95-B43B-D8DBEAA2EE08`：

- 10,852 帧、181 批次、16,394 样本；
- 10,373 合格帧（95.59%）、5 个可信分段、4 个边界；
- 最大分段 3,538 帧：59.99 FPS、1% Low 59.99、P99 16.67 ms；
- 排除：重复/冲突序号 14、图层未验证或变化 239、不足两批次或 60 帧 226；
- 读取 301,226,468 字节，畸形 0、漂移 0、轮转 0、截断 0、积压 0；入队 181、丢弃 0。

### 6. 采集开销

有效窗口 140 个 1 Hz 样本：CPU 平均 4.14%、P50 2.50%、P95 14.10%、峰值 22.40%；RSS 平均 53.3 MiB、P95 68.2 MiB、峰值 68.3 MiB；日志读取 1.67 MB/s；SQLite 22 MB/180 s ≈ 122 KiB/s。`ps %CPU` 以单逻辑核为 100%。游戏场景不可重复，不作因果结论。详见 `REAL_GAME_OVERHEAD.md`。

### 7. 构建与签名

- Debug 构建通过；Release 由 `Scripts/package-local.sh` 构建、签名并打包。
- DMG：`build/Dist/FrameGauge-0.3.3-Dev-arm64.dmg`，6.0 MB，SHA-256 `552db8e6030e2777f3b205f1798f8c80dfec7e65ea00fa697f39c3d63aa621e1`。
- 挂载核验：`com.iven.framegauge`、Team `HP5WBFL9G3`、Apple Development 签名、`codesign --verify --strict --deep` 通过；主程序、daemon、HUD Relay 均为 arm64；`CFBundleShortVersionString=0.3.3`、`CFBundleVersion=37`；LaunchDaemons plist 存在。
- 未公证，标注为开发签名版本。

## 未解决 / 未验证

- 未做 v0.3.3 十分钟录制：本轮游戏已退出，三分钟已覆盖封存、元数据、导出与开销；十分钟仅保留 v0.3.2 旧样本做兼容性核验。
- RSS 随时长上升（36→68 MiB/140 s），未测十分钟平台期；当前为证据保留导致，不是已证实的泄漏。
- 未隔离“开启 Metal HUD 本身”的渲染成本；未做 GPU 计数器的有/无采集 A-B。
- 图层未验证/变化的 239 帧被排除，未进一步归因到具体 HUD 行；不跨边界合并。
- 包内 App 已用 Computer Use 核验：从挂载 DMG 直接启动，读取隔离测试库中的真实会话；历史页显示“YuanShen”、游戏身份 `A:\Genshin Impact Game\YuanShen.exe` / Bottle `yuanshen` / `d3dmetal` / 据启动参数推断、10,852 帧、10,373 合格（95.6%）、5 分段、59.99 FPS、1% Low 59.99、P99 16.67 ms；元数据审计返回 `frames=10852 traceable=10852 untraceable=0 batches=181 linked=100.00% rotations=0 truncations=0 offset_source=["frame": 10852]`；导出逐帧 CSV 为 10,852 行，与数据库一致。UI 核验使用 `FRAMEGAUGE_TEST_DATA_DIR` 隔离目录，未改动用户主库。

## 构建 34 · 开始录制闪退修复

崩溃报告显示触发线程为 `com.apple.NSXPCConnection.m-user.com.iven.framegauge.powermetrics`，异常类型 `EXC_BREAKPOINT`：`PrivilegedMetricsController.remote()` 的错误回调在 XPC 队列执行，却被 Swift 6 推断为主线程隔离，`dispatch_assert_queue` 断言失败。

修复：错误回调显式改为 `@Sendable` 非隔离闭包；`start`/`drain` 的完成回调改为 `@Sendable`，在 AppModel 内再切回 `@MainActor`；XPC 失败时返回可读原因，不再中断录制。独立 Swift 6 对照程序复现了旧写法的 `Trace/BPT trap: 5`，新写法错误回调正常执行。打包的 34 版从 DMG 启动后选择进程并开始录制，真实触发 `Couldn’t communicate with a helper application.`，界面显示“管理员采集连接失败”，录制继续并正常停止（12 秒、1,034 条样本），未再闪退。核验使用隔离测试目录，未改动用户主库。

## 构建 35 · 进程重选、界面外框与 HUD 附加修复

三个问题的根因与处理：

1. **游戏重开后无法再次选择。** 进程列表原先只在启动或手动刷新时重建，游戏退出后旧 PID 仍留在 Picker 中；再开始录制时协调器抛出英文 `Target process is no longer running`。现在空闲时每 2 秒刷新列表，选中进程一旦退出就立即清空选择与身份，并显示“游戏进程已退出，请重新选择”；选择或开始前再次校验 PID 启动时间，避免旧 PID 进入录制。用文本编辑实测：退出后选择自动清空，重开新 PID 自动出现在列表并可再次选择。
2. **选择游戏后上方的框。** 该框是 v0.3.3 新增的“游戏身份”GroupBox 外框，选择进程后内容变长使其非常显眼；同时 Picker 选择后焦点会落到“事件标记”输入框，出现蓝色焦点环。身份区改为无边框的分组文字，仅在已选择进程时显示；事件标记字段关闭默认焦点效果，选择进程后主动交还第一响应者。界面截图复核无外框、无蓝色焦点环。
3. **已开 Metal HUD/日志仍报“没有 HUD 逐帧记录”。** 环境变量只让 Metal 写日志，FrameGauge 必须显式读取 `.cxlog`；旧流程只允许在开始前手动选择日志，游戏外部启动时不会自动附加。新增 `CrossOverHUDLogLocator`：按最近修改时间扫描 `~/Library/Logs/CrossOver/*.cxlog` 尾部 2 MiB，只接受包含所选 PID 的 `metal-HUD:` 行且 10 分钟内有写入的日志；开始录制时自动附加，录制中也可补附加。界面显示检测到的日志文件名、已读字节/批次与“尚未读到新行”的原因。真实 ZZZ 日志确认含 `ZenlessZoneZero.exe[5561:*] metal-HUD:` 行；其会话已记录 `verifiedFrameLayer = WineMetalLayer: WineMetalView`，图层验证可用。`powermetrics` 失败则改为首次失败后自动关闭后续录制的功耗采集，并提示在采集配置重新批准，避免每个会话重复记录同一错误。

验证：核心测试 64/64（新增 3 项日志定位测试）；Debug/Release 构建通过。用可控 CrossOver 路径进程与独立测试日志实测自动附加：读到 1 个批次、59 帧，日志字节数从 0 增长，录制正常停止；该假进程没有 Metal 图层，因此统计按“图层未验证”降级是预期行为，不能替代真实游戏结果。真实《绝区零》未重新启动，未生成新的 ZZZ 逐帧样本。

## 构建 36 · 已删除但仍被写入的日志诊断

build 35 实机截图中，15:38 会话仍是 13 秒、1,050 样本、0 帧，界面显示“未发现当前 PID 的 HUD 日志”。这次不是日志内容或 PID 不匹配：`~/Library/Logs/CrossOver` 目录在 15:38:14 被清空，但 `lsof -p 7804` 显示游戏 fd 2w 仍指向 `zzz 2.cxlog`，`NLINK=0`，大小从 321 MB 增长到约 350 MB。即日志文件已被删除，游戏和 CrossOver 继续通过已打开的文件句柄写入；按路径无法打开，磁盘空间也不会释放。FrameGauge 的路径扫描不可能找到它。

修复：`CrossOverHUDLogLocator.unlinkedLog(for:)` 只枚举目标 PID 自己打开的文件，筛出路径已不存在的 `.cxlog`；界面显示具体文件名，并说明“文件仍被游戏写入、无法按路径读取、空间不会释放”，指引正常退出后重新启动以生成新的可见日志。最初误用 `lsof +L1 -p`，在 macOS 上仍会列出全系统已删除文件；端到端测试发现后改为仅按 PID 枚举，避免把 CrossOver 的旧日志误报给测试进程。

验证：核心测试 65/65；打包版选中一个持有已删除 `.cxlog` 的测试进程，界面准确显示 `framegauge-unlinked-test.cxlog`，而非其他进程的日志。该场景无法在会话中途补救：本次 15:38 真实会话已经 0 帧，FrameGauge 不会伪造数据；重启游戏生成新的 `.cxlog` 后，build 35 起已有的自动附加会正常工作。

## 构建 37 · 低帧率 HUD 分段与旧会话重分析

build 36 的 15:54 实机已经成功附加日志：会话记录 285 帧、5 个 HUD 批次，`zzz.cxlog` 含 124 条 PID 9917 的 `metal-HUD:` 行。但历史仍显示 `0/285` 有效，原因在分析规则，不在日志：

- 《绝区零》约 57 FPS，每个一秒 HUD 批次实际只有 55–58 帧；
- 批次交界处常有 1–5 帧序号空缺，旧规则在交界处切开连续段；
- 每段不足 60 帧，最终全部归入“不足两个连续批次或 60 帧”。
- 该会话另有 114 帧图层与验证图层不同、6 帧序号冲突、55 帧属于被切开的短段；这些不能计入可信统计。

修复：批次交界允许最多 5 帧的**向前**序号空隙，仍把两个连续批次接成同一段；序号回退/重置、批次序号不连续、日志文件切换、偏移不递增仍立即截断。分析结果版本升为 3，打开旧会话时用新规则重算，不修改原始帧。

真实 15:54 会话重算结果：可信分段 1 个、有效 **110/285** 帧、覆盖率 38.6%、有效段平均 **56.40 FPS**、P50/P95/P99 16.67/33.33/33.33 ms、1% Low 30.00，并明确标注“尾部少于 10 帧、低样本量”。这 110 帧是真实通过连续性与图层检查的部分，其余 175 帧继续排除，未伪造满覆盖。

同时修正两处提示：日志定位器在文件 5 秒内刚被修改时，接受**一条**最新 HUD 行（2 MiB 尾部经常只容得下一秒），避免刚停止录制就显示“未发现”；停止录制后立即刷新建议，不再保留停止前的旧提示。

验证：核心测试 67/67；真实 15:54 会话在新打包版中显示“可信分段逐帧 · 有效 110/285”；build 37 的签名 DMG 已挂载核验。

## 交付物

- 源码：本仓库 v0.3.3，提交见 Git 日志。
- 安装包：`build/Dist/FrameGauge-0.3.3-Dev-arm64.dmg` 与 `.sha256`，SHA-256 `552db8e6030e2777f3b205f1798f8c80dfec7e65ea00fa697f39c3d63aa621e1`。
- 源码包：`build/Dist/FrameGauge-0.3.3-source.zip`（校验值见同目录 `SHA256SUMS.txt`）。
- 样本包：`build/Dist/FrameGauge-0.3.3-samples.zip`（校验值见同目录 `SHA256SUMS.txt`）。
- 校验清单：`build/Dist/SHA256SUMS.txt`。
- 真实样本：`Samples/CrossOver25-Genshin-v033-Run2-3m/`（SQLite、metrics CSV、frames CSV、JSON、CPU/RSS CSV、metadata-audit.json、recorder.log）。
- 诊断样本：`Samples/CrossOver25-Genshin-v033-Run1-3m/`（身份修复前的对照，不作为主样本）。
- 文档：`PHASE3_3_REPORT.md`、`SESSION_FINALIZATION.md`、`HUD_METADATA_VALIDATION.md`、`GAME_IDENTITY.md`、`REAL_GAME_OVERHEAD.md`，并更新 `ARCHITECTURE.md`、`DATA_SOURCES.md`、`METRIC_CAPABILITIES.md`、`GAME_COMPATIBILITY.md`、`HUD_LOG_LIFECYCLE.md`、`README.md`。

## 十二问

1. **结束录制后继续写入样本？** 已修复并实测：封存后会话样本数不变，监测写独立诊断表。
2. **可靠封存机制？** 已建立：生命周期、`requireOpen`/`closedSessions`、事务化 `finalizeSession`、确定性 drain。
3. **停止后日志监测仍正常？** 是：游戏运行期间继续监测，真实运行写入 22 条诊断记录；未截断日志、未结束游戏。
4. **HUD 批次与逐帧元数据关联？** 是：真实三分钟 10,852/10,852 可追溯，批次关联 100%。
5. **真实样本缺失解释/修复？** 已解释：旧版只存批次位置；新版逐帧自带位置并保留 `offset_source`。
6. **CrossOver 游戏名稳定？** 是：`wine:yuanshen:a:\genshin impact game\yuanshen.exe`，PID/临时目录/显示名变化不影响 key。
7. **原神进程正确关联？** 是：PID 20349、HUD 标记、图层与 181 批次一致。
8. **读取器 CPU/RSS？** 平均 4.14% / P95 14.10% / 峰值 22.40%；RSS 平均 53.3 MiB / 峰值 68.3 MiB（140 个 1 Hz 样本）。
9. **三分钟与十分钟？** 三分钟完成并封存；十分钟未在本版重跑，旧十分钟仅兼容性读取。
10. **SQLite/CSV/JSON 一致？** 是：完整性 ok、外键 0、帧/批次/样本/分段计数与 CSV 行数一致。
11. **Debug/Release/测试？** Debug 构建通过、Release 打包签名通过、核心 61/61、签名 UI 1/1。
12. **阻碍第四阶段的问题？** 无阻塞性缺陷；待办是十分钟长跑内存平台期与 HUD 开启成本隔离，属于测量完善而非数据完整性缺陷。
