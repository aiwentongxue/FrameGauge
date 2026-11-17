# FrameGauge 第四阶段交付报告

版本：`0.4.0` / Build `40`（基线 v0.3.3 Build 37）
分支：`feature/v0.4.0-analytics`
环境：macOS 27.3 / Xcode 27.2 / Swift 6.4.2 / arm64
签名：`Apple Development: 3044465914@qq.com (8LS94292BG)` / Team `HP5WBFL9G3`

## 阶段范围
- **4A 分析界面与统计范围**：`StatisticsScope`、`SessionAnalytics`、`TestConditionProfile`、`DataQualityReport`、`AnalyticsQueryService`；历史列表 + 详情 header/范围选择器/分段时间轴/分段表/指标卡/质量/条件/图表/导出。
- **4B Swift Charts 交互曲线与降采样**：FPS / Frame Time 真实帧点，runs 断线、gaps 虚线、长帧阈值、平均/P95/P99、悬停、框选、平移缩放、视口重查、恢复完整范围；硬件按 `(unit, source, scope)` 分组。
- **4C 多 Benchmark 对比**：2–4 会话勾选、柱状图、13 行逐项表、条件/硬件差异、只显示可比值、缺失“—”、不可比警告；4K 对比报告。
- **4D 4K 图表与报告**：SwiftUI `ImageRenderer`，1600×900 设计 + `scale = width/1600`；单图、完整报告、对比报告、CLI。
- **4E 回归、性能、打包、Docs**：Core 80 项、真实数据 2 项、UI 自动化、10k/100k/500k 性能夹具、Release 签名 App/DMG、4K 样例、文档。

## 真实数据复核
| 样本 | 原始帧 | 合格帧 | 分段 | 默认范围 | 关键数值 |
|---|---:|---:|---:|---|---|
| 绝区零 99 s `C698C0FD` | 5,531 | 3,946（分段内 531） | 24 | 分段 #18 | 平均 59.539761 FPS；1% Low 36.00144；P95=P99=16.67 ms |
| 绝区零 6.6 s `C714CDC2` | 415 | 0 | 0 | 窗口 FPS | 仅窗口聚合，无 Low/百分位 |
| 绝区零 4.8 s `57864FE2` | 285 | 110 | 1 | 分段 | 可信分段，不代表整场 |
| 绝区零 5 段 `E5172355` | 2,335 | 581 | 5 | 分段 | 5 个可信区间 |
| 原神 10 min | 35,961 | 34,579 | 21 | 完整会话 | 默认分段 #4 最长 3,538 帧 |

99 s 图表：358 点 / 3 runs / 3 gaps；原神：447 点 / 1 run / 1 gap。逐帧 FPS 与 Frame Time 来自同一批有效 Present Interval。

## 自动化与构建
- `cd Packages/FrameGaugeCore && swift test`：**80 项，0 失败，1 skipped（性能测试默认跳过），9.387s**。
- 真实数据：`AnalyticsRealDataTests` **2/2 通过**（主库 26 会话 + 原神 10 min，0.735s）。
- 性能夹具：`FRAMEGAUGE_PERF_TEST=1` **1/1 通过**，结果见 `PERFORMANCE_TEST_RESULTS.md`。
- UI 自动化：`AnalyticsUITests` **2/2 通过**（39.956s），`RecordingUITests` **1/1 通过**（26.506s）。合计 3/3（66.462s）；覆盖录制→历史→CSV 保存面板、分析页图表控件、导出内容/主题/分辨率 Menu 选择、保存面板入口与 2–4 会话对比入口。
- Debug：`xcodebuild ... -configuration Debug CODE_SIGNING_ALLOWED=NO build` 成功。
- Release：`Scripts/package-local.sh` 构建、签名、`codesign --verify --deep --strict` 成功。
- DMG：`build/Dist/FrameGauge-0.4.0-Dev-arm64.dmg`，版本 0.4.0 / 40，签名身份与 Team 正确。

