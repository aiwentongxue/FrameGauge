# 4K 图表与报告导出

## 渲染方式
- 设计画布 1600×900；`ImageRenderer.proposedSize = 1600×900`。
- `renderer.scale = targetWidth / 1600`，直接输出 1920/2560/3840 或自定义宽度（1280–7680），不是截图放大。
- 单图与完整报告都先做 SwiftUI 布局，再由 AppKit PNG 编码。
- 所有文本显式设置前景色，避免 `ImageRenderer` 默认 label 样式在深色背景下出现顶部渐变/裁切。

## 单图
`ChartExportService` 支持：
- FPS、Frame Time、CPU/GPU 占用、功率、内存、窗口 FPS。
- Dark/Light 主题、16:9、目标宽度。
- header 统计行显示平均 / 1% Low / 样本量或平均 / P95 / P99；
- 图内不再重复平均标注，只保留长帧阈值与缺口虚线。

## 完整报告
`ReportPNGRenderer` 输出：
- 游戏、日期、Scope、芯片、macOS、运行环境、图形后端、内存；
- 8 个 KPI（平均 FPS、1%/0.1% Low、平均/P95/P99 Frame Time、GPU Frame Time、有效帧）；
- 测试条件、统计边界、数据来源、质量、Low FPS 样本量、测量限制；
- 右侧按可用性选择 FPS、Frame Time、CPU、GPU、功率、内存曲线；
- 报告说明与可复现性（会话 ID 前缀、只读原始记录、不外推）；
- 固定 footer：数据可审计、缺失值不填 0、不插值。

报告 builder 的显式 `scope:statistics:` 重载保证报告数值与 UI 当前范围一致；报告 header 始终写统计范围与范围详情。

## CLI
`FrameGaugeReportCLI` 与 App 共用 renderer，绕过 UI 下拉框，便于自动化与回归：
```bash
framegauge-report --db "$HOME/Library/Application Support/com.iven.framegauge/telemetry.sqlite" \
  --session C698C0FD --theme dark --width 3840 --mode report \
  --out Docs/Phase4Artifacts/FrameGauge-ZZZ-99s-Report-4K-Dark-v6.png
```
`--mode fps|frameTime|utilization|power|memory|windowFPS`；`--sessions` 生成 2–4 会话对比。

## 实测
- 99s 分段暗色报告：load 0.123s / render 0.211s / total 0.334s（3840×2160）。
- 亮色报告：load 0.107s / render 0.204s / total 0.311s。
- FPS 单图：total 0.252s；Frame Time 单图：total 0.256s。
- 输出文件均为 3840×2160 PNG。

## UI 导出
`ExportPanelView` 使用可点击的 `Menu` 行（导出内容/主题/分辨率），底部“导出”打开 NSSavePanel。UI 下方选择器此前在自动化点击下不稳定，已改成 `Menu`；实际 4K 文件由 CLI 生成并验收。
