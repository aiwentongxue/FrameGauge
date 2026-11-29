import SwiftUI
import FrameGaugeCore

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 4) {
            if let warning = model.externalLogWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            TabView {
                DashboardView().tabItem { Label("录制", systemImage: "record.circle") }
                ConfigurationView().tabItem { Label("采集配置", systemImage: "slider.horizontal.3") }
                AnalyticsHistoryView().tabItem { Label("历史记录", systemImage: "clock.arrow.circlepath") }
                BenchmarkComparisonView().tabItem { Label("性能对比", systemImage: "chart.bar.xaxis") }
            }
        }
        .padding(16)
        .alert("FrameGauge", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("确定") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .confirmationDialog("受控启动并采集 Metal HUD", isPresented: Binding(
            get: { model.hudLaunchCandidate != nil },
            set: { if !$0 { model.hudLaunchCandidate = nil } }
        ), presenting: model.hudLaunchCandidate) { appURL in
            Button("启动并开始录制") { Task { await model.confirmHUDLaunch(appURL) } }
            Button("取消", role: .cancel) { model.hudLaunchCandidate = nil }
        } message: { appURL in
            Text("将为 \(appURL.lastPathComponent) 设置 MTL_HUD_ENABLED=1 和 MTL_HUD_LOG_ENABLED=1，并读取其 Metal HUD 日志。停止录制后 App 会继续运行。")
        }
        .confirmationDialog("附加 CrossOver Metal HUD 日志", isPresented: Binding(
            get: { model.hudLogCandidate != nil },
            set: { if !$0 { model.hudLogCandidate = nil } }
        ), presenting: model.hudLogCandidate) { attachment in
            Button(model.status.state == .recording ? "附加到当前录制" : "附加并开始录制") {
                Task { await model.confirmCrossOverHUDAttach(attachment) }
            }
            Button("取消", role: .cancel) { model.hudLogCandidate = nil }
        } message: { attachment in
            Text("只读追踪 \(attachment.url.lastPathComponent) 中与所选 PID 匹配的新 HUD 行；不会启动、结束或修改游戏。CrossOver 仍会自行写入日志，长时间运行前请留意磁盘空间，结束后在游戏内正常退出。")
        }
    }
}

