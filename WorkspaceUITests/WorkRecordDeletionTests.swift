import XCTest
import UIKit

final class WorkRecordDeletionTests: XCTestCase {
    @MainActor
    func testTaskDeleteCancelAndConfirm() throws {
        try exerciseDeletion(todo: false)
    }

    @MainActor
    func testTodoDeleteKeepsWorkspaceAndReturnsToList() throws {
        try exerciseDeletion(todo: true)
    }

    @MainActor
    private func exerciseDeletion(todo: Bool) throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Synthetic local fixture only.")
        #else
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18477"
        app.launch()
        let tab = wide ? app.buttons[todo ? "workspace-side-tab-more" : "workspace-side-tab-tasks"].firstMatch :
            app.tabBars.buttons[todo ? "More" : "Tasks"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        tab.tap()
        if todo {
            let module = app.buttons["more-module-todos"].firstMatch
            XCTAssertTrue(module.waitForExistence(timeout: 10))
            module.tap()
        }
        let id = todo ? "todo-cancelled" : "job-sample"
        let target = app.buttons["workspace-item-" + id].firstMatch
        let other = app.buttons["workspace-item-" + (todo ? "todo-waiting" : "job-working")].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 12))
        target.tap()
        let delete = app.buttons["work-delete-record"].firstMatch
        for _ in 0..<8 where !delete.isHittable {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        XCTAssertTrue(delete.isEnabled && delete.isHittable, app.debugDescription)
        delete.tap()
        let alert = app.alerts[todo ? "Delete this todo?" : "Delete this task?"].firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(delete.waitForExistence(timeout: 8))
        delete.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Delete"].tap()
        let removed = NSPredicate(format: "exists == false")
        expectation(for: removed, evaluatedWith: delete)
        waitForExpectations(timeout: 20)
        if !wide && !other.exists {
            let back = app.navigationBars.firstMatch.buttons.firstMatch
            if back.exists { back.tap() }
        }
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        XCTAssertFalse(target.exists, "Only the confirmed record must disappear.")
        #endif
    }
}
