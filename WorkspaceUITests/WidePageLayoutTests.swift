import XCTest

final class WidePageLayoutTests: XCTestCase {
    @MainActor
    func testServerSettingsPortraitAndLandscape() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a loopback settings fixture")
        #else
        continueAfterFailure = false
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = tablet ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18474"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        let tile = app.buttons["more-module-settings"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 8))
        XCTAssertTrue(tile.label.contains("Server Settings"), tile.label)
        tile.tap()

        let page = app.descendants(matching: .any)["workspace-settings-page-Wiki"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 10), app.debugDescription)
        if tablet {
            let server = app.descendants(matching: .any)["workspace-settings-detail-Server"].firstMatch
            XCTAssertTrue(server.waitForExistence(timeout: 8))
            let topLabel = server.staticTexts["Connection, process status, and server configuration"].firstMatch
            XCTAssertTrue(topLabel.exists)
            XCTAssertTrue(server.descendants(matching: .any)["workspace-settings-http-warning"].firstMatch.exists)
            XCTAssertGreaterThan(topLabel.frame.minY - server.frame.minY, 18)
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = "Server Settings landscape pane and safe-area edges"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let cloud = app.descendants(matching: .any)["workspace-settings-page-CloudML"].firstMatch
        XCTAssertTrue(cloud.exists)
        page.tap()
        let detail = app.descendants(matching: .any)["workspace-settings-detail-Wiki"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
        if tablet {
            XCTAssertTrue(cloud.isHittable)
            XCTAssertLessThan(cloud.frame.midX, detail.frame.midX)
            XCTAssertTrue(app.descendants(matching: .any)["module-split-divider"].firstMatch.exists)
            cloud.tap()
            XCTAssertTrue(app.descendants(matching: .any)["workspace-settings-detail-CloudML"].firstMatch.waitForExistence(timeout: 8))
            page.tap()
        } else {
            XCTAssertTrue(app.navigationBars["Wiki Runtime"].exists)
            XCTAssertFalse(cloud.isHittable)
        }

        let key = app.secureTextFields["Server admin key"].firstMatch
        XCTAssertTrue(key.isHittable)
        key.tap()
        key.typeText("fixture-admin\n")
        let field = app.textFields["workspace-setting-TM_WIKI_INJECT_MAX_CHARS"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Schema default"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "2100")).firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "Environment")).firstMatch.exists)
        XCTAssertTrue(app.switches["workspace-setting-TM_WIKI_INJECT"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "EXAMPLE_MUST_NOT_APPEAR")).firstMatch.exists)
        XCTAssertFalse(app.textFields["workspace-setting-TM_GITHUB_TOKEN"].exists)
        if tablet {
            XCTAssertTrue(app.descendants(matching: .any)["workspace-settings-page-Metrics"].firstMatch.exists)
        }
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = tablet ? "Server Settings landscape split" : "Server Settings portrait Wiki form"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        #endif
    }

    @MainActor
    func testLandscapeGivesWorkAndSettingsReadableRails() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a local workspace fixture")
        #else
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18446"
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()

        let screen = app.windows.firstMatch.frame
        try XCTSkipIf(screen.width < 1000, "Requires a landscape iPad-size window")
        let heading = app.staticTexts["Workspace modules"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 8), app.debugDescription)
        let todos = app.buttons["more-module-todos"].firstMatch
        XCTAssertTrue(todos.isHittable)
        XCTAssertLessThan(todos.frame.width, 435, "Tiles should still cap their width on large windows")
        todos.tap()

        let row = app.buttons["workspace-item-todo-waiting"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["In progress"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Closed"].firstMatch.exists)
        row.tap()
        let item = app.staticTexts["Waiting Todo detail fetched"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 12), app.debugDescription)
        let form = app.collectionViews.containing(.staticText, identifier: "Waiting Todo detail fetched").firstMatch
        XCTAssertTrue(form.exists, app.debugDescription)
        XCTAssertLessThanOrEqual(form.frame.width, 746)
        XCTAssertGreaterThan(form.frame.minX - row.frame.maxX, 24)
        XCTAssertGreaterThan(screen.maxX - form.frame.maxX, 30)
        let sidebarSearch = app.buttons["todo-sidebar-search"].firstMatch
        XCTAssertTrue(sidebarSearch.isHittable)
        XCTAssertLessThan(sidebarSearch.frame.maxX, form.frame.minX,
                          "Filtering belongs to the list, not over the detail pane")
        let sidebar = app.descendants(matching: .any)["todos-split-list"].firstMatch
        XCTAssertGreaterThan(sidebarSearch.frame.midY, sidebar.frame.midY,
                             "The search bar floats at the bottom of the Todos sidebar.")
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Landscape Todos: useful sidebar and readable centered detail"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        #endif
    }

    @MainActor
    func testLandscapeMoreSearchHasOnlyOneDismissControl() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a local workspace fixture")
        #else
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] =
            ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] ?? "18447"
        if ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" {
            app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        }
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        let screen = app.windows.firstMatch.frame
        try XCTSkipIf(screen.width < 1000, "Requires a landscape iPad-size window")
        let search = app.searchFields["more-search"].firstMatch
        let launcher = app.buttons["more-search"].firstMatch
        XCTAssertTrue(launcher.waitForExistence(timeout: 8), app.debugDescription)
        launcher.tap()

        let close = app.buttons["workspace-close-search"].firstMatch
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["workspace-hide-keyboard"].exists)
        XCTAssertLessThan(search.frame.maxX, close.frame.minX)
        XCTAssertLessThanOrEqual(close.frame.maxY, keyboard.frame.minY + 2)
        search.typeText("mail")
        XCTAssertEqual(search.value as? String, "mail")
        XCTAssertTrue(app.buttons["more-module-mails"].exists)
        XCTAssertFalse(app.buttons["more-module-metrics"].exists)
        // XCTest typing can temporarily switch the on-screen keyboard off
        // while injecting keystrokes. Resolve the live frame after typing,
        // so the tap targets the close control, not the returning keyboard.
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            keyboard.exists && close.isHittable && close.frame.maxY <= keyboard.frame.minY + 2
        }, object: nil)
        wait(for: [settled], timeout: 6)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "The close control must receive the tap.")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 7))
        XCTAssertEqual(launcher.value as? String, "mail")
        assertNoFocusRebound(keyboard: keyboard)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "More search after closing, with filter retained"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        #endif
    }

    @MainActor
    func testLandscapeTasksKeepsListAndReadsNewestLogInDetail() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a local tasks fixture")
        #else
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18447"
        app.launch()
        try XCTSkipIf(app.windows.firstMatch.frame.width < 1000, "Requires a landscape iPad-size window")
        let tasks = app.buttons["Tasks"].firstMatch
        XCTAssertTrue(tasks.waitForExistence(timeout: 12), app.debugDescription)
        tasks.tap()
        let list = app.descendants(matching: .any)["tasks-split-list"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 12), app.debugDescription)
        let row = list.buttons["workspace-item-job-working"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        let section = list.staticTexts["In progress"].firstMatch
        XCTAssertTrue(section.exists)
        row.tap()
        XCTAssertTrue(row.isSelected, "Exactly the explicit sidebar row carries selected semantics.")
        let newest = app.staticTexts["Fixture newest log"].firstMatch
        let middle = app.staticTexts["Fixture middle log"].firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(row.isHittable)
        XCTAssertLessThan(row.frame.midX, newest.frame.midX)
        XCTAssertLessThan(newest.frame.minY, middle.frame.minY)
        try assertPaneSelectionGutters(in: app.windows.firstMatch, list: list, selected: row, title: "Tasks")
        let search = app.searchFields["task-sidebar-search"].firstMatch
        let launcher = app.buttons["task-sidebar-search"].firstMatch
        XCTAssertTrue(launcher.isHittable)
        XCTAssertLessThan(launcher.frame.maxX, newest.frame.midX)
        XCTAssertGreaterThan(launcher.frame.midY, list.frame.midY,
                             "The search bar floats at the bottom of the Tasks sidebar.")
        XCTAssertLessThan(launcher.frame.maxX, list.frame.maxX,
                          "Search stays inside the sidebar instead of spreading over the detail pane.")
        XCTAssertGreaterThan(newest.frame.minX - list.frame.maxX, 14,
                             "Detail cards need clearance from the split divider.")

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Landscape Tasks with newest logs in detail"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let verifiedSidebarWidth = launcher.frame.width
        launcher.tap()
        let close = app.buttons["workspace-close-search"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 7), app.debugDescription)
        XCTAssertTrue(keyboard.waitForExistence(timeout: 7), "The promoted native field must gain keyboard focus.")
        XCTAssertGreaterThan(search.frame.width, verifiedSidebarWidth + 70)
        XCTAssertGreaterThan(search.frame.maxX, list.frame.maxX, "The active field crosses the split divider.")
        XCTAssertLessThanOrEqual(close.frame.maxY, keyboard.frame.minY + 2)
        search.typeText("work")
        XCTAssertEqual(search.value as? String, "work")
        let editing = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        editing.name = "Tasks search with explicit dismiss above the keyboard"
        editing.lifetime = .keepAlways
        add(editing)
        close.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 7))
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertEqual(launcher.value as? String, "work", "Closing search keeps the filter text.")
        XCTAssertLessThan(launcher.frame.maxX, list.frame.maxX, "The search control returns to the sidebar.")
        XCTAssertTrue(newest.exists, "Dismissing the keyboard must not clear the selected task.")
        assertNoFocusRebound(keyboard: keyboard)
        launcher.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "work")
        close.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 7))
        assertNoFocusRebound(keyboard: keyboard)
        #endif
    }

    @MainActor
    private func assertNoFocusRebound(keyboard: XCUIElement) {
        let reopened = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: keyboard)
        reopened.isInverted = true
        wait(for: [reopened], timeout: 1.5)
    }

}