private struct DashboardView: View {
    @EnvironmentObject var model: AppModel
    @State private var marker = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading) {
                    Text("FrameGauge").font(.largeTitle.bold())
                    Text("帧衡 · 游戏性能录制").foregroundStyle(.secondary)
                }
                Spacer()
                Text(stateText).font(.headline).foregroundStyle(model.status.state == .recording ? .red : .secondary)
                Text(elapsed).monospacedDigit().font(.title2)
            }
            GroupBox("目标游戏") {
                HStack {
                    Picker("运行中的应用", selection: $model.selected) {
                        Text("请选择").tag(Optional<ProcessIdentity>.none)
                        ForEach(model.processes) { process in
                            Text("\(process.name) · PID \(process.pid)").tag(Optional(process))
                        }
                    }.disabled(model.status.state == .recording)
                    .onChange(of: model.selected) { _, newValue in model.selectProcess(newValue) }
                    Button("刷新") { model.refreshProcesses() }
                    TextField("手动 PID", text: $model.manualPID).frame(width: 95)
                    Button("选择 PID") { model.chooseManualPID() }.disabled(model.status.state == .recording)
                    Button("受控启动 App…") { model.chooseAppForHUD() }.disabled(model.status.state == .recording)
                    Button("附加 HUD 日志…") { model.chooseCrossOverHUDLog() }
                        .disabled(model.selected == nil
                                  || model.status.state == .preparing
                                  || model.status.state == .stopping
                                  || (model.status.state == .recording && !model.selectedIsWine))
                }.padding(8)
                    .disabled(model.recordingCommandInProgress)
            }
            if let target = model.selected {
                Text("\(target.environment) · \(target.bundleID ?? "未识别 Bundle ID") · 版本 \(target.version ?? "未识别")")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let message = model.identityMessage {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            if model.selected != nil || model.gameIdentity != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("游戏身份 · 与运行进程分开")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    if let identity = model.gameIdentity {
                        Text(identity.summary).font(.callout)
                        Text("稳定标识：\(identity.key) · 来源：\(identity.source.title)")
                            .font(.caption2).foregroundStyle(.secondary)
                        if let bottle = identity.bottlePath { Text("Bottle：\(bottle)").font(.caption2).foregroundStyle(.secondary) }
                        HStack {
                            TextField("游戏名称", text: $model.identityNameDraft).frame(width: 200)
                            Button("确认名称") { model.confirmIdentityName() }
                                .disabled(model.identityNameDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    } else {
                        Text("选择进程后自动读取启动参数；无法唯一确定时可在此命名。").font(.caption).foregroundStyle(.secondary)
                    }
                    if let message = model.identityMessage { Text(message).font(.caption2).foregroundStyle(.secondary) }
                    if model.status.lateWriteAttempts > 0 {
                        Text("已拒绝 \(model.status.lateWriteAttempts) 次晚到写入").font(.caption2).foregroundStyle(.orange)
                    }
                }.padding(.vertical, 2)
            }
            HStack(spacing: 12) {
                Button {
                    Task { await model.toggleRecording() }
                } label: {
                    Label(model.status.state == .recording ? "结束录制" : "开始录制", systemImage: model.status.state == .recording ? "stop.fill" : "record.circle.fill")
                        .frame(minWidth: 120)
                }.buttonStyle(.borderedProminent)
                .tint(model.status.state == .recording ? .red : .blue)
                .disabled(model.recordingCommandInProgress || model.status.state == .preparing || model.status.state == .stopping)
                Text("已写入 \(model.status.sampleCount) 条样本").foregroundStyle(.secondary)
                Spacer()
                TextField("事件标记", text: $marker).frame(width: 180)
                    .focusEffectDisabled()
                Button("添加标记") { Task { await model.addMarker(marker); marker = "" } }.disabled(model.status.state != .recording)
            }
            GroupBox("逐帧 Present Interval · Metal HUD") {
                VStack(alignment: .leading, spacing: 7) {
                    if model.selectedIsWine {
                        if model.attachedHUDLog == nil, let suggested = model.suggestedHUDLog {
                            HStack(spacing: 8) {
                                Text("检测到正在写入 HUD 的日志：\(suggested.lastPathComponent)")
                                    .font(.caption)
                                Button(model.status.state == .recording ? "附加到当前录制" : "附加此日志") {
                                    model.attachSuggestedHUDLog()
                                }
                                .disabled(model.recordingCommandInProgress)
                            }
                        } else if model.attachedHUDLog == nil, let issue = model.hudLogIssue {
                            Text(issue)
                                .font(.caption).foregroundStyle(.orange)
                        } else if model.attachedHUDLog == nil {
                            Text("未发现当前 PID 可读的 HUD 日志。CrossOver 运行命令需勾选“创建日志文件”，并保留 MTL_HUD_ENABLED=1、MTL_HUD_LOG_ENABLED=1；仅设置环境变量不会产生可读日志。")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if let summary = model.hudReaderSummary {
                            Text(summary).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Text(model.status.frameStatus).font(.caption).foregroundStyle(.secondary)
                    if let analysis = model.status.frameAnalysis {
                        Text("统计范围：\(analysis.level.title) · 有效 \(analysis.eligibleFrames)/\(analysis.totalFrames) 帧 · 覆盖率 \(analysis.coverage.map { String(format: "%.1f%%", 100 * $0) } ?? "—") · 分段 \(analysis.segments.count)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let log = model.externalLogHealth {
                        Text("CrossOver 日志：\(ByteCountFormatter.string(fromByteCount: Int64(log.logicalBytes), countStyle: .binary)) · 磁盘占用 \(ByteCountFormatter.string(fromByteCount: Int64(log.allocatedBytes), countStyle: .binary)) · 增长 \(ByteCountFormatter.string(fromByteCount: Int64(log.growthBytesPerSecond), countStyle: .binary))/s · 卷剩余 \(ByteCountFormatter.string(fromByteCount: Int64(log.volumeFreeBytes), countStyle: .binary))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let warning = model.externalLogWarning { Text(warning).font(.caption).foregroundStyle(.orange) }
                    if let statistics = model.status.frameStatistics {
                        Text("来源：\(statistics.sourceID) · PID \(statistics.process.pid) · 图层 \(statistics.layerID ?? "未识别") · 批次 \(statistics.firstBatchTime.formatted(date: .omitted, time: .standard))–\(statistics.lastBatchTime.formatted(date: .omitted, time: .standard)) · \(statistics.precision.rawValue) · 有效帧")
                            .font(.caption2).foregroundStyle(.secondary)
                        HStack(spacing: 18) {
                            Text("平均 \(statistics.averageFPS.map { String(format: "%.1f", $0) } ?? "—") FPS")
                            Text("1% Low \(statistics.onePercentLowFPS.map { String(format: "%.1f", $0) } ?? "—")")
                            Text("0.1% Low \(statistics.pointOnePercentLowFPS.map { String(format: "%.1f", $0) } ?? "—")")
                            Text("有效 \(statistics.validCount) 帧")
                            Text("覆盖率 \(statistics.coverage.map { String(format: "%.1f%%", 100 * $0) } ?? "—")")
                        }.monospacedDigit()
                        if statistics.onePercentLowLowSample || statistics.pointOnePercentLowLowSample {
                            Text("尾部样本少于 10 帧，Low FPS 样本量较低").font(.caption).foregroundStyle(.orange)
                        }
                    }
                    HStack {
                        Text("连续长帧阈值")
                        TextField("ms", value: $model.longFrameThresholdMS, format: .number.precision(.fractionLength(2))).frame(width: 65)
                            .onChange(of: model.longFrameThresholdMS) { _, _ in model.updateLongFrameThreshold() }
                        Text("ms").foregroundStyle(.secondary)
                        TextField("场景名称", text: $model.sceneLabel).frame(width: 160)
                        Button(model.activeScene == nil ? "开始场景" : "结束场景") { Task { await model.toggleScene() } }
                            .disabled(model.status.state != .recording)
                        if let scene = model.activeScene { Text("当前：\(scene.label)").font(.caption) }
                    }
                    Text("逐帧日志只有批次时间，场景边界批次不参与分段统计；窗口 FPS 单独保存。")
                        .font(.caption2).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                ForEach([MetricID.systemCPU, .processCPU, .systemMemoryUsed, .processMemory, .gpuUtilization, .cpuPower, .gpuPower, .fps], id: \.self) { metric in
                    MetricCard(metric: metric, sample: model.status.latest.values.first { $0.metric == metric })
                }
            }
            Text("全部指标 · 按来源与设备分列").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(model.status.latest.values.sorted { $0.seriesID < $1.seriesID }) { sample in
                        HStack(alignment: .firstTextBaseline) {
                            Text(sample.metric.title).frame(width: 125, alignment: .leading)
                            Text(sample.scope).frame(width: 240, alignment: .leading).lineLimit(1)
                            Text(MetricCard.format(sample)).frame(width: 120, alignment: .trailing).monospacedDigit()
                            Text(sample.source).foregroundStyle(.secondary).lineLimit(1)
                            Text(sample.windowSeconds > 0 ? String(format: "%.1f 秒", sample.windowSeconds) : "即时")
                                .foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                        }.font(.caption).help(sample.reason ?? sample.boundary ?? sample.source)
                    }
                }
            }.frame(minHeight: 100)
            if let message = model.status.error { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            Text("监测值按原始来源和采样时间记录；缺少可验证来源的项目显示为不可用。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
    }
    private var stateText: String {
        switch model.status.state {
        case .idle: "待机"
        case .preparing: "准备中"
        case .recording: "● 录制中"
        case .stopping: "保存中"
        case .completed: "已完成"
        case .failed: "录制中断"
        }
    }
    private var elapsed: String {
        guard let session = model.status.session else { return "00:00" }
        let seconds = Int((session.endedAt ?? Date()).timeIntervalSince(session.startedAt))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

private struct MetricCard: View {
    let metric: MetricID
    let sample: MetricSample?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(metric.title).font(.subheadline).foregroundStyle(.secondary)
            Text(sample.map(Self.format) ?? "不可用").font(.title3.bold()).monospacedDigit()
            Text(sample?.scope ?? "尚无样本").font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        .help(sample.map { "\($0.source) · \($0.windowSeconds) 秒 · \($0.reason ?? $0.boundary ?? $0.validity.rawValue)" } ?? "尚无样本")
    }
    static func format(_ sample: MetricSample) -> String {
        sample.displayText
    }
}

private struct ConfigurationView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("采集配置").font(.largeTitle.bold())
                HStack {
                    Button("推荐配置") { model.configuration.enabled = Set(MetricID.allCases.filter { $0.defaultEnabled || (MetalPerformanceCollector.isAvailable && ($0 == .fps || $0 == .displayIntervalMean)) }); model.saveConfiguration() }
                    Button("全选可选指标") { model.configuration.enabled = Set(MetricID.allCases.filter { supported($0) }); model.saveConfiguration() }
                    Button("全不选") { model.configuration.enabled = []; model.saveConfiguration() }
                    Spacer()
                }
                HStack {
                    Text("CPU / 内存间隔")
                    Stepper("\(model.configuration.fastInterval, specifier: "%.1f") 秒", value: $model.configuration.fastInterval, in: 0.2...5, step: 0.1).frame(width: 170)
                    Text("电池 / 热状态间隔")
                    Stepper("\(model.configuration.slowInterval, specifier: "%.1f") 秒", value: $model.configuration.slowInterval, in: 1...10, step: 0.5).frame(width: 170)
                    Spacer()
                }
                TextField("测试场景与画质备注", text: $model.configuration.notes)
                GroupBox("测试条件 · 手动标注") {
                    VStack(spacing: 8) {
                        HStack {
                            TextField("游戏输出分辨率", text: $model.configuration.conditions.gameOutputResolution)
                            TextField("内部渲染分辨率", text: $model.configuration.conditions.internalRenderResolution)
                            TextField("图形后端", text: $model.configuration.conditions.graphicsBackend)
                        }
                        HStack {
                            TextField("MetalFX / FSR 等", text: $model.configuration.conditions.upscalingMode)
                            TextField("插帧模式", text: $model.configuration.conditions.frameGeneration)
                            TextField("画质预设", text: $model.configuration.conditions.qualityPreset)
                        }
                        Text("这些字段由用户标注，保存为手动来源；桌面显示器信息独立自动记录。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(8)
                }
                ForEach(["CPU", "GPU", "FPS", "电源", "内存", "磁盘", "网络"], id: \.self) { group in
                    GroupBox(group) {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 9) {
                            ForEach(MetricID.allCases.filter { $0.category == group }) { metric in
                                HStack {
                                    Toggle(metric.title, isOn: Binding(
                                        get: { model.configuration.enabled.contains(metric) },
                                        set: { enabled in
                                            if enabled { model.configuration.enabled.insert(metric) } else { model.configuration.enabled.remove(metric) }
                                            model.saveConfiguration()
                                        }))
                                    .disabled(!supported(metric) || model.status.state == .recording)
                                    if !metric.defaultEnabled && metric != .batteryPower { Image(systemName: "questionmark.circle").help("温度、频率、风扇与游戏网络采集默认关闭；缺少读数会记录为不可用") }
                                }
                            }
                        }.padding(8)
                    }
                }
                GroupBox("可选管理员采集") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("录制时采集 powermetrics 估计功率", isOn: $model.configuration.privilegedEnabled)
                            .onChange(of: model.configuration.privilegedEnabled) { _, _ in model.saveConfiguration() }
                        HStack {
                            Button("请求系统批准") { model.registerPrivilegedMode() }
                            Button("打开登录项设置") { model.openPrivilegedSettings() }
                            Button("刷新状态") { model.refreshPrivilegeStatus() }
                            Text(model.privilegedApproved ? "已批准" : "未批准").foregroundStyle(model.privilegedApproved ? .green : .secondary)
                        }
                        if let message = model.privilegedMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
                        Text("仅在你主动批准且开始录制后运行 powermetrics；拒绝授权不影响 CPU 和内存录制。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(8)
                }
                GroupBox("全局快捷键") {
                    HStack {
                        Toggle("⌘", isOn: $model.shortcutCommand)
                        Toggle("⌥", isOn: $model.shortcutOption)
                        Toggle("⌃", isOn: $model.shortcutControl)
                        Toggle("⇧", isOn: $model.shortcutShift)
                        TextField("字母", text: $model.shortcutKey).frame(width: 50)
                        Button("应用") { model.installHotkey() }
                        if let error = model.shortcutError { Text(error).foregroundStyle(.orange) }
                    }.padding(8)
                }
            }.padding(10)
        }
    }
    private func supported(_ metric: MetricID) -> Bool {
        metric.defaultEnabled || metric == .batteryPower ||
        [.cpuFrequency, .cpuEFrequency, .cpuPFrequency, .gpuFrequency, .cpuTemperature, .gpuTemperature, .fanRPM, .cpuSensorPower, .gpuSensorPower, .processNetworkReceived, .processNetworkSent].contains(metric) ||
        (MetalPerformanceCollector.isAvailable && (metric == .fps || metric == .displayIntervalMean)) ||
        (model.configuration.privilegedEnabled && (metric == .cpuPower || metric == .gpuPower))
    }
}
