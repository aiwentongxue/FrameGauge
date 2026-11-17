# 第四阶段 4K 样例

全部 PNG 为 3840×2160，由 `FrameGaugeReportCLI` 使用与 App 相同的 `ReportPNGRenderer` / `ChartExportService` / `ComparisonReportPNGRenderer` 直接渲染，不是截图放大。

| 文件 | 内容 | 数据来源 |
|---|---|---|
| `FrameGauge-ZZZ-99s-Report-4K-Dark-v6.png` | 暗色完整报告（8 KPI、条件、范围、质量、6 图、可复现性） | 绝区零 99s `C698C0FD`，默认分段 #18，531 合格帧 |
| `FrameGauge-ZZZ-99s-Report-4K-Light-v3.png` | 亮色完整报告 | 同上 |
| `FrameGauge-ZZZ-99s-FPS-4K-Dark-v3.png` | FPS 单图，header 统计行，无图内平均标注 | 同上 |
| `FrameGauge-ZZZ-99s-FrameTime-4K-Light-v3.png` | Frame Time 单图，阈值/缺口 | 同上 |
| `FrameGauge-4Sessions-Comparison-4K-Dark-final.png` | 4 会话对比，13 行、2 warnings | `C698C0FD,C714CDC2,57864FE2,E5172355` |
| `FrameGauge-4Sessions-Comparison.json` | 对比 JSON 摘要（4 列/13 行/2 warnings） | 同一 CLI 运行 |

`C714CDC2` 仅窗口 FPS，因此对比表中 1% Low / 0.1% Low / Frame Time 百分位为“—”，不参与排名。99s 会话的 0.1% Low 只有约 0.5 个样本，表中标注“样本量少”，不显示名次。

复现命令见 `Docs/REPORT_EXPORT.md` 与 `Docs/BENCHMARK_COMPARISON.md`。真实主库与游戏原始数据不随源码包分发；仓库 `Samples/` 中的原神十分钟样本只用于本地真实数据测试。
