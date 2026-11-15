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
                HistoryView().tabItem { Label("历史记录", systemImage: "clock.arrow.circlepath") }
            }
        }
        .padding(16)
        .alert("FrameGauge", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("确定") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .confirmationDialog("受控启动并采集 Metal HUD", isPresented: Binding(
            get: { model.hudLaunchCandidate != nil },
            set: { if !$0 { model.hudLaunchCandidate = nil } }
        )) {
            Button("启动并开始录制") { Task { await model.confirmHUDLaunch() } }
            Button("取消", role: .cancel) { model.hudLaunchCandidate = nil }
        } message: {
            Text("将为 \(model.hudLaunchCandidate?.lastPathComponent ?? "所选 App") 设置 MTL_HUD_ENABLED=1 和 MTL_HUD_LOG_ENABLED=1，并读取其 Metal HUD 日志。停止录制后 App 会继续运行。")
        }
        .confirmationDialog("附加 CrossOver Metal HUD 日志", isPresented: Binding(
            get: { model.hudLogCandidate != nil },
            set: { if !$0 { model.hudLogCandidate = nil } }
        )) {
            Button(model.status.state == .recording ? "附加到当前录制" : "附加并开始录制") { Task { await model.confirmCrossOverHUDAttach() } }
            Button("取消", role: .cancel) { model.hudLogCandidate = nil }
        } message: {
            Text("只读追踪 \(model.hudLogCandidate?.lastPathComponent ?? "所选日志") 中与所选 PID 匹配的新 HUD 行；不会启动、结束或修改游戏。CrossOver 仍会自行写入日志，长时间运行前请留意磁盘空间，结束后在游戏内正常退出。")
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
                .disabled(model.status.state == .preparing || model.status.state == .stopping)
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
        guard sample.validity == .valid, let value = sample.value else { return "不可用" }
        if sample.unit == "B" { return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory) }
        if sample.unit == "B/s" { return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .binary) + "/s" }
        return String(format: "%.1f %@", value, sample.unit)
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

