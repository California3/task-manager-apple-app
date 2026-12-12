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
    private func openChat(_ sid: String = "sample", login: Bool = false, landscape: Bool = false) throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The HTTPS peer runs on the simulator host.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        if !login { app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString }
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        app.launch()
        addTeardownBlock { @MainActor in
            guard (self.testRun?.failureCount ?? 0) > 0, app.state == .runningForeground else { return }
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "Accessibility hierarchy at failure"
            tree.lifetime = .keepAlways
            self.add(tree)
            self.capture("Screen at failure")
        }
        if landscape {
            waitUntil("The iPad window must be landscape.") { app.frame.width > app.frame.height }
        }
        if !login {
            enterChat(sid, in: app)
            return app
        }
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
        let monitor = addUIInterruptionMonitor(withDescription: "Decline saving the synthetic credential") { prompt in
            let decline = prompt.buttons["Not Now"]
            guard prompt.label == "Save Password?" || prompt.staticTexts["Save Password?"].exists,
                  decline.exists else { return false }
            decline.tap()
            return true
        }
        defer { removeUIInterruptionMonitor(monitor) }
        let app = try openChat(login: true)
        let composer = app.textViews["chat-composer"]
        let message = "Check " + UUID().uuidString.prefix(8)
        focusAfterLogin(composer, in: app)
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
        focusAfterLogin(composer, in: app)
        composer.typeText(next)
        app.buttons["chat-send"].tap()
        let restoredReply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Received " + next)).firstMatch
        XCTAssertTrue(restoredReply.waitForExistence(timeout: 15))
    }

    @MainActor
    private func focusAfterLogin(_ composer: XCUIElement, in app: XCUIApplication) {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let keyboard = app.keyboards.firstMatch
        let deadline = Date.now.addingTimeInterval(20)
        repeat {
            for scene in [system, app] {
                let decline = scene.buttons["Not Now"].firstMatch
                if (scene.staticTexts["Save Password?"].firstMatch.exists || scene.sheets["Save Password?"].firstMatch.exists),
                   decline.exists, decline.isHittable { decline.tap() }
            }
            composer.tap()
            if keyboard.waitForExistence(timeout: 2) { return }
        } while Date.now < deadline
        XCTFail("The chat keyboard did not open after the connection form closed.")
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
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad)
        try completeSkill(in: app, withTab: false)
    }

    @MainActor
    func testLandscapeSkillCompletionWithTab() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad keyboard acceptance") }
        let app = try openChat(landscape: true)
        try completeSkill(in: app, withTab: true)
    }

    @MainActor private func completeSkill(in app: XCUIApplication, withTab: Bool) throws {
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("/rev")
        let result = app.buttons["completion-/review-notes"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        capture(withTab ? "Keyboard skill suggestions" : "Touch skill suggestions")
        if withTab {
            editor.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: [])
        } else {
            result.tap()
        }
        waitForValue("/review-notes ", in: editor)
        editor.typeText("sample notes")
        waitForValue("/review-notes sample notes", in: editor)
        let reply = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "chat-turn-", "Received /review-notes sample notes")
        ).firstMatch
        XCTAssertFalse(reply.exists)
        app.buttons["chat-send"].tap()
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        capture("Chat bubbles and composer")
    }

    @MainActor
    func testLandscapeChatSwitchRestoresDraftAndReadingPosition() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad sidebar acceptance") }
        let app = try openChat("reading", landscape: true)
        let listA = app.buttons["chat-session-reading"]
        let listB = app.buttons["chat-session-garden"]
        let editor = app.textViews["chat-composer"]
        let history = app.scrollViews["chat-history"]
        let marker = app.descendants(matching: .any).matching(identifier: "chat-turn-read-20").firstMatch
        XCTAssertTrue(listA.isHittable && listB.isHittable)
        editor.tap()
        editor.typeText("Continue field notes")
        waitForValue("Continue field notes", in: editor)
        let lower = history.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.76))
        let upper = history.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.36))
        for _ in 0..<25 {
            if marker.exists, marker.isHittable, history.frame.insetBy(dx: 0, dy: 20).contains(marker.frame) { break }
            upper.press(forDuration: 0.1, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(marker.exists && marker.isHittable, "Middle-of-history reference turn must be visible before switching.")
        let offset = marker.frame.midY - history.frame.minY
        capture("iPad field notes before switching")
        listB.tap()
        let garden = app.descendants(matching: .any).matching(identifier: "chat-turn-garden-intro").firstMatch
        XCTAssertTrue(garden.waitForExistence(timeout: 12))
        XCTAssertFalse(marker.exists)
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String ?? "", "")
        editor.tap()
        editor.typeText("Water seedlings")
        waitForValue("Water seedlings", in: editor)
        capture("iPad garden conversation with separate draft")
        listA.tap()
        waitForValue("Continue field notes", in: editor)
        waitUntil("Return to within one bubble of the earlier reading position.") {
            marker.exists && marker.isHittable && abs(marker.frame.midY - history.frame.minY - offset) <= max(70, marker.frame.height)
        }
        XCTAssertFalse(garden.exists)
        capture("iPad restored field notes")
        listB.tap()
        XCTAssertTrue(garden.waitForExistence(timeout: 12))
        waitForValue("Water seedlings", in: editor)
    }

    @MainActor private func waitUntil(_ message: String, file: StaticString = #filePath,
                                      line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date.now.addingTimeInterval(12)
        repeat {
            if condition() { return }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.15))
        } while Date.now < deadline
        XCTFail(message, file: file, line: line)
    }

    @MainActor private func capture(_ name: String) {
        let frame = XCTAttachment(screenshot: XCUIScreen.main.screenshot(), quality: .original)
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
