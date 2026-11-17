# 图表数据管线

## 帧曲线
`AnalyticsQueryService.frameChart(sessionID:scope:axisMode:longThresholdMS:maxPoints:)` 输入原始 `FrameSample`，输出 `FrameChartSeries`：
- 只保留当前 `StatisticsScope` 内的有效帧。
- 每个点保留真实 `x`（帧序号或重建相对时间）、`intervalMS`、`fps`、`sequence`、`batchID`。
- 连续批次与合法序号构成一个 `run`；批次边界、序号断裂或时间不连续产生 `gap`，绘图时断线，不插值连接。
- `longFrameThresholdMS` 仅用于视觉标注，不参与统计。

## 降采样
- 默认 `maxPoints = 1600`。超出时按时间/序号桶保留每桶的最小/最大与边界点，保证尖峰不丢失；不改变统计数值。
- 返回的 `totalPlotPoints` 是实际绘图点数。10k/100k/500k 实测为 467/559/559 点。
- UI 视口变化（缩放/平移）可重新查询，但统计卡仍使用当前 `scope` 的完整有效帧，不使用降采样点重算。

## 硬件曲线
`metricChartSeries(sessionID:)` 读取 `metric_samples`：
- 每个序列保留真实 `unit`、`source`、`scope`、`windowSeconds`。
- App 按 `(unit, source, scope)` 分组，不把系统 CPU、游戏进程 CPU、逐核心 CPU 混在同一 Y 轴。
- 硬件 X 轴是采样墙钟时间，和帧序号/重建时间轴没有同步关系；报告标题明确“硬件采样（墙钟时间）”。

## 报告曲线选择
- CPU 优先 `processCPU`，没有才用 `systemCPU`。
- GPU 优先 `gpuUtilization`；内存优先 `processMemory`，没有才用 `systemMemoryUsed`。
- 报告只选择有可靠数据的曲线；功率/温度缺失时不出图。

## 不变量
- 缺失值不填 0。
- 不连续数据必须断开。
- 同一曲线不混单位、来源、Scope。
- 图表数值与 KPI/CSV/JSON 使用同一批原始帧。