private struct HistoryView: View {
    @EnvironmentObject var model: AppModel
    @State private var selectedHistoryID: UUID?
    var body: some View {
        HStack(spacing: 15) {
            VStack(alignment: .leading) {
                HStack { Text("历史记录").font(.title.bold()); Spacer(); Button("刷新") { Task { await model.loadHistory() } } }
                List(model.sessions, selection: $selectedHistoryID) { session in
                    Button {
                        selectedHistoryID = session.id
                        Task { await model.openSession(session) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(session.gameIdentity?.displayName ?? session.target.name).font(.headline)
                            Text("\(session.startedAt.formatted()) · \(session.state.rawValue)").font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain).tag(session.id)
                }
                .onChange(of: selectedHistoryID) { _, id in
                    if let session = model.sessions.first(where: { $0.id == id }) {
                        Task { await model.openSession(session) }
                    }
                }
            }.frame(width: 300)
            Divider()
            if let snapshot = model.historySnapshot {
                VStack(alignment: .leading, spacing: 10) {
                    Text(snapshot.session.gameIdentity?.displayName ?? snapshot.session.target.name).font(.title2.bold())
                    Text("系统：\(snapshot.session.system) · \(snapshot.session.chip) · \(ByteCountFormatter.string(fromByteCount: Int64(snapshot.session.memoryBytes), countStyle: .memory))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("显示器桌面：\(snapshot.session.display) · 环境：\(snapshot.session.target.environment) · 游戏版本：\(snapshot.session.target.version ?? "未识别")")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("测试条件：\(snapshot.session.configuration.notes)").font(.caption)
                    Text("时长：\(Int((snapshot.session.endedAt ?? Date()).timeIntervalSince(snapshot.session.startedAt))) 秒 · 样本：\(snapshot.samples.count) · 标记：\(snapshot.markers.count) · 采集错误：\(snapshot.issues.count)")
                    if let identity = snapshot.session.gameIdentity {
                        Text("游戏身份：\(identity.displayName) · \(identity.windowsExecutable ?? identity.nativeBundleID ?? "—") · \(identity.bottleName.map { "Bottle \($0)" } ?? "—") · \(identity.graphicsBackend ?? "后端未识别") · \(identity.confidence.title)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("逐帧记录：\(snapshot.frames.count) · Metal HUD 日志批次精度 · 来源与窗口 FPS 分开")
                        .font(.caption).foregroundStyle(.secondary)
                    let analysis = snapshot.frameAnalysis
                    Text("逐帧等级：\(analysis.level.title) · 有效 \(analysis.eligibleFrames)/\(analysis.totalFrames) 帧 · 覆盖率 \(analysis.coverage.map { String(format: "%.1f%%", 100 * $0) } ?? "—") · 可信分段 \(analysis.segments.count)")
                        .font(.caption).foregroundStyle(.secondary)
                    if let frameStats = analysis.fullStatistics ?? analysis.segments.max(by: { $0.statistics.validCount < $1.statistics.validCount })?.statistics {
                        Text("来源：\(frameStats.sourceID) · PID \(frameStats.process.pid) · 图层 \(frameStats.layerID ?? "未识别") · 批次 \(frameStats.firstBatchTime.formatted())–\(frameStats.lastBatchTime.formatted()) · \(frameStats.precision.rawValue) · 有效帧")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text("平均 \(frameStats.averageFPS.map { String(format: "%.2f", $0) } ?? "—") FPS · 1% Low \(frameStats.onePercentLowFPS.map { String(format: "%.2f", $0) } ?? "—") · 0.1% Low \(frameStats.pointOnePercentLowFPS.map { String(format: "%.2f", $0) } ?? "—")")
                        Text("有效 \(frameStats.validCount) / 缺口 \(frameStats.missingSequenceCount) · 覆盖率 \(frameStats.coverage.map { String(format: "%.1f%%", 100 * $0) } ?? "—") · P50/P95/P99 \(frameStats.p50MS.map { String(format: "%.2f", $0) } ?? "—") / \(frameStats.p95MS.map { String(format: "%.2f", $0) } ?? "—") / \(frameStats.p99MS.map { String(format: "%.2f", $0) } ?? "—") ms")
                            .font(.caption)
                        Text("帧时间标准差 \(frameStats.standardDeviationMS.map { String(format: "%.2f", $0) } ?? "—") ms · GPU 平均 \(frameStats.meanGPUTimeMS.map { String(format: "%.2f", $0) } ?? "—") ms · 连续长帧最多 \(frameStats.maximumConsecutiveLongFrames)")
                            .font(.caption)
                        if frameStats.onePercentLowLowSample || frameStats.pointOnePercentLowLowSample {
                            Text("Low FPS 尾部少于 10 帧，低样本量").font(.caption).foregroundStyle(.orange)
                        }
                    } else {
                        Text("逐帧统计不可用：\(analysis.reason ?? "没有有效 HUD 帧")。已运行的 App 保留窗口 FPS。")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    ForEach(snapshot.scenes) { scene in
                        Text("场景 \(scene.label)：\(scene.endedAt == nil ? "未结束" : "仅有日志批次时间，无法可靠分配边界帧")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let reason = snapshot.session.stopReason { Text("结束原因：\(reason)").font(.caption) }
                    ForEach(snapshot.issues) { issue in Text("\(issue.source)：\(issue.message)").font(.caption).foregroundStyle(.orange) }
                    if let audit = model.auditSummary {
                        Text("元数据审计：\(audit)").font(.caption2).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("元数据审计") { Task { await model.auditSelectedSession() } }
                        Button("导出指标 CSV") { model.export("csv") }
                        Button("导出逐帧 CSV") { model.export("frames.csv") }
                        Button("导出 JSON") { model.export("json") }
                    }
                    Table(StatisticsEngine.calculate(snapshot.samples)) {
                        TableColumn("指标") { Text($0.metric.title) }
                        TableColumn("来源") { Text($0.source).lineLimit(1) }
                        TableColumn("范围") { Text($0.scope).lineLimit(1) }
                        TableColumn("平均") { Text($0.average.map { String(format: "%.2f", $0) } ?? "—") }
                        TableColumn("最小") { Text($0.minimum.map { String(format: "%.2f", $0) } ?? "—") }
                        TableColumn("最大") { Text($0.maximum.map { String(format: "%.2f", $0) } ?? "—") }
                        TableColumn("有效/缺失") { Text("\($0.validCount)/\($0.missingCount)") }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ContentUnavailableView("选择一条会话", systemImage: "chart.xyaxis.line")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.padding(10)
    }
}
