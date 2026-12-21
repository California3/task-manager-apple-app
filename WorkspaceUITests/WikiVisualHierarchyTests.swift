import XCTest

final class WikiVisualHierarchyTests: XCTestCase {
    @MainActor
    func testSplitIndexSelectionAndArticlePresentation() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local Wiki fixture.")
        #else
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18458"
        app.launch()

        let wiki = app.buttons["Wiki"].firstMatch
        XCTAssertTrue(wiki.waitForExistence(timeout: 14))
        wiki.tap()
        let search = app.searchFields["wiki-search"].firstMatch
        let first = app.buttons["wiki-page-fixture-wiki"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        XCTAssertTrue(first.waitForExistence(timeout: 12))
        first.tap()
        let title = app.staticTexts["wiki-article-title"].firstMatch
        let body = app.staticTexts["Synthetic evidence"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 12))
        XCTAssertTrue(body.waitForExistence(timeout: 8))
        XCTAssertEqual(title.label, "Fixture Wiki")
        XCTAssertTrue(first.isHittable)
        XCTAssertTrue(first.isSelected)
        XCTAssertLessThan(first.frame.maxX, title.frame.minX)
        XCTAssertLessThan(first.frame.maxX, body.frame.minX)

        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "Wiki index and reader – iPad landscape"
        attachment.lifetime = .keepAlways
        add(attachment)

        app.buttons["Show source"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Show Markdown"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Show Markdown"].firstMatch.tap()
        XCTAssertTrue(body.waitForExistence(timeout: 5))

        let longArticle = app.buttons["wiki-page-stress-table"].firstMatch
        longArticle.tap()
        XCTAssertTrue(app.staticTexts["wiki-article-title"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["wiki-article-title"].firstMatch.label, "Large table stress")
        XCTAssertTrue(longArticle.isSelected)
        XCTAssertTrue(search.isHittable)
        #endif
    }
}
