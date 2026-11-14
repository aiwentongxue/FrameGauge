# FrameGauge Stats 指标补充 · 2026-11-14

本次仅修改独立 FrameGauge 工程。实测机器：Mac14,6、M2 Max、macOS 27.3。表中的“已记录”表示本次样本会话中有有效数值；“旧会话实测”表示此前无限暖暖进程会话中的有效数值；“已接入，未得数值”表示代码保留了缺测状态，不能当作支持读数。

| 指标与范围 | 来源与单位 | 本机结果 |
|---|---|---|
| 系统/目标进程 CPU、各物理核心 | Mach、libproc；% | 已记录；每核心独立统计，目标 PID 加启动时间校验 |
| 系统内存占用/占比、物理容量、Swap、目标进程 footprint | Mach、sysctl、libproc；B/% | 已记录；系统占用为 active+wired+compressed 估计 |
| 内存压力、Swap 换入/换出 | sysctl 等级、Mach 页面计数差；级/B/s | 已记录；首次/计数器重置为不可用 |
| 系统 GPU、Renderer、Tiler 占用 | IOAccelerator PerformanceStatistics；% | 已记录；系统范围，非游戏 GPU 占用 |
| GPU 驱动内存 | IOAccelerator In use system memory；B | 已记录；非游戏显存 |
| 目标进程磁盘读取/写入 | libproc 磁盘累计字节差；B/s | 已记录；PID 与启动时间绑定 |
| 各存储驱动读取/写入 | IOBlockStorageDriver 统计差；B/s | 已记录；按 IORegistry ID 分组，不合并驱动 |
| 各网络接口接收/发送 | getifaddrs 接口累计字节差；B/s | 已记录；按接口分组，不合并接口 |
| 目标进程网络接收/发送 | 可选 nettop PID 行；B/s | 本地 HTTP 服务进程实测；发送速率约 119–128 kB/s；无 PID 行时不可用 |
| 电池电量、供电/充电状态、电压、电流 | AppleSmartBattery；%、状态、mV、mA | 已记录；本次为 AC 供电 |
| 电池端功率 | 电压×有符号电流；W | 已接入，AC 0 mA 时不可用；未做放电实测 |
| CPU/GPU 各命名温度 | AppleSMC Tp*/Tg*；°C | 已记录；部分 CPU 传感器在后续轮询缺测，保留不可用 |
| 双风扇转速 | AppleSMC FNum、F0Ac/F1Ac；rpm | 已记录；本次读数为 0 rpm，属实际传感器值 |
| CPU 能效/性能集群频率、GPU 频率 | IOReport+pmgr、IOAccelerator Core Clock；MHz | 已接入，当前机型未得到可信数值 |
| CPU/GPU 传感器功率 | AppleSMC/IOReport 候选源；W | 未通过单位、计数增量和负载响应核对；记录不可用 |
| 可选 CPU/GPU 估计功率 | 用户批准的 powermetrics；W | 管理员链路未授权实测，仍待验证 |
| 目标 Metal 图层显示 FPS/窗口平均显示间隔 | metalperftrace；fps/ms | 旧无限暖暖进程会话实测；本次自进程会话无图层 |
| 真正逐帧时间、1% Low、P95/P99、游戏原生帧率 | 需要逐帧时间戳和帧身份 | 仍缺数据源，未生成 |
| 游戏 GPU 独占用量、实际整机/适配器功率、内部分辨率 | 需要边界明确的来源 | 仍缺数据源 |

## 数据处理

每条样本保留来源、设备或 PID 范围、单位、实际采样窗口、时间戳和有效性。统计身份为“指标＋来源＋范围”；历史、CSV 与 JSON 不再混合不同核心、磁盘、网卡或传感器。旧 SQLite 会话保持可读。缺值导出为空值与原因，不写成零。网络进程采集和温度/风扇/频率探测默认关闭，可在录制配置中启用。CPU/GPU 与电池功率来自不同边界，未相加。

## 验证记录

- `swift test`：12 项通过，覆盖计数重置与真实零值、PID 复用、nettop 行解析、每设备统计、旧数据库读取、导出、缺测与普通采集共存，以及原有 Metal/FPS/状态机测试。
- `xcodebuild` Debug 与 Release 均通过；DMG 挂载后 App 和 daemon 均为 arm64，开发签名及嵌套签名严格校验通过。该包未公证。
- 示例会话见交付目录 `ExampleSession-Final/`；本地持续传输的目标进程会话见 `NetworkSession-Validated/`，其中首次进程网络计数为不可用，随后记录了有效的发送速率。两者均包含数据库、逐样本 CSV/JSON 和探测日志。此前真实游戏 Metal 会话保留在 `Samples/NikkiSessionFinal/`。
- 单核心持续负载对照见 `CPUComparison-Confirmed/`：FrameGauge 的目标进程 CPU 样本为 99.90–99.94%，同一进程的 `top` 稳定后为 99.3–99.8%。GPU、磁盘、网络来源键与 Stats 源码逐项核对；Stats 窗口数值对照未完成。
- 电脑界面桥接服务在读取 FrameGauge 窗口时发生 `Array.remove(at:)` 崩溃，App 进程仍在运行；本次无法完成录制按钮、停止、历史点击与保存面板的 UI 操作验证。CLI 录制、停止、历史重开和 CSV/JSON 导出已执行。未申请管理员授权，未确认游戏画面或电池放电。

Stats 参考实现：[GPU](https://github.com/exelban/stats/blob/master/Modules/GPU/reader.swift)、[传感器](https://github.com/exelban/stats/blob/master/Modules/Sensors/readers.swift)、[磁盘](https://github.com/exelban/stats/blob/master/Modules/Disk/readers.swift)、[网络](https://github.com/exelban/stats/blob/master/Modules/Net/readers.swift)。DCP 帧计数仅属系统显示范围，未用于游戏 FPS。
