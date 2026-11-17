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
        let refresh = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] '刷新' OR label CONTAINS[c] 'refresh'")).firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 10))
        refresh.click()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'sleep'")).firstMatch.waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'sleep'")).firstMatch.click()
        let exportMenu = app.menuButtons["导出数据"]
        XCTAssertTrue(exportMenu.waitForExistence(timeout: 15))
        exportMenu.click()
        let csvItem = app.menuItems["导出指标 CSV"]
        XCTAssertTrue(csvItem.waitForExistence(timeout: 10))
        csvItem.click()
        let save = app.dialogs.firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
    }
}
