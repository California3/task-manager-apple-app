import XCTest
import UIKit

final class DuoTabletopTests: XCTestCase {
    @MainActor
    func testExpandedComposerRespectsSyntheticTabletopDivision() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a synthetic division; actual hinge posture is verified separately.")
        #else
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad,
                          "Synthetic wide inner-display geometry.")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] ?? "18443"
        app.launchEnvironment["TM_UI_DUO_TABLETOP"] = "1"
        app.launch()
        selectChatsTab(in: app)
        let row = app.buttons["chat-session-sample"]
        let all = app.buttons["chat-scope-all"]
        if !row.waitForExistence(timeout: 6) {
            XCTAssertTrue(all.waitForExistence(timeout: 10))
            all.tap()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        row.tap()
        let window = app.windows.firstMatch
        let history = app.scrollViews["chat-history"]
        let editor = app.textViews["chat-composer"]
        let lower = app.scrollViews["duo-tabletop-composer-area"]
        let send = app.buttons["chat-send"]
        let expand = app.buttons["composer-expand"]
        let collapse = app.buttons["composer-collapse"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertTrue(lower.waitForExistence(timeout: 8))
        editor.tap()
        let draft = "Tabletop expansion\nSecond line\nThird line"
        editor.typeText(draft)
        XCTAssertTrue(expand.waitForExistence(timeout: 8))
        if !expand.isHittable { lower.swipeDown() }
        XCTAssertTrue(expand.isHittable)
        expand.tap()
        XCTAssertTrue(collapse.waitForExistence(timeout: 8))
        let fold = window.frame.midY
        XCTAssertLessThan(history.frame.maxY, fold - 6)
        XCTAssertGreaterThan(lower.frame.minY, fold + 6)
        let visibleEditor = lower.frame.intersection(editor.frame)
        XCTAssertFalse(visibleEditor.isNull)
        XCTAssertGreaterThanOrEqual(visibleEditor.minY, fold + 6)
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            XCTAssertTrue(send.waitForExistence(timeout: 8))
            XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 2)
        }
        // The viewport can scroll to the upper controls when space is tight.
        if !collapse.isHittable {
            lower.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.12))
                .press(forDuration: 0.05, thenDragTo: lower.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.85)))
        }
        XCTAssertTrue(collapse.isHittable, "Collapse remains reachable inside the lower pane.")
        collapse.tap()
        XCTAssertTrue(expand.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String, draft)
        #endif
    }

    @MainActor
    func testPortraitTabletopKeepsChatAboveHingeAndComposerBelow() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a synthetic horizontal division; actual hinge posture is verified separately.")
        #else
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad,
                          "The wide inner-display geometry is exercised with a simulated division.")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_DUO_TABLETOP"] = "1"
        app.launch()
        selectChatsTab(in: app)

        let row = app.buttons["chat-session-sample"]
        let all = app.buttons["chat-scope-all"]
        if !row.waitForExistence(timeout: 6) {
            XCTAssertTrue(all.waitForExistence(timeout: 10))
            all.tap()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        row.tap()

        let window = app.windows.firstMatch
        let history = app.scrollViews["chat-history"]
        let editor = app.textViews["chat-composer"]
        let send = app.buttons["chat-send"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertTrue(history.waitForExistence(timeout: 8))
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        let separated = NSPredicate { _, _ in
            let fold = window.frame.midY
            return history.frame.maxY < fold - 6 && editor.frame.minY > fold + 6 &&
                send.frame.minY > fold + 6 && send.frame.maxY <= window.frame.maxY
        }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: separated, evaluatedWith: nil)], timeout: 10),
                       .completed, "The transcript, composer, and send action should not overlap the fold.")

        editor.tap()
        editor.typeText("Unsent tabletop draft")
        let keyboard = app.keyboards.firstMatch
        let strictKeyboard = ProcessInfo.processInfo.environment["TM_REQUIRE_SOFTWARE_KEYBOARD"] == "1"
        let visibleKeyboard = NSPredicate { _, _ in
            keyboard.exists && keyboard.frame.intersection(window.frame).height >= 80
        }
        let keyboardVisible = XCTWaiter.wait(for: [expectation(for: visibleKeyboard, evaluatedWith: nil)],
                                             timeout: strictKeyboard ? 20 : 8) == .completed
        if strictKeyboard {
            XCTAssertTrue(keyboardVisible, "The software keyboard must be visible for keyboard-clearance acceptance.")
        }
        if keyboardVisible {
            let fold = window.frame.midY
            XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 2)
            XCTAssertGreaterThan(send.frame.minY, fold + 6)
            XCTAssertGreaterThan(editor.frame.minY, fold + 6)
            XCTAssertTrue(editor.isHittable && send.isHittable, "Editing and Send remain usable above the keyboard.")
            // The system includes a Hide Keyboard element in its AX tree even
            // when that button is not on-screen. Use the app's normal dismissal.
            history.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.72)).tap()
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        let draftIsVisible = NSPredicate { _, _ in
            window.frame.width > window.frame.height && (editor.value as? String) == "Unsent tabletop draft"
        }
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: draftIsVisible, evaluatedWith: nil)], timeout: 12),
                       .completed, "Leaving tabletop preserves the selected conversation and unsent text.")
        #endif
    }
}
