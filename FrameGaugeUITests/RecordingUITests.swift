import XCTest

final class RecordingUITests: XCTestCase {
    @MainActor
    func testRecordingHistoryAndExport() throws {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        helper.arguments = ["45"]
        try helper.run()
        defer { if helper.isRunning { helper.terminate() } }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FrameGauge-UI-\(UUID().uuidString)")
        let app = XCUIApplication()
        app.launchEnvironment["FRAMEGAUGE_TEST_DATA_DIR"] = directory.path
        app.launch()
        defer { app.terminate() }

        let pid = app.textFields["手动 PID"]
        XCTAssertTrue(pid.waitForExistence(timeout: 10))
        pid.click()
        pid.typeText(String(helper.processIdentifier))
        app.buttons["选择 PID"].click()
        app.buttons["开始录制"].click()
        XCTAssertTrue(app.buttons["结束录制"].waitForExistence(timeout: 10))
        sleep(2)
        app.buttons["结束录制"].click()
        XCTAssertTrue(app.buttons["开始录制"].waitForExistence(timeout: 10))
        app.tabs["历史记录"].click()
        app.buttons["刷新"].click()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'sleep'")).firstMatch.waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'sleep'")).firstMatch.click()
        XCTAssertTrue(app.buttons["导出指标 CSV"].waitForExistence(timeout: 10))
        app.buttons["导出指标 CSV"].click()
        let save = app.dialogs.firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
    }
}
