import AppKit
import Foundation
import FrameGaugeCore

struct HUDLogAttachment: Sendable {
    let url: URL
    let target: ProcessIdentity
}

@MainActor
final class AppModel: ObservableObject {
    @Published var processes: [ProcessIdentity] = []
    @Published var selected: ProcessIdentity?
    @Published var manualPID = ""
    @Published var configuration = RecordingConfiguration()
    @Published var status = RecordingStatus(state: .idle, session: nil, latest: [:], sampleCount: 0, error: nil)
    @Published var sessions: [SessionRecord] = []
    @Published var selectedSession: SessionRecord?
    @Published var historyItems: [SessionHistoryItem] = []
    @Published var historySnapshot: SessionSnapshot?
    private(set) var analyticsModel: AnalyticsModel?
    private(set) var comparisonModel: ComparisonModel?
    @Published var errorMessage: String?
    @Published var shortcutKey = "R"
    @Published var shortcutCommand = true
    @Published var shortcutOption = true
    @Published var shortcutControl = true
    @Published var shortcutShift = false
    @Published var shortcutError: String?
    @Published var privilegedApproved = false
    @Published var privilegedMessage: String?
    @Published var hudLaunchCandidate: URL?
    @Published var hudLogCandidate: HUDLogAttachment?
    @Published private(set) var recordingCommandInProgress = false
    @Published var suggestedHUDLog: URL?
    @Published var attachedHUDLog: URL?
    @Published var hudReaderSummary: String?
    @Published var hudLogIssue: String?
    @Published var sceneLabel = ""
    @Published var activeScene: SceneSegment?
    @Published var longFrameThresholdMS: Double = 33.33
    @Published var externalLogHealth: ExternalLogHealth?
    @Published var externalLogWarning: String?
    @Published var gameIdentity: GameIdentity?
    @Published var identityNameDraft = ""
    @Published var identityMessage: String?
    @Published var auditSummary: String?
    private var store: TelemetryStore?
    private var recorder: RecordingCoordinator?
    private var hudQueue: FrameIngestQueue?
    private var externalMonitorRun: UUID?
    private var timer: Timer?
    private let hotkey = GlobalHotkey()
    private let privileged = PrivilegedMetricsController()
    private let hudLauncher = HUDProcessLauncher()
    private let hudLogFollower = HUDLogFollower()
    private let externalLogMonitor = ExternalLogMonitor()
    private var hudIdentity: ProcessIdentity?
    private var hudGate: HUDBatchGate?
    private var powerTimer: Timer?
    private var lastHUDLogScan = Date.distantPast
    init() {
        let refresh = CGDisplayCopyDisplayMode(CGMainDisplayID())?.refreshRate ?? 0
        longFrameThresholdMS = 2_000 / (refresh > 0 ? refresh : 60)
        do {
            let databaseURL = ProcessInfo.processInfo.environment["FRAMEGAUGE_TEST_DATA_DIR"].map {
                URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("telemetry.sqlite")
            } ?? TelemetryStore.defaultURL()
            let newStore = try TelemetryStore(url: databaseURL)
            store = newStore
            let coordinator = RecordingCoordinator(store: newStore)
            recorder = coordinator
            hudQueue = Self.makeQueue(coordinator: coordinator)
            if let service = try? AnalyticsQueryService(url: databaseURL) {
                analyticsModel = AnalyticsModel(service: service, store: newStore)
                comparisonModel = ComparisonModel(service: service, store: newStore)
            }
        } catch { errorMessage = "无法打开录制数据库：\(error.localizedDescription)" }
        if let saved = UserDefaults.standard.data(forKey: "recordingConfiguration"), let decoded = try? JSONDecoder().decode(RecordingConfiguration.self, from: saved) { configuration = decoded }
        shortcutKey = UserDefaults.standard.string(forKey: "shortcutKey") ?? "R"
        if UserDefaults.standard.object(forKey: "shortcutCommand") != nil { shortcutCommand = UserDefaults.standard.bool(forKey: "shortcutCommand") }
        if UserDefaults.standard.object(forKey: "shortcutOption") != nil { shortcutOption = UserDefaults.standard.bool(forKey: "shortcutOption") }
        if UserDefaults.standard.object(forKey: "shortcutControl") != nil { shortcutControl = UserDefaults.standard.bool(forKey: "shortcutControl") }
        if UserDefaults.standard.object(forKey: "shortcutShift") != nil { shortcutShift = UserDefaults.standard.bool(forKey: "shortcutShift") }
        installHotkey()
        privilegedApproved = privileged.approved
        refreshProcesses()
        Task {
            try? await store?.recoverInterruptedSessions()
            await loadHistory()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refreshStatus() }
        }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.status.state != .recording else { return }
                self.refreshProcesses()
                self.refreshSuggestedHUDLog()
            }
        }
    }

    var selectedIsWine: Bool {
        guard let selected else { return false }
        return selected.environment.localizedCaseInsensitiveContains("CrossOver")
            || selected.environment.localizedCaseInsensitiveContains("Wine")
    }

    private static func makeQueue(coordinator: RecordingCoordinator) -> FrameIngestQueue {
        FrameIngestQueue { item in
            await coordinator.ingestHUD(item.batch, from: item.process, sourceID: item.sourceID)
        }
    }

    private func resetHUDQueue() {
        guard let recorder else { return }
        hudQueue?.close()
        hudQueue = Self.makeQueue(coordinator: recorder)
    }

    func refreshProcesses() {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        var identities = running.compactMap { app in
            ProcessCatalog.identity(pid: app.processIdentifier, name: app.localizedName, bundleID: app.bundleIdentifier)
        }
        // Wine games can disappear from the regular-app inventory when the
        // window is hidden. Keep the live selection visible in the picker.
        if let selected, ProcessCatalog.stillRunning(selected),
           !identities.contains(where: { $0.id == selected.id }) {
            identities.append(selected)
        }
        processes = identities.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if let selected, !ProcessCatalog.stillRunning(selected) {
            self.selected = nil
            gameIdentity = nil
            identityNameDraft = ""
            identityMessage = "游戏进程已退出，请重新选择或刷新列表。"
            suggestedHUDLog = nil
        }
    }

    func chooseManualPID() {
        guard let pid = Int32(manualPID), let identity = ProcessCatalog.identity(pid: pid) else { errorMessage = "该 PID 无法读取或进程已退出"; return }
        selected = identity
        resolveIdentity(for: identity)
    }

    func selectProcess(_ identity: ProcessIdentity?) {
        guard let identity else {
            selected = nil; gameIdentity = nil; identityNameDraft = ""; identityMessage = nil
            suggestedHUDLog = nil
            return
        }
        guard ProcessCatalog.stillRunning(identity) else {
            selected = nil; gameIdentity = nil; identityNameDraft = ""
            identityMessage = "该进程已经退出，选择已清除；请点击刷新后重新选择新的 PID。"
            suggestedHUDLog = nil
            return
        }
        selected = identity
        lastHUDLogScan = .distantPast
        // A popup selection otherwise hands focus to the next field, drawing a
        // blue focus ring around the event marker.
        DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
        resolveIdentity(for: identity)
    }

    func resolveIdentity(for process: ProcessIdentity) {
        gameIdentity = nil; identityMessage = "正在读取启动参数与容器信息"
        Task.detached { [weak self] in
            let identity = GameIdentityProbe.resolve(process: process, detectBackend: true)
            await MainActor.run { [weak self] in
                guard let self, self.selected?.id == process.id else { return }
                let named = self.applyingStoredName(to: identity)
                self.gameIdentity = named
                self.identityNameDraft = named.displayName
                self.identityMessage = named.confirmedByUser ? "已使用你确认的名称" : "自动识别；可在下方确认名称"
                self.refreshSuggestedHUDLog()
            }
        }
    }

    func confirmIdentityName() {
        guard let identity = gameIdentity else { return }
        let renamed = identity.renamed(identityNameDraft)
        gameIdentity = renamed
        var names = UserDefaults.standard.dictionary(forKey: "gameIdentityNames") as? [String: String] ?? [:]
        names[renamed.key] = renamed.displayName
        UserDefaults.standard.set(names, forKey: "gameIdentityNames")
        identityMessage = "已保存名称：\(renamed.displayName)"
    }

    private func applyingStoredName(to identity: GameIdentity) -> GameIdentity {
        let names = UserDefaults.standard.dictionary(forKey: "gameIdentityNames") as? [String: String] ?? [:]
        guard let name = names[identity.key], !name.isEmpty else { return identity }
        return identity.renamed(name)
    }

    private func resolvedIdentity(for process: ProcessIdentity) async -> GameIdentity {
        if let gameIdentity, selected?.id == process.id { return gameIdentity }
        return await Task.detached { GameIdentityProbe.resolve(process: process, detectBackend: true) }.value
    }

    func saveConfiguration() {
        if let data = try? JSONEncoder().encode(configuration) { UserDefaults.standard.set(data, forKey: "recordingConfiguration") }
    }

    func toggleRecording() async {
        guard !recordingCommandInProgress else { return }
        recordingCommandInProgress = true
        defer { recordingCommandInProgress = false }
        if status.state == .recording {
            powerTimer?.invalidate(); powerTimer = nil; privileged.stop()
            hudLauncher.stopReading()
            hudLogFollower.stopReading()
            attachedHUDLog = nil; hudReaderSummary = nil
            hudQueue?.close()
            await hudQueue?.drain()
            hudGate?.close(); hudGate = nil
            hudIdentity = nil
            if let scene = activeScene { try? await recorder?.endScene(scene); activeScene = nil }
            await recorder?.stop()
            await refreshStatus(); await loadHistory(); resetHUDQueue()
            lastHUDLogScan = .distantPast
            refreshSuggestedHUDLog()
            return
        }
        guard let selected else { errorMessage = "请先选择游戏进程"; return }
        guard ProcessCatalog.stillRunning(selected) else {
            self.selected = nil; gameIdentity = nil; identityNameDraft = ""
            identityMessage = "游戏进程已退出，请刷新列表后重新选择新的 PID。"
            errorMessage = "游戏进程已经退出，请刷新列表后重新选择新的 PID。"
            return
        }
        guard let recorder else { return }
        if selectedIsWine, let log = CrossOverHUDLogLocator.activeLog(for: selected) {
            await attachCrossOverHUD(HUDLogAttachment(url: log, target: selected))
            return
        }
        do {
            saveConfiguration()
            let identity = await resolvedIdentity(for: selected)
            gameIdentity = applyingStoredName(to: identity)
            await recorder.setLongFrameThreshold(longFrameThresholdMS)
            try await recorder.start(target: selected, configuration: configuration, gameIdentity: gameIdentity)
            await refreshStatus()
            await startPrivilegedSamplingIfConfigured()
        } catch RecordingError.targetMissing {
            self.selected = nil; gameIdentity = nil; identityNameDraft = ""
            identityMessage = "游戏进程已退出，请刷新列表后重新选择新的 PID。"
            errorMessage = "游戏进程已经退出，请刷新列表后重新选择新的 PID。"
        } catch { errorMessage = error.localizedDescription }
    }

    private func startPrivilegedSamplingIfConfigured() async {
        guard configuration.privilegedEnabled, let recorder else { return }
        if privileged.approved {
            privileged.start { @Sendable [weak self] issue in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let issue {
                        self.privilegedMessage = "管理员采集连接失败，已为后续录制关闭功耗采集。可在采集配置重新请求系统批准。"
                        self.configuration.privilegedEnabled = false
                        self.saveConfiguration()
                        await self.recorder?.markPowerUnavailable("管理员采集连接失败：\(issue)")
                    } else {
                        self.privilegedMessage = nil
                        self.beginPowerPolling()
                    }
                }
            }
        } else {
            privilegedMessage = "管理员采集未获系统批准，已关闭功耗采集；请在采集配置重新请求系统批准。"
            configuration.privilegedEnabled = false
            saveConfiguration()
            await recorder.markPowerUnavailable("管理员采集未获系统批准")
        }
    }

    func chooseAppForHUD() {
        guard !recordingCommandInProgress, status.state != .recording else { return }
        let panel = NSOpenPanel()
        panel.prompt = "选择 App"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.pathExtension.lowercased() == "app", Bundle(url: url) != nil else {
            errorMessage = "请选择 macOS App 包"; return
        }
        if isAppRunning(at: url) {
            errorMessage = "此 App 已运行。请在游戏内正常退出后重试受控启动；当前进程仍可使用窗口 FPS。"; return
        }
        hudLaunchCandidate = url
    }

    private func isAppRunning(at url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == path
        }
    }

    /// CrossOver may create `zzz.cxlog`, `zzz 2.cxlog` or another name. Only
    /// treat a recently written log that already contains HUD lines for this
    /// PID as the current run's log.
    func refreshSuggestedHUDLog() {
        guard let selected, selectedIsWine, attachedHUDLog == nil,
              status.state != .stopping else {
            suggestedHUDLog = nil
            hudLogIssue = nil
            return
        }
        let now = Date()
        guard now.timeIntervalSince(lastHUDLogScan) > 10 else { return }
        lastHUDLogScan = now
        if let log = CrossOverHUDLogLocator.activeLog(
            for: selected,
            directory: CrossOverHUDLogLocator.defaultDirectory(),
            now: now) {
            suggestedHUDLog = log
            hudLogIssue = nil
        } else {
            suggestedHUDLog = nil
            if let unlinked = CrossOverHUDLogLocator.unlinkedLog(for: selected) {
                hudLogIssue = "CrossOver 日志 \(unlinked.lastPathComponent) 已被删除，但游戏仍通过已打开的文件句柄写入。FrameGauge 无法按路径读取，磁盘空间也不会释放。请正常退出游戏后重新启动，让 CrossOver 生成新的 .cxlog。"
            } else {
                hudLogIssue = nil
            }
        }
    }

    func attachSuggestedHUDLog() {
        guard !recordingCommandInProgress, let suggestedHUDLog, let selected else { return }
        hudLogCandidate = HUDLogAttachment(url: suggestedHUDLog, target: selected)
    }

    func chooseCrossOverHUDLog() {
        guard !recordingCommandInProgress else { return }
        guard let selected, ProcessCatalog.stillRunning(selected) else {
            errorMessage = "请先选择正在运行的游戏 PID"; return
        }
        guard status.state != .recording || selectedIsWine else {
            errorMessage = "录制已在运行；只有 Wine/CrossOver 游戏可以在录制中附加外部 HUD 日志"; return
        }
        let panel = NSOpenPanel()
        panel.prompt = "选择 CrossOver 日志"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/CrossOver", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        hudLogCandidate = HUDLogAttachment(url: url, target: selected)
    }

    func confirmCrossOverHUDAttach(_ attachment: HUDLogAttachment) async {
        guard !recordingCommandInProgress else { return }
        recordingCommandInProgress = true
        defer { recordingCommandInProgress = false }
        await attachCrossOverHUD(attachment)
    }

    private func attachCrossOverHUD(_ attachment: HUDLogAttachment) async {
        let url = attachment.url
        let selected = attachment.target
        guard self.selected?.id == selected.id else {
            errorMessage = "目标进程已更改，请重新选择要附加的 HUD 日志。"
            return
        }
        guard let recorder, let queue = hudQueue else { return }
        guard ProcessCatalog.stillRunning(selected) else {
            errorMessage = "游戏进程已经退出，无法附加 HUD 日志。"
            return
        }
        let startedHere = status.state != .recording
        do {
            saveConfiguration()
            if startedHere {
                let identity = await resolvedIdentity(for: selected)
                gameIdentity = applyingStoredName(to: identity)
                await recorder.setLongFrameThreshold(longFrameThresholdMS)
                try await recorder.start(target: selected, configuration: configuration, expectsHUD: true, gameIdentity: gameIdentity)
            }
            hudLogFollower.stopReading()
            try hudLogFollower.start(logURL: url, target: selected, onBatch: { batch in
                queue.post(FrameIngestQueue.Item(batch: batch, process: selected,
                                                 sourceID: FrameStatisticsEngine.crossOverHUDSourceID))
            }, onIssue: { issue in
                Task { @MainActor [weak self] in
                    await self?.recorder?.recordCollectorIssue(issue, source: FrameStatisticsEngine.crossOverHUDSourceID)
                }
            })
            attachedHUDLog = url
            hudReaderSummary = "已附加 \(url.lastPathComponent)；从文件当前末尾开始读取"
            guard let sessionID = await recorder.status().session?.id else { throw StoreError.sessionMissing }
            externalLogMonitor.stop()
            externalLogHealth = nil; externalLogWarning = nil
            let run = UUID(); externalMonitorRun = run
            externalLogMonitor.start(url: url, target: selected, onReading: { [weak self] reading, save in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.externalLogHealth = reading
                    if save { await self.recorder?.ingestExternalLogHealth(reading, path: url.path, sessionID: sessionID, monitorRun: run) }
                    switch reading.alert {
                    case .normal: self.externalLogWarning = nil
                    case .warning: self.externalLogWarning = "CrossOver 日志已达警告线或持续快速增长，请关注剩余空间。"
                    case .critical: self.externalLogWarning = "CrossOver 日志接近 3 GiB 预算或磁盘空间不足，请准备正常退出游戏。"
                    case .stopRecording:
                        self.externalLogWarning = "已达 3 GiB 预算或剩余空间不足：FrameGauge 已停止录制。请在游戏内正常退出。"
                        if self.status.state == .recording { await self.toggleRecording() }
                    }
                }
            }, onIssue: { [weak self] issue in
                Task { @MainActor [weak self] in self?.externalLogWarning = issue }
            }, onExit: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.externalLogHealth = nil
                    self?.externalLogWarning = nil
                }
            })
            await refreshStatus()
            if startedHere { await startPrivilegedSamplingIfConfigured() }
            refreshSuggestedHUDLog()
        } catch {
            hudLogFollower.stopReading()
            attachedHUDLog = nil; hudReaderSummary = nil
            if startedHere {
                hudQueue?.close(); await hudQueue?.drain()
                await recorder.stop(reason: "HUD log attach failed")
                await refreshStatus()
                resetHUDQueue()
            }
            errorMessage = "附加 CrossOver HUD 日志失败：\(error.localizedDescription)"
        }
    }

    func confirmHUDLaunch(_ url: URL) async {
        guard !recordingCommandInProgress, status.state != .recording,
              let recorder, let queue = hudQueue else { return }
        guard !isAppRunning(at: url) else {
            errorMessage = "此 App 已运行。请在游戏内正常退出后重试受控启动。"
            return
        }
        recordingCommandInProgress = true
        defer { recordingCommandInProgress = false }
        hudGate?.close()
        let gate = HUDBatchGate()
        hudGate = gate
        do {
            saveConfiguration()
            let identity = try hudLauncher.launch(appURL: url, onBatch: { batch in
                gate.post(batch)
            }, onIssue: { [weak self] issue in
                Task { @MainActor [weak self] in
                    await self?.recorder?.recordCollectorIssue(issue, source: "Metal Performance HUD")
                }
            })
            hudIdentity = identity
            selected = identity
            let resolved = await Task.detached { GameIdentityProbe.resolve(process: identity, detectBackend: true) }.value
            gameIdentity = applyingStoredName(to: resolved)
            identityNameDraft = gameIdentity?.displayName ?? identity.name
            await recorder.setLongFrameThreshold(longFrameThresholdMS)
            try await recorder.start(target: identity, configuration: configuration, expectsHUD: true, gameIdentity: gameIdentity)
            gate.attach { batch in
                queue.post(FrameIngestQueue.Item(batch: batch, process: identity,
                                                 sourceID: FrameStatisticsEngine.hudSourceID))
            }
            await refreshStatus()
        } catch {
            hudLauncher.stopReading()
            hudGate?.close(); hudGate = nil
            hudIdentity = nil
            errorMessage = "受控启动失败：\(error.localizedDescription)"
        }
    }

    func toggleScene() async {
        guard let recorder else { return }
        do {
            if let scene = activeScene { try await recorder.endScene(scene); activeScene = nil }
            else { activeScene = try await recorder.startScene(sceneLabel); sceneLabel = "" }
        } catch { errorMessage = error.localizedDescription }
    }

    func updateLongFrameThreshold() {
        guard longFrameThresholdMS.isFinite && longFrameThresholdMS > 0 else { return }
        Task { await recorder?.setLongFrameThreshold(longFrameThresholdMS) }
    }

    func addMarker(_ note: String) async {
        do { try await recorder?.addMarker(note.isEmpty ? "事件" : note) }
        catch { errorMessage = error.localizedDescription }
    }

    func refreshStatus() async {
        if let recorder {
            let old = status.state
            status = await recorder.status()
            if old == .recording && status.state != .recording {
                powerTimer?.invalidate(); powerTimer = nil; privileged.stop()
                hudLauncher.stopReading()
                hudLogFollower.stopReading()
                attachedHUDLog = nil; hudReaderSummary = nil
                hudGate?.close(); hudGate = nil
                hudIdentity = nil
                lastHUDLogScan = .distantPast
                await loadHistory()
            } else if let attachedHUDLog {
                let reader = hudLogFollower.statistics()
                hudReaderSummary = reader.bytesRead == 0
                    ? "\(attachedHUDLog.lastPathComponent)：等待新日志行；请确认 CrossOver 已勾选“创建日志文件”"
                    : "\(attachedHUDLog.lastPathComponent)：已读 \(reader.bytesRead) 字节 · \(reader.batchesEmitted) 批次 · 损坏 \(reader.malformedLines) 行"
            }
        }
    }

    func loadHistory() async {
        guard let store else { return }
        do {
            sessions = try await store.sessions()
            if let analyticsModel {
                await analyticsModel.loadHistory()
                historyItems = analyticsModel.historyItems
            } else {
                historyItems = []
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func openSession(_ session: SessionRecord) async {
        selectedSession = session
        await analyticsModel?.open(sessionID: session.id)
        if let message = analyticsModel?.errorMessage { errorMessage = message }
    }

    func auditSelectedSession() async {
        guard let session = selectedSession, let recorder else { return }
        do { auditSummary = try await recorder.auditMetadata(sessionID: session.id).summary }
        catch { errorMessage = error.localizedDescription }
    }

    func export(_ kind: String, sessionID: UUID) {
        guard let store else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "FrameGauge-\(sessionID.uuidString).\(kind)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task.detached { [weak self] in
            do {
                if kind == "csv" { try await store.exportSamplesCSV(id: sessionID, to: url) }
                else if kind == "frames.csv" { try await store.exportFramesCSV(id: sessionID, to: url) }
                else { try await store.exportSessionJSON(id: sessionID, to: url) }
            } catch { await MainActor.run { self?.errorMessage = error.localizedDescription } }
        }
    }

    func installHotkey() {
        UserDefaults.standard.set(shortcutKey, forKey: "shortcutKey")
        UserDefaults.standard.set(shortcutCommand, forKey: "shortcutCommand")
        UserDefaults.standard.set(shortcutOption, forKey: "shortcutOption")
        UserDefaults.standard.set(shortcutControl, forKey: "shortcutControl")
        UserDefaults.standard.set(shortcutShift, forKey: "shortcutShift")
        shortcutError = hotkey.register(key: shortcutKey, command: shortcutCommand, option: shortcutOption, control: shortcutControl, shift: shortcutShift) { [weak self] in
            Task { @MainActor [weak self] in await self?.toggleRecording() }
        }
    }

    func registerPrivilegedMode() {
        do {
            try privileged.requestRegistration()
            privilegedApproved = privileged.approved
            privilegedMessage = privilegedApproved ? "管理员采集已获批准" : "请在系统设置的登录项中允许 FrameGauge 后重试"
        } catch { privilegedMessage = "注册失败：\(error.localizedDescription)" }
    }

    func openPrivilegedSettings() { privileged.openSettings() }
    func refreshPrivilegeStatus() { privilegedApproved = privileged.approved }

    private func beginPowerPolling() {
        powerTimer?.invalidate()
        powerTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.privileged.drain { @Sendable [weak self] readings, issue in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.privilegedMessage = issue
                        if let issue {
                            self.powerTimer?.invalidate(); self.powerTimer = nil; self.privileged.stop()
                            await self.recorder?.markPowerUnavailable(issue)
                        }
                        await self.recorder?.ingestPower(readings)
                    }
                }
            }
        }
    }
}
