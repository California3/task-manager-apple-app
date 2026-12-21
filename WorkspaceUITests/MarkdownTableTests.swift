import XCTest
import UIKit

final class MarkdownTableTests: XCTestCase {
    @MainActor
    func testNativeMarkdownTableLayout() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires local fixture")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18448"
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let wiki = app.buttons["Wiki"].firstMatch
        XCTAssertTrue(wiki.waitForExistence(timeout: 12))
        wiki.tap()
        let row = app.buttons["wiki-page-table-design"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let owner = app.staticTexts["Owner"].firstMatch
        let count = app.staticTexts["Count"].firstMatch
        let longNumber = app.staticTexts["1,248"].firstMatch
        let shortNumber = app.staticTexts["83"].firstMatch
        XCTAssertTrue(owner.waitForExistence(timeout: 8))
        XCTAssertTrue(count.exists && longNumber.exists && shortNumber.exists)
        XCTAssertLessThan(owner.frame.minX, count.frame.minX)
        XCTAssertLessThan(longNumber.frame.minX, shortNumber.frame.minX)
        XCTAssertEqual(longNumber.frame.maxX, shortNumber.frame.maxX, accuracy: 2)
        XCTAssertTrue(app.links["Release notes"].firstMatch.exists ||
                      app.staticTexts["Release notes"].firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Shared Markdown tables, adaptive widths and numeric alignment"
        shot.lifetime = .keepAlways
        add(shot)
        #endif
    }
}
