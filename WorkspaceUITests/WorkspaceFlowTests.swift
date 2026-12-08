import XCTest
import UIKit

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
        enterChat(sid, in: app)
        return app
        #endif
    }

    @MainActor
    private func enterChat(_ sid: String, in app: XCUIApplication) {
        let row = app.buttons["chat-session-" + sid]
        let declineSave = app.sheets["Save Password?"].buttons["Not Now"]
        let connectionError = app.staticTexts["server-connection-error"]
        let actions = app.buttons["Conversation actions"]
        let deadline = Date.now.addingTimeInterval(90)
        // On a cold simulator the list can appear before the system's password sheet.
        repeat {
            if declineSave.exists, declineSave.isHittable {
                declineSave.tap()
            } else if connectionError.exists {
                XCTFail(connectionError.label)
                return
            } else if row.waitForExistence(timeout: 2), row.isHittable {
                row.tap()
                if actions.waitForExistence(timeout: 3) {
                    let live = app.descendants(matching: .any)
                        .matching(NSPredicate(format: "label CONTAINS %@", "Live channel ready")).firstMatch
                    XCTAssertTrue(live.waitForExistence(timeout: 15), "The chat opened without a live reply channel.")
                    return
                }
            }
        } while Date.now < deadline
        XCTFail("Could not enter chat \(sid). Row exists: \(row.exists), hittable: \(row.exists && row.isHittable).")
    }

    @MainActor
    private func openControls(_ app: XCUIApplication) {
        app.buttons["Conversation actions"].tap()
        app.buttons["Session information"].tap()
        XCTAssertTrue(app.navigationBars["Session information"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func waitForValue(_ expected: String, in element: XCUIElement,
                              file: StaticString = #filePath, line: UInt = #line) {
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 12), .completed,
                       "Expected \(expected), read \(String(describing: element.value))", file: file, line: line)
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
        enterChat("sample", in: app)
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
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        let picker = app.buttons["session-model-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 12))
        picker.tap()
        app.buttons["Harbor"].tap()
        let contextRow = app.switches["session-model-1m"]
        let innerSwitch = contextRow.switches.firstMatch
        let contextSwitch = innerSwitch.exists ? innerSwitch : contextRow
        XCTAssertTrue(contextSwitch.isEnabled)
        contextSwitch.tap()
        waitForValue("1", in: contextSwitch)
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
    func testPinAndRevealOlderMessage() throws {
        let app = try openChat()
        let turn = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "chat-turn-", "Ready for a message")
        ).firstMatch
        turn.press(forDuration: 1)
        app.buttons["Pin message"].tap()
        let marked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Pinned"), object: turn)
        XCTAssertEqual(XCTWaiter.wait(for: [marked], timeout: 10), .completed)
        app.buttons["Conversation actions"].tap()
        app.buttons["Pinned messages"].tap()
        XCTAssertTrue(app.staticTexts["Ready for a message"].waitForExistence(timeout: 10))
        let older = app.staticTexts["Archived checkpoint"]
        XCTAssertTrue(older.waitForExistence(timeout: 8))
        app.buttons["reveal-pin-archived-checkpoint"].tap()
        let original = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "chat-turn-", "Archived checkpoint")
        ).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 12))
        XCTAssertTrue(original.isHittable)
        original.press(forDuration: 1)
        app.buttons["Unpin message"].tap()
        app.buttons["Conversation actions"].tap()
        app.buttons["Pinned messages"].tap()
        XCTAssertTrue(app.staticTexts["Ready for a message"].waitForExistence(timeout: 10))
        XCTAssertFalse(older.exists)
    }

    @MainActor
    func testInspectSessionActivity() throws {
        let app = try openChat()
        app.buttons["Conversation actions"].tap()
        app.buttons["Session activity"].tap()
        func openRow(_ title: String) {
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            if !row.isHittable { app.swipeUp() }
            row.tap()
        }
        openRow("Review draft")
        XCTAssertTrue(app.staticTexts["Two notes reviewed"].waitForExistence(timeout: 8))
        app.navigationBars.buttons["Session activity"].tap()
        openRow("Index sample notes")
        let log = app.staticTexts["Indexed two notes"]
        if !log.isHittable { app.swipeUp() }
        XCTAssertTrue(log.waitForExistence(timeout: 8))
        app.navigationBars.buttons["Session activity"].tap()
        openRow("Check note links")
        XCTAssertTrue(app.staticTexts["Both links resolved."].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Showing partial output"].exists)
    }

    @MainActor
    func testComposerCompletesSkillBeforeExplicitSend() throws {
        let app = try openChat()
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        if tablet {
            XCUIDevice.shared.orientation = .landscapeLeft
            let selected = app.buttons["chat-session-sample"]
            XCTAssertTrue(selected.waitForExistence(timeout: 8))
            XCTAssertTrue(selected.isHittable)
            capture(app, "iPad sidebar and selected conversation")
        }
        defer { XCUIDevice.shared.orientation = .portrait }
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("/rev")
        let result = app.buttons["completion-/review-notes"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        capture(app, "Skill suggestions")
        if tablet {
            editor.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: [])
        } else {
            result.tap()
        }
        waitForValue("/review-notes ", in: editor)
        editor.typeText("sample notes")
        let reply = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "chat-turn-", "Received /review-notes sample notes")
        ).firstMatch
        XCTAssertFalse(reply.exists)
        app.buttons["chat-send"].tap()
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        capture(app, "Chat bubbles and composer")
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let frame = XCTAttachment(screenshot: app.screenshot(), quality: .original)
        frame.name = name
        frame.lifetime = .keepAlways
        add(frame)
    }

    @MainActor
    func testStopReplyKeepsDraft() throws {
        let app = try openChat("working")
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("Unsent note")
        let stop = app.buttons["Stop reply"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        stop.tap()
        XCTAssertTrue(app.buttons["chat-send"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["chat-send"].isEnabled)
        XCTAssertEqual(editor.value as? String, "Unsent note")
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
