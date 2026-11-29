import XCTest

final class AnalyticsUITests: XCTestCase {
    @MainActor
    func testAnalyticsDashboardChartsAndExportPanel() throws {
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }

        app.tabs["历史记录"].click()
        let sessionRow = app.buttons.matching(NSPredicate(format: "label CONTAINS '绝区零' AND label CONTAINS '5,531'")).firstMatch
        XCTAssertTrue(sessionRow.waitForExistence(timeout: 15), "真实 99 秒会话应出现在历史列表")
        sessionRow.click()

        XCTAssertTrue(app.buttons["导出图表与报告"].waitForExistence(timeout: 10), "详情页应加载并显示导出入口")
        XCTAssertTrue(app.staticTexts["性能摘要"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["平均 FPS"].exists, "指标卡应显示平均 FPS")
        XCTAssertTrue(app.menuButtons["analytics.scopeMenu"].exists, "应提供统计范围选择器")

        app.buttons["导出图表与报告"].click()
        XCTAssertTrue(app.buttons["export.confirm"].waitForExistence(timeout: 10), "导出面板应能打开")
        XCTAssertTrue(app.staticTexts["导出图表与报告"].exists)
        let targetMenu = app.menuButtons["export.target"]
        XCTAssertTrue(targetMenu.waitForExistence(timeout: 10), "导出内容菜单应可点击")
        targetMenu.click()
        let fpsItem = app.menuItems["FPS 曲线"]
        XCTAssertTrue(fpsItem.waitForExistence(timeout: 10), "导出内容菜单应列出 FPS 曲线")
        fpsItem.click()
        XCTAssertTrue(app.buttons["export.confirm"].exists, "选择导出内容后仍应可导出")
        let resolutionMenu = app.menuButtons["export.resolution"]
        resolutionMenu.click()
        let preset5K = app.menuItems["5120 × 2880 · 5K"]
        XCTAssertTrue(preset5K.waitForExistence(timeout: 10))
        preset5K.click()
        app.buttons["export.confirm"].click()
        let save = app.dialogs.firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        let filename = save.textFields["saveAsNameTextField"]
        XCTAssertTrue(filename.waitForExistence(timeout: 10))
        XCTAssertTrue((filename.value as? String)?.hasSuffix("-fps-5120x2880.png") == true,
                      "保存面板应收到按 5K 预设生成的 FPS 单图文件名")
        save.buttons["CancelButton"].click()
        app.buttons["关闭"].click()

        let detail = app.scrollViews.element(boundBy: 1)
        detail.swipeUp()
        detail.swipeUp()
        XCTAssertTrue(app.staticTexts["性能曲线"].waitForExistence(timeout: 10))
        let selectionToggle = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == '框选统计'")).firstMatch
        XCTAssertTrue(selectionToggle.waitForExistence(timeout: 10), "FPS/Frame Time 图应提供框选交互")
        XCTAssertTrue(app.radioButtons["重建相对时间"].exists, "帧曲线应支持相对时间 X 轴")
        XCTAssertTrue(app.staticTexts["硬件曲线"].exists)
        XCTAssertTrue(app.radioButtons["CPU"].exists)
        XCTAssertTrue(app.radioButtons["GPU"].exists)
    }

    @MainActor
    func testBenchmarkComparisonSelectionAndExportEntry() throws {
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }

        app.tabs["性能对比"].click()
        XCTAssertTrue(app.staticTexts["Benchmark 对比"].waitForExistence(timeout: 15))

        let boxes = app.checkBoxes
        XCTAssertTrue(boxes.element(boundBy: 1).waitForExistence(timeout: 15), "对比页应列出至少 4 条会话")
        for index in 0..<4 {
            boxes.element(boundBy: index).click()
        }
        XCTAssertTrue(app.staticTexts["指标柱状图"].waitForExistence(timeout: 15), "勾选 2–4 条后应生成对比")
        XCTAssertTrue(app.buttons["compare.export"].waitForExistence(timeout: 10), "应提供对比报告导出入口")
        XCTAssertTrue(app.staticTexts["排行与可比性"].exists || app.staticTexts["逐项对比"].exists,
                      "对比页应展示逐项表或可比性说明")

        app.buttons["compare.export"].click()
        let dialog = app.dialogs.firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 10), "点击导出应弹出保存面板")
        if app.buttons["取消"].exists { app.buttons["取消"].click() }
    }
}
