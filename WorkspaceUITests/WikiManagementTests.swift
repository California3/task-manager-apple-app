import XCTest
import UIKit

final class WikiManagementTests: XCTestCase {
    @MainActor
    func testDeleteAndRestoreWikiPageFromHistory() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local Wiki management fixture")
        #else
        continueAfterFailure = false
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18478"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let wiki = app.buttons["Wiki"].firstMatch
        XCTAssertTrue(wiki.waitForExistence(timeout: 15))
        wiki.tap()
        let row = app.buttons["wiki-page-fixture-history-page"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.staticTexts["Current snapshot only"].firstMatch.waitForExistence(timeout: 10))
        let actions = app.buttons["wiki-page-actions"].firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 8), app.debugDescription)
        actions.tap()
        let deletion = app.buttons["Delete page"].firstMatch
        XCTAssertTrue(deletion.waitForExistence(timeout: 8), app.debugDescription)
        deletion.tap()
        let confirm = app.alerts["Delete this Wiki page?"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        confirm.buttons["Cancel"].tap()
        // Wide split-detail applies its identifier to descendant static texts.
        // Assert the actual visible status label, not its overridden AX identifier.
        let deletedNotice = app.staticTexts.matching(NSPredicate(format: "label == %@",
            "This page is deleted. Restore an earlier version in Page history.")).firstMatch
        XCTAssertFalse(deletedNotice.exists)
        actions.tap()
        XCTAssertTrue(deletion.waitForExistence(timeout: 5))
        deletion.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Delete"].tap()
        XCTAssertTrue(deletedNotice.waitForExistence(timeout: 12), app.debugDescription)
        // Leave this article and reopen it through the deleted-pages directory.
        if !wide {
            let back = app.navigationBars.firstMatch.buttons.firstMatch
            XCTAssertTrue(back.isHittable, app.debugDescription)
            back.tap()
        }
        let deletedEntry = app.buttons["wiki-deleted-pages-entry"].firstMatch
        XCTAssertTrue(deletedEntry.waitForExistence(timeout: 8), app.debugDescription)
        deletedEntry.tap()
        let deletedRow = app.descendants(matching: .any)["wiki-deleted-page-fixture-history-page"].firstMatch
        XCTAssertTrue(deletedRow.waitForExistence(timeout: 8), app.debugDescription)
        deletedRow.tap()
        XCTAssertTrue(deletedNotice.waitForExistence(timeout: 8))
        actions.tap()
        let history = app.buttons["Page history"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        history.tap()
        let entry = app.descendants(matching: .any)["wiki-revision-history-first"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 8), app.debugDescription)
        entry.tap()
        XCTAssertTrue(app.staticTexts["Earlier restored text"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        let restore = app.buttons["wiki-restore-version"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 8))
        restore.tap()
        let restoreAlert = app.alerts["Restore this version?"].firstMatch
        XCTAssertTrue(restoreAlert.waitForExistence(timeout: 5))
        restoreAlert.buttons["Cancel"].tap()
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.tap()
        XCTAssertTrue(restoreAlert.waitForExistence(timeout: 5))
        restoreAlert.buttons["Restore"].tap()
        let restoredRevision = app.descendants(matching: .any)["wiki-revision-history-restore"].firstMatch
        XCTAssertTrue(restoredRevision.waitForExistence(timeout: 12), app.debugDescription)
        // The actual backend receipt is independently validated by the
        // fixture: exact page+revision identity and at most one mutation.
        #endif
    }
}
