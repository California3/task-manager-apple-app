import XCTest
import UIKit

final class WikiVisualHierarchyTests: XCTestCase {
    @MainActor
    func testWikiIndexBottomCanvasContinuity() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the isolated Wiki fixture.")
        #else
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18446"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let side = app.buttons["workspace-side-tab-wiki"].firstMatch
        let native = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", "Wiki", "book")).firstMatch
        let bar = app.tabBars.buttons["Wiki"].firstMatch
        let labeled = app.buttons["Wiki"].firstMatch
        let tab = [side, native, bar, labeled].first { $0.exists && $0.isHittable } ?? labeled
        XCTAssertTrue(tab.waitForExistence(timeout: 15), app.debugDescription)
        tab.tap()
        let page = app.buttons["wiki-page-fixture-wiki"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 15), app.debugDescription)
        let window = app.windows.firstMatch
        try assertWikiBottomCanvas(window, name: "Wiki index bottom canvas")
        #endif
    }

    @MainActor
    func testDuoScrolledWikiCanvasAndArticleRouting() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the isolated Wiki fixture.")
        #else
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-4000-8000-000000000411"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18446"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let homeWiki = app.buttons["home-module-wiki"].firstMatch
        XCTAssertTrue(homeWiki.waitForExistence(timeout: 15))
        homeWiki.tap()
        let list = app.collectionViews["wiki-list"].firstMatch
        let directory = list.exists ? list : app.descendants(matching: .any)["wiki-list"].firstMatch
        XCTAssertTrue(directory.waitForExistence(timeout: 12))
        let window = app.windows.firstMatch
        try XCTSkipUnless(abs(window.frame.width - 466) < 2 && abs(window.frame.height - 678) < 2,
                         "Checks actual compact Duo side-rail geometry.")
        XCTAssertTrue(app.buttons["wiki-page-fixture-wiki"].firstMatch.waitForExistence(timeout: 10))
        // The fixture has a full page index, just like the observed scrolled view.
        directory.swipeUp(velocity: .fast)
        let tools = app.buttons["wiki-ask-entry"].firstMatch
        XCTAssertFalse(tools.isHittable)
        try assertWikiBottomCanvas(window, name: "Scrolled Wiki index bottom canvas")
        directory.swipeDown(velocity: .fast)
        let page = app.buttons["wiki-page-fixture-wiki"].firstMatch
        for _ in 0..<3 where !page.isHittable { directory.swipeDown(velocity: .fast) }
        XCTAssertTrue(page.isHittable)
        page.tap()
        XCTAssertTrue(app.staticTexts["Synthetic evidence"].firstMatch.waitForExistence(timeout: 10))
        let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? app.buttons["Back"].firstMatch
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(page.waitForExistence(timeout: 10))
        try assertWikiBottomCanvas(window, name: "Wiki index canvas after article return")
        #endif
    }

    @MainActor
    private func assertWikiBottomCanvas(_ window: XCUIElement, name: String) throws {
        let snap = window.screenshot()
        let attachment = XCTAttachment(screenshot: snap)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let image = snap.image
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        func rgb(x: CGFloat, y: CGFloat) throws -> [Int] {
            let pt = CGPoint(x: image.size.width * x, y: image.size.height * y)
            let pixel = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { _ in
                image.draw(at: CGPoint(x: -pt.x, y: -pt.y))
            }.cgImage)
            var bytes = [UInt8](repeating: 0, count: 4)
            let ok = bytes.withUnsafeMutableBytes { b in
                guard let c = CGContext(data: b.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                c.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return true
            }
            XCTAssertTrue(ok)
            return bytes.prefix(3).map(Int.init)
        }
        let middle = try rgb(x: 0.02, y: 0.80)
        let bottom = try rgb(x: 0.02, y: 0.98)
        print("WIKI_CANVAS window=\(window.frame) screenshot=\(image.size) middle=\(middle) bottom=\(bottom)")
        XCTAssertLessThanOrEqual(zip(middle, bottom).map { abs($0.0 - $0.1) }.max() ?? 255, 4,
                                 "The grouped Wiki canvas (not a white strip) must reach the bottom.")
        if abs(window.frame.width - 466) < 2 && abs(window.frame.height - 678) < 2 {
            let rail = try rgb(x: 0.985, y: 0.52)
            let lowerRail = try rgb(x: 0.985, y: 0.98)
            XCTAssertLessThanOrEqual(zip(rail, lowerRail).map { abs($0.0 - $0.1) }.max() ?? 255, 4,
                                     "The background beneath the Duo rail must reach the bottom.")
        }
    }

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
