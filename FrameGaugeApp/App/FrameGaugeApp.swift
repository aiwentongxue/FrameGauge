import SwiftUI

@main
struct FrameGaugeApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 940, minHeight: 610)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button(model.status.state == .recording ? "结束录制" : "开始录制") { Task { await model.toggleRecording() } }
            }
        }
    }
}
