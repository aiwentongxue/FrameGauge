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
    private nonisolated static func logXPCError(_ error: Error) {
        NSLog("FrameGauge powermetrics XPC: %@", error.localizedDescription)
    }
    private func remote(onError: (@Sendable (String) -> Void)? = nil) -> PowerMetricsXPC? {
        if connection == nil {
            let new = NSXPCConnection(machServiceName: "com.iven.framegauge.powermetrics", options: .privileged)
            new.remoteObjectInterface = NSXPCInterface(with: PowerMetricsXPC.self)
            new.resume(); connection = new
        }
        // NSXPC invokes this on its own queue. Keeping it explicitly nonisolated
        // avoids the Swift 6 MainActor assertion that crashed v0.3.3 on start.
        let handler: @Sendable (Error) -> Void = { error in
            Self.logXPCError(error)
            onError?("管理员采集连接失败：\(error.localizedDescription) 可在采集配置中重新请求系统批准。")
        }
        return connection?.remoteObjectProxyWithErrorHandler(handler) as? PowerMetricsXPC
    }
    func start(_ completion: @escaping @Sendable (String?) -> Void) {
        guard approved else { completion("管理员采集未获系统批准"); return }
        guard let remote = remote(onError: { message in completion(message) }) else {
            completion("管理员采集连接不可用"); return
        }
        remote.start { ok, message in
            DispatchQueue.main.async { completion(ok ? nil : (message ?? "powermetrics 未启动")) }
        }
    }
    func drain(_ completion: @escaping @Sendable ([PowerMetricReading], String?) -> Void) {
        guard let remote = remote(onError: { message in completion([], message) }) else {
            completion([], "管理员采集连接不可用"); return
        }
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
