import XCTest
import UIKit

final class HomeDashboardTests: XCTestCase {
    @MainActor
    func testGlobalSearchNativeGroupedResultsAndExactNavigation() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires isolated Home global search fixture.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18553"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        let entry = app.buttons["home-global-search-entry"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 12), app.debugDescription)
        entry.tap()
        let field = app.textFields["home-global-search-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        let submit = app.buttons["home-global-search-submit"].firstMatch
        XCTAssertFalse(submit.isEnabled)
        if UIDevice.current.userInterfaceIdiom == .pad {
            // The iPad simulator intermittently waits 60 seconds for a
            // nonexistent keyboard animation completion after separate
            // type/tap actions. Use the native keyboard Search action,
            // which dismisses the keyboard in the same input gesture.
            if !app.keyboards.firstMatch.exists { field.tap() }
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
            field.typeText("slow\n")
        } else {
            field.tap(); field.typeText("slow")
            submit.tap()
        }
        // Replacing a submitted query invalidates the entire old generation.
        field.tap()
        let clear = app.buttons["Clear search"].firstMatch
        if clear.exists { clear.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        if UIDevice.current.userInterfaceIdiom == .pad {
            field.typeText("needle\n")
        } else {
            field.tap(); field.typeText("needle")
            submit.tap()
        }
        let list = app.descendants(matching: .any)["home-global-search-results"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 12))
        func hit(_ suffix: String) -> XCUIElement { app.buttons["home-search-hit-" + suffix].firstMatch }
        func reveal(_ element: XCUIElement) {
            for _ in 0..<16 {
                if element.exists && element.isHittable { return }
                if element.exists && element.frame.midY < list.frame.minY { list.swipeDown(velocity: .slow) }
                else { list.swipeUp(velocity: .slow) }
            }
            XCTAssertTrue(element.isHittable, app.debugDescription)
        }
        let chat = hit("chats-sample")
        XCTAssertTrue(chat.waitForExistence(timeout: 18), app.debugDescription)
        let searchBounds = XCTAttachment(screenshot: app.screenshot())
        searchBounds.name = "Home search first grouped result and native controls"
        searchBounds.lifetime = .keepAlways; add(searchBounds)
        if app.windows.firstMatch.frame.width >= 900 {
            // Results read as a centered column rather than a desktop-wide
            // row. Controls and results should occupy the same visual gutter.
            XCTAssertTrue(chat.isHittable)
            XCTAssertLessThanOrEqual(chat.frame.width, 800)
            XCTAssertLessThan(abs(chat.frame.minX - field.frame.minX), 48)
            XCTAssertLessThanOrEqual(chat.frame.maxX, submit.frame.maxX + 28)
        }
        XCTAssertTrue(hit("messages-sample:needle-event").exists)
        XCTAssertTrue(hit("pins-sample:needle-event").exists)
        XCTAssertFalse(app.staticTexts["LOCKED PRIVATE SNIPPET"].exists)
        XCTAssertFalse(app.staticTexts["MISSING PRIVATE SNIPPET"].exists)
        XCTAssertFalse(app.staticTexts["STALE QUERY RESULT"].exists)
        for suffix in ["wiki-needle-wiki", "tasks-job-sample", "todos-needle-todo", "files-needle-file", "mail-needle-primary:shared:opaque", "mail-needle-archive:shared:opaque", "notebook-needle-note"] {
            reveal(hit(suffix))
        }
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Home global search categories"
        evidence.lifetime = .keepAlways; add(evidence)
        // Same opaque provider ID in two mail accounts, with different
        // change keys. The chosen account must open the exact message.
        let archive = hit("mail-needle-archive:shared:opaque")
        reveal(archive); archive.tap()
        let subject = app.staticTexts["mail-message-subject"].firstMatch
        XCTAssertTrue(subject.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(subject.label, "Needle archive message")
        XCTAssertTrue(app.staticTexts["Exact needle-archive mail body"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Exact needle-primary mail body"].firstMatch.exists)
        #endif
    }

    @MainActor
    func testGlobalSearchOpensExactMessageEventAndNativeFile() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires isolated Home global search fixture.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18553"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        let entry = app.buttons["home-global-search-entry"].firstMatch
        func start() {
            XCTAssertTrue(entry.waitForExistence(timeout: 12)); entry.tap()
            let field = app.textFields["home-global-search-field"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            if !app.keyboards.firstMatch.exists { field.tap() }
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
            // A single native keyboard Search action avoids two XCTest
            // quiescence waits while the keyboard is still animating.
            field.typeText("needle\n")
        }
        start()
        let list = app.descendants(matching: .any)["home-global-search-results"].firstMatch
        let file = app.buttons["home-search-hit-files-needle-file"].firstMatch
        for _ in 0..<12 {
            if file.isHittable { break }
            if file.exists && file.frame.midY < list.frame.minY { list.swipeDown(velocity: .slow) }
            else { list.swipeUp(velocity: .slow) }
        }
        XCTAssertTrue(file.isHittable, app.debugDescription); file.tap()
        XCTAssertTrue(app.staticTexts["Exact global-search file metadata"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        let back = app.navigationBars.firstMatch.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8)); back.tap()
        XCTAssertTrue(list.waitForExistence(timeout: 12), app.debugDescription)
        let message = app.buttons["home-search-hit-messages-sample:needle-event"].firstMatch
        for _ in 0..<12 { if message.isHittable { break }; list.swipeDown(velocity: .slow) }
        XCTAssertTrue(message.isHittable, app.debugDescription); message.tap()
        XCTAssertTrue(app.staticTexts["Exact global-search message content"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        #endif
    }
    @MainActor
    func testGlobalSearchMailBackRetainsSearchOnCompactScreen() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires isolated Home global search fixture.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18553"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }
        let entry = app.buttons["home-global-search-entry"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 12)); entry.tap()
        let field = app.textFields["home-global-search-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        if !app.keyboards.firstMatch.exists { field.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        field.typeText("needle\n")
        let list = app.descendants(matching: .any)["home-global-search-results"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let archive = app.buttons["home-search-hit-mail-needle-archive:shared:opaque"].firstMatch
        for _ in 0..<14 {
            if archive.isHittable { break }
            if archive.exists && archive.frame.midY < list.frame.minY { list.swipeDown(velocity: .slow) }
            else { list.swipeUp(velocity: .slow) }
        }
        XCTAssertTrue(archive.isHittable, app.debugDescription); archive.tap()
        let subject = app.staticTexts["mail-message-subject"].firstMatch
        XCTAssertTrue(subject.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(subject.label, "Needle archive message")
        XCTAssertTrue(app.staticTexts["Exact needle-archive mail body"].firstMatch.exists)
        let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? app.navigationBars.firstMatch.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8)); back.tap()
        XCTAssertTrue(list.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(field.value as? String, "needle")
        #endif
    }

    @MainActor
    func testHomeChatsCarouselRotatesPausesAndOpensExactSession() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the isolated Home carousel fixture.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = String(UUID().uuidString.dropLast(12)) + "000000000399"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18443"
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }

        let scroll = app.scrollViews["home-dashboard"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 12))
        let next = app.buttons["home-chat-next"].firstMatch
        let previous = app.buttons["home-chat-previous"].firstMatch
        let play = app.buttons["home-chat-playback"].firstMatch
        let position = app.descendants(matching: .any)["home-chat-position"].firstMatch
        func row(_ sid: String) -> XCUIElement { app.buttons["home-row-chat-" + sid].firstMatch }
        XCTAssertTrue(next.waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<8 where !next.isHittable || !previous.isHittable {
            scroll.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(next.isHittable && previous.isHittable, app.debugDescription)
        XCTAssertTrue(position.waitForExistence(timeout: 8))
        XCTAssertTrue(position.label.contains("of 3"), position.debugDescription)
        XCTAssertFalse(row("locked-carousel").exists)
        XCTAssertFalse(row("builtin-carousel").exists)
        // Verify automatic advance, rather than relying on manual controls.
        let initial = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home-row-chat-")).firstMatch
        let firstID = initial.identifier
        let initialHeight = initial.frame.height
        let changed = NSPredicate { _, _ in
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home-row-chat-")).firstMatch
            return row.exists && row.identifier != firstID
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: changed, object: nil)], timeout: 12), .completed)
        previous.tap()
        XCTAssertEqual(play.label, "Resume session rotation")
        for _ in 0..<3 where !row("sample").exists { next.tap() }
        let sample = row("sample")
        XCTAssertTrue(sample.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(sample.isHittable)
        let stableFrame = sample.frame
        XCTAssertEqual(stableFrame.height, initialHeight, accuracy: 2, "Long vs short titles and previews must retain card height.")
        let preview = NSPredicate(format: "label CONTAINS %@", "Exact carousel preview sample")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: preview, object: sample)], timeout: 8), .completed)
        let stillSelected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !sample.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [stillSelected], timeout: 8), .timedOut, "Manual paging must pause automatic rotation.")
        XCTAssertEqual(sample.frame.height, stableFrame.height, accuracy: 2)
        let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        evidence.name = "Home Chats native carousel, paused on exact session"
        evidence.lifetime = .keepAlways; add(evidence)
        if UIDevice.current.userInterfaceIdiom != .pad {
            // Resume and immediately leave the card's visible region.
            play.tap()
            for _ in 0..<4 where sample.isHittable { scroll.swipeUp(velocity: .fast) }
            XCTAssertFalse(sample.isHittable)
            // Its accessibility node may remain in the non-lazy masonry;
            // do not rely on off-screen AX availability until returning.
            RunLoop.current.run(until: Date().addingTimeInterval(8))
            for _ in 0..<8 where !next.isHittable { scroll.swipeDown(velocity: .fast) }
            XCTAssertTrue(next.isHittable, app.debugDescription)
            XCTAssertTrue(sample.exists, "An off-screen carousel must not advance.")
            play.tap() // Pause again before tapping the selected session.
        }
        sample.tap()
        XCTAssertTrue(app.staticTexts["Exact carousel preview sample"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        #endif
    }

    @MainActor
    func testHomeCarouselPreviewRecoversOnNextActivation() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the isolated transient preview fixture.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = String(UUID().uuidString.dropLast(12)) + "000000000400"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18443"
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        let scroll = app.scrollViews["home-dashboard"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 12))
        let next = app.buttons["home-chat-next"].firstMatch
        let previous = app.buttons["home-chat-previous"].firstMatch
        let play = app.buttons["home-chat-playback"].firstMatch
        let sample = app.buttons["home-row-chat-sample"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<8 where !next.isHittable || !previous.isHittable { scroll.swipeUp(velocity: .slow) }
        XCTAssertTrue(next.isHittable && previous.isHittable, app.debugDescription)
        if play.exists && play.label == "Pause session rotation" { play.tap() }
        for _ in 0..<3 where !sample.exists { next.tap() }
        XCTAssertTrue(sample.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(sample.isHittable)
        let preview = NSPredicate(format: "label CONTAINS %@", "Exact carousel preview sample")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: preview, object: sample)], timeout: 2.0), .timedOut,
                       "First activation should display fallback, not a tight retry loop.")
        next.tap()
        XCTAssertFalse(sample.exists, "Must actually leave the failing card.")
        previous.tap()
        XCTAssertTrue(sample.waitForExistence(timeout: 8))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: preview, object: sample)], timeout: 8), .completed,
                       "Preview must recover after reactivation with an unchanged roster timestamp.")
        #endif
    }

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
        // No tab tap: the initial workspace must open directly on Home.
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
    func testHomeIsDefaultAndForegroundPreservesChats() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the isolated loopback fixture.")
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
        let home = app.scrollViews["home-dashboard"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 15), "Cold launch must open Home without a tap.")
        selectChatsTab(in: app)
        let groups = app.buttons["chat-scope-all"].firstMatch
        XCTAssertTrue(groups.waitForExistence(timeout: 15))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(groups.waitForExistence(timeout: 12), "Foreground recovery must preserve Chats.")
        app.terminate()
        app.launch()
        XCTAssertTrue(home.waitForExistence(timeout: 15), "Relaunch must restore the default Home tab.")
        #endif
    }

    @MainActor
    func testHomeExactFilesAndTodosIncludingAttention() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires isolated gallery fixture.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = String(UUID().uuidString.prefix(23)) + "-000000000264"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18472"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        let scroll = app.scrollViews["home-dashboard"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 15))

        func reveal(_ id: String) throws -> XCUIElement {
            let row = app.buttons[id].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
            // A partially visible row can be reported hittable even while
            // its center is behind the floating native navigation bar.
            for _ in 0..<16 {
                let top = max(scroll.frame.minY, app.navigationBars.firstMatch.frame.maxY) + 14
                let bottom = scroll.frame.maxY - 45
                if row.isHittable && row.frame.midY > top && row.frame.midY < bottom { return row }
                if row.frame.midY <= top { scroll.swipeDown(velocity: .slow) }
                else { scroll.swipeUp(velocity: .slow) }
            }
            XCTFail("Home row not in unobscured content: " + id + " " + app.debugDescription)
            return row
        }
        func returnHome() throws {
            let back = try XCTUnwrap(app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
                ?? app.navigationBars.firstMatch.buttons.firstMatch)
            XCTAssertTrue(back.isHittable, app.debugDescription)
            back.tap()
            XCTAssertTrue(scroll.waitForExistence(timeout: 12), app.debugDescription)
        }
        try reveal("home-row-file-home-file-exact").tap()
        XCTAssertTrue(app.staticTexts["Exact Home file metadata"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Wrong Home file metadata"].firstMatch.exists)
        try returnHome()
        // Attention uses the same exact destination as the ordinary Todo card.
        try reveal("home-row-todos-home-todo-attention").tap()
        XCTAssertTrue(app.staticTexts["Exact attention Todo brief"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Wrong Todo brief"].firstMatch.exists)
        try returnHome()
        try reveal("home-row-todos-home-todo-regular").tap()
        XCTAssertTrue(app.staticTexts["Exact regular Todo brief"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Exact attention Todo brief"].firstMatch.exists)
        try returnHome()
        #endif
    }

    @MainActor
    func testHomeExactMailNotebookAndSystemStatus() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the isolated Home fixture.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = String(UUID().uuidString.prefix(23)) + "-000000000260"
        if let port = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] {
            app.launchEnvironment["TM_UI_FIXTURE_PORT"] = port
        }
        if ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" {
            app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        }
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }

        let side = app.buttons["workspace-side-tab-home"].firstMatch
        let native = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", "Home", "house")).firstMatch
        let home = side.exists ? side : native.exists ? native : app.tabBars.buttons["Home"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 15))
        home.tap()
        let scroll = app.scrollViews["home-dashboard"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))

        func reveal(_ element: XCUIElement) {
            // Start from the preserved Home scroll position. If we've passed
            // the target, return up and then reveal it normally.
            for _ in 0..<8 {
                if element.isHittable { return }
                if element.exists && element.frame.midY < scroll.frame.minY {
                    scroll.swipeDown(velocity: .slow)
                } else {
                    scroll.swipeUp(velocity: .slow)
                }
            }
            XCTAssertTrue(element.isHittable, app.debugDescription)
        }

        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name + (wide ? " iPad" : " iPhone")
            image.lifetime = .keepAlways
            add(image)
        }

        let attention = app.descendants(matching: .any)["home-attention"].firstMatch
        XCTAssertTrue(attention.waitForExistence(timeout: 15), app.debugDescription)
        let waiting = app.buttons.matching(identifier: "home-row-todos-todo-waiting")
        XCTAssertEqual(waiting.count, 1, "An attention row must not repeat in Todos.")
        if wide {
            let tasks = app.buttons["home-module-tasks"].firstMatch
            let chats = app.buttons["home-module-chats"].firstMatch
            XCTAssertLessThan(attention.frame.width, scroll.frame.width * 0.70, "Priority card shares a masonry column.")
            XCTAssertLessThan(abs(attention.frame.minY - tasks.frame.minY), 32)
            XCTAssertLessThanOrEqual(attention.frame.maxY, chats.frame.minY + 2)
        }
        capture("Home Needs attention masonry card")
        let mail = app.buttons["home-row-mail-home-archive:shared:opaque"].firstMatch
        let mailHeader = app.buttons["home-module-mail"].firstMatch
        reveal(mailHeader)
        XCTAssertTrue(mail.waitForExistence(timeout: 15), app.debugDescription)
        reveal(mail)
        mail.tap()
        let subject = app.staticTexts["mail-message-subject"].firstMatch
        XCTAssertTrue(subject.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(subject.label, "Archive fixture digest")
        XCTAssertTrue(app.staticTexts["Archive account exact body"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Primary account exact body"].firstMatch.exists)
        if !wide {
            let account = app.descendants(matching: .any)["mail-home-account-context"].firstMatch
            XCTAssertTrue(account.exists)
            XCTAssertTrue(account.label.contains("Archive fixture mailbox"))
            XCTAssertTrue(app.buttons["mail-home-open-inbox"].firstMatch.exists)
        } else {
            XCTAssertTrue(app.staticTexts["Archive fixture mailbox"].firstMatch.exists)
        }
        capture("Home exact Mail message")

        let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? app.navigationBars.firstMatch.buttons.firstMatch
        XCTAssertTrue(back.isHittable, app.debugDescription)
        back.tap()
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))

        let note = app.buttons["home-row-note-home-exact-note"].firstMatch
        let noteHeader = app.buttons["home-module-notebook"].firstMatch
        reveal(noteHeader)
        XCTAssertTrue(note.waitForExistence(timeout: 12), app.debugDescription)
        reveal(note)
        note.tap()
        let noteTitle = app.staticTexts["notebook-detail-title"].firstMatch
        XCTAssertTrue(noteTitle.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(noteTitle.label, "Home exact notebook note")
        let folder = app.descendants(matching: .any)["notebook-detail-folder"].firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(folder.label.contains("Archive notes"), folder.debugDescription)
        capture("Home exact Notebook note")
        let close = try XCTUnwrap(app.buttons.matching(identifier: "notebook-close").allElementsBoundByIndex.first(where: \.isHittable))
        close.tap()
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))

        let systemHeader = app.buttons["home-module-system"].firstMatch
        reveal(systemHeader)
        let cpu = app.descendants(matching: .any)["home-system-cpu"].firstMatch
        XCTAssertTrue(cpu.waitForExistence(timeout: 12), app.debugDescription)
        reveal(cpu)
        XCTAssertEqual(cpu.value as? String, "23%")
        let memory = app.descendants(matching: .any)["home-system-memory"].firstMatch
        XCTAssertEqual(memory.value as? String, "89%, High usage")
        let disk = app.descendants(matching: .any)["home-system-disk"].firstMatch
        XCTAssertEqual(disk.value as? String, "95%, Critical usage")
        // Default text sizing permits true side-by-side rings, not giant bars.
        XCTAssertLessThan(abs(cpu.frame.midY - memory.frame.midY), 25)
        XCTAssertGreaterThan(memory.frame.midX, cpu.frame.midX)
        XCTAssertGreaterThan(disk.frame.midX, memory.frame.midX)
        capture("Home compact system gauge rings")

        if wide {
            // At full iPad size these cards occupy independent columns.
            // Wiki's unsupported fixture endpoint intentionally makes it
            // shorter than Tasks or Chats, exposing row-height gaps that a
            // regular LazyVGrid would insert.
            let ch = app.buttons["home-module-chats"].firstMatch
            let ta = app.buttons["home-module-tasks"].firstMatch
            let wi = app.buttons["home-module-wiki"].firstMatch
            let se = app.buttons["home-module-sentinel"].firstMatch
            let no = app.buttons["home-module-notifications"].firstMatch
            let td = app.buttons["home-module-todos"].firstMatch
            let fi = app.buttons["home-module-files"].firstMatch
            reveal(ch)
            let twoColumns = abs(wi.frame.minX - ch.frame.minX) < 4
            if twoColumns {
                XCTAssertGreaterThan(abs(wi.frame.minY - no.frame.minY), 7,
                                     "Second-row cards should advance by their own column heights.")
            } else {
                XCTAssertGreaterThan(max(se.frame.minY, max(no.frame.minY, td.frame.minY)) -
                                     min(se.frame.minY, min(no.frame.minY, td.frame.minY)), 7,
                                     "Second-row cards should advance by their own column heights.")
            }
            XCTAssertGreaterThan(ta.frame.minX, ch.frame.minX)
            let nextInChatColumn = twoColumns ? wi : se
            let chatRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home-row-chat-"))
                .allElementsBoundByIndex.filter { abs($0.frame.minX - ch.frame.minX) < 5 && $0.frame.minY >= ch.frame.maxY }
            let lastChatRowBottom = try XCTUnwrap(chatRows.map { $0.frame.maxY }.max())
            let carouselNext = app.buttons["home-chat-next"].firstMatch
            let contentBottom = carouselNext.exists ? max(lastChatRowBottom, carouselNext.frame.maxY) : lastChatRowBottom
            XCTAssertLessThanOrEqual(nextInChatColumn.frame.minY - contentBottom, 54,
                                    "Avoid reserving the tallest neighboring card's height; next card follows with just native insets and spacing.")
            let columnsBefore = [ch, ta, wi, se, no, td, fi].map { $0.frame.minX }
            let refresh = app.buttons["home-refresh"].firstMatch
            XCTAssertTrue(refresh.isHittable)
            if !refresh.isEnabled {
                let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: refresh)
                XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 12), .completed)
            }
            refresh.tap()
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: refresh)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 15), .completed)
            for (before, after) in zip(columnsBefore, [ch, ta, wi, se, no, td, fi].map { $0.frame.minX }) {
                XCTAssertEqual(before, after, accuracy: 2, "Refresh must not migrate a card to another column.")
            }
            capture("Home independent masonry columns")
        }
        #endif
    }

    @MainActor
    func testHomeReorderAndSentinelExactProbe() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the isolated Home fixture.")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = String(UUID().uuidString.prefix(23)) + "-000000000263"
        if let port = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] { app.launchEnvironment["TM_UI_FIXTURE_PORT"] = port }
        if ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" { app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1" }
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        func openHome() {
            app.launch()
            let side = app.buttons["workspace-side-tab-home"].firstMatch
            let native = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", "Home", "house")).firstMatch
            let home = side.exists ? side : native.exists ? native : app.tabBars.buttons["Home"].firstMatch
            XCTAssertTrue(home.waitForExistence(timeout: 15)); home.tap()
        }
        openHome()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        let scroll = app.scrollViews["home-dashboard"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        let sentinelRow = app.buttons["home-row-sentinel-fixture-probe"].firstMatch
        for _ in 0..<6 where !sentinelRow.isHittable { scroll.swipeUp(velocity: .slow) }
        XCTAssertTrue(sentinelRow.waitForExistence(timeout: 15), app.debugDescription)
        let summary = app.staticTexts["home-summary-sentinel"].firstMatch
        XCTAssertTrue(summary.label.contains("1 healthy"))
        sentinelRow.tap()
        XCTAssertTrue(app.navigationBars["Fixture health probe"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.webViews["plugin-web-view"].exists)
        let close = app.buttons.matching(identifier: "sentinel-close").allElementsBoundByIndex.first(where: \.isHittable)
        XCTAssertNotNil(close); close?.tap()
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        let edit = app.buttons["home-edit-layout"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 8)); edit.tap()
        let sentinel = app.descendants(matching: .any)["home-layout-sentinel"].firstMatch
        let chats = app.descendants(matching: .any)["home-layout-chats"].firstMatch
        XCTAssertTrue(sentinel.waitForExistence(timeout: 8), app.debugDescription); XCTAssertTrue(chats.exists)
        XCTAssertGreaterThan(sentinel.frame.minY, chats.frame.minY)
        let reorder = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND (label CONTAINS[c] %@ OR label CONTAINS %@)", "Sentinel Probe", "Reorder", "排序")).firstMatch
        let cell = app.cells.containing(.any, identifier: "home-layout-sentinel").firstMatch
        let chatCell = app.cells.containing(.any, identifier: "home-layout-chats").firstMatch
        let source = reorder.exists && reorder.isHittable ? reorder.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            : (cell.exists ? cell : sentinel).coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
        let drop = (chatCell.exists ? chatCell : chats).coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.1))
        source.press(forDuration: 0.5, thenDragTo: drop, withVelocity: .slow, thenHoldForDuration: 1.0)
        let reordered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            sentinel.exists && chats.exists && sentinel.frame.minY < chats.frame.minY
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reordered], timeout: 8), .completed,
                       "Moving the native reorder handle changes the draft.")
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Home layout editor reordered Sentinel"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.buttons["home-layout-done"].tap()
        app.terminate()
        openHome()
        XCTAssertTrue(edit.waitForExistence(timeout: 8)); edit.tap()
        XCTAssertTrue(sentinel.waitForExistence(timeout: 8))
        XCTAssertLessThan(sentinel.frame.minY, chats.frame.minY, "Saved layout survives app relaunch.")
        let reset = app.buttons["home-layout-reset"].firstMatch
        for _ in 0..<5 where !reset.isHittable { app.swipeUp() }
        XCTAssertTrue(reset.waitForExistence(timeout: 8)); reset.tap()
        app.buttons["home-layout-done"].tap()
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
