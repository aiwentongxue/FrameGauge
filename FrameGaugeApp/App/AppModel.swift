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
    private var store: TelemetryStore?
    private var recorder: RecordingCoordinator?
    private var timer: Timer?
    private let hotkey = GlobalHotkey()
    private let privileged = PrivilegedMetricsController()
    private var powerTimer: Timer?
    init() {
        do {
            let newStore = try TelemetryStore(url: TelemetryStore.defaultURL())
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
            await recorder?.stop(); await refreshStatus(); await loadHistory(); return
        }
        guard let selected else { errorMessage = "请先选择游戏进程"; return }
        guard let recorder else { return }
        do {
            saveConfiguration()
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
        guard let snapshot = historySnapshot else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "FrameGauge-\(snapshot.session.id.uuidString).\(kind)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task.detached { [weak self] in
            do {
                if kind == "csv" { try SessionExporter.csv(snapshot).write(to: url, atomically: true, encoding: .utf8) }
                else { try SessionExporter.json(snapshot).write(to: url, options: .atomic) }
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
