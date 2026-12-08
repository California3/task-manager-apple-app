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
    func testConnectAndChatOverHTTPS() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("This isolated HTTPS peer is local to the simulator host.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let address = app.textFields["Server URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 8))
        address.tap()
        address.typeText("https://127.0.0.1:18443")
        let token = app.secureTextFields["Optional access token"]
        token.tap()
        token.typeText("simulator-only")
        let connect = app.buttons["Connect"]
        if !connect.isHittable { app.swipeUp() }
        connect.tap()
        let session = app.descendants(matching: .any).matching(identifier: "chat-session-sample").firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 15))
        session.tap()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 8))
        let ready = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Live channel ready")).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 15))
        let message = "Check " + UUID().uuidString.prefix(8)
        composer.tap()
        composer.typeText(message)
        app.buttons["chat-send"].tap()
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Received " + message)).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        XCTAssertFalse((composer.value as? String)?.contains(message) == true)
        #endif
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