## 交付物
- 源码：仓库 + `build/Dist/FrameGauge-0.4.0-source.zip`。
- App：DMG 内 `FrameGauge.app`（arm64，开发签名）。
- 4K：`Docs/Phase4Artifacts/` 下报告/单图/对比最终 PNG。
- 测试样本：真实 DB 不打包；`Samples/` 保留经过验证的原神样本；性能夹具在测试代码中，不冒充真实游戏数据。
- Docs：本目录 7 份新增 + README/ARCHITECTURE/DATA_SOURCES/METRIC_CAPABILITIES/GAME_COMPATIBILITY 更新。

## 4E 验收（逐项）
1. 新专业分析界面：**已实现并实测**（历史页 + 详情 + KPI/分段/质量/条件/图表）。
2. 完整会话 vs 可信分段：**已实现且自动测试/真实数据覆盖**；UI 有橙色边界卡与范围标签。
3. FPS/Frame Time 来自真实帧：**已实现且自动测试通过**；同一批有效 Present Interval。
4. 不连续断开：**已实现且自动测试覆盖**；runs/gaps，不连线。
5. 帧时间相对轴 vs 硬件墙钟轴：**已实现**；分区、标题、注释明确区分。
6. CPU/GPU/功率/温度/内存：**部分实现**；CPU/GPU/内存有真实采样与单源过滤，功率/温度在样本中多为不可用，缺失即不画。
7. 悬停/缩放/平移：**已实现**；自动化覆盖图表控件存在，具体指针手势为人工验收。
8. 100,000 帧浏览：**已测试**；100k 夹具 query 0.01 s + chart 1.65 s；500k 夹具亦通过。
9. 多 Benchmark 对比：**已实现并实测**；2–4 会话、13 行、warnings。
10. 不可比提示：**已实现**；范围/来源/单位/样本量不一致时无排名并显示 warning。
11. 3840×2160 PNG：**已实现并实测**；报告/单图/对比均为 3840×2160。
12. 完整 Benchmark 报告：**已实现并实测**；8 KPI + 条件/边界/质量/说明 + 曲线。
13. PNG/CSV/JSON 与原始统计一致：**部分验证**；PNG 与 CLI JSON 同源 builder，CSV/JSON 导出沿用原有实现；未做逐字段全量 diff 自动化。
14. 绝区零三个真实样本：**通过**（99 s、6.6 s、4.8 s + 5 段样本，真实数据测试）。
15. 原神十分钟：**通过**；35,961 帧、21 段、完整会话默认。
16. 保留 v0.3.3 录制/采集：**已保留**；`RecordingUITests` 仍使用原流程，Build 37 数据目录/Bundle ID 未改。
17. Debug/Release 与自动化：**通过**（Core 80、真实 2、UI 2；Release 签名构建）。
18. 签名/打包/启动：**签名与 DMG 已验证**；DMG 内 App 版本 0.4.0/40，codesign deep strict 通过；实际启动见交付说明。
19. 新真实性/性能瓶颈：**已记录**；500k 夹具 RSS 含完整数组、UI 导出下拉曾不稳定（已改 Menu）、179k 真实长会话未压测。
20. 进入第五阶段基础：**具备**；范围模型、真实图表、可比性、4K 导出、测试与打包链路已打通；剩余为上述部分项与更长时间稳定性。

## 已知限制 / 不声称完成
- UI 自动化覆盖主流程（3/3 通过）但未逐项断言 12 个动作中的分段切换数值与拖拽后的轴范围；这两项由 GUI 观察验证。10/11 自动化验证导出面板、目标 Menu 选择与保存对话框入口，实际 4K PNG 由共用 renderer 的 CLI 生成并检查尺寸/内容。
- 500k 的 681 MB 是测试夹具内存，不是 App 常驻内存；真实 179k 长会话未测。
- 功率/温度曲线受数据源限制，样本中常为不可用；不生成伪曲线。
- 旧版 0 帧会话显示“旧版数据”，不做推测分析。
