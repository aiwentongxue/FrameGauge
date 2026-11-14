# FrameGauge v0.3.1 阶段报告（2026-11-14）

## 本版变更

1. 历史页、实时状态和 CLI `inspect` 统一调用 `FrameStatisticsEngine.verifiedResult`。它要求非空的已验证图层、未被标记为不可用的会话、同一 HUD 来源、精确 PID 与启动时间、同一图层和有效帧。未知图层保留原始数据，不能凭 `nil == nil` 产生游戏 FPS。
2. `metalperftrace` 未提供 `Configuration.Name` 时显示“Metal layer”占位，但不把它保存为已验证图层。CrossOver《原神》启动前 5 秒恰好出现这种窗口，随后才出现 `CAMetalLayer: WineMetalView`。
3. 原生 App 受控启动的 stderr 改由独立 `FrameGaugeHUDRelay` 排空。活跃日志有 8 MiB 上限；停止录制或 FrameGauge 退出后 Relay 删除日志但保持管道读端，目标 App 继续运行。详见 `HUD_LOG_LIFECYCLE.md`。
4. 增加已运行 CrossOver 游戏的只读 `.cxlog` 附加入口。它从 EOF 开始，仅读取前缀中与所选真实游戏 PID 相同的 HUD 行，每轮复核进程启动时间；不接管 CrossOver 日志所有权。原生与 CrossOver HUD 帧保留不同来源 ID。
5. Metal HUD 首帧号如果在相邻批次反复重置，则整段逐帧统计不可用；原始帧、无效原因、进程/系统指标和 Metal 窗口 FPS 继续可读。单次明确重置会作为新 epoch 记录，统计时按 epoch 分段计算序号覆盖。

## 实测

| 对象 | 结果 |
| --- | --- |
| 核心 XCTest | 最终 23/23 通过，新增历史图层、来源/PID、实时与重开一致、未命名启动图层、外部日志 PID 过滤、反复帧号重置测试 |
| 签名 UI XCTest | 1/1 通过；使用独立临时数据目录，完成选择 `sleep` PID、录制、停止、历史重开与导出对话框打开 |
| HUD Relay 生命周期 | 30 秒运行 + 停止后 300 秒目标继续写入、3 轮连续启停、异常退出和 FrameGauge 父进程退出均通过；停止后日志实际分配块为 0 |
| 可控 Metal 程序 | 534 条 HUD 帧，526 对与 `MTLDrawable.presentedTime` 匹配；绝对误差中位数 0.00325 ms |
| 旧《无限暖暖》会话 | 在临时复制的旧 SQLite 上重新导出成功，4,684 条指标、0 条帧；原始库未改动 |
| CrossOver 25《原神》未开启 HUD | PID 27187 的三分钟基线：15,729 条指标、157 个命名 `WineMetalView` 窗口 FPS；0 条逐帧，故无 Low FPS |
| CrossOver 25《原神》HUD 20 秒 | 实际 PID 29222、1,199 条 HUD 帧，900 条经命名图层核对；平均约 59.99 FPS，P99 Present Interval 16.67 ms，Low 尾部样本量偏低 |
| CrossOver 25《原神》HUD 三分钟 | 10,263 条原始 HUD 帧、15,868 条指标；后段首帧号在相邻批次反复归零，整段逐帧统计被核验逻辑阻止 |
| CrossOver 25《原神》十分钟尝试 | `.cxlog` 在约两分钟内超过 900 MiB，主动提前停止 FrameGauge Probe；用户随后在游戏内正常退出。中断会话仍保存 8,371 条帧、12,528 条指标；SQLite 完整性 `ok`，三种格式可导出 |

游戏实际画面由用户在每次启动后确认；电脑界面读取到 CrossOver“运行命令”中的 Bottle、两个 HUD 环境变量和日志选项。`lsof` 确认实际 `YuanShen.exe` PID 打开游戏 EXE、D3DMetal 缓存，并把 stderr 写入同一个 `.cxlog`；该文件中的 HUD 行也标记相同 PID。没有修改 Mac 游戏工具箱、CrossOver Bottle 或游戏文件。

## 交付与限制

Debug、Release 构建均通过。开发签名的 arm64 DMG 已挂载，包内 App、daemon 和 HUD Relay 通过 `codesign --verify --strict --deep`，版本号 `0.3.1 (31)`。包内 App 启动后实际进程保持运行；电脑界面对该 App 读取时返回 `Sky Computer Use native pipe closed before response`，因此包内 App 的可访问性树未能由该桥接独立观察，UI 流程以签名 XCTest 的结果为准。开发签名包未公证。

原始 CrossOver `.cxlog` 包含其他进程的 Wine 调试信息且增长较快，本版仅交付 FrameGauge 解析后的 SQLite/CSV/JSON。GPU 利用率是整机级；管理员 GPU 功耗本次未启用。HUD 没有提供原始/生成帧身份或每帧绝对时间戳，故不输出游戏原始帧率和手动场景逐帧统计。游戏启动/加载时的首段 HUD 帧因图层尚未命名而保留为原始数据，不计入可信统计；前后台与游戏菜单切换没有受控实测，不从现有样本推断结果。

来源：[Apple Metal HUD 日志格式](https://developer.apple.com/documentation/xcode/monitoring-your-metal-apps-graphics-performance)、[CodeWeavers Run with Options 说明](https://support.codeweavers.com/user-guides/crossover-mac-user-guide)。
