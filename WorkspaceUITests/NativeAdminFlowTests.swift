import XCTest

final class NativeAdminFlowTests: XCTestCase {
    @MainActor private func openMore(_ module: String, landscape: Bool = false, plaintext: Bool = false) throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a loopback fixture on the simulator host.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = plaintext ? "18523" : "18521"
        if plaintext { app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1" }
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        let card = app.buttons["more-module-" + module].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        if !card.isHittable { app.swipeUp() }
        card.tap()
        return app
        #endif
    }

    @MainActor func testNotificationHistoryFilters() throws {
        try checkNotificationHistoryFilters(landscape: false)
    }

    @MainActor func testLandscapeNotificationHistoryFilters() throws {
        try checkNotificationHistoryFilters(landscape: true)
    }

    @MainActor private func checkNotificationHistoryFilters(landscape: Bool) throws {
        let app = try openMore("notifications", landscape: landscape, plaintext: true)
        if landscape && UIDevice.current.userInterfaceIdiom == .pad {
            let bar = app.navigationBars["Notifications"].firstMatch
            let period = bar.descendants(matching: .any)["notifications-history-period"].firstMatch
            XCTAssertTrue(period.waitForExistence(timeout: 8))
            XCTAssertEqual(period.label, "Last 12 hours")
            XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "Last 12 hours")).count, 1)
        }
        let bark = app.buttons["notification-441"]
        let webhook = app.buttons["notification-442"]
        let local = app.buttons["notification-443"]
        XCTAssertTrue(bark.waitForExistence(timeout: 10))
        XCTAssertTrue(webhook.exists)

        let event = app.descendants(matching: .any)["notifications-event-filter"].firstMatch
        let channel = app.descendants(matching: .any)["notifications-channel-filter"].firstMatch
        func select(_ title: String, in picker: XCUIElement) {
            XCTAssertTrue(picker.waitForExistence(timeout: 5))
            picker.tap()
            let choice = app.buttons[title].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            choice.tap()
        }
        select("Task Done", in: event)
        XCTAssertTrue(bark.exists)
        XCTAssertTrue(webhook.exists)
        XCTAssertFalse(local.exists)
        select("Webhook", in: channel)
        XCTAssertFalse(bark.exists)
        XCTAssertTrue(webhook.exists)
        webhook.tap()
        let message = app.staticTexts["notification-detail-body"]
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        if landscape && UIDevice.current.userInterfaceIdiom == .pad {
            let reader = app.collectionViews.containing(.staticText, identifier: "notification-detail-body").firstMatch
            let divider = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Column width")).firstMatch
            XCTAssertTrue(reader.exists, app.debugDescription)
            XCTAssertTrue(divider.exists, app.debugDescription)
            XCTAssertGreaterThan(reader.frame.minX - divider.frame.midX, 16,
                                 "The details list must not touch the divider.")
            XCTAssertLessThanOrEqual(reader.frame.width, 761,
                                     "Long messages should have a bounded reading column.")
            let eventLabel = reader.staticTexts["Event"].firstMatch
            XCTAssertTrue(eventLabel.exists, reader.debugDescription)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Notifications – wide detail with gutters"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        if app.navigationBars["Notification"].exists {
            app.navigationBars["Notification"].buttons.firstMatch.tap()
        }
        XCTAssertTrue(webhook.waitForExistence(timeout: 8))
        XCTAssertFalse(bark.exists)
        select("Waiting User", in: event)
        XCTAssertTrue(app.staticTexts["No matching notifications"].waitForExistence(timeout: 6))
        app.buttons["notifications-clear-filters"].tap()
        XCTAssertTrue(bark.waitForExistence(timeout: 6))
        XCTAssertTrue(webhook.exists)
    }

    @MainActor func testNotificationSourceSettingsPersistOnlyConfirmedChange() throws {
        let app = try openMore("notifications", landscape: UIDevice.current.userInterfaceIdiom == .pad, plaintext: true)
        let settings = app.buttons["notifications-settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let awaiting = app.switches["notifications-source-awaiting"].firstMatch
        XCTAssertTrue(awaiting.waitForExistence(timeout: 8))
        XCTAssertEqual(awaiting.value as? String, "1")
        try assertRightRailMatchesCanvas(app, "Notification source settings")
        let save = app.buttons["notifications-save"].firstMatch
        if !save.isHittable { app.swipeUp() }
        XCTAssertFalse(save.isEnabled)
        if !awaiting.isHittable { app.collectionViews.firstMatch.swipeDown() }
        let nativeSwitch = awaiting.descendants(matching: .switch).firstMatch
        if nativeSwitch.exists {
            nativeSwitch.tap()
        } else {
            awaiting.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        XCTAssertEqual(awaiting.value as? String, "0", awaiting.debugDescription)
        for _ in 0..<3 where !save.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(save.isHittable && save.isEnabled, save.debugDescription)
        save.tap()
        let confirm = app.alerts["Save notification settings?"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Cancel"].tap()
        XCTAssertFalse(app.staticTexts["notifications-settings-message"].exists)
        save.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Notification settings saved."].waitForExistence(timeout: 8))
        app.navigationBars["Notification Settings"].buttons.firstMatch.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(awaiting.waitForExistence(timeout: 8))
        XCTAssertEqual(awaiting.value as? String, "0")
        XCTAssertEqual(app.switches["notifications-source-webhook"].firstMatch.value as? String, "1")
    }

    @MainActor func testExecutorUnlockAndRawRunLog() throws {
        try checkExecutorUnlock(plaintext: false)
    }

    @MainActor func testHTTPExecutorUnlockAndRawRunLog() throws {
        try checkExecutorUnlock(plaintext: true)
    }

    @MainActor func testLandscapeHTTPExecutorRetainsDirectory() throws {
        try checkExecutorUnlock(plaintext: true, landscape: true)
    }

    @MainActor private func checkExecutorUnlock(plaintext: Bool, landscape: Bool = false) throws {
        let app = try openMore("executors", landscape: landscape, plaintext: plaintext)
        let field = app.secureTextFields["executors-password"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        let wideFilter = app.switches["executors-wide-online-only"]
        XCTAssertFalse(wideFilter.exists, "The unlock screen must not show the directory filter.")
        XCTAssertEqual(app.descendants(matching: .any)["executors-http-warning"].exists, plaintext)
        field.tap()
        if app.keyboards.firstMatch.exists {
            field.typeText("fixture-password\n")
        } else {
            field.typeText("fixture-password")
            app.buttons["Unlock"].tap()
        }
        let executor = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixture executor")).firstMatch
        XCTAssertTrue(executor.waitForExistence(timeout: 8))
        if landscape {
            XCTAssertTrue(wideFilter.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(wideFilter.isHittable)
            XCTAssertLessThan(wideFilter.frame.midY, executor.frame.midY)
        } else {
            XCTAssertFalse(wideFilter.exists, "Compact keeps its inline filter.")
        }
        executor.tap()
        let run = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Synthetic audit entry")).firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: 8), app.debugDescription)
        if landscape {
            XCTAssertTrue(executor.isHittable)
            XCTAssertLessThan(executor.frame.midX, run.frame.midX)
        }
        run.tap()
        XCTAssertTrue(app.staticTexts["Verified fixture run output"].waitForExistence(timeout: 8))
    }

    @MainActor func testExecutorLiveLogReadsOnlyNewBytes() throws {
        try checkLiveExecutor(landscape: false)
    }

    @MainActor func testLandscapeExecutorLiveLogReadsOnlyNewBytes() throws {
        try checkLiveExecutor(landscape: true)
    }

    @MainActor private func checkLiveExecutor(landscape: Bool) throws {
        continueAfterFailure = false
        let app = try openMore("executors", landscape: landscape, plaintext: true)
        let field = app.secureTextFields["executors-password"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("fixture-password\n")
        let executor = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixture executor")).firstMatch
        XCTAssertTrue(executor.waitForExistence(timeout: 8), app.debugDescription)
        executor.tap()
        let run = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Synthetic audit entry")).firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: 8))
        run.tap()
        let output = app.staticTexts["executor-log-output"].firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(output.label, "Verified fixture run output")
        let follow = app.buttons["executor-live-log-toggle"].firstMatch
        XCTAssertEqual(follow.label, "Follow live log")
        follow.tap()
        let final = app.staticTexts["Verified fixture run output · live line 日志"].firstMatch
        XCTAssertTrue(final.waitForExistence(timeout: 10), app.debugDescription)
        let stopped = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: follow)
        XCTAssertEqual(XCTWaiter.wait(for: [stopped], timeout: 8), .completed)
        XCTAssertTrue(app.staticTexts["Status, Done"].firstMatch.exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Exit code, 0"].firstMatch.exists, app.debugDescription)
    }

    @MainActor func testPluginConfirmedStartAndLogs() throws {
        let app = try openMore("plugins")
        let manage = app.buttons["Manage"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 8), app.debugDescription)
        manage.tap()
        let plugin = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixture plugin")).firstMatch
        XCTAssertTrue(plugin.waitForExistence(timeout: 8))
        plugin.tap()
        let start = app.buttons["Start"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        app.buttons["Start Fixture plugin"].tap()
        XCTAssertTrue(app.buttons["Restart"].waitForExistence(timeout: 8))
        app.buttons["Logs"].tap()
        XCTAssertTrue(app.staticTexts["Verified fixture plugin output"].waitForExistence(timeout: 8))
    }
    @MainActor func testPluginLiveLogsAreOptInAndStop() throws {
        try checkPluginLiveLogs(landscape: false)
    }

    @MainActor func testLandscapePluginLiveLogsAreOptInAndStop() throws {
        try checkPluginLiveLogs(landscape: true)
    }

    @MainActor private func checkPluginLiveLogs(landscape: Bool) throws {
        continueAfterFailure = false
        let app = try openMore("plugins", landscape: landscape, plaintext: true)
        let manage = app.buttons["Manage"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 8), app.debugDescription)
        manage.tap()
        let plugin = app.buttons["plugin-manage-fixture-plugin"].firstMatch
        XCTAssertTrue(plugin.waitForExistence(timeout: 8), app.debugDescription)
        plugin.tap()
        let logs = app.buttons["Logs"].firstMatch
        XCTAssertTrue(logs.waitForExistence(timeout: 8), app.debugDescription)
        logs.tap()
        let output = app.staticTexts["plugin-log-output"].firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(output.label, "Verified fixture plugin output")
        let toggle = app.buttons["plugin-live-logs-toggle"].firstMatch
        XCTAssertEqual(toggle.label, "Start live updates")
        toggle.tap()
        let appended = app.staticTexts["Verified fixture plugin output · live line 日志"].firstMatch
        XCTAssertTrue(appended.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(toggle.label, "Stop live updates")
        toggle.tap()
        XCTAssertEqual(toggle.label, "Start live updates")
        XCTAssertTrue(appended.exists)
        if landscape {
            XCTAssertTrue(plugin.isHittable)
            XCTAssertLessThan(plugin.frame.midX, output.frame.midX)
            toggle.tap()
            XCTAssertTrue(app.staticTexts["Live"].firstMatch.waitForExistence(timeout: 8))
            app.buttons["Overview"].firstMatch.tap()
            XCTAssertFalse(toggle.exists)
            app.buttons["Logs"].firstMatch.tap()
            XCTAssertTrue(toggle.waitForExistence(timeout: 8))
            XCTAssertEqual(toggle.label, "Start live updates")
            XCTAssertTrue(output.waitForExistence(timeout: 8))
            XCTAssertEqual(output.label, "Verified fixture plugin output")
        }
    }

    @MainActor func testLandscapePluginLaunchAndManagementHierarchy() throws {
        let plaintext = ProcessInfo.processInfo.environment["TM_ADMIN_LAYOUT_HTTP"] == "1"
        let app = try openMore("plugins", landscape: true, plaintext: plaintext)
        try XCTSkipIf(app.windows.firstMatch.frame.width < 1000, "Requires a landscape iPad-size window.")
        XCTAssertTrue(app.staticTexts["Apps"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Built-in"].firstMatch.exists)
        app.buttons["Manage"].firstMatch.tap()
        let plugin = app.buttons["plugin-manage-fixture-plugin"].firstMatch
        XCTAssertTrue(plugin.waitForExistence(timeout: 8), app.debugDescription)
        let title = app.staticTexts["plugins-directory-title"].firstMatch
        let filter = app.descendants(matching: .any)["plugins-status-filter"].firstMatch
        let summary = app.staticTexts["plugins-directory-summary"].firstMatch
        XCTAssertTrue(title.exists && filter.isHittable && summary.exists, app.debugDescription)
        XCTAssertLessThan(title.frame.maxY, plugin.frame.minY)
        XCTAssertLessThan(summary.frame.maxY, plugin.frame.minY)
        XCTAssertFalse(app.buttons["plugin-manage-app:fixture"].exists)
        plugin.tap()
        XCTAssertTrue(app.staticTexts["Identifier"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(plugin.isHittable)
        app.buttons["Configuration"].firstMatch.tap()
        if plaintext {
            XCTAssertTrue(app.staticTexts["Connect over HTTPS to edit this field."].waitForExistence(timeout: 8))
            XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        } else {
            XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        }
        XCTAssertFalse(app.staticTexts["••••test"].exists)
        app.buttons["Logs"].firstMatch.tap()
        let log = app.staticTexts["Verified fixture plugin output"].firstMatch
        XCTAssertTrue(log.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(plugin.isHittable)
        XCTAssertLessThan(plugin.frame.midX, log.frame.midX)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Plugins landscape with retained list and logs"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
