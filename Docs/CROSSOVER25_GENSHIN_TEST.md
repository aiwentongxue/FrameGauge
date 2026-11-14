# CrossOver 25《原神》兼容性实测（2026-11-14）

## 指定环境与进程

- App：`/Applications/CrossOver 25 for Genshin Impact.app`，Bundle ID `com.codeweavers.CrossOver`，版本 25.1.1。
- Bottle：`~/Library/Application Support/CrossOver/Bottles/yuanshen`。配置项 `CX_GRAPHICS_BACKEND=d3dmetal`、`WINEMSYNC=1`、`WINEASYNC=1`；没有把另一个 `yuanshen-MTF` Bottle 当成本次目标。
- 游戏文件：`~/Windows Games/Genshin Impact Game/YuanShen.exe`。实际游戏进程由 `lsof` 打开此 EXE、`YuanShen_Data` 和 D3DMetal 着色器缓存确认。Wine wrapper、wineserver、CrossOver 主进程均不作为游戏性能 PID。
- 用户在 Mac 游戏工具箱的 HoYoGames 启动帮助中选择“屏蔽 hosts 启动”，随后自行操作 CrossOver 启动并报告进入实际游戏画面。FrameGauge 没有操作工具箱配置、Bottle、游戏资产或游戏登录。

首次基线游戏 PID 27187，启动时间 `1794652031170025` 微秒。开启 HUD 后重新启动的实际游戏 PID 29222，启动时间 `1794652828903248` 微秒；CrossOver wrapper PID 29189。PID 变化按新会话处理，没有把前一次数据并入新进程。

## 未开启 HUD 的基线

20 秒短录与 18:32:21–18:35:21 的三分钟稳定场景录制均针对 PID 27187。三分钟会话保存 15,729 个指标样本，0 个逐帧记录，0 个采集错误。`proc_pid_rusage` 提供 348 个有效进程 CPU 样本（本次平均约 197.9%，允许超过单核 100%）和 349 个进程内存样本（平均约 7.90 GB）。`IOAccelerator` 提供 85 个系统 GPU 利用率样本（平均约 51.3%）；该数值是**整机 GPU**，不是游戏独占用量。管理员 `powermetrics` 未启用，不能给出 GPU 功耗。

`metalperftrace listen --pid 27187` 得到 162 个有效 Metal 窗口 FPS 样本：开头 5 个窗口未提供图层名称，只能显示“Metal layer”；之后 157 个窗口明确为 `CAMetalLayer: WineMetalView`，加权窗口 FPS 约 57.26。未命名窗口是不可用于图层核对的占位文本；v0.3.1 修正了把它当成真实已验证名称的问题。基线没有逐帧数据，因此不生成 1% Low 或 P99 帧时间。

样本：`Samples/CrossOver25-Genshin-Baseline-20261114/` 与 `Samples/CrossOver25-Genshin-Stable3m-20261114/`。原始用户游戏文件保持原样。

## HUD 环境和真实逐帧来源

先用 CrossOver 自带 `wine --bottle yuanshen --env ... cmd.exe /c set MTL_HUD_` 验证两个变量可以传入无害的 Windows 命令。第一次游戏重启时 CrossOver“运行命令”窗口只有 `MTL_HUD_ENABLED=1` 且“创建日志文件”未勾选；PID 28686 无 HUD 行，因此该次启动不算成功。第二次重启窗口显示 `MTL_HUD_ENABLED=1 MTL_HUD_LOG_ENABLED=1` 且“创建日志文件”已勾选。

第二次的 `~/Library/Logs/CrossOver/yuanshen.cxlog` 中出现 `YuanShen.exe[29222:线程号] metal-HUD: 帧号, ..., Present Interval, GPU Time, ...` 行；逐帧字段没有 `<private>`。`lsof -p 29222` 同时证实该游戏进程以 stderr FD 2 写入同一 `.cxlog`。这同时建立了游戏实际宿主 PID、日志写入者和可解析逐帧内容的关联。FrameGauge 从附加时的 EOF 开始只读追踪，并在每轮轮询复核 PID 与进程启动时间；不保存 CrossOver 的混合原始日志。

