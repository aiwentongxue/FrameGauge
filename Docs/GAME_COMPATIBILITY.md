# 游戏兼容性矩阵（2026-11-17）

| 对象与条件 | 进程/硬件 | Metal 窗口 FPS | HUD 逐帧 | 等级与证据 |
| --- | --- | --- | --- | --- |
| 原生 Metal 可控测试程序，FrameGauge 受控启动 | PID、CPU/内存及系统指标可记录 | 单一图层 | Present Interval/GPU Time 与 `presentedTime` 对照 | A；见 `PHASE3_2026-11-14.md` 和 `HUD_LOG_LIFECYCLE.md` |
| 《无限暖暖》原生 App，受控启动期间 | PID、CPU/内存及系统指标可记录 | 有窗口样本 | 有 HUD 行，单图层核对后计算启动/加载阶段统计 | A（启动/加载范围）；不是稳定游戏场景成绩 |
| CrossOver 25.1.1 for Genshin Impact，`yuanshen`，D3DMetal，用户自行正常启动，未开启 HUD | `YuanShen.exe` PID 27187 的 CPU/内存及系统 GPU 有效 | `WineMetalView` 157 个命名窗口 | 无 | B；三分钟基线，无 1% Low |
| 同一 CrossOver/游戏，用户在“屏蔽 hosts 启动”流程中设置两个 HUD 环境变量并创建 `.cxlog` | 新 `YuanShen.exe` PID 29222 与 stderr 日志写入者一致 | 有命名 `WineMetalView` 窗口 | 短录 1,199 帧；900 帧经单图层核对 | A（本机本次启动）；见 `CROSSOVER25_GENSHIN_TEST.md` |
| 同一游戏的三分钟 HUD 持续录制 | CPU/内存及整机 GPU 样本保持有效 | 178 个命名 `WineMetalView` 窗口 | 10,263 条原始帧，但首帧号相邻批次反复归零 | B（该完整会话）；整段 Low FPS/P99 被核验逻辑阻止 |
| 同一游戏的十分钟持续写入尝试 | 保存 12,528 条指标，SQLite 完整 | 有窗口样本 | 保存 8,371 条原始 HUD 帧，编号异常继续存在 | B；CrossOver 日志超过 900 MiB，提前停止 Probe，游戏由用户自行正常退出 |

## v0.4.0 真实分析回归（2026-11-17）

- 《绝区零》主库 26 条会话：99 s `C698C0FD` 5,531 原始帧 / 3,946 合格帧 / 24 可信分段 / 默认 #18（531 帧），平均 59.539761 FPS、1% Low 36.00144、P95=P99=16.67 ms；6.6 s `C714CDC2` 仅窗口 FPS；4.8 s `57864FE2` 110 合格帧 1 段；5 段 `E5172355` 581 合格帧。
- CrossOver《原神》十分钟：35,961 帧 / 34,579 合格 / 21 段 / 默认 #4（3,538 帧）；图表 447 点、1 run、1 gap。
- 4 会话对比 13 行、2 条 warning（部分仅可信分段、部分仅窗口 FPS），确认不可比项不排名、不填 0。

等级 A 表示获得与实际游戏 PID 和单一 Metal 图层核对的 HUD 逐帧数据；B 表示只有目标进程的聚合 Metal 窗口 FPS；C 表示只有硬件/进程指标；D 表示无法确认游戏渲染 PID；E 表示目标启动或采集方式破坏正常运行。每个等级按具体启动与测试窗口判定，不能由其他游戏或版本推定。

HUD 日志仅记录 presented 帧，无法区分游戏原始帧与生成帧。系统 GPU 指标也不能解释为游戏独占值。

## v0.3.3 · CrossOver《原神》身份实测

`CrossOver 25 for Genshin Impact` 25.1.1、Bottle `yuanshen`、D3DMetal。真实进程 PID 20349 的 `proc_pidpath` 是 `winetemp-…/ZFGameBrowser.exe`，`KERN_PROCARGS2` 的 argv 含 `A:\Genshin Impact Game\YuanShen.exe`。修复后稳定 key 为 `wine:yuanshen:a:\genshin impact game\yuanshen.exe`，显示名 `YuanShen`，后端 `d3dmetal`，置信度 `inferred`；界面可由用户确认成“原神”。

`winetemp` 随机目录不进入 key；同一 Bottle 搬家、PID 改变、进程显示名改变都不改变 key。其他 Wine 环境只要提供 `WINEPREFIX` 与可执行路径即可复用同一规则；无法唯一确定时显示“未解析”，不猜测游戏名。
