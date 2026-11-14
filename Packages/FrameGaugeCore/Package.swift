// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FrameGaugeCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "FrameGaugeCore", targets: ["FrameGaugeCore"]), .executable(name: "FrameGaugeProbe", targets: ["FrameGaugeProbe"]),
               .executable(name: "FrameGaugeHUDRelay", targets: ["FrameGaugeHUDRelay"])],
    targets: [
        .target(name: "FrameGaugeSystem", publicHeadersPath: "include", linkerSettings: [.linkedLibrary("proc"), .linkedFramework("IOKit")]),
        .target(name: "FrameGaugeCore", dependencies: ["FrameGaugeSystem"], linkerSettings: [.linkedLibrary("sqlite3"), .linkedFramework("CoreGraphics")]),
        .executableTarget(name: "FrameGaugeProbe", dependencies: ["FrameGaugeCore"]),
        .executableTarget(name: "FrameGaugeHUDRelay"),
        .testTarget(name: "FrameGaugeCoreTests", dependencies: ["FrameGaugeCore"], resources: [.copy("Fixtures/metal-window.json")])
    ]
)
