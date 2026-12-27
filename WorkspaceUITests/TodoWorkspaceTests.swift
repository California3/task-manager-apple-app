import XCTest
import UIKit

final class TodoWorkspaceTests: XCTestCase {
    @MainActor private func openTodo() throws -> (XCUIApplication, String) {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses an isolated local fixture.")
        #else
        let instance = UUID().uuidString
        let app = XCUIApplication()
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = instance
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18483"
        app.launch()
        let more = wide ? app.buttons["workspace-side-tab-more"].firstMatch : app.tabBars.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        let todos = app.buttons["more-module-todos"].firstMatch
        XCTAssertTrue(todos.waitForExistence(timeout: 10))
        todos.tap()
        let row = app.buttons["workspace-item-todo-waiting"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        return (app, instance)
        #endif
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if element.exists && element.isHittable { return }
            // Use detail-local coordinates to avoid scrolling the wide sidebar.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.78))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.33))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        XCTAssertTrue(element.isHittable)
    }

    @MainActor private func audit(_ instance: String) async throws -> [String: Any] {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:18483/test-\(instance)/api/todo-workspace-audit"))
        var request = URLRequest(url: url)
        request.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @MainActor func testTodoLinkedSessionOpensArchivedChatWithoutResume() async throws {
        let (app, fixture) = try openTodo()
        let link = app.buttons["todo-linked-session-paused"].firstMatch
        reveal(link, in: app)
        link.tap()
        XCTAssertTrue(app.buttons["chat-resume"].waitForExistence(timeout: 12))
        let result = try await audit(fixture)
        XCTAssertEqual(result["paused"] as? Bool, true)
        XCTAssertEqual(result["unlinks"] as? Int, 0)
    }

    @MainActor func testTodoExecutionLimitsRequireConfirmationAndVerifySparseUpdate() async throws {
        let (app, fixture) = try openTodo()
        let limits = app.buttons["todo-execution-limits"].firstMatch
        reveal(limits, in: app)
        limits.tap()
        let field = app.textFields["todo-iteration-input"]
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        let stepper = app.steppers["todo-iteration-stepper"].firstMatch
        XCTAssertTrue(stepper.waitForExistence(timeout: 8), app.debugDescription)
        let increment = stepper.buttons["todo-iteration-stepper-Increment"]
        XCTAssertTrue(increment.exists, app.debugDescription)
        increment.tap()
        increment.tap()
        XCTAssertEqual(field.value as? String, "12")
        let save = app.buttons["todo-limits-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.isEnabled)
        XCTAssertTrue(save.isHittable, app.debugDescription)
        save.tap()
        let cancel = app.alerts.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 8))
        cancel.tap()
        let before = try await audit(fixture)
        XCTAssertEqual(before["limit_writes"] as? Int, 0)
        save.tap()
        let apply = app.alerts.buttons["Apply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 8))
        apply.tap()
        let usage = app.descendants(matching: .any)["todo-current-iterations"].firstMatch
        XCTAssertTrue(usage.waitForExistence(timeout: 12))
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            usage.label.contains("4 / 12") || (usage.value as? String)?.contains("4 / 12") == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed, app.debugDescription)
        XCTAssertFalse(save.isEnabled)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Todo execution limits"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let after = try await audit(fixture)
        XCTAssertEqual(after["limit_writes"] as? Int, 1)
        XCTAssertEqual((after["limits"] as? [String: Any])?["iter_cap"] as? Int, 12)
        XCTAssertEqual((after["limits"] as? [String: Any])?["budget_usd"] as? Int, 5)
    }

    @MainActor func testTodoWorkspaceFilePreviewAndConfirmedUnlink() async throws {
        let (app, fixture) = try openTodo()
        let files = app.buttons["todo-workspace-files"].firstMatch
        reveal(files, in: app)
        files.tap()
        let file = app.buttons["todo-file-shared/deliverables/report.md"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        file.tap()
        XCTAssertTrue(app.descendants(matching: .any)["todo-file-preview"].firstMatch.waitForExistence(timeout: 10))
        let close = app.buttons["Close"].firstMatch
        if !close.exists {
            app.navigationBars.buttons.firstMatch.tap()
        }
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        close.tap()
        let unlink = app.buttons["todo-unlink-paused"].firstMatch
        reveal(unlink, in: app)
        unlink.tap()
        XCTAssertTrue(app.alerts.buttons["Cancel"].waitForExistence(timeout: 8))
        app.alerts.buttons["Cancel"].tap()
        let before = try await audit(fixture)
        XCTAssertEqual(before["unlinks"] as? Int, 0)
        unlink.tap()
        let confirm = app.alerts.buttons["Unlink"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["No linked session"].firstMatch.waitForExistence(timeout: 10))
        let after = try await audit(fixture)
        XCTAssertEqual(after["unlinks"] as? Int, 1)
        XCTAssertEqual(after["paused"] as? Bool, true)
    }
}
