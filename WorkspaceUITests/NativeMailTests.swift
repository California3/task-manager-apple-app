import XCTest
import UIKit

final class NativeMailTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    @MainActor private func openMail(orientation: UIDeviceOrientation, loopbackHTTP: Bool = false) throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the local Mail HTTPS fixture.")
        #else
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18457"
        if loopbackHTTP { app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1" }
        app.launch()
        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        let mail = app.buttons["more-module-mails"].firstMatch
        XCTAssertTrue(mail.waitForExistence(timeout: 8))
        if !mail.isHittable { app.swipeUp() }
        mail.tap()
        return app
        #endif
    }

    @MainActor private func checkVisibleSelectionGutters(in window: XCUIElement, list: XCUIElement,
                                                       message: XCUIElement) throws {
        // A native List row's accessibility hit area is full-width, which
        // does not describe the inset background. Test the rendered surface.
        let screenshot = window.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "Selected mail row and divider"
        attachment.lifetime = .keepAlways
        add(attachment)
        let image = screenshot.image
        let pane = list.frame
        let windowFrame = window.frame
        let y = message.frame.midY

        func brightness(_ x: CGFloat) throws -> Double {
            let point = CGPoint(x: (x - windowFrame.minX) * image.size.width / windowFrame.width,
                                y: (y - windowFrame.minY) * image.size.height / windowFrame.height)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let pixel = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format)
                .image { _ in image.draw(at: CGPoint(x: -point.x, y: -point.y)) }.cgImage)
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let rgb = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            return (Double(rgb[0]) + Double(rgb[1]) + Double(rgb[2])) / 3
        }

        let leadingGutter = try brightness(pane.minX + 4)
        let trailingGutter = try brightness(pane.maxX - 4)
        let leadingFill = try brightness(pane.minX + 17)
        let trailingFill = try brightness(pane.maxX - 17)
        XCTAssertEqual(leadingGutter, trailingGutter, accuracy: 3, "Use the pane background at both edges.")
        XCTAssertEqual(leadingFill, trailingFill, accuracy: 3, "Use the same selected fill on both sides.")
        XCTAssertGreaterThan(abs(leadingGutter - leadingFill), 2)
        XCTAssertGreaterThan(abs(trailingGutter - trailingFill), 2, "The selection must stop before the divider.")
    }

    @MainActor private func checkRenderedTable(in app: XCUIApplication) {
        let table = app.scrollViews["mail-html-table"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 8))
        let metric = table.staticTexts["Coverage & quality"].firstMatch
        let metricValue = table.staticTexts["99.5%"].firstMatch
        XCTAssertTrue(metric.exists && metricValue.exists)
        XCTAssertLessThan(metric.frame.midX, metricValue.frame.midX)
        XCTAssertEqual(metric.frame.minY, metricValue.frame.minY, accuracy: 2)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Flattened fallback")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["SHOULD NOT BE SHOWN"].exists)
    }

    @MainActor private func checkMailSettingsElement(_ app: XCUIApplication, _ id: String, contains text: String) {
        let element = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5), app.debugDescription)
        let value = element.value as? String ?? ""
        XCTAssertTrue(element.label.contains(text) || value.contains(text), element.debugDescription)
    }

    @MainActor func testNestedMailInlineMenusAndAccountChoices() throws {
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let app = try openMail(orientation: pad ? .landscapeLeft : .portrait, loopbackHTTP: true)
        if !pad {
            let inbox = app.buttons["mail-mailbox-all-inboxes"].firstMatch
            XCTAssertTrue(inbox.waitForExistence(timeout: 8)); inbox.tap()
        }
        let filter = app.descendants(matching: .any)["mail-filter-menu"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 8)); XCTAssertTrue(filter.isHittable)
        attachMailScreenshot("Nested Mail filter and search controls")
        filter.tap()
        let unread = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Unread messages only")).firstMatch
        XCTAssertTrue(unread.waitForExistence(timeout: 5)); unread.tap()
        XCTAssertTrue(app.buttons["mail-message-fixture:41:6"].firstMatch.waitForExistence(timeout: 8))
        let searchMenu = app.descendants(matching: .any)["mail-search-field-menu"].firstMatch
        XCTAssertTrue(searchMenu.waitForExistence(timeout: 8)); XCTAssertTrue(searchMenu.isHittable)
        searchMenu.tap()
        let sender = app.buttons["Sender"].firstMatch
        XCTAssertTrue(sender.waitForExistence(timeout: 5)); sender.tap()
        if pad {
            app.buttons["mail-show-mailboxes"].firstMatch.tap()
        } else {
            app.navigationBars.firstMatch.buttons.firstMatch.tap()
        }
        let settings = app.buttons["mail-settings-entry"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8)); settings.tap()
        let accountPicker = app.descendants(matching: .any)["mail-settings-account-picker"].firstMatch
        XCTAssertTrue(accountPicker.waitForExistence(timeout: 8)); accountPicker.tap()
        let account = app.buttons["Fixture Account"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 5)); account.tap()
        let edit = app.buttons["mail-settings-edit-account-fixture"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 8)); edit.tap()
        let protocolPicker = app.descendants(matching: .any)["mail-account-protocol"].firstMatch
        XCTAssertTrue(protocolPicker.waitForExistence(timeout: 8)); protocolPicker.tap()
        let ews = app.buttons["EWS"].firstMatch
        XCTAssertTrue(ews.waitForExistence(timeout: 5)); ews.tap()
        XCTAssertTrue(app.textFields["mail-account-ews-url"].firstMatch.waitForExistence(timeout: 5))
        protocolPicker.tap()
        let imap = app.buttons["IMAP"].firstMatch
        XCTAssertTrue(imap.waitForExistence(timeout: 5)); imap.tap()
        let security = app.descendants(matching: .any)["mail-account-security"].firstMatch
        XCTAssertTrue(security.waitForExistence(timeout: 5)); XCTAssertTrue(security.isHittable)
        attachMailScreenshot("Nested Mail account picker controls")
    }

    @MainActor func testMailSettingsIncludesDisabledRulesWithoutAddingMailbox() throws {
        let app = try openMail(orientation: .portrait, loopbackHTTP: true)
        let entry = app.buttons["mail-settings-entry"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["mail-mailbox-fixture:inactive"].exists)
        entry.tap()
        XCTAssertTrue(app.navigationBars["Mail Settings"].firstMatch.waitForExistence(timeout: 8))
        checkMailSettingsElement(app, "mail-settings-email-fixture", contains: "fixture@example.invalid")
        checkMailSettingsElement(app, "mail-settings-protocol-fixture", contains: "IMAP")
        checkMailSettingsElement(app, "mail-settings-rule-weekly", contains: "Weekly Rule")
        checkMailSettingsElement(app, "mail-settings-rule-inactive", contains: "Disabled")
        XCTAssertFalse(app.staticTexts["inactive@example.invalid"].exists)
        app.descendants(matching: .any)["mail-settings-rule-inactive"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Rule Details"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["inactive@example.invalid"].exists)
        attachMailScreenshot("Mail Settings: compact rule details")
    }

    @MainActor private func attachMailScreenshot(_ title: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testNewMailRuleOnlySavesDisabledAfterConfirmation() throws {
        try checkNewDisabledRule(orientation: .portrait)
    }

    @MainActor func testLandscapeNewMailRuleStaysDisabled() throws {
        try checkNewDisabledRule(orientation: .landscapeLeft)
    }

    @MainActor private func checkNewDisabledRule(orientation: UIDeviceOrientation) throws {
        let app = try openMail(orientation: orientation, loopbackHTTP: true)
        if orientation.isLandscape {
            let drawer = app.buttons["mail-show-mailboxes"].firstMatch
            XCTAssertTrue(drawer.waitForExistence(timeout: 8))
            drawer.tap()
        }
        let settings = app.buttons["mail-settings-entry"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        try openMailAddMenu(app, choosing: "mail-settings-new-rule")
        let name = app.textFields["mail-new-rule-name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.tap()
        name.typeText("Test Draft Rule")
        let save = app.buttons["mail-new-rule-save"].firstMatch
        if !save.isHittable { app.swipeUp() }
        save.tap()
        let confirm = app.alerts["Save disabled rule?"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Cancel"].tap()
        XCTAssertTrue(name.exists)
        save.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["Save disabled rule"].tap()
        XCTAssertTrue(app.navigationBars["Mail Settings"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        let rule = app.descendants(matching: .any)["mail-settings-rule-new-disabled"].firstMatch
        if !rule.isHittable { app.swipeUp() }
        checkMailSettingsElement(app, "mail-settings-rule-new-disabled", contains: "Disabled")
    }

    @MainActor func testLandscapeMailSettingsPreservesSelectedMessage() throws {
        let app = try openMail(orientation: .landscapeLeft, loopbackHTTP: true)
        let message = app.buttons["mail-message-fixture:41:6"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        message.tap()
        let subject = app.staticTexts["mail-message-subject"].firstMatch
        XCTAssertTrue(subject.waitForExistence(timeout: 8))
        app.buttons["mail-show-mailboxes"].firstMatch.tap()
        let entry = app.buttons["mail-settings-entry"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.tap()
        let settings = app.navigationBars["Mail Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        let rule = app.buttons["mail-settings-rule-inactive"].firstMatch
        checkMailSettingsElement(app, "mail-settings-rule-inactive", contains: "Inactive Rule")
        let overview = app.descendants(matching: .any)["mail-settings-account-overview"].firstMatch
        XCTAssertTrue(overview.waitForExistence(timeout: 5))
        XCTAssertLessThan(rule.frame.midX, overview.frame.midX)
        XCTAssertFalse(app.staticTexts["inactive@example.invalid"].exists)
        try assertRightRailMatchesCanvas(app, "Mail settings overview")
        attachMailScreenshot("Mail Settings: wide account overview")
        rule.tap()
        let detail = app.descendants(matching: .any)["mail-settings-rule-detail"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertTrue(rule.isSelected)
        XCTAssertTrue(app.staticTexts["inactive@example.invalid"].exists)
        XCTAssertLessThan(rule.frame.midX, detail.frame.midX)
        try assertRightRailMatchesCanvas(app, "Mail rule detail")
        attachMailScreenshot("Mail Settings: wide rule details")
        app.descendants(matching: .any)["mail-settings-account-picker"].firstMatch.tap()
        app.buttons["Archive Account"].firstMatch.tap()
        XCTAssertTrue(overview.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No rules yet"].exists)
        XCTAssertFalse(rule.exists)
        XCTAssertTrue(settings.buttons.firstMatch.exists)
        settings.buttons.firstMatch.tap()
        XCTAssertTrue(subject.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["mail-hide-mailboxes"].exists)
        XCTAssertTrue(message.isSelected)
        try assertRightRailMatchesCanvas(app, "Mail reader after closing settings")
    }

    @MainActor func testEditMailRuleSavesOnlyChangedFields() throws {
        let app = try openMail(orientation: .landscapeLeft, loopbackHTTP: true)
        let drawer = app.buttons["mail-show-mailboxes"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 8))
        drawer.tap()
        app.buttons["mail-settings-entry"].firstMatch.tap()
        let rule = app.buttons["mail-settings-rule-inactive"].firstMatch
        XCTAssertTrue(rule.waitForExistence(timeout: 8))
        rule.tap()
        app.buttons["mail-settings-edit-rule"].firstMatch.tap()

        let name = app.textFields["mail-edit-rule-name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertEqual(name.value as? String, "Inactive Rule")
        try assertRightRailMatchesCanvas(app, "Mail rule editor")
        let enabled = app.switches["mail-edit-rule-enabled"].firstMatch
        XCTAssertEqual(enabled.value as? String, "0")
        let nativeSwitch = enabled.descendants(matching: .switch).firstMatch
        if nativeSwitch.exists {
            nativeSwitch.tap()
        } else {
            enabled.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        XCTAssertEqual(enabled.value as? String, "1", enabled.debugDescription)
        let subject = app.descendants(matching: .any)["mail-edit-rule-subject"].firstMatch
        subject.tap()
        subject.typeText("Weekly check")
        let save = app.buttons["mail-edit-rule-save"].firstMatch
        let form = app.collectionViews.firstMatch
        for _ in 0..<3 where !save.isHittable { form.swipeUp() }
        XCTAssertTrue(save.isHittable)
        save.tap()
        let confirmation = app.alerts["Save rule changes?"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 6))
        confirmation.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Edit Mail Rule"].exists)
        save.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout: 6))
        confirmation.buttons["Save changes"].tap()
        XCTAssertTrue(app.navigationBars["Mail Settings"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Weekly check"].waitForExistence(timeout: 8))
        checkMailSettingsElement(app, "mail-settings-rule-inactive", contains: "Enabled")
        XCTAssertTrue(app.staticTexts["inactive@example.invalid"].exists)
        checkMailSettingsElement(app, "mail-settings-look-back", contains: "2 days")
    }

    @MainActor private func openLandscapeSettings() throws -> XCUIApplication {
        let app = try openMail(orientation: .landscapeLeft, loopbackHTTP: true)
        let drawer = app.buttons["mail-show-mailboxes"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 8))
        let bar = app.navigationBars.firstMatch
        XCTAssertTrue(bar.buttons["mail-show-mailboxes"].firstMatch.exists,
                      "Mailbox controls belong in the same native bar as Back.")
        let back = bar.buttons.matching(identifier: "BackButton").firstMatch
        if back.exists { XCTAssertEqual(back.frame.midY, drawer.frame.midY, accuracy: 8) }

        drawer.tap()
        app.buttons["mail-settings-entry"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Mail Settings"].firstMatch.waitForExistence(timeout: 8))
        return app
    }

    @MainActor private func replace(_ field: XCUIElement, with replacement: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        let count = (field.value as? String)?.count ?? 0
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count) + replacement)
        XCTAssertEqual(field.value as? String, replacement)
    }

    @MainActor private func saveSettings(_ app: XCUIApplication, buttonID: String, alert: String) {
        let save = app.buttons[buttonID].firstMatch
        for _ in 0..<4 where !save.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(save.isHittable, app.debugDescription)
        save.tap()
        let confirm = app.alerts[alert].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        confirm.buttons["Save changes"].tap()
    }

    @MainActor func testUnifiedMailAddMenuOpensEachEditor() throws {
        let app = try openMail(orientation: .portrait, loopbackHTTP: true)
        app.buttons["mail-settings-entry"].firstMatch.tap()
        for (item, field, title) in [
            ("mail-settings-new-account", "mail-account-email", "New Mail Account"),
            ("mail-settings-new-rule", "mail-new-rule-name", "New Mail Rule"),
            ("mail-settings-new-webhook", "mail-webhook-alias", "New Webhook")
        ] {
            try openMailAddMenu(app, choosing: item)
            XCTAssertTrue(app.textFields[field].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            let nav = app.navigationBars[title].firstMatch
            XCTAssertTrue(nav.waitForExistence(timeout: 5), app.debugDescription)
            nav.buttons.firstMatch.tap()
        }
    }

    @MainActor func testNewIMAPAccountFromSettings() throws {
        let app = try openLandscapeSettings()
        try openMailAddMenu(app, choosing: "mail-settings-new-account")
        let add = app.buttons["mail-account-add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        XCTAssertFalse(add.isEnabled)
        try assertRightRailMatchesCanvas(app, "New Mail Account")
        let email = app.textFields["mail-account-email"].firstMatch
        email.tap()
        email.typeText("added@example.invalid")
        XCTAssertFalse(add.isEnabled, "IMAP requires a server.")
        let host = app.textFields["mail-account-imap-host"].firstMatch
        host.tap()
        host.typeText("imap.example.invalid")
        add.tap()
        let confirm = app.alerts["Add mail account?"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        confirm.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["New Mail Account"].exists)
        add.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        confirm.buttons["Add account"].tap()
        XCTAssertTrue(app.navigationBars["Mail Settings"].firstMatch.waitForExistence(timeout: 8))
        app.descendants(matching: .any)["mail-settings-account-picker"].firstMatch.tap()
        XCTAssertTrue(app.buttons["added@example.invalid"].firstMatch.waitForExistence(timeout: 8))
    }

    // Run against a fresh HTTP fixture launched with --empty-accounts.
    @MainActor func testFirstExchangeAccountFromEmptyMailbox() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEST_RUNNER_TM_EMPTY_MAIL_ACCOUNTS"] == "1"
                          || ProcessInfo.processInfo.environment["TM_EMPTY_MAIL_ACCOUNTS"] == "1")
        let app = try openMail(orientation: .portrait, loopbackHTTP: true)
        let empty = app.buttons["mail-empty-new-account"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        empty.tap()
        XCTAssertTrue(app.navigationBars["New Mail Account"].waitForExistence(timeout: 8))
        let protocolPicker = app.descendants(matching: .any)["mail-account-protocol"].firstMatch
        protocolPicker.tap()
        app.buttons["EWS"].firstMatch.tap()
        let email = app.textFields["mail-account-email"].firstMatch
        email.tap()
        email.typeText("exchange@example.invalid")
        app.buttons["mail-account-add"].firstMatch.tap()
        app.alerts["Add mail account?"].firstMatch.buttons["Add account"].tap()
        XCTAssertTrue(app.buttons["mail-mailbox-new-fixture:inbox"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(empty.exists)
    }

    @MainActor func testAccountRenamePreservesStoredPassword() throws {
        let app = try openLandscapeSettings()
        let edit = app.buttons["mail-settings-edit-account-fixture"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        edit.tap()
        let name = app.textFields["mail-account-name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        try assertRightRailMatchesCanvas(app, "Mail account editor")
        replace(name, with: "Renamed Fixture")
        saveSettings(app, buttonID: "mail-account-save", alert: "Save account changes?")
        XCTAssertTrue(app.navigationBars["Mail Settings"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Renamed Fixture"].firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor func testCreatesSavedAndDisabledRuleWebhook() throws {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let app: XCUIApplication
        if isPad {
            app = try openLandscapeSettings()
        } else {
            app = try openMail(orientation: .portrait, loopbackHTTP: true)
            app.buttons["mail-settings-entry"].firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Mail Settings"].firstMatch.waitForExistence(timeout: 8))
        }
        try openMailAddMenu(app, choosing: "mail-settings-new-webhook")
        try completeWebhookForm("New Saved Destination", in: app)
        app.buttons["mail-settings-webhook-endpoints"].firstMatch.tap()
        checkMailSettingsElement(app, "mail-webhook-row-new-endpoint", contains: "New Saved Destination")
        app.navigationBars["Webhook Destinations"].firstMatch.buttons.firstMatch.tap()
        app.buttons["mail-settings-rule-inactive"].firstMatch.tap()
        let bindings = app.buttons["mail-settings-rule-webhooks"].firstMatch
        if !bindings.isHittable { app.collectionViews["mail-settings-rule-detail"].firstMatch.swipeUp() }
        bindings.tap()
        let new = app.buttons["mail-webhook-new"].firstMatch
        XCTAssertTrue(new.waitForExistence(timeout: 8))
        let timeout = Date().addingTimeInterval(5)
        while !new.isEnabled && Date() < timeout { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        new.tap()
        try completeWebhookForm("New Linked Destination", in: app)
        checkMailSettingsElement(app, "mail-webhook-row-new-binding", contains: "Disabled")
        XCTAssertFalse(app.staticTexts["https://hooks.example.invalid/create"].exists)
    }

    @MainActor private func openMailAddMenu(_ app: XCUIApplication, choosing id: String) throws {
        let plus = app.buttons["mail-settings-add"].firstMatch
        XCTAssertTrue(plus.waitForExistence(timeout: 8))
        plus.tap()
        XCTAssertTrue(app.buttons["mail-settings-new-account"].firstMatch.exists)
        XCTAssertTrue(app.buttons["mail-settings-new-rule"].firstMatch.exists)
        XCTAssertTrue(app.buttons["mail-settings-new-webhook"].firstMatch.exists)
        app.buttons[id].firstMatch.tap()
    }

    @MainActor private func completeWebhookForm(_ name: String, in app: XCUIApplication) throws {
        let alias = app.textFields["mail-webhook-alias"].firstMatch
        XCTAssertTrue(alias.waitForExistence(timeout: 5))
        alias.tap()
        alias.typeText(name)
        let url = app.secureTextFields["mail-webhook-replacement-url"].firstMatch
        url.tap()
        url.typeText("https://hooks.example.invalid/create")
        let save = app.buttons["mail-webhook-save"].firstMatch
        for _ in 0..<3 where !save.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(save.isHittable)
        save.tap()
        let alert = app.alerts["Add webhook?"].firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alias.exists)
        save.tap()
        alert.buttons["Add webhook"].tap()
        let closes = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: alias)
        XCTAssertEqual(XCTWaiter.wait(for: [closes], timeout: 8), .completed)
    }

    @MainActor func testEditsSavedAndLinkedWebhookWithoutForwardingSecrets() throws {
        let app = try openLandscapeSettings()
        app.buttons["mail-settings-webhook-endpoints"].firstMatch.tap()
        try renameWebhook("fixture-endpoint", to: "Renamed Destination", in: app)
        app.navigationBars["Webhook Destinations"].firstMatch.buttons.firstMatch.tap()
        app.buttons["mail-settings-rule-inactive"].firstMatch.tap()
        let bindings = app.buttons["mail-settings-rule-webhooks"].firstMatch
        if !bindings.isHittable { app.collectionViews["mail-settings-rule-detail"].firstMatch.swipeUp() }
        XCTAssertTrue(bindings.isHittable)
        bindings.tap()
        try renameWebhook("fixture-binding", to: "Renamed Linked Webhook", in: app)
    }

    @MainActor private func renameWebhook(_ id: String, to title: String, in app: XCUIApplication) throws {
        let element = app.buttons["mail-webhook-row-" + id].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 8))
        element.tap()
        let alias = app.textFields["mail-webhook-alias"].firstMatch
        XCTAssertTrue(alias.waitForExistence(timeout: 8))
        try assertRightRailMatchesCanvas(app, "Mail webhook editor")
        XCTAssertFalse(app.secureTextFields["mail-webhook-replacement-url"].exists)
        XCTAssertFalse(app.staticTexts["synthetic-protected-value"].exists)
        replace(alias, with: title)
        saveSettings(app, buttonID: "mail-webhook-save", alert: "Save webhook changes?")
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        checkMailSettingsElement(app, "mail-webhook-row-" + id, contains: title)
    }

    @MainActor private func openSavedMailActionsSettings() throws -> XCUIApplication {
        let app = try openMail(orientation: .landscapeLeft, loopbackHTTP: true)
        let drawer = app.buttons["mail-show-mailboxes"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 8))
        drawer.tap()
        let entry = app.buttons["mail-settings-entry"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.tap()
        XCTAssertTrue(app.navigationBars["Mail Settings"].firstMatch.waitForExistence(timeout: 8))
        return app
    }

    // Run against a fresh mail_host.py --http instance. All test/delete
    // endpoints are loopback fixtures, not real mail servers or webhook destinations.
    @MainActor func testMailSavedTestsAndScopedRemovals() throws {
        let app = try openSavedMailActionsSettings()
        let picker = app.descendants(matching: .any)["mail-settings-account-picker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        app.buttons["Archive Account"].firstMatch.tap()
        app.buttons["mail-settings-edit-account-archive"].firstMatch.tap()
        XCTAssertTrue(app.textFields["mail-account-email"].firstMatch.waitForExistence(timeout: 8))
        confirmMailAction(app, id: "mail-account-test", title: "Test saved connection?", action: "Test connection")
        XCTAssertTrue(app.staticTexts["mail-account-test-result"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["mail-account-test-result"].firstMatch.label, "Connection succeeded.")
        confirmMailAction(app, id: "mail-account-remove", title: "Remove mail account?", action: "Remove account")
        XCTAssertTrue(app.navigationBars["Mail Settings"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["mail-settings-edit-account-fixture"].firstMatch.waitForExistence(timeout: 8),
                      "Removing the archive account must leave the other account selected.")
        XCTAssertFalse(picker.exists)

        app.buttons["mail-settings-webhook-endpoints"].firstMatch.tap()
        let saved = app.buttons["mail-webhook-row-fixture-endpoint"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        saved.tap()
        confirmMailAction(app, id: "mail-webhook-test", title: "Send webhook test?", action: "Send test")
        XCTAssertTrue(app.staticTexts["mail-webhook-test-result"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["mail-webhook-test-result"].firstMatch.label, "Test delivered (HTTP 200).")
        confirmMailAction(app, id: "mail-webhook-remove", title: "Remove webhook?", action: "Remove webhook")
        XCTAssertTrue(app.navigationBars["Webhook Destinations"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(saved.exists)
        app.navigationBars["Webhook Destinations"].firstMatch.buttons.firstMatch.tap()

        let inactive = app.buttons["mail-settings-rule-inactive"].firstMatch
        XCTAssertTrue(inactive.waitForExistence(timeout: 8))
        inactive.tap()
        let linked = app.buttons["mail-settings-rule-webhooks"].firstMatch
        if !linked.isHittable { app.collectionViews["mail-settings-rule-detail"].firstMatch.swipeUp() }
        linked.tap()
        let binding = app.buttons["mail-webhook-row-fixture-binding"].firstMatch
        XCTAssertTrue(binding.waitForExistence(timeout: 8))
        binding.tap()
        confirmMailAction(app, id: "mail-webhook-test", title: "Send webhook test?", action: "Send test")
        XCTAssertTrue(app.staticTexts["mail-webhook-test-result"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["mail-webhook-test-result"].firstMatch.label, "Test failed (HTTP 503).")
        XCTAssertFalse(app.staticTexts["synthetic protected diagnostics"].exists)
        confirmMailAction(app, id: "mail-webhook-remove", title: "Remove webhook?", action: "Remove webhook")
        XCTAssertTrue(app.navigationBars["Rule Webhooks"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(binding.exists)
        app.navigationBars["Rule Webhooks"].firstMatch.buttons.firstMatch.tap()

        confirmMailAction(app, id: "mail-rule-remove", title: "Remove mail rule?", action: "Remove rule")
        let absent = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: inactive)
        XCTAssertEqual(XCTWaiter.wait(for: [absent], timeout: 8), .completed)
        XCTAssertTrue(app.buttons["mail-settings-rule-weekly"].firstMatch.exists,
                      "Deleting one rule must not remove its sibling.")
    }

    // Cancel then explicitly confirm each action. Each fixture rejects
    // duplicate destructive calls, so success checks also cover no auto-retry.
    @MainActor private func confirmMailAction(_ app: XCUIApplication, id: String, title: String, action: String) {
        let button = app.buttons[id].firstMatch
        for _ in 0..<4 where !button.isHittable {
            if app.collectionViews["mail-settings-rule-detail"].firstMatch.exists {
                app.collectionViews["mail-settings-rule-detail"].firstMatch.swipeUp()
            } else {
                app.collectionViews.firstMatch.swipeUp()
            }
        }
        XCTAssertTrue(button.isHittable && button.isEnabled, app.debugDescription)
        button.tap()
        let dialog = app.alerts[title].firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout: 5), app.debugDescription)
        dialog.buttons["Cancel"].tap()
        XCTAssertTrue(button.exists && button.isEnabled)
        button.tap()
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        dialog.buttons[action].tap()
    }

    @MainActor func testMailRejectedRemovalIsNotRepeated() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TEST_RUNNER_TM_REJECT_MAIL_DELETION"] == "1"
                          || ProcessInfo.processInfo.environment["TM_REJECT_MAIL_DELETION"] == "1")
        let app = try openSavedMailActionsSettings()
        let inactive = app.buttons["mail-settings-rule-inactive"].firstMatch
        XCTAssertTrue(inactive.waitForExistence(timeout: 8))
        inactive.tap()
        confirmMailAction(app, id: "mail-rule-remove", title: "Remove mail rule?", action: "Remove rule")
        XCTAssertTrue(app.staticTexts["Couldn’t verify rule removal. Go back and reload Mail before trying again."]
            .firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["mail-rule-remove"].firstMatch.isEnabled)
        XCTAssertTrue(inactive.exists)
        XCTAssertTrue(app.buttons["mail-settings-rule-weekly"].firstMatch.exists)
    }

    @MainActor func testPortraitOpensNativeRuleAndMessage() throws {
        try assertPortraitOpensNativeRuleAndMessage(loopbackHTTP: false)
    }

    @MainActor func testPortraitOpensNativeRuleAndMessageOverHTTP() throws {
        try assertPortraitOpensNativeRuleAndMessage(loopbackHTTP: true)
    }

    @MainActor private func assertPortraitOpensNativeRuleAndMessage(loopbackHTTP: Bool) throws {
        let app = try openMail(orientation: .portrait, loopbackHTTP: loopbackHTTP)
        let rule = app.buttons["mail-mailbox-fixture:weekly"].firstMatch
        XCTAssertTrue(rule.waitForExistence(timeout: 8))
        rule.tap()
        let message = app.buttons["mail-message-41:6"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        message.tap()
        XCTAssertTrue(app.staticTexts["mail-message-subject"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Synthetic message body.")).firstMatch.exists)
        checkRenderedTable(in: app)
    }

    @MainActor private func openAIMessage(_ orientation: UIDeviceOrientation) throws -> XCUIApplication {
        let app = try openMail(orientation: orientation, loopbackHTTP: true)
        let message: XCUIElement
        if orientation == .portrait {
            let inbox = app.buttons["mail-mailbox-fixture:inbox"].firstMatch
            XCTAssertTrue(inbox.waitForExistence(timeout: 8))
            inbox.tap()
            message = app.buttons["mail-message-41:6"].firstMatch
        } else {
            message = app.buttons["mail-message-fixture:41:6"].firstMatch
        }
        XCTAssertTrue(message.waitForExistence(timeout: 8), app.debugDescription)
        message.tap()
        XCTAssertTrue(app.staticTexts["mail-message-subject"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["mail-ai-tools-menu"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        return app
    }

    @MainActor private func exerciseAIRun(_ orientation: UIDeviceOrientation) throws {
        let app = try openAIMessage(orientation)
        let menu = app.buttons["mail-ai-tools-menu"].firstMatch
        menu.tap()
        XCTAssertFalse(app.buttons["mail-ai-tool-fixture-disabled"].exists)
        app.buttons["mail-ai-tool-fixture-summary"].firstMatch.tap()
        let alert = app.alerts["Run AI tool?"].firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Fixture weekly report")).firstMatch.exists)
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(app.descendants(matching: .any)["mail-ai-result"].firstMatch.exists)
        menu.tap()
        app.buttons["mail-ai-tool-fixture-summary"].firstMatch.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        alert.buttons["Run AI tool"].tap()
        let card = app.descendants(matching: .any)["mail-ai-card"].firstMatch
        let loading = app.descendants(matching: .any)["mail-ai-running"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(loading.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(loading.frame.midX, card.frame.midX, accuracy: 12,
                       "Loading should be centered within the AI Tools card")
        let loadingScreenshot = XCTAttachment(screenshot: app.screenshot())
        loadingScreenshot.name = "Centered Mail AI loading"
        loadingScreenshot.lifetime = .keepAlways
        add(loadingScreenshot)
        let result = app.descendants(matching: .any)["mail-ai-result"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["邮件摘要 · Fixture AI summary"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Report ready for review."].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["First review item"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Review details"].firstMatch.exists)
        XCTAssertFalse(app.links["Review details"].firstMatch.exists)
        let mdTable = app.scrollViews["chat-markdown-table"].firstMatch
        XCTAssertTrue(mdTable.exists, app.debugDescription)
        let status = mdTable.staticTexts["状态"].firstMatch
        let count = mdTable.staticTexts["数量"].firstMatch
        XCTAssertTrue(status.exists && count.exists)
        XCTAssertLessThan(status.frame.midX, count.frame.midX)
        XCTAssertEqual(status.frame.minY, count.frame.minY, accuracy: 2)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "## 邮件摘要")).firstMatch.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Mail AI tool result"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        menu.tap()
        app.buttons["mail-ai-tool-fixture-receipt"].firstMatch.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        alert.buttons["Run AI tool"].tap()
        let issue = app.descendants(matching: .any)["mail-ai-issue"].firstMatch
        XCTAssertTrue(issue.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(result.exists)
        XCTAssertFalse(menu.isEnabled)
    }

    @MainActor func testPortraitMailAIToolExplicitRunAndWrongReceipt() throws {
        try exerciseAIRun(.portrait)
    }

    @MainActor func testLandscapeMailAIToolExplicitRunAndWrongReceipt() throws {
        try exerciseAIRun(.landscapeLeft)
    }

    @MainActor func testLandscapeMailDrawerSearchAndReader() throws {
        let app = try openMail(orientation: .landscapeLeft)
        let message = app.buttons["mail-message-fixture:41:6"].firstMatch
        let archiveMessage = app.buttons["mail-message-archive:41:6"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(archiveMessage.exists)
        XCTAssertFalse(app.buttons["mail-hide-mailboxes"].exists)
        let search = app.searchFields["mail-bottom-search"].firstMatch
        let searchLauncher = app.buttons["mail-bottom-search"].firstMatch
        let searchEntry = searchLauncher.exists ? searchLauncher : search
        XCTAssertTrue(searchEntry.isHittable, app.debugDescription)
        XCTAssertGreaterThan(searchEntry.frame.midY, message.frame.midY)
        message.tap()
        let subject = app.staticTexts["mail-message-subject"].firstMatch
        XCTAssertTrue(subject.waitForExistence(timeout: 8))
        XCTAssertLessThan(message.frame.midX, subject.frame.midX)
        let list = app.descendants(matching: .any)["mail-message-list"].firstMatch
        XCTAssertTrue(list.exists, app.debugDescription)
        XCTAssertTrue(message.isSelected)
        try checkVisibleSelectionGutters(in: app.windows.firstMatch, list: list, message: message)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Synthetic message body.")).firstMatch.exists)
        checkRenderedTable(in: app)
        XCTAssertLessThan(app.staticTexts["mail-reader-sender"].firstMatch.frame.midY, subject.frame.midY)
        archiveMessage.tap()
        XCTAssertTrue(app.staticTexts["Synthetic archive digest."].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.scrollViews["mail-html-table"].firstMatch.exists)
        XCTAssertTrue(archiveMessage.isSelected)
        XCTAssertFalse(message.isSelected)
        message.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Synthetic message body.")).firstMatch.waitForExistence(timeout: 8))

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Mail dark two panes"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let show = app.buttons["mail-show-mailboxes"].firstMatch
        show.tap()
        let all = app.buttons["mail-mailbox-all-inboxes"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["mail-mailbox-fixture:inbox"].firstMatch.isHittable)
        let drawer = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        drawer.name = "Mail dark mailboxes drawer"
        drawer.lifetime = .keepAlways
        add(drawer)
        app.buttons["mail-hide-mailboxes"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Synthetic message body.")).firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(all.exists)
        searchEntry.tap()
        if searchLauncher.exists == false {
            XCTAssertTrue(app.buttons["workspace-close-search"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(search.isHittable, app.debugDescription)
        search.tap()
        search.typeText("weekly")
        XCTAssertEqual(search.value as? String, "weekly")
        search.typeText("\n")
        XCTAssertTrue(archiveMessage.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(message.waitForExistence(timeout: 8), app.debugDescription)
    }
}
