import XCTest
@testable import FrameGaugeCore

final class GameIdentityTests: XCTestCase {
    private var crossoverRoot: String { "/Users/tester/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/bin/wineloader" }
    private var genshinExe: String { "/Users/tester/Library/Application Support/CrossOver/Bottles/yuanshen/drive_c/Program Files/Genshin Impact/YuanShen.exe" }

    private func launch(prefix: String = "/Users/tester/Library/Application Support/CrossOver/Bottles/yuanshen",
                        exe: String? = nil) -> ProcessLaunchInfo {
        ProcessLaunchInfo(arguments: [crossoverRoot, exe ?? genshinExe], environment: ["WINEPREFIX": prefix])
    }

    private func wineProcess(pid: Int32 = 4242, name: String = "wineloader", start: UInt64 = 100) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startMicroseconds: start, name: name, path: crossoverRoot, environment: "CrossOver")
    }

    func testWineKeySurvivesPIDProcessNameAndBottleRelocation() {
        let first = GameIdentityResolver.resolve(process: wineProcess(), launch: launch(), bundleVersion: nil, backend: "D3DMetal")
        XCTAssertEqual(first.key, "wine:yuanshen:program files/genshin impact/yuanshen.exe")
        XCTAssertEqual(first.displayName, "YuanShen")
        XCTAssertEqual(first.confidence, .inferred)
        XCTAssertFalse(first.confirmedByUser)
        XCTAssertEqual(first.graphicsBackend, "D3DMetal")
        XCTAssertEqual(first.bottleName, "yuanshen")

        // Same bottle, different PID, process renamed by a wrapper.
        let renamed = GameIdentityResolver.resolve(process: wineProcess(pid: 9001, name: "ZFGameBrowser.exe", start: 777),
                                                   launch: launch(), bundleVersion: nil)
        XCTAssertEqual(renamed.key, first.key)
        XCTAssertEqual(renamed.windowsExecutable, first.windowsExecutable)
        XCTAssertEqual(renamed.bottleName, "yuanshen")

        // Bottle moved to another disk: same bottle name, different absolute path.
        let moved = GameIdentityResolver.resolve(process: wineProcess(),
                                                 launch: launch(prefix: "/Volumes/Games/Bottles/yuanshen"),
                                                 bundleVersion: nil)
        XCTAssertEqual(moved.key, first.key, "the key must not embed the bottle's absolute path")
        XCTAssertEqual(moved.bottlePath, "/Volumes/Games/Bottles/yuanshen")
    }

    func testTempLauncherCopyDoesNotBecomeTheStableKey() {
        let tempCopy = "/private/var/folders/aa/bb/T/winetemp-123-456-789-0/ZFGameBrowser.exe"
        let process = ProcessIdentity(pid: 20349, startMicroseconds: 9, name: "ZFGameBrowser.exe", path: tempCopy, environment: "CrossOver")
        let windowsPath = "A:\\Genshin Impact Game\\YuanShen.exe"
        let launch = ProcessLaunchInfo(arguments: ["/private/var/folders/aa/bb/T/winetemp-123-456-789-0/YuanShen.exe", windowsPath],
                                       environment: ["WINEPREFIX": "/Users/tester/Library/Application Support/CrossOver/Bottles/yuanshen"])
        let identity = GameIdentityResolver.resolve(process: process, launch: launch, bundleVersion: nil)
        XCTAssertFalse(identity.key.contains("winetemp"), "a temporary launcher path must not enter the key")
        XCTAssertTrue(identity.key.hasSuffix("a:\\genshin impact game\\yuanshen.exe"))
        XCTAssertEqual(identity.displayName, "YuanShen")
        XCTAssertEqual(identity.bottleName, "yuanshen")

        // The same Windows path from another copy must resolve identically.
        let otherTemp = "/private/var/folders/cc/dd/T/winetemp-999-888-777-0/YuanShen.exe"
        let relaunched = GameIdentityResolver.resolve(process: ProcessIdentity(pid: 40000, startMicroseconds: 10,
                                                                              name: "YuanShen.exe", path: otherTemp, environment: "CrossOver"),
                                                      launch: launch, bundleVersion: nil)
        XCTAssertEqual(relaunched.key, identity.key)
    }

    func testTwoBottlesWithTheSameExecutableStaySeparate() {
        let one = GameIdentityResolver.resolve(process: wineProcess(), launch: launch(), bundleVersion: nil)
        let two = GameIdentityResolver.resolve(process: wineProcess(pid: 5000),
                                               launch: launch(prefix: "/Users/tester/Bottles/yuanshen2"), bundleVersion: nil)
        XCTAssertNotEqual(one.key, two.key)
        XCTAssertEqual(two.bottleName, "yuanshen2")
    }

    func testNativeBundleKeyUsesBundleIdentifierAndFallsBackToPath() {
        let process = ProcessIdentity(pid: 66, startMicroseconds: 5, name: "Infinite Nikki", path: "/Applications/InfinityNikki.app/Contents/MacOS/InfinityNikki",
                                      bundleID: "com.papegames.infinitynikki", version: "1.0", environment: "native")
        let identity = GameIdentityResolver.resolve(process: process, launch: nil, bundleVersion: nil)
        XCTAssertEqual(identity.key, "mac:com.papegames.infinitynikki")
        XCTAssertEqual(identity.platform, "macos")
        XCTAssertEqual(identity.confidence, .verified)
        XCTAssertEqual(identity.source, .nativeBundle)

        let unknown = ProcessIdentity(pid: 67, startMicroseconds: 6, name: "Unknown", path: "/tmp/unknown", environment: "native")
        let fallback = GameIdentityResolver.resolve(process: unknown, launch: nil, bundleVersion: nil)
        XCTAssertEqual(fallback.key, "mac:/tmp/unknown")
        XCTAssertEqual(fallback.confidence, .unknown)
        XCTAssertEqual(fallback.source, .unresolved)
    }

    func testUserConfirmationRenamesWithoutChangingTheStableKey() {
        let inferred = GameIdentityResolver.resolve(process: wineProcess(), launch: launch(), bundleVersion: nil)
        let confirmed = inferred.renamed("原神")
        XCTAssertEqual(confirmed.key, inferred.key)
        XCTAssertEqual(confirmed.displayName, "原神")
        XCTAssertEqual(confirmed.confidence, .userConfirmed)
        XCTAssertTrue(confirmed.confirmedByUser)
        XCTAssertEqual(confirmed.source, .userConfirmed)
        XCTAssertTrue(confirmed.evidence.contains("Display name confirmed by user"))
        XCTAssertEqual(confirmed.renamed("   ").displayName, "原神", "blank names are ignored")
        let backend = confirmed.withBackend("D3DMetal")
        XCTAssertEqual(backend.key, confirmed.key)
        XCTAssertEqual(backend.displayName, "原神")
        XCTAssertEqual(backend.graphicsBackend, "D3DMetal")
    }

    func testIdentityCarriesNoProcessSpecificFields() {
        let identity = GameIdentityResolver.resolve(process: wineProcess(), launch: launch(), bundleVersion: nil)
        XCTAssertFalse(identity.key.contains("4242"))
        XCTAssertFalse(identity.summary.contains("4242"))
        XCTAssertTrue(identity.summary.contains("Bottle yuanshen"))
    }

    func testLegacySessionPayloadWithoutIdentityDecodesAsNil() throws {
        let process = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let record = SessionRecord(target: process, configuration: RecordingConfiguration(enabled: []))
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = try encoder.encode(record)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "gameIdentity")
        let stripped = try JSONSerialization.data(withJSONObject: object)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .millisecondsSince1970
        let decoded = try decoder.decode(SessionRecord.self, from: stripped)
        XCTAssertNil(decoded.gameIdentity)
        XCTAssertEqual(decoded.id, record.id)
    }

    func testExportsCarryStableGameIdentity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FrameGauge-Identity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try TelemetryStore(url: root.appendingPathComponent("telemetry.sqlite"))
        let process = try XCTUnwrap(ProcessCatalog.identity(pid: ProcessInfo.processInfo.processIdentifier))
        let identity = GameIdentityResolver.resolve(process: wineProcess(), launch: launch(), bundleVersion: nil).renamed("原神")
        var record = SessionRecord(target: process, configuration: RecordingConfiguration(enabled: []), gameIdentity: identity)
        record.state = .recording
        try await store.saveSession(record)
        let sample = MetricSample(sessionID: record.id, metric: .processCPU, value: 12, windowSeconds: 1,
                                  source: "ps", scope: "PID")
        try await store.append([sample])
        let batch = HUDFrameBatch(firstSequence: 1, intervalsMS: [16.67], gpuTimesMS: [1], threadTag: "1",
                                  fileOffset: 40, fileNumber: 1, ordinal: 1, logPath: "/tmp/a.cxlog",
                                  byteLength: 60, generation: 0)
        let evidence = HUDBatchEvidence(batch: batch, sessionID: record.id, sourceID: "hud", process: process)
        let frame = FrameSample(sessionID: record.id, sourceID: "hud", process: process, layerID: "main", epoch: 0,
                                sequence: 1, presentIntervalMS: 16.67, gpuTimeMS: 1, logBatchTime: Date(),
                                batchID: evidence.id, batchOrdinal: 1, logFileNumber: 1, logFileOffset: 40)
        try await store.appendHUDBatches([evidence])
        try await store.appendFrames([frame])
        record.state = .completed; record.endedAt = Date()
        try await store.saveSession(record)
        let metrics = root.appendingPathComponent("metrics.csv")
        let frames = root.appendingPathComponent("frames.csv")
        try await store.exportSamplesCSV(id: record.id, to: metrics)
        try await store.exportFramesCSV(id: record.id, to: frames)
        let metricText = try String(contentsOf: metrics, encoding: .utf8)
        let frameText = try String(contentsOf: frames, encoding: .utf8)
        XCTAssertTrue(metricText.contains("session_game_key,session_game_name"))
        XCTAssertTrue(metricText.contains(identity.key))
        XCTAssertTrue(metricText.contains("原神"))
        XCTAssertTrue(frameText.contains(identity.key))
        let json = root.appendingPathComponent("session.json")
        try await store.exportSessionJSON(id: record.id, to: json)
        let data = try Data(contentsOf: json)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertNotNil(object)
        let sessionObject = (object?["session"] as? [String: Any]) ?? object
        let gameObject = sessionObject?["gameIdentity"] as? [String: Any]
        XCTAssertEqual(gameObject?["key"] as? String, identity.key)
        XCTAssertEqual(gameObject?["displayName"] as? String, "原神")
        let reopened = try await store.snapshot(id: record.id)
        XCTAssertEqual(reopened.session.gameIdentity?.key, identity.key)
        XCTAssertEqual(reopened.session.gameIdentity?.displayName, "原神")
    }
}
