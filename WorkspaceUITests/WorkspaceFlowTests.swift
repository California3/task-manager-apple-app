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

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    @MainActor
    private func openChat(_ sid: String = "sample") throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The HTTPS peer runs on the simulator host.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let address = app.textFields["Server URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 8))
        address.tap()
        address.typeText("https://127.0.0.1:18443/test-" + UUID().uuidString.prefix(8).lowercased())
        let token = app.secureTextFields["Optional access token"]
        token.tap()
        token.typeText("simulator-only")
        let connect = app.buttons["Connect"]
        if !connect.isHittable { app.swipeUp() }
        connect.tap()
        let session = app.descendants(matching: .any).matching(identifier: "chat-session-" + sid).firstMatch
        if !session.waitForExistence(timeout: 15) {
            let issue = app.staticTexts["server-connection-error"]
            XCTFail(issue.exists ? issue.label : "Session list did not show the requested conversation.")
        }
        session.tap()
        let ready = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Live channel ready")).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 15))
        return app
        #endif
    }

    @MainActor
    private func openControls(_ app: XCUIApplication) {
        app.buttons["Conversation actions"].tap()
        app.buttons["Session information"].tap()
        XCTAssertTrue(app.navigationBars["Session information"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func waitForValue(_ expected: String, in element: XCUIElement) {
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 12), .completed)
    }

    @MainActor
    func testConnectAndChatOverHTTPS() throws {
        let app = try openChat()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        let message = "Check " + UUID().uuidString.prefix(8)
        composer.tap()
        composer.typeText(message)
        app.buttons["chat-send"].tap()
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Received " + message)).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        XCTAssertFalse((composer.value as? String)?.contains(message) == true)
        app.terminate()
        app.launchArguments = []
        app.launch()
        let restored = app.descendants(matching: .any).matching(identifier: "chat-session-sample").firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 15))
        restored.tap()
        let next = "Restored " + UUID().uuidString.prefix(8)
        composer.tap()
        composer.typeText(next)
        app.buttons["chat-send"].tap()
        let restoredReply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Received " + next)).firstMatch
        XCTAssertTrue(restoredReply.waitForExistence(timeout: 15))
    }

    @MainActor
    func testModelUsageAndCompactPreserveDraft() throws {
        let app = try openChat()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        composer.tap()
        composer.typeText("Keep this draft")
        openControls(app)
        let picker = app.buttons["session-model-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 12))
        picker.tap()
        app.buttons["Harbor"].tap()
        app.switches["session-model-1m"].tap()
        app.buttons["session-model-apply"].tap()
        app.buttons["Confirm model change"].tap()
        let current = app.descendants(matching: .any).matching(identifier: "session-model-current").firstMatch
        waitForValue("harbor[1m]", in: current)
        let percent = app.descendants(matching: .any).matching(identifier: "session-context-used").firstMatch
        for _ in 0..<3 where !percent.isHittable { app.swipeUp() }
        waitForValue(0.25.formatted(.percent), in: percent)
        let compact = app.buttons["session-compact"]
        for _ in 0..<3 where !compact.isHittable { app.swipeDown() }
        compact.tap()
        app.buttons["Request compact"].tap()
        for _ in 0..<3 where !percent.isHittable { app.swipeUp() }
        waitForValue(0.05.formatted(.percent), in: percent)
        app.buttons["Done"].tap()
        XCTAssertEqual(composer.value as? String, "Keep this draft")
    }

    @MainActor
    func testControlActionsDisabledDuringReply() throws {
        let app = try openChat("working")
        openControls(app)
        let compact = app.buttons["session-compact"]
        XCTAssertTrue(compact.waitForExistence(timeout: 12))
        XCTAssertFalse(compact.isEnabled)
        XCTAssertFalse(app.switches["session-model-1m"].isEnabled)
        XCTAssertFalse(app.buttons["session-model-picker"].isEnabled)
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
