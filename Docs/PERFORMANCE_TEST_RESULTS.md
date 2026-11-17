# 第四阶段性能测试结果

环境：macOS 27.3 / Xcode 27.2 / Swift 6.4.2 / arm64（Apple M2 Max, 32 GB）。
测试文件：`Packages/FrameGaugeCore/Tests/FrameGaugeCoreTests/AnalyticsPerformanceTests.swift`。
默认跳过，只有 `FRAMEGAUGE_PERF_TEST=1` 才运行；数据写入临时 SQLite，绝不写入用户历史库。

## 命令
```bash
cd Packages/FrameGaugeCore
FRAMEGAUGE_PERF_TEST=1 swift test --filter AnalyticsPerformanceTests
```

## 夹具结构
- 10,000 / 100,000 / 500,000 帧。
- 60 fps 使用 16.67 ms；100,000 帧用 8.33 ms 模拟 120 fps。
- 每 997 帧插入一个 40 ms 长帧；每 100 个批次制造序号跳变，触发 gap/trusted segment。
- 硬件样本：3 个序列（processCPU 0.5 s、gpuUtilization 1 s、processMemory 2 s），10k/100k 为 600 条，500k 为 3,000 条。
- 流程：临时 SQLite → `FrameAnalyzer` → `finalizeSession` → `AnalyticsQueryService.analytics` → `frameChart(maxPoints:1600)` → `metricChartSeries`。
- 断言：图表点 ≤ 1603，且非空。

## 结果（2026-11-17 实测，单次运行）
| 帧数 | generate | append | analyze | query | chart | 峰值 RSS | points | runs | level |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10k | 0.01s | 0.14s | 0.09s | 0.01s | 0.14s | 73 MB | 467 | 1 | completeFrames |
| 100k | 0.06s | 1.34s | 0.90s | 0.01s | 1.65s | 190 MB | 559 | 1 | completeFrames |
| 500k | 0.30s | 9.03s | 4.01s | 0.07s | 3.07s | 681 MB | 559 | 1 | trustedSegments |

硬件：10k/100k `600 samples → 3 series`，500k `3000 samples → 3 series`；`metricChartSeries` 查询 0.00 / 0.00 / 0.02 s。

总测试耗时 20.899 s（含 3 个夹具的生成、写库、分析、查询、图表）。

## 如何解读 RSS
- 681 MB 是**测试进程**峰值，包含完整 500k `[FrameSample]` 数组和 Swift 测试对象；不是 App 查看历史时的常驻内存。
- App 的查询路径按 `StatisticsScope` 读取并由 Core 降采样到 ≤1600 点；不会把 500k 帧全部装入视图。
- 因此该数字不能直接作为 App 内存占用承诺，也不能隐藏为“App 只用了 681 MB”。Docs 与验收中明确标注夹具口径。

## 结论
- 10k 浏览器量级 <1 s；100k 约 4 s；500k 约 14.8 s 端到端（不含测试对象释放）。
- 500k 夹具落入 `trustedSegments`，证明大数据量下不会冒充完整会话。
- 图表点数稳定在 467–559，远低于 1600 上限。
- 未测：真实 179k 帧长会话、连续多次导出、长时间缩放平移的内存稳定性；这些列为后续观察项，不声称已完成。

## 4K 导出
与性能夹具同一套 Core 模型，使用真实 99 s 会话（C698C0FD）：
- 3840×2160 完整报告：0.334 s（暗）/ 0.311 s（亮）。
- 单图 FPS：0.252 s；Frame Time：0.256 s。
- 4 会话对比：13 行、2 条不可比 warning。详见 `Docs/Phase4Artifacts/`。
