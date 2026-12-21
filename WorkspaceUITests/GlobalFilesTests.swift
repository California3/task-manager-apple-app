import XCTest

final class GlobalFilesTests: XCTestCase {
    @MainActor
    func testSystemPickerResumesAndDeduplicatesUpload() throws {
        try checkSystemPickerUpload(exportFirst: true)
    }

    @MainActor
    func testSystemPickerResumesAndDeduplicatesStagedUpload() throws {
        // Fixture flag --upload-ui-name must name a synthetic file already
        // exported in this simulator, never a user-controlled document.
        try checkSystemPickerUpload(exportFirst: false)
    }

    @MainActor
    private func checkSystemPickerUpload(exportFirst: Bool) throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a loopback fixture and a simulator.")
        #else
        continueAfterFailure = false
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = tablet ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-4000-8000-000000000252"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18524"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        let files = app.buttons["more-module-files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 10))
        files.tap()
        let source = app.buttons["global-file-upload-ui-source"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        let filename = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "tm-ui-resumable-")).firstMatch
        XCTAssertTrue(filename.waitForExistence(timeout: 10))
        let basename = filename.label.replacingOccurrences(of: ".txt", with: "")
        if exportFirst {
            source.tap()
        }
        if exportFirst {
            let export = app.buttons["global-file-save"].firstMatch
            XCTAssertTrue(export.waitForExistence(timeout: 10))
            export.tap()
            let save = app.buttons["DOCPicker.actionButton"].firstMatch
            XCTAssertTrue(save.waitForExistence(timeout: 20), app.debugDescription)
            save.tap()
            let replace = app.buttons["Replace"].firstMatch
            if replace.waitForExistence(timeout: 2) { replace.tap() }
            let exportGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: save)
            XCTAssertEqual(XCTWaiter.wait(for: [exportGone], timeout: 10), .completed)
        }
        // Verify the actual export by opening the resulting file in the import picker below.
        let upload = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                      "global-files-upload", "Upload")).firstMatch
        if exportFirst && !tablet {
            let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
                ?? app.navigationBars.buttons["Files"].firstMatch
            back.tap()
        }
        XCTAssertTrue(upload.waitForExistence(timeout: 10), app.debugDescription)
        let form = app.buttons["global-file-upload-confirm"].firstMatch
        func openFile() {
            upload.tap()
            let name = NSPredicate(format: "label BEGINSWITH[c] %@", basename)
            let pickerFile = app.cells.matching(name).firstMatch
            // Wait for the system document cell, never the background list label.
            XCTAssertTrue(pickerFile.waitForExistence(timeout: 12), app.debugDescription)
            pickerFile.tap()
            XCTAssertTrue(form.waitForExistence(timeout: 10), app.debugDescription)
        }
        let uploaded = app.buttons["global-file-dedup-fixture"].firstMatch
        openFile()
        XCTAssertFalse(uploaded.exists && uploaded.isHittable)
        form.tap()
        let resume = app.buttons.matching(NSPredicate(format: "label == %@", "Resume upload")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 15), app.debugDescription)
        resume.tap()
        XCTAssertTrue(uploaded.waitForExistence(timeout: 15), app.debugDescription)
        openFile()
        form.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format:"exists == false"), object: form)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 15), .completed)
        XCTAssertTrue(uploaded.exists)
        #endif
    }

    @MainActor
    func testLongFileSaveReceiptStaysAbovePreview() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local long-preview fixture.")
        #else
        continueAfterFailure = false
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-4000-8000-000000000253"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18524"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        let files = app.buttons["more-module-files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 10))
        files.tap()
        let row = app.buttons["global-file-upload-ui-source"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let preview = app.staticTexts["global-file-text"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
        let receipt = app.staticTexts.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                          "global-file-save-receipt", "Saved to Files")).firstMatch
        let export = app.buttons["global-file-save"].firstMatch
        XCTAssertFalse(receipt.exists)
        export.tap()
        let save = app.buttons["DOCPicker.actionButton"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 20), app.debugDescription)
        save.tap()
        if UIDevice.current.userInterfaceIdiom == .pad, !receipt.waitForExistence(timeout: 4), save.isHittable {
            // Some iPad simulator runs activate the remote toolbar on the first tap.
            // Retry only while the same save control is visibly still in the dialog.
            save.tap()
        }
        XCTAssertTrue(receipt.waitForExistence(timeout: 16), "The save confirmation must not be below the long preview.")
        XCTAssertLessThan(receipt.frame.midY, app.frame.midY)
        XCTAssertLessThan(receipt.frame.maxY, preview.frame.minY)
        #endif
    }

    @MainActor
    func testFileReferenceDoesNotSendOrExposeLockedTargets() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires localhost")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-4000-8000-000000000251"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18524"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        let files = app.buttons["more-module-files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 10))
        files.tap()
        let python = app.buttons["global-file-python-fixture"].firstMatch
        XCTAssertTrue(python.waitForExistence(timeout: 10))
        python.tap()
        XCTAssertTrue(app.staticTexts["global-file-text"].firstMatch.waitForExistence(timeout: 12))
        let fileActions = app.buttons["global-file-actions"].firstMatch
        XCTAssertTrue(fileActions.waitForExistence(timeout: 6))
        fileActions.tap()
        app.buttons["global-file-copy-download-link"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["global-file-link-receipt"].firstMatch.waitForExistence(timeout: 6))
        let share = app.buttons["global-file-add-chat-reference"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 6))
        share.tap()
        let target = app.buttons["global-file-reference-chat-paused-file-chat"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["global-file-reference-chat-locked-file-chat"].exists)
        XCTAssertFalse(app.buttons["global-file-reference-chat-agents:remote"].exists)
        target.tap()
        let confirm = app.alerts["Add this file reference?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["Reference added"].exists)
        confirm.buttons["Add reference"].tap()
        XCTAssertTrue(app.staticTexts["Reference added"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        #endif
    }

    @MainActor
    func testPlainHTTPPythonPreviewAndOriginalExport() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a local synthetic HTTP fixture")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18524"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        let files = app.buttons["more-module-files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 10))
        files.tap()
        let python = app.buttons["global-file-python-fixture"].firstMatch
        XCTAssertTrue(python.waitForExistence(timeout: 10))
        python.tap()
        let source = app.staticTexts["global-file-text"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(source.label.contains("def sample_total(a, b):"))
        XCTAssertTrue(source.label.contains("return a + b"))
        XCTAssertFalse(app.buttons["Retry preview"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Native Python source over HTTP with a 206 response"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["global-file-save"].firstMatch.tap()
        let save = app.buttons["DOCPicker.actionButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 24), app.debugDescription)
        save.tap()
        XCTAssertTrue(app.staticTexts["Saved to Files"].waitForExistence(timeout: 18), app.debugDescription)
        #endif
    }


    @MainActor
    func testBrowsePreviewAndConfirmedDelete() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires local synthetic fixture")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18522"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        let files = app.buttons["more-module-files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 8))
        files.tap()
        let csv = app.buttons["global-file-table-fixture"].firstMatch
        XCTAssertTrue(csv.waitForExistence(timeout: 8))
        let wide = app.staticTexts["Select a file"].firstMatch.exists
        csv.tap()
        let value = app.staticTexts["Beijing, CN"].firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["42"].firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Native global Files CSV preview"
        shot.lifetime = .keepAlways
        add(shot)
        // Provider launch is a separate system check. This layout regression
        // remains independent of the simulator's document-provider lifetime.
        XCTAssertTrue(app.buttons["global-file-save"].firstMatch.exists)
        let glassBack = app.buttons["BackButton"].firstMatch
        let nativeBack = app.navigationBars["Preview"].buttons["Files"]
        if wide {
            XCTAssertTrue(csv.exists, "Wide Files keeps the catalog beside the selected preview")
        } else {
            let back = glassBack.exists ? glassBack : nativeBack
            XCTAssertTrue(back.exists)
            back.tap()
        }
        let tsv = app.buttons["global-file-tab-fixture"].firstMatch
        XCTAssertTrue(tsv.waitForExistence(timeout: 8))
        tsv.tap()
        XCTAssertTrue(app.staticTexts["Test row"].firstMatch.waitForExistence(timeout: 8))
        if !wide {
            (glassBack.exists ? glassBack : app.navigationBars["Preview"].buttons["Files"]).tap()
        }
        let archive = app.buttons["global-file-archive-fixture"].firstMatch
        XCTAssertTrue(archive.waitForExistence(timeout: 8))
        archive.tap()
        XCTAssertTrue(app.staticTexts["nested/synthetic.txt"].firstMatch.waitForExistence(timeout: 8))
        app.buttons["File actions"].firstMatch.tap()
        app.buttons["Delete from server…"].firstMatch.tap()
        let confirm = app.alerts["Permanently delete this file?"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        confirm.buttons["Delete"].tap()
        XCTAssertTrue(csv.waitForExistence(timeout: 8))
        XCTAssertFalse(archive.exists)
        if wide { XCTAssertTrue(app.staticTexts["Select a file"].firstMatch.exists) }
        #endif
    }
}
