import AppKit
import Foundation
import FrameGaugeCore

@MainActor
final class AppModel: ObservableObject {
    @Published var processes: [ProcessIdentity] = []
    @Published var selected: ProcessIdentity?
    @Published var manualPID = ""
    @Published var configuration = RecordingConfiguration()
    @Published var status = RecordingStatus(state: .idle, session: nil, latest: [:], sampleCount: 0, error: nil)
    @Published var sessions: [SessionRecord] = []
    @Published var selectedSession: SessionRecord?
    @Published var historySnapshot: SessionSnapshot?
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
    @Published var hudLogCandidate: URL?
    @Published var sceneLabel = ""
    @Published var activeScene: SceneSegment?
    @Published var longFrameThresholdMS: Double = 33.33
    @Published var externalLogHealth: ExternalLogHealth?
    @Published var externalLogWarning: String?
    private var store: TelemetryStore?
    private var recorder: RecordingCoordinator?
    private var timer: Timer?
    private let hotkey = GlobalHotkey()
    private let privileged = PrivilegedMetricsController()
    private let hudLauncher = HUDProcessLauncher()
    private let hudLogFollower = HUDLogFollower()
    private let externalLogMonitor = ExternalLogMonitor()
    private var hudIdentity: ProcessIdentity?
    private var pendingHUDBatches: [HUDFrameBatch] = []
    private var hudReady = false
    private var powerTimer: Timer?
    init() {
        let refresh = CGDisplayCopyDisplayMode(CGMainDisplayID())?.refreshRate ?? 0
        longFrameThresholdMS = 2_000 / (refresh > 0 ? refresh : 60)
        do {
            let databaseURL = ProcessInfo.processInfo.environment["FRAMEGAUGE_TEST_DATA_DIR"].map {
                URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("telemetry.sqlite")
            } ?? TelemetryStore.defaultURL()
            let newStore = try TelemetryStore(url: databaseURL)
            store = newStore; recorder = RecordingCoordinator(store: newStore)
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
    }
    func refreshProcesses() {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        processes = running.compactMap { app in
            ProcessCatalog.identity(pid: app.processIdentifier, name: app.localizedName, bundleID: app.bundleIdentifier)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if let selected, !ProcessCatalog.stillRunning(selected) { self.selected = nil }
    }
    func chooseManualPID() {
        guard let pid = Int32(manualPID), let identity = ProcessCatalog.identity(pid: pid) else { errorMessage = "该 PID 无法读取或进程已退出"; return }
        selected = identity
    }
    func saveConfiguration() {
        if let data = try? JSONEncoder().encode(configuration) { UserDefaults.standard.set(data, forKey: "recordingConfiguration") }
    }
    func toggleRecording() async {
        if status.state == .recording {
            powerTimer?.invalidate(); powerTimer = nil; privileged.stop()
            hudLauncher.stopReading()
            hudLogFollower.stopReading()
            hudIdentity = nil
            hudReady = false; pendingHUDBatches = []
            // stopReading performs one final synchronous poll. Its callbacks
            // enqueue MainActor work, so let that work reach the recorder before
            // closing the session.
            try? await Task.sleep(for: .milliseconds(250))
            if let scene = activeScene { try? await recorder?.endScene(scene); activeScene = nil }
            await recorder?.stop(); await refreshStatus(); await loadHistory(); return
        }
        guard let selected else { errorMessage = "请先选择游戏进程"; return }
        guard let recorder else { return }
        do {
            saveConfiguration()
            await recorder.setLongFrameThreshold(longFrameThresholdMS)
            try await recorder.start(target: selected, configuration: configuration)
            await refreshStatus()
            if configuration.privilegedEnabled {
                if privileged.approved {
                    privileged.start { [weak self] issue in
                        guard let self else { return }
                        self.privilegedMessage = issue
                        if let issue { Task { await self.recorder?.markPowerUnavailable(issue) } }
                        else { self.beginPowerPolling() }
                    }
                } else {
                    let issue = "管理员采集未获系统批准"
                    privilegedMessage = issue
                    await recorder.markPowerUnavailable(issue)
                }
            }
        } catch { errorMessage = error.localizedDescription }
    }
    func chooseAppForHUD() {
        guard status.state != .recording else { return }
        let panel = NSOpenPanel()
        panel.prompt = "选择 App"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.pathExtension.lowercased() == "app", Bundle(url: url) != nil else {
            errorMessage = "请选择 macOS App 包"; return
        }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.standardizedFileURL == url.standardizedFileURL }) {
            errorMessage = "此 App 已运行。请在游戏内正常退出后重试受控启动；当前进程仍可使用窗口 FPS。"; return
        }
        hudLaunchCandidate = url
    }
    func chooseCrossOverHUDLog() {
        guard status.state != .recording, let selected, ProcessCatalog.stillRunning(selected) else {
            errorMessage = "请先选择正在运行的游戏 PID"; return
        }
        let panel = NSOpenPanel()
        panel.prompt = "选择 CrossOver 日志"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/CrossOver", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        hudLogCandidate = url
    }
    func confirmCrossOverHUDAttach() async {
        guard let url = hudLogCandidate, let selected, let recorder else { return }
        hudLogCandidate = nil
        do {
            saveConfiguration()
            await recorder.setLongFrameThreshold(longFrameThresholdMS)
            try await recorder.start(target: selected, configuration: configuration, expectsHUD: true)
            try hudLogFollower.start(logURL: url, target: selected, onBatch: { [weak self] batch in
                Task { @MainActor [weak self] in
                    await self?.recorder?.ingestHUD(batch, from: selected,
                                                    sourceID: FrameStatisticsEngine.crossOverHUDSourceID)
                }
            }, onIssue: { [weak self] issue in
                Task { @MainActor [weak self] in
                    await self?.recorder?.recordCollectorIssue(issue, source: FrameStatisticsEngine.crossOverHUDSourceID)
                }
            })
            guard let sessionID = await recorder.status().session?.id else { throw StoreError.sessionMissing }
            externalLogHealth = nil; externalLogWarning = nil
            externalLogMonitor.start(url: url, target: selected, onReading: { [weak self] reading, save in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.externalLogHealth = reading
                    if save { try? await self.store?.append(reading.samples(sessionID: sessionID, path: url.path)) }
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
        } catch {
            hudLogFollower.stopReading()
            await recorder.stop(reason: "HUD log attach failed")
            await refreshStatus()
            errorMessage = "附加 CrossOver HUD 日志失败：\(error.localizedDescription)"
        }
    }
    func confirmHUDLaunch() async {
        guard let url = hudLaunchCandidate, let recorder else { return }
        hudLaunchCandidate = nil
        hudReady = false; pendingHUDBatches = []
        do {
            saveConfiguration()
            let identity = try hudLauncher.launch(appURL: url, onBatch: { [weak self] batch in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.hudReady, let identity = self.hudIdentity {
                        await self.recorder?.ingestHUD(batch, from: identity)
                    } else {
                        self.pendingHUDBatches.append(batch)
                    }
                }
            }, onIssue: { [weak self] issue in
                Task { @MainActor [weak self] in
                    await self?.recorder?.recordCollectorIssue(issue, source: "Metal Performance HUD")
                }
            })
            hudIdentity = identity
            selected = identity
            await recorder.setLongFrameThreshold(longFrameThresholdMS)
            try await recorder.start(target: identity, configuration: configuration, expectsHUD: true)
            while !pendingHUDBatches.isEmpty {
                let batch = pendingHUDBatches.removeFirst()
                await recorder.ingestHUD(batch, from: identity)
            }
            hudReady = true
            await refreshStatus()
        } catch {
            hudLauncher.stopReading()
            hudIdentity = nil
            hudReady = false; pendingHUDBatches = []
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
                hudIdentity = nil; hudReady = false; pendingHUDBatches = []
                await loadHistory()
            }
        }
    }
    func loadHistory() async {
        guard let store else { return }
        do { sessions = try await store.sessions() }
        catch { errorMessage = error.localizedDescription }
    }
    func openSession(_ session: SessionRecord) async {
        selectedSession = session
        do { historySnapshot = try await store?.snapshot(id: session.id) }
        catch { errorMessage = error.localizedDescription }
    }
    func export(_ kind: String) {
        guard let snapshot = historySnapshot, let store else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "FrameGauge-\(snapshot.session.id.uuidString).\(kind)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task.detached { [weak self] in
            do {
                if kind == "csv" { try await store.exportSamplesCSV(id: snapshot.session.id, to: url) }
                else if kind == "frames.csv" { try await store.exportFramesCSV(id: snapshot.session.id, to: url) }
                else { try await store.exportSessionJSON(id: snapshot.session.id, to: url) }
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
                self.privileged.drain { [weak self] readings, issue in
                    guard let self else { return }
                    self.privilegedMessage = issue
                    if let issue {
                        self.powerTimer?.invalidate(); self.powerTimer = nil; self.privileged.stop()
                        Task { await self.recorder?.markPowerUnavailable(issue) }
                    }
                    Task { await self.recorder?.ingestPower(readings) }
                }
            }
        }
    }
}
