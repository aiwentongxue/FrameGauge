import Foundation
import FrameGaugeCore
import ServiceManagement

@MainActor
final class PrivilegedMetricsController {
    private let service = SMAppService.daemon(plistName: "com.iven.framegauge.powermetrics.plist")
    private var connection: NSXPCConnection?
    var approved: Bool { service.status == .enabled }
    func requestRegistration() throws {
        if service.status != .enabled { try service.register() }
    }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
    private func remote() -> PowerMetricsXPC? {
        if connection == nil {
            let new = NSXPCConnection(machServiceName: "com.iven.framegauge.powermetrics", options: .privileged)
            new.remoteObjectInterface = NSXPCInterface(with: PowerMetricsXPC.self)
            new.resume(); connection = new
        }
        return connection?.remoteObjectProxyWithErrorHandler { error in
            NSLog("FrameGauge powermetrics XPC: %@", error.localizedDescription)
        } as? PowerMetricsXPC
    }
    func start(_ completion: @escaping (String?) -> Void) {
        guard approved, let remote = remote() else { completion("管理员采集未获系统批准"); return }
        remote.start { ok, message in
            DispatchQueue.main.async { completion(ok ? nil : (message ?? "powermetrics 未启动")) }
        }
    }
    func drain(_ completion: @escaping ([PowerMetricReading], String?) -> Void) {
        guard let remote = remote() else { completion([], "管理员采集连接不可用"); return }
        remote.drain { data, message in
            let values = (try? JSONDecoder().decode([PowerMetricReading].self, from: data)) ?? []
            DispatchQueue.main.async { completion(values, message) }
        }
    }
    func stop() {
        guard let connection else { return }
        (connection.remoteObjectProxy as? PowerMetricsXPC)?.stop {}
        connection.invalidate()
        self.connection = nil
    }
}
