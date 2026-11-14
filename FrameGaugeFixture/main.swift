import AppKit
import MetalKit

final class Fixture: NSObject, NSApplicationDelegate, MTKViewDelegate {
    private var window: NSWindow!
    private var view: MTKView!
    private var queue: MTLCommandQueue!
    private var timer: DispatchSourceTimer?
    private var frame = 0
    private let fps = max(1, Int(ProcessInfo.processInfo.environment["FRAMEGAUGE_FIXTURE_FPS"] ?? "60") ?? 60)
    private let duration = max(2, Double(ProcessInfo.processInfo.environment["FRAMEGAUGE_FIXTURE_SECONDS"] ?? "20") ?? 20)
    private let logPath = ProcessInfo.processInfo.environment["FRAMEGAUGE_FIXTURE_LOG"]
    private let outputQueue = DispatchQueue(label: "framegauge.fixture.output")
    private var output = FileHandle.standardOutput

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let device = MTLCreateSystemDefaultDevice(), let commandQueue = device.makeCommandQueue() else {
            NSApp.terminate(nil); return
        }
        queue = commandQueue
        if let logPath {
            FileManager.default.createFile(atPath: logPath, contents: nil)
            output = FileHandle(forWritingAtPath: logPath) ?? .standardOutput
        }
        window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 480, height: 320),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "FrameGauge Metal frame fixture"
        view = MTKView(frame: window.contentView!.bounds, device: device)
        view.autoresizingMask = [.width, .height]
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0.1, green: 0.2, blue: 0.5, alpha: 1)
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.delegate = self
        window.contentView = view
        window.makeKeyAndOrderFront(nil)
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now(), repeating: .nanoseconds(Int(1_000_000_000 / fps)))
        source.setEventHandler { [weak self] in self?.view.draw() }
        source.resume()
        timer = source
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { NSApp.terminate(nil) }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        frame += 1
        if frame % 180 == 0 { Thread.sleep(forTimeInterval: 0.08) }
        guard let drawable = view.currentDrawable, let descriptor = view.currentRenderPassDescriptor,
              let commandBuffer = queue.makeCommandBuffer(), let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        let number = frame
        encoder.endEncoding()
        drawable.addPresentedHandler { [weak self] presented in
            guard let self else { return }
            let timestamp = presented.presentedTime
            self.outputQueue.async {
                let line = "\(number),\(timestamp)\n"
                self.output.write(line.data(using: .utf8)!)
            }
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

let app = NSApplication.shared
let fixture = Fixture()
app.delegate = fixture
app.setActivationPolicy(.regular)
app.run()
