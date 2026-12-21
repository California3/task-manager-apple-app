import XCTest
import UIKit

final class NativeMetricsTests: XCTestCase {
    @MainActor
    func testColumnSettingsPreserveOtherSheetOptions() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the loopback Metrics column fixture.")
        #else
        continueAfterFailure = false
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18453"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        app.buttons["more-module-metrics"].firstMatch.tap()
        let directoryRow = app.staticTexts["Fixture Quality"].firstMatch
        XCTAssertTrue(directoryRow.waitForExistence(timeout: 8))
        directoryRow.tap()
        XCTAssertTrue(app.buttons["metrics-row-1"].waitForExistence(timeout: 8))
        let settings = app.buttons["metrics-column-settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        settings.tap()
        XCTAssertTrue(app.navigationBars["Column Settings"].waitForExistence(timeout: 5))
        try assertRightRailMatchesCanvas(app, "Metrics Column Settings")
        let highlight = app.buttons["metrics-column-highlight-coverage"].firstMatch
        if !highlight.isHittable { app.swipeUp() }
        highlight.tap()
        app.buttons["Highest value"].firstMatch.tap()
        let addName = app.textFields["metrics-column-new-name"]
        if !addName.isHittable { app.swipeUp() }
        addName.tap()
        addName.typeText("Notes")
        let add = app.buttons["metrics-column-add"]
        if !add.isHittable { app.swipeUp() }
        add.tap()
        let save = app.buttons["metrics-columns-save"]
        save.tap()
        let alert = app.alerts["Save column settings?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(save.exists)
        save.tap()
        alert.buttons["Save"].tap()
        let row = app.buttons["metrics-row-1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(row.label.contains("Highest"), row.label)
        #endif
    }

    @MainActor
    func testSavedExtremaFollowVisibleGroupsAndSort() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a loopback fixture.")
        #else
        continueAfterFailure = false
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18453"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        app.buttons["more-module-metrics"].firstMatch.tap()
        let sheet = app.staticTexts["Fixture Extrema"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 8))
        sheet.tap()
        func row(_ id: Int) -> XCUIElement { app.buttons["metrics-row-\(id)"].firstMatch }
        XCTAssertTrue(row(1).waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Alpha"].exists)
        XCTAssertTrue(row(1).label.contains("Highest"), row(1).label)
        XCTAssertTrue(row(2).label.contains("Highest"), row(2).label)
        XCTAssertTrue(row(3).label.contains("Lowest"), row(3).label)
        XCTAssertFalse(row(4).label.contains("Highest") || row(4).label.contains("Lowest"))
        XCTAssertFalse(row(5).exists, "Saved top-K excludes this outlier")
        let limit = app.buttons["metrics-toggle-row-limit"]
        XCTAssertTrue(limit.waitForExistence(timeout: 5))
        limit.tap()
        XCTAssertTrue(row(5).waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(row(5).label.contains("Highest"), row(5).label)
        XCTAssertFalse(row(1).label.contains("Highest"))
        // Beta has separate limits and a lower maximum even with Alpha's outlier visible.
        if !row(6).isHittable { app.scrollViews["metrics-data-grid"].firstMatch.swipeUp() }
        XCTAssertTrue(row(6).waitForExistence(timeout: 5))
        XCTAssertTrue(row(6).label.contains("Highest"), row(6).label)
        limit.tap()
        XCTAssertFalse(row(5).exists)
        let sort = app.buttons["Score"].firstMatch
        sort.tap()
        sort.tap()
        XCTAssertTrue(row(5).waitForExistence(timeout: 8))
        XCTAssertTrue(row(5).label.contains("Highest"), row(5).label)
        XCTAssertFalse(row(1).label.contains("Highest"))
        #endif
    }

    @MainActor
    func testPastedTSVCreatesNewSheetOnlyAfterConfirmation() throws {
        try checkTSVImport(orientation: .portrait)
    }

    @MainActor
    func testLandscapePastedTSVOnlyCreatesNewSheet() throws {
        try checkTSVImport(orientation: .landscapeLeft)
    }

    @MainActor
    private func checkTSVImport(orientation: UIDeviceOrientation) throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local synthetic Metrics fixture.")
        #else
        continueAfterFailure = false
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18453"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        if orientation == .landscapeLeft {
            // Seed synthetic editor content without touching either simulator or Mac clipboard.
            app.launchEnvironment["TM_UI_METRIC_IMPORT_TSV"] = "Language\nGerman\nFrench"
        }
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        let metrics = app.buttons["more-module-metrics"].firstMatch
        XCTAssertTrue(metrics.waitForExistence(timeout: 10))
        metrics.tap()
        XCTAssertTrue(app.staticTexts["Fixture Quality"].waitForExistence(timeout: 8))
        let importButton = app.buttons["metrics-import-tsv"].firstMatch
        XCTAssertTrue(importButton.waitForExistence(timeout: 8), app.debugDescription)
        importButton.tap()
        let name = app.textFields["metrics-import-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        try assertRightRailMatchesCanvas(app, "Metrics TSV import")
        name.tap()
        name.typeText("Fixture Imported")
        let input = app.textViews["metrics-import-data"]
        XCTAssertTrue(input.exists)
        XCTAssertTrue(app.buttons["metrics-import-paste"].exists)
        if orientation != .landscapeLeft {
            input.tap()
            input.typeText("Language\nGerman\nFrench")
        }
        let preview = app.buttons["metrics-import-preview"]
        if !preview.isHittable { app.swipeUp() }
        preview.tap()
        let count = app.staticTexts["metrics-import-count"]
        let save = app.buttons["metrics-import-save"]
        if !save.isHittable { app.swipeUp() }
        XCTAssertTrue(count.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(count.label.contains("2 rows"))
        save.tap()
        let dialog = app.alerts["Create a new sheet?"].firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        dialog.buttons["Cancel"].tap()
        XCTAssertTrue(count.exists)
        save.tap()
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        dialog.buttons["Import"].tap()
        XCTAssertTrue(app.staticTexts["Fixture Imported"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Fixture Quality"].exists)
        #endif
    }

    @MainActor
    func testReordersOnlyAfterConfirmation() throws {
        try checkRowReorder(orientation: .portrait)
    }

    @MainActor
    func testLandscapeReordersOnlyAfterConfirmation() throws {
        try checkRowReorder(orientation: .landscapeLeft)
    }

    @MainActor
    private func checkRowReorder(orientation: UIDeviceOrientation) throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local synthetic Metrics fixture.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = orientation
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18453"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        app.buttons["more-module-metrics"].firstMatch.tap()
        let quality = app.staticTexts["Fixture Quality"].firstMatch
        XCTAssertTrue(quality.waitForExistence(timeout: 8))
        quality.tap()
        let gridRow = app.buttons["metrics-row-1"].firstMatch
        XCTAssertTrue(gridRow.waitForExistence(timeout: 8))
        try assertRightRailMatchesCanvas(app, "Metrics sheet")
        app.buttons["Language"].firstMatch.tap()
        // The display sort is not the edit list's saved row order.
        XCTAssertLessThan(app.buttons["metrics-row-2"].firstMatch.frame.minY, gridRow.frame.minY)
        let reorder = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "metrics-reorder", "Reorder rows")).firstMatch
        XCTAssertTrue(reorder.waitForExistence(timeout: 5), app.debugDescription)
        reorder.tap()
        let row1 = app.descendants(matching: .any)["metrics-reorder-row-1"].firstMatch
        let row2 = app.descendants(matching: .any)["metrics-reorder-row-2"].firstMatch
        XCTAssertTrue(row2.waitForExistence(timeout: 5), app.debugDescription)
        try assertRightRailMatchesCanvas(app, "Metrics reorder")
        XCTAssertLessThan(row1.frame.minY, row2.frame.minY)
        let save = app.buttons["metrics-reorder-save"]
        XCTAssertFalse(save.isEnabled)
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Reorder"))
        if handles.count == 2 {
            handles.element(boundBy: 1).press(forDuration: 0.45, thenDragTo: row1)
        } else {
            row2.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5))
                .press(forDuration: 0.45, thenDragTo: row1.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.15)))
        }
        XCTAssertTrue(save.isEnabled, app.debugDescription)
        save.tap()
        let alert = app.alerts["Save this row order?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()
        alert.buttons["Save order"].tap()
        XCTAssertTrue(gridRow.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertLessThan(app.buttons["metrics-row-2"].firstMatch.frame.minY, gridRow.frame.minY)
        #endif
    }

    @MainActor
    func testMoreOpensNativeMetricsAndRows() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local synthetic Metrics fixture.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = ProcessInfo.processInfo.environment["TM_METRICS_TEST_PORT"] ?? "18453"
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        let metrics = app.buttons["more-module-metrics"].firstMatch
        XCTAssertTrue(metrics.waitForExistence(timeout: 10))
        metrics.tap()
        let sheet = app.staticTexts["Fixture Quality"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        sheet.tap()
        let row = app.buttons["metrics-row-1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        let language = app.buttons["Language"].firstMatch
        XCTAssertTrue(language.isHittable)
        language.tap()
        XCTAssertEqual(language.value as? String, "Ascending")
        row.tap()
        let value = app.textFields["metrics-cell-label"].firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(value.value as? String, "German")
        let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? app.navigationBars["Edit row"].buttons.firstMatch
        back.tap()
        let context = app.staticTexts["metrics-grid-context"].firstMatch
        XCTAssertTrue(context.waitForExistence(timeout: 8))
        XCTAssertTrue(context.label.contains("Row #1 selected"))
        #endif
    }
}