20 秒短录保存 1,199 条 HUD 帧，全部具有有效 Present Interval/GPU Time 且来源均为 `Metal Performance HUD via CrossOver cxlog`、PID 29222。前 299 条发生在 `metalperftrace` 仍只显示未命名图层时，保留原始帧但不计入可信统计；后 900 条属于单一已命名 `CAMetalLayer: WineMetalView`，平均约 59.99 FPS，P95/P99 Present Interval 均为 16.67 ms。本段 1% 尾部只有 9 帧、0.1% 尾部只有 1 帧，两项均显示低样本量。窗口 FPS 另有 19 个样本；指标样本 1,814 个、采集错误 0。样本位于 `Samples/CrossOver25-Genshin-HUD-Short-20261114/`。

## 三分钟持续录制中的帧号异常

18:45:59–18:48:59 的三分钟 HUD 会话保存 10,263 条原始 HUD 帧、15,868 条指标样本，PID 全部为 29222，采集错误为 0。其中 115 条被逐帧验证器标为重复。开头 119 条仍无可核对图层，之后出现明确命名的 `WineMetalView`；178 个该图层的 `metalperftrace` 窗口 FPS 样本单独保存。进程 CPU 有 349 个有效样本（平均约 240.1%），进程物理内存 350 个（平均约 8.23 GB），整机 GPU 利用率 86 个（平均约 76.2%）。

约 18:47:45 起，HUD 日志的首帧号从 23927 变成 0；后续多个相邻批次继续以 0 起始，中间又出现首帧号 25212 的批次。日志每批仍含 interval/GPU 对，但不能从这些编号证明跨批次帧身份唯一。v0.3.1 在实时与历史共用的核验函数中识别相邻 5 秒内重复重置，整段会话返回“HUD 帧号在相邻批次反复重置，无法确认唯一帧身份”，不显示整段 FPS、Low FPS 或 P99。原始帧、无效原因与窗口样本继续存于 SQLite/CSV/JSON。用最终核验逻辑对该库执行 `FrameGaugeProbe inspect` 得到同一不可用原因。

这段不能当作正常游玩帧率成绩。HUD 帧号变化的原因尚无法从现有日志唯一归因；游戏前后台状态也未由 FrameGauge 独立记录。

按计划启动了十分钟持续写入测试，但 CrossOver 打开的混合 Wine 调试日志在约两分钟内增长至 889.5 MiB，随后继续增长。为控制磁盘占用，提前结束**FrameGauge Probe 本身**，没有结束游戏或修改 CrossOver 日志。中断会话被标记为失败并注明原因，仍保存 8,371 条 HUD 帧和 12,528 条指标样本；SQLite `PRAGMA integrity_check` 为 `ok`，CSV/JSON/逐帧 CSV 可导出。当前核验函数仍因帧号反复重置拒绝整段 Low FPS。样本位于 `Samples/CrossOver25-Genshin-HUD-Long10m-20261114/`。用户随后在游戏内正常退出，PID 29222 已消失，CrossOver 日志停止变化，最终大小 1,174,427,263 B（实际分配 1,191,186,432 B）。原始混合日志保留在用户目录，未打包交付。

## 兼容性结论

此指定环境的 20 秒连续帧短录达到 **A：完整逐帧采集**：有实际游戏 PID 标记的 HUD 行、按 PID 过滤的 FrameGauge SQLite/CSV/JSON、单一命名 Metal 图层核对与可信帧时间统计。三分钟会话因帧号异常为 **B：只能可信地给出窗口 FPS 与硬件指标**，同时保留原始 HUD 证据。结论仅覆盖本机 CrossOver 25.1.1、`yuanshen` Bottle、D3DMetal 和本次游戏启动。其他 Wine 游戏需各自验证日志 PID、图层数及帧号连续性。
