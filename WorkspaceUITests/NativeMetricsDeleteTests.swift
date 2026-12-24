import XCTest
import UIKit

final class NativeMetricsDeleteTests: XCTestCase {
    @MainActor
    func testDeleteRequiresConfirmationAndRemovesExactSheet() throws {
        let app = try launch("8311")
        let alert = try openDelete(app)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Fixture Delete Target")).firstMatch.exists)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["metrics-row-101"].firstMatch.waitForExistence(timeout: 8))
        try openDelete(app).buttons["Delete"].tap()
        try assertOnlyTargetGone(app)
    }

    @MainActor
    func testChangedSheetRequiresFreshConfirmation() throws {
        let app = try launch("8312")
        try openDelete(app).buttons["Delete"].tap()
        let status = app.staticTexts["metrics-sheet-status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(status.label.contains("Nothing was deleted"))
        XCTAssertTrue(app.buttons["metrics-row-103"].firstMatch.waitForExistence(timeout: 8))
        try openDelete(app).buttons["Delete"].tap()
        try assertOnlyTargetGone(app)
    }

    @MainActor
    func testMissingSheetDoesNotSendDeletion() throws {
        let app = try launch("8313")
        try openDelete(app).buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Sheet no longer available"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "No deletion request was sent")).firstMatch.exists)
        app.buttons["metrics-missing-back"].firstMatch.tap()
        try assertOnlyTargetGone(app)
    }

    @MainActor
    func testUnverifiedReceiptOnlyChecksCurrentState() throws {
        let app = try launch("8314")
        try openDelete(app).buttons["Delete"].tap()
        let check = app.buttons["metrics-check-delete-status"].firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["metrics-sheet-status"].firstMatch.label.contains("Couldn’t verify"))
        check.tap()
        XCTAssertTrue(app.staticTexts["Sheet no longer available"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "No repeat deletion request was sent")).firstMatch.exists)
        app.buttons["metrics-missing-back"].firstMatch.tap()
        try assertOnlyTargetGone(app)
    }

    @MainActor
    func testOlderServerDeleteUnsupportedRetainsSheet() throws {
        let app = try launch("8315")
        try openDelete(app).buttons["Delete"].tap()
        let status = app.staticTexts["metrics-sheet-status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(status.label.contains("doesn’t support"))
        XCTAssertTrue(app.buttons["metrics-row-101"].firstMatch.exists)
        XCTAssertFalse(app.buttons["metrics-check-delete-status"].exists)
    }

    @MainActor private func launch(_ suffix: String) throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local synthetic Metrics deletion fixture.")
        #else
        continueAfterFailure = false
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-4000-8000-00000000" + suffix
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = ProcessInfo.processInfo.environment["TM_METRICS_TEST_PORT"] ?? "18453"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let more = wide ? app.buttons["workspace-side-tab-more"].firstMatch : app.tabBars.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        let metrics = app.buttons["more-module-metrics"].firstMatch
        XCTAssertTrue(metrics.waitForExistence(timeout: 10))
        metrics.tap()
        let row = app.staticTexts["Fixture Delete Target"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.buttons["metrics-row-101"].firstMatch.waitForExistence(timeout: 10))
        return app
        #endif
    }

    @MainActor private func openDelete(_ app: XCUIApplication) throws -> XCUIElement {
        let menu = app.buttons["metrics-sheet-actions"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 8), app.debugDescription)
        menu.tap()
        let delete = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "metrics-delete-sheet", "Delete sheet")).firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(delete.isEnabled)
        delete.tap()
        let alert = app.alerts["Delete this sheet?"].firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 6), app.debugDescription)
        return alert
    }

    @MainActor private func assertOnlyTargetGone(_ app: XCUIApplication) throws {
        let keep = app.staticTexts["Fixture Keep Sheet"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Fixture Delete Target"].exists)
        keep.tap()
        XCTAssertTrue(app.buttons["metrics-row-102"].firstMatch.waitForExistence(timeout: 10))
    }
}
