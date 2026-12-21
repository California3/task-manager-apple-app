import XCTest

final class NativeCatalogTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    @MainActor private func open(_ module: String, orientation: UIDeviceOrientation = .portrait,
                                 fixture: String = UUID().uuidString) throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local HTTPS fixture.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = fixture
        if let port = ProcessInfo.processInfo.environment["TM_NATIVE_CATALOG_TEST_PORT"] {
            app.launchEnvironment["TM_UI_FIXTURE_PORT"] = port
        }
        if ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" {
            app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        }
        XCUIDevice.shared.orientation = orientation
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12), app.debugDescription)
        more.tap()
        let tile = app.buttons["more-module-" + (module == "Key–Value" ? "keyvalue" : module)].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 8), app.debugDescription)
        if !tile.isHittable { app.swipeUp() }
        tile.tap()
        return app
        #endif
    }

    @MainActor func testSystemStatusShowsMeasuredValuesAndMissingDisk() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try open("systemStatus", orientation: UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait)
        let cpu = app.descendants(matching: .any)["system-cpu"].firstMatch
        XCTAssertTrue(cpu.waitForExistence(timeout: 10), app.debugDescription)
        let disk = app.descendants(matching: .any)["system-disk"].firstMatch
        XCTAssertTrue(disk.exists)
        XCTAssertTrue(cpu.label.contains("42.5"), cpu.debugDescription)
        XCTAssertTrue(disk.label.contains("Unavailable"), disk.debugDescription)
        XCTAssertFalse(app.staticTexts["should-not-be-displayed"].exists)
    }

    @MainActor func testNotificationHistoryOpensNativeDetails() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try open("notifications", orientation: UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait)
        let latest = app.descendants(matching: .any)["notification-42"].firstMatch
        let earlier = app.descendants(matching: .any)["notification-41"].firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(earlier.exists)
        XCTAssertLessThan(latest.frame.midY, earlier.frame.midY)
        latest.tap()
        let body = app.staticTexts["notification-detail-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(body.label, "Fixture notification details")
        XCTAssertTrue(app.staticTexts["Webhook sends"].exists)
    }

    @MainActor func testSkillsInitialLoadingCentersInPortraitContentPane() throws {
        try checkSkillsLoadingCentered(orientation: .portrait)
    }

    @MainActor func testSkillsInitialLoadingCentersInSplitDirectory() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "Requires an iPad-width split pane.")
        defer { XCUIDevice.shared.orientation = .portrait }
        try checkSkillsLoadingCentered(orientation: .landscapeLeft)
    }

    @MainActor private func checkSkillsLoadingCentered(orientation: UIDeviceOrientation) throws {
        let app = try open("skills", orientation: orientation, fixture: "00000000-0000-4000-8000-000000000088")
        let directory = app.descendants(matching: .any)["skills-directory"].firstMatch
        let loading = app.staticTexts["skills-initial-loading"]
        XCTAssertTrue(loading.waitForExistence(timeout: 6), app.debugDescription)
        let pane = directory.frame
        XCTAssertGreaterThan(pane.height, 180)
        XCTAssertEqual(loading.frame.midX, pane.midX, accuracy: 12)

        // List accessibility bounds can extend under glass navigation and
        // tab bars. Measure the unobscured part of this pane instead.
        let chrome = app.navigationBars["Skills"].firstMatch
        let search = app.searchFields.firstMatch
        let searchText = app.textFields["Search skills"].firstMatch
        let visibleSearch = search.exists && search.isHittable ? search :
                            (searchText.exists && searchText.isHittable ? searchText : nil)
        let bottomSearch = app.descendants(matching: .any)["skills-bottom-search"].firstMatch
        if orientation.isLandscape {
            XCTAssertTrue(bottomSearch.exists)
            XCTAssertGreaterThan(bottomSearch.frame.midY, pane.midY)
            XCTAssertLessThanOrEqual(bottomSearch.frame.maxX, pane.maxX + 1)
        }
        let topSearchEdge = !orientation.isLandscape ? visibleSearch?.frame.maxY : nil
        let top = max(pane.minY, chrome.exists ? chrome.frame.maxY : pane.minY,
                      topSearchEdge ?? pane.minY)
        let nativeTabs = app.tabBars.firstMatch
        let more = app.buttons["More"].firstMatch
        let bottomBar = nativeTabs.exists ? nativeTabs.frame : (more.exists ? more.frame : .zero)
        let window = app.windows.firstMatch.frame
        let barAtBottom = bottomBar.midY > window.midY && bottomBar.minY > top
        var bottom = barAtBottom ? min(pane.maxY, bottomBar.minY) : pane.maxY
        if orientation.isLandscape, bottomSearch.exists {
            bottom = min(bottom, bottomSearch.frame.minY)
        }
        // The caption sits slightly below the centered spinner-and-caption stack.
        XCTAssertEqual(loading.frame.midY, (top + bottom) / 2, accuracy: visibleSearch == nil ? 38 : 29,
                       "Loading should be inside the visible content pane, not centered under glass chrome.")
        if orientation.isLandscape {
            XCTAssertTrue(app.descendants(matching: .any)["skills-empty-detail"].firstMatch.exists)
            XCTAssertLessThan(loading.frame.midX, app.windows.firstMatch.frame.midX - 80,
                              "The spinner belongs to the sidebar, not the overall screen.")
        }
        XCTAssertTrue(app.staticTexts["Fixture tools"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(loading.exists)
    }

    @MainActor func testSkillsShowsNativeMarkdownAndRawToggle() throws {
        let app = try open("skills")
        let fixture = app.staticTexts["Fixture tools"].firstMatch
        XCTAssertTrue(fixture.waitForExistence(timeout: 10), app.debugDescription)
        fixture.tap()
        XCTAssertTrue(app.staticTexts["Verified sample heading"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let raw = app.buttons["Show raw"].firstMatch
        XCTAssertTrue(raw.isHittable)
        raw.tap()
        XCTAssertTrue(app.buttons["Show formatted"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testSkillsWideKeepsDirectoryWhileReading() throws {
        let app = try open("skills", orientation: .landscapeLeft)
        let placeholder = app.descendants(matching: .any)["skills-empty-detail"].firstMatch
        XCTAssertTrue(placeholder.waitForExistence(timeout: 8), app.debugDescription)
        let directory = app.descendants(matching: .any)["skills-directory"].firstMatch
        let row = directory.staticTexts["Fixture tools"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        row.tap()
        let title = app.staticTexts["skill-detail-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(directory.exists)
        XCTAssertTrue(row.isHittable)
        XCTAssertFalse(placeholder.exists)
        let search = app.descendants(matching: .any)["skills-bottom-search"].firstMatch
        XCTAssertTrue(search.exists)
        XCTAssertLessThanOrEqual(search.frame.maxX, directory.frame.maxX + 1)
        XCTAssertGreaterThan(search.frame.midY, directory.frame.midY)
        let raw = app.buttons["Show raw"].firstMatch
        XCTAssertTrue(raw.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertGreaterThan(title.frame.minX - directory.frame.maxX, 14,
                             "The title needs breathing room from the split divider.")
        XCTAssertGreaterThan(app.windows.firstMatch.frame.maxX - raw.frame.maxX, 14,
                             "The action needs breathing room from the right edge and glass rail.")
    }

    @MainActor func testKeyValueWideKeepsDirectoryWithReadOnlyEntry() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "Requires an iPad-width content pane.")
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try open("Key–Value", orientation: .landscapeLeft)
        let directory = app.descendants(matching: .any)["keyvalue-directory"].firstMatch
        let placeholder = app.descendants(matching: .any)["keyvalue-empty-detail"].firstMatch
        XCTAssertTrue(placeholder.waitForExistence(timeout: 8), app.debugDescription)
        let row = directory.staticTexts["fixture.masked"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        row.tap()
        let title = app.staticTexts["kv-detail-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        // The container's center can be empty and unfocusable while its row
        // remains visible and interactive. Verify the row, not that midpoint.
        XCTAssertTrue(directory.exists)
        XCTAssertTrue(row.isHittable, app.debugDescription)
        XCTAssertFalse(placeholder.exists)
        XCTAssertGreaterThan(title.frame.minX, directory.frame.maxX)
        XCTAssertTrue(app.descendants(matching: .any)["kv-value-hidden"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["••••abcd"].exists)
        XCTAssertFalse(app.buttons["kv-copy-value"].exists, "Protected values must not offer a clipboard action.")
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        app.buttons["kv-edit"].tap()
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(directory.exists)
        XCTAssertTrue(row.isHittable, "Editing is an action in the same detail pane.")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        XCTAssertTrue(title.exists)

        let publicEntry = directory.staticTexts["fixture.public"].firstMatch
        XCTAssertTrue(publicEntry.isHittable)
        publicEntry.tap()
        let copyValue = app.buttons["kv-copy-value"].firstMatch
        XCTAssertTrue(copyValue.waitForExistence(timeout: 8))
        XCTAssertEqual(copyValue.label, "Copy Value")
        copyValue.tap()
        XCTAssertEqual(copyValue.label, "Value copied")
        XCTAssertTrue(app.staticTexts["https://example.invalid/v1"].exists)
        let screenshot = app.windows.firstMatch.screenshot()
        let picture = XCTAttachment(screenshot: screenshot)
        picture.name = "Key–Value split detail with Copy Value"
        picture.lifetime = .keepAlways
        add(picture)
        let image = screenshot.image
        let interior = try surfaceBrightness(image, at: CGPoint(x: 0.94, y: 0.53))
        for point in [CGPoint(x: 0.94, y: 0.06), CGPoint(x: 0.94, y: 0.97),
                      CGPoint(x: 0.98, y: 0.43)] {
            XCTAssertEqual(try surfaceBrightness(image, at: point), interior, accuracy: 4,
                           "The right-hand canvas must continue into the top, bottom, and under the rail at \(point).")
        }
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["kv-value-hidden"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(copyValue.exists)
    }

    @MainActor private func surfaceBrightness(_ image: UIImage, at point: CGPoint) throws -> Double {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let pixel = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format)
            .image { _ in image.draw(at: CGPoint(x: -point.x * image.size.width,
                                                 y: -point.y * image.size.height)) }.cgImage)
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgb = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (Double(rgb[0]) + Double(rgb[1]) + Double(rgb[2])) / 3
    }

    @MainActor func testKeyValueMaskedSaveNeverPostsMaskAndCanCreateAndDelete() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "Requires compact push navigation and the writable fixture.")
        let app = try open("Key–Value")
        let secretEntry = app.staticTexts["fixture.masked"].firstMatch
        XCTAssertTrue(secretEntry.waitForExistence(timeout: 10), app.debugDescription)
        secretEntry.tap()
        let hidden = app.descendants(matching: .any)["kv-value-hidden"].firstMatch
        XCTAssertTrue(hidden.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.secureTextFields.firstMatch.exists, "Opening an entry should not put it in edit mode.")
        XCTAssertFalse(app.staticTexts["••••abcd"].exists)
        XCTAssertFalse(app.buttons["kv-copy-value"].exists, "Protected values must not offer a clipboard action.")
        app.buttons["kv-edit"].tap()
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(hidden.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        let back = app.navigationBars.firstMatch.buttons.firstMatch
        XCTAssertTrue(back.isHittable, app.debugDescription)
        back.tap()
        XCTAssertTrue(secretEntry.waitForExistence(timeout: 8), app.debugDescription)

        app.buttons["New entry"].firstMatch.tap()
        let key = app.textFields["Key"].firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        key.tap()
        key.typeText("fixture-new")
        app.buttons["Save"].firstMatch.tap()
        let created = app.staticTexts["fixture-new"].firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 8), app.debugDescription)
        created.tap()
        let delete = app.buttons["Delete entry"].firstMatch
        if !delete.waitForExistence(timeout: 5) || !delete.isHittable { app.swipeUp() }
        XCTAssertTrue(delete.isHittable, app.debugDescription)
        delete.tap()
        let sheet = app.sheets["Delete this entry?"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 4), app.debugDescription)
        let confirm = sheet.buttons["Delete entry"].firstMatch
        XCTAssertTrue(confirm.isHittable, app.debugDescription)
        confirm.tap()
        XCTAssertTrue(secretEntry.waitForExistence(timeout: 8))
        XCTAssertFalse(created.exists)
    }
}
