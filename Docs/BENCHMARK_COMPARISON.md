# Benchmark 多次对比

## 入口
历史页勾选 2–4 条会话，进入“性能对比”。同一次对比必须使用同一指标定义；不同范围/来源会显示为不可比。

## 可比性
`BenchmarkComparisonEngine.compare` 输出：
- `ComparisonColumn`：会话、日期、默认 Scope、设备。
- `ComparisonRow`：指标、单位、各会话 `ComparisonCell`、`rankingAllowed`。
- `ConditionDifference` / 硬件差异。
- `warnings` 与 `notes`。

排名仅当以下全部一致时允许：
1. 指标 ID 与单位；
2. 数据来源（逐帧 / 窗口聚合）与 Scope 类型；
3. 样本量达到该指标的最低要求；
4. 数值可用，且不是低样本量尾部。

## 缺失与不可比
- 缺失值显示“—”，质量显示“不可用”，不填 0、不生成估计值。
- `windowAggregate` 只有窗口 FPS，1% Low / 0.1% Low / Frame Time 百分位一律不可用。
- `trustedSegments` 只代表分段，不代表完整会话；列头显示 `分段 #N`，警告中明确。
- 没有 `rankingAllowed` 的指标不显示“更优”或名次。

## 导出
`ComparisonReportPNGRenderer` 在 1600×900 设计尺寸布局，默认 3840×2160：
- 列头显示会话名、开始日期、Scope；
- 13 行指标、逐项质量、条件/硬件差异、全部 warnings 与 notes；
- 底部固定说明“排名仅在指标、单位、来源、统计范围与样本量完全一致时显示；缺失值不填 0”。

CLI 复现：
```bash
framegauge-report --db telemetry.sqlite \
  --sessions C698C0FD,C714CDC2,57864FE2,E5172355 \
  --theme dark --width 3840 \
  --out Docs/Phase4Artifacts/FrameGauge-4Sessions-Comparison-4K-Dark-final.png
```
