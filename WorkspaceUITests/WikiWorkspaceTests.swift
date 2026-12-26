import XCTest

final class WikiWorkspaceTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    @MainActor
    func testWikiInputQueueReadsStatusAndOpensResult() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local Wiki fixture")
        #else
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = tablet ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18446"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let wiki = app.buttons["Wiki"].firstMatch
        XCTAssertTrue(wiki.waitForExistence(timeout: 12))
        wiki.tap()
        let entry = app.buttons["wiki-inputs-entry"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.tap()
        let row = app.buttons["wiki-input-input-tested"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        let failed = app.buttons["wiki-input-filter-failed"].firstMatch
        let all = app.buttons["wiki-input-filter-all"].firstMatch
        XCTAssertTrue(failed.waitForExistence(timeout: 5))
        captureWiki("Wiki inputs queue and initial detail")
        try assertRightRailMatchesCanvas(app, "Wiki inputs empty detail")
        failed.tap()
        XCTAssertTrue(app.staticTexts["No matching inputs"].waitForExistence(timeout: 8))
        XCTAssertFalse(row.exists)
        all.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let output = app.buttons["wiki-input-result-page"].firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 8), app.debugDescription)
        if tablet { XCTAssertTrue(row.exists, "The queue stays visible alongside its detail") }
        XCTAssertFalse(app.staticTexts["PRIVATE_FIXTURE_PAYLOAD"].exists)
        captureWiki("Wiki inputs selected result")
        try assertRightRailMatchesCanvas(app, "Wiki input selected")
        output.tap()
        XCTAssertTrue(app.staticTexts["Synthetic evidence"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        try assertRightRailMatchesCanvas(app, "Wiki input result article")
        #endif
    }

    @MainActor
    func testWikiCreatesPastedInputAfterConfirmation() throws {
        let app = try openWikiInputFixture("00000000-0000-4000-8000-000000000096")
        let create = app.buttons["wiki-input-new"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 6))
        create.tap()
        let page = app.buttons["New Wiki Page"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5), app.debugDescription)
        page.tap()
        let title = app.textFields["wiki-input-title"]
        let content = app.textViews["wiki-input-content"].firstMatch
        let submit = app.buttons["wiki-input-submit"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        try assertRightRailMatchesCanvas(app, "New Wiki input")
        XCTAssertFalse(submit.isEnabled)
        title.tap()
        title.typeText("Example input")
        XCTAssertTrue(content.waitForExistence(timeout: 6))
        content.tap()
        content.typeText("# Local fixture")
        submit.tap()
        let confirm = app.alerts["Add to the Wiki queue?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Cancel"].tap()
        submit.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Queue input"].tap()
        let done = app.buttons["wiki-input-done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 8), app.debugDescription)
        done.tap()
        let row = app.buttons["wiki-input-0b6920a7-514b-434e-99df-7aefcdc7c142"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testWikiQueuesLinkAndExposesNativeFileChooser() throws {
        let app = try openWikiInputFixture("00000000-0000-4000-8000-000000000095")
        app.buttons["wiki-input-new"].firstMatch.tap()
        app.buttons["New Wiki Page"].firstMatch.tap()
        let file = app.buttons["File"].firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 6), app.debugDescription)
        file.tap()
        XCTAssertTrue(app.buttons["wiki-input-choose-file"].firstMatch.exists)
        XCTAssertFalse(app.buttons["wiki-input-submit"].firstMatch.isEnabled)
        app.buttons["Link"].firstMatch.tap()
        let field = app.textFields["wiki-input-url"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        let title = app.textFields["wiki-input-title"].firstMatch
        title.tap()
        title.typeText("Example link")
        field.tap()
        field.typeText("https://example.com/docs")
        let submit = app.buttons["wiki-input-submit"].firstMatch
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        let confirm = app.alerts["Add to the Wiki queue?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(confirm.staticTexts["The connected Task Manager server will fetch this link and process the page."].exists)
        confirm.buttons["Queue input"].tap()
        let done = app.buttons["wiki-input-done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 8), app.debugDescription)
        done.tap()
        XCTAssertTrue(app.buttons["wiki-input-cbc131a9-bdab-43c8-8df0-671fa4ef7796"].firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor
    func testWikiRetriesFailedInputAfterConfirmation() throws {
        let app = try openWikiInputFixture("00000000-0000-4000-8000-000000000097")
        let row = app.buttons["wiki-input-d6c2ac94-d7f1-4e47-8fd0-49ca00122795"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let retry = app.buttons["wiki-input-retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 6))
        retry.tap()
        let confirm = app.alerts["Retry this input?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Cancel"].tap()
        XCTAssertTrue(retry.exists)
        retry.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Requeue"].tap()
        XCTAssertTrue(app.staticTexts["Input requeued."].firstMatch.waitForExistence(timeout: 8),
                      app.debugDescription)
        XCTAssertFalse(retry.exists)
    }

    @MainActor
    func testWikiDeletesOnlyFinishedInputPreservingPage() throws {
        let app = try openWikiInputFixture("00000000-0000-4000-8000-000000132701", port: "18479")
        let target = app.buttons["wiki-input-6afe1300-e86d-4c53-8a27-0fa6c86fc001"].firstMatch
        let bystander = app.buttons["wiki-input-6afe1300-e86d-4c53-8a27-0fa6c86fc002"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
        target.tap()
        let delete = app.buttons["wiki-input-delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 8), app.debugDescription)
        let output = app.buttons["wiki-input-result-page"].firstMatch
        XCTAssertTrue(output.exists)
        if !delete.isHittable { app.swipeUp() }
        delete.tap()
        let confirm = app.alerts["Delete this input?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Cancel"].tap()
        XCTAssertTrue(delete.exists)
        delete.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Delete input"].tap()
        XCTAssertTrue(bystander.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(target.waitForNonExistence(timeout: 8))
        bystander.tap()
        XCTAssertTrue(output.waitForExistence(timeout: 8), app.debugDescription)
        output.tap()
        XCTAssertTrue(app.staticTexts["Synthetic evidence"].firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor
    func testWikiInputDeleteDetectsChangedStatusAndProtectsActiveWork() throws {
        let app = try openWikiInputFixture("00000000-0000-4000-8000-000000132702", port: "18479")
        let target = app.buttons["wiki-input-6afe1300-e86d-4c53-8a27-0fa6c86fc001"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 8))
        target.tap()
        let delete = app.buttons["wiki-input-delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 6))
        if !delete.isHittable { app.swipeUp() }
        delete.tap()
        app.alerts["Delete this input?"].buttons["Delete input"].tap()
        XCTAssertTrue(app.staticTexts["wiki-input-delete-notice"].firstMatch.waitForExistence(timeout: 8))
        let verify = app.buttons["wiki-input-verify-deletion"].firstMatch
        XCTAssertTrue(verify.waitForExistence(timeout: 6))
        if !verify.isHittable { app.swipeUp() }
        verify.tap()
        XCTAssertTrue(delete.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Processing"].firstMatch.exists)
    }

    @MainActor
    func testWikiInputUnknownDeletionUsesReadOnlyVerification() throws {
        let app = try openWikiInputFixture("00000000-0000-4000-8000-000000132703", port: "18479")
        let target = app.buttons["wiki-input-6afe1300-e86d-4c53-8a27-0fa6c86fc001"].firstMatch
        let bystander = app.buttons["wiki-input-6afe1300-e86d-4c53-8a27-0fa6c86fc002"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 8))
        target.tap()
        let delete = app.buttons["wiki-input-delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 6))
        if !delete.isHittable { app.swipeUp() }
        delete.tap()
        app.alerts["Delete this input?"].buttons["Delete input"].tap()
        let verify = app.buttons["wiki-input-verify-deletion"].firstMatch
        XCTAssertTrue(verify.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(delete.isEnabled)
        if !verify.isHittable { app.swipeUp() }
        verify.tap()
        XCTAssertTrue(bystander.waitForExistence(timeout: 8))
        XCTAssertTrue(target.waitForNonExistence(timeout: 8))
    }

    @MainActor
    func testWikiInputDeleteRejectedAndAlreadyActive() throws {
        let app = try openWikiInputFixture("00000000-0000-4000-8000-000000132705", port: "18479")
        let target = app.buttons["wiki-input-6afe1300-e86d-4c53-8a27-0fa6c86fc001"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 8))
        target.tap()
        let delete = app.buttons["wiki-input-delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 6))
        if !delete.isHittable { app.swipeUp() }
        delete.tap()
        app.alerts["Delete this input?"].buttons["Delete input"].tap()
        let verify = app.buttons["wiki-input-verify-deletion"].firstMatch
        XCTAssertTrue(verify.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(delete.isEnabled)
        if !verify.isHittable { app.swipeUp() }
        verify.tap()
        XCTAssertTrue(app.staticTexts["wiki-input-delete-notice"].firstMatch.waitForExistence(timeout: 8))
        let predicate = NSPredicate(format: "enabled == true")
        expectation(for: predicate, evaluatedWith: delete)
        waitForExpectations(timeout: 8)

        app.terminate()
        let activeApp = try openWikiInputFixture("00000000-0000-4000-8000-000000132704", port: "18479")
        let active = activeApp.buttons["wiki-input-6afe1300-e86d-4c53-8a27-0fa6c86fc001"].firstMatch
        XCTAssertTrue(active.waitForExistence(timeout: 8))
        active.tap()
        XCTAssertTrue(activeApp.staticTexts["Processing"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(activeApp.buttons["wiki-input-delete"].firstMatch.exists)
    }

    @MainActor
    private func openWikiInputFixture(_ instance: String, port: String = "18446") throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local Wiki fixture")
        #else
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = instance
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = port
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let wiki = app.buttons["Wiki"].firstMatch
        XCTAssertTrue(wiki.waitForExistence(timeout: 12))
        wiki.tap()
        let entry = app.buttons["wiki-inputs-entry"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.tap()
        return app
        #endif
    }

    @MainActor
    func testWikiInputFollowsOpenDetailUntilCompleted() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local Wiki fixture")
        #else
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = tablet ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-4000-8000-000000000098"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18446"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let wiki = app.buttons["Wiki"].firstMatch
        XCTAssertTrue(wiki.waitForExistence(timeout: 12))
        wiki.tap()
        let entry = app.buttons["wiki-inputs-entry"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.tap()
        let row = app.buttons["wiki-input-input-follow"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let output = app.buttons["wiki-input-result-page"].firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 23), app.debugDescription)
        if tablet { XCTAssertTrue(row.exists) }
        // Leave the result visible longer than a poll interval so fixture logs can verify that polling stopped.
        let terminalWait = expectation(description: "Terminal idle interval")
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { terminalWait.fulfill() }
        wait(for: [terminalWait], timeout: 9)
        XCTAssertTrue(output.exists)
        #endif
    }

    @MainActor
    func testWikiAskShowsGroundedAnswerAndOpensCitation() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local Wiki fixture")
        #else
        let app = XCUIApplication()
        if ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"]?.hasPrefix("iPad") == true {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18446"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let tab = app.buttons["Wiki"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 12))
        tab.tap()
        let ask = app.buttons["wiki-ask-entry"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 8))
        ask.tap()
        let input = app.descendants(matching: .any)["wiki-ask-question"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        let submit = app.buttons["wiki-ask-submit"]
        XCTAssertTrue(submit.exists && !submit.isEnabled)
        try assertRightRailMatchesCanvas(app, "Ask Wiki")
        captureWiki("Ask Wiki floating composer")
        input.tap()
        input.typeText("Where is the evidence?")
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        let confirm = app.alerts["Ask the Wiki model?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Fixture model"].exists)
        confirm.buttons["Ask Wiki"].tap()
        XCTAssertTrue(app.staticTexts["Fixture model"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["wiki-citation-S2"].exists)
        let citation = app.buttons["wiki-citation-S1"]
        XCTAssertTrue(citation.waitForExistence(timeout: 8))
        captureWiki("Ask Wiki answer and source card")
        citation.tap()
        XCTAssertTrue(app.staticTexts["Synthetic evidence"].firstMatch.waitForExistence(timeout: 8))
        #endif
    }

    @MainActor private func captureWiki(_ label: String) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = label
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testInitialWikiLoadingIsCentered() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local delayed Wiki fixture")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-4000-8000-000000000099"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18446"
        app.launch()
        let wiki = app.buttons["Wiki"].firstMatch
        XCTAssertTrue(wiki.waitForExistence(timeout: 12))
        wiki.tap()

        func checkCentered(_ id: String) {
            let labels = ["wiki-list-initial-loading": "Loading Wiki…",
                          "wiki-page-initial-loading": "Opening page…",
                          "wiki-settings-initial-loading": "Loading settings…"]
            // In compact NavigationStack the List's identifier can propagate
            // to the whole overlay. Match its visible text as a fallback.
            let label = app.staticTexts.matching(NSPredicate(
                format: "identifier == %@ OR label == %@", id, labels[id] ?? id)).firstMatch
            XCTAssertTrue(label.waitForExistence(timeout: 3), "Missing first-load indicator " + id)
            let screen = app.windows.firstMatch.frame
            XCTAssertLessThan(abs(label.frame.midY - screen.midY), screen.height * 0.14, id + " is not vertically centered")
            XCTAssertLessThan(abs(label.frame.midX - screen.midX), screen.width * 0.14, id + " is not horizontally centered")
        }
        checkCentered("wiki-list-initial-loading")
        let row = app.buttons["wiki-page-fixture-wiki"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 22))
        row.tap()
        checkCentered("wiki-page-initial-loading")
        XCTAssertTrue(app.staticTexts["Synthetic evidence"].firstMatch.waitForExistence(timeout: 8))
        let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? app.navigationBars["Fixture Wiki"].buttons.firstMatch
        back.tap()
        let settings = app.buttons["Wiki settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        checkCentered("wiki-settings-initial-loading")
        XCTAssertTrue(app.switches["Automatic consolidation"].firstMatch.waitForExistence(timeout: 8))
        #endif
    }

    @MainActor
    func testWikiSearchReadAndCreate() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires local Wiki fixture")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18446"
        app.launch()
        let tab = app.buttons["Wiki"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
        let search = app.searchFields["Search Wiki"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("Fixture")
        let initial = app.buttons["wiki-page-fixture-wiki"].firstMatch
        XCTAssertTrue(initial.waitForExistence(timeout: 8))
        initial.tap()
        XCTAssertTrue(app.staticTexts["Synthetic evidence"].firstMatch.waitForExistence(timeout: 8))
        let nav = app.navigationBars["Fixture Wiki"]
        let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? nav.buttons.firstMatch
        back.tap()
        if app.buttons["Clear text"].firstMatch.isHittable { app.buttons["Clear text"].firstMatch.tap() }
        if app.buttons["Cancel"].firstMatch.isHittable { app.buttons["Cancel"].firstMatch.tap() }
        XCTAssertFalse(app.buttons["New page"].exists)
        let inputs = app.buttons["wiki-inputs-entry"].firstMatch
        XCTAssertTrue(inputs.waitForExistence(timeout: 8), app.debugDescription)
        inputs.tap()
        let add = app.buttons["wiki-input-new"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        let direct = app.buttons["Write a page directly"].firstMatch
        XCTAssertTrue(direct.waitForExistence(timeout: 6))
        direct.tap()
        let title = app.textFields["wiki-edit-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.tap()
        title.typeText("Created on Duo")
        let markdown = app.textViews["wiki-edit-content"]
        markdown.tap()
        markdown.typeText("Writable body")
        app.buttons["Save"].firstMatch.tap()
        let queueNav = app.navigationBars["Wiki inputs"].firstMatch
        XCTAssertTrue(queueNav.waitForExistence(timeout: 8), app.debugDescription)
        let wikiBack = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? queueNav.buttons.firstMatch
        wikiBack.tap()
        let created = app.buttons["wiki-page-created-on-duo"].firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 8))
        created.tap()
        XCTAssertTrue(app.staticTexts["Writable body"].firstMatch.waitForExistence(timeout: 8))
        #endif
    }

    @MainActor
    func testWikiEditsPageAndSavesServerConfiguration() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires local Wiki fixture")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18446"
        app.launch()
        XCTAssertTrue(app.scrollViews["home-dashboard"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Wiki"].firstMatch.tap()
        let row = app.buttons["wiki-page-fixture-wiki"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let edit = app.buttons["Edit page"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        edit.tap()
        let editor = app.textViews["wiki-edit-content"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.02)).tap()
        let original = try XCTUnwrap(editor.value as? String)
        editor.typeText("Edited Wiki fixture text\n\n")
        XCTAssertEqual(editor.value as? String, "Edited Wiki fixture text\n\n" + original)
        app.buttons["Save"].firstMatch.tap()
        let confirm = app.buttons["Save changes"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Edited Wiki fixture text"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? app.navigationBars["Fixture Wiki"].buttons.firstMatch
        back.tap()
        let settings = app.buttons["Wiki settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let automatic = app.switches["Automatic consolidation"].firstMatch
        XCTAssertTrue(automatic.waitForExistence(timeout: 8))
        XCTAssertEqual(automatic.value as? String, "0")
        automatic.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(automatic.value as? String, "1")
        app.buttons["Save"].firstMatch.tap()
        let save = app.buttons["Save settings"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()
        let saveButton = app.buttons["Save"].firstMatch
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: saveButton)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 8), .completed)
        let settingsBack = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? app.navigationBars["Wiki settings"].buttons.firstMatch
        settingsBack.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(automatic.waitForExistence(timeout: 8))
        XCTAssertEqual(automatic.value as? String, "1")
        #endif
    }


    @MainActor
    func testLargeWikiPageStaysResponsiveAndPages() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires local Wiki fixture")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18446"
        app.launch()
        let wiki = app.buttons["Wiki"].firstMatch
        XCTAssertTrue(wiki.waitForExistence(timeout: 10))
        wiki.tap()
        let large = app.buttons["wiki-page-stress-table"].firstMatch
        XCTAssertTrue(large.waitForExistence(timeout: 8))
        large.tap()
        let table = app.staticTexts.matching(NSPredicate(format: "label == %@", "header")).firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(app.buttons["Next section"].exists)
        app.buttons["Show source"].firstMatch.tap()
        XCTAssertFalse(table.exists)
        app.buttons["Show Markdown"].firstMatch.tap()
        XCTAssertTrue(table.waitForExistence(timeout: 4))
        let history = app.scrollViews["wiki-page-content"].firstMatch
        let later = app.staticTexts.matching(NSPredicate(format: "label == %@", "中文 long cell 0017")).firstMatch
        XCTAssertFalse(later.exists && later.isHittable, "Target must start below the fold.")
        for _ in 0..<8 {
            if later.exists && later.isHittable { break }
            history.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.76))
                .press(forDuration: 0.05, thenDragTo: history.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.30)),
                       withVelocity: .slow, thenHoldForDuration: 0)
        }
        XCTAssertTrue(later.exists && later.isHittable, app.debugDescription)
        XCTAssertFalse(app.buttons["Previous section"].exists)
        let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? app.navigationBars["Large table stress"].buttons.firstMatch
        back.tap()
        XCTAssertTrue(large.waitForExistence(timeout: 4))
        #endif
    }

}
