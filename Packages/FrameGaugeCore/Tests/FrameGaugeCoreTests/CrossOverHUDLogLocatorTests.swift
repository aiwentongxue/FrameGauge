import XCTest
import Darwin
@testable import FrameGaugeCore

final class CrossOverHUDLogLocatorTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func target(pid: Int32) -> ProcessIdentity {
        ProcessIdentity(pid: pid, startMicroseconds: 1, name: "ZenlessZoneZero",
                        path: "/tmp/ZenlessZoneZero.exe", environment: "CrossOver (path heuristic)")
    }

    private func logLine(pid: Int32, thread: Int = 10) -> String {
        "2026-11-15 15:20:11.934 ZenlessZoneZero.exe[\(pid):\(thread)] metal-HUD: 0,1,2,16.67"
    }

    func testFindsRenamedLogContainingSelectedPID() throws {
        let url = directory.appendingPathComponent("zzz 2.cxlog")
        try ([logLine(pid: 42), logLine(pid: 42, thread: 11)].joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
        let found = CrossOverHUDLogLocator.activeLog(for: target(pid: 42), directory: directory, maxAge: 600)
        XCTAssertEqual(found?.lastPathComponent, "zzz 2.cxlog")
    }

    func testFindsLogWithOneFreshHUDLine() throws {
        let url = directory.appendingPathComponent("zzz.cxlog")
        try logLine(pid: 42).write(to: url, atomically: true, encoding: .utf8)
        let found = CrossOverHUDLogLocator.activeLog(for: target(pid: 42), directory: directory, maxAge: 600)
        XCTAssertEqual(found?.lastPathComponent, "zzz.cxlog")
    }

    func testIgnoresLogsForAnotherPID() throws {
        let url = directory.appendingPathComponent("yuanshen.cxlog")
        try ([logLine(pid: 7), logLine(pid: 7, thread: 11)].joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
        let found = CrossOverHUDLogLocator.activeLog(for: target(pid: 42), directory: directory, maxAge: 600)
        XCTAssertNil(found)
    }

    func testIgnoresStaleLog() throws {
        let url = directory.appendingPathComponent("zzz.cxlog")
        try ([logLine(pid: 42), logLine(pid: 42, thread: 11)].joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3_600)], ofItemAtPath: url.path)
        let found = CrossOverHUDLogLocator.activeLog(for: target(pid: 42), directory: directory, maxAge: 600)
        XCTAssertNil(found)
    }

    func testDetectsDeletedLogStillOpenByProcess() throws {
        let url = directory.appendingPathComponent("zzz 2.cxlog")
        try logLine(pid: 42).write(to: url, atomically: true, encoding: .utf8)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try FileManager.default.removeItem(at: url)

        let found = CrossOverHUDLogLocator.unlinkedLog(for: target(pid: getpid()))
        XCTAssertEqual(found?.lastPathComponent, "zzz 2.cxlog")
    }
}
