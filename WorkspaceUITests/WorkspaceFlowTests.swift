import XCTest

final class WorkspaceFlowTests: XCTestCase {
    @MainActor
    private func openDemo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        app.buttons["Open Demo Workspace"].tap()
        return app
    }

    @MainActor
    func testSelectedTaskLogsSurviveRotation() {
        let app = openDemo()
        defer { XCUIDevice.shared.orientation = .portrait }

        app.staticTexts["Build weekly report"].firstMatch.tap()
        let progress = app.progressIndicators.firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let log = app.staticTexts["Generating the summary."]
        if !log.isHittable { app.swipeUp() }
        XCTAssertTrue(log.waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(log.waitForExistence(timeout: 5))
    }

    @MainActor
    func testCreateAndCompleteTodo() {
        let app = openDemo()
        defer { XCUIDevice.shared.orientation = .portrait }
        app.buttons["Todos"].firstMatch.tap()
        app.buttons["New Todo"].tap()
        let title = app.textFields["Title"]
        title.tap()
        title.typeText("Review demo task")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertEqual(title.value as? String, "Review demo task")
        app.buttons["Create"].tap()
        XCTAssertTrue(app.navigationBars["Todo Details"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Review demo task"].firstMatch.exists)
        let done = app.buttons["Mark Done"].firstMatch
        if !done.isHittable { app.swipeUp() }
        done.tap()
        app.buttons.matching(identifier: "Mark Done").allElementsBoundByIndex.last?.tap()
        XCTAssertTrue(app.staticTexts["Done"].firstMatch.waitForExistence(timeout: 5))
    }
}
