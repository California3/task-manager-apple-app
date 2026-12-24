import XCTest

/// Full display captures from a release-equivalent simulator build and a
/// loopback-only source. A capture follows an accessibility readiness check.
final class GalleryCaptureTests: XCTestCase {

    @MainActor
    private func launch(_ tab: String = "More", module: String? = nil) throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("UI gallery uses isolated sample data on simulators only.")
        #else
        continueAfterFailure = false
        let mode = ProcessInfo.processInfo.environment["TM_GALLERY_MODE"] ?? "portrait"
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18472"
        if ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" {
            app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        }
        let explicitDisplay = mode.hasSuffix("-explicit")
        if mode == "duo-book-forced" || mode == "duo-book-explicit" {
            app.launchEnvironment["TM_UI_DUO_BOOK"] = "1"
        }
        if mode == "duo-book" {
            let hinge = try XCTUnwrap(XCUIDevice.shared.hinge, "This capture requires a Duo simulator with a real simulated hinge.")
            let angle = CGFloat.pi * 115 / 180
            hinge.angle = angle
            XCTAssertEqual(hinge.angle, angle, accuracy: 0.04)
        }
        XCUIDevice.shared.orientation = ["portrait", "duo-outer"].contains(mode) ? .portrait : .landscapeLeft
        app.launch()
        if tab == "Chats" {
            selectChatsTab(in: app)
        } else if tab != "Home" {
            let side = app.buttons["workspace-side-tab-" + tab.lowercased()].firstMatch
            let symbols = ["Wiki": "book", "Tasks": "checklist", "More": "circle.grid.2x2"]
            let native = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", tab, symbols[tab] ?? "")).firstMatch
            let tabBar = app.tabBars.buttons[tab].firstMatch
            // Home cards can share a tab label; always use the actual rail.
            let button: XCUIElement
            if side.waitForExistence(timeout: UIDevice.current.userInterfaceIdiom == .pad ? 8 : 1) { button = side }
            else if native.exists { button = native }
            else { button = tabBar }
            try reveal(button, in: app, scroll: false)
            button.tap()
            if tab == "More" {
                XCTAssertTrue(app.scrollViews["more-modules-grid"].firstMatch.waitForExistence(timeout: 10))
            } else {
                XCTAssertTrue(app.navigationBars[tab].firstMatch.waitForExistence(timeout: 10))
            }
        }
        if explicitDisplay && tab == "More" {
            let grid = app.scrollViews["more-modules-grid"].firstMatch
            for _ in 0..<2 {
                if grid.waitForExistence(timeout: 1) { break }
                let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first { $0.isHittable }
                if let back { back.tap() } else { break }
            }
        }
        if let module {
            let tile = app.buttons["more-module-" + module].firstMatch
            let grid = app.scrollViews["more-modules-grid"].firstMatch
            if mode == "landscape" && app.windows.firstMatch.frame.height < 490,
               tile.waitForExistence(timeout: 6), grid.exists {
                let frame = app.windows.firstMatch.frame
                let aim = frame.minY + frame.height * 0.48
                let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                for _ in 0..<8 {
                    let center = tile.frame
                    if !center.isEmpty, center.midY > frame.minY + 124, center.midY < frame.minY + 256 {
                        origin.withOffset(CGVector(dx: center.midX - frame.minX,
                                                   dy: center.midY - frame.minY)).tap()
                        return app
                    }
                    // Hold at the end of the drag to stop inertia, then use
                    // the visible tile itself instead of its clipped AX center.
                    let amount = max(-122, min(122, center.isEmpty ? -96 : aim - center.midY))
                    let startY = frame.height * (amount < 0 ? 0.65 : 0.34)
                    let start = origin.withOffset(CGVector(dx: frame.width * 0.53, dy: startY))
                    let end = origin.withOffset(CGVector(dx: frame.width * 0.53, dy: startY + amount))
                    start.press(forDuration: 0.12, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.42)
                }
            }
            if tile.waitForExistence(timeout: 5), !tile.isHittable, grid.exists {
                for _ in 0..<6 {
                    let lower = grid.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.64))
                    let upper = grid.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.32))
                    lower.press(forDuration: 0.06, thenDragTo: upper)
                    if tile.isHittable { break }
                }
            }
            try reveal(tile, in: app)
            tile.tap()
        }
        return app
        #endif
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, scroll: Bool = true,
                        file: StaticString = #filePath, line: UInt = #line) throws {
        if element.waitForExistence(timeout: 5), element.isHittable { return }
        if scroll {
            for _ in 0..<3 {
                app.swipeUp()
                if element.exists && element.isHittable { return }
            }
        }
        XCTAssertTrue(element.exists && element.isHittable, "\(element) not visible: \(app.debugDescription)", file: file, line: line)
    }

    @MainActor
    private func capture(_ name: String, confirming element: XCUIElement,
                         file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Not ready for \(name)", file: file, line: line)
        if (ProcessInfo.processInfo.environment["TM_GALLERY_MODE"] ?? "").hasSuffix("-explicit") {
            // XCUI returns the inactive black cover screen even when the app
            // is presented on the inner display. Request the host to capture
            // the explicitly identified display while this page stays visible.
            let nonce = UUID().uuidString
            let directory = FileManager.default.temporaryDirectory
            let checkpoint = directory.appendingPathComponent("tm-gallery-checkpoint")
            let acknowledgment = directory.appendingPathComponent("tm-gallery-ack")
            do {
                try Data((name + "\n" + nonce).utf8).write(to: checkpoint, options: .atomic)
                let end = Date().addingTimeInterval(22)
                repeat {
                    if (try? String(contentsOf: acknowledgment, encoding: .utf8)) == nonce { return }
                    Thread.sleep(forTimeInterval: 0.12)
                } while Date() < end
                XCTFail("No verified frame received from the inner display for \(name).")
            } catch {
                XCTFail("Could not request the inner-screen capture: \(error)")
            }
            return
        }
        let snapshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        snapshot.name = "gallery--" + name
        snapshot.lifetime = .keepAlways
        add(snapshot)
    }

    @MainActor func testChats() throws {
        let app = try launch("Chats")
        let row = app.buttons["chat-session-sample"].firstMatch
        let group = app.buttons["chat-scope-all"].firstMatch
        if !row.exists || !row.isHittable {
            if group.waitForExistence(timeout: 5), group.isHittable { group.tap() }
        }
        try reveal(row, in: app)
        row.tap()
        if ["duo-book", "duo-book-explicit"].contains(ProcessInfo.processInfo.environment["TM_GALLERY_MODE"] ?? "") {
            XCTAssertTrue(app.buttons["chat-book-groups-toggle"].firstMatch.waitForExistence(timeout: 8),
                          "The real simulated hinge should activate the Chats book layout.")
        }
        capture("Chats", confirming: app.buttons["fixed-chat-title"].firstMatch)
    }

    @MainActor func testWiki() throws {
        let app = try launch("Wiki")
        let row = app.buttons["wiki-page-fixture-wiki"].firstMatch
        try reveal(row, in: app)
        row.tap()
        capture("Wiki", confirming: app.staticTexts["Synthetic evidence"].firstMatch)
    }

    @MainActor func testTasks() throws {
        let app = try launch("Tasks")
        let row = app.buttons["workspace-item-job-working"].firstMatch
        try reveal(row, in: app)
        row.tap()
        capture("Tasks", confirming: app.staticTexts["Fixture newest log"].firstMatch)
        try assertRightRailMatchesCanvas(app, "Tasks detail")
    }

    @MainActor func testMore() throws {
        let app = try launch()
        capture("More", confirming: app.buttons["more-module-todos"].firstMatch)
        try assertRightRailMatchesCanvas(app, "More modules")
    }

    @MainActor func testTodos() throws {
        let app = try launch(module: "todos")
        let row = app.buttons["workspace-item-todo-waiting"].firstMatch
        try reveal(row, in: app)
        row.tap()
        if ["duo-book", "duo-book-explicit"].contains(ProcessInfo.processInfo.environment["TM_GALLERY_MODE"] ?? "") {
            XCTAssertTrue(app.descendants(matching: .any)["todos-book-detail"].firstMatch.waitForExistence(timeout: 8),
                          "The real simulated hinge should activate the Todos book layout.")
        }
        capture("Todos", confirming: app.staticTexts["Waiting Todo detail fetched"].firstMatch)
        try assertRightRailMatchesCanvas(app, "Todos detail")
    }

    @MainActor func testFiles() throws {
        let app = try launch(module: "files")
        let row = app.descendants(matching: .any)["global-file-table-fixture"].firstMatch
        try reveal(row, in: app)
        if app.windows.firstMatch.frame.width > 900 {
            let heading = app.descendants(matching: .any)["global-files-directory-heading"].firstMatch
            XCTAssertTrue(heading.exists)
            XCTAssertLessThan(heading.frame.maxY, row.frame.minY)
        }
        row.tap()
        capture("Files", confirming: app.staticTexts["Beijing, CN"].firstMatch)
        try assertRightRailMatchesCanvas(app, "Files detail")
    }

    @MainActor func testSkills() throws {
        let app = try launch(module: "skills")
        let row = app.staticTexts["Fixture tools"].firstMatch
        try reveal(row, in: app)
        row.tap()
        capture("Skills", confirming: app.staticTexts["Verified sample heading"].firstMatch)
    }

    @MainActor func testSkillsCreateArchive() throws {
        guard ProcessInfo.processInfo.environment["TM_UI_TEST_SKILLS_ARCHIVE"] == "1" else {
            throw XCTSkip("Skills archive write requires the opt-in loopback fixture.")
        }
        let app = try launch(module: "skills")
        let row = app.staticTexts["Fixture tools"].firstMatch
        try reveal(row, in: app)
        row.tap()

        let create = app.buttons["skill-create-archive"].firstMatch
        try reveal(create, in: app)
        create.tap()
        let alert = app.alerts["Create a skill archive?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(app.buttons["skill-copy-archive-link"].exists)

        create.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Create archive"].tap()
        let copy = app.buttons["skill-copy-archive-link"].firstMatch
        try reveal(copy, in: app)
        XCTAssertTrue(app.staticTexts["fixture-tools.tar.gz"].exists)
        copy.tap()
        XCTAssertTrue(app.staticTexts["Download link copied."].waitForExistence(timeout: 5))
    }

    @MainActor func testMetrics() throws {
        let app = try launch(module: "metrics")
        let row = app.staticTexts["Fixture Quality"].firstMatch
        try reveal(row, in: app)
        row.tap()
        capture("Metrics", confirming: app.buttons["metrics-row-1"].firstMatch)
    }

    @MainActor func testMail() throws {
        let app = try launch(module: "mails")
        let combined = app.buttons["mail-message-fixture:41:6"].firstMatch
        if !combined.waitForExistence(timeout: 3) {
            let inbox = app.buttons["mail-mailbox-all-inboxes"].firstMatch
            try reveal(inbox, in: app)
            inbox.tap()
        }
        try reveal(combined, in: app)
        combined.tap()
        capture("Mail", confirming: app.staticTexts["mail-message-subject"].firstMatch)
        try assertRightRailMatchesCanvas(app, "Mail message")
    }

    @MainActor func testExecutors() throws {
        let app = try launch(module: "executors")
        let password = app.secureTextFields["executors-password"].firstMatch
        try reveal(password, in: app)
        password.tap()
        if ProcessInfo.processInfo.environment["TM_GALLERY_MODE"] == "landscape" {
            password.typeText("fixture-password\n")
        } else {
            password.typeText("fixture-password")
            let unlock = app.buttons["Unlock"].firstMatch
            try reveal(unlock, in: app)
            unlock.tap()
        }
        let executor = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixture executor")).firstMatch
        try reveal(executor, in: app)
        executor.tap()
        capture("Executors", confirming: app.staticTexts["Run history"].firstMatch)
        try assertRightRailMatchesCanvas(app, "Executors detail")
    }

    @MainActor func testKeyValue() throws {
        let app = try launch(module: "keyvalue")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "fixture.masked")).firstMatch
        try reveal(row, in: app)
        capture("Key-Value", confirming: row)
        if app.windows.firstMatch.frame.width > 900 {
            let heading = app.descendants(matching: .any)["keyvalue-directory-heading"].firstMatch
            XCTAssertTrue(heading.exists)
            XCTAssertLessThan(heading.frame.maxY, row.frame.minY)
        }
        row.tap()
        capture("Key-Value detail", confirming: app.descendants(matching: .any)["kv-value-hidden"].firstMatch)
        try assertRightRailMatchesCanvas(app, "Key-Value detail")
    }

    @MainActor func testNotifications() throws {
        let app = try launch(module: "notifications")
        let row = app.buttons["notification-442"].firstMatch
        try reveal(row, in: app)
        row.tap()
        capture("Notifications", confirming: app.staticTexts["notification-detail-body"].firstMatch)
        try assertRightRailMatchesCanvas(app, "Notifications reading canvas")
    }

    @MainActor func testPlugins() throws {
        let app = try launch(module: "plugins")
        capture("Plugins", confirming: app.staticTexts["Built-in"].firstMatch)
        if app.windows.firstMatch.frame.width > 900 {
            let manage = app.buttons["Manage"].firstMatch
            try reveal(manage, in: app)
            manage.tap()
            let plugin = app.buttons["plugin-manage-fixture-plugin"].firstMatch
            try reveal(plugin, in: app)
            plugin.tap()
            capture("Plugins - Manage detail", confirming: app.buttons["Overview"].firstMatch)
        }
    }

    @MainActor func testWorkspaceSettings() throws {
        let app = try launch(module: "settings")
        let wiki = app.buttons["workspace-settings-page-Wiki"].firstMatch
        try reveal(wiki, in: app)
        capture("Workspace-Settings", confirming: wiki)
        wiki.tap()
        XCTAssertTrue(app.secureTextFields["Server admin key"].firstMatch.waitForExistence(timeout: 8))
        capture("Workspace-Settings detail", confirming: app.secureTextFields["Server admin key"].firstMatch)
        try assertRightRailMatchesCanvas(app, "Workspace Settings detail")
        let mode = ProcessInfo.processInfo.environment["TM_GALLERY_MODE"] ?? "portrait"
        if mode == "portrait" || mode == "duo-outer" {
            XCTAssertTrue(app.navigationBars["Wiki Runtime"].waitForExistence(timeout: 5))
        } else if mode.hasPrefix("duo-inner") || mode.hasPrefix("duo-book")
                    || app.windows.firstMatch.frame.width > 920 {
            XCTAssertTrue(wiki.isHittable, "Wide details should leave the directory visible.")
        }
    }

    @MainActor func testUpdatesScrollDoesNotJumpBetweenMeasuredRows() async throws {
        let app = try launch(module: "updates")
        let scroll = app.scrollViews["updates-scroll"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 8))
        let rows = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "scroll-fixture-"))
        try XCTSkipUnless(rows.firstMatch.waitForExistence(timeout: 3),
                          "Run gallery_host.py with --scroll-stress for mixed-height catalog rows.")
        func visibleAnchor() -> XCUIElement? {
            let viewport = scroll.frame
            return rows.allElementsBoundByIndex.first {
                $0.frame.minY >= viewport.minY + 114 && $0.frame.maxY <= viewport.maxY - 20 && $0.isHittable
            }
        }
        var anchor = visibleAnchor()
        for _ in 0..<4 where anchor == nil {
            scroll.swipeUp(velocity: .slow)
            anchor = visibleAnchor()
        }
        let first = try XCTUnwrap(anchor, "A mixed-height catalog row must be visible away from the scroll edge.")
        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.58))
        let finish = start.withOffset(CGVector(dx: 0, dy: -72))
        let startY = first.frame.minY
        start.press(forDuration: 0.12, thenDragTo: finish, withVelocity: .slow, thenHoldForDuration: 0.35)
        let afterDrag = first.frame.minY
        XCTAssertEqual(startY - afterDrag, 72, accuracy: 24,
                       "Crossing differently sized cards must not cause an estimated-height jump.")
        // The fixture has a background runtime job; at least one unchanged
        // status poll completes while the user reads this catalog position.
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(first.frame.minY, afterDrag, accuracy: 2)
    }

    @MainActor func testUpdates() throws {
        let app = try launch(module: "updates")
        capture("Updates", confirming: app.staticTexts["Distribution & Extensions"].firstMatch)
        let skill = app.buttons["updates-skill-open-fixture-tools"].firstMatch
        try reveal(skill, in: app)
        XCTAssertTrue(app.staticTexts["Not installed"].firstMatch.exists)
        skill.tap()
        XCTAssertTrue(app.staticTexts["Verified sample heading"].firstMatch.waitForExistence(timeout: 16),
                      app.debugDescription)
        let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first { $0.isHittable }
            ?? app.navigationBars.buttons.firstMatch
        try reveal(back, in: app, scroll: false)
        back.tap()

        let plugin = app.buttons["updates-plugin-open-artifacts"].firstMatch
        try reveal(plugin, in: app)
        XCTAssertTrue(app.staticTexts["Ready"].firstMatch.exists)
        let path = app.buttons["updates-runtime-path-codex"].firstMatch
        try reveal(path, in: app)
        path.tap()
        XCTAssertTrue(app.staticTexts["Copied the server path for codex."].firstMatch.waitForExistence(timeout: 8))

        let scroll = app.scrollViews.firstMatch
        let release = app.buttons["updates-release"].firstMatch
        let upper = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.58, dy: 0.26))
        let lower = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.58, dy: 0.72))
        for _ in 0..<6 where !release.isHittable {
            lower.press(forDuration: 0.08, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(release.exists && release.isHittable, app.debugDescription)
        release.tap()
        XCTAssertTrue(app.staticTexts["Scenario updates for the workspace gallery."].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["192.0.2.8:7729"].firstMatch.waitForExistence(timeout: 8))
    }
}
