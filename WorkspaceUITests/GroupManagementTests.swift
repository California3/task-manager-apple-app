import XCTest
import UIKit

final class GroupManagementTests: XCTestCase {
    @MainActor private func openDesign() throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the synthetic local Group fixture.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18569"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = tablet ? .landscapeLeft : .portrait
        app.launch()
        selectChatsTab(in: app)
        let group = app.buttons["chat-group-alpha"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 12))
        group.tap()
        XCTAssertTrue(app.buttons["chat-session-sample"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["chat-session-working"].firstMatch.exists)
        return app
        #endif
    }

    @MainActor private func selectDirectory(_ app: XCUIApplication, identifier: String) {
        let target = app.buttons[identifier].firstMatch
        if !target.isHittable {
            let named = app.buttons["Groups"].firstMatch
            let generic = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "BackButton", "Back")).firstMatch
            if named.isHittable { named.tap() }
            else if generic.isHittable { generic.tap() }
        }
        XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription)
        target.tap()
    }

    @MainActor
    func testDeleteGroupKeepsEverySessionAndBystander() throws {
        let app = try openDesign()
        let options = app.buttons["chat-list-options"].firstMatch
        options.tap()
        app.buttons["chat-group-delete"].firstMatch.tap()
        let submit = app.buttons["chat-group-management-submit"].firstMatch
        XCTAssertTrue(submit.waitForExistence(timeout: 8), app.debugDescription)
        submit.tap()
        let confirm = app.alerts["Delete group?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Cancel"].tap()
        XCTAssertTrue(submit.isHittable)
        submit.tap()
        confirm.buttons["Delete group"].tap()
        XCTAssertTrue(submit.waitForNonExistence(timeout: 10), app.debugDescription)
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(app.navigationBars["Groups"].waitForExistence(timeout: 10), app.debugDescription)
        }
        XCTAssertFalse(app.buttons["chat-group-alpha"].firstMatch.exists)
        selectDirectory(app, identifier: "chat-scope-unclassified")
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(app.navigationBars["Unclassified"].waitForExistence(timeout: 10), app.debugDescription)
        }
        XCTAssertTrue(app.buttons["chat-session-sample"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["chat-session-working"].firstMatch.exists)
        XCTAssertTrue(app.buttons["chat-session-paused"].firstMatch.exists)
        XCTAssertFalse(app.buttons["chat-session-garden"].firstMatch.exists)
        selectDirectory(app, identifier: "chat-group-beta")
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(app.navigationBars["Research"].waitForExistence(timeout: 10), app.debugDescription)
        }
        XCTAssertTrue(app.buttons["chat-session-garden"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["chat-session-sample"].firstMatch.exists)
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertFalse(app.buttons["chat-group-alpha"].firstMatch.exists)
        }
    }

    @MainActor
    func testBulkMoveSelectedFromGroupToUngrouped() throws {
        let app = try openDesign()
        app.buttons["chat-list-options"].firstMatch.tap()
        app.buttons["chat-group-move-batch"].firstMatch.tap()
        let selectAll = app.buttons["chat-group-management-select-all"].firstMatch
        XCTAssertTrue(selectAll.waitForExistence(timeout: 10), app.debugDescription)
        selectAll.tap()
        let destination = app.buttons["chat-group-management-destination"].firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 5), app.debugDescription)
        destination.tap()
        let ungrouped = app.buttons["Ungrouped"].firstMatch
        if ungrouped.isHittable { ungrouped.tap() }
        else { app.staticTexts["Ungrouped"].firstMatch.tap() }
        let submit = app.buttons["chat-group-management-submit"].firstMatch
        XCTAssertTrue(submit.isEnabled, app.debugDescription)
        submit.tap()
        let confirm = app.alerts["Move 2 conversations?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Move conversations"].tap()
        XCTAssertTrue(submit.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["No conversations"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        selectDirectory(app, identifier: "chat-scope-unclassified")
        XCTAssertTrue(app.buttons["chat-session-sample"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["chat-session-working"].firstMatch.exists)
        XCTAssertFalse(app.buttons["chat-session-garden"].firstMatch.exists)
        selectDirectory(app, identifier: "chat-group-beta")
        XCTAssertTrue(app.buttons["chat-session-garden"].firstMatch.waitForExistence(timeout: 8))
    }
}
