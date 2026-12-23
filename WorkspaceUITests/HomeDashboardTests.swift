import XCTest
import UIKit

final class HomeDashboardTests: XCTestCase {
    @MainActor
    func testHomeAggregatesReadOnlyModulesAndRoutesToTasks() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the isolated loopback chat host.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        if let port = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] {
            app.launchEnvironment["TM_UI_FIXTURE_PORT"] = port
        }
        if ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" {
            app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        }
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }

        func tab(_ title: String, icon: String) -> XCUIElement {
            let side = app.buttons["workspace-side-tab-" + title.lowercased()].firstMatch
            if side.exists { return side }
            let native = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", title, icon)).firstMatch
            return native.exists ? native : app.tabBars.buttons[title].firstMatch
        }
        let home = tab("Home", icon: "house")
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        let chats = tab("Chats", icon: "bubble.left.and.bubble.right")
        XCTAssertTrue(chats.exists)
        let horizontal = abs(chats.frame.midX - home.frame.midX) > abs(chats.frame.midY - home.frame.midY)
        XCTAssertLessThan(horizontal ? home.frame.midX : home.frame.midY,
                          horizontal ? chats.frame.midX : chats.frame.midY)
        home.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        let scroll = app.scrollViews["home-dashboard"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))

        let activeTasks = app.descendants(matching: .any)["home-overview-active-tasks"].firstMatch
        XCTAssertTrue(activeTasks.waitForExistence(timeout: 10))
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "2"), object: activeTasks)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 15), .completed, app.debugDescription)
        let overview = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        overview.name = UIDevice.current.userInterfaceIdiom == .pad
            ? "Home dashboard - overview iPad"
            : "Home dashboard - overview iPhone"
        overview.lifetime = .keepAlways
        add(overview)

        func reveal(_ element: XCUIElement) {
            for _ in 0..<8 {
                if element.isHittable { break }
                scroll.swipeUp(velocity: .slow)
            }
        }

        let task = app.buttons["home-row-tasks-job-sample"].firstMatch
        let taskHeader = app.buttons["home-module-tasks"].firstMatch
        reveal(taskHeader)
        XCTAssertTrue(taskHeader.isHittable, app.debugDescription)
        XCTAssertTrue(app.staticTexts["home-summary-tasks"].firstMatch.waitForExistence(timeout: 12))
        reveal(task)
        XCTAssertTrue(task.isHittable)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Home dashboard - confirmed task snapshot"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        task.tap()
        XCTAssertTrue(app.staticTexts["Indexed two notes"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
        #endif
    }

    @MainActor
    func testHomePortraitTabletopRespectsReservedDivision() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires synthetic Duo division geometry.")
        #else
        guard #available(iOS 27.1, *) else { throw XCTSkip("Requires hinge support.") }
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Phone portrait.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_DUO_TABLETOP"] = "1"
        if let port = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] {
            app.launchEnvironment["TM_UI_FIXTURE_PORT"] = port
        }
        if ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" {
            app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        }
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }
        let native = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", "Home", "house")).firstMatch
        let home = native.exists ? native : app.tabBars.buttons["Home"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 12))
        home.tap()
        let upper = app.scrollViews["home-tabletop-summary"].firstMatch
        let lower = app.scrollViews["home-tabletop-modules"].firstMatch
        XCTAssertTrue(upper.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(lower.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(lower.frame.minY - upper.frame.maxY, 10)
        let loaded = app.descendants(matching: .any)["home-overview-active-tasks"].firstMatch
        XCTAssertTrue(loaded.waitForExistence(timeout: 10))
        let count = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "2"), object: loaded)
        XCTAssertEqual(XCTWaiter.wait(for: [count], timeout: 15), .completed)
        let attention = app.descendants(matching: .any)["home-attention"].firstMatch
        XCTAssertTrue(attention.waitForExistence(timeout: 12))
        XCTAssertGreaterThanOrEqual(attention.frame.minY, lower.frame.minY)
        XCTAssertFalse(upper.descendants(matching: .any)["home-attention"].exists)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Home dashboard - simulated portrait half-fold"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        #endif
    }
}
