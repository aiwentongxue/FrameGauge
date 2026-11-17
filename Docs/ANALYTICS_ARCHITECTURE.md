# FrameGauge 第四阶段分析架构

## 目标
第四阶段把 v0.3.3 的“录制 + 原始导出”升级为“可审计的性能分析”。所有界面、图表、对比和 4K 报告共用同一套 Core 模型；App 不重新采样、不插值、不修改原始记录。

## 分层
- `Packages/FrameGaugeCore/Sources/FrameGaugeCore/Analytics/`
  - `StatisticsScope.swift`：完整会话、可信分段、窗口 FPS 三类范围；每类有稳定的 `label` / `detail` / 比较键。
  - `SessionAnalytics.swift`：一次会话的分析快照，包含 `defaultScope`、范围列表、逐范围 `FrameStatistics`、数据质量与条件。
  - `AnalyticsQueryService.swift`：只读 SQLite 查询，优先读取旧库 `frame_analysis` v2 结果；WAL 缺少 `-shm` 时以 READWRITE + `PRAGMA query_only=ON` 建 sidecar，禁止写入。
  - `TestConditionProfile.swift`：测试条件、硬件、差异比较与“不可用”标记。
  - `ChartData.swift`：帧级图表数据、run/gap、降采样、硬件指标序列。
  - `BenchmarkComparison.swift`：2–4 条会话的可比性与排名规则。
  - `Reporting.swift`：`BenchmarkReport` / `ComparisonReport` 构建、单源硬件过滤、隐私清洗。
- `FrameGaugeApp/Analytics/`
  - `AnalyticsModel` 负责选中会话、当前范围、视图模型与导出状态。
  - `HistoryView` / `AnalyticsDashboardView` 是历史列表与详情壳。
  - `PerformanceChartsView` 使用 Swift Charts 绘制 FPS / Frame Time / 硬件曲线。
  - `ComparisonModel` / `ComparisonView` 负责多会话勾选、柱状图、逐项表。
  - `ReportPNGRenderer`、`ChartExportService`、`ComparisonReportPNGRenderer` 负责 4K 渲染。
  - `ExportPanelView` 是导出入口，`Scripts/ReportCLI` 是无 UI 的可复现导出路径。

## 数据真实性约束
1. 逐帧 FPS 与 Frame Time 只用同一批有效 `Present Interval`；图形来自真实帧点。
2. `trustedSegments` 的默认范围是最长可信分段，不是整场会话；报告和 KPI 始终带范围标签。
3. `windowAggregate` 只用于窗口 FPS 趋势，不能生成 1% Low、0.1% Low 或 Frame Time 百分位。
4. 缺失值显示“—”或“不可用”，不填 0。
5. 不同单位、来源、Scope 不共用 Y 轴；硬件图按 `(unit, source, scope)` 分组。
6. 排名只在指标、单位、来源、范围和样本量一致时出现；`rankingAllowed == false` 时不显示名次。

## 查询与性能
- 帧曲线由 Core 生成，`maxPoints` 默认 1600；返回 `runs` 与 `gaps`，不把缺口连成线。
- 500k 帧夹具只用于压测，测试进程持有完整 `[FrameSample]` 数组；App 查询按范围与降采样读取，不把 500k 帧全部载入视图。
- 4K 导出按 1600×900 设计布局，`ImageRenderer.scale = width / 1600` 渲染，不做位图放大。

## 兼容
- 保留 `com.iven.framegauge` Bundle ID 和 Application Support 数据目录。
- 旧版数据行显示“旧版数据 / 0 帧”，不伪造分析结果。
