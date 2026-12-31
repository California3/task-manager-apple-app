import XCTest
import UIKit
import ImageIO

@MainActor
func selectChatsTab(in app: XCUIApplication) {
    let side = app.buttons["workspace-side-tab-chats"].firstMatch
    let native = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", "Chats", "bubble.left.and.bubble.right")).firstMatch
    let tabBar = app.tabBars.buttons["Chats"].firstMatch
    let deadline = Date.now.addingTimeInterval(15)
    repeat {
        let decline = app.sheets["Save Password?"].buttons["Not Now"]
        if decline.exists && decline.isHittable { decline.tap(); continue }
        if side.exists && side.isHittable { if !side.isSelected { side.tap() }; return }
        if native.exists && native.isHittable { if !native.isSelected { native.tap() }; return }
        if tabBar.exists && tabBar.isHittable { if !tabBar.isSelected { tabBar.tap() }; return }
    } while Date.now < deadline
    XCTFail("Chats tab is unavailable.")
}

final class WorkspaceFlowTests: XCTestCase {
    @MainActor
    private func openDemo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        app.buttons["Open Demo Workspace"].tap()
        return app
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    @MainActor
    private func openChat(_ sid: String = "sample", login: Bool = false, landscape: Bool = false, fixture: String = UUID().uuidString, attachmentFixture: Bool = false, duoBook: Bool = false, needsLive: Bool = true, includeSyntheticToken: Bool = true, fixturePort: UInt16? = nil, inspectKeyboard: Bool = false, proxyKind: String? = nil, bridgedCards: Bool = false, bridgeOutage: Bool = false, recoverableOutage: Bool = false) throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The HTTPS peer runs on the simulator host.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        if !login { app.launchEnvironment["TM_UI_FIXTURE"] = fixture }
        let resolvedPort = fixturePort ?? ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"].flatMap(UInt16.init)
        if let port = resolvedPort {
            app.launchEnvironment["TM_UI_FIXTURE_PORT"] = String(port)
        }
        if !login, ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" {
            app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        }
        if let proxyKind {
            guard let proxyPort = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PROXY_PORT"] else {
                throw XCTSkip("Requires the local, restricted browser proxy fixture.")
            }
            app.launchEnvironment["TM_UI_FIXTURE_PROXY_KIND"] = proxyKind
            app.launchEnvironment["TM_UI_FIXTURE_PROXY_PORT"] = proxyPort
        }
        if bridgedCards { app.launchEnvironment["TM_UI_BRIDGE_INTERACTIONS"] = "1" }
        if bridgeOutage { app.launchEnvironment["TM_UI_BRIDGE_OUTAGE"] = "1" }
        if recoverableOutage { app.launchEnvironment["TM_UI_BRIDGE_OUTAGE"] = "recoverable" }
        if attachmentFixture { app.launchEnvironment["TM_UI_ATTACHMENT_FIXTURE"] = "1" }
        if sid == "scroll-stress" { app.launchEnvironment["TM_UI_TRANSCRIPT_EXTENT"] = "1" }
        if inspectKeyboard { app.launchEnvironment["TM_UI_KEYBOARD_GEOMETRY"] = "1" }
        if duoBook { app.launchEnvironment["TM_UI_DUO_BOOK"] = "1" }
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        app.launch()
        addTeardownBlock { @MainActor in
            guard (self.testRun?.failureCount ?? 0) > 0, app.state == .runningForeground else { return }
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "Accessibility hierarchy at failure"
            tree.lifetime = .keepAlways
            self.add(tree)
            self.capture("Screen at failure")
        }
        if landscape {
            waitUntil("The test window must be landscape.") {
                let window = app.windows.firstMatch.frame
                return window.width > window.height
            }
        }
        if !login {
            enterChat(sid, in: app, needsLive: needsLive)
            return app
        }
        let address = app.textFields["Server URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 8))
        address.tap()
        let fixturePath = includeSyntheticToken ? "test-relaunch-" : "test-relaunch-no-token-"
        address.typeText("https://127.0.0.1:\(resolvedPort ?? 18443)/" + fixturePath + UUID().uuidString.prefix(8).lowercased())
        if includeSyntheticToken {
            let token = app.secureTextFields["Optional access token"]
            if !token.exists {
                let auth = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Panel Authentication")).firstMatch
                if !auth.isHittable { app.swipeUp() }
                XCTAssertTrue(auth.waitForExistence(timeout: 8))
                auth.tap()
            }
            XCTAssertTrue(token.waitForExistence(timeout: 8))
            if !token.isHittable { app.swipeUp() }
            token.tap()
            token.typeText("simulator-only")
        }
        let connect = app.buttons["Connect"]
        if !connect.isHittable { app.swipeUp() }
        connect.tap()
        enterChat(sid, in: app, needsLive: needsLive)
        return app
        #endif
    }

    @MainActor
    private func backFromSessionDetails(in app: XCUIApplication) {
        let page = app.navigationBars.matching(
            NSPredicate(format: "identifier IN %@", ["Details", "Memory", "Timelines", "Report"])
        ).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Done"].exists, "Session details are a navigation page, not a sheet.")
        // On Duo the system puts Back in a separate right-hand glass
        // toolbar, outside the navigation bar's accessibility hierarchy.
        let railBack = app.buttons["BackButton"]
        let back = railBack.exists ? railBack : page.buttons.firstMatch
        XCTAssertTrue(back.exists, app.debugDescription)
        back.tap()
        XCTAssertTrue(app.buttons["fixed-chat-title"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func enterChat(_ sid: String, in app: XCUIApplication, needsLive: Bool = true) {
        selectChatsTab(in: app)
        let row = app.buttons["chat-session-" + sid]
        let all = app.buttons["chat-scope-all"]
        let declineSave = app.sheets["Save Password?"].buttons["Not Now"]
        let connectionError = app.staticTexts["server-connection-error"]
        let actions = app.textViews["chat-composer"]
        let deadline = Date.now.addingTimeInterval(65)
        let list = app.descendants(matching: .any).matching(identifier: "chat-session-list").firstMatch
        // On a cold simulator the list can appear before the system's password sheet.
        repeat {
            if declineSave.exists, declineSave.isHittable {
                declineSave.tap()
            } else if connectionError.exists {
                XCTFail(connectionError.label)
                return
            } else if row.waitForExistence(timeout: 2), row.isHittable {
                row.tap()
                if sid.hasPrefix("paused"), app.buttons["chat-resume"].waitForExistence(timeout: 3) { return }
                if sid == "pi-question", app.buttons["fixed-chat-title"].waitForExistence(timeout: 3) { return }
                if actions.waitForExistence(timeout: 3) {
                    guard needsLive else { return }
                    let live = app.descendants(matching: .any)
                        .matching(NSPredicate(format: "label CONTAINS %@", "Live channel ready")).firstMatch
                    XCTAssertTrue(live.waitForExistence(timeout: 15), "The chat opened without a live reply channel.")
                    return
                }
            } else if list.exists && list.isHittable && list.frame.width > 40 {
                list.swipeUp(velocity: .slow)
            } else if all.exists && all.isHittable && !app.navigationBars["All Chats"].exists {
                all.tap()
            } else if app.navigationBars["All Chats"].exists {
                app.swipeUp(velocity: .slow)
            }
        } while Date.now < deadline
        XCTFail("Could not enter chat \(sid). Row exists: \(row.exists), hittable: \(row.exists && row.isHittable).")
    }

    @MainActor
    private func openControls(_ app: XCUIApplication) {
        let settings = app.buttons["composer-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func waitForValue(_ expected: String, in element: XCUIElement,
                              file: StaticString = #filePath, line: UInt = #line) {
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 12), .completed,
                       "Expected \(expected), read \(String(describing: element.value))", file: file, line: line)
    }

    @MainActor
    func testConnectionFormRestoresSavedHTTPSAddress() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a local simulator fixture.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launch()
        let address = app.textFields["Server URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 8))
        let connect = app.buttons["Connect"]
        let port = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] ?? "18443"
        let fixture = "https://127.0.0.1:\(port)/test-relaunch-no-token-" + UUID().uuidString.prefix(8).lowercased()
        address.tap()
        address.typeText(fixture)
        waitForValue(fixture, in: address)
        if !connect.isHittable { app.swipeUp() }
        connect.tap()
        XCTAssertTrue(address.waitForNonExistence(timeout: 12), "A successful health check must open the workspace.")
        app.terminate()
        app.launch()
        let saved = app.buttons["Saved servers"]
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        // SwiftUI's Form exposes both the row and its nested native Menu.
        saved.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5)).tap()
        let profile = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label CONTAINS %@", "saved-server:" + fixture, fixture
        )).firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 8))
        profile.tap()
        waitForValue(fixture, in: address)
        XCTAssertFalse(app.secureTextFields["Optional access token"].exists)
        capture("Saved HTTPS server selected")
        #endif
    }

    @MainActor
    func testExecutorLockRouteUnlocksAndRestores() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a local synthetic gateway.")
        #else
        let app = XCUIApplication()
        let gateway = "http://127.0.0.1:18443/executor-lock-test-" + UUID().uuidString.lowercased()
        let addressText = gateway + "/api/proxy/12345678-1234-4321-8765-123456789abc/7729"
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launch()
        let address = app.textFields["Server URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 8))
        address.tap()
        address.typeText(addressText)
        let password = app.secureTextFields["executor-lock-password"]
        XCTAssertTrue(password.waitForExistence(timeout: 8), "Proxy URL selects the Executor Lock connection method.")
        password.tap()
        password.typeText("fixture-lock-password")
        let auth = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Panel Authentication")).firstMatch
        if !auth.isHittable { app.swipeUp() }
        XCTAssertTrue(auth.waitForExistence(timeout: 8))
        auth.tap()
        let gatewayToken = app.secureTextFields["executor-gateway-token"]
        let targetToken = app.secureTextFields["Optional target access token"]
        if !gatewayToken.isHittable { app.swipeUp() }
        gatewayToken.tap()
        gatewayToken.typeText("gateway-fixture")
        if !targetToken.isHittable { app.swipeUp() }
        targetToken.tap()
        targetToken.typeText("simulator-only")
        let connect = app.buttons["Connect"]
        if !connect.isHittable { app.swipeUp() }
        capture("Native Executor Lock connection")
        XCTAssertTrue(connect.isEnabled)
        connect.tap()
        enterChat("sample", in: app)
        let composer = app.textViews["chat-composer"]
        focusAfterLogin(composer, in: app)
        composer.typeText("Executor locked live reply")
        app.buttons["chat-send"].tap()
        XCTAssertTrue(app.staticTexts["Received Executor locked live reply"].waitForExistence(timeout: 20))
        app.terminate()
        app.launchArguments = []
        app.launch()
        enterChat("sample", in: app)
        focusAfterLogin(composer, in: app)
        composer.typeText("Restored Executor Lock")
        app.buttons["chat-send"].tap()
        XCTAssertTrue(app.staticTexts["Received Restored Executor Lock"].waitForExistence(timeout: 20))
        if app.buttons["workspace-side-tab-more"].exists {
            app.buttons["workspace-side-tab-more"].tap()
        } else { app.tabBars.buttons["More"].tap() }
        let plugins = app.descendants(matching: .any)["more-module-plugins"].firstMatch
        XCTAssertTrue(plugins.waitForExistence(timeout: 10))
        plugins.tap()
        let webFixture = app.descendants(matching: .any)["plugin-launch-web-fixture"].firstMatch
        XCTAssertTrue(webFixture.waitForExistence(timeout: 12))
        webFixture.tap()
        XCTAssertTrue(app.webViews["plugin-web-view"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Scoped plugin fixture"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["GET OK"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["Verify interactive POST"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["POST OK"].firstMatch.waitForExistence(timeout: 20))
        capture("Full-page scoped plugin through Executor Lock")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(webFixture.waitForExistence(timeout: 10))
        #endif
    }

    @MainActor
    func testFullPageWebViewportKeepsHeaderAndPaint() throws {
        try verifyFullPageWebViewport(forceSideRail: false)
    }

    @MainActor
    func testFullPageSideRailWebViewportKeepsHeaderAndFillsEdges() throws {
        try verifyFullPageWebViewport(forceSideRail: true)
    }

    @MainActor
    func testFloatingWebTitleHidesAndOpensPluginConfiguration() throws {
        try verifyFullPageWebViewport(forceSideRail: true, floating: true)
    }

    @MainActor
    private func verifyFullPageWebViewport(forceSideRail: Bool, floating: Bool = false) throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-0000-0000-000000000101"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        if forceSideRail { app.launchEnvironment["TM_UI_WEB_SIDE_RAIL"] = "1" }
        if floating { app.launchEnvironment["TM_UI_WEB_FLOATING_TITLE"] = "1" }
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let more = app.tabBars.buttons["More"]
        let sideMore = app.buttons["workspace-side-tab-more"]
        let labeledMore = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "More")).firstMatch
        if more.waitForExistence(timeout: 5) { more.tap() }
        else if sideMore.exists { sideMore.tap() }
        else if labeledMore.exists && labeledMore.isHittable { labeledMore.tap() }
        else {
            // Duo QA simulator exposes the native side rail without a More AX
            // button. The last item is fixed at the bottom of the physical rail.
            XCTAssertTrue(app.staticTexts["Groups"].exists)
            XCTAssertGreaterThan(app.windows.firstMatch.frame.height, app.windows.firstMatch.frame.width)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.92)).tap()
        }
        let plugins = app.descendants(matching: .any)["more-module-plugins"].firstMatch
        for _ in 0..<3 where !plugins.isHittable { app.scrollViews["more-modules-grid"].swipeUp() }
        XCTAssertTrue(plugins.waitForExistence(timeout: 10)); plugins.tap()
        let plugin = app.descendants(matching: .any)["plugin-launch-pi-runner"].firstMatch
        XCTAssertTrue(plugin.waitForExistence(timeout: 12)); plugin.tap()
        let web = app.webViews["plugin-web-view"]
        XCTAssertTrue(web.staticTexts["Managed admin fixture"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        let nativeFloating = !forceSideRail && app.descendants(matching: .any)["floating-web-title"].firstMatch.exists
        // Duo outer display may decline rotation while folded. Its actual
        // vertical tool rail can be verified without forcing an invalid pose.
        if !nativeFloating {
            XCUIDevice.shared.orientation = .landscapeLeft
            waitUntil("Landscape window") { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height }
        }
        // The More grid changes its navigation presentation at this width.
        // Reopen the same fixture if rotation returns to its native directory.
        if !web.waitForExistence(timeout: 3) {
            XCTAssertTrue(plugin.waitForExistence(timeout: 8)); plugin.tap()
        }
        XCTAssertTrue(web.staticTexts["Managed admin fixture"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        let window = app.windows.firstMatch.frame
        let close = app.buttons["Close"].firstMatch
        let reload = app.buttons["Reload"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        XCTAssertTrue(reload.waitForExistence(timeout: 8))
        let floatingTitle = app.descendants(matching: .any)["floating-web-title"].firstMatch
        let actualRail = (!floating && floatingTitle.exists) || (abs(close.frame.midX - reload.frame.midX) < 34
            && abs(close.frame.midY - reload.frame.midY) > 25
            && close.frame.midX > web.frame.maxX - 2)
        if forceSideRail || actualRail {
            XCTAssertEqual(web.frame.minY, window.minY, accuracy: 2, "The side-rail document itself reaches the top edge.")
            XCTAssertEqual(web.frame.maxY, window.maxY, accuracy: 2, "The side-rail document itself reaches the bottom edge.")
        }
        let bar = floating ? app.navigationBars.firstMatch : app.navigationBars["Pi Runner"].firstMatch
        if !actualRail { XCTAssertTrue(bar.waitForExistence(timeout: 8)) }
        let top = web.buttons["Check top control"].firstMatch
        XCTAssertTrue(top.waitForExistence(timeout: 8))
        if !actualRail {
            XCTAssertGreaterThanOrEqual(top.frame.minY, bar.frame.maxY - 2,
                                       "The top web control must be below the visible native title bar.")
            XCTAssertLessThan(top.frame.minY - bar.frame.maxY, 36, "Do not add a second empty header gutter.")
        }
        XCTAssertTrue(top.isHittable)
        top.tap()
        XCTAssertTrue(web.staticTexts["Top control works"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Close"].firstMatch.isHittable)
        XCTAssertTrue(app.buttons["Reload"].firstMatch.isHittable)
        // Sample the actual pixels, rather than assuming a full-height WebView
        // means there is no white band. Native safe area stays intact.
        let image = app.windows.firstMatch.screenshot().image
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        func rgb(_ y: CGFloat) throws -> [Int] {
            let point = CGPoint(x: image.size.width * 0.32, y: image.size.height * y)
            let pixel = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format)
                .image { _ in image.draw(at: CGPoint(x: -point.x, y: -point.y)) }.cgImage)
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let v = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
            return [Int(v[0]), Int(v[1]), Int(v[2])]
        }
        let middle = try rgb(0.72)
        for edge in [try rgb(0.015), try rgb(0.985)] {
            XCTAssertLessThan(edge[0], 230, "The vertical edge must use page paint, not a white strip.")
            XCTAssertLessThan(zip(middle, edge).map { pair in abs(pair.0 - pair.1) }.max() ?? 255, 44,
                              "The page background should continue through the vertical safe area.")
        }
        XCTAssertGreaterThan(window.height, 200)
        if floating || actualRail {
            XCTAssertTrue(floatingTitle.waitForExistence(timeout: 8))
            XCTAssertGreaterThan(floatingTitle.frame.midY, window.midY, "Title floats at the bottom, not on the web header.")
            floatingTitle.press(forDuration: 0.8)
            waitUntil("Long press hides title without opening configuration") { !floatingTitle.exists }
            XCTAssertFalse(app.buttons["web-plugin-config-done"].exists)
        }
        capture(actualRail ? "Actual side rail edge-to-edge" : "Aligned top control and matching canvas at both edges")
        web.swipeUp(velocity: .fast)
        if floating || actualRail { XCTAssertFalse(floatingTitle.exists) }
        web.swipeDown(velocity: .fast)
        for _ in 0..<3 where !top.isHittable { web.swipeDown(velocity: .fast) }
        XCTAssertTrue(top.isHittable, "The web header must be reachable again after scrolling away and back.")
        if !actualRail && bar.exists {
            XCTAssertGreaterThanOrEqual(top.frame.minY, bar.frame.maxY - 2, "The title must not cover the top control after scrolling back.")
        }
        top.tap()
        XCTAssertTrue(web.staticTexts["Top control works again"].waitForExistence(timeout: 5))
        if floating || actualRail {
            XCTAssertTrue(floatingTitle.waitForExistence(timeout: 8))
            capture("Floating title restored without white bands")
            floatingTitle.tap()
            let done = app.buttons["web-plugin-config-done"]
            XCTAssertTrue(done.waitForExistence(timeout: 8))
            XCTAssertTrue(app.textFields["Display Name"].waitForExistence(timeout: 8))
            XCTAssertEqual(app.textFields["Display Name"].value as? String, "Fixture name")
            done.tap()
            XCTAssertTrue(web.buttons["Check top control"].waitForExistence(timeout: 8))
        }
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(plugin.waitForExistence(timeout: 10))
        #else
        throw XCTSkip("Requires a synthetic server and side-rail viewport fixture.")
        #endif
    }

    @MainActor
    func testSavedPanelAdminAndExecutorsAuthentication() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        let address = "http://127.0.0.1:18443/admin-auth-test-" + UUID().uuidString.lowercased()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        let url = app.textFields["Server URL"]
        XCTAssertTrue(url.waitForExistence(timeout: 10))
        url.tap()
        url.typeText(address)
        func expand(_ name: String) {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            for _ in 0..<4 where !row.isHittable { app.swipeUp() }
            XCTAssertTrue(row.waitForExistence(timeout: 8))
            row.tap()
        }
        expand("Panel Authentication")
        let panel = app.secureTextFields["Optional access token"]
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        panel.tap(); panel.typeText("simulator-only")
        expand("Admin Authentication")
        let admin = app.secureTextFields["server-admin-key"]
        XCTAssertTrue(admin.waitForExistence(timeout: 8))
        if !admin.isHittable { app.swipeUp() }
        admin.tap(); admin.typeText("fixture-saved-admin")
        expand("Executors Authentication")
        let executorsAuth = app.secureTextFields["server-executors-auth"]
        XCTAssertTrue(executorsAuth.waitForExistence(timeout: 8))
        if !executorsAuth.isHittable { app.swipeUp() }
        executorsAuth.tap(); executorsAuth.typeText("fixture-saved-executors")
        capture("Three independent optional server authentication fields")
        let connect = app.buttons["Connect"]
        if !connect.isHittable { app.swipeUp() }
        connect.tap()
        enterChat("sample", in: app)
        app.terminate()
        app.launchArguments = []
        app.launch()
        enterChat("sample", in: app)
        func openModule(_ id: String) {
            let side = app.buttons["workspace-side-tab-more"]
            if side.exists { side.tap() }
            else { app.tabBars.buttons["More"].tap() }
            let tile = app.buttons["more-module-" + id].firstMatch
            for _ in 0..<3 where !tile.isHittable { app.swipeUp() }
            XCTAssertTrue(tile.waitForExistence(timeout: 10))
            tile.tap()
        }
        func returnToMore() {
            let back = app.navigationBars.buttons.matching(NSPredicate(format: "label CONTAINS %@", "More")).firstMatch
            if back.exists && back.isHittable { back.tap() }
            else if app.buttons["BackButton"].exists { app.buttons["BackButton"].tap() }
            else { app.navigationBars.buttons.firstMatch.tap() }
        }
        openModule("settings")
        let config = app.textFields["workspace-setting-TM_PORT"].firstMatch
        if UIDevice.current.userInterfaceIdiom != .pad {
            app.buttons["workspace-settings-page-Server"].firstMatch.tap()
        }
        XCTAssertTrue(config.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.secureTextFields["Server admin key"].exists)
        capture("Server Settings automatically authenticated")
        returnToMore()
        openModule("executors")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Automatic fixture executor")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.secureTextFields["executors-password"].exists)
        capture("Executors automatically authenticated")
        returnToMore()
        openModule("plugins")
        let plugin = app.descendants(matching: .any)["plugin-launch-pi-runner"].firstMatch
        XCTAssertTrue(plugin.waitForExistence(timeout: 12))
        plugin.tap()
        XCTAssertTrue(app.staticTexts["Native admin authenticated"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Non-admin endpoint stayed isolated"].firstMatch.waitForExistence(timeout: 10))
        capture("Plugin automatic admin with native scoped token")
        #endif
    }

    @MainActor
    func testCloudServerProfilesAreOptInAndKeepRoutesExplicit() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_CLOUD_PROFILES"] = "1"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let sync = app.switches["server-icloud-sync"]
        if !sync.isHittable { app.swipeUp() }
        XCTAssertTrue(sync.waitForExistence(timeout: 10))
        XCTAssertEqual(sync.value as? String, "0")
        sync.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        waitForValue("1", in: sync)
        if !app.descendants(matching: .any)["server-icloud-count"].firstMatch.isHittable { app.swipeUp() }
        XCTAssertTrue(app.descendants(matching: .any)["server-icloud-count"].firstMatch.waitForExistence(timeout: 8))
        let menu = app.buttons["Saved servers"]
        if !menu.isHittable { app.swipeDown() }
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        let profile = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "cloud-fixture.invalid:7729")).firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 8))
        profile.tap()
        let address = app.textFields["Server URL"]
        XCTAssertEqual(address.value as? String, "http://cloud-fixture.invalid:7729")
        let host = app.textFields["proxy-host"]
        XCTAssertTrue(host.waitForExistence(timeout: 8))
        XCTAssertEqual(host.value as? String, "proxy-fixture.invalid")
        XCTAssertEqual(app.textFields["proxy-port"].value as? String, "1080")
        let token = app.secureTextFields["Optional access token"]
        XCTAssertTrue(token.exists)
        XCTAssertFalse((token.value as? String ?? "").isEmpty)
        capture("iCloud saved server uses scoped proxy and synced Keychain credential")
        #endif
    }

    @MainActor
    func testBridgeDiscoveryUsesExactSavedProfile() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_CLOUD_PROFILES"] = "1"
        app.launchEnvironment["TM_UI_BRIDGE_FIXTURE"] = "1"
        app.launchEnvironment["TM_UI_BRIDGE_METRICS_FIXTURE"] = "1"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let sync = app.switches["server-icloud-sync"]
        for _ in 0..<5 where !sync.isHittable { app.swipeUp() }
        XCTAssertTrue(sync.waitForExistence(timeout: 10))
        sync.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        waitForValue("1", in: sync)
        let menu = app.buttons["Saved servers"]
        for _ in 0..<5 where !menu.isHittable { app.swipeDown() }
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        let profile = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "cloud-fixture.invalid:7729")).firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 8))
        profile.tap()
        let picker = app.descendants(matching: .any)["server-connection-selection"].firstMatch
        for _ in 0..<5 where !picker.isHittable { app.swipeUp() }
        XCTAssertTrue(picker.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.switches["server-bridge-fallback"].exists)
        picker.tap()
        let bridgeChoice = app.buttons["iCloud Bridge"]
        XCTAssertTrue(bridgeChoice.waitForExistence(timeout: 8), app.debugDescription)
        bridgeChoice.tap()
        let fixtureHost = app.staticTexts["Mac Bridge QA Fixture"]
        // The diagnostics row can push the host below the visible viewport.
        for _ in 0..<5 where !fixtureHost.isHittable { app.swipeUp() }
        XCTAssertTrue(fixtureHost.waitForExistence(timeout: 20), app.debugDescription)
        let availability = app.descendants(matching: .any)["server-bridge-availability"].firstMatch
        XCTAssertTrue(availability.exists)
        XCTAssertLessThan(availability.frame.height, 100, "Bridge status must remain a compact row")
        XCTAssertFalse(app.descendants(matching: .any)["server-connection-route"].exists)
        capture("Explicit iCloud Bridge selection and availability")
        let diagnostics = app.descendants(matching: .any)["server-bridge-diagnostics"].firstMatch
        for _ in 0..<5 where !diagnostics.isHittable { app.swipeDown() }
        XCTAssertTrue(diagnostics.waitForExistence(timeout: 10))
        diagnostics.tap()
        XCTAssertTrue(app.navigationBars["Bridge Diagnostics"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Memory hits"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Disk hits"].exists)
        capture("Bridge local cache and transfer diagnostics")
        app.navigationBars["Bridge Diagnostics"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Connect to Server"].waitForExistence(timeout: 10))
        for _ in 0..<8 where !picker.isHittable { app.swipeDown() }
        XCTAssertTrue(picker.isHittable)
        picker.tap()
        let normalChoice = app.buttons["Normal connection"]
        XCTAssertTrue(normalChoice.waitForExistence(timeout: 8))
        normalChoice.tap()
        XCTAssertTrue(app.descendants(matching: .any)["server-connection-route"].exists)
        // Switching to another address must not retain this Bridge grant.
        let address = app.textFields["Server URL"]
        for _ in 0..<8 where !address.isHittable { app.swipeDown() }
        address.tap()
        if let previous = address.value as? String {
            address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
        }
        address.typeText("https://different-fixture.invalid")
        for _ in 0..<6 { app.swipeUp() }
        XCTAssertFalse(app.descendants(matching: .any)["server-bridge-availability"].exists)
        #endif
    }

    @MainActor
    func testExplicitBridgeConnectAndRestoreSelection() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_CLOUD_PROFILES"] = "1"
        app.launchEnvironment["TM_UI_BRIDGE_FIXTURE"] = "1"
        app.launchEnvironment["TM_UI_BRIDGE_EXPLICIT_CONNECT_FIXTURE"] = "1"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let servers = app.buttons["Saved servers"]
        XCTAssertTrue(servers.waitForExistence(timeout: 15), app.debugDescription)
        servers.tap()
        let profile = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "bridge-connect-fixture.invalid:7729")).firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 8))
        profile.tap()
        let picker = app.descendants(matching: .any)["server-connection-selection"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        picker.tap()
        let bridge = app.buttons["iCloud Bridge"]
        XCTAssertTrue(bridge.waitForExistence(timeout: 8))
        bridge.tap()
        let connect = app.buttons["Connect"]
        XCTAssertTrue(connect.isEnabled)
        connect.tap()
        let homeServer = app.descendants(matching: .any)["home-server"].firstMatch
        if !homeServer.waitForExistence(timeout: 15) {
            let error = app.descendants(matching: .any)["server-connection-error"].firstMatch
            for _ in 0..<7 where !error.exists { app.swipeUp() }
            XCTFail("Manual Bridge Connect did not finish: " + (error.exists ? error.label : app.debugDescription))
            return
        }
        let connectedStatus = app.staticTexts.matching(NSPredicate(format: "label == %@", "Bridge · Connected")).firstMatch
        XCTAssertTrue(connectedStatus.waitForExistence(timeout: 12), app.debugDescription)
        capture("Explicit Bridge connected through synthetic health")
        app.terminate()
        app.launchArguments = ["-taskManagerDemo", "NO"]
        app.launch()
        XCTAssertTrue(homeServer.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(connectedStatus.waitForExistence(timeout: 12), app.debugDescription)
        let settings = app.buttons["Connection Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(picker.staticTexts["iCloud Bridge"].exists ||
                      (picker.value as? String ?? "").contains("iCloud Bridge"), app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any)["server-connection-route"].exists)
        capture("Explicit Bridge last successful selection restored")
        #endif
    }

    @MainActor
    func testConnectionFormPreservesAddressAfterValidationError() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launch()
        let address = app.textFields["Server URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 8))
        let connect = app.buttons["Connect"]
        XCTAssertFalse(connect.isEnabled)
        XCTAssertFalse(app.secureTextFields["Optional access token"].exists)
        address.tap()
        let invalid = "ftp://127.0.0.1"
        address.typeText(invalid)
        if !connect.isHittable { app.swipeUp() }
        connect.tap()
        let error = app.descendants(matching: .any)["server-connection-error"].firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 8))
        waitForValue(invalid, in: address)
        XCTAssertTrue(connect.isEnabled)
    }

    @MainActor
    func testConnectAndChatOverHTTPS() throws {
        let monitor = addUIInterruptionMonitor(withDescription: "Decline saving the synthetic credential") { prompt in
            let decline = prompt.buttons["Not Now"]
            guard prompt.label == "Save Password?" || prompt.staticTexts["Save Password?"].exists,
                  decline.exists else { return false }
            decline.tap()
            return true
        }
        defer { removeUIInterruptionMonitor(monitor) }
        let app = try openChat(login: true)
        let composer = app.textViews["chat-composer"]
        let message = "Check " + UUID().uuidString.prefix(8)
        focusAfterLogin(composer, in: app)
        composer.typeText(message)
        app.buttons["chat-send"].tap()
        let reply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Received " + message)).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        waitForValue("", in: composer)
        app.terminate()
        app.launchArguments = []
        app.launch()
        enterChat("sample", in: app)
        let next = "Restored " + UUID().uuidString.prefix(8)
        focusAfterLogin(composer, in: app)
        composer.typeText(next)
        app.buttons["chat-send"].tap()
        let restoredReply = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Received " + next)).firstMatch
        XCTAssertTrue(restoredReply.waitForExistence(timeout: 15))
    }

    @MainActor
    func testSendAfterRelaunchWithKeyboardInPortrait() throws {
        try checkSendingAcrossRelaunch(landscape: false)
    }

    @MainActor
    func testWideIPadSideTabsStayOutsideChat() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a simulator loopback fixture")
        #else
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "Requires a wide iPad window.")
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18475"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let rail = app.descendants(matching: .any)["workspace-side-tab-rail"].firstMatch
        XCTAssertTrue(rail.waitForExistence(timeout: 12))
        enterChat("sample", in: app, needsLive: false)
        let title = app.buttons["fixed-chat-title"].firstMatch
        let composer = app.textViews["chat-composer"].firstMatch
        XCTAssertTrue(title.isHittable)
        XCTAssertTrue(composer.isHittable)
        XCTAssertLessThanOrEqual(title.frame.maxX, rail.frame.minX + 1)
        XCTAssertLessThanOrEqual(composer.frame.maxX, rail.frame.minX + 1)
        XCTAssertFalse(app.buttons.allElementsBoundByIndex.contains { $0.label == "More" && $0.identifier != "workspace-side-tab-more" && $0.isHittable })
        capture("Right side tab rail outside the Chats content")
        let more = app.buttons["workspace-side-tab-more"].firstMatch
        XCTAssertTrue(more.isHittable)
        more.tap()
        XCTAssertTrue(app.buttons["more-module-settings"].firstMatch.waitForExistence(timeout: 10))
        let modules = app.descendants(matching: .any)["more-modules-grid"].firstMatch
        let todos = app.buttons["more-module-todos"].firstMatch
        let search = app.buttons["more-search"].firstMatch
        XCTAssertTrue(search.isHittable)
        XCTAssertLessThan(todos.frame.minX - modules.frame.minX, 40, "Use the leading edge, like Duo.")
        XCTAssertEqual(todos.frame.minX, search.frame.minX, accuracy: 4)
        XCTAssertGreaterThan(search.frame.midY, modules.frame.midY)
        XCTAssertLessThanOrEqual(search.frame.maxX, rail.frame.minX + 1)
        capture("Wide More with a leading grid and bottom search")
        let window = app.windows.firstMatch
        let morePixels = try paneSurfaceSamples(in: window, x: [0.89, 0.98])
        let mail = app.buttons["more-module-mails"].firstMatch
        XCTAssertTrue(mail.isHittable)
        mail.tap()
        let message = app.buttons["mail-message-fixture:41:6"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 12))
        message.tap()
        XCTAssertTrue(app.staticTexts["mail-message-subject"].firstMatch.waitForExistence(timeout: 12))
        let mailPixels = try paneSurfaceSamples(in: window, x: [0.89, 0.98])
        XCTAssertEqual(mailPixels[0], mailPixels[1], accuracy: 3, "Mail must continue its reading color underneath the rail.")
        XCTAssertEqual(morePixels[0], morePixels[1], accuracy: 3, "More must share its own grouped background with the rail.")
        XCTAssertGreaterThan(mailPixels[1] - morePixels[1], 5, "The rail must follow the active module, not the More tab's default.")
        capture("Mail reader with background extended under the right rail")
        app.buttons["workspace-side-tab-tasks"].firstMatch.tap()
        let empty = app.staticTexts["Select a task"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 12))
        let task = app.buttons["workspace-item-job-working"].firstMatch
        XCTAssertTrue(task.waitForExistence(timeout: 10))
        let taskPixels = try paneSurfaceSamples(in: window, x: [0.005, 0.89, 0.98])
        for pixel in taskPixels {
            XCTAssertEqual(pixel, morePixels[0], accuracy: 3)
            XCTAssertGreaterThan(pixel, 238, "Use the Duo light grouped palette, not the darker Mac gray.")
        }
        capture("Wide Tasks with a matched directory, detail, and side rail")
        task.tap()
        XCTAssertTrue(app.staticTexts["Fixture newest log"].firstMatch.waitForExistence(timeout: 12))
        capture("Wide Tasks selected detail with matching canvas")
        app.buttons["workspace-side-tab-chats"].firstMatch.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        #endif
    }

    @MainActor
    private func paneSurfaceSamples(in window: XCUIElement, x positions: [CGFloat]) throws -> [Double] {
        let image = window.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return try positions.map { x in
            let point = CGPoint(x: image.size.width * x, y: image.size.height * 0.72)
            let pixel = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format)
                .image { _ in image.draw(at: CGPoint(x: -point.x, y: -point.y)) }.cgImage)
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let rgb = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            return (Double(rgb[0]) + Double(rgb[1]) + Double(rgb[2])) / 3
        }
    }

    @MainActor
    func testSendAfterRelaunchWithKeyboardOnIPadLandscape() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad landscape coverage") }
        try checkSendingAcrossRelaunch(landscape: true)
    }

    @MainActor
    func testSendAfterRestoringSavedServerOnIPad() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad saved-server coverage") }
        try checkSendingAcrossRelaunch(landscape: false, savedServer: true)
    }

    @MainActor
    private func checkSendingAcrossRelaunch(landscape: Bool, savedServer: Bool = false) throws {
        let fixture = landscape ? "00000000-0000-4000-8000-000000000098" : "00000000-0000-4000-8000-000000000097"
        // The same local HTTPS fixture works without a token; entering an
        // optional password triggers a separate system save-password workflow.
        let app = try openChat(login: savedServer, landscape: landscape, fixture: fixture,
                               needsLive: false, includeSyntheticToken: !savedServer)
        let composer = app.textViews["chat-composer"]

        func sendAndVerify(_ text: String, stage: String) {
            focusAfterLogin(composer, in: app)
            composer.typeText(text)
            let send = app.buttons["chat-send"]
            waitUntil("The ordinary Send button must be enabled and hittable: " + stage) {
                composer.value as? String == text && send.exists && send.isHittable && send.isEnabled
            }
            let keyboard = app.keyboards.firstMatch
            if keyboard.exists {
                XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY,
                                         "Send must sit above the keyboard: " + stage)
            }
            capture("Before send: " + stage)
            send.tap()
            // One tap only. A local echo distinguishes an ignored tap from
            // an accepted tap whose network request or reply is still pending.
            let user = chatRows(app, containing: text).matching(NSPredicate(format: "label CONTAINS %@", "You"))
            XCTAssertTrue(user.firstMatch.waitForExistence(timeout: 5), "No local echo: " + stage)
            waitForValue("", in: composer)
            let reply = chatRows(app, containing: "Received " + text)
            XCTAssertTrue(reply.firstMatch.waitForExistence(timeout: 15), "No server echo: " + stage)
            XCTAssertEqual(reply.count, 1, "Duplicate reply: " + stage)
        }
        let first = "Check " + UUID().uuidString.prefix(8)
        sendAndVerify(first, stage: "fresh connection")
        app.terminate()
        if savedServer { app.launchArguments = [] }
        app.launch()
        enterChat("sample", in: app, needsLive: false)
        XCTAssertTrue(chatRows(app, containing: "Received " + first).firstMatch.waitForExistence(timeout: 8))
        sendAndVerify("Restored " + UUID().uuidString.prefix(8), stage: "after relaunch")
    }

    @MainActor
    private func focusAfterLogin(_ composer: XCUIElement, in app: XCUIApplication) {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let keyboard = app.keyboards.firstMatch
        let deadline = Date.now.addingTimeInterval(20)
        repeat {
            for scene in [system, app] {
                let decline = scene.buttons["Not Now"].firstMatch
                if (scene.staticTexts["Save Password?"].firstMatch.exists || scene.sheets["Save Password?"].firstMatch.exists),
                   decline.exists, decline.isHittable { decline.tap() }
            }
            composer.tap()
            if keyboard.waitForExistence(timeout: 2) { return }
        } while Date.now < deadline
        XCTFail("The chat keyboard did not open after the connection form closed.")
    }

    @MainActor
    private func chooseExtendedContext(in app: XCUIApplication) {
        // Wide model pickers use the native inspector's segmented control;
        // compact ones use the context menu. Exercise the visible UI.
        let segments = app.segmentedControls["model-browser-context-segments"].firstMatch
        if segments.exists {
            let extended = segments.buttons["1M"].firstMatch
            XCTAssertTrue(extended.waitForExistence(timeout: 8))
            extended.tap()
            waitUntil("The extended context is selected in the inspector.") { extended.isSelected }
            return
        }
        let context = app.buttons["model-browser-context"].firstMatch
        XCTAssertTrue(context.waitForExistence(timeout: 8))
        XCTAssertTrue(context.isEnabled)
        context.tap()
        let extended = app.buttons["1M tokens"].firstMatch
        XCTAssertTrue(extended.waitForExistence(timeout: 8), app.debugDescription)
        extended.tap()
        waitForValue("1M", in: context)
    }

    @MainActor
    func testModelUsageAndCompactPreserveDraft() throws {
        let app = try openChat()
        let composer = app.descendants(matching: .any).matching(identifier: "chat-composer").firstMatch
        composer.tap()
        composer.typeText("Keep this draft")
        openControls(app)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        let picker = app.buttons["session-model-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 12))
        picker.tap()
        app.buttons["model-browser-choice-harbor"].tap()
        chooseExtendedContext(in: app)
        app.buttons["model-browser-use"].tap()
        app.buttons["session-model-apply"].tap()
        app.buttons["Confirm model change"].tap()
        let current = app.descendants(matching: .any).matching(identifier: "session-model-current").firstMatch
        waitForValue("harbor[1m]", in: current)
        let percent = app.descendants(matching: .any).matching(identifier: "session-context-used").firstMatch
        for _ in 0..<3 where !percent.isHittable { app.swipeUp() }
        waitForValue(0.25.formatted(.percent), in: percent)
        let compact = app.buttons["session-compact"]
        for _ in 0..<3 where !compact.isHittable { app.swipeDown() }
        compact.tap()
        app.buttons["Request compact"].tap()
        // Usage can temporarily leave the accessibility tree as the list reloads.
        // The percent is text, so read its value instead of asking for a hit point.
        app.swipeUp()
        XCTAssertTrue(percent.waitForExistence(timeout: 12))
        waitForValue(0.05.formatted(.percent), in: percent)
        backFromSessionDetails(in: app)
        XCTAssertEqual(composer.value as? String, "Keep this draft")
    }

    @MainActor
    func testSharedModelBrowserSearchFavoritesAndCancel() throws {
        let app = try openChat()
        openControls(app)
        let entry = app.buttons["session-model-picker"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()

        let search = app.searchFields["model-browser-search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        let provenance = app.buttons["model-browser-default"].firstMatch
        XCTAssertTrue(provenance.label.contains("Fixture runner settings")
                      || app.staticTexts["Source: Fixture runner settings"].exists)
        let star = app.buttons["model-browser-star-harbor"].firstMatch
        XCTAssertTrue(star.waitForExistence(timeout: 6))
        let alreadyFavorite = star.label == "Remove favorite"
        if !alreadyFavorite { star.tap() }
        let favorites = app.buttons["Favorites"].firstMatch
        XCTAssertTrue(favorites.waitForExistence(timeout: 5))
        favorites.tap()
        XCTAssertTrue(app.buttons["model-browser-favorite-harbor"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["model-browser-default"].exists)
        capture("Session Model favorites")
        app.buttons["All Models"].firstMatch.tap()
        capture("Session Model catalog")

        search.tap()
        search.typeText("Harb")
        XCTAssertFalse(app.buttons["model-browser-choice-orbit"].exists)
        XCTAssertTrue(app.buttons["model-browser-choice-harbor"].exists)
        app.buttons["model-browser-choice-harbor"].firstMatch.tap()
        app.buttons["model-browser-close"].firstMatch.tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["session-model-apply"].isEnabled, "Closing the browser must not stage an edit")

        entry.tap()
        let starred = app.buttons["model-browser-star-harbor"].firstMatch
        XCTAssertTrue(starred.waitForExistence(timeout: 6))
        XCTAssertEqual(starred.label, "Remove favorite")
        if !alreadyFavorite { starred.tap() }
        app.buttons["model-browser-close"].firstMatch.tap()
    }

    @MainActor
    func testModelBrowserWideInspectorTracksSelection() throws {
        let app = try openChat(landscape: true)
        let window = app.windows.firstMatch
        guard window.frame.width >= 900 else { throw XCTSkip("Use a wide landscape simulator.") }
        openControls(app)
        let entry = app.buttons["session-model-picker"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()
        let search = app.searchFields["model-browser-search"].firstMatch
        let details = app.staticTexts["model-browser-inspector-title"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        let harbor = app.buttons["model-browser-choice-harbor"].firstMatch
        XCTAssertTrue(harbor.waitForExistence(timeout: 8))
        harbor.tap()
        waitUntil("The inspector updates without leaving the catalog.") { details.label == "Harbor" }
        XCTAssertGreaterThan(details.frame.minX, search.frame.maxX)
        let apply = app.buttons["model-browser-use"].firstMatch
        XCTAssertTrue(apply.isHittable)
        XCTAssertGreaterThan(apply.frame.midX, harbor.frame.midX)
        let contexts = app.segmentedControls["model-browser-context-segments"].firstMatch
        let standard = contexts.buttons["Standard"].firstMatch
        let extended = contexts.buttons["1M"].firstMatch
        XCTAssertTrue(extended.waitForExistence(timeout: 8))
        XCTAssertTrue(standard.isSelected)
        extended.tap()
        waitUntil("The extended context is selected in the inspector.") { extended.isSelected }
        capture("Session Model landscape context")
        app.buttons["model-browser-close"].firstMatch.tap()
        XCTAssertFalse(app.buttons["session-model-apply"].firstMatch.isEnabled)
    }

    @MainActor
    func testWideModelCatalogScrollKeepsRowsClearOfFixedHeader() throws {
        let app = try openChat(landscape: true, fixture: "00000000-0000-4000-8000-000000000196")
        let window = app.windows.firstMatch
        guard window.frame.width >= 900 else { throw XCTSkip("Use a wide landscape simulator.") }
        openControls(app)
        app.buttons["session-model-picker"].firstMatch.tap()
        let search = app.searchFields["model-browser-search"].firstMatch
        let scope = app.segmentedControls["model-browser-scope"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        let first = app.buttons["model-browser-choice-fixture-1-01"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.exists)
        list.swipeUp(velocity: .slow)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "model-browser-choice-fixture-"))
        let visible = rows.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.minY >= scope.frame.maxY + 8
            && $0.frame.maxY <= window.frame.maxY - 8 }
        XCTAssertGreaterThan(visible.count, 2, "The fixed search/scope header must leave a usable scrolling catalog.")
        let headers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "model-browser-provider-"))
        for header in headers.allElementsBoundByIndex where header.isHittable {
            for row in visible {
                XCTAssertFalse(header.frame.intersects(row.frame), "A provider heading must not overlap the scrollable model label.")
            }
        }
        capture("Long model catalog scrolled below fixed controls")
        let candidate = try XCTUnwrap(visible.first)
        let selectedName = candidate.label
        candidate.tap()
        let inspector = app.staticTexts["model-browser-inspector-title"].firstMatch
        waitUntil("The visibly scrolled model can be selected.") { inspector.label == selectedName }
        XCTAssertTrue(app.buttons["model-browser-use"].firstMatch.isHittable)
        app.buttons["model-browser-close"].firstMatch.tap()
    }

    @MainActor
    func testControlActionsDisabledDuringReply() throws {
        let app = try openChat("working")
        openControls(app)
        let compact = app.buttons["session-compact"]
        XCTAssertTrue(compact.waitForExistence(timeout: 12))
        XCTAssertFalse(compact.isEnabled)
        XCTAssertFalse(app.buttons["session-model-picker"].isEnabled)
    }

    @MainActor
    private func openPinnedMessages(in app: XCUIApplication) {
        let shortcut = app.buttons["composer-pins"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 8))
        shortcut.tap()
    }

    @MainActor
    func testPinAndRevealOlderMessage() throws {
        let app = try openChat()
        let turn = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "chat-turn-", "Ready for a message")
        ).firstMatch
        turn.press(forDuration: 1)
        app.buttons["Pin"].tap()
        let marked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Pinned"), object: turn)
        XCTAssertEqual(XCTWaiter.wait(for: [marked], timeout: 10), .completed)
        openPinnedMessages(in: app)
        XCTAssertTrue(app.staticTexts["Ready for a message"].waitForExistence(timeout: 10))
        let older = app.staticTexts["Archived checkpoint"]
        XCTAssertTrue(older.waitForExistence(timeout: 8))
        app.buttons["reveal-pin-archived-checkpoint"].tap()
        let original = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "chat-turn-", "Archived checkpoint")
        ).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 12))
        XCTAssertTrue(original.isHittable)
        original.press(forDuration: 1)
        app.buttons["Unpin"].tap()
        openPinnedMessages(in: app)
        XCTAssertTrue(app.staticTexts["Ready for a message"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["reveal-pin-archived-checkpoint"].waitForNonExistence(timeout: 8))
    }

    @MainActor
    func testNotebookPluginLaunchShowsNativeLoadingSkeleton() throws {
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000000261"
        let app = try openChat(landscape: wide, fixture: fixture)
        let more = app.buttons["workspace-side-tab-more"].exists ? app.buttons["workspace-side-tab-more"] : app.tabBars.buttons["More"]
        more.tap()
        let plugins = app.buttons["more-module-plugins"]
        if !plugins.isHittable { app.swipeUp() }
        XCTAssertTrue(plugins.waitForExistence(timeout: 10)); plugins.tap()
        let notebook = app.descendants(matching: .any)["plugin-launch-notebook"].firstMatch
        XCTAssertTrue(notebook.waitForExistence(timeout: 12)); notebook.tap()
        XCTAssertFalse(app.webViews["plugin-web-view"].exists)
        if !wide {
            let all = app.staticTexts["All Notes"].firstMatch
            if all.waitForExistence(timeout: 2) && all.isHittable { all.tap() }
        }
        let skeleton = app.descendants(matching: .any)["notebook-index-loading"].firstMatch
        XCTAssertTrue(skeleton.waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["No Notes"].exists)
        capture("Notebook native list skeleton")
        let entry = app.descendants(matching: .any)["notebook-note-sample"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 15))
        XCTAssertTrue(skeleton.waitForNonExistence(timeout: 3)); entry.tap()
        let detailLoading = app.descendants(matching: .any)["notebook-detail-loading"].firstMatch
        XCTAssertTrue(detailLoading.waitForExistence(timeout: 4))
        capture("Notebook native detail skeleton")
        XCTAssertTrue(app.staticTexts["Fixture Session Note"].waitForExistence(timeout: 12))
        XCTAssertFalse(detailLoading.exists)
        XCTAssertFalse(app.webViews["plugin-web-view"].exists)
        XCTAssertTrue(app.buttons["notebook-edit-note"].exists)
    }

    @MainActor
    func testNotificationPluginLinkOpensExactNativeNotebook() throws {
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000000262"
        let app = try openChat(landscape: wide, fixture: fixture)
        let more = app.buttons["workspace-side-tab-more"].exists ? app.buttons["workspace-side-tab-more"] : app.tabBars.buttons["More"]
        more.tap()
        let notifications = app.buttons["more-module-notifications"]
        if !notifications.isHittable { app.swipeUp() }
        XCTAssertTrue(notifications.waitForExistence(timeout: 10)); notifications.tap()
        let row = app.buttons["notification-42"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8)); row.tap()
        let open = app.buttons["notification-open-entity"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5)); open.tap()
        XCTAssertTrue(app.staticTexts["Fixture Session Note"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["notebook-edit-note"].exists)
        XCTAssertFalse(app.webViews["plugin-web-view"].exists)
        XCTAssertFalse(app.webViews["workspace-browser-webview"].exists)
        capture("Notification opens exact native Notebook note")
    }

    @MainActor
    func testChatHTTPPluginLinkOpensNativeNote() throws {
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000000264"
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad, fixture: fixture)
        let link = app.links.matching(NSPredicate(format: "label CONTAINS %@", "Open synthetic notebook")).firstMatch
        if link.waitForExistence(timeout: 5) {
            link.tap()
        } else {
            let message = chatRows(app, containing: "Open synthetic notebook").firstMatch
            XCTAssertTrue(message.waitForExistence(timeout: 10), app.debugDescription)
            message.tap()
        }
        XCTAssertTrue(app.staticTexts["Fixture Session Note"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons["notebook-edit-note"].exists)
        XCTAssertFalse(app.webViews["plugin-web-view"].exists)
        capture("Chat HTTP link opens native Notebook")
    }

    @MainActor
    private func openPluginTestWorkspace(fixture: String = UUID().uuidString, fixturePort: String? = nil, plaintext: Bool = false) throws -> XCUIApplication {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires an isolated synthetic server.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = fixture
        if let port = fixturePort ?? ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] {
            app.launchEnvironment["TM_UI_FIXTURE_PORT"] = port
        }
        if plaintext || ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" {
            app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        }
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        addTeardownBlock { @MainActor in
            if (self.testRun?.failureCount ?? 0) > 0 {
                let tree = XCTAttachment(string: app.debugDescription)
                tree.lifetime = .keepAlways
                self.add(tree)
                self.capture("Native plugin failure")
            }
            app.terminate()
        }
        XCTAssertTrue(app.scrollViews["home-dashboard"].firstMatch.waitForExistence(timeout: 15))
        return app
        #endif
    }

    @MainActor
    private func checkPluginSearch(_ id: String, matching text: String, in app: XCUIApplication) {
        let launcher = app.buttons[id].firstMatch
        let editor = app.searchFields[id].firstMatch
        if UIDevice.current.userInterfaceIdiom == .phone {
            // Compact uses the native inline search field. No separate
            // overlay should replace it as the keyboard becomes visible.
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
            editor.tap()
            editor.typeText(text)
            XCTAssertEqual(editor.value as? String, text)
            capture("Native plugin search focused")
            editor.typeText("\n")
            XCTAssertEqual(editor.value as? String, text)
            return
        }
        XCTAssertTrue(launcher.waitForExistence(timeout: 8), app.debugDescription)
        let dock = launcher.frame
        launcher.tap()
        let close = app.buttons["workspace-close-search"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8), "Search must appear inside the presented native page.")
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        editor.typeText(text)
        XCTAssertEqual(editor.value as? String, text)
        let keyboard = app.keyboards.firstMatch
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            close.isHittable && (!keyboard.exists || close.frame.maxY <= keyboard.frame.minY + 2)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 10), .completed,
                       "The active search and dismiss control must be reachable above the keyboard.")
        capture("Native plugin search focused")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        XCTAssertTrue(launcher.waitForExistence(timeout: 8))
        XCTAssertEqual(launcher.value as? String, text, "Closing search retains the filter.")
        XCTAssertEqual(launcher.frame.midX, dock.midX, accuracy: 12, "The control returns to its own directory.")
    }

    @MainActor
    func testNativeParitySentinelSummaryIsReachable() throws {
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000125003"
        let app = try openPluginTestWorkspace(fixture: fixture)
        let more = app.buttons["workspace-side-tab-more"].exists ? app.buttons["workspace-side-tab-more"] : app.tabBars.buttons["More"]
        more.tap()
        let plugins = app.buttons["more-module-plugins"]
        if !plugins.isHittable { app.swipeUp() }
        XCTAssertTrue(plugins.waitForExistence(timeout: 10)); plugins.tap()
        let launcher = app.descendants(matching: .any)["plugin-launch-sentinel-probe"].firstMatch
        XCTAssertTrue(launcher.waitForExistence(timeout: 12)); launcher.tap()
        let count = app.descendants(matching: .any)["sentinel-probe-count"].firstMatch
        let filter = app.buttons["Filter Probes"].firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 12), app.debugDescription)
        waitUntil("The summary and its filter have visible on-screen geometry") {
            let frame = count.frame
            return count.exists && count.label == "12" && !frame.isEmpty
                && app.windows.firstMatch.frame.contains(frame) && filter.exists
                && !filter.frame.isEmpty && app.windows.firstMatch.frame.contains(filter.frame)
        }
        capture("Sentinel summary unobscured below navigation toolbar")
        let list = app.descendants(matching: .any)["sentinel-probe-list"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        let initialCountY = count.frame.minY
        let upper = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        let lower = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        lower.press(forDuration: 0.10, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0.2)
        waitUntil("Scrolling moves the probe list while the native title stays present.") {
            (!count.exists || count.frame.minY < initialCountY - 60)
                && app.buttons["sentinel-close"].exists && app.buttons["sentinel-new-probe"].exists
        }
        capture("Sentinel scrolled directory with isolated navigation bar")
        upper.press(forDuration: 0.10, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.2)
        waitUntil("Scroll returns to the probe summary.") {
            count.exists && abs(count.frame.minY - initialCountY) < 20 && filter.exists
        }
        capture("Sentinel summary restored after scrolling")
        // The narrow iOS presentation reports nested SwiftUI Menu AX
        // elements non-hittable despite their visible on-screen frames.
        // Exercise the actual touch and require the status menu to open.
        let window = app.windows.firstMatch
        let center = CGVector(dx: filter.frame.midX - window.frame.minX,
                              dy: filter.frame.midY - window.frame.minY)
        window.coordinate(withNormalizedOffset: .zero).withOffset(center).tap()
        let refresh = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Refresh")).firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 8), "Tapping the visible filter must open the native menu.")
    }

    @MainActor
    func testNativeParityNotebookRemoteSyncPreservesDraft() async throws {
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000125002"
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad, fixture: fixture, needsLive: false)
        let menu = app.buttons["Conversation actions"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8)); menu.tap()
        app.buttons["chat-session-note"].tap()
        let edit = app.buttons["notebook-edit-note"]
        XCTAssertTrue(edit.waitForExistence(timeout: 12))
        capture("Notebook management surfaces before editing")
        let scheme = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" ? "http" : "https"
        let port = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] ?? "18443"
        let base = "\(scheme)://127.0.0.1:\(port)/test-\(try XCTUnwrap(UUID(uuidString: fixture)).uuidString)/api/"
        func remoteUpdate(_ content: String) async throws {
            var request = URLRequest(url: try XCTUnwrap(URL(string: base + "fixture-notebook-remote-update")))
            request.httpMethod = "POST"
            request.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["content":content])
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }
        func status() async throws -> [String: Any] {
            var request = URLRequest(url: try XCTUnwrap(URL(string: base + "fixture-notebook-status")))
            request.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        var connected = false
        for _ in 0..<16 {
            if try await status()["listeners"] as? Int ?? 0 > 0 { connected = true; break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertTrue(connected,"Opening the native notebook establishes an SSE listener.")
        try await remoteUpdate("# Clean remote update")
        XCTAssertTrue(app.staticTexts["Clean remote update"].waitForExistence(timeout: 10))
        edit.tap()
        let title = app.textFields["notebook-editor-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8)); title.tap(); title.typeText(" Local")
        try await remoteUpdate("# Remote revision during editing")
        let banner = app.descendants(matching: .any)["notebook-remote-change-banner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.value as? String,"Fixture Session Note Local")
        capture("Notebook reports remote update without overwriting draft")
        let save = app.buttons["notebook-editor-save"]
        XCTAssertTrue(save.isEnabled); save.tap()
        XCTAssertTrue(app.staticTexts["Fixture Session Note Local"].waitForExistence(timeout: 10))
        let persisted = try await status()["note"] as? [String:Any]
        XCTAssertEqual(persisted?["content"] as? String,"# Remote revision during editing")
        XCTAssertEqual(persisted?["title"] as? String,"Fixture Session Note Local")
    }

    @MainActor
    func testNativeParityPersistentWorkerLifecycle() throws {
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000125001"
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad, fixture: fixture, needsLive: false)
        let button = app.buttons["composer-workers"]
        XCTAssertTrue(button.waitForExistence(timeout: 10)); button.tap()
        let worker = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Persistent fixture worker")).firstMatch
        XCTAssertTrue(worker.waitForExistence(timeout: 10)); worker.tap()
        let prompt = app.descendants(matching: .any).matching(identifier: "message-fork-prompt").firstMatch
        let send = app.buttons["message-fork-send"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        prompt.tap(); prompt.typeText("Continue idle")
        XCTAssertTrue(send.waitForExistence(timeout: 8)); XCTAssertTrue(send.isEnabled); send.tap()
        waitUntil("Idle worker can continue; running worker can queue another message") { app.staticTexts["First continued fixture response"].exists }
        prompt.tap(); prompt.typeText("Queue this turn")
        // A simulator software keyboard can arrive after typeText returns
        // and cover the old send-button frame. Dismiss it deliberately,
        // then wait for a stable resting layout before testing one tap.
        let history = app.scrollViews["worker-chat-history"]
        let keyboard = app.keyboards.firstMatch
        if UIDevice.current.userInterfaceIdiom == .pad {
            let hide = keyboard.buttons["Hide keyboard"]
            if hide.waitForExistence(timeout: 6) { hide.tap() }
            else { history.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.45)).tap() }
        } else {
            history.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.45)).tap()
        }
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        var restingFrame = CGRect.null
        var stableSince = Date.now
        waitUntil("Queue button has a stable, exposed hit target") {
            let frame = send.frame
            if frame != restingFrame || keyboard.exists || !send.isEnabled || !send.isHittable {
                restingFrame = frame
                stableSince = .now
                return false
            }
            return Date.now.timeIntervalSince(stableSince) >= 0.7
        }
        send.tap()
        let cancel = app.buttons["worker-queue-cancel-1"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10)); capture("Running subagent with queued follow-up")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
        let info = app.segmentedControls["worker-workspace-tabs"].buttons["Info"]
        XCTAssertTrue(info.waitForExistence(timeout: 8)); info.tap()
        let interrupt = app.buttons["worker-interrupt"]
        XCTAssertTrue(interrupt.waitForExistence(timeout: 8)); interrupt.tap()
        XCTAssertTrue(interrupt.waitForNonExistence(timeout: 10))
        let release = app.buttons["worker-release"]
        XCTAssertTrue(release.waitForExistence(timeout: 8)); capture("Idle worker with explicit Release")
        release.tap()
        // In a wide popover the original Release button is still in
        // the AX hierarchy. Only tap the destructive confirmation action.
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Release", "worker-release")).firstMatch
        waitUntil("Release confirmation action is visible") { confirm.exists && confirm.isHittable }
        confirm.tap()
        let chat = app.segmentedControls["worker-workspace-tabs"].buttons["Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 8)); chat.tap()
        XCTAssertTrue(app.descendants(matching: .any)["worker-released"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testSentinelProbeLaunchAndNativeHistory() throws {
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000000263"
        let app = try openPluginTestWorkspace(fixture: fixture)
        let more = app.buttons["workspace-side-tab-more"].exists ? app.buttons["workspace-side-tab-more"] : app.tabBars.buttons["More"]
        more.tap()
        let plugins = app.buttons["more-module-plugins"]
        if !plugins.isHittable { app.swipeUp() }
        XCTAssertTrue(plugins.waitForExistence(timeout: 10)); plugins.tap()
        let launcher = app.descendants(matching: .any)["plugin-launch-sentinel-probe"].firstMatch
        XCTAssertTrue(launcher.waitForExistence(timeout: 12)); launcher.tap()
        let probe = app.descendants(matching: .any)["sentinel-probe-fixture-probe"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 12))
        XCTAssertFalse(app.webViews["plugin-web-view"].exists)
        capture("Sentinel Probe native directory")
        checkPluginSearch("sentinel-search", matching: "Fixture", in: app)
        XCTAssertTrue(probe.waitForExistence(timeout: 8))
        probe.tap()
        XCTAssertTrue(app.staticTexts["Synthetic probe passed"].waitForExistence(timeout: 10))
        if wide && probe.isHittable {
            XCTAssertTrue(probe.isSelected, "The selected row keeps its accessibility selection trait.")
        }
        capture("Sentinel Probe native overview")
        let range = app.segmentedControls["sentinel-history-range"].firstMatch
        if !range.isHittable { app.swipeUp() }
        XCTAssertTrue(range.waitForExistence(timeout: 10))
        let run = app.descendants(matching: .any)["sentinel-history-fixture-run"].firstMatch
        for _ in 0..<4 where !run.isHittable { app.swipeUp() }
        XCTAssertTrue(run.waitForExistence(timeout: 12)); capture("Sentinel native history")
        run.tap()
        XCTAssertTrue(app.navigationBars["Run Details"].waitForExistence(timeout: 10))
        let output = app.staticTexts["Synthetic fixture output"].firstMatch
        for _ in 0..<3 where !output.isHittable { app.swipeUp() }
        XCTAssertTrue(output.waitForExistence(timeout: 10))
        capture("Sentinel run output")
    }

    @MainActor
    func testNewAPINativeDashboardAndSections() throws {
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000132005"
        let app = try openPluginTestWorkspace(fixture: fixture, fixturePort: "18472", plaintext: true)
        let more = app.buttons["workspace-side-tab-more"].exists ? app.buttons["workspace-side-tab-more"] : app.tabBars.buttons["More"]
        more.tap()
        let plugins = app.buttons["more-module-plugins"]
        if !plugins.isHittable { app.swipeUp() }
        XCTAssertTrue(plugins.waitForExistence(timeout: 10)); plugins.tap()
        let launcher = app.descendants(matching: .any)["plugin-launch-new-api"].firstMatch
        XCTAssertTrue(launcher.waitForExistence(timeout: 12)); launcher.tap()
        XCTAssertTrue(app.buttons["new-api-unlock-open"].waitForExistence(timeout: 10))
        app.buttons["new-api-unlock-open"].tap()
        let password = app.secureTextFields["new-api-admin-key"].firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 8)); password.tap(); password.typeText("fixture-admin")
        let unlock = app.buttons["new-api-unlock-submit"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 5) && unlock.isEnabled)
        let go = app.keyboards.buttons["Go"].firstMatch
        if go.exists && go.isHittable { go.tap() }
        else { password.typeText("\n") }
        let overview = app.descendants(matching: .any)["new-api-overview-metrics"].firstMatch
        XCTAssertTrue(overview.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.webViews["plugin-web-view"].exists)
        capture("New API native dashboard")
        func navigate(_ key: String, title: String) {
            if !wide {
                let menu = app.buttons["new-api-section-menu"].firstMatch
                XCTAssertTrue(menu.waitForExistence(timeout: 5)); menu.tap()
            }
            let item = app.buttons["new-api-section-" + key].firstMatch
            if item.exists { item.tap() }
            else { app.buttons[title].firstMatch.tap() }
        }
        navigate("channels", title: "Channels")
        let channel = app.descendants(matching: .any)["new-api-channel-fixture-channel"].firstMatch
        XCTAssertTrue(channel.waitForExistence(timeout: 10))
        capture("New API native channels")
        channel.tap()
        XCTAssertTrue(app.staticTexts["Configured keys"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["synthetic-must-not-display"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        navigate("tokens", title: "Tokens")
        let token = app.descendants(matching: .any)["new-api-token-fixture-token"].firstMatch
        XCTAssertTrue(token.waitForExistence(timeout: 10))
        capture("New API native tokens")
        navigate("pricing", title: "Model Pricing")
        XCTAssertTrue(app.staticTexts["Fixture model"].waitForExistence(timeout: 10))
        navigate("logs", title: "Logs")
        XCTAssertTrue(app.staticTexts["Fixture log model"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.webViews["plugin-web-view"].exists)
        capture("New API native logs")
    }

    @MainActor
    func testNewAPINativeManagementMutations() throws {
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000132005"
        let app = try openPluginTestWorkspace(fixture: fixture, fixturePort: "18472", plaintext: true)
        let more = app.buttons["workspace-side-tab-more"].exists ? app.buttons["workspace-side-tab-more"] : app.tabBars.buttons["More"]
        more.tap()
        let plugins = app.buttons["more-module-plugins"]
        if !plugins.isHittable { app.swipeUp() }
        XCTAssertTrue(plugins.waitForExistence(timeout: 10)); plugins.tap()
        let launcher = app.descendants(matching: .any)["plugin-launch-new-api"].firstMatch
        XCTAssertTrue(launcher.waitForExistence(timeout: 12)); launcher.tap()
        XCTAssertTrue(app.buttons["new-api-unlock-open"].waitForExistence(timeout: 10))
        app.buttons["new-api-unlock-open"].tap()
        let password = app.secureTextFields["new-api-admin-key"].firstMatch
        XCTAssertTrue(password.waitForExistence(timeout: 8)); password.tap(); password.typeText("fixture-admin")
        let unlock = app.buttons["new-api-unlock-submit"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 5) && unlock.isEnabled)
        let go = app.keyboards.buttons["Go"].firstMatch
        if go.exists && go.isHittable { go.tap() }
        else { password.typeText("\n") }
        XCTAssertTrue(app.descendants(matching: .any)["new-api-overview-metrics"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)

        func navigate(_ key: String, _ title: String) {
            if !wide {
                let menu = app.buttons["new-api-section-menu"].firstMatch
                XCTAssertTrue(menu.waitForExistence(timeout: 5)); menu.tap()
            }
            let item = app.buttons["new-api-section-" + key].firstMatch
            if item.exists { item.tap() } else { app.buttons[title].firstMatch.tap() }
        }
        func submit() {
            let done = app.buttons["Done"].firstMatch
            if done.exists && done.isHittable { done.tap() }
            let review = app.buttons["new-api-management-review"].firstMatch
            XCTAssertTrue(review.waitForExistence(timeout: 8)); review.tap()
            let confirm = app.buttons["new-api-management-confirm"].firstMatch
            if confirm.waitForExistence(timeout: 3) { confirm.tap() }
            else { app.buttons["Confirm"].firstMatch.tap() }
        }
        func checkStatus(_ fragment:String) {
            let result = app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@",fragment)).firstMatch
            XCTAssertTrue(result.waitForExistence(timeout: 12),app.debugDescription)
            XCTAssertFalse(app.webViews["plugin-web-view"].exists)
        }
        navigate("channels","Channels")
        let channel = app.descendants(matching: .any)["new-api-channel-fixture-channel"].firstMatch
        XCTAssertTrue(channel.waitForExistence(timeout: 10)); channel.tap()
        let edit = app.buttons["new-api-channel-edit"].firstMatch
        for _ in 0..<4 where !edit.isHittable { app.swipeUp() }
        XCTAssertTrue(edit.waitForExistence(timeout: 10)); edit.tap()
        let name = app.textFields["new-api-field-name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["synthetic-must-not-display"].exists)
        name.tap(); name.typeText("-updated")
        capture("New API native channel editor")
        submit()
        checkStatus("Channel changes verified")
        app.navigationBars.buttons["Close"].firstMatch.tap()
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 8)); back.tap()

        navigate("tokens","Tokens")
        let add = app.buttons["new-api-token-add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10)); add.tap()
        let newName = app.textFields["new-api-field-name"].firstMatch
        XCTAssertTrue(newName.waitForExistence(timeout: 8)); newName.tap(); newName.typeText("Fixture issued")
        submit()
        checkStatus("Token changes verified")
        let reveal = app.buttons["new-api-reveal-key"].firstMatch
        XCTAssertTrue(reveal.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["fixture-one-time-new-key"].exists)
        reveal.tap()
        XCTAssertTrue(app.staticTexts["fixture-one-time-new-key"].waitForExistence(timeout: 8))
        capture("New API verified one-time token")
        app.buttons["new-api-dismiss-key"].tap()
        XCTAssertTrue(app.staticTexts["Fixture issued"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["fixture-one-time-new-key"].exists)
        XCTAssertFalse(app.staticTexts["synthetic-must-not-display"].exists)

        // Simulate a committed mutation with a mismatched receipt. It must not
        // display unverified credentials or leave a repeat-submit control.
        XCTAssertTrue(add.waitForExistence(timeout: 8)); add.tap()
        let uncertainName = app.textFields["new-api-field-name"].firstMatch
        XCTAssertTrue(uncertainName.waitForExistence(timeout: 8)); uncertainName.tap(); uncertainName.typeText("Fixture uncertain")
        submit()
        checkStatus("Outcome not confirmed")
        XCTAssertFalse(app.buttons["new-api-reveal-key"].exists)
        XCTAssertFalse(app.buttons["new-api-management-review"].exists)
        app.navigationBars.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Fixture uncertain"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testSentinelNotificationOpensNativePlugin() throws {
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000000262"
        let app = try openChat(landscape: wide, fixture: fixture)
        let more = app.buttons["workspace-side-tab-more"].exists ? app.buttons["workspace-side-tab-more"] : app.tabBars.buttons["More"]
        more.tap()
        let notifications = app.buttons["more-module-notifications"]
        if !notifications.isHittable { app.swipeUp() }
        XCTAssertTrue(notifications.waitForExistence(timeout: 10)); notifications.tap()
        let row = app.buttons["notification-44"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8)); row.tap()
        let open = app.buttons["notification-open-entity"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5)); open.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sentinel-probe-fixture-probe"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertFalse(app.webViews["plugin-web-view"].exists)
        XCTAssertFalse(app.webViews["workspace-browser-webview"].exists)
        // Create a disabled synthetic probe; the test server stores it but never executes a script.
        let create = app.buttons["sentinel-new-probe"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 8)); create.tap()
        let name = app.textFields["sentinel-editor-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 8)); name.tap(); name.typeText("Native fixture new probe")
        XCTAssertEqual(app.switches["sentinel-editor-enabled"].value as? String, "0")
        capture("Sentinel Probe native editor")
        app.buttons["sentinel-editor-save"].tap()
        XCTAssertTrue(app.navigationBars["Native fixture new probe"].waitForExistence(timeout: 14))
        capture("Sentinel created disabled probe")
    }

    @MainActor
    func testNotebookGlobalLibraryShowsFolderAndEntry() throws {
        let app = try openPluginTestWorkspace()
        let moreSide = app.buttons["workspace-side-tab-more"]
        let moreNative = app.tabBars.buttons["More"]
        let more = moreSide.exists ? moreSide : moreNative
        XCTAssertTrue(more.waitForExistence(timeout: 8))
        more.tap()
        let notebook = app.buttons["more-module-notebook"]
        if !notebook.isHittable { app.swipeUp() }
        XCTAssertTrue(notebook.waitForExistence(timeout: 8))
        notebook.tap()
        let folder = app.buttons["notebook-folder-work"].firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 12), app.debugDescription)
        folder.tap()
        let entry = app.descendants(matching: .any)["notebook-note-sample"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        checkPluginSearch("notebook-search", matching: "Fixture", in: app)
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()
        XCTAssertTrue(app.staticTexts["Fixture Session Note"].waitForExistence(timeout: 12))
        if UIDevice.current.userInterfaceIdiom == .pad && entry.isHittable {
            XCTAssertTrue(entry.isSelected, "The active note remains selected in the directory.")
        }
        capture("Notebook — folders, notes, and detail")
    }

    @MainActor
    func testNotebookInlineFormatMenusStayHittable() throws {
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000125002"
        let app = try openPluginTestWorkspace(fixture: fixture, fixturePort: "18473", plaintext: true)
        let moreSide = app.buttons["workspace-side-tab-more"]
        let more = moreSide.exists ? moreSide : app.tabBars.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 8)); more.tap()
        let notebook = app.buttons["more-module-notebook"]
        if !notebook.isHittable { app.swipeUp() }
        XCTAssertTrue(notebook.waitForExistence(timeout: 8)); notebook.tap()
        let folder = app.buttons["notebook-folder-work"].firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 12)); folder.tap()
        let entry = app.descendants(matching: .any)["notebook-note-sample"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 12)); entry.tap()
        let edit = app.buttons["notebook-edit-note"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 12)); edit.tap()
        let source = app.textViews["notebook-editor-content"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        let heading = app.descendants(matching: .any)["notebook-format-heading"].firstMatch
        let bold = app.buttons["notebook-format-bold"].firstMatch
        XCTAssertTrue(heading.isHittable && bold.isHittable)
        XCTAssertLessThan(heading.frame.maxX, bold.frame.minX + 1)
        capture("Notebook inline format buttons")
        heading.tap()
        let item = app.buttons["Heading 2"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5)); item.tap()
        XCTAssertTrue(source.exists)
        XCTAssertTrue(bold.isHittable); bold.tap()
        XCTAssertTrue(source.exists)
        let save = app.buttons["notebook-editor-save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5)); XCTAssertTrue(save.isEnabled)
        capture("Notebook format menu interaction")
    }

    @MainActor
    func testNotebookMarkdownFormattingAndPreview() throws {
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        let app = try openChat(landscape: wide)
        let menu = app.buttons["Conversation actions"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        app.buttons["chat-session-note"].tap()
        let edit = app.buttons["notebook-edit-note"]
        XCTAssertTrue(edit.waitForExistence(timeout: 12))
        edit.tap()
        let source = app.textViews["notebook-editor-content"]
        XCTAssertTrue(source.waitForExistence(timeout: 10))
        source.tap()
        let bold = app.buttons["notebook-format-bold"]
        XCTAssertTrue(bold.waitForExistence(timeout: 8))
        bold.tap()
        let containsBold = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "**bold**"), object: source)
        XCTAssertEqual(XCTWaiter.wait(for: [containsBold], timeout: 8), .completed)
        capture("Notebook — native Markdown toolbar")
        let picker = app.segmentedControls["notebook-editor-mode"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let choice = picker.buttons[wide ? "Split" : "Preview"]
        XCTAssertTrue(choice.exists)
        choice.tap()
        let preview = app.scrollViews["notebook-editor-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        if wide { XCTAssertTrue(source.exists, "iPad keeps editable Markdown beside live preview") }
        capture(wide ? "Notebook — iPad split Markdown preview" : "Notebook — rendered Markdown preview")
        let save = app.buttons["notebook-editor-save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.buttons["notebook-edit-note"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testSessionNotebookReadsAndSavesSameServerNote() throws {
        let app = try openChat()
        let menu = app.buttons["Conversation actions"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        let entry = app.buttons["chat-session-note"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        let edit = app.buttons["notebook-edit-note"]
        XCTAssertTrue(edit.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Fixture Session Note"].exists)
        capture("Session Note — native detail")
        edit.tap()
        let title = app.textFields["notebook-editor-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.tap()
        title.typeText(" Revised")
        let save = app.buttons["notebook-editor-save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["Fixture Session Note Revised"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["notebook-edit-note"].exists)
        capture("Session Note — revision saved")
    }

    @MainActor
    func testNotebookImmediateSaveAndCopyLink() async throws {
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000125002"
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture, needsLive: false, fixturePort: 18572)
        let moreSide = app.buttons["workspace-side-tab-more"]
        let more = moreSide.exists ? moreSide : app.tabBars.buttons["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 10)); more.tap()
        let notebook = app.buttons["more-module-notebook"]
        if !notebook.isHittable { app.swipeUp() }
        XCTAssertTrue(notebook.waitForExistence(timeout: 10)); notebook.tap()
        let folder = app.buttons["notebook-folder-work"].firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 12)); folder.tap()
        let entry = app.descendants(matching: .any)["notebook-note-sample"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 15))
        if !app.staticTexts["Fixture Session Note"].exists || !app.buttons["notebook-edit-note"].exists { entry.tap() }
        let edit = app.buttons["notebook-edit-note"]
        XCTAssertTrue(edit.waitForExistence(timeout: 12))
        let base = "http://127.0.0.1:18572/test-\(try XCTUnwrap(UUID(uuidString: fixture)).uuidString)"
        func noteStatus() async throws -> [String: Any] {
            var request = URLRequest(url: try XCTUnwrap(URL(string: base + "/api/fixture-notebook-status")))
            request.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String:Any])
            return try XCTUnwrap(body["note"] as? [String:Any])
        }
        let initial = try await noteStatus()
        edit.tap()
        let save = app.buttons["notebook-editor-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertTrue(save.isEnabled, "Existing unchanged notes have a usable Save action.")
        save.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        let afterNoop = try await noteStatus()
        XCTAssertEqual(initial["rev"] as? Int, afterNoop["rev"] as? Int, "Unchanged Save never writes a new revision.")

        edit.tap()
        let title = app.textFields["notebook-editor-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertTrue(save.isEnabled)
        title.tap(); title.typeText(" Immediate")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["Fixture Session Note Immediate"].waitForExistence(timeout: 12))
        let after = try await noteStatus()
        XCTAssertEqual(after["title"] as? String, "Fixture Session Note Immediate")
        XCTAssertEqual(after["rev"] as? Int, (initial["rev"] as? Int ?? 0) + 1)

        let actions = app.buttons["Note actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 5)); actions.tap()
        let copy = app.buttons["notebook-copy-link"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5)); copy.tap()
        // Verify the exact actual simulator pasteboard from the host (not
        // another iOS app, which is not authorized to read that pasteboard).
        print("NOTEBOOK_COPY_EXPECTED=\(base)/plugins/notebook/n/sample")
    }

    @MainActor
    func testConversationActionsDoNotDuplicateSessionTools() throws {
        let app = try openChat()
        let workers = app.buttons["composer-workers"]
        let pinned = app.buttons["composer-pins"]
        XCTAssertTrue(workers.waitForExistence(timeout: 10))
        XCTAssertTrue(pinned.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["composer-tools"].exists)
        let settings = app.buttons["composer-settings"]
        let fork = app.buttons["composer-fork"]
        XCTAssertTrue(settings.exists && fork.exists)
        XCTAssertEqual(settings.frame.midY, fork.frame.midY, accuracy: 2)
        XCTAssertLessThan(settings.frame.midX, fork.frame.midX)
        let menu = app.buttons["Conversation actions"]
        XCTAssertEqual(app.buttons.matching(identifier: "Conversation actions").count, 1)
        menu.tap()
        let copy = app.buttons["Copy session title"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        for title in ["Memory", "Timeline", "Report", "Session settings", "Fork conversation", "Session activity", "Pinned messages"] {
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'composer-')", title)).firstMatch.exists)
        }
        copy.tap()
        app.buttons["fixed-chat-title"].tap()
        XCTAssertTrue(app.buttons["Memory"].waitForExistence(timeout: 5))
        backFromSessionDetails(in: app)
        XCTAssertTrue(app.buttons["Memory"].waitForNonExistence(timeout: 5))
        capture("Duo — glass input with settings and fork")
        fork.tap()
        let createFork = app.buttons["Create fork"]
        XCTAssertTrue(createFork.waitForExistence(timeout: 8), "The button opens a confirmation without creating a fork.")
    }

    @MainActor
    func testPinnedMessageLookupUsesOneCompactStatusRow() throws {
        let app = try openChat(fixture: "00000000-0000-4000-8000-000000000002")
        openPinnedMessages(in: app)
        let pin = app.buttons["reveal-pin-archived-checkpoint"]
        XCTAssertTrue(pin.waitForExistence(timeout: 8))
        pin.tap()
        let status = app.staticTexts["chat-reveal-status"]
        let cancel = app.buttons["chat-reveal-cancel"]
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        XCTAssertTrue(cancel.exists)
        XCTAssertEqual(status.frame.midY, cancel.frame.midY, accuracy: 3)
        XCTAssertLessThan(status.frame.maxX, cancel.frame.minX)
        let editor = app.textViews["chat-composer"]
        XCTAssertLessThan(cancel.frame.midY, editor.frame.minY)
        capture("Duo — finding a pinned message")
        cancel.tap()
        XCTAssertTrue(status.waitForNonExistence(timeout: 4))
        XCTAssertTrue(editor.isHittable)
    }

    @MainActor
    func testSendingCancelsOutstandingArchiveLookup() throws {
        let app = try openChat(fixture: "00000000-0000-4000-8000-000000000002")
        openPinnedMessages(in: app)
        let pin = app.buttons["reveal-pin-archived-checkpoint"]
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        pin.tap()
        let status = app.staticTexts["chat-reveal-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        let editor = app.textViews["chat-composer"]
        let message = "interrupt lookup " + UUID().uuidString.prefix(6)
        editor.tap()
        editor.typeText(message)
        app.buttons["chat-send"].tap()
        XCTAssertTrue(status.waitForNonExistence(timeout: 2))
        let reply = chatRows(app, containing: "Received " + message).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        XCTAssertTrue(reply.isHittable)
        XCTAssertFalse(chatRows(app, containing: "Archived checkpoint").firstMatch.exists)
    }

    @MainActor
    func testWorkerAndWatcherBadgesMatchWeb() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000095", needsLive: false)
        let workers = app.buttons["composer-workers"]
        let watchers = app.buttons["composer-watchers"]
        waitUntil("The Workers badge combines three categories.") { workers.exists && badgeCount(of: workers) == 3 }
        waitUntil("The Watchers badge counts the timer and two current trackers.") { watchers.exists && badgeCount(of: watchers) == 3 }
        capture("Workers and Watchers counts")
        watchers.tap()
        XCTAssertTrue(app.staticTexts["Check sample notes"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Track external notes"].exists)
        XCTAssertTrue(app.staticTexts["Await completion notification"].exists)
        XCTAssertFalse(app.staticTexts["Stale tracker"].exists)
        XCTAssertFalse(app.staticTexts["Inactive tracker"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(workers.waitForExistence(timeout: 8))
        workers.tap()
        func activityRow(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        }
        let activeWorker = activityRow("Running sample worker")
        let priorWorker = activityRow("Review draft")
        XCTAssertTrue(activeWorker.waitForExistence(timeout: 8))
        XCTAssertTrue(priorWorker.exists)
        XCTAssertLessThan(activeWorker.frame.minY, priorWorker.frame.minY)
        let activeNative = activityRow("Check note links")
        let priorNative = activityRow("Finished link check")
        if !priorNative.isHittable { app.swipeUp() }
        XCTAssertTrue(activeNative.waitForExistence(timeout: 8))
        XCTAssertTrue(priorNative.exists)
        XCTAssertLessThan(activeNative.frame.minY, priorNative.frame.minY)
    }

    @MainActor
    func testInspectSessionActivity() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000096", needsLive: false)
        let workers = app.buttons["composer-workers"]
        waitUntil("Older servers can derive Native and Background counts from the activity endpoints.") {
            workers.exists && badgeCount(of: workers) == 2
        }
        workers.tap()
        func openRow(_ title: String) {
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            if !row.isHittable { app.swipeUp() }
            row.tap()
        }
        func backToActivity() {
            let workerBack = app.buttons["worker-back-to-activity"]
            if workerBack.exists && workerBack.isHittable {
                workerBack.tap()
                return
            }
            let navBack = app.navigationBars.buttons["Session activity"].firstMatch
            let railBacks = app.buttons.matching(identifier: "BackButton")
            let back = navBack.exists && navBack.isHittable ? navBack
                : (railBacks.allElementsBoundByIndex.last(where: { $0.isHittable }) ?? railBacks.firstMatch)
            XCTAssertTrue(back.waitForExistence(timeout: 8))
            back.tap()
        }
        openRow("Review draft")
        let tabs = app.segmentedControls["worker-workspace-tabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Subagent"].exists)
        XCTAssertTrue(app.staticTexts["Two notes reviewed"].waitForExistence(timeout: 8))
        let prompt = app.descendants(matching: .any)["message-fork-prompt"].firstMatch
        let send = app.buttons["message-fork-send"]
        XCTAssertTrue(prompt.exists)
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled)
        XCTAssertEqual(app.buttons.matching(identifier: "message-fork-send").count, 1)
        XCTAssertGreaterThanOrEqual(app.windows.firstMatch.frame.maxY - send.frame.maxY, 12)
        XCTAssertEqual(send.frame.width, 44, accuracy: 1)
        capture("Subagent composer with matching surface")
        XCTAssertTrue(app.scrollViews["worker-chat-history"].exists)
        prompt.tap()
        prompt.typeText("Unsent worker draft")
        tabs.buttons["Model"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["worker-current-model"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertFalse(send.exists)
        tabs.buttons["Info"].tap()
        XCTAssertTrue(app.staticTexts["Worker"].waitForExistence(timeout: 8))
        tabs.buttons["Chat"].tap()
        XCTAssertTrue(app.staticTexts["Two notes reviewed"].waitForExistence(timeout: 8))
        waitForValue("Unsent worker draft", in: prompt)
        XCTAssertTrue(send.isEnabled)
        backToActivity()
        openRow("Index sample notes")
        let log = app.staticTexts["Indexed two notes"]
        if !log.isHittable { app.swipeUp() }
        XCTAssertTrue(log.waitForExistence(timeout: 8))
        backToActivity()
        openRow("Check note links")
        let title = app.staticTexts["native-task-detail-title"].firstMatch
        let status = app.descendants(matching: .any)["native-task-detail-status"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertTrue(status.exists)
        XCTAssertGreaterThanOrEqual(status.frame.minY - title.frame.maxY, 12)
        XCTAssertTrue(app.staticTexts["Both links resolved."].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Showing partial output"].exists)
    }

    @MainActor
    func testComposerCompletesSkillBeforeExplicitSend() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad)
        try completeSkill(in: app, withTab: false)
    }

    @MainActor
    func testLandscapeSkillCompletionWithTab() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad keyboard acceptance") }
        let app = try openChat(landscape: true)
        try completeSkill(in: app, withTab: true)
    }

    @MainActor
    func testLandscapeHardwareReturnSendsAndControlReturnInsertsNewline() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad &&
                          ProcessInfo.processInfo.environment["TM_UI_REQUIRE_HOST_KEYBOARD"] == "1",
                          "Requires an iPad Simulator with host hardware keyboard capture enabled.")
        let app = try openChat(landscape: true)
        let editor = app.textViews["chat-composer"]
        let input = XCUIKeyboardKey.return.rawValue
        editor.tap()
        editor.typeText("Keyboard first")
        editor.typeKey(input, modifierFlags: [.control])
        editor.typeText("second")
        waitForValue("Keyboard first\nsecond", in: editor)
        let receipt = chatRows(app, containing: "Received Keyboard first").firstMatch
        XCTAssertFalse(receipt.exists, "Ctrl+Return must not send.")
        editor.typeKey(input, modifierFlags: [])
        XCTAssertTrue(receipt.waitForExistence(timeout: 15), "Return must use the normal send path.")
    }

    @MainActor
    func testLandscapeHardwareReturnSendsPlainDraft() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad &&
                          ProcessInfo.processInfo.environment["TM_UI_REQUIRE_HOST_KEYBOARD"] == "1",
                          "Requires an iPad Simulator with host hardware keyboard capture enabled.")
        let app = try openChat(landscape: true)
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("Keyboard receipt")
        waitForValue("Keyboard receipt", in: editor)
        editor.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        XCTAssertTrue(chatRows(app, containing: "Received Keyboard receipt").firstMatch.waitForExistence(timeout: 15))
    }

    @MainActor
    func testLandscapeHardwareReturnCompletesSkillBeforeSending() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad &&
                          ProcessInfo.processInfo.environment["TM_UI_REQUIRE_HOST_KEYBOARD"] == "1",
                          "Requires an iPad Simulator with host hardware keyboard capture enabled.")
        let app = try openChat(landscape: true)
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("/rev")
        XCTAssertTrue(app.buttons["completion-/review-notes"].waitForExistence(timeout: 10))
        editor.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        waitForValue("/review-notes ", in: editor)
        XCTAssertFalse(chatRows(app, containing: "Received /review-notes").firstMatch.exists)
    }

    @MainActor private func completeSkill(in app: XCUIApplication, withTab: Bool) throws {
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("/rev")
        let result = app.buttons["completion-/review-notes"]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        capture(withTab ? "Keyboard skill suggestions" : "Touch skill suggestions")
        if withTab {
            editor.typeKey(XCUIKeyboardKey.tab.rawValue, modifierFlags: [])
        } else {
            result.tap()
        }
        waitForValue("/review-notes ", in: editor)
        editor.typeText("sample notes")
        waitForValue("/review-notes sample notes", in: editor)
        let reply = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "chat-turn-", "Received /review-notes sample notes")
        ).firstMatch
        XCTAssertFalse(reply.exists)
        app.buttons["chat-send"].tap()
        XCTAssertTrue(reply.waitForExistence(timeout: 15))
        capture("Chat bubbles and composer")
    }

    @MainActor
    func testLandscapeChatSwitchRestoresDraftAndReadingPosition() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad sidebar acceptance") }
        let app = try openChat("reading", landscape: true)
        let listA = app.buttons["chat-session-reading"]
        let listB = app.buttons["chat-session-garden"]
        let editor = app.textViews["chat-composer"]
        let history = app.scrollViews["chat-history"]
        let marker = app.descendants(matching: .any).matching(identifier: "chat-turn-read-20").firstMatch
        let sessionList = app.descendants(matching: .any)["chat-session-list"].firstMatch
        // The synthetic roster has grown; bring the adjacent Reading and
        // Garden rows into view before asserting actual switch interaction.
        for _ in 0..<6 {
            if listA.isHittable && listB.isHittable { break }
            sessionList.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(listA.isHittable && listB.isHittable)
        editor.tap()
        editor.typeText("Continue field notes")
        waitForValue("Continue field notes", in: editor)
        // The immersive ScrollView's frame extends behind the keyboard.
        // Dismiss the software keyboard before dragging that full viewport.
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            let hide = keyboard.buttons["Hide keyboard"].firstMatch
            if hide.isHittable { hide.tap() }
            else { history.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.20)).tap() }
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        }
        waitForValue("Continue field notes", in: editor)
        let lower = history.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.76))
        let upper = history.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.36))
        func markerVisible() -> Bool {
            guard marker.exists else { return false }
            let frame = marker.frame
            // Text rows can be present in the accessibility tree during lazy
            // layout without a tap target. Read their visible geometry instead.
            return !frame.isEmpty && history.frame.insetBy(dx: 0, dy: 20).contains(frame)
        }
        for _ in 0..<25 {
            if markerVisible() { break }
            upper.press(forDuration: 0.1, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(markerVisible(), "Middle-of-history reference turn must be visible before switching.")
        let offset = marker.frame.midY - history.frame.minY
        capture("iPad field notes before switching")
        listB.tap()
        let garden = app.descendants(matching: .any).matching(identifier: "chat-turn-garden-intro").firstMatch
        XCTAssertTrue(garden.waitForExistence(timeout: 12))
        XCTAssertFalse(marker.exists)
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String ?? "", "")
        editor.tap()
        editor.typeText("Water seedlings")
        waitForValue("Water seedlings", in: editor)
        capture("iPad garden conversation with separate draft")
        // XCTest can call rows behind the iPad keyboard hittable.
        // Use the visible sidebar search to bring the row above it.
        let searchID = "chat-session-bottom-search"
        let search = app.searchFields[searchID].firstMatch
        let dock = app.buttons[searchID].firstMatch
        func openDirectorySearch() {
            // The visible sidebar capsule is a native launch button, not an
            // editable search field until it is promoted above the keyboard.
            if !search.exists {
                waitUntil("Sidebar search launcher is reachable above the keyboard.") { dock.exists && dock.isHittable }
                dock.tap()
                XCTAssertTrue(search.waitForExistence(timeout: 8))
            }
            waitUntil("Promoted search is ready.") { search.isHittable }
            search.tap()
        }
        openDirectorySearch()
        search.typeText("Reading")
        XCTAssertTrue(listA.waitForExistence(timeout: 8) && listA.isHittable)
        listA.tap()
        waitUntil("Must switch to Reading before checking its draft.") {
            app.buttons["fixed-chat-title"].label == "Reading"
        }
        waitForValue("Continue field notes", in: editor)
        waitUntil("Return to within one bubble of the earlier reading position.") {
            markerVisible() && abs(marker.frame.midY - history.frame.minY - offset) <= max(70, marker.frame.height)
        }
        XCTAssertFalse(garden.exists)
        capture("iPad restored field notes")
        openDirectorySearch()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Reading".count) + "Garden")
        XCTAssertTrue(listB.waitForExistence(timeout: 8) && listB.isHittable)
        listB.tap()
        XCTAssertTrue(garden.waitForExistence(timeout: 12))
        waitForValue("Water seedlings", in: editor)
    }

    @MainActor private func tapSettledSend(_ app: XCUIApplication, composer: XCUIElement, message: String) {
        let send = app.buttons["chat-send"]
        let keyboard = app.keyboards.firstMatch
        var lastFrame: CGRect?
        var stableSince: Date?
        // The iPad keyboard can still finish reflowing after typing. Click
        // the actual user-visible button only after it is stable and clear
        // of the software keyboard, never substitute an alternate send.
        waitUntil("Send is enabled and stably positioned above the keyboard") {
            guard send.exists, send.isHittable, send.isEnabled,
                  (composer.value as? String)?.contains(message) == true else {
                stableSince = nil; lastFrame = nil; return false
            }
            let frame = send.frame
            guard !keyboard.exists || frame.maxY <= keyboard.frame.minY + 2 else {
                stableSince = nil; lastFrame = nil; return false
            }
            if let previous = lastFrame,
               abs(previous.minY - frame.minY) < 1, abs(previous.minX - frame.minX) < 1,
               abs(previous.width - frame.width) < 1, abs(previous.height - frame.height) < 1 {
                return stableSince.map { Date().timeIntervalSince($0) >= 0.6 } ?? false
            }
            lastFrame = frame; stableSince = Date()
            return false
        }
        send.tap()
    }

    @MainActor private func waitUntil(_ message: String, file: StaticString = #filePath,
                                      line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date.now.addingTimeInterval(12)
        repeat {
            if condition() { return }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.15))
        } while Date.now < deadline
        XCTFail(message, file: file, line: line)
    }

    private func badgeCount(of button: XCUIElement) -> Int? {
        // The system toolbars speak "1 item" while the custom inline chip
        // exposes "1". Assert counts without assuming that localized suffix.
        (button.value as? String)?.split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) }
    }

    @MainActor private func capture(_ name: String) {
        let frame = XCTAttachment(screenshot: XCUIScreen.main.screenshot(), quality: .original)
        frame.name = name
        frame.lifetime = .keepAlways
        add(frame)
    }

    @MainActor
    func testStopReplyKeepsDraft() throws {
        let app = try openChat("working")
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("Unsent note")
        let stop = app.buttons["Stop reply"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        stop.tap()
        XCTAssertTrue(app.buttons["chat-send"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["chat-send"].isEnabled)
        XCTAssertEqual(editor.value as? String, "Unsent note")
    }

    @MainActor
    func testSelectedTaskLogsSurviveRotation() {
        let app = openDemo()
        defer { XCUIDevice.shared.orientation = .portrait }

        app.staticTexts["Build weekly report"].firstMatch.tap()
        let progress = app.progressIndicators.firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let log = app.staticTexts["Generating the summary."]
        if !log.isHittable { app.swipeUp() }
        XCTAssertTrue(log.waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(log.waitForExistence(timeout: 5))
    }

    @MainActor
    func testCreateAndCompleteTodo() {
        createAndCompleteTodo(rotates: true)
    }

    @MainActor
    func testTodoPrimaryToolbarCreatesAndConfirmsCompletion() {
        createAndCompleteTodo(rotates: false)
    }

    @MainActor
    private func createAndCompleteTodo(rotates: Bool) {
        let app = openDemo()
        defer { XCUIDevice.shared.orientation = .portrait }
        app.buttons["Todos"].firstMatch.tap()
        app.buttons["New Todo"].tap()
        let title = app.textFields["Title"]
        title.tap()
        title.typeText("Review demo task")
        if rotates { XCUIDevice.shared.orientation = .landscapeLeft }
        XCTAssertEqual(title.value as? String, "Review demo task")
        app.buttons["Create"].tap()
        XCTAssertTrue(app.navigationBars["Todo Details"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Review demo task"].firstMatch.exists)
        let done = app.buttons["Mark Done"].firstMatch
        if !done.isHittable { app.swipeUp() }
        done.tap()
        let confirmation = app.sheets.buttons["Mark Done"].firstMatch
        if confirmation.exists {
            confirmation.tap()
        } else {
            app.buttons.matching(identifier: "Mark Done").allElementsBoundByIndex.last?.tap()
        }
        XCTAssertTrue(app.staticTexts["Done"].firstMatch.waitForExistence(timeout: 5))
    }

    // MARK: - 1.0.2 latency acceptance (synthetic fixtures in chat_host.py)

    @MainActor
    private func chatRows(_ app: XCUIApplication, containing text: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "chat-turn-", text))
    }

    /// 发出立即显示自己的气泡；正式消息到来只保留一条 (latency-echo).
    @MainActor
    func testSendShowsImmediateEchoAndKeepsExactlyOneRow() throws {
        let app = try openChat("latency-echo")
        let composer = app.textViews["chat-composer"]
        composer.tap()
        let message = "latency " + UUID().uuidString.prefix(8)
        composer.typeText(message)
        app.buttons["chat-send"].tap()

        let userRows = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
                        "chat-turn-", "You", message))

        // The optimistic bubble is already on screen before the server echo (~1s).
        XCTAssertTrue(userRows.firstMatch.waitForExistence(timeout: 2),
                      "The user's own bubble must appear immediately.")
        XCTAssertEqual(userRows.count, 1, "Exactly one local row right after send.")
        capture("Optimistic echo before the canonical turn")

        // The delayed canonical echo replaces the local row in place, not on top of it.
        waitUntil("The canonical echo must replace the local row without stacking.") {
            userRows.count == 1 && !userRows.firstMatch.label.contains("Sending")
        }

        // The reply streams and lands in the same conversation — no re-enter.
        let reply = chatRows(app, containing: "Received " + message).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15), "The reply must arrive in-session.")
        XCTAssertEqual(userRows.count, 1, "Exactly one user row after the formal message lands.")
        XCTAssertEqual(chatRows(app, containing: "Received " + message).count, 1,
                       "Exactly one assistant row after the formal message lands.")
        capture("Single row per turn after the formal message")
    }

    @MainActor
    func testAcknowledgedUserEchoPrecedesReplyWhenSSEOmitsUser() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000116"
        let app = try openChat(fixture: fixture)
        let composer = app.textViews["chat-composer"]
        let first = "fixture history-only echo"
        composer.tap()
        composer.typeText(first)
        let send = app.buttons["chat-send"]
        let firstRows = chatRows(app, containing: first).matching(NSPredicate(format: "label BEGINSWITH %@", "You,"))
        waitUntil("First send is ready above the keyboard.") {
            composer.value as? String == first && send.isEnabled && send.isHittable
                && (!app.keyboards.firstMatch.exists || send.frame.maxY <= app.keyboards.firstMatch.frame.minY)
        }
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // Simulator keyboard layout can consume a tap. Retry only if the
        // untouched draft and absent optimistic row prove it never sent.
        if !firstRows.firstMatch.waitForExistence(timeout: 3), composer.value as? String == first,
           send.isEnabled, send.isHittable {
            send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let firstReply = chatRows(app, containing: "First reply arrived before user echo").firstMatch
        XCTAssertTrue(firstReply.waitForExistence(timeout: 10))
        XCTAssertTrue(firstRows.firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(firstRows.count, 1)
        XCTAssertFalse(app.staticTexts["Sending"].exists, "Successful POST must not keep Showing Sending")
        XCTAssertLessThan(firstRows.firstMatch.frame.minY, firstReply.frame.minY,
                          "First user row must precede first reply even without the SSE user event")
        waitUntil("History must replace, rather than append, the acknowledged user echo.") {
            firstRows.count == 1 && !firstRows.firstMatch.identifier.contains("local-")
        }
        XCTAssertLessThan(firstRows.firstMatch.frame.minY, firstReply.frame.minY)
        composer.tap()
        composer.typeText("Next prompt")
        let secondRows = chatRows(app, containing: "Next prompt").matching(NSPredicate(format: "label BEGINSWITH %@", "You,"))
        waitUntil("Next turn is ready to send after receipt merge.") {
            composer.value as? String == "Next prompt" && send.isEnabled && send.isHittable
                && (!app.keyboards.firstMatch.exists || send.frame.maxY <= app.keyboards.firstMatch.frame.minY)
        }
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !secondRows.firstMatch.waitForExistence(timeout: 3), composer.value as? String == "Next prompt",
           send.isEnabled, send.isHittable {
            send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let secondReply = chatRows(app, containing: "Received Next prompt").firstMatch
        XCTAssertTrue(secondReply.waitForExistence(timeout: 12))
        XCTAssertLessThan(firstReply.frame.minY, secondReply.frame.minY)
        XCTAssertEqual(firstRows.count, 1)
        XCTAssertFalse(app.staticTexts["Sending"].exists)
        capture("History-only user receipt in original position")
    }

    @MainActor
    func testForegroundNotificationBannerOpensExactDetail() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000115"
        let app = try openChat(fixture: fixture)
        let banner = app.descendants(matching: .any).matching(identifier: "workspace-notification-banner").firstMatch
        XCTAssertFalse(banner.exists, "Historical notifications must establish a silent baseline")
        XCTAssertTrue(banner.waitForExistence(timeout: 22), "New notification should arrive automatically in Chats")
        let open = app.buttons["workspace-notification-open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 3))
        XCTAssertTrue(open.label.contains("New foreground notification"))
        capture("New notification in Chats")
        open.tap()
        let detail = app.descendants(matching: .any).matching(identifier: "notification-detail-body").firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertTrue(detail.label.contains("Banner fixture body"), "Banner opens its own event, not the first history row")
        XCTAssertTrue(banner.waitForNonExistence(timeout: 3))
        capture("Notification detail from banner")
    }

    @MainActor
    func testNotificationOpenUsesLinkedSessionFromBannerAndHistory() throws {
        try verifyNotificationEntityNavigation(suffix: "116")
    }

    @MainActor
    func testLoopbackNotificationUsesConfiguredServer() throws {
        try verifyNotificationEntityNavigation(suffix: "117")
    }

    @MainActor
    private func verifyNotificationEntityNavigation(suffix: String) throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000" + suffix
        let app = try openChat(fixture: fixture)
        let open = app.buttons["workspace-notification-open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 22))
        XCTAssertTrue(open.label.contains("Open"))
        open.tap()
        XCTAssertTrue(app.buttons["chat-resume"].waitForExistence(timeout: 12),
                      "Open must navigate to the linked paused session without waking it")
        XCTAssertFalse(app.descendants(matching: .any)["notification-detail-body"].exists)
        capture("Banner opens linked paused session")
        if app.buttons["workspace-side-tab-more"].exists {
            app.buttons["workspace-side-tab-more"].tap()
        } else { app.tabBars.buttons["More"].tap() }
        let notifications = app.buttons["more-module-notifications"].firstMatch
        XCTAssertTrue(notifications.waitForExistence(timeout: 8))
        if !notifications.isHittable { app.swipeUp() }
        notifications.tap()
        let row = app.buttons["notification-42"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let entity = app.buttons["notification-open-entity"].firstMatch
        XCTAssertTrue(entity.waitForExistence(timeout: 5))
        entity.tap()
        waitUntil("History Open returns to the exact linked Sample chat.") {
            app.buttons["fixed-chat-title"].firstMatch.label.contains("Sample chat") &&
            app.textViews["chat-composer"].exists
        }
        XCTAssertFalse(app.buttons["chat-resume"].exists)
        capture("History Open navigates to linked chat")
    }

    @MainActor
    func testInitialChatSkeletonRetiresWhenHistoryArrives() throws {
        let app = try openChat(fixture: "00000000-0000-4000-8000-000000000001", needsLive: false)
        let skeleton = app.descendants(matching: .any).matching(identifier: "chat-initial-progress").firstMatch
        let history = app.scrollViews["chat-history"]
        let editor = app.textViews["chat-composer"]
        XCTAssertTrue(skeleton.waitForExistence(timeout: 6))
        XCTAssertTrue(editor.exists && history.exists)
        XCTAssertGreaterThan(skeleton.frame.width, 160, "Not a small spinner: skeleton should occupy the transcript")
        XCTAssertGreaterThan(skeleton.frame.height, 90)
        XCTAssertLessThan(skeleton.frame.minY, editor.frame.minY)
        XCTAssertFalse(app.staticTexts["No messages yet"].exists)
        capture("Native chat loading skeleton")
        XCTAssertTrue(chatRows(app, containing: "Ready for a message").firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(skeleton.waitForNonExistence(timeout: 4))
        capture("Chat history replaces skeleton")
    }

    /// 原会话内看见部分回复 (latency-echo deltas → preview → retire).
    @MainActor
    func testStreamPreviewAppearsAndRetiresOnFormalReply() throws {
        let app = try openChat("latency-echo")
        let composer = app.textViews["chat-composer"]
        composer.tap()
        let message = "preview " + UUID().uuidString.prefix(8)
        composer.typeText(message)
        tapSettledSend(app, composer: composer, message: message)

        let preview = app.descendants(matching: .any).matching(identifier: "chat-stream-preview").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "A partial reply must stream into the session.")
        let replyText = "Received " + message
        waitUntil("Measure the fully streamed reply before its canonical event lands.") {
            preview.exists && (preview.label.contains(replyText) ||
                preview.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", replyText)).firstMatch.exists)
        }
        let outgoing = chatRows(app, containing: String(message))
            .matching(NSPredicate(format: "label BEGINSWITH %@", "You,")).firstMatch
        XCTAssertTrue(outgoing.exists)
        // The fixture delivers one short line with no timestamp. Do not let
        // finalization remove a metadata line and rebase the two chat rows.
        let previewBottom = composer.frame.minY - preview.frame.maxY
        let outgoingBottom = composer.frame.minY - outgoing.frame.maxY
        capture("Partial reply preview")

        let reply = chatRows(app, containing: "Received " + message).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15), "The formal reply must land.")
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8),
                      "The preview must retire so the transcript keeps one row.")
        XCTAssertEqual(composer.frame.minY - reply.frame.maxY, previewBottom, accuracy: 3)
        XCTAssertEqual(composer.frame.minY - outgoing.frame.maxY, outgoingBottom, accuracy: 3,
                       "A neighboring message must not move as the streamed reply becomes formal.")
        XCTAssertEqual(chatRows(app, containing: "Received " + message).count, 1)
        capture("Formal reply settled in place")
    }

    /// 失败重试 (latency-fail-once: 500 then success).
    @MainActor
    func testFailedSendOffersRetryUntilItLands() throws {
        let app = try openChat("latency-fail-once")
        let composer = app.textViews["chat-composer"]
        composer.tap()
        let message = "retry " + UUID().uuidString.prefix(8)
        composer.typeText(message)
        tapSettledSend(app, composer: composer, message: message)

        let notSent = app.staticTexts["Not sent"].firstMatch
        XCTAssertTrue(notSent.waitForExistence(timeout: 15), "A failed send must surface as Not sent.")
        let retry = app.buttons["chat-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        capture("Failed send with Retry")

        retry.tap()
        // A 500 can be returned after delivery, so the real UI asks before
        // issuing a second POST rather than risking a duplicate silently.
        let confirmRetry = app.alerts["Delivery not confirmed"].buttons["Send again"]
        XCTAssertTrue(confirmRetry.waitForExistence(timeout: 8),
                      "Retrying an unconfirmed send must require confirmation.")
        confirmRetry.tap()
        let reply = chatRows(app, containing: "Received " + message).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15), "Confirmed retry must deliver the message.")
        let userRows = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
                        "chat-turn-", "You", message))
        waitUntil("Retry must collapse the failed bubble into a single row.") {
            userRows.count == 1 && !userRows.firstMatch.label.contains("Not sent")
        }
        XCTAssertFalse(app.buttons["chat-retry"].exists, "Retry retires once the send lands.")
        capture("Retry landed as one row")
    }

    /// 失败重试 (latency-fail-always: Edit recovers the text).
    @MainActor
    func testFailedSendOffersEditToRecoverText() throws {
        let app = try openChat("latency-fail-always")
        let composer = app.textViews["chat-composer"]
        composer.tap()
        let message = "edit " + UUID().uuidString.prefix(8)
        composer.typeText(message)
        app.buttons["chat-send"].tap()

        let edit = app.buttons["chat-edit-failed"]
        XCTAssertTrue(edit.waitForExistence(timeout: 15), "A permanently failed send must offer Edit.")
        XCTAssertTrue(app.buttons["chat-retry"].exists)
        capture("Failed send with Retry and Edit")

        composer.tap()
        composer.typeText("new draft")
        edit.tap()
        waitForValue(message + "\n\nnew draft", in: composer)
        XCTAssertFalse(edit.exists, "Edit abandons the failed row without discarding newer text.")
    }

    /// 支持断线恢复 (latency-drop: partial delta, feed cut, catch-up).
    /// The fixture keeps the cut alive for 5 s so the reconnecting notice spans
    /// at least the 2 s and 4 s backoff steps — the wait is state-based, not a
    /// timing race.
    @MainActor
    func testDroppedStreamReconnectsAndCatchesUp() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000055"
        let app = try openChat("latency-drop", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture)
        let composer = app.textViews["chat-composer"]
        composer.tap()
        let message = "drop " + UUID().uuidString.prefix(8)
        composer.typeText(message)
        app.buttons["chat-send"].tap()

        let preview = app.descendants(matching: .any).matching(identifier: "chat-stream-preview").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "The partial delta must render as a preview.")
        let historyBefore = app.scrollViews["chat-history"].frame
        let composerBefore = composer.frame

        let streamError = app.staticTexts["chat-stream-error"]
        XCTAssertTrue(streamError.waitForExistence(timeout: 15), "A dropped feed must announce the retry.")
        waitUntil("The reconnect notice must say Reconnecting.") {
            streamError.exists && (streamError.label as NSString).contains("Reconnecting")
        }
        XCTAssertEqual(streamError.label, "Connection lost. Reconnecting…")
        let history = app.scrollViews["chat-history"]
        let reconnect = app.buttons["chat-stream-reconnect"]
        XCTAssertTrue(reconnect.exists)
        XCTAssertEqual(history.frame.maxY, historyBefore.maxY, accuracy: 2,
                       "A connection notice must not resize the transcript viewport.")
        XCTAssertEqual(composer.frame.minY, composerBefore.minY, accuracy: 2,
                       "A connection notice must not move the composer.")
        XCTAssertGreaterThan(history.frame.maxY, composer.frame.maxY,
                             "The full-height transcript must extend behind notices and composer.")
        XCTAssertLessThanOrEqual(max(streamError.frame.maxY, reconnect.frame.maxY), composer.frame.minY,
                                 "The notice must not cover the composer.")
        capture("Dropped feed with reconnect notice")

        // The full turn is already in history; the reconnecting client catches up.
        let reply = chatRows(app, containing: "Received " + message).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 30), "Catch-up must bring the reply without re-entering.")
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), "The stale preview must retire.")
        XCTAssertTrue(streamError.waitForNonExistence(timeout: 15), "The reconnect notice must clear.")
        XCTAssertEqual(chatRows(app, containing: "Received " + message).count, 1,
                       "Exactly one assistant row after catch-up.")
        capture("Recovered after reconnect")
    }
    @MainActor
    func testDuoOuterUsesSystemRightToolbar() throws {
        let app = try openChat("sample")
        let editor = app.textViews["chat-composer"]
        let mode = app.buttons["composer-mode"]
        let watcher = app.buttons["composer-watchers"]
        let artifact = app.buttons["composer-artifacts"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertTrue(watcher.waitForExistence(timeout: 10))
        XCTAssertTrue(artifact.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(watcher.frame.midX, editor.frame.maxX + 8, "Watchers must be in the system side toolbar.")
        XCTAssertGreaterThan(artifact.frame.midX, editor.frame.maxX + 8, "Artifacts must be in the system side toolbar.")
        XCTAssertEqual(watcher.frame.midX, artifact.frame.midX, accuracy: 3)
        XCTAssertLessThan(abs(watcher.frame.midY - artifact.frame.midY), 80)
        XCTAssertEqual(badgeCount(of: watcher), 1)
        XCTAssertEqual(badgeCount(of: artifact), 2)
        XCTAssertLessThan(mode.frame.midX, editor.frame.maxX, "Agent mode stays next to the editor.")
        XCTAssertEqual(app.buttons.matching(identifier: "composer-artifacts").count, 1)
        capture("Duo outer system toolbar with native badges")
        artifact.tap()
        let row = app.buttons["artifact-row-sample-art"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertFalse(app.webViews.firstMatch.exists)
    }

    @MainActor
    func testComposerContextRingUsesLiveUsageWithoutShiftingCapsules() throws {
        let app = try openChat("sample", landscape: UIDevice.current.userInterfaceIdiom == .pad)
        let mode = app.buttons["composer-mode"].firstMatch
        let workers = app.buttons["composer-workers"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 12))
        XCTAssertTrue(workers.waitForExistence(timeout: 12))
        waitUntil("The mode button announces the context reading.") {
            (mode.value as? String)?.contains("25% context used") == true
        }
        // A native GlassEffectContainer may report the entire rail as a
        // button's AX frame (observed for Workers on iPad). The pill's own
        // text reports its local hit frame. Icon-only compact pills use the
        // actual button frame when there is no visible title.
        func pillFrame(_ button: XCUIElement, title: String) -> CGRect {
            let label = button.staticTexts[title].firstMatch
            if label.exists, !label.frame.isEmpty { return label.frame }
            return button.frame
        }
        let modeFrame = pillFrame(mode, title: "Agent")
        let workersFrame = pillFrame(workers, title: "Workers")
        XCTAssertFalse(modeFrame.isEmpty)
        XCTAssertFalse(workersFrame.isEmpty)
        XCTAssertFalse(modeFrame.intersects(workersFrame),
                       "The Agent and Workers pills must have distinct bounds: \(modeFrame), \(workersFrame)")
        capture("Context progress on the native Agent pill")
        mode.tap()
        XCTAssertTrue(app.buttons["Plan"].firstMatch.waitForExistence(timeout: 8), "The mode picker remains usable.")
        let context = app.descendants(matching: .any)["composer-context-summary"].firstMatch
        XCTAssertTrue(context.waitForExistence(timeout: 5), "Context details are available directly in the mode picker.")
        capture("Context token usage and mode picker")
    }

    @MainActor
    func testChatLoadsCoreBeforeAuxiliaryAndRetriesContext404() throws {
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000000220"
        let app = try openChat("sample", landscape: UIDevice.current.userInterfaceIdiom == .pad, fixture: fixture)
        let history = chatRows(app, containing: "Ready for a message").firstMatch
        let editor = app.textViews["chat-composer"]
        let mode = app.buttons["composer-mode"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 8))
        XCTAssertTrue(editor.isHittable)
        XCTAssertTrue(mode.waitForExistence(timeout: 8))
        // The fixture returns 409 permanently if any measured decoration
        // races the first history/state. Otherwise its first ctx call is 404,
        // and the next attempt returns 25%. No manual navigation is performed.
        let recovered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "25% context used"), object: mode)
        XCTAssertEqual(XCTWaiter.wait(for: [recovered], timeout: 30), .completed,
                       "Context should recover automatically after its temporary 404, after core data.")
        XCTAssertTrue(history.exists)
        XCTAssertTrue(editor.isHittable)
        XCTAssertTrue(app.buttons["composer-artifacts"].firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor
    func testNativeComposerCapsulesAndMode() throws {
        let app = try openChat("sample", landscape: UIDevice.current.userInterfaceIdiom == .pad)
        let mode = app.buttons["composer-mode"]
        let watchers = app.buttons["composer-watchers"]
        let artifacts = app.buttons["composer-artifacts"]
        XCTAssertTrue(mode.waitForExistence(timeout: 12))
        XCTAssertTrue(watchers.waitForExistence(timeout: 12))
        XCTAssertTrue(artifacts.waitForExistence(timeout: 12))
        XCTAssertEqual(badgeCount(of: watchers), 1)
        XCTAssertEqual(badgeCount(of: artifacts), 2)
        capture("Native composer and status capsules")
        watchers.tap()
        XCTAssertTrue(app.staticTexts["Check sample notes"].waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        artifacts.tap()
        let notes = app.buttons["artifact-row-sample-art"]
        XCTAssertTrue(notes.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["artifact-row-report-art"].exists)
        XCTAssertFalse(app.webViews.firstMatch.exists, "The Artifacts list must remain native.")
        capture("Native Artifacts list")
        notes.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Preview: Sample notes"].waitForExistence(timeout: 12))
        XCTAssertGreaterThan(web.frame.width, app.windows.firstMatch.frame.width * 0.90, "Artifact uses full window width, not the list sheet.")
        XCTAssertGreaterThan(web.frame.height, app.windows.firstMatch.frame.height * 0.75, "Artifact uses the full reading height.")
        capture("Full-window Artifact reader")
        web.buttons["Open preview"].tap()
        XCTAssertTrue(web.staticTexts["Artifact preview loaded"].waitForExistence(timeout: 8))
        app.buttons["artifact-preview-done"].tap()
        XCTAssertTrue(notes.waitForExistence(timeout: 8))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        app.buttons["artifact-list-done"].tap()
        mode.tap()
        app.buttons["Plan"].tap()
        XCTAssertTrue((mode.value as? String)?.hasPrefix("Plan") == true)
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("review sample")
        app.buttons["chat-send"].tap()
        let sent = chatRows(app, containing: "review sample").matching(NSPredicate(format: "label CONTAINS %@", "You")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10))
        XCTAssertTrue(sent.label.contains("Plan") || sent.staticTexts["Plan"].exists)
        XCTAssertFalse(sent.label.contains("[mode:plan]"))
    }

    @MainActor
    func testNativeComposerShowsLivePhaseAndQueueAction() throws {
        let app = try openChat("working")
        XCTAssertTrue(app.staticTexts["Running tool… type to queue"].waitForExistence(timeout: 12))
        let stop = app.buttons["chat-stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 6))
        XCTAssertTrue(stop.isEnabled)
        let phase = app.staticTexts["composer-active-phase"]
        XCTAssertFalse(phase.exists, "The empty editor already announces its working state.")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "composer-working").firstMatch.exists)
        capture("Working with no duplicate pill")
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("follow up")
        let submit = app.buttons["chat-queue-send"]
        waitUntil("A draft while tooling should enable Add to queue.") { submit.exists && submit.isEnabled }
        XCTAssertTrue(phase.waitForExistence(timeout: 5))
        XCTAssertEqual(phase.label, "Running tool")
        XCTAssertFalse(app.staticTexts["Running tool… type to queue"].exists)
        XCTAssertLessThan(phase.frame.midX, submit.frame.midX)
        XCTAssertEqual(phase.frame.midY, submit.frame.midY, accuracy: 3)
        capture("Working state sits beside the queue action with a draft")
        submit.tap()
        let queued = app.buttons["composer-queue"]
        XCTAssertTrue(queued.waitForExistence(timeout: 10))
        XCTAssertEqual(badgeCount(of: queued), 1)
    }

    @MainActor
    func testSessionSettingsUsesCenteredLoading() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The HTTPS peer runs on the simulator host.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-4000-8000-000000000003"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        selectChatsTab(in: app)
        let all = app.buttons["chat-scope-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 20))
        all.tap()
        let sample = app.buttons["chat-session-sample"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        sample.tap()
        openControls(app)
        let progress = app.descendants(matching: .any)["session-settings-progress"].firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(progress.frame.midY, app.frame.height * 0.4)
        XCTAssertLessThan(progress.frame.midY, app.frame.height * 0.65)
        XCTAssertFalse(app.staticTexts["Loading usage"].exists)
        capture("Duo — Session settings centered loading")
        XCTAssertTrue(progress.waitForNonExistence(timeout: 16))
        XCTAssertTrue(app.buttons["session-model-picker"].waitForExistence(timeout: 6))
        let total = app.descendants(matching: .any)["session-usage-total"].firstMatch
        app.swipeUp()
        XCTAssertTrue(total.waitForExistence(timeout: 14))
        XCTAssertFalse(app.staticTexts["Loading usage"].exists)
        #endif
    }

    @MainActor private func prepareMentionEditor(_ app: XCUIApplication) {
        let editor = app.textViews["chat-composer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
        waitUntil("The keyboard and native editor are visibly docked before selecting completion.") {
            keyboard.frame.height > 100 && keyboard.frame.minY < app.windows.firstMatch.frame.maxY - 100
                && editor.frame.maxY < keyboard.frame.minY - 50
        }
    }

    @MainActor private func waitForMentionOption(_ option: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(option.waitForExistence(timeout: 10))
        // On iPad the accessibility snapshot can expose the new picker before
        // keyboard safe-area layout finishes. Test a real, visible touch target
        // after the transition rather than transient covered coordinates.
        let keyboard = app.keyboards.firstMatch
        waitUntil("The mention option is hittable above the keyboard.") {
            option.isEnabled && option.isHittable && option.frame.midY < keyboard.frame.minY - 50
        }
    }

    @MainActor
    func testMentionArtifactUsesVerifiedMetadata() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000381")
        prepareMentionEditor(app)
        let editor = app.textViews["chat-composer"]
        editor.typeText("Inspect @Sample")
        let option = app.buttons["completion-@[artifact:sample-art]"]
        waitForMentionOption(option, in: app)
        capture("Native artifact @ suggestions")
        option.tap()
        waitForValue("Inspect @[artifact:sample-art] ", in: editor)
        XCTAssertFalse(chatRows(app, containing: "Inspect").firstMatch.exists, "Selection does not send")
        app.buttons["chat-send"].tap()
        XCTAssertTrue(chatRows(app, containing: "Inspect").firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["chat-artifact-reference-sample-art"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(chatRows(app, containing: "@[artifact:sample-art]").firstMatch.exists)
        // A normal email address must never trigger @ or launch a worker.
        editor.tap()
        editor.typeText("mail@example.com")
        waitForValue("mail@example.com", in: editor)
        XCTAssertFalse(option.exists)
        app.buttons["chat-send"].tap()
        XCTAssertTrue(chatRows(app, containing: "Received mail@example.com").firstMatch.waitForExistence(timeout: 12))
    }

    @MainActor
    func testMentionOtherSessionCreatesExactWorker() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000382")
        prepareMentionEditor(app)
        let editor = app.textViews["chat-composer"]
        editor.typeText("Ask @Source")
        let source = "00000000-0000-4000-8000-000000009001"
        let option = app.buttons["completion-@[\(source)]"]
        let noHistory = app.buttons["completion-@[00000000-0000-4000-8000-000000009002]"]
        waitForMentionOption(option, in: app)
        XCTAssertTrue(noHistory.exists)
        XCTAssertFalse(noHistory.isEnabled)
        capture("Native conversation @ suggestions")
        option.tap()
        waitForValue("Ask @[\(source)] ", in: editor)
        XCTAssertFalse(chatRows(app, containing: "Mention worker created exactly once").firstMatch.exists)
        app.buttons["chat-send"].tap()
        XCTAssertTrue(chatRows(app, containing: "Mention worker created exactly once").firstMatch.waitForExistence(timeout: 12))
        XCTAssertFalse(chatRows(app, containing: "@[\(source)]").firstMatch.exists)
    }

    @MainActor
    func testMentionSelfForkCarriesUnsentDraft() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000383")
        prepareMentionEditor(app)
        let editor = app.textViews["chat-composer"]
        editor.typeText("Carry this draft @Sample")
        let option = app.buttons["completion-@[sample]"]
        waitForMentionOption(option, in: app)
        option.tap()
        XCTAssertTrue(chatRows(app, containing: "Inherited source context").firstMatch.waitForExistence(timeout: 15))
        waitForValue("Carry this draft", in: app.textViews["chat-composer"])
        XCTAssertFalse(chatRows(app, containing: "Received Carry this draft").firstMatch.exists, "Fork does not auto-send")
        capture("Self branch with carried native draft")
    }

    @MainActor
    func testMentionArtifactQueueRestoresEditableReference() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000385")
        prepareMentionEditor(app)
        let editor = app.textViews["chat-composer"]
        editor.typeText("Inspect @Sample")
        let option = app.buttons["completion-@[artifact:sample-art]"]
        waitForMentionOption(option, in: app)
        option.tap()
        waitForValue("Inspect @[artifact:sample-art] ", in: editor)
        let queue = app.buttons["chat-queue-send"]
        XCTAssertTrue(queue.waitForExistence(timeout: 8))
        queue.tap()
        let chip = app.buttons["composer-queue"]
        waitUntil("Exactly one referenced message is queued.") { chip.exists && badgeCount(of: chip) == 1 }
        chip.tap()
        XCTAssertTrue(app.staticTexts["Queued messages"].firstMatch.waitForExistence(timeout: 8))
        let edit = app.buttons["chat-queue-edit-last"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        edit.tap()
        waitForValue("Inspect @[artifact:sample-art]", in: app.textViews["chat-composer"])
        XCTAssertFalse(chip.exists)
        capture("Editable queued artifact token")
    }

    @MainActor
    func testMentionUnknownArtifactDoesNotSendOrEraseDraft() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000384")
        prepareMentionEditor(app)
        let editor = app.textViews["chat-composer"]
        let draft = "Inspect @[artifact:missing]"
        editor.typeText(draft)
        waitForValue(draft, in: editor)
        // This case tests reference rejection, not a moving keyboard hit
        // target. Dismiss the software keyboard with the existing transcript
        // gesture and verify the exact token still exists before actual Send.
        let row = chatRows(app, containing: "Ready for a message").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let keyboard = app.keyboards.firstMatch
        let send = app.buttons["chat-send"]
        waitUntil("The keyboard is dismissed and the actual send control is visible.") {
            !keyboard.exists && send.isHittable && send.isEnabled
        }
        waitForValue(draft, in: editor)
        send.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@",
                     "An artifact reference is no longer available")).firstMatch.waitForExistence(timeout: 10))
        waitForValue(draft, in: editor)
        XCTAssertFalse(chatRows(app, containing: "Inspect").firstMatch.exists)
    }

    @MainActor
    func testExpandedComposerKeepsNativeDraftAndCursor() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000377")
        let editor = app.textViews["chat-composer"]
        let expand = app.buttons["composer-expand"]
        let collapse = app.buttons["composer-collapse"]
        let send = app.buttons["chat-send"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertFalse(expand.exists, "An empty one-line composer has no expansion control.")
        editor.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
        let firstLine = "Expand this draft"
        editor.typeText(firstLine)
        waitForValue(firstLine + " [\(firstLine.utf16.count),0]", in: editor)
        XCTAssertLessThanOrEqual(editor.frame.height, 49)
        let unexpectedExpansion = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: expand)
        unexpectedExpansion.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [unexpectedExpansion], timeout: 1), .completed,
                       "A real one-line draft must not show an expansion control.")
        let additionalLines = "\nKeep my cursor\nThird line\nFourth line"
        let original = firstLine + additionalLines
        editor.typeText(additionalLines)
        let count = original.utf16.count
        waitForValue(original + " [\(count),0]", in: editor)
        XCTAssertTrue(expand.waitForExistence(timeout: 8))
        let compactHeight = editor.frame.height
        expand.tap()
        XCTAssertTrue(collapse.waitForExistence(timeout: 8))
        waitUntil("The same editor should fill the keyboard-adjusted pane.") {
            editor.frame.height > compactHeight + 55 && keyboard.exists
                && send.isHittable && send.frame.maxY <= keyboard.frame.minY + 2
        }
        waitForValue(original + " [\(count),0]", in: editor)
        editor.typeText("!")
        waitForValue(original + "! [\(count + 1),0]", in: editor)
        capture("Expanded native composer")
        collapse.tap()
        waitUntil("Collapse restores the original multiline composer without dismissing the keyboard.") {
            expand.exists && keyboard.exists && editor.frame.height <= compactHeight + 3
        }
        waitForValue(original + "! [\(count + 1),0]", in: editor)
        expand.tap()
        XCTAssertTrue(collapse.waitForExistence(timeout: 8))
        XCTAssertTrue(send.isEnabled)
        send.tap()
        XCTAssertTrue(chatRows(app, containing: "Expand this draft").firstMatch.waitForExistence(timeout: 12))
        waitUntil("A consumed draft returns to the compact editor.") {
            !collapse.exists && editor.frame.height <= 49
        }
    }

    @MainActor
    func testWrappedCJKComposerOffersExpansion() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000386")
        let editor = app.textViews["chat-composer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        let wrapped = String(repeating: "中文长文本", count: 20)
        let expand = app.buttons["composer-expand"]
        waitUntil("Native wrapped CJK marked text grows and offers expansion.") {
            (editor.value as? String)?.contains(wrapped + " [IME HELD]") == true
                && editor.frame.height > 65 && expand.exists
        }
        capture("Wrapped CJK native composer")
    }

    @MainActor
    func testExpandedBusyComposerQueuesSameDraft() throws {
        let app = try openChat("working", landscape: UIDevice.current.userInterfaceIdiom == .pad)
        let editor = app.textViews["chat-composer"]
        let expand = app.buttons["composer-expand"]
        let collapse = app.buttons["composer-collapse"]
        editor.tap()
        // In landscape a simulator can accept synthetic typing before the
        // software keyboard finishes presenting; its moving button then lands
        // on the keyboard's Return key rather than the expansion target.
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
        waitUntil("The software keyboard is visibly docked before interaction.") {
            keyboard.frame.height > 100 && keyboard.frame.minY < app.windows.firstMatch.frame.maxY - 100
        }
        let queuedDraft = "Expanded queue draft\nSecond line\nThird line"
        editor.typeText(queuedDraft)
        waitForValue(queuedDraft, in: editor)
        XCTAssertTrue(expand.waitForExistence(timeout: 8))
        waitUntil("Expansion control is ready above the keyboard.") {
            expand.isHittable && expand.frame.maxY <= keyboard.frame.minY + 2
        }
        expand.tap()
        XCTAssertTrue(collapse.waitForExistence(timeout: 8))
        let queue = app.buttons["chat-queue-send"]
        let branch = app.buttons["chat-busy-fork"]
        waitUntil("Expanded composer retains the actual busy-draft actions.") {
            queue.isHittable && queue.isEnabled && branch.isHittable && branch.isEnabled
        }
        capture("Expanded busy composer with queue and branch")
        queue.tap()
        let queued = app.buttons["composer-queue"]
        waitUntil("Only one queue item is added and the consumed editor collapses.") {
            queued.exists && badgeCount(of: queued) == 1 && !collapse.exists
        }
        queued.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Expanded queue draft")).firstMatch
            .waitForExistence(timeout: 8))
    }

    @MainActor
    func testAdaptiveComposerGrowsUpAndAttachmentPreviewCollapses() throws {
        let app = try openChat(attachmentFixture: true)
        let editor = app.textViews["chat-composer"]
        let attach = app.buttons["composer-attach"]
        let send = app.buttons["chat-send"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(editor.frame.height, 49)
        XCTAssertGreaterThan(attach.frame.midY, editor.frame.maxY)
        XCTAssertEqual(attach.frame.maxY, send.frame.maxY, accuracy: 3)
        XCTAssertFalse(app.buttons["composer-tools"].exists)
        capture("Duo — one glass composer with tools inside")
        editor.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        editor.typeText("First line\nSecond line\nThird line")
        waitUntil("Three lines expand upward and leave the keyboard visible.") {
            let gap = keyboard.frame.minY - send.frame.maxY
            return editor.frame.height > 62 && keyboard.exists && gap >= -2 && gap < 55
        }
        editor.typeText("\nFour\nFive\nSix")
        waitUntil("Longer drafts scroll in a four-line editor with aligned controls.") {
            let gap = keyboard.frame.minY - send.frame.maxY
            return editor.frame.height > 80 && editor.frame.height <= 106 && keyboard.exists
                && gap >= -2 && gap < 55 && abs(attach.frame.maxY - send.frame.maxY) < 4
        }
        capture("Duo — expanded multiline composer")
        let sent = chatRows(app, containing: "First line").firstMatch
        waitUntil("The send button is ready above the keyboard.") {
            send.exists && send.isHittable && send.isEnabled && send.frame.maxY <= keyboard.frame.minY
        }
        send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !sent.waitForExistence(timeout: 3), (editor.value as? String)?.contains("Six") == true,
           send.exists, send.isHittable, send.isEnabled {
            send.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(sent.waitForExistence(timeout: 8))
        waitUntil("Sending returns the composer to one line.") { editor.frame.height <= 49 }
        attach.tap()
        app.buttons["Files on this device"].tap()
        let remove = app.buttons["composer-remove-attachment"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["notes.txt"].exists)
        XCTAssertTrue(send.isEnabled, "An attachment can be sent without message text.")
        XCTAssertLessThan(remove.frame.maxY, editor.frame.minY + 1)
        capture("Duo — attached file preview")
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled)
        attach.tap()
        app.buttons["Files on this device"].tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        send.tap()
        XCTAssertTrue(chatRows(app, containing: "./uploads/test-notes.txt").firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testAttachmentMenuOffersThreeSourcesAndWorkspaceDoesNotUpload() throws {
        let app = try openChat()
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("Review the reference")
        app.buttons["composer-attach"].tap()
        XCTAssertTrue(app.buttons["Files on this device"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Photo Library"].exists)
        app.buttons["Choose from Workspace"].tap()
        XCTAssertTrue(app.navigationBars["Workspace"].waitForExistence(timeout: 8))
        let row = app.descendants(matching: .any)["workspace-attachment-./docs/review notes.md"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        capture("Native Workspace file picker")
        row.tap()
        XCTAssertTrue(app.buttons["composer-remove-attachment"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["review notes.md"].exists)
        XCTAssertEqual(editor.value as? String, "Review the reference")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        let send = app.buttons["chat-send"]
        send.tap()
        let result = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "./docs/review notes.md", "./docs/review notes.md")
        ).firstMatch
        if !result.waitForExistence(timeout: 3), send.exists, send.isHittable, send.isEnabled {
            send.tap()
        }
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["composer-remove-attachment"].exists)
    }

    @MainActor
    func testSessionReasoningEffortAndThinkingRoundTrip() throws {
        let app = try openChat()
        openControls(app)
        let effort = app.buttons["session-reasoning-effort"]
        for _ in 0..<4 where !effort.exists || !effort.isHittable || effort.frame.midY > app.frame.maxY - 90 {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(effort.isHittable)
        effort.tap()
        let high = app.buttons["High"]
        if !high.waitForExistence(timeout: 3), effort.isHittable { effort.tap() }
        XCTAssertTrue(high.waitForExistence(timeout: 5), app.debugDescription)
        high.tap()
        app.buttons["session-reasoning-apply"].tap()
        XCTAssertTrue(app.staticTexts["session-reasoning-notice"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["session-reasoning-notice"].label, "Reasoning effort saved.")
        let mode = app.buttons["session-thinking-mode"]
        for _ in 0..<3 where !mode.exists || !mode.isHittable { app.swipeUp(velocity: .slow) }
        mode.tap()
        app.buttons["Off"].tap()
        app.buttons["session-thinking-apply"].tap()
        XCTAssertTrue(app.staticTexts["session-reasoning-notice"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["session-reasoning-notice"].label, "Extended thinking saved.")
        mode.tap()
        app.buttons["Adaptive"].tap()
        app.buttons["session-thinking-apply"].tap()
        XCTAssertTrue(app.staticTexts["session-reasoning-notice"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["session-reasoning-notice"].label, "Extended thinking saved.")
        XCTAssertTrue(mode.label.contains("Adaptive") || (mode.value as? String) == "Adaptive")
        backFromSessionDetails(in: app)
        openControls(app)
        for _ in 0..<4 where !effort.exists || !effort.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(effort.label.contains("High") || (effort.value as? String) == "High")
    }

    @MainActor
    func testWorkerHistoryPagesReadOnlyAndJumpsToLatest() async throws {
        let fixture = "00000000-0000-4000-8000-000000000041"
        let app = try openChat(fixture: fixture, needsLive: false)
        let workers = app.buttons["composer-workers"]
        XCTAssertTrue(workers.waitForExistence(timeout: 10))
        workers.tap()
        let worker = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Paginated worker")).firstMatch
        XCTAssertTrue(worker.waitForExistence(timeout: 10))
        worker.tap()
        let tail = app.staticTexts["Worker note 12"]
        XCTAssertTrue(tail.waitForExistence(timeout: 12))
        let older = app.buttons["worker-load-older"]
        for _ in 0..<7 where !older.exists || !older.isHittable { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(older.isHittable)
        older.tap()
        let archived = app.staticTexts["Archived worker note"]
        for _ in 0..<3 where !archived.exists || !archived.isHittable { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(archived.isHittable)
        let question = app.staticTexts["Which checks ran?"]
        let answer = app.staticTexts["Recorded: Unit tests, Smoke tests"]
        let plan = app.staticTexts["Review the release notes."]
        for _ in 0..<4 where !question.isHittable { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(question.isHittable)
        XCTAssertTrue(answer.exists)
        XCTAssertTrue(plan.exists)
        XCTAssertFalse(app.buttons["agent-question-submit"].exists)
        XCTAssertFalse(app.buttons["Approve with review"].exists)
        let jump = app.buttons["worker-jump-latest"]
        XCTAssertTrue(jump.waitForExistence(timeout: 8))
        jump.tap()
        waitUntil("Jump returns to the latest worker message.") { tail.isHittable }
        let fixtureScheme = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" ? "http" : "https"
        let port = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] ?? "18443"
        let url = try XCTUnwrap(URL(string: "\(fixtureScheme)://127.0.0.1:\(port)/\(fixture)/api/claudes/fixture-local-worker/stream-requests"))
        var request = URLRequest(url: url)
        request.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let state = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(state?["count"] as? Int, 0, "Opening or scrolling the child must not start its stream.")
    }

    @MainActor
    func testSubagentChatUsesMainRichMessageRenderer() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000197", needsLive: false)
        let workers = app.buttons["composer-workers"]
        XCTAssertTrue(workers.waitForExistence(timeout: 10))
        workers.tap()
        let worker = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Rich worker")).firstMatch
        XCTAssertTrue(worker.waitForExistence(timeout: 10))
        worker.tap()
        let read = app.buttons["chat-read-full-message"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 12))
        read.tap()
        XCTAssertTrue(app.navigationBars["Full message"].waitForExistence(timeout: 8))
        let back = app.navigationBars["Full message"].buttons.firstMatch
        back.tap()
        XCTAssertTrue(app.buttons["chat-read-full-message"].waitForExistence(timeout: 8))
        let photo = app.buttons["chat-photo"].firstMatch
        for _ in 0..<6 where !photo.isHittable { app.scrollViews["worker-chat-history"].swipeDown(velocity: .slow) }
        XCTAssertTrue(photo.isHittable, "Mixed tool/text/image turns retain their image.")
        XCTAssertTrue(app.staticTexts["Worker results"].exists)
        capture("Subagent shared rich transcript")
    }

    @MainActor
    func testExplicitQueueCommitsMarkedChineseDraft() throws {
        let app = try openChat("working", fixture: "00000000-0000-4000-8000-000000000358")
        let editor = app.textViews["chat-composer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        waitUntil("Fixture holds native marked text.") { (editor.value as? String)?.contains("中文排队 [IME HELD]") == true }
        let queue = app.buttons["chat-queue-send"]
        let branch = app.buttons["chat-busy-fork"]
        waitUntil("An explicit control may commit a marked candidate.") { queue.isEnabled && branch.isEnabled }
        queue.tap()
        let queued = app.buttons["composer-queue"]
        XCTAssertTrue(queued.waitForExistence(timeout: 10))
        XCTAssertEqual(badgeCount(of: queued), 1)
        queued.tap()
        XCTAssertTrue(app.staticTexts["中文排队"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testExplicitBranchCommitsMarkedChineseDraft() throws {
        let app = try openChat("working", fixture: "00000000-0000-4000-8000-000000000359")
        let editor = app.textViews["chat-composer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        waitUntil("Fixture holds native marked text.") { (editor.value as? String)?.contains("中文分支 [IME HELD]") == true }
        let branch = app.buttons["chat-busy-fork"]
        let queue = app.buttons["chat-queue-send"]
        waitUntil("Both busy draft controls must be enabled.") { queue.isEnabled && branch.isEnabled }
        branch.tap()
        XCTAssertTrue(app.staticTexts["Branch finished independently"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testBusyDraftForkOpensInteractiveSubagentWithoutQueueing() throws {
        let app = try openChat("working")
        let editor = app.textViews["chat-composer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        editor.typeText("Branch this draft")
        let branch = app.buttons["chat-busy-fork"]
        let queue = app.buttons["chat-queue-send"]
        waitUntil("Busy drafts offer queue or a subagent branch.") { branch.isEnabled && queue.isEnabled }
        branch.tap()
        XCTAssertTrue(app.staticTexts["Branch finished independently"].waitForExistence(timeout: 10))
        let followUp = app.textViews["message-fork-prompt"].exists
            ? app.textViews["message-fork-prompt"] : app.textFields["message-fork-prompt"]
        XCTAssertTrue(followUp.waitForExistence(timeout: 8))
        followUp.tap()
        followUp.typeText("Continue the branch")
        let send = app.buttons["message-fork-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        send.tap()
        XCTAssertTrue(app.staticTexts["Branch followed up successfully"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testNativeComposerServerQueue() throws {
        let app = try openChat("working")
        let editor = app.textViews["chat-composer"]
        XCTAssertTrue(app.buttons["composer-artifacts"].waitForExistence(timeout: 12))
        editor.tap()
        editor.typeText("follow up")
        let submit = app.buttons["chat-queue-send"]
        waitUntil("A draft while the runner is busy should enable Add to queue.") { submit.exists && submit.isEnabled }
        submit.tap()
        let queued = app.buttons["composer-queue"]
        XCTAssertTrue(queued.waitForExistence(timeout: 10))
        XCTAssertEqual(badgeCount(of: queued), 1)
        queued.tap()
        let panel = app.navigationBars["Queued messages"]
        let done = panel.buttons["Done"]
        XCTAssertTrue(panel.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["follow up"].waitForExistence(timeout: 8))
        capture("Server-backed queue opens from a working conversation")
        done.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 8))

        editor.tap()
        editor.typeText("keep this draft")
        XCTAssertTrue(queued.isHittable, "Queue must stay reachable while typing.")
        queued.tap()
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["follow up"].isHittable)
        done.tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 8))
        waitForValue("keep this draft", in: editor)
    }

    @MainActor
    func testQueueEditAndConfirmedClear() async throws {
        let fixture = UUID().uuidString
        let url = try XCTUnwrap(URL(string: "https://127.0.0.1:18443/test-\(fixture)/api/claudes/working/queue"))
        // Seed an existing server queue, as if the same chat was used on Web.
        // Sending and auto-draining are exercised separately through the composer.
        for message in ["first queued", "last queued"] {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["message": message])
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }
        let app = try openChat("working", fixture: fixture)
        let editor = app.textViews["chat-composer"]
        let queue = app.buttons["composer-queue"]
        waitUntil("The queue badge counts two messages.") { queue.exists && badgeCount(of: queue) == 2 }
        queue.tap()
        XCTAssertTrue(app.navigationBars["Queued messages"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["first queued"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["last queued"].exists)
        app.buttons["chat-queue-edit-last"].tap()
        waitForValue("last queued", in: editor)
        waitUntil("Editing removes only the last message.") { queue.exists && badgeCount(of: queue) == 1 }
        queue.tap()
        XCTAssertTrue(app.navigationBars["Queued messages"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["first queued"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["last queued"].exists)
        app.buttons["chat-queue-clear"].tap()
        app.buttons["Clear all queued messages"].tap()
        XCTAssertTrue(app.staticTexts["No queued messages"].waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertFalse(queue.exists)
        waitForValue("last queued", in: editor)
    }

    @MainActor
    func testQueueDrainsIntoConversationWhenReady() async throws {
        let fixture = UUID().uuidString
        let app = try openChat("working", fixture: fixture)
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("queued for later")
        let submit = app.buttons["chat-queue-send"]
        waitUntil("Busy composer should enqueue.") { submit.exists && submit.isEnabled }
        submit.tap()
        let queue = app.buttons["composer-queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 8))
        XCTAssertFalse(chatRows(app, containing: "queued for later").firstMatch.exists)
        let url = try XCTUnwrap(URL(string: "https://127.0.0.1:18443/test-\(fixture)/api/claudes/working/test-drain-queue"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let reply = chatRows(app, containing: "Received queued for later").firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 8))
        XCTAssertTrue(queue.waitForNonExistence(timeout: 8))
        XCTAssertEqual(chatRows(app, containing: "Received queued for later").count, 1)
        XCTAssertEqual(chatRows(app, containing: "queued for later").matching(NSPredicate(format: "label CONTAINS 'You'")).count, 1)
        XCTAssertTrue(app.buttons["chat-send"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["chat-queue-send"].exists)
    }

    @MainActor
    func testAdditionalSystemCardsRenderInsteadOfRawTags() throws {
        let app = try openChat("system-cards")
        let history = app.scrollViews["chat-history"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Subagent · Proofread"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["After the card"].exists)
        for title in ["Background review · coverage", "Progress · bg-runner", "Health intervention · bg-runner", "Task done · Build & Test"] {
            let text = app.staticTexts[title]
            for _ in 0..<4 {
                if text.exists && text.isHittable { break }
                history.swipeDown(velocity: .slow)
            }
            XCTAssertTrue(text.exists, "Missing native card: \(title)")
        }
        let intervention = app.staticTexts["Health intervention · bg-runner"]
        if !intervention.isHittable { history.swipeUp(velocity: .slow) }
        XCTAssertTrue(app.staticTexts["assessment: Read the report"].exists)
        XCTAssertFalse(app.staticTexts["Verified"].exists, "Successful completions start collapsed.")
        if !app.staticTexts["Task done · Build & Test"].isHittable { history.swipeDown(velocity: .slow) }
        app.staticTexts["Task done · Build & Test"].tap()
        XCTAssertTrue(app.staticTexts["Verified"].waitForExistence(timeout: 8))
        capture("Native completion, progress and intervention cards")
    }

    @MainActor
    func testToolRecordsAreCollapsedAndPairByCallID() throws {
        let app = try openChat("tool-records")
        let bash = app.staticTexts["Bash"]
        let monitor = app.staticTexts["Monitor"]
        XCTAssertTrue(bash.waitForExistence(timeout: 10))
        XCTAssertTrue(monitor.exists)
        XCTAssertLessThan(monitor.frame.midY - bash.frame.midY, 40,
                          "Consecutive collapsed tools should not crowd out the message bubbles.")
        XCTAssertTrue(app.staticTexts["Done · 16 chars"].exists)
        XCTAssertTrue(app.staticTexts["Failed · 17 chars"].exists)
        XCTAssertFalse(app.staticTexts["synthetic-output"].exists)
        XCTAssertFalse(app.staticTexts["Synthetic timeout"].exists)
        let before = app.staticTexts["Before tools"].firstMatch
        let after = app.staticTexts["After tools"].firstMatch
        XCTAssertTrue(before.exists && after.exists)
        XCTAssertLessThan(before.frame.midY, bash.frame.midY)
        XCTAssertLessThan(monitor.frame.midY, after.frame.midY)
        capture("Collapsed native tool records in chat")
        bash.tap()
        XCTAssertTrue(app.staticTexts["synthetic-output"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "printf synthetic-output")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Synthetic timeout"].exists)
        monitor.tap()
        XCTAssertTrue(app.staticTexts["Synthetic timeout"].waitForExistence(timeout: 8))
        capture("Expanded tool record input and output")
    }

    @MainActor
    func testRefinedComposerVisualReview() throws {
        let app = try openChat("composer-review", landscape: UIDevice.current.userInterfaceIdiom == .pad)
        let editor = app.textViews["chat-composer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["composer-watchers"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["composer-artifacts"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["composer-settings"].exists)
        XCTAssertFalse(app.buttons["composer-tools"].exists)
        XCTAssertTrue(app.buttons["composer-fork"].exists)
        capture("Refined native composer")
        editor.tap()
        editor.typeText("Check the partial rows too.")
        let send = app.buttons["chat-send"]
        waitUntil("A typed message enables the compact send button.") { send.exists && send.isHittable && send.isEnabled }
        capture("Refined native composer with keyboard")
        send.tap()
        let sent = chatRows(app, containing: "Check the partial rows too.").firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10))
    }

    @MainActor
    func testDuoComposerPositionAndRichChatCards() throws {
        let app = try openChat("composer-review", landscape: UIDevice.current.userInterfaceIdiom == .pad)
        let send = app.buttons["chat-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        if UIDevice.current.userInterfaceIdiom == .phone {
            let bottomGap = app.frame.maxY - send.frame.maxY
            XCTAssertGreaterThanOrEqual(bottomGap, 8, "Composer must stay clear of bottom tab chrome and screen gestures.")
            XCTAssertLessThan(bottomGap, 110, "Avoid unnecessary empty bottom bands.")
        }
        let watcher = app.buttons["composer-watchers"]
        XCTAssertTrue(watcher.waitForExistence(timeout: 10))
        XCTAssertEqual(badgeCount(of: watcher), 1)
        let artifact = app.buttons["composer-artifacts"]
        XCTAssertTrue(artifact.waitForExistence(timeout: 10))
        XCTAssertEqual(badgeCount(of: artifact), 1)
        let card = app.descendants(matching: .any).matching(identifier: "chat-system-card").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Build finished"].exists)
        XCTAssertTrue(app.staticTexts["Tests passed"].exists)
        capture("Native task notification and inline capsule badges")
        let segment = app.textViews.matching(NSPredicate(format: "value == %@", "Segment")).firstMatch
        let count = app.textViews.matching(NSPredicate(format: "value == %@", "Count")).firstMatch
        let valid = app.textViews.matching(NSPredicate(format: "value == %@", "Valid")).firstMatch
        if !segment.exists { app.scrollViews["chat-history"].swipeDown(velocity: .slow) }
        XCTAssertTrue(segment.waitForExistence(timeout: 8))
        XCTAssertTrue(count.exists && valid.exists)
        XCTAssertLessThan(segment.frame.midX, count.frame.midX, "Headers are distinct cells side by side.")
        XCTAssertEqual(segment.frame.midY, count.frame.midY, accuracy: 3)
        XCTAssertLessThan(segment.frame.midY, valid.frame.midY, "The data row is below the headers.")
        capture("Native table layout")
    }

    @MainActor
    func testEmbeddedArtifactsOverLocalHTTP() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The HTTP peer runs on the simulator host.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launch()
        let address = app.textFields["Server URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap()
        address.typeText("http://127.0.0.1:18442/test-" + UUID().uuidString.prefix(8).lowercased())
        let connect = app.buttons["Connect"]
        if !connect.isHittable { app.swipeUp() }
        connect.tap()
        enterChat("sample", in: app)
        let artifacts = app.buttons["composer-artifacts"]
        XCTAssertTrue(artifacts.waitForExistence(timeout: 10))
        artifacts.tap()
        let report = app.buttons["artifact-row-report-art"]
        XCTAssertTrue(report.waitForExistence(timeout: 8))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        report.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Preview: Change report"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(web.staticTexts["Preview: Sample notes"].exists)
        web.buttons["Open preview"].tap()
        XCTAssertTrue(web.staticTexts["Artifact preview loaded"].waitForExistence(timeout: 8))
        capture("Selected Artifact preview over local HTTP")
        app.buttons["artifact-preview-done"].tap()
        XCTAssertTrue(report.waitForExistence(timeout: 8))
        #endif
    }

    @MainActor
    func testArtifactContextRendersAReferenceAndPreservesOriginalMessage() throws {
        let app = try openChat("artifact-reference", landscape: UIDevice.current.userInterfaceIdiom == .pad)
        let title = app.buttons["fixed-chat-title"]
        let reference = app.buttons["chat-artifact-reference-report-art"]
        let original = app.staticTexts["Read the report and keep this original message."]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertTrue(reference.waitForExistence(timeout: 8))
        XCTAssertTrue(original.exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "private-wire-only")).firstMatch.exists)
        let editor = app.textViews["chat-composer"]
        XCTAssertEqual(title.frame.midX, editor.frame.midX, accuracy: 22, "Centered in the chat area, not under the vertical controls.")
        capture("Centered title and native artifact reference")
        editor.tap()
        editor.typeText("Keep while opening")
        waitForValue("Keep while opening", in: editor)
        XCTAssertTrue(reference.exists)
        // The screenshot confirms this card is fully visible above the iPad
        // keyboard even when XCTest reports isHittable=false for the immersive
        // ScrollView. Assert visible geometry and exercise a real point tap.
        let keyboard = app.keyboards.firstMatch
        let window = app.windows.firstMatch
        let historyViewport = app.scrollViews["chat-history"]
        func cardIsVisible() -> Bool {
            let frame = reference.frame
            let lowerBound = min(editor.frame.minY - 12,
                                 keyboard.exists ? keyboard.frame.minY - 8 : window.frame.maxY)
            return reference.exists && !frame.isEmpty && window.frame.contains(frame)
                && frame.minY >= title.frame.maxY + 2 && frame.maxY <= lowerBound
        }
        // On a smaller keyboard-adjusted viewport the card can actually be
        // covered. Scroll the visible reading area first instead of tapping an
        // obscured AX frame; a real gesture may dismiss the keyboard.
        for _ in 0..<8 {
            if cardIsVisible() { break }
            let top = max(historyViewport.frame.minY, title.frame.maxY + 12)
            let bottom = min(editor.frame.minY - 38, keyboard.exists ? keyboard.frame.minY - 16 : window.frame.maxY)
            if bottom - top < 55 {
                let hide = keyboard.buttons["Hide keyboard"].firstMatch
                if hide.isHittable { hide.tap() }
                else { historyViewport.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.16)).tap() }
                _ = keyboard.waitForNonExistence(timeout: 8)
                continue
            }
            let origin = window.coordinate(withNormalizedOffset: .zero)
            let x = historyViewport.frame.midX - window.frame.minX
            let upper = origin.withOffset(CGVector(dx: x, dy: top - window.frame.minY + 4))
            let lower = origin.withOffset(CGVector(dx: x, dy: bottom - window.frame.minY - 4))
            if reference.frame.minY < top { upper.press(forDuration: 0.08, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.20) }
            else { lower.press(forDuration: 0.08, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0.20) }
        }
        XCTAssertTrue(cardIsVisible(), "The actual Artifact card must be visible clear of the keyboard and composer.")
        let cardFrame = reference.frame
        let origin = window.coordinate(withNormalizedOffset: .zero)
        let windowFrame = window.frame
        origin.withOffset(CGVector(dx: cardFrame.midX - windowFrame.minX,
                                   dy: cardFrame.midY - windowFrame.minY)).tap()
        let viewer = app.webViews["artifact-viewer"].firstMatch
        XCTAssertTrue(viewer.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Preview: Change report"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertGreaterThan(viewer.frame.width, app.windows.firstMatch.frame.width * 0.9)
        capture("Full-window inline Artifact reader")
        app.buttons["artifact-reference-done"].tap()
        waitForValue("Keep while opening", in: editor)
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        let history = app.scrollViews["chat-history"]
        history.swipeDown(velocity: .fast)
        // Wide view can have enough history for the intentional older-message
        // gesture to hide the title. Return to latest before verifying chrome.
        history.swipeUp(velocity: .fast)
        let jump = app.buttons["chat-jump-to-latest"]
        if jump.exists && jump.isHittable { jump.tap() }
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertTrue(title.isHittable)
        capture("Fixed centered title after returning to latest")
    }

    @MainActor
    func testSessionActivityRendersMarkdown() throws {
        let app = try openChat("composer-review")
        let workers = app.buttons["composer-workers"]
        XCTAssertTrue(workers.waitForExistence(timeout: 8))
        workers.tap()
        let worker = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Review draft")).firstMatch
        XCTAssertTrue(worker.waitForExistence(timeout: 10))
        worker.tap()
        XCTAssertTrue(app.staticTexts["Review result"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Links verified"].exists)
        XCTAssertFalse(app.staticTexts["## Review result"].exists)
        capture("Native Markdown in Session Activity")
    }

    @MainActor
    func testNativePlanPermissionRequiresConfirmation() throws {
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000053"
        let app = try openChat("permission-plan", landscape: wide, fixture: fixture)
        if wide {
            let awaiting = app.descendants(matching: .any).matching(identifier: "chat-status-section-awaiting").firstMatch
            let attending = app.descendants(matching: .any).matching(identifier: "chat-status-section-attending").firstMatch
            XCTAssertTrue(awaiting.waitForExistence(timeout: 8))
            if attending.exists { XCTAssertLessThan(awaiting.frame.minY, attending.frame.minY) }
        }
        XCTAssertTrue(app.staticTexts["Historical plan without an active request."].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons.matching(identifier: "Approve with review").count, 1,
                       "Only the server's live request can be approved.")
        let approve = app.buttons["Approve with review"].firstMatch
        XCTAssertTrue(approve.waitForExistence(timeout: 8))
        approve.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(approve.isHittable, "Cancel leaves the same server request pending.")
        approve.tap()
        let confirm = app.buttons["Confirm: Approve with review"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        let result = app.staticTexts["Response received by fixture."].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        XCTAssertFalse(approve.isHittable, "Resolved permission must not be actionable.")
        XCTAssertFalse(app.buttons["chat-recover-viewport"].exists, "Answering must not leave the transcript empty.")
        if wide {
            let awaiting = app.descendants(matching: .any).matching(identifier: "chat-status-section-awaiting").firstMatch
            XCTAssertTrue(awaiting.waitForNonExistence(timeout: 8), "A resolved request must leave Awaiting.")
        }
    }

    @MainActor
    func testNativeToolPermissionDenialRequiresConfirmation() throws {
        let app = try openChat("permission-tool")
        let deny = app.buttons["Deny"].firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "fixture-notes.txt")).firstMatch.exists)
        deny.tap()
        let confirm = app.buttons["Confirm: Deny"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Response received by fixture."].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(deny.isHittable)
    }

    @MainActor
    func testNativePiQuestionSelectThenConfirm() throws {
        let port = ProcessInfo.processInfo.environment["TM_PI_TEST_PORT"].flatMap(UInt16.init)
        let app = try openChat("pi-question", fixturePort: port)
        let csv = app.buttons["runner-question-pi-format-option-1"]
        XCTAssertTrue(csv.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(csv.label, "CSV")
        let submit = app.buttons["runner-question-pi-format-submit"]
        XCTAssertTrue(submit.exists, app.debugDescription)
        XCTAssertEqual(submit.label, "Submit answer")
        XCTAssertFalse(submit.isEnabled)
        csv.tap()
        XCTAssertTrue(submit.isEnabled)
        XCTAssertTrue(submit.isHittable)
        XCTAssertGreaterThan(submit.frame.midY, csv.frame.maxY,
                             "The submit hit target must belong to its button, not the whole card.")
        submit.tap()
        let no = app.buttons["runner-question-pi-confirm-no"]
        XCTAssertTrue(no.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(no.label, "No")
        no.tap()
        XCTAssertTrue(app.staticTexts["Pi fixture accepted CSV and No."].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(no.isHittable)
    }

    @MainActor
    func testNativeAskUserQuestionSendsSelectedAnswer() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000054"
        let app = try openChat("permission-question", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture)
        let details = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Details")).firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        details.tap()
        let send = app.buttons["Submit answer"].firstMatch
        XCTAssertTrue(send.isEnabled)
        send.tap()
        XCTAssertTrue(app.staticTexts["Response received by fixture."].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(send.isHittable)
        XCTAssertFalse(app.buttons["chat-recover-viewport"].exists, "Submitting a question must retain the chat viewport.")
    }

    @MainActor
    func testBridgedAskUserQuestionVerifiesTwoQuestionsBeforeSending() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000130"
        let app = try openChat("permission-question", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture, needsLive: false, bridgedCards: true)
        let first = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Details")).firstMatch
        let next = app.buttons.matching(NSPredicate(format: "label == %@", "Summary")).firstMatch
        let another = app.buttons["Sources"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 25), app.debugDescription)
        first.tap()
        next.tap()
        another.tap()
        let submit = app.buttons["Submit answer"].firstMatch
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        XCTAssertTrue(app.staticTexts["Response received by fixture."].firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse(submit.isHittable)
        capture("Bridged agent question after verified answer")
    }

    @MainActor
    func testBridgedPlanAndToolPermissionRequireConfirmedLiveRequest() throws {
        let app = try openChat("permission-plan", landscape: UIDevice.current.userInterfaceIdiom == .pad,
            fixture: String(UUID().uuidString.prefix(23)) + "-000000000053", needsLive: false, bridgedCards: true)
        let approve = app.buttons["Approve with review"].firstMatch
        XCTAssertTrue(approve.waitForExistence(timeout: 25))
        XCTAssertEqual(app.buttons.matching(identifier: "Approve with review").count, 1,
                       "The historical plan must never be actionable via Bridge.")
        approve.tap()
        XCTAssertTrue(app.buttons["Confirm: Approve with review"].waitForExistence(timeout: 5))
        app.buttons["Confirm: Approve with review"].tap()
        XCTAssertTrue(app.staticTexts["Response received by fixture."].firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse(approve.isHittable)
        app.terminate()
        let toolApp = try openChat("permission-tool", landscape: UIDevice.current.userInterfaceIdiom == .pad,
            needsLive: false, bridgedCards: true)
        let deny = toolApp.buttons["Deny"].firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout: 25))
        deny.tap()
        toolApp.buttons["Confirm: Deny"].tap()
        XCTAssertTrue(toolApp.staticTexts["Response received by fixture."].firstMatch.waitForExistence(timeout: 30))
    }

    @MainActor
    func testBridgedPiQuestionSelectThenConfirm() throws {
        let app = try openChat("pi-question", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               needsLive: false, bridgedCards: true)
        let csv = app.buttons["CSV"].firstMatch
        XCTAssertTrue(csv.waitForExistence(timeout: 25))
        csv.tap()
        app.buttons["Submit answer"].firstMatch.tap()
        let no = app.buttons["No"].firstMatch
        XCTAssertTrue(no.waitForExistence(timeout: 30))
        no.tap()
        XCTAssertTrue(app.staticTexts["Pi fixture accepted CSV and No."].firstMatch.waitForExistence(timeout: 30))
    }

    @MainActor
    func testInitialBridgeOutageShowsOneUnobstructedRetry() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000057"
        let app = try openChat("working", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture, needsLive: false, bridgeOutage: true)
        let retry = app.buttons["chat-retry-history"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(retry.isHittable)
        let composer = app.textViews["chat-composer"].firstMatch
        XCTAssertLessThan(retry.frame.maxY, composer.frame.minY)
        XCTAssertFalse(app.buttons["chat-stream-reconnect"].exists)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Neither the configured server route")).count, 1)
        retry.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(retry.isHittable)
        capture("Single unobstructed Bridge outage retry")
    }

    @MainActor
    func testRecoverableOutageRetryRechecksConfiguredRouteInPlace() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000057"
        let app = try openChat("working", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture, needsLive: false, recoverableOutage: true)
        let retry = app.buttons["chat-retry-history"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        retry.tap()
        let live = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Live channel ready")).firstMatch
        XCTAssertTrue(live.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(retry.exists)
        XCTAssertFalse(app.buttons["chat-stream-reconnect"].exists)
        XCTAssertTrue(app.scrollViews["chat-history"].exists)
    }

    @MainActor
    func testForegroundAfterOutageReopensSameSessionAutomatically() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000057"
        let app = try openChat("working", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture, needsLive: false, recoverableOutage: true)
        let retry = app.buttons["chat-retry-history"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8) || app.state == .runningBackgroundSuspended)
        RunLoop.current.run(until: Date.now.addingTimeInterval(0.7))
        app.activate()
        let live = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Live channel ready")).firstMatch
        XCTAssertTrue(live.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(retry.exists)
        XCTAssertFalse(app.buttons["chat-stream-reconnect"].exists)
    }

    @MainActor
    func testReloadMessagesRecreatesFailedSessionAndPreservesDraft() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000057"
        let app = try openChat("working", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture, needsLive: false, recoverableOutage: true)
        let retry = app.buttons["chat-retry-history"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 15))
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("Keep this local draft")
        waitForValue("Keep this local draft", in: editor)
        let actions = app.buttons["Conversation actions"].firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 8))
        actions.tap()
        let reload = app.buttons["chat-reload-messages"]
        XCTAssertTrue(reload.waitForExistence(timeout: 8))
        reload.tap()
        let live = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Live channel ready")).firstMatch
        XCTAssertTrue(live.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(retry.exists)
        waitForValue("Keep this local draft", in: editor)
    }

    @MainActor
    func testLongChatFirstVisibleTailDoesNotJumpAfterSkeleton() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000056"
        let app = try openChat("scroll-stress", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture, needsLive: false)
        let tail = chatRows(app, containing: "Scroll sample 100").firstMatch
        let mode = app.buttons["composer-mode"]
        waitUntil("The long chat must reveal its actual final row after layout.") {
            tail.exists && tail.isHittable && mode.exists &&
                !app.descendants(matching: .any).matching(identifier: "chat-initial-progress").firstMatch.exists
        }
        let initial = tail.frame
        XCTAssertLessThan(initial.maxY, mode.frame.minY, "The newest row must be above the floating capsules on first display.")
        RunLoop.current.run(until: Date.now.addingTimeInterval(0.8))
        XCTAssertEqual(tail.frame.minY, initial.minY, accuracy: 3,
                       "The initial tail must not jump after the skeleton disappears.")
        XCTAssertLessThan(tail.frame.maxY, mode.frame.minY)
        capture("Long chat first visible tail settled above composer")
    }

    @MainActor
    func testTopLevelNavigationAndMoreModuleGrid() throws {
        let app = try openChat("sample", needsLive: false)
        let titles = ["Chats", "Wiki", "Tasks", "More"]
        let icons = ["bubble.left.and.bubble.right", "book", "checklist", "circle.grid.2x2"]
        func tab(_ index: Int) -> XCUIElement {
            let side = app.buttons["workspace-side-tab-" + titles[index].lowercased()].firstMatch
            if side.exists { return side }
            // The native floating strip has no TabBar accessibility container.
            return app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@",
                                                     titles[index], icons[index])).firstMatch
        }
        func moreTab() -> XCUIElement {
            let native = tab(3)
            if native.exists { return native }
            return app.tabBars.buttons["More"].firstMatch
        }
        let more = moreTab()
        if !more.isHittable {
            // A compact conversation intentionally hides the app tab bar.
            let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
                ?? app.navigationBars.firstMatch.buttons.firstMatch
            XCTAssertTrue(back.isHittable, app.debugDescription)
            back.tap()
        }
        let tabs = titles.indices.map { index in
            let native = tab(index)
            return native.exists ? native : app.tabBars.buttons[titles[index]].firstMatch
        }
        for (title, button) in zip(titles, tabs) {
            XCTAssertTrue(button.waitForExistence(timeout: 8), "Missing top-level tab: " + title)
        }
        let frames = tabs.map(\.frame)
        let horizontal = abs(frames[3].midX - frames[0].midX) > abs(frames[3].midY - frames[0].midY)
        for pair in zip(frames, frames.dropFirst()) {
            XCTAssertLessThan(horizontal ? pair.0.midX : pair.0.midY, horizontal ? pair.1.midX : pair.1.midY)
        }
        moreTab().tap()
        XCTAssertTrue(app.navigationBars["More"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["more-module-plugins"].firstMatch.exists)
        capture("Task Manager More grid and Liquid Glass module search")
        XCTAssertFalse(app.descendants(matching: .any)["more-module-wiki"].firstMatch.exists,
                       "Wiki should not be duplicated in More.")
        let search = app.searchFields["more-search"]
        let launcher = app.buttons["more-search"]
        let entry = launcher.exists ? launcher : search
        XCTAssertTrue(entry.isHittable)
        entry.tap()
        search.typeText("Plugins")
        XCTAssertTrue(app.descendants(matching: .any)["more-module-plugins"].firstMatch.exists)
        XCTAssertFalse(app.buttons["more-module-todos"].exists)
        app.buttons["Clear text"].firstMatch.tap()
        let todo = app.buttons["more-module-todos"]
        XCTAssertTrue(todo.waitForExistence(timeout: 8))
        todo.tap()
        XCTAssertTrue(app.navigationBars["Todos"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["New Todo"].exists)
    }

    @MainActor
    func testTaskRecentLogsNewestFirst() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18447"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let tasks = app.buttons.matching(NSPredicate(format: "label == %@", "Tasks")).firstMatch
        XCTAssertTrue(tasks.waitForExistence(timeout: 15), app.debugDescription)
        tasks.tap()
        let row = app.staticTexts["Other work"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        XCTAssertTrue(app.navigationBars["Task Details"].waitForExistence(timeout: 8))
        let newest = app.staticTexts["Fixture newest log"].firstMatch
        let middle = app.staticTexts["Fixture middle log"].firstMatch
        let oldest = app.staticTexts["Fixture oldest log"].firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 8))
        XCTAssertTrue(middle.exists && oldest.exists)
        XCTAssertLessThan(newest.frame.minY, middle.frame.minY)
        XCTAssertLessThan(middle.frame.minY, oldest.frame.minY)
    }

    @MainActor
    func testTodosFromMoreOpensEachSelectedDetail() {
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let more = app.buttons.matching(NSPredicate(format: "label == %@", "More")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15), app.debugDescription)
        more.tap()
        let todos = app.buttons["more-module-todos"]
        XCTAssertTrue(todos.waitForExistence(timeout: 8))
        todos.tap()

        func open(_ id: String, expecting expected: String) {
            let row = app.buttons["workspace-item-" + id]
            XCTAssertTrue(row.waitForExistence(timeout: 8))
            row.tap()
            XCTAssertTrue(app.navigationBars["Todo Details"].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts[expected].waitForExistence(timeout: 8),
                          "Each row should fetch and render its own Todo, not just highlight the list.")
        }

        open("todo-cancelled", expecting: "Archived Todo detail fetched")
        let bar = app.navigationBars["Todo Details"]
        let back = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? bar.buttons.firstMatch
        XCTAssertTrue(back.isHittable, app.debugDescription)
        back.tap()
        XCTAssertTrue(app.navigationBars["Todos"].waitForExistence(timeout: 8))
        open("todo-waiting", expecting: "Waiting Todo detail fetched")
        XCTAssertFalse(app.staticTexts["Archived Todo detail fetched"].isHittable)
        capture("More opens the selected Todo detail")
    }

    @MainActor
    func testChatMarkdownAnalysisTableRetainsTextAndScrolls() throws {
        let app = try openChat("sample", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000083",
                               needsLive: false, fixturePort: 18451)
        let table = app.descendants(matching: .any)["chat-markdown-table"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(table.isHittable)
        let labels = app.debugDescription
        XCTAssertTrue(labels.contains("German"))
        XCTAssertTrue(labels.contains("2,432"))
        XCTAssertTrue(labels.contains("98.1%"))
        capture("Markdown table: proportions, subdued rules and right-aligned numbers")
        let start = table.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.48))
        let end = table.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.48))
        start.press(forDuration: 0.1, thenDragTo: end)
        XCTAssertTrue(table.isHittable)
        XCTAssertTrue(app.debugDescription.contains("Release notes"))
    }

    @MainActor
    func testLongMemoryNoteRetainsFormattedMarkdown() throws {
        let app = try openChat("insights", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000084",
                               needsLive: false, fixturePort: 18448)
        app.buttons["fixed-chat-title"].tap()
        let memory = app.buttons["Memory"].firstMatch
        XCTAssertTrue(memory.waitForExistence(timeout: 8))
        memory.tap()
        let large = app.buttons["session-memory-file-large-format.md"]
        XCTAssertTrue(large.waitForExistence(timeout: 8))
        large.tap()
        XCTAssertTrue(app.navigationBars["Large Markdown note"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Formatted long note"].waitForExistence(timeout: 8),
                      "The long document's heading must be rendered without its Markdown syntax.")
        let table = app.staticTexts["Markdown table cell"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 8), "A large note should still render table cells.")
        XCTAssertFalse(app.buttons["wiki-next-section"].exists)
        XCTAssertFalse(app.buttons["Previous section"].exists)
        let reader = app.scrollViews["session-memory-preview"].firstMatch
        let laterHeading = app.staticTexts["Field note 12"].firstMatch
        for _ in 0..<14 {
            if laterHeading.exists, laterHeading.isHittable { break }
            let scroll = reader.exists ? reader : app.scrollViews.firstMatch
            scroll.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(laterHeading.exists && laterHeading.isHittable,
                      "Later headings should be formatted and reachable by scrolling the same note.")
        XCTAssertTrue(app.navigationBars["Large Markdown note"].isHittable)
    }

    @MainActor
    func testMemoryOpensStandaloneNoteAndReturnsToList() throws {
        let app = try openChat("insights", landscape: UIDevice.current.userInterfaceIdiom == .pad, needsLive: false)
        app.buttons["fixed-chat-title"].tap()
        let memory = app.buttons["Memory"].firstMatch
        XCTAssertTrue(memory.waitForExistence(timeout: 8))
        memory.tap()
        verifyStandaloneMemoryNote(in: app)
    }

    @MainActor
    private func verifyStandaloneMemoryNote(in app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["These notes are shared by sessions in this project."].waitForExistence(timeout: 8))
        let note = app.buttons["session-memory-file-review.md"]
        XCTAssertTrue(note.waitForExistence(timeout: 8))
        XCTAssertTrue(note.label.contains("Verified") || note.staticTexts["Verified"].exists,
                      "The indexed note keeps its concise subtitle.")
        XCTAssertTrue(note.label.contains("Wiki source has changed") || note.staticTexts["Wiki source has changed"].exists,
                      "The stale source warning remains in the same tappable row.")
        capture("Session Memory index and aligned metadata")
        note.tap()
        let memoryText = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "fixture evidence", "fixture evidence")
        ).firstMatch
        XCTAssertTrue(memoryText.waitForExistence(timeout: 8))
        let noteBar = app.navigationBars["Review conventions"]
        XCTAssertTrue(noteBar.waitForExistence(timeout: 8))
        XCTAssertFalse(app.segmentedControls["session-detail-pages"].isHittable)
        XCTAssertFalse(app.buttons["session-detail-tab-memory"].isHittable)
        capture("Session Memory opens a standalone Markdown reading page")
        let noteBack = app.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.first(where: \.isHittable)
            ?? noteBar.buttons.firstMatch
        XCTAssertTrue(noteBack.isHittable, app.debugDescription)
        noteBack.tap()
        XCTAssertTrue(app.navigationBars["Memory"].waitForExistence(timeout: 8))
        XCTAssertTrue(note.isHittable, "Back from preview returns directly to the Memory list.")

    }

    @MainActor
    func testComposerMarkedInputCommitsOnlyFinalText() throws {
        let app = try openChat("sample", fixture: "00000000-0000-4000-8000-000000000095")
        let composer = app.textViews["chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 8))
        composer.tap()
        let committed = NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", "你好", "IME PASS")
        expectation(for: committed, evaluatedWith: composer)
        waitForExpectations(timeout: 12)
        XCTAssertTrue(app.buttons["chat-send"].exists, "Committing IME candidates must not send the draft.")
    }

    @MainActor
    func testSessionMemoryTimelineJumpAndReport() throws {
        let app = try openChat("insights", landscape: UIDevice.current.userInterfaceIdiom == .pad)
        XCTAssertFalse(app.segmentedControls["session-page-picker"].exists,
                       "The chat has no permanent page selector on either narrow or wide displays.")
        let preview = app.descendants(matching: .any)["composer-timeline-preview"].firstMatch
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertTrue(preview.waitForExistence(timeout: 10))
            XCTAssertTrue(preview.label.contains("Initial decision") || (preview.value as? String)?.contains("Initial decision") == true)
        } else {
            XCTAssertFalse(preview.exists, "The narrow composer should not display a Timeline preview.")
        }
        func choose(_ page: String) {
            let title = app.buttons["fixed-chat-title"]
            XCTAssertTrue(title.waitForExistence(timeout: 8))
            XCTAssertTrue(title.isHittable)
            // Exercise the rendered title, not only its accessibility action.
            title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let button = app.buttons[page].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 8))
            button.tap()
        }

        choose("Memory")
        verifyStandaloneMemoryNote(in: app)
        backFromSessionDetails(in: app)

        choose("Report")
        chooseReportDay("15", in: app)
        let reportText = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Two records checked.", "Two records checked.")
        ).firstMatch
        XCTAssertTrue(reportText.waitForExistence(timeout: 8))
        capture("Session Report date and Markdown")
        backFromSessionDetails(in: app)

        choose("Timelines")
        XCTAssertTrue(app.staticTexts["Initial decision"].waitForExistence(timeout: 8))
        capture("Timeline with Jump to chat")
        app.buttons["timeline-jump-0"].tap()
        let target = chatRows(app, containing: "Timeline source prompt in older history").firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 12))
        XCTAssertTrue(target.isHittable)
        capture("Timeline jumps to the older matching user prompt")
        let anchorY = target.frame.minY
        choose("Report")
        backFromSessionDetails(in: app)
        XCTAssertTrue(target.isHittable)
        XCTAssertEqual(target.frame.minY, anchorY, accuracy: 10,
                       "Backing out of details must leave the transcript at the same message and offset.")
    }

    @MainActor
    func testSessionDetailsSwipesSettleOnWholePages() throws {
        let app = try openChat("insights", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000094")
        app.buttons["fixed-chat-title"].tap()
        let tabs = app.segmentedControls["session-detail-pages"]
        let sideInfo = app.buttons["session-detail-tab-chat"]
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 8))
        let hasSideTabs = sideInfo.exists
        XCTAssertEqual(tabs.exists, !hasSideTabs, "Do not duplicate switches in the side rail and header.")
        let detailBar = app.navigationBars["Details"]
        let pager = app.scrollViews["session-detail-pager"]
        var area = pager.exists ? pager.frame : detailBar.frame
        if hasSideTabs {
            // Exclude the system rail from the simulated touch area.
            area.size.width = min(area.maxX, sideInfo.frame.minX - 14) - area.minX
        }
        let y = pager.exists ? area.minY + area.height * 0.43 : min(app.frame.maxY - 90, area.maxY + app.frame.height * 0.49)
        func drag(from: CGFloat, to: CGFloat, velocity: XCUIGestureVelocity) {
            func point(_ x: CGFloat) -> XCUICoordinate {
                app.coordinate(withNormalizedOffset: .zero).withOffset(
                    CGVector(dx: area.minX + area.width * x - app.frame.minX, dy: y - app.frame.minY))
            }
            point(from).press(forDuration: 0.05, thenDragTo: point(to), withVelocity: velocity, thenHoldForDuration: 0.08)
        }
        func waitForPage(_ title: String) {
            waitUntil("Swipe should settle on \(title), with that label selected.") {
                guard app.navigationBars[title].exists else { return false }
                if hasSideTabs {
                    switch title {
                    case "Details": return app.staticTexts["Session information"].isHittable
                    case "Memory":
                        return app.staticTexts["These notes are shared by sessions in this project."].isHittable ||
                               app.staticTexts["Loading Memory…"].isHittable
                    case "Timelines":
                        return app.staticTexts["Initial decision"].isHittable ||
                               app.staticTexts["Loading Timeline…"].isHittable
                    default:
                        return app.buttons["session-report-date"].isHittable ||
                               app.staticTexts["Loading Report…"].isHittable
                    }
                }
                return app.buttons[title].isSelected
            }
        }
        drag(from: 0.61, to: 0.48, velocity: .slow)
        waitForPage("Details")

        drag(from: 0.86, to: 0.11, velocity: .slow)
        waitForPage("Memory")
        drag(from: 0.84, to: 0.13, velocity: .fast)
        drag(from: 0.13, to: 0.84, velocity: .fast)
        waitForPage("Memory")
        let memoryRow = app.buttons["session-memory-file-review.md"]
        XCTAssertTrue(memoryRow.waitForExistence(timeout: 10))
        let memoryX = memoryRow.frame.minX

        drag(from: 0.86, to: 0.11, velocity: .slow)
        waitForPage("Timelines")
        XCTAssertTrue(app.staticTexts["Initial decision"].waitForExistence(timeout: 10))
        drag(from: 0.86, to: 0.11, velocity: .slow)
        waitForPage("Report")
        XCTAssertTrue(app.descendants(matching: .any)["session-report-calendar"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Memory"].tap()
        waitForPage("Memory")
        let initialGeometry = NSPredicate { _, _ in
            memoryRow.exists && abs(memoryRow.frame.minX - memoryX) <= 2
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: initialGeometry, object: nil)], timeout: 6),
                       .completed, "Returning to Memory should align the whole page to the same edge.")
        capture("Session details after rapid horizontal paging")
        backFromSessionDetails(in: app)
    }

    @MainActor
    func testSessionFilesPreviewsCSVTSVJSONAndImage() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad)
        app.buttons["fixed-chat-title"].tap()
        let files = app.buttons["Files"]
        XCTAssertTrue(files.waitForExistence(timeout: 8), app.debugDescription)
        files.tap()
        XCTAssertTrue(app.navigationBars["Files"].waitForExistence(timeout: 8))
        let browser = app.descendants(matching: .any)["chat-session-workspace-files"].firstMatch
        XCTAssertTrue(browser.waitForExistence(timeout: 8))

        func open(_ path: String) {
            let row = app.buttons["workspace-file-" + path]
            XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
            row.tap()
        }
        func returnToFiles(_ name: String) {
            let bar = app.navigationBars[name]
            XCTAssertTrue(bar.waitForExistence(timeout: 8))
            let back = app.buttons["BackButton"]
            if back.exists { back.tap() } else { bar.buttons.firstMatch.tap() }
            XCTAssertTrue(browser.waitForExistence(timeout: 8))
        }

        open("./data/summary.csv")
        XCTAssertTrue(app.staticTexts["Category"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["North, West"].exists)
        XCTAssertTrue(app.staticTexts["12"].exists)
        capture("CSV columns and a quoted cell")
        returnToFiles("summary.csv")

        open("./data/checkpoints.tsv")
        XCTAssertTrue(app.staticTexts["Step"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Preparation"].exists)
        XCTAssertTrue(app.staticTexts["Ready"].exists)
        capture("TSV columns")
        returnToFiles("checkpoints.tsv")

        open("./data/settings.json")
        let json = app.staticTexts["workspace-text-preview"]
        XCTAssertTrue(json.waitForExistence(timeout: 8))
        XCTAssertTrue(json.label.contains("Fixture JSON"))
        returnToFiles("settings.json")

        open("./images/tm-workspace-confirmed-pixel.png")
        XCTAssertTrue(app.images["workspace-image-preview"].waitForExistence(timeout: 8))
        let save = app.buttons["workspace-file-save"]
        XCTAssertTrue(save.exists && save.isEnabled)
        save.tap()
        let systemSave = app.buttons["DOCPicker.actionButton"]
        // Wait for the out-of-process document picker to publish its AX tree.
        XCTAssertTrue(systemSave.waitForExistence(timeout: 22), app.debugDescription)
        if UIDevice.current.userInterfaceIdiom == .pad {
            let filename = app.textFields["DOCPicker.filenameTextField"]
            XCTAssertEqual(filename.value as? String, "tm-workspace-confirmed-pixel")
        }
        capture("Native Save to Files picker")
        systemSave.tap()
        XCTAssertTrue(app.descendants(matching: .any)["workspace-file-exported"].firstMatch.waitForExistence(timeout: 18),
                      app.debugDescription)
    }

    @MainActor
    func testReportUsesCalendarAndOpensChosenDate() throws {
        let app = try openChat("insights", landscape: UIDevice.current.userInterfaceIdiom == .pad)
        app.buttons["fixed-chat-title"].tap()
        app.buttons["Report"].tap()
        let date = app.buttons["session-report-date"]
        let calendar = app.descendants(matching: .any)["session-report-calendar"].firstMatch
        XCTAssertTrue(calendar.waitForExistence(timeout: 8), "Report opens on the date calendar.")
        XCTAssertTrue(app.navigationBars["Report"].exists)
        XCTAssertFalse(app.staticTexts["Daily review"].exists, "Do not open today's report automatically.")
        XCTAssertTrue(app.staticTexts["Dates with a report"].exists)
        capture("Report dates in the native calendar")
        chooseReportDay("14", in: app)
        XCTAssertTrue(calendar.waitForNonExistence(timeout: 8))
        XCTAssertEqual(date.value as? String, "2026-12-14")
        XCTAssertTrue(app.staticTexts["No report generated for this date"].waitForExistence(timeout: 8))
        date.tap()
        XCTAssertTrue(calendar.waitForExistence(timeout: 8))
        chooseReportDay("15", in: app)
        XCTAssertTrue(app.staticTexts["Daily review"].waitForExistence(timeout: 8))
        XCTAssertEqual(date.value as? String, "2026-12-15")
        backFromSessionDetails(in: app)
    }

    @MainActor
    private func chooseReportDay(_ number: String, in app: XCUIApplication) {
        let calendar = app.descendants(matching: .any)["session-report-calendar"].firstMatch
        XCTAssertTrue(calendar.waitForExistence(timeout: 10))
        let pattern = "^" + number + "$|.*December " + number + ".*|.*" + number + " December.*"
        let day = calendar.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES[c] %@", pattern)).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 8), app.debugDescription)
        day.tap()
    }

    @MainActor
    func testMessageMenuLetsMeQuoteWithoutSendingAndOpenAskComposer() throws {
        let app = try openChat()
        let row = chatRows(app, containing: "Ready for a message").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1)
        for title in ["Pin", "Fork as new session", "Fork to Ask", "Fork as subagent",
                      "Prepend to Notes", "Create a Note", "Copy", "Quote to input", "Copy link"] {
            XCTAssertTrue(app.buttons[title].exists, title)
        }
        capture("Native message actions")
        app.buttons["Quote to input"].tap()
        let editor = app.textViews["chat-composer"]
        XCTAssertTrue((editor.value as? String)?.hasPrefix("> Ready for a message") == true)
        XCTAssertFalse(chatRows(app, containing: "> Ready for a message").matching(NSPredicate(format: "label BEGINSWITH 'You'")).firstMatch.exists)
        row.press(forDuration: 1)
        app.buttons["Fork to Ask"].tap()
        XCTAssertTrue(app.navigationBars["Fork to Ask"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["message-fork-send"].exists)
        XCTAssertFalse(app.buttons["message-fork-send"].isEnabled, "Opening the branch composer must not dispatch anything.")
    }

    @MainActor
    func testForkAskRecoversFromRemoteExecutorWithoutLosingDraft() throws {
        // The fixture server selects this scenario by suffix; a fresh prefix
        // prevents the prior device run from retaining the Local override.
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000000193"
        let app = try openChat("fork-recovery", fixture: fixture)
        let row = chatRows(app, containing: "Ready for a message").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1)
        app.buttons["Fork to Ask"].tap()
        let prompt = app.descendants(matching: .any)["message-fork-prompt"].firstMatch
        let send = app.buttons["message-fork-send"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        prompt.tap()
        prompt.typeText("Why?")
        XCTAssertTrue(send.isEnabled)
        send.tap()
        let local = app.buttons["message-fork-use-local"]
        XCTAssertTrue(local.waitForExistence(timeout: 10))
        XCTAssertEqual(prompt.value as? String, "Why?")
        XCTAssertFalse(send.isEnabled, "No automatic retry or session configuration change.")
        local.tap()
        let confirmed = app.buttons["Use Local"]
        XCTAssertTrue(confirmed.waitForExistence(timeout: 8))
        confirmed.tap()
        waitUntil("The explicitly confirmed local setting permits retry.") { send.isEnabled }
        XCTAssertEqual(prompt.value as? String, "Why?")
        send.tap()
        XCTAssertTrue(app.staticTexts["Independent answer fixture"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testForkAskActionTracksDraftWithoutFocusChange() throws {
        let app = try openChat()
        let row = chatRows(app, containing: "Ready for a message").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1)
        app.buttons["Fork to Ask"].tap()
        let prompt = app.descendants(matching: .any)["message-fork-prompt"].firstMatch
        let send = app.buttons["message-fork-send"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled)
        prompt.tap()
        prompt.typeText(" ")
        XCTAssertFalse(send.isEnabled, "Whitespace is not a question.")
        prompt.typeText("Why")
        XCTAssertTrue(send.isEnabled, "A committed question enables the action before leaving the editor.")
        XCTAssertTrue(send.isHittable)
        prompt.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        XCTAssertEqual((prompt.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), "")
        // The iPad AX toolbar snapshot can lag one render after a burst of
        // backspaces. Require an updated disabled state without blur or submit.
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: send)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 2), .completed,
                       "Clearing the question disables the action again.")
        prompt.typeText("Test")
        XCTAssertTrue(send.isEnabled)
        XCTAssertFalse(app.staticTexts["Independent answer fixture"].exists, "Editing alone must not dispatch a fork.")
    }

    @MainActor
    func testStartSubagentIsOutsideFormAndEnabledOnlyWithTask() throws {
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let app = try openChat(landscape: pad)
        let row = chatRows(app, containing: "Ready for a message").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1)
        app.buttons["Fork as subagent"].tap()
        let start = app.buttons["message-fork-send"]
        let task = app.descendants(matching: .any)["message-fork-prompt"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        XCTAssertTrue(task.waitForExistence(timeout: 8))
        XCTAssertEqual(start.label, "Start subagent")
        XCTAssertFalse(start.isEnabled)
        // Ordinary iPhone and iPad use the horizontal toolbar. Duo outer
        // display uses the vertical rail at the trailing edge. Both must
        // keep the action out of the editable form.
        XCTAssertTrue(start.frame.maxY < task.frame.minY || start.frame.minX >= task.frame.maxX,
                      "The primary action must be above or beside the form, not inside it.")
        task.tap()
        task.typeText("Fixture task, do not send")
        XCTAssertTrue(start.isEnabled)
        XCTAssertTrue(start.isHittable)
        capture("Start subagent in the native toolbar")
    }

    @MainActor
    func testChatShowsRecordedModelAndTimeInsteadOfAssistantLabel() throws {
        let app = try openChat()
        let row = chatRows(app, containing: "Ready for a message").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let label = row.label
        XCTAssertTrue(label.contains("previous-model"), label)
        XCTAssertFalse(label.contains("Assistant"), label)
        XCTAssertFalse(label.contains("orbit"), label)
        XCTAssertTrue(label.contains("14"), label)
        capture("Recorded model and message time in the bubble footer")
    }

    @MainActor
    func testMessageMenuSelectsPartOfBubbleInNativeTextView() throws {
        let app = try openChat()
        let row = chatRows(app, containing: "Ready for a message").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1)
        let select = app.buttons["Select text"]
        XCTAssertTrue(select.waitForExistence(timeout: 8))
        select.tap()
        let text = app.textViews["chat-message-selection"]
        XCTAssertTrue(text.waitForExistence(timeout: 8))
        XCTAssertEqual(text.value as? String, "Ready for a message")
        let firstWord = text.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 34, dy: 18))
        firstWord.press(forDuration: 0.8)
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Copy")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["chat-message-copy"].exists)
        capture("Native partial text selection from a message")
        copy.tap()
    }

    @MainActor
    func testSessionListMenuOffersSafePreviewAndConfirmedMaintenance() throws {
        let app = try openChat(landscape: UIDevice.current.userInterfaceIdiom == .pad)
        let row = app.buttons["chat-session-sample"]
        if !row.exists || !row.isHittable {
            let back = app.buttons["BackButton"]
            if back.exists { back.tap() }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1)
        let preview = app.buttons["chat-session-action-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["chat-session-action-fork"].exists)
        XCTAssertTrue(app.buttons["chat-session-action-files"].exists)
        XCTAssertTrue(app.buttons["chat-session-action-delete"].exists)
        XCTAssertFalse(app.buttons["Open in Gather View"].exists)
        preview.tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat-session-history-preview"].firstMatch.waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat-session-list"].firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor
    func testDuoBookPlacesSessionListAndChatOnOppositeHalvesWithoutGroups() throws {
        let app = try openChat(landscape: true, duoBook: true)
        let list = app.descendants(matching: .any)["chat-session-list"].firstMatch
        let history = app.scrollViews["chat-history"]
        waitUntil("The list should end at the hinge, with chat on its right.") {
            let midX = app.windows.firstMatch.frame.midX
            return list.exists && history.exists && app.textViews["chat-composer"].isHittable
                && abs(list.frame.maxX - midX) <= 3
                && abs(history.frame.minX - midX) <= 3
        }
        XCTAssertFalse(app.buttons["chat-scope-all"].isHittable)
        capture("Duo book layout: list and conversation meet at the center")
        app.buttons["chat-book-groups-toggle"].tap()
        XCTAssertTrue(app.buttons["chat-scope-all"].waitForExistence(timeout: 8))
        app.buttons["chat-scope-all"].tap()
        XCTAssertTrue(app.buttons["chat-session-sample"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.textViews["chat-composer"].isHittable)
        XCTAssertEqual(list.frame.maxX, app.windows.firstMatch.frame.midX, accuracy: 3)
    }

    @MainActor
    func testSessionDetailsUsesTheSameBottomEdgeAsSidebar() throws {
        let app = try openChat("sample", landscape: UIDevice.current.userInterfaceIdiom == .pad)
        let sidebar = app.descendants(matching: .any)["chat-session-list"].firstMatch
        XCTAssertTrue(sidebar.waitForExistence(timeout: 8), "This check needs a split view.")
        app.buttons["fixed-chat-title"].tap()
        let details = app.collectionViews.containing(.staticText, identifier: "Session information").firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 10), app.debugDescription)
        capture("Expanded Duo: session details and sidebar share the bottom edge")
        XCTAssertEqual(details.frame.maxY, sidebar.frame.maxY, accuracy: 3,
                       "The right panel must not stop short of the left list.")
    }

    @MainActor
    func testWideSessionDetailsUsesOneCanvasUnderSegments() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        // The screenshot stores a portrait pixel buffer with a landscape
        // orientation tag. Normalize it before sampling window coordinates.
        func orientedImage(_ shot: XCUIScreenshot) throws -> CGImage {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(shot.pngRepresentation as CFData, nil))
            let size = try XCTUnwrap(shot.image.cgImage)
            return try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height)
            ] as CFDictionary))
        }

        let app = try openChat("sample", landscape: true)
        let sideTab = app.buttons["workspace-side-tab-chats"]
        XCTAssertTrue(sideTab.waitForExistence(timeout: 8))
        let transcriptImage = try orientedImage(XCUIScreen.main.screenshot())
        app.buttons["fixed-chat-title"].tap()
        let segments = app.segmentedControls["session-detail-pages"]
        XCTAssertTrue(segments.waitForExistence(timeout: 8))
        let details = app.collectionViews.containing(.staticText, identifier: "Session information").firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        let shot = XCUIScreen.main.screenshot()
        let image = try orientedImage(shot)
        let window = app.windows.firstMatch.frame
        let x = min(segments.frame.minX - 12, details.frame.minX + 9)
        XCTAssertGreaterThan(x, window.midX * 0.45)
        let header = CGPoint(x: x, y: segments.frame.midY)
        let body = CGPoint(x: x, y: details.frame.minY + 6)

        func sample(_ point: CGPoint, in image: CGImage) throws -> [UInt8] {
            let scaleX = CGFloat(image.width) / window.width
            let scaleY = CGFloat(image.height) / window.height
            let crop = CGRect(x: ((point.x - window.minX) * scaleX).rounded(),
                              y: ((point.y - window.minY) * scaleY).rounded(),
                              width: 1, height: 1)
            let pixel = try XCTUnwrap(image.cropping(to: crop))
            var rgba = [UInt8](repeating: 0, count: 4)
            let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
                guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                              bitsPerComponent: 8, bytesPerRow: 4, space: rgb,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return true
            }
            XCTAssertTrue(drawn)
            return rgba
        }
        func colorDifference(_ a: [UInt8], _ b: [UInt8]) -> Int {
            zip(a.prefix(3), b.prefix(3)).map { pair in abs(Int(pair.0) - Int(pair.1)) }.max() ?? 0
        }
        let top = try sample(header, in: image)
        let bottom = try sample(body, in: image)
        // Sample fixed window gutters, well clear of the rail's icon frame
        // and toolbar. An AX button frame can move during the navigation push.
        let railPoint = CGPoint(x: window.maxX - 28, y: window.minY + window.height * 0.42)
        let paneEdge = CGPoint(x: window.maxX - 88, y: railPoint.y)
        let rail = try sample(railPoint, in: image)
        let pane = try sample(paneEdge, in: image)
        let originalRail = try sample(railPoint, in: transcriptImage)
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "Session Details shared canvas"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertLessThanOrEqual(colorDifference(top, bottom), 3, "Header and body must share one canvas.")
        XCTAssertLessThanOrEqual(colorDifference(rail, pane), 3,
                                 "No strip between the reading pane and right rail. RGB: \(rail), \(pane)")
        XCTAssertGreaterThan(colorDifference(originalRail, rail), 3,
                             "The rail switches surface when entering grouped details.")
        backFromSessionDetails(in: app)
        XCTAssertTrue(app.textViews["chat-composer"].waitForExistence(timeout: 8))
        let returned = try orientedImage(XCUIScreen.main.screenshot())
        let restoredRail = try sample(railPoint, in: returned)
        XCTAssertLessThanOrEqual(colorDifference(restoredRail, originalRail), 3,
                                 "Going back restores the original reading surface to the rail.")
    }

    @MainActor
    func testFoldedBlocksExpandDownwardFromExactTail() throws {
        let app = try openChat("fold-anchor", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000378", needsLive: false)
        let thinking = app.staticTexts["chat-thinking-toggle"].firstMatch
        let tool = app.staticTexts["Bash"].firstMatch
        let latest = chatRows(app, containing: "Fold anchor latest").firstMatch
        let jump = app.buttons["chat-jump-to-latest"]
        let editor = app.textViews["chat-composer"]
        let rail = app.buttons["composer-mode"]
        waitUntil("The fixture must start exactly at the visible transcript tail.") {
            latest.exists && thinking.exists && tool.exists && rail.exists
                 && thinking.frame.minY > 50 && tool.frame.maxY < rail.frame.minY
                 && latest.frame.maxY < rail.frame.minY && !jump.exists
        }
        let initialEditor = editor.frame.minY
        let thinkingY = thinking.frame.minY
        thinking.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        let reasoning = chatRows(app, containing: "Folded reasoning line 01").firstMatch
        waitUntil("A manual expansion reveals the new lower content without moving the tapped header.") {
            reasoning.exists && jump.isHittable && thinking.exists && abs(thinking.frame.minY - thinkingY) <= 6
        }
        XCTAssertGreaterThan(reasoning.frame.minY, thinking.frame.minY)
        XCTAssertEqual(editor.frame.minY, initialEditor, accuracy: 2)
        XCTAssertEqual(thinking.frame.minY, thinkingY, accuracy: 6)
        capture("Thinking disclosure grows downwards at the transcript tail")
        thinking.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        waitUntil("Folding back to the tail hides the return arrow.") { !reasoning.exists && latest.exists && latest.frame.minY > 50 && latest.frame.maxY < rail.frame.minY && !jump.exists }

        let toolY = tool.frame.minY
        tool.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let output = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Folded output line 01")).firstMatch
        waitUntil("The native tool disclosure also grows downward and shows the return arrow.") {
            output.exists && jump.isHittable && tool.exists && abs(tool.frame.minY - toolY) <= 8
        }
        XCTAssertEqual(editor.frame.minY, initialEditor, accuracy: 2)
        XCTAssertEqual(tool.frame.minY, toolY, accuracy: 8)
        capture("Tool disclosure grows downwards at the transcript tail")
        jump.tap()
        waitUntil("Explicit return to latest restores the normal bottom anchor.") {
            latest.exists && latest.frame.minY > 50 && latest.frame.maxY < rail.frame.minY && !jump.exists
        }
    }

    @MainActor
    func testThinkingHistoryIsCollapsedAndRedactedBlocksStayHidden() throws {
        let app = try openChat("tool-records")
        let toggle = app.descendants(matching: .any)["chat-thinking-toggle"].firstMatch
        for _ in 0..<4 where !toggle.exists || !toggle.isHittable { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        let thought = app.staticTexts["Public fixture reasoning summary."]
        XCTAssertFalse(thought.exists, "History starts with Thinking collapsed.")
        toggle.tap()
        XCTAssertTrue(thought.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Not a public block"].exists)
        capture("Public Thinking expanded in transcript")
        toggle.tap()
        XCTAssertTrue(thought.waitForNonExistence(timeout: 8))
    }

    @MainActor
    func testLostSendResponseReconcilesWithoutResending() throws {
        let app = try openChat()
        let editor = app.textViews["chat-composer"]
        let prompt = "fixture accepted before response was lost"
        editor.tap()
        editor.typeText(prompt)
        app.buttons["chat-send"].tap()
        let row = chatRows(app, containing: prompt)
        XCTAssertTrue(row.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(row.count, 1)
        XCTAssertFalse(app.buttons["chat-resend"].exists)
        XCTAssertFalse(app.staticTexts["Delivery not confirmed."].exists)
    }

    @MainActor
    func testRunnerRetryShowsAttemptAndClearsWhenReplyLands() throws {
        let app = try openChat()
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("fixture server retry")
        app.buttons["chat-send"].tap()
        let status = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@", "Retrying (429) · 2/10", "Retrying (429) · 2/10"
        )).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        capture("Server retry status and countdown")
        XCTAssertTrue(chatRows(app, containing: "Runner retry finished").firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(status.waitForNonExistence(timeout: 6))
    }

    @MainActor
    func testChatTitleCapsuleRemainsAfterClearTopEdge() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000056"
        let app = try openChat("scroll-stress", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture, needsLive: false)
        let capsule = app.buttons["fixed-chat-title"].firstMatch
        XCTAssertTrue(capsule.waitForExistence(timeout: 10))
        let newest = app.descendants(matching: .any).matching(identifier: "chat-turn-stress-100").firstMatch
        waitUntil("Title and the chat must show together.") { capsule.isHittable && newest.isHittable }
        capture("Chat title capsule with clear surrounding content")
    }

    @MainActor
    func testChatPhotoOnlyHistoryAndUploadShowNativePreviews() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000051"
        let app = try openChat("image-chat", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture,
                               attachmentFixture: true, needsLive: false, fixturePort: 18479)
        let received = app.descendants(matching: .any).matching(identifier: "chat-turn-inline-reply-photo").firstMatch
        let photo = received.buttons["chat-photo"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 12))
        photo.tap()
        let full = app.images["chat-photo-full-rendered"].firstMatch
        XCTAssertTrue(full.waitForExistence(timeout: 8))
        app.buttons["Done"].firstMatch.tap()
        app.buttons["composer-attach"].tap()
        app.buttons["Files on this device"].firstMatch.tap()
        XCTAssertTrue(app.buttons["composer-remove-attachment"].firstMatch.waitForExistence(timeout: 10))
        let send = app.buttons["chat-send"].firstMatch
        XCTAssertTrue(send.isEnabled)
        send.tap()
        waitUntil("Sending an image without text must leave a second in-chat image.") {
            app.buttons.matching(identifier: "chat-photo").count == 2 &&
            !app.buttons["composer-remove-attachment"].exists
        }
        let sent = app.buttons.matching(identifier: "chat-photo").element(boundBy: 1)
        sent.tap()
        XCTAssertTrue(full.waitForExistence(timeout: 10))
        capture("Native viewer for a sent chat image")
    }

    @MainActor
    func testTodoConcurrencyRequiresExplicitSave() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a local test fixture.")
        #else
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18479"
        app.launch()
        addTeardownBlock { @MainActor in
            if (self.testRun?.failureCount ?? 0) > 0 {
                let tree = XCTAttachment(string: app.debugDescription)
                tree.lifetime = .keepAlways
                self.add(tree)
                self.capture("Native Todo concurrency failure")
            }
        }
        let more = wide ? app.buttons["workspace-side-tab-more"].firstMatch : app.tabBars.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        let todos = app.buttons["more-module-todos"].firstMatch
        XCTAssertTrue(todos.waitForExistence(timeout: 10))
        todos.tap()
        let settings = app.buttons["todo-settings"].firstMatch
        if !settings.isHittable {
            let overflow = app.buttons["More Options"].firstMatch
            if overflow.exists { overflow.tap() }
        }
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let stepper = app.steppers["todo-concurrency-stepper"].firstMatch
        XCTAssertTrue(stepper.waitForExistence(timeout: 10))
        let save = app.buttons["todo-concurrency-save"].firstMatch
        XCTAssertFalse(save.isEnabled)
        stepper.buttons["todo-concurrency-stepper-Increment"].tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.alerts["Change server concurrency?"].waitForExistence(timeout: 5))
        app.alerts.buttons["Apply"].tap()
        waitUntil("Save must show the new server limit.") {
            !save.isEnabled && app.staticTexts["todo-concurrency-current"].label.contains("3")
        }
        capture("Native Todo concurrency settings saved")
        #endif
    }

    @MainActor
    func testTodoEditsBriefAndReceivesQuestionAnswer() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a local test fixture.")
        #else
        let fixture = UUID().uuidString
        let port = UInt16(18478)
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = fixture
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = String(port)
        app.launch()
        addTeardownBlock { @MainActor in
            if (self.testRun?.failureCount ?? 0) > 0 {
                let tree = XCTAttachment(string: app.debugDescription)
                tree.lifetime = .keepAlways
                self.add(tree)
                self.capture("Native Todo editing and discussion failure")
            }
        }
        let more = wide ? app.buttons["workspace-side-tab-more"].firstMatch : app.tabBars.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        let todos = app.buttons["more-module-todos"].firstMatch
        XCTAssertTrue(todos.waitForExistence(timeout: 10))
        todos.tap()
        let row = app.buttons["workspace-item-todo-waiting"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let edit = app.buttons["todo-edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 12))
        waitUntil("Detail must finish loading before editing.") { edit.isEnabled && edit.isHittable }
        edit.tap()
        let title = app.textFields["Title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        let previous = title.value as? String ?? ""
        title.tap()
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count) + "Revised todo")
        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()
        XCTAssertTrue(app.staticTexts["Revised todo"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Waiting User"].firstMatch.exists)
        let ask = app.buttons["todo-ask-question"].firstMatch
        if !ask.isHittable { app.swipeUp() }
        waitUntil("Discussion must load before asking.") { ask.isEnabled && ask.isHittable }
        ask.tap()
        let input = app.descendants(matching: .any).matching(identifier: "todo-question-input").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText("What is next?")
        app.buttons["todo-question-send"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Queued"].firstMatch.waitForExistence(timeout: 12))
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/test-\(fixture)/api/todos/todo-waiting/fixture-answer"))
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        let state = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(state?["answered"] as? Int, 1)
        XCTAssertTrue(app.staticTexts["The fixture confirmed the next step."].firstMatch.waitForExistence(timeout: 14))
        capture("Native Todo discussion with an answered question")
        try await verifyTodoTidyFlow(in: app, fixture: fixture, port: port)
        #endif
    }

    @MainActor
    func testTodoDiscussionSummaryFromExistingAnswers() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a local fixture.")
        #else
        let fixture = "00000000-0000-4000-8000-000000000102"
        let port = UInt16(18478)
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = fixture
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = String(port)
        app.launch()
        let more = wide ? app.buttons["workspace-side-tab-more"].firstMatch : app.tabBars.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        let todos = app.buttons["more-module-todos"].firstMatch
        XCTAssertTrue(todos.waitForExistence(timeout: 10))
        todos.tap()
        let row = app.buttons["workspace-item-todo-waiting"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let answer = app.staticTexts["The fixture confirmed the next step."].firstMatch
        for _ in 0..<3 where !answer.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
        try await verifyTodoTidyFlow(in: app, fixture: fixture, port: port)
        capture("Todo discussion summary on wide layout")
        #endif
    }

    @MainActor private func verifyTodoTidyFlow(in app: XCUIApplication, fixture: String, port: UInt16) async throws {
        let tidy = app.buttons["todo-discussion-tidy"].firstMatch
        for _ in 0..<4 where !tidy.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(tidy.isHittable)
        tidy.tap()
        let generate = app.buttons["Generate summary"].firstMatch
        XCTAssertTrue(generate.waitForExistence(timeout: 10))

        let countURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/test-\(fixture)/api/todos/todo-waiting/fixture-tidy-count"))
        var countRequest = URLRequest(url: countURL)
        countRequest.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
        func tidyCount() async throws -> Int? {
            let (countData, _) = try await URLSession.shared.data(for: countRequest)
            let value = try JSONSerialization.jsonObject(with: countData) as? [String: Int]
            return value?["count"]
        }
        let countBeforeConfirm = try await tidyCount()
        XCTAssertEqual(countBeforeConfirm, 0)
        generate.tap()
        XCTAssertTrue(app.navigationBars["Discussion summary"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Fixture discussion consolidated.")).firstMatch.waitForExistence(timeout: 10))
        app.buttons["Close"].firstMatch.tap()
        let saved = app.buttons["todo-discussion-summary-open"].firstMatch
        for _ in 0..<4 where !saved.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(saved.isHittable)
        saved.tap()
        XCTAssertTrue(app.navigationBars["Discussion summary"].waitForExistence(timeout: 12))
        let countAfterReading = try await tidyCount()
        XCTAssertEqual(countAfterReading, 1, "Reopening a summary must not charge for another generation.")
    }

    @MainActor
    func testTodoLifecycleRequiresConfirmationAndReadsNewStatus() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a local fixture.")
        #else
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18478"
        app.launch()
        let more = wide ? app.buttons["workspace-side-tab-more"].firstMatch : app.tabBars.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 12))
        more.tap()
        let todos = app.buttons["more-module-todos"].firstMatch
        XCTAssertTrue(todos.waitForExistence(timeout: 10))
        todos.tap()
        let row = app.buttons["workspace-item-todo-waiting"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let resume = app.buttons["todo-resume"].firstMatch
        for _ in 0..<3 where !resume.isHittable { app.swipeUp(velocity: .slow) }
        waitUntil("The stopped todo must load before resuming.") { resume.isEnabled && resume.isHittable }
        resume.tap()
        let confirmResume = app.buttons["Confirm resume"].firstMatch
        XCTAssertTrue(confirmResume.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["todo-cancel"].exists)
        confirmResume.tap()

        let stop = app.buttons["todo-cancel"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        for _ in 0..<3 where !stop.isHittable { app.swipeUp(velocity: .slow) }
        stop.tap()
        let confirmCancellation = app.buttons["Confirm cancellation"].firstMatch
        XCTAssertTrue(confirmCancellation.waitForExistence(timeout: 8))
        XCTAssertFalse(resume.exists)
        confirmCancellation.tap()
        XCTAssertTrue(app.staticTexts["Server status: Cancelled"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(resume.exists)
        XCTAssertFalse(stop.exists)
        #endif
    }

    @MainActor
    func testNativeBulkArchiveMixedResults() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses synthetic local task records.")
        #else
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18480"
        app.launch()
        let tab = wide ? app.buttons["workspace-side-tab-tasks"].firstMatch : app.tabBars.buttons["Tasks"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 12))
        tab.tap()
        let select = app.buttons["tasks-bulk-select"].firstMatch
        XCTAssertTrue(select.waitForExistence(timeout: 10))
        select.tap()
        let active = app.buttons["workspace-bulk-item-bulk-running"].firstMatch
        XCTAssertTrue(active.waitForExistence(timeout: 8))
        XCTAssertFalse(active.isEnabled)
        for id in ["bulk-safe", "bulk-changed", "bulk-lost"] {
            let row = app.buttons["workspace-bulk-item-" + id].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8))
            for _ in 0..<3 where !row.isHittable { app.swipeUp(velocity: .slow) }
            row.tap()
        }
        let action = app.buttons["tasks-bulk-action"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        action.tap()
        let confirm = app.buttons["tasks-bulk-confirm"].firstMatch
        if confirm.waitForExistence(timeout: 4) {
            confirm.tap()
        } else {
            let command = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Archive", "tasks-bulk-action")).firstMatch
            XCTAssertTrue(command.waitForExistence(timeout: 5), app.debugDescription)
            command.tap()
        }
        let results = app.navigationBars["Archive Results"].firstMatch
        XCTAssertTrue(results.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Archived"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Record changed since selection. Review it again."].firstMatch.exists)
        let check = app.buttons["tasks-bulk-check-bulk-lost"].firstMatch
        for _ in 0..<4 where !check.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(check.isHittable, app.debugDescription)
        check.tap()
        XCTAssertTrue(app.staticTexts["Server status: archived."].firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Status checked"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        capture("Native mixed archive results, exact record identifiers and verified current status")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["workspace-item-bulk-changed"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["workspace-item-bulk-running"].firstMatch.exists)
        XCTAssertFalse(app.buttons["workspace-item-bulk-safe"].firstMatch.exists)
        XCTAssertFalse(app.buttons["workspace-item-bulk-lost"].firstMatch.exists)
        #endif
    }

    @MainActor
    func testArchiveAndRestoreTaskThroughArchivedList() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a local test fixture.")
        #else
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18477"
        app.launch()
        let tab = wide ? app.buttons["workspace-side-tab-tasks"].firstMatch : app.tabBars.buttons["Tasks"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 12))
        tab.tap()
        let job = app.buttons["workspace-item-job-working"].firstMatch
        XCTAssertTrue(job.waitForExistence(timeout: 10))
        job.tap()
        let archive = app.buttons["task-toggle-archive"].firstMatch
        XCTAssertTrue(archive.waitForExistence(timeout: 8))
        if !archive.isHittable { app.swipeUp() }
        archive.tap()
        let confirm = app.alerts["Archive this task?"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        confirm.buttons["Cancel"].tap()
        XCTAssertFalse(app.staticTexts["task-archived-label"].exists)
        archive.tap()
        confirm.buttons["Archive"].tap()
        XCTAssertTrue(app.staticTexts["Task archived."].firstMatch.waitForExistence(timeout: 8))
        if !wide { app.navigationBars.firstMatch.buttons.firstMatch.tap() }
        XCTAssertFalse(job.exists)
        func openScope(_ label: String) {
            let option = app.descendants(matching: .any).matching(identifier: "tasks-toggle-archive").firstMatch
            if option.exists && option.isHittable {
                option.tap()
            } else {
                let settings = app.navigationBars["Tasks"].firstMatch
                let ellipsis = settings.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "More")).firstMatch
                if ellipsis.exists { ellipsis.tap() } else { settings.buttons.allElementsBoundByIndex.last?.tap() }
                let command = app.descendants(matching: .any).matching(identifier: label).firstMatch
                XCTAssertTrue(command.waitForExistence(timeout: 5), app.debugDescription)
                command.tap()
            }
        }
        openScope("Show archived tasks")
        XCTAssertTrue(app.staticTexts["tasks-archive-scope"].firstMatch.waitForExistence(timeout: 6)
                      || app.descendants(matching: .any)["tasks-archive-scope"].firstMatch.exists)
        XCTAssertTrue(job.waitForExistence(timeout: 8))
        job.tap()
        XCTAssertTrue(app.descendants(matching: .any)["task-archived-label"].firstMatch.waitForExistence(timeout: 8))
        capture("Archived task preserves status and its logs")
        XCTAssertTrue(archive.waitForExistence(timeout: 8))
        if !archive.isHittable { app.swipeUp() }
        archive.tap()
        let restore = app.alerts["Restore this task?"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 6))
        restore.buttons["Restore"].tap()
        XCTAssertTrue(app.staticTexts["Task restored."].firstMatch.waitForExistence(timeout: 8))
        if !wide { app.navigationBars.firstMatch.buttons.firstMatch.tap() }
        XCTAssertFalse(job.exists)
        openScope("Show main list")
        XCTAssertTrue(job.waitForExistence(timeout: 8))
        #endif
    }

    @MainActor
    func testTaskFeedbackWaitsForServerAcknowledgment() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a local test fixture.")
        #else
        let fixture = UUID().uuidString
        let port = UInt16(18477)
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = fixture
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = String(port)
        app.launch()
        addTeardownBlock { @MainActor in
            if (self.testRun?.failureCount ?? 0) > 0 {
                let tree = XCTAttachment(string: app.debugDescription)
                tree.lifetime = .keepAlways
                self.add(tree)
                self.capture("Native task feedback failure")
            }
        }
        let tab = wide ? app.buttons["workspace-side-tab-tasks"].firstMatch : app.tabBars.buttons["Tasks"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 12))
        tab.tap()
        let job = app.buttons["workspace-item-job-working"].firstMatch
        XCTAssertTrue(job.waitForExistence(timeout: 10))
        job.tap()
        let actionMenu = app.buttons["task-feedback-actions"].firstMatch
        XCTAssertTrue(actionMenu.waitForExistence(timeout: 12))
        if !actionMenu.isHittable { app.swipeUp() }
        waitUntil("Task actions must become available after feedback loads.") { actionMenu.isEnabled && actionMenu.isHittable }
        actionMenu.tap()
        let cancelOption = app.descendants(matching: .any).matching(identifier: "Request cancellation").firstMatch
        XCTAssertTrue(cancelOption.waitForExistence(timeout: 6))
        cancelOption.tap()
        let keep = app.buttons["Keep running"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 6))
        keep.tap()
        actionMenu.tap()
        let pauseOption = app.descendants(matching: .any).matching(identifier: "Pause").firstMatch
        XCTAssertTrue(pauseOption.waitForExistence(timeout: 6))
        pauseOption.tap()
        let pending = app.staticTexts["Awaiting acknowledgment"].firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 10))
        XCTAssertFalse(actionMenu.isEnabled, "An outstanding command prevents another control request.")
        XCTAssertTrue(app.staticTexts["Running"].firstMatch.exists)
        capture("Task feedback queued separately from task status")
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/test-\(fixture)/api/tasks/job-working/fixture-ack"))
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        let state = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(state?["acknowledged"] as? Int, 1, "Declining cancellation must not have sent a request.")
        XCTAssertTrue(app.staticTexts["Acknowledged"].firstMatch.waitForExistence(timeout: 14))
        XCTAssertTrue(app.staticTexts["Running"].firstMatch.exists, "ACK alone must not change actual status.")
        capture("Task acknowledgment visible beside its real status")
        #endif
    }

    @MainActor
    func testChatSearchFindsArchivedMessageWithoutWakingSession() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a local test fixture.")
        #else
        let fixture = UUID().uuidString
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        let port = UInt16(18476)
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = fixture
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = String(port)
        app.launch()
        selectChatsTab(in: app)
        addTeardownBlock { @MainActor in
            if (self.testRun?.failureCount ?? 0) > 0 {
                let tree = XCTAttachment(string: app.debugDescription)
                tree.lifetime = .keepAlways
                self.add(tree)
                self.capture("Native chat search failure")
            }
        }
        let all = app.buttons["chat-scope-all"]
        let list = app.descendants(matching: .any).matching(identifier: "chat-session-list").firstMatch
        if !list.waitForExistence(timeout: 3) {
            XCTAssertTrue(all.waitForExistence(timeout: 12))
            all.tap()
        }
        let searchID = "chat-session-bottom-search"
        let field = wide
            ? app.searchFields[searchID].firstMatch
            : app.searchFields["Search chats and messages"].firstMatch
        let dock = app.buttons[searchID]
        if wide, dock.waitForExistence(timeout: 2), dock.isHittable { dock.tap() }
        if !wide, !field.isHittable, list.isHittable { list.swipeDown(velocity: .slow) }
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("archived")
        let hit = app.buttons["chat-search-hit-archived-checkpoint"]
        XCTAssertTrue(hit.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["chat-search-hit-private-hit"].exists)
        capture("Native chat search results")
        hit.tap()
        let archive = app.descendants(matching: .any).matching(identifier: "chat-turn-archived-checkpoint").firstMatch
        waitUntil("Opening a search result must scroll to the older message.") { archive.exists && archive.isHittable }
        XCTAssertTrue(app.buttons["chat-resume"].exists)
        XCTAssertFalse(app.textViews["chat-composer"].exists)
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/test-\(fixture)/api/claudes/paused/stream-requests"))
        var req = URLRequest(url: url)
        req.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        let state = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(state?["count"] as? Int, 0)
        XCTAssertEqual(state?["running"] as? Bool, false)
        capture("Archived search result in paused chat")
        #endif
    }

    @MainActor
    func testPausedHistoryAndTimelineRequireExplicitResume() throws {
        let app = try openChat("paused-insights", fixture: "00000000-0000-4000-8000-000000000091")
        let resume = app.buttons["chat-resume"]
        XCTAssertTrue(resume.exists)
        XCTAssertFalse(app.textViews["chat-composer"].exists)
        let title = app.buttons["fixed-chat-title"]
        XCTAssertEqual(title.value as? String, "Session paused")
        title.tap()
        app.buttons["Timelines"].tap()
        XCTAssertTrue(app.buttons["timeline-jump-0"].waitForExistence(timeout: 12))
        app.buttons["timeline-jump-0"].tap()
        XCTAssertTrue(chatRows(app, containing: "Timeline source prompt in older history").firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(resume.exists)
        XCTAssertFalse(app.textViews["chat-composer"].exists)
        resume.doubleTap()
        XCTAssertTrue(app.textViews["chat-composer"].waitForExistence(timeout: 12))
        XCTAssertFalse(resume.exists)
    }

    @MainActor
    func testResumeFailureLeavesHistoryReadable() throws {
        let app = try openChat("paused-rejected", fixture: "00000000-0000-4000-8000-000000000092")
        app.buttons["chat-resume"].tap()
        XCTAssertTrue(app.staticTexts["Could not resume the session. Try again."].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["chat-resume"].isEnabled)
        XCTAssertFalse(app.textViews["chat-composer"].exists)
        XCTAssertTrue(chatRows(app, containing: "The current reply is done.").firstMatch.exists)
    }

    @MainActor
    func testGenericNestedChatTags() throws {
        let app = try openChat("sample", fixture: "00000000-0000-4000-8000-000000000114", needsLive: false)
        let card = app.descendants(matching: .any).matching(identifier: "chat-generic-card").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 12), app.debugDescription)
        let outer = app.descendants(matching: .any).matching(identifier: "chat-generic-node-workflow").firstMatch
        XCTAssertTrue(outer.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Nested ready"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Trailing prose"].exists)
        outer.tap()
        waitUntil("Collapsing root hides its nested leaf.") { !app.staticTexts["Nested ready"].isHittable }
        outer.tap()
        XCTAssertTrue(app.staticTexts["Nested ready"].waitForExistence(timeout: 8), app.debugDescription)
        capture("Generic nested message")
    }

    @MainActor
    func testCompactGroupTapStopsAtSessionList() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("Requires a narrow iPhone screen.") }
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        if ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" {
            app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
            app.launchEnvironment["TM_UI_FIXTURE_PORT"] = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] ?? "18443"
        }
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        selectChatsTab(in: app)
        let design = app.buttons["chat-group-alpha"]
        let sample = app.buttons["chat-session-sample"]
        let composer = app.textViews["chat-composer"]
        for attempt in 0..<4 {
            XCTAssertTrue(design.waitForExistence(timeout: 12), app.debugDescription)
            if attempt.isMultiple(of: 2) { design.tap() } else { design.doubleTap() }
            XCTAssertTrue(app.navigationBars["Design"].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(sample.isHittable)
            let unopened = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == YES"), object: composer)
            unopened.isInverted = true
            XCTAssertEqual(XCTWaiter.wait(for: [unopened], timeout: 1.5), .completed,
                           "Choosing or double-tapping a group must not also open a conversation.")
            if attempt == 1 {
                // A duplicate native push can show a second identical list
                // without opening the composer; one Back must leave the list.
                goBack(in: app, destination: "Groups")
                XCTAssertTrue(design.isHittable)
                continue
            }
            sample.tap()
            XCTAssertTrue(composer.waitForExistence(timeout: 10), app.debugDescription)
            goBack(in: app, destination: "Design")
            XCTAssertTrue(sample.isHittable)
            goBack(in: app, destination: "Groups")
        }
        app.buttons["chat-group-beta"].tap()
        XCTAssertTrue(app.staticTexts["No conversations"].waitForExistence(timeout: 8))
        XCTAssertFalse(composer.isHittable)
    }

    @MainActor
    func testChatStaysOpenWhenContextFailsAndRosterRowDisappears() throws {
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = String(UUID().uuidString.dropLast(12)) + "000000000219"
        if ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" {
            app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
            app.launchEnvironment["TM_UI_FIXTURE_PORT"] = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] ?? "18443"
        }
        XCUIDevice.shared.orientation = tablet ? .landscapeLeft : .portrait
        app.launch()
        selectChatsTab(in: app)
        let design = app.buttons["chat-group-alpha"]
        let sample = app.buttons["chat-session-sample"]
        let composer = app.textViews["chat-composer"]
        XCTAssertTrue(design.waitForExistence(timeout: 12))
        design.tap()
        XCTAssertTrue(app.navigationBars["Design"].waitForExistence(timeout: 8))
        XCTAssertTrue(sample.waitForExistence(timeout: 8))
        sample.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 12))
        XCTAssertTrue(chatRows(app, containing: "Ready for a message").firstMatch.waitForExistence(timeout: 12))
        // The optional context request fails after its debounce; the roster
        // poll then removes the row. Neither event may dismiss the transcript.
        let lostChat = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == NO"), object: composer)
        lostChat.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [lostChat], timeout: 17), .completed)
        XCTAssertTrue(composer.isHittable)
        XCTAssertTrue(chatRows(app, containing: "Ready for a message").firstMatch.exists)
        if !tablet { goBack(in: app, destination: "Design") }
        XCTAssertTrue(app.staticTexts["No conversations"].waitForExistence(timeout: 10),
                      "The fixture must remove the original row from the group.")
        if !tablet { goBack(in: app, destination: "Groups") }
        app.buttons["chat-scope-all"].tap()
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        sample.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 12))
        XCTAssertTrue(chatRows(app, containing: "Ready for a message").firstMatch.waitForExistence(timeout: 12))
    }

    @MainActor
    func testNativeChatRenameWhileWorkingUpdatesRowAndTitle() throws {
        let app = try openChat("working", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: "00000000-0000-4000-8000-000000000363")
        let row = app.buttons["chat-session-working"].firstMatch
        if !row.isHittable { goBack(in: app, destination: "All Chats") }
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1)
        let action = app.buttons["chat-session-action-rename"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        action.tap()
        let editor = app.navigationBars["Rename chat"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        let field = app.textFields["chat-rename-name"]
        XCTAssertEqual(field.value as? String, "Working")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Working".count) + "Working renamed")
        XCTAssertEqual(field.value as? String, "Working renamed")
        app.buttons["chat-rename-save"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        waitUntil("The server-confirmed title is visible in the row.") { row.label.contains("Working renamed") }
        if !app.buttons["fixed-chat-title"].exists { row.tap() }
        let title = app.buttons["fixed-chat-title"]
        waitUntil("The same conversation uses the server-confirmed title.") { title.label == "Working renamed" }
    }

    @MainActor
    func testNativeTitleKeepCanBeChangedWithoutRenaming() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the loopback chat fixture.")
        #else
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        let app = try openChat("working", landscape: tablet,
                               fixture: "00000000-0000-4000-8000-000000000364")
        let row = app.buttons["chat-session-working"].firstMatch
        if !row.isHittable { goBack(in: app, destination: "All Chats") }
        func openRename() {
            row.press(forDuration: 1)
            let action = app.buttons["chat-session-action-rename"].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            action.tap()
            XCTAssertTrue(app.navigationBars["Rename chat"].waitForExistence(timeout: 8))
        }
        let editor = app.navigationBars["Rename chat"]
        let field = app.textFields["chat-rename-name"]
        let keep = app.switches["chat-rename-title-lock"]
        let save = app.buttons["chat-rename-save"]
        openRename()
        XCTAssertEqual(field.value as? String, "Working")
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        XCTAssertEqual(keep.value as? String, "0")
        XCTAssertFalse(save.isEnabled)
        field.tap()
        field.typeText(" renamed")
        XCTAssertEqual(keep.value as? String, "1", "Manual rename defaults to keeping the title")
        keep.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        waitForValue("0", in: keep)
        save.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 10))
        waitUntil("Server confirms renamed row") { row.label.contains("Working renamed") }
        openRename()
        XCTAssertEqual(field.value as? String, "Working renamed")
        XCTAssertEqual(keep.value as? String, "0")
        keep.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        waitForValue("1", in: keep)
        XCTAssertTrue(save.isEnabled, "Keep can be saved without editing the name")
        save.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        openRename()
        XCTAssertEqual(field.value as? String, "Working renamed")
        XCTAssertEqual(keep.value as? String, "1")
        keep.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        save.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        openRename()
        XCTAssertEqual(field.value as? String, "Working renamed")
        XCTAssertEqual(keep.value as? String, "0")
        editor.buttons["Cancel"].tap()
        #endif
    }

    @MainActor
    func testNativeNewTitleKeepFollowsWebDefaultAndManualOverride() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the loopback chat fixture.")
        #else
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        let app = try openChat("working", landscape: tablet,
                               fixture: "00000000-0000-4000-8000-000000000364")
        let row = app.buttons["chat-session-working"].firstMatch
        if !row.isHittable { goBack(in: app, destination: "All Chats") }
        let new = app.buttons["New chat"].firstMatch
        XCTAssertTrue(new.waitForExistence(timeout: 8))
        new.tap()
        let creation = app.navigationBars["New Session"]
        XCTAssertTrue(creation.waitForExistence(timeout: 8))
        let newName = app.textFields["new-session-title"]
        let newKeep = app.switches["new-session-title-lock"]
        XCTAssertTrue(newKeep.waitForExistence(timeout: 5))
        waitForValue("0", in: newKeep)
        newName.tap()
        newName.typeText("Fresh")
        XCTAssertEqual(newKeep.value as? String, "1")
        if app.keyboards.firstMatch.exists {
            let hide = app.buttons["Hide keyboard"].firstMatch
            if hide.exists { hide.tap() }
            else { newName.typeText("\n") }
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        }
        newKeep.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        waitForValue("0", in: newKeep)
        newName.tap()
        newName.typeText(" title")
        XCTAssertEqual(newKeep.value as? String, "1", "Editing again restores Web default")
        if app.keyboards.firstMatch.exists {
            let hide = app.buttons["Hide keyboard"].firstMatch
            if hide.exists { hide.tap() }
            else { newName.typeText("\n") }
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        }
        newKeep.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        waitForValue("0", in: newKeep)
        app.buttons["Create"].firstMatch.tap()
        XCTAssertTrue(creation.waitForNonExistence(timeout: 10), "Fixture accepts only the exact manually unlocked title")
        XCTAssertTrue(app.buttons["fixed-chat-title"].waitForExistence(timeout: 12))
        waitUntil("Server confirmed created title") { app.buttons["fixed-chat-title"].label == "Fresh title" }
        #endif
    }

    @MainActor
    func testNativeChatGroupRenameKeepsItsSessions() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires the loopback Chat group fixture.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18539"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = tablet ? .landscapeLeft : .portrait
        app.launch()
        selectChatsTab(in: app)

        let group = app.buttons["chat-group-alpha"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 12))
        group.tap()
        let options = app.buttons["chat-list-options"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)
        options.tap()
        app.buttons["chat-group-rename"].firstMatch.tap()
        let editor = app.navigationBars["Rename group"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let name = app.textFields["chat-group-rename-name"].firstMatch
        let save = app.buttons["chat-group-rename-save"].firstMatch
        XCTAssertEqual(name.value as? String, "Design")
        XCTAssertFalse(save.isEnabled)
        editor.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["chat-session-sample"].firstMatch.waitForExistence(timeout: 8))

        options.tap()
        app.buttons["chat-group-rename"].firstMatch.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Design".count) + "Product Design")
        XCTAssertEqual(name.value as? String, "Product Design")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 10), app.debugDescription)
        if tablet {
            waitUntil("The group directory reflects the saved name.") { group.label.contains("Product Design") }
            XCTAssertTrue(app.buttons["chat-session-sample"].firstMatch.exists)
        } else {
            XCTAssertTrue(app.navigationBars["Product Design"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.buttons["chat-session-sample"].firstMatch.exists)
            goBack(in: app, destination: "Groups")
        }
        XCTAssertTrue(group.label.contains("Product Design"), group.debugDescription)
        XCTAssertTrue(app.buttons["chat-group-beta"].firstMatch.label.contains("Research"))
        #endif
    }

    @MainActor
    func testNativeGroupAndNewSession() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        // The fixture creates a stopped session and marks it running on the
        // first stream request, then holds SSE response headers for 16 seconds.
        app.launchEnvironment["TM_UI_FIXTURE"] = String(UUID().uuidString.dropLast(12)) + "000000000113"
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18540"
        app.launch()
        selectChatsTab(in: app)
        let design = app.buttons["chat-group-alpha"]
        XCTAssertTrue(design.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Groups"].exists)
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertFalse(app.buttons["chat-session-sample"].isHittable)
        }
        capture("1 — Groups directory")
        let paneSearch = app.searchFields["chat-group-bottom-search"]
        let search = paneSearch.exists ? paneSearch : app.searchFields["Find a group"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        if paneSearch.exists { XCTAssertGreaterThan(search.frame.midY, design.frame.midY) }
        search.tap()
        search.typeText("Des")
        XCTAssertTrue(design.isHittable)
        XCTAssertFalse(app.buttons["chat-group-beta"].isHittable)
        design.tap()
        let sample = app.buttons["chat-session-sample"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["chat-session-garden"].isHittable)
        XCTAssertTrue(app.navigationBars["Design"].exists)
        capture("2 — Design session list")
        let new = app.buttons["New chat"]
        XCTAssertTrue(new.waitForExistence(timeout: 10))
        new.tap()
        XCTAssertTrue(app.navigationBars["New Session"].waitForExistence(timeout: 8))
        let group = app.buttons["new-session-group"]
        XCTAssertTrue(group.waitForExistence(timeout: 8))
        capture("New Session initial group")
        let currentGroupAccessibility = [group.label, group.value as? String ?? ""].joined(separator: " ")
        XCTAssertTrue(currentGroupAccessibility.contains("Design") || app.staticTexts["Design"].exists,
                      "New Session must inherit Design, observed: " + currentGroupAccessibility)
        let model = app.buttons["new-session-model"]
        XCTAssertTrue(model.waitForExistence(timeout: 8))
        model.tap()
        app.buttons["model-browser-choice-harbor"].tap()
        chooseExtendedContext(in: app)
        capture("Session Model compact context")
        app.buttons["model-browser-use"].tap()
        app.buttons["new-session-profile"].tap()
        app.buttons["Lab fixture"].tap()
        capture("New Session inherits group")
        app.buttons["Create"].tap()
        let composer = app.textViews["chat-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.buttons["chat-resume"].isHittable, "Create should start a new empty session without a second tap.")
        composer.tap()
        composer.typeText("First question")
        let send = app.buttons["chat-send"]
        waitUntil("A verified running session is sendable before SSE headers arrive.") {
            send.isEnabled && send.isHittable
        }
        send.tap()
        XCTAssertTrue(chatRows(app, containing: "First question").firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(chatRows(app, containing: "Received First question").firstMatch.waitForExistence(timeout: 25), app.debugDescription)
        capture("3 — Conversation")
        if UIDevice.current.userInterfaceIdiom == .phone {
            goBack(in: app, destination: "Design")
            XCTAssertTrue(sample.waitForExistence(timeout: 10))
            goBack(in: app, destination: "Groups")
            XCTAssertTrue(design.waitForExistence(timeout: 10))
        }
    }

    @MainActor private func goBack(in app: XCUIApplication, destination: String) {
        let named = app.buttons[destination].firstMatch
        let generic = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "BackButton", "Back")).firstMatch
        if named.exists && named.isHittable {
            named.tap()
        } else {
            XCTAssertTrue(generic.waitForExistence(timeout: 6), app.debugDescription)
            generic.tap()
        }
        XCTAssertTrue(app.navigationBars[destination].waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testSessionLayersUpdateWithoutPullingToRefresh() async throws {
        let fixture = String(UUID().uuidString.dropLast(12)) + "000000000005"
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = fixture
        let fixtureEnvironment = ProcessInfo.processInfo.environment
        let scheme = fixtureEnvironment["TM_UI_FIXTURE_HTTP"] == "1" ? "http" : "https"
        let port = fixtureEnvironment["TM_UI_FIXTURE_PORT"].flatMap(UInt16.init) ?? 18443
        app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = scheme == "http" ? "1" : "0"
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = String(port)
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        selectChatsTab(in: app)

        let all = app.buttons["chat-scope-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 12))
        all.tap()
        let attending = app.descendants(matching: .any).matching(identifier: "chat-status-section-attending").firstMatch
        let working = app.descendants(matching: .any).matching(identifier: "chat-status-section-working").firstMatch
        let watching = app.descendants(matching: .any).matching(identifier: "chat-status-section-watching").firstMatch
        let row = app.buttons["chat-session-working"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(attending.exists && working.exists && watching.exists)
        let oldY = row.frame.midY
        capture("Attending, Working and Watching are separate")

        let url = try XCTUnwrap(URL(string: "\(scheme)://127.0.0.1:\(port)/test-\(fixture)/api/claudes/working/test-finish-session"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let finished = app.descendants(matching: .any).matching(identifier: "chat-status-section-finished").firstMatch
        XCTAssertTrue(finished.waitForExistence(timeout: 19))
        XCTAssertFalse(attending.exists)
        XCTAssertGreaterThan(row.frame.midY, oldY + 25)
        capture("Finished automatically appears after the offscreen turn ends")
        if UIDevice.current.userInterfaceIdiom == .phone {
            app.terminate()
            app.launch()
            selectChatsTab(in: app)
            XCTAssertTrue(all.waitForExistence(timeout: 10))
            all.tap()
            XCTAssertTrue(finished.waitForExistence(timeout: 12), "Unread completion survives app relaunch.")
        }

        row.tap()
        let latest = chatRows(app, containing: "Live channel ready").firstMatch
        waitUntil("The latest of the formerly unread chat is actually visible.") { latest.exists && latest.isHittable }
        if UIDevice.current.userInterfaceIdiom == .phone {
            goBack(in: app, destination: "All Chats")
        }
        XCTAssertTrue(finished.waitForNonExistence(timeout: 8), "Reading the tail removes the last Finished marker.")
        XCTAssertTrue(row.exists, "The read conversation remains in All Chats.")
        if UIDevice.current.userInterfaceIdiom == .phone {
            app.terminate()
            app.launch()
            selectChatsTab(in: app)
            XCTAssertTrue(all.waitForExistence(timeout: 10))
            all.tap()
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            XCTAssertFalse(finished.exists, "A read completion must not be restored on relaunch.")
        }
    }

    @MainActor
    func testPadShowsGroupsSessionsAndConversationInSeparateColumns() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Requires an iPad-sized window.") }
        let app = try openChat("sample", landscape: true)
        let design = app.buttons["chat-group-alpha"]
        XCTAssertTrue(design.waitForExistence(timeout: 8))
        design.tap()
        let sample = app.buttons["chat-session-sample"]
        let history = app.scrollViews["chat-history"]
        waitUntil("Groups, sessions, and messages are all simultaneously visible.") {
            design.isHittable && sample.isHittable && history.isHittable
        }
        XCTAssertLessThan(design.frame.midX, sample.frame.midX)
        XCTAssertLessThan(sample.frame.midX, history.frame.midX)
        let artifact = app.buttons["composer-artifacts"]
        let editor = app.textViews["chat-composer"]
        XCTAssertTrue(artifact.waitForExistence(timeout: 10))
        XCTAssertLessThan(artifact.frame.midY, editor.frame.minY, "iPad keeps the inline rail.")
        XCTAssertLessThan(artifact.frame.midX, editor.frame.maxX)
        capture("iPad — Groups, sessions, conversation")
        app.buttons["chat-group-beta"].tap()
        XCTAssertFalse(sample.isHittable)
        XCTAssertTrue(app.staticTexts["No conversations"].waitForExistence(timeout: 8))
        XCTAssertFalse(history.isHittable)
        design.tap()
        XCTAssertTrue(sample.waitForExistence(timeout: 8))
        XCTAssertTrue(history.waitForExistence(timeout: 8), "Reopening the group restores its selected conversation.")
    }

    @MainActor
    func testWideChatOpensAfterLongContextHandoff() throws {
        let app = try openChat("working", landscape: true, fixture: "00000000-0000-4000-8000-000000000041",
                               duoBook: true, needsLive: false, fixturePort: 18449)
        let history = app.scrollViews["chat-history"]
        let latest = chatRows(app, containing: "Newest reply after the long context handoff.").firstMatch
        waitUntil("The newest message should actually render inside the wide chat viewport.") {
            latest.exists && latest.isHittable && latest.frame.minY >= history.frame.minY
                && latest.frame.maxY <= app.textViews["chat-composer"].frame.minY
        }
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("Preserve this draft through reload")
        waitForValue("Preserve this draft through reload", in: editor)
        let actions = app.buttons["Conversation actions"]
        XCTAssertTrue(actions.isHittable)
        actions.tap()
        let reload = app.buttons["chat-reload-messages"]
        XCTAssertTrue(reload.waitForExistence(timeout: 5))
        reload.tap()
        waitUntil("Reload keeps the latest message visible and never replaces the draft.") {
            latest.exists && latest.isHittable && latest.frame.minY >= history.frame.minY
                && latest.frame.maxY <= editor.frame.minY
                && (editor.value as? String)?.contains("Preserve this draft through reload") == true
        }
        capture("Wide chat after large compaction summary and tool records")

        if app.keyboards.firstMatch.exists {
            history.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.27)).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 6))
        }

        let full = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                   "chat-read-full-message", "Read full message")).firstMatch
        for _ in 0..<8 {
            if full.exists && full.isHittable { break }
            let start = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
            let end = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.74))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.10)
        }
        XCTAssertTrue(full.exists && full.isHittable)
        full.tap()
        XCTAssertTrue(app.navigationBars["Full message"].waitForExistence(timeout: 8))
        let next = app.buttons["chat-full-message-next"]
        let page = app.staticTexts["chat-full-message-page"]
        XCTAssertTrue(next.waitForExistence(timeout: 6))
        XCTAssertTrue(page.label.hasPrefix("1 / "))
        next.tap()
        XCTAssertTrue(page.label.hasPrefix("2 / "))
    }

    @MainActor
    func testHiddenHistoryScanOffersContinuation() throws {
        let app = try openChat("working", fixture: "00000000-0000-4000-8000-000000000040", needsLive: false)
        let earlier = app.buttons["chat-show-earlier"]
        XCTAssertTrue(earlier.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.staticTexts["No messages yet"].exists)
        XCTAssertTrue(earlier.isHittable)
        earlier.tap()
        XCTAssertTrue(chatRows(app, containing: "Recovered after bounded history scan").firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(earlier.exists)
    }

    @MainActor
    func testToolOnlyHistoryPageDoesNotFlashEmptyConversation() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The HTTPS peer runs on the simulator host.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-4000-8000-000000000004"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        selectChatsTab(in: app)
        let all = app.buttons["chat-scope-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 20))
        all.tap()
        let working = app.buttons["chat-session-working"]
        XCTAssertTrue(working.waitForExistence(timeout: 10))
        working.tap()
        let initial = app.descendants(matching: .any)["chat-initial-progress"].firstMatch
        XCTAssertTrue(initial.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["No messages yet"].exists)
        XCTAssertTrue(chatRows(app, containing: "Latest readable message before tool calls").firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Show earlier messages"].exists)
        XCTAssertTrue(initial.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["composer-workers"].exists)
        XCTAssertFalse(app.staticTexts["No messages yet"].exists)
        capture("Duo — busy session after a tool-only history page")
        #endif
    }

    @MainActor
    func testDuoHandoffAndReentryKeepsSessionControlsBounded() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Use a disposable Duo simulator.")
        #else
        let device = XCUIDevice.shared
        // Xcode 27.3 exposes XCUIHinge, but the Duo 27.2 runtime rejects angle changes.
        // Run with TEST_RUNNER_TM_DUO_HANDOFF=1 and switch poses in Device Hub.
        guard ProcessInfo.processInfo.environment["TM_DUO_HANDOFF"] == "1" else {
            throw XCTSkip("Requires a Device Hub operator for display changes.")
        }
        defer { device.orientation = .portrait }
        let app = try openChat("reading")
        let history = app.scrollViews["chat-history"]
        let editor = app.textViews["chat-composer"]
        let mode = app.buttons["composer-mode"]
        let workers = app.buttons["composer-workers"]
        let jump = app.buttons["chat-jump-to-latest"]
        let ready = chatRows(app, containing: "Live channel ready").firstMatch
        func checkRail(_ name: String, outer: Bool) {
            waitUntil("The session tools must appear in the active chat.") {
                editor.exists && mode.exists && workers.exists && workers.isHittable
                    && ready.exists && ready.isHittable
            }
            print(name, history.frame, editor.frame, workers.frame, mode.frame, ready.frame)
            capture(name)
            XCTAssertEqual(app.buttons.matching(identifier: "composer-workers").count, 1)
            XCTAssertLessThan(workers.frame.height, 72)
            XCTAssertEqual(ready.frame.minX, editor.frame.minX - 12, accuracy: 4)
            XCTAssertTrue((0...40).contains(mode.frame.minY - ready.frame.maxY))
            let actions = app.buttons["Conversation actions"]
            XCTAssertTrue(actions.isHittable)
            XCTAssertLessThanOrEqual(max(actions.frame.width, actions.frame.height), 60)
            if outer {
                XCTAssertGreaterThan(workers.frame.midX, editor.frame.maxX)
            } else {
                let title = app.buttons["fixed-chat-title"]
                XCTAssertEqual(actions.frame.midY, title.frame.midY, accuracy: 10)
                XCTAssertEqual(title.frame.midX, editor.frame.midX, accuracy: 22)
                XCTAssertEqual(workers.frame.midY, mode.frame.midY, accuracy: 5)
                XCTAssertLessThan(workers.frame.midX, editor.frame.maxX)
            }
        }
        checkRail("Duo closed entry", outer: true)
        let outerWidth = app.windows.firstMatch.frame.width
        func awaitPose(open: Bool) {
            print(open ? "Device Hub: Open" : "Device Hub: Closed")
            let pose = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                MainActor.assumeIsolated {
                    // The controls are replaced during handoff. Read only the
                    // window until the new display owns the hierarchy.
                    guard let window = try? app.windows.firstMatch.snapshot() else { return false }
                    return open ? window.frame.width > outerWidth : window.frame.width == outerWidth
                }
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [pose], timeout: 150), .completed)
        }
        awaitPose(open: true)
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height)
        waitUntil("Opening the display should leave chat and session list usable.") {
            let all = app.buttons["chat-scope-all"]
            let sample = app.buttons["chat-session-sample"]
            return (!all.exists || !all.isHittable) && sample.exists && sample.isHittable
        }
        checkRail("Duo open landscape", outer: false)
        history.swipeDown(velocity: .fast)
        XCTAssertTrue(jump.waitForExistence(timeout: 6))
        capture("Duo reading older notes")
        XCTAssertLessThanOrEqual(jump.frame.width, 48)
        XCTAssertLessThanOrEqual(jump.frame.height, 48)
        jump.tap()
        waitUntil("Back at the latest reply.") { ready.isHittable && !jump.exists }
        checkRail("Duo return to latest", outer: false)
        let sample = app.buttons["chat-session-sample"]
        let reading = app.buttons["chat-session-reading"]
        XCTAssertTrue(sample.waitForExistence(timeout: 6))
        sample.tap()
        let artifacts = app.buttons["composer-artifacts"]
        XCTAssertTrue(artifacts.waitForExistence(timeout: 8))
        XCTAssertEqual(artifacts.frame.midY, mode.frame.midY, accuracy: 5)
        capture("Duo landscape artifacts")
        let menu = app.buttons["Conversation actions"]
        XCTAssertEqual(app.buttons.matching(identifier: "composer-artifacts").count, 1)
        XCTAssertLessThanOrEqual(max(menu.frame.width, menu.frame.height), 60)
        menu.tap()
        XCTAssertTrue(app.buttons["Copy session title"].waitForExistence(timeout: 5))
        capture("Duo landscape actions")
        history.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.4)).tap()
        XCTAssertTrue(app.buttons["Copy session title"].waitForNonExistence(timeout: 5))
        reading.tap()
        waitUntil("Return to the same chat on the open display.") {
            app.buttons["fixed-chat-title"].exists && app.buttons["fixed-chat-title"].label == "Reading" && ready.exists && ready.isHittable
        }
        checkRail("Duo landscape reentry", outer: false)
        awaitPose(open: false)
        checkRail("Duo closed again", outer: true)
        #endif
    }

    @MainActor
    func testFastHistoryAndImmediateStreamStayInsideViewport() throws {
        let app = try openChat("reading")
        let history = app.scrollViews["chat-history"]
        let ready = app.descendants(matching: .any)["chat-turn-live-channel-ready"].firstMatch
        let last = app.descendants(matching: .any)["chat-turn-read-40"].firstMatch
        let mode = app.buttons["composer-mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        let column = app.textViews["chat-composer"].frame.insetBy(dx: -26, dy: 0)
        let row = ready.frame
        let gap = mode.frame.minY - row.maxY
        print("Fast entry viewport", history.frame, column, last.frame, row, "gap", gap)
        capture("Fast history before first gesture")
        XCTAssertTrue(ready.isHittable && last.isHittable)
        XCTAssertEqual(row.minX, column.minX + 16, accuracy: 4)
        XCTAssertEqual(last.frame.minX, row.minX, accuracy: 2)
        XCTAssertGreaterThanOrEqual(gap, 0)
        XCTAssertLessThanOrEqual(gap, 40)
        XCTAssertFalse(app.buttons["chat-jump-to-latest"].exists)
    }

    @MainActor
    func testDelayedWideHistoryFitsChatBeforeAnyScroll() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The HTTPS peer runs on the simulator host.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-4000-8000-000000000008"
        if let port = ProcessInfo.processInfo.environment["TM_UI_FIXTURE_PORT"] {
            app.launchEnvironment["TM_UI_FIXTURE_PORT"] = port
        }
        if ProcessInfo.processInfo.environment["TM_UI_FIXTURE_HTTP"] == "1" {
            app.launchEnvironment["TM_UI_FIXTURE_HTTP"] = "1"
        }
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        selectChatsTab(in: app)
        let group = app.buttons["chat-group-alpha"]
        XCTAssertTrue(group.waitForExistence(timeout: 20))
        group.tap()
        let sample = app.buttons["chat-session-sample"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        sample.tap()

        let history = app.scrollViews["chat-history"]
        let editor = app.textViews["chat-composer"]
        let mode = app.buttons["composer-mode"]
        let title = app.buttons["fixed-chat-title"]
        let loading = app.descendants(matching: .any)["chat-initial-progress"].firstMatch
        XCTAssertTrue(loading.waitForExistence(timeout: 6))
        XCTAssertTrue(editor.exists && history.exists && title.exists)
        let emptyViewport = history.frame
        let emptyEditor = editor.frame
        XCTAssertEqual(loading.frame.midX, emptyEditor.midX, accuracy: 12)

        // Never tap or scroll the transcript. The stream sends no ready bubble.
        let tail = app.descendants(matching: .any)["chat-turn-width-tail"].firstMatch
        XCTAssertTrue(tail.waitForExistence(timeout: 10))
        XCTAssertTrue(mode.exists)
        func checkViewport() {
            let viewport = history.frame
            // The text view has 12pt inside the composer and 14pt outside.
            // The scroll view can extend under the trailing system toolbar.
            let column = editor.frame.insetBy(dx: -26, dy: 0)
            let row = tail.frame
            print("Chat frames", viewport, column, row, mode.frame, title.frame)
            capture("Wide first page")
            XCTAssertGreaterThanOrEqual(column.minX, viewport.minX - 2)
            XCTAssertLessThanOrEqual(column.maxX, viewport.maxX + 2)
            XCTAssertEqual(title.frame.midX, column.midX, accuracy: 22)
            XCTAssertEqual(row.minX, column.minX + 16, accuracy: 4, "Missing assistant gutter on first display")
            XCTAssertLessThanOrEqual(row.maxX, column.maxX - 12)
            XCTAssertGreaterThan(row.width, column.width * 0.60)
            let gap = mode.frame.minY - row.maxY
            XCTAssertGreaterThanOrEqual(gap, 0, "The composer covers the final reply")
            XCTAssertLessThanOrEqual(gap, 40, "Unexpected blank area after the last reply")
            XCTAssertFalse(app.buttons["chat-jump-to-latest"].exists)
        }
        checkViewport()
        XCTAssertEqual(history.frame.minX, emptyViewport.minX, accuracy: 2)
        XCTAssertEqual(history.frame.width, emptyViewport.width, accuracy: 2)
        XCTAssertEqual(editor.frame.midX, emptyEditor.midX, accuracy: 2)
        XCTAssertEqual(editor.frame.width, emptyEditor.width, accuracy: 2)
        // A closed Duo does not rotate to landscape. Exercise its width change by opening it in the handoff test.
        if XCUIDevice.shared.hinge != nil { return }
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .portrait : .landscapeLeft
        waitUntil("The detail column should reflow after rotation.") {
            history.exists && abs(history.frame.width - emptyViewport.width) > 10 && tail.exists && mode.exists
        }
        checkViewport()
        #endif
    }

    @MainActor
    func testInitialChatProgressSitsBetweenTitleAndComposer() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("The HTTPS peer runs on the simulator host.")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = "00000000-0000-4000-8000-000000000001"
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        selectChatsTab(in: app)
        let all = app.buttons["chat-scope-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 20))
        all.tap()
        let row = app.buttons["chat-session-sample"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let progress = app.descendants(matching: .any)["chat-initial-progress"].firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 8), app.debugDescription)
        let history = app.scrollViews["chat-history"]
        let editor = app.textViews["chat-composer"]
        let title = app.navigationBars["Sample chat"]
        XCTAssertTrue(history.exists)
        XCTAssertTrue(editor.exists)
        XCTAssertTrue(title.exists)
        XCTAssertEqual(progress.frame.midX, editor.frame.midX, accuracy: 18, "Center in the chat, not beneath the Duo toolbar.")
        XCTAssertEqual(progress.frame.midY, (max(title.frame.maxY, history.frame.minY) + editor.frame.minY) / 2,
                       accuracy: 46, "Center between the title and input, not at the top of the transcript.")
        capture("Duo — centered first-load progress")
        XCTAssertTrue(progress.waitForNonExistence(timeout: 15))
        XCTAssertTrue(chatRows(app, containing: "Ready for a message").firstMatch.waitForExistence(timeout: 8))
        #endif
    }

    @MainActor
    func testWideChatListKeepsCountsAndShowsRecentMessagePreview() throws {
        let app = try openChat("sample", landscape: true)
        let group = app.buttons["chat-scope-unclassified"]
        let sample = app.buttons["chat-session-sample"]
        XCTAssertTrue(group.waitForExistence(timeout: 8))
        XCTAssertTrue(sample.waitForExistence(timeout: 8))
        let ungrouped = group.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]{2,}")).firstMatch
        if ungrouped.exists {
            XCTAssertLessThan(ungrouped.frame.height, 26, "Multi-digit counts must stay on one line.")
        } else {
            XCTAssertTrue((group.value as? String ?? "").contains("10 conversations"))
        }
        let preview = sample.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Ready for a message")).firstMatch
        waitUntil("A recent reply should appear in the session row.") {
            preview.exists || sample.label.contains("Ready for a message")
        }
        XCTAssertGreaterThan(sample.frame.width, 240, "Give the session list usable width.")
        XCTAssertTrue(app.scrollViews["chat-history"].isHittable)
        capture("Wide chat list — group counts and recent message")
    }

    @MainActor
    func testJumpToLatestShowsOnlyAwayFromBottom() throws {
        let app = try openChat("reading")
        XCTAssertTrue(app.navigationBars["Reading"].waitForExistence(timeout: 8), app.debugDescription)
        let history = app.scrollViews["chat-history"]
        let latest = chatRows(app, containing: "Live channel ready").firstMatch
        let jump = app.buttons["chat-jump-to-latest"]
        let editor = app.textViews["chat-composer"]
        XCTAssertFalse(jump.exists, "The latest message is already visible on opening.")
        history.swipeDown(velocity: .fast)
        XCTAssertTrue(jump.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(jump.isHittable)
        let title = app.buttons["fixed-chat-title"]
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "The title hides while moving into older history.")
        XCTAssertTrue(app.navigationBars["Reading"].exists, "The navigation bar stays in place.")
        let start = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        let towardLatest = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.43))
        start.press(forDuration: 0.08, thenDragTo: towardLatest, withVelocity: .slow, thenHoldForDuration: 0.25)
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Reversing toward newer messages shows the title before the tail.")
        XCTAssertTrue(jump.exists, "The return arrow remains available until near the tail.")
        let mode = app.buttons["composer-mode"]
        XCTAssertTrue(mode.exists)
        XCTAssertLessThan(jump.frame.maxY, editor.frame.minY, "The button belongs above the editor.")
        XCTAssertEqual(jump.frame.midY, mode.frame.midY, accuracy: 3, "The arrow shares the Agent row.")
        XCTAssertGreaterThan(history.frame.maxY, mode.frame.midY,
                             "The glass Agent row must overlap the transcript, not an empty gutter.")
        XCTAssertGreaterThan(jump.frame.midX, editor.frame.midX + 60)
        let viewportBeforeJump = history.frame
        let composerBeforeJump = editor.frame.minY
        capture("Jump to latest at the right edge of the Agent row")
        jump.tap()
        waitUntil("Jump to latest returns to the newest visible message.") {
            latest.exists && latest.frame.maxY < editor.frame.minY && latest.frame.minY > 50
        }
        XCTAssertTrue(jump.waitForNonExistence(timeout: 5))
        XCTAssertLessThan(latest.frame.maxY, mode.frame.minY,
                          "At rest the latest message stays clear of the glass row.")
        XCTAssertEqual(history.frame.height, viewportBeforeJump.height, accuracy: 2,
                       "Hiding the arrow must not change the viewport's height.")
        XCTAssertEqual(editor.frame.minY, composerBeforeJump, accuracy: 2,
                       "The composer stays put while the transcript scrolls.")
        capture("Jump button disappears at latest message")
    }

    @MainActor
    func testManualReturnToLatestKeepsTitleAfterBounce() throws {
        let app = try openChat("reading", landscape: UIDevice.current.userInterfaceIdiom == .pad)
        let history = app.scrollViews["chat-history"]
        let title = app.buttons["fixed-chat-title"]
        let jump = app.buttons["chat-jump-to-latest"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        let latest = chatRows(app, containing: "Live channel ready").firstMatch
        waitUntil("Open at the tail before the gesture.") { latest.isHittable && !jump.exists }

        let lower = history.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.72))
        let upper = history.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.38))
        upper.press(forDuration: 0.08, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.20)
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        XCTAssertTrue(jump.exists)

        history.swipeUp(velocity: .fast)
        waitUntil("Manually scroll to the tail; do not tap the jump arrow.") { latest.isHittable && !jump.exists }
        // Swipe over the bottom edge once more. UIKit must finish settling
        // with the title still in place, not treat the spring as a new drag.
        history.swipeUp(velocity: .fast)
        XCTAssertTrue(title.exists && title.isHittable)
        XCTAssertFalse(jump.exists)
        upper.press(forDuration: 0.08, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.20)
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "A new intentional upward browse still hides it.")
    }

    @MainActor
    func testPhoneComposerClearsBottomChrome() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Tests the phone bottom gutter.")
        let app = try openChat("composer-review", fixture: "00000000-0000-4000-8000-000000000194")
        let send = app.buttons["chat-send"]
        let editor = app.textViews["chat-composer"]
        let window = app.windows.firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        let tabBar = app.tabBars.firstMatch
        let edge = tabBar.exists && tabBar.isHittable ? tabBar.frame.minY : window.frame.maxY
        let restingGap = edge - send.frame.maxY
        XCTAssertGreaterThanOrEqual(restingGap, 8, "Leave a visual gutter between the composer and bottom tab chrome.")
        XCTAssertLessThanOrEqual(restingGap, tabBar.exists && tabBar.isHittable ? 24 : 54,
                                 "Do not add a second large gap beyond the native safe area.")
        print("Resting composer clearance: \(restingGap) pt")
        capture("Phone composer with bottom gutter")
        editor.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
        XCTAssertLessThanOrEqual(send.frame.maxY, keyboard.frame.minY + 2)
    }

    @MainActor
    func testPadComposerHasRestingBottomGutter() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Tests the iPad bottom gutter.")
        let app = try openChat("composer-review", landscape: true, inspectKeyboard: true)
        let editor = app.textViews["chat-composer"]
        let send = app.buttons["chat-send"]
        let window = app.windows.firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 8))
        let keyboard = app.keyboards.firstMatch
        let sideRail = app.buttons["workspace-side-tab-chats"]
        XCTAssertTrue(sideRail.waitForExistence(timeout: 8))
        func bottomGap() -> CGFloat { window.frame.maxY - send.frame.maxY }
        var restingGap = bottomGap()
        var stableSamples = 0
        waitUntil("The iPad navigation and its resting composer must finish laying out.") {
            let next = bottomGap()
            stableSamples = !keyboard.exists && abs(restingGap - next) <= 0.5 ? stableSamples + 1 : 0
            restingGap = next
            return stableSamples >= 3
        }
        XCTAssertGreaterThanOrEqual(restingGap, 14,
                                    "The resting input hugs neither the iPad window edge nor the home indicator.")
        func keyboardState() -> String { editor.value as? String ?? "<unavailable>" }
        let restingKeyboardState = keyboardState()
        let initialWindow = window.frame
        let initialSend = send.frame
        let initialEditor = editor.frame
        let history = app.scrollViews["chat-history"]
        let initialHistory = history.frame
        capture("iPad landscape composer with bottom gutter")
        for pass in 1...2 {
            editor.tap()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
            let hide = keyboard.buttons["Hide keyboard"].firstMatch
            // UIKit can expose the keyboard in accessibility before SwiftUI
            // finishes applying its inset. Sample one coherent, settled pair
            // of frames instead of comparing independently changing frames.
            let firstKeyboard = keyboard.frame
            let firstSend = send.frame
            let openDeadline = Date.now.addingTimeInterval(8)
            var openKeyboard = firstKeyboard
            var openSend = firstSend
            var stableOpenSamples = 0
            repeat {
                let nextKeyboard = keyboard.frame
                let nextSend = send.frame
                let aboveKeyboard = nextSend.maxY <= nextKeyboard.minY + 2
                let movedUp = nextSend.maxY < window.frame.maxY - restingGap - 60
                let steady = abs(nextKeyboard.minY - openKeyboard.minY) <= 0.5
                    && abs(nextSend.maxY - openSend.maxY) <= 0.5
                stableOpenSamples = aboveKeyboard && movedUp && steady && hide.isHittable ? stableOpenSamples + 1 : 0
                openKeyboard = nextKeyboard
                openSend = nextSend
                if stableOpenSamples >= 2 { break }
                RunLoop.current.run(until: Date.now.addingTimeInterval(0.15))
            } while Date.now < openDeadline
            let openingReport = "Opening (pass \(pass)): keyboard \(firstKeyboard) → \(openKeyboard); "
                + "send \(firstSend) → \(openSend); samples \(stableOpenSamples); \(keyboardState())"
            XCTAssertLessThanOrEqual(openSend.maxY, openKeyboard.minY + 2, openingReport)
            XCTAssertLessThan(openSend.maxY, window.frame.maxY - restingGap - 60, openingReport)
            XCTAssertGreaterThanOrEqual(stableOpenSamples, 2, openingReport)
            let openKeyboardState = keyboardState()
            hide.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))

            // This remains the original 2 pt / 12 second gate. Report the
            // measured frames in the first assertion so Cloud's issue view
            // is useful even if the XCResult attachment cannot be opened.
            let deadline = Date.now.addingTimeInterval(12)
            while abs(bottomGap() - restingGap) > 2, Date.now < deadline {
                RunLoop.current.run(until: Date.now.addingTimeInterval(0.15))
            }
            let finalWindow = window.frame
            let finalSend = send.frame
            let finalEditor = editor.frame
            let finalHistory = history.frame
            let actualGap = finalWindow.maxY - finalSend.maxY
            let hiddenKeyboardState = keyboardState()
            var appDismiss = "not needed"
            if abs(actualGap - restingGap) > 2 {
                // Keep the original Hide Keyboard result. Separately try the
                // transcript's existing tap-to-dismiss, without refocusing first.
                history.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.42)).tap()
                let recoveryDeadline = Date.now.addingTimeInterval(3)
                while abs(bottomGap() - restingGap) > 2, Date.now < recoveryDeadline {
                    RunLoop.current.run(until: Date.now.addingTimeInterval(0.15))
                }
                appDismiss = "gap=\(bottomGap()), \(keyboardState())"
            }
            let summary = "Gutter: \(restingGap) → \(actualGap) pt (pass \(pass)); "
                + "window \(initialWindow) → \(finalWindow); send \(initialSend) → \(openSend) → \(finalSend); "
                + "editor \(initialEditor) → \(finalEditor); history \(initialHistory) → \(finalHistory); keyboard \(openKeyboard); "
                + "rest [\(restingKeyboardState)] shown [\(openKeyboardState)] "
                + "hidden [\(hiddenKeyboardState)] app tap [\(appDismiss)]"
            XCTAssertEqual(actualGap, restingGap, accuracy: 2, summary)
            XCTAssertTrue(hiddenKeyboardState.contains("focus=false"), summary)
            XCTAssertEqual(finalEditor.minY, initialEditor.minY, accuracy: 2, summary)
            XCTAssertEqual(finalHistory.maxY, initialHistory.maxY, accuracy: 2, summary)
            XCTAssertTrue(sideRail.isHittable, "Closing the keyboard preserves access to the side rail.")
        }
    }

    @MainActor
    func testJumpToLatestSurvivesKeyboardDismissal() throws {
        let app = try openChat("reading")
        let history = app.scrollViews["chat-history"]
        let editor = app.textViews["chat-composer"]
        let keyboard = app.keyboards.firstMatch
        let jump = app.buttons["chat-jump-to-latest"]
        let latest = chatRows(app, containing: "Live channel ready").firstMatch
        let previous = chatRows(app, containing: "Field note 40:").firstMatch

        func latestIsVisible() -> Bool {
            latest.exists && latest.isHittable && previous.exists && previous.isHittable
                && latest.frame.maxY < editor.frame.minY
        }

        waitUntil("Opening the session should put its newest message just above the composer.") {
            latestIsVisible() && editor.frame.minY - latest.frame.maxY < 95
        }
        let restingGap = latest.frame.minY - previous.frame.maxY
        let restingTail = editor.frame.minY - latest.frame.maxY
        for attempt in 1...3 {
            history.swipeDown(velocity: .fast)
            XCTAssertTrue(jump.waitForExistence(timeout: 6))
            editor.tap()
            if attempt == 1 { editor.typeText("Keep this draft") }
            XCTAssertTrue(keyboard.waitForExistence(timeout: 6))
            XCTAssertTrue(jump.isHittable, "Opening the keyboard must not pretend the reader returned to the bottom.")
            jump.tap()
            waitUntil("The latest messages should be visible while the keyboard is open.", latestIsVisible)
            XCTAssertTrue(keyboard.exists, "Jump to latest should not dismiss the active keyboard.")
            let title = app.navigationBars["Reading"]
            let window = app.windows.firstMatch
            // Tap the empty trailing gutter safely below the native Back
            // button rather than allowing the scroll view's estimated frame
            // to determine a coordinate during a keyboard transition.
            let point = CGVector(dx: editor.frame.maxX - window.frame.minX - 12,
                                 dy: (title.frame.maxY + editor.frame.minY) / 2 - window.frame.minY)
            window.coordinate(withNormalizedOffset: .zero).withOffset(point).tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 6))
            XCTAssertTrue(title.exists, "Dismissing the keyboard must stay in the same conversation.")
            waitUntil("The transcript should stay at the latest message after keyboard dismissal.", latestIsVisible)
            XCTAssertTrue(jump.waitForNonExistence(timeout: 4))
            XCTAssertEqual(latest.frame.minY - previous.frame.maxY, restingGap, accuracy: 4)
            XCTAssertEqual(editor.frame.minY - latest.frame.maxY, restingTail, accuracy: 6)
            XCTAssertFalse(app.buttons["chat-recover-viewport"].exists)
            XCTAssertTrue((editor.value as? String ?? "").contains("Keep this draft"))
        }
        capture("Latest messages and draft after repeated keyboard dismissal")
    }

    @MainActor
    func testIncomingStreamDoesNotMoveReadingPosition() async throws {
        let fixture = UUID().uuidString
        let app = try openChat("reading", fixture: fixture)
        let history = app.scrollViews["chat-history"]
        let jump = app.buttons["chat-jump-to-latest"]
        let editor = app.textViews["chat-composer"]
        let old = chatRows(app, containing: "Field note 1:").firstMatch
        for _ in 0..<18 {
            if old.exists && old.isHittable { break }
            history.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(old.exists && old.isHittable)
        XCTAssertTrue(jump.waitForExistence(timeout: 5))
        let y = old.frame.minY
        let fixtureEnvironment = ProcessInfo.processInfo.environment
        let scheme = fixtureEnvironment["TM_UI_FIXTURE_HTTP"] == "1" ? "http" : "https"
        let port = fixtureEnvironment["TM_UI_FIXTURE_PORT"].flatMap(UInt16.init) ?? 18443
        let url = try XCTUnwrap(URL(string: "\(scheme)://127.0.0.1:\(port)/test-\(fixture)/api/claudes/reading/test-live-update"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        try await Task.sleep(for: .seconds(4))
        XCTAssertTrue(jump.isHittable, "Live updates must not resume following.")
        XCTAssertEqual(old.frame.minY, y, accuracy: 4)
        let finished = app.descendants(matching: .any).matching(identifier: "chat-status-section-finished").firstMatch
        if UIDevice.current.userInterfaceIdiom == .phone {
            goBack(in: app, destination: "All Chats")
            XCTAssertTrue(finished.waitForExistence(timeout: 8),
                          "A selected chat stays unread if the latest output was not visible.")
            let reading = app.buttons["chat-session-reading"]
            XCTAssertTrue(reading.waitForExistence(timeout: 8))
            reading.tap()
            XCTAssertTrue(jump.waitForExistence(timeout: 8), "Reopening restores the earlier reading position.")
        }
        jump.tap()
        let latest = chatRows(app, containing: "External update: progress received.").firstMatch
        waitUntil("Jump should reveal the final response once.") {
            latest.exists && latest.frame.minY > 50 && latest.frame.maxY < editor.frame.minY
        }
        XCTAssertEqual(chatRows(app, containing: "External update: progress received.").count, 1)
        XCTAssertFalse(jump.exists)
        if UIDevice.current.userInterfaceIdiom == .phone {
            goBack(in: app, destination: "All Chats")
            XCTAssertTrue(finished.waitForNonExistence(timeout: 8), "Viewing the actual latest reply clears Finished.")
            XCTAssertTrue(app.buttons["chat-session-reading"].exists)
        }
    }

    @MainActor
    func testWideChatKeyboardLeavesStopReplyUnobstructed() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000057"
        let app = try openChat("working", landscape: true, fixture: fixture)
        try XCTSkipIf(app.windows.firstMatch.frame.width < 850, "Requires a wide workspace.")
        let editor = app.textViews["chat-composer"]
        editor.tap()
        let keyboard = app.keyboards.firstMatch
        let stop = app.buttons["Stop reply"].firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
        XCTAssertTrue(stop.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["workspace-hide-keyboard"].exists)
        waitUntil("Stop must stay tappable above the keyboard.") {
            stop.isHittable && stop.frame.maxY <= keyboard.frame.minY + 2
        }
        stop.tap()
        XCTAssertTrue(app.buttons["chat-send"].waitForExistence(timeout: 10))
        if !keyboard.exists { editor.tap() }
        editor.typeText("Keep my draft")
        let systemHide = keyboard.buttons["Hide keyboard"].firstMatch
        XCTAssertTrue(systemHide.waitForExistence(timeout: 8), app.debugDescription)
        systemHide.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        XCTAssertTrue((editor.value as? String ?? "").contains("Keep my draft"))
    }

    @MainActor
    func testTranscriptTapDismissesKeyboardWithoutClearingDraft() throws {
        let app = try openChat("sample", fixture: "00000000-0000-4000-8000-000000000006")
        let editor = app.textViews["chat-composer"]
        let keyboard = app.keyboards.firstMatch
        editor.tap()
        editor.typeText("Keep this draft")
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        // Select via the native edit menu. Software keyboards can ignore
        // Shift-left, leaving the caret unchanged before the test even starts.
        editor.tap()
        let selectAll = app.menuItems["Select All"]
        if !selectAll.waitForExistence(timeout: 2) { editor.press(forDuration: 1) }
        XCTAssertTrue(selectAll.waitForExistence(timeout: 4))
        selectAll.tap()
        waitForValue("Keep this draft [0,15]", in: editor)
        // The system toolbar overlaps the trailing edge of the scroll view.
        let history = app.scrollViews["chat-history"]
        let blank = CGVector(dx: editor.frame.maxX - history.frame.minX - 8, dy: history.frame.height * 0.20)
        history.coordinate(withNormalizedOffset: .zero).withOffset(blank).tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        waitForValue("Keep this draft [0,15]", in: editor)
    }

    @MainActor
    func testFocusedComposerDoesNotSwallowMarkdownLink() throws {
        try verifyInAppWebNavigation()
    }

    @MainActor
    func testInAppWebBrowserReusesSOCKS5Proxy() throws {
        try verifyInAppWebNavigation(proxyKind: "socks5")
    }

    @MainActor
    func testInAppWebBrowserReusesHTTPProxy() throws {
        try verifyInAppWebNavigation(proxyKind: "httpProxy")
    }

    @MainActor
    private func verifyInAppWebNavigation(proxyKind: String? = nil) throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000007"
        let app = try openChat("sample", fixture: fixture, proxyKind: proxyKind)
        let editor = app.textViews["chat-composer"]
        editor.tap()
        editor.typeText("keep me")
        let link = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Local fixture'")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        XCTAssertTrue(app.staticTexts["Server route preserved"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Fragment preserved"].exists)
        XCTAssertEqual(app.state, .runningForeground, "HTTP(S) links stay inside the app")
        capture("In-app WebView opens rebased loopback link")
        let close = app.buttons["workspace-browser-close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        waitForValue("keep me", in: editor)
    }

    @MainActor
    func testChatRotationKeepsTailDraftAndSessionTools() throws {
        let app = try openChat("reading")
        defer { XCUIDevice.shared.orientation = .portrait }
        let editor = app.textViews["chat-composer"]
        let history = app.scrollViews["chat-history"]
        let tail = chatRows(app, containing: "Live channel ready").firstMatch
        editor.tap()
        editor.typeText("rotate this draft")
        waitUntil("The keyboard should leave the newest bubble above the editor.") {
            tail.isHittable && tail.frame.maxY < editor.frame.minY
        }
        history.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.23)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            waitUntil("Keep the selected chat and its latest row across width changes.") {
                (app.frame.width > app.frame.height) == orientation.isLandscape
                    && editor.exists && tail.exists && tail.isHittable && tail.frame.maxY < editor.frame.minY
            }
            waitForValue("rotate this draft", in: editor)
            XCTAssertFalse(app.buttons["chat-jump-to-latest"].exists)
            XCTAssertEqual(app.buttons.matching(identifier: "composer-workers").count, 1)
            XCTAssertEqual(app.buttons.matching(identifier: "composer-settings").count, 1)
        }
    }

    @MainActor
    func testSendWhileReadingImmediatelyRevealsLatest() throws {
        let app = try openChat("reading")
        let history = app.scrollViews["chat-history"]
        let jump = app.buttons["chat-jump-to-latest"]
        let editor = app.textViews["chat-composer"]
        let initialTail = chatRows(app, containing: "Live channel ready").firstMatch
        waitUntil("A long conversation should open at the latest message without a gesture.") {
            initialTail.exists && initialTail.frame.minY > history.frame.minY && initialTail.frame.maxY < editor.frame.minY
        }
        history.swipeDown(velocity: .fast)
        XCTAssertTrue(jump.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("Sent while reading")
        app.buttons["chat-send"].tap()
        let echo = chatRows(app, containing: "Sent while reading").matching(NSPredicate(format: "label CONTAINS 'You'")).firstMatch
        waitUntil("Sending should show the new message at the bottom in the same chat.") {
            echo.exists && echo.frame.minY > history.frame.minY && echo.frame.maxY < editor.frame.minY
        }
        XCTAssertFalse(jump.exists)
        capture("Sent while reading with keyboard")
    }

    @MainActor
    func testAlreadyAtBottomFollowsExternalStreamingReply() async throws {
        try await verifyExternalStreamingAfterReturningToTail(manual: nil)
    }

    @MainActor
    func testManualReturnFollowsExternalStreamingReply() async throws {
        try await verifyExternalStreamingAfterReturningToTail(manual: true)
    }

    @MainActor
    func testJumpButtonFollowsExternalStreamingReply() async throws {
        try await verifyExternalStreamingAfterReturningToTail(manual: false)
    }

    @MainActor
    private func verifyExternalStreamingAfterReturningToTail(manual: Bool?) async throws {
        let fixture = UUID().uuidString
        let app = try openChat("reading", landscape: UIDevice.current.userInterfaceIdiom == .pad, fixture: fixture)
        let history = app.scrollViews["chat-history"]
        let editor = app.textViews["chat-composer"]
        let initialTail = chatRows(app, containing: "Live channel ready").firstMatch
        let jump = app.buttons["chat-jump-to-latest"]
        let title = app.buttons["fixed-chat-title"]
        waitUntil("Latest message is already on screen.") {
            initialTail.exists && initialTail.frame.minY > history.frame.minY && initialTail.frame.maxY < editor.frame.minY
        }
        if let manual {
            let lower = history.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.72))
            let upper = history.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.38))
            upper.press(forDuration: 0.08, thenDragTo: lower, withVelocity: .slow, thenHoldForDuration: 0.20)
            XCTAssertTrue(jump.waitForExistence(timeout: 5), "The reader must actually leave the tail.")
            if manual {
                history.swipeUp(velocity: .fast)
            } else {
                jump.tap()
            }
            waitUntil("Return to the real final message before the external stream.") {
                initialTail.isHittable && initialTail.frame.maxY < editor.frame.minY && !jump.exists
            }
            XCTAssertTrue(title.exists && title.isHittable)
        }
        let fixtureEnvironment = ProcessInfo.processInfo.environment
        let scheme = fixtureEnvironment["TM_UI_FIXTURE_HTTP"] == "1" ? "http" : "https"
        let port = fixtureEnvironment["TM_UI_FIXTURE_PORT"].flatMap(UInt16.init) ?? 18443
        let url = try XCTUnwrap(URL(string: "\(scheme)://127.0.0.1:\(port)/test-\(fixture)/api/claudes/reading/test-live-update"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer simulator-only", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let preview = app.descendants(matching: .any).matching(identifier: "chat-stream-preview").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(preview.isHittable)
        XCTAssertLessThan(preview.frame.maxY, editor.frame.minY)
        XCTAssertFalse(app.buttons["chat-jump-to-latest"].exists)
        let latest = chatRows(app, containing: "External update: progress received.").firstMatch
        waitUntil("Incoming reply remains in view without tapping jump.") {
            latest.exists && latest.frame.minY > history.frame.minY && latest.frame.maxY < editor.frame.minY
        }
        XCTAssertFalse(preview.exists)
        XCTAssertFalse(app.buttons["chat-jump-to-latest"].exists)
    }

    @MainActor
    func testMixedTranscriptKeepsNativeScrollExtentStable() throws {
        let landscape = ProcessInfo.processInfo.environment["TM_GALLERY_MODE"] == "landscape"
        let app = try openChat("scroll-stress", landscape: landscape)
        let history = app.scrollViews["chat-history"]
        let extent = app.staticTexts["chat-scroll-extent"]
        let latest = chatRows(app, containing: "Live channel ready").firstMatch
        waitUntil("Mixed transcript finishes its initial layout.") {
            extent.exists && (Int(extent.label) ?? 0) > 1_000 && latest.exists && latest.isHittable
        }
        let initial = try XCTUnwrap(Int(extent.label))
        for _ in 0..<5 {
            history.swipeDown(velocity: .fast)
            let current = try XCTUnwrap(Int(extent.label))
            XCTAssertEqual(Double(current), Double(initial), accuracy: 2,
                           "Scrolling through differently sized rows must not change the native thumb size.")
        }
        let jump = app.buttons["chat-jump-to-latest"]
        XCTAssertTrue(jump.isHittable)
        jump.tap()
        waitUntil("Return to latest with no empty viewport.") { latest.isHittable && !jump.exists }
    }

    @MainActor
    func testForegroundKeepsTranscriptReadingPositionAndFollowsTail() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "Requires iPhone.")
        let app = try openChat("scroll-stress")
        let history = app.scrollViews["chat-history"]
        let offset = app.staticTexts["chat-scroll-offset"]
        let tail = chatRows(app, containing: "Live channel ready").firstMatch
        let latest = app.buttons["chat-jump-to-latest"]
        XCTAssertTrue(offset.waitForExistence(timeout: 8))
        waitUntil("Start at the latest message.") { tail.isHittable && !latest.exists }

        history.swipeDown(velocity: .slow)
        history.swipeDown(velocity: .slow)
        waitUntil("The reader is away from the latest message.") { latest.exists && !tail.isHittable }
        let before = try XCTUnwrap(Int(offset.label))
        XCTAssertGreaterThan(before, 100, "Verify a mid-history offset, not just the top.")

        func backgroundAndReturn() {
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8)
                          || app.state == .runningBackgroundSuspended)
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        }

        backgroundAndReturn()
        waitUntil("Return to the same pixel offset instead of the latest message.") {
            guard let after = Int(offset.label) else { return false }
            return abs(after - before) <= 4 && latest.exists && !tail.isHittable
        }
        latest.tap()
        waitUntil("Reach the latest message before leaving again.") { tail.isHittable && !latest.exists }
        backgroundAndReturn()
        waitUntil("A reader already at the bottom still sees the latest message.") {
            tail.isHittable && !latest.exists
        }
    }

    @MainActor
    func testLongMixedTranscriptScrollMetric() throws {
        let app = try openChat("scroll-stress")
        let history = app.scrollViews["chat-history"]
        let latest = chatRows(app, containing: "Live channel ready").firstMatch
        let jump = app.buttons["chat-jump-to-latest"]
        XCTAssertTrue(latest.isHittable)
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: options) {
            if jump.isHittable { jump.tap() }
            // XCTest can return from tap while the lazy list is still
            // presenting the programmatic scroll. Measure finger gestures
            // only after the new viewport is visible again.
            waitUntil("The long transcript should return to its last visible row.") {
                latest.exists && latest.isHittable && !jump.exists
            }
            startMeasuring()
            for _ in 0..<3 { history.swipeDown(velocity: .fast) }
            stopMeasuring()
            XCTAssertTrue(jump.exists)
            XCTAssertFalse(app.buttons["chat-recover-viewport"].exists)
        }
    }

    @MainActor
    func testJumpToLatestStaysHiddenInShortConversation() throws {
        let app = try openChat("working")
        XCTAssertTrue(app.navigationBars["Working"].waitForExistence(timeout: 8))
        let jump = app.buttons["chat-jump-to-latest"]
        XCTAssertFalse(jump.exists)
        let editor = app.textViews["chat-composer"]
        let latest = chatRows(app, containing: "Live channel ready").firstMatch
        app.scrollViews["chat-history"].swipeDown(velocity: .slow)
        XCTAssertLessThan(latest.frame.maxY, editor.frame.minY)
        XCTAssertFalse(jump.exists)
    }

    @MainActor
    func testPullForOlderHistoryKeepsReadingAnchor() throws {
        let app = try openChat("reading")
        XCTAssertFalse(app.buttons["Load older messages"].exists)
        let history = app.scrollViews["chat-history"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        let first = chatRows(app, containing: "Field note 1:").firstMatch
        for _ in 0..<18 {
            if first.exists, first.isHittable { break }
            history.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(first.exists && first.isHittable)
        // The first row can be hittable with part of it still tucked under the
        // navigation bar. Settle at the actual top before measuring the pull.
        for _ in 0..<20 {
            let y = first.frame.minY
            let from = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.36))
            // Use points, not a viewport percentage: on a portrait iPad the
            // setup nudge must stay below the real pull-to-load threshold.
            let to = from.withOffset(CGVector(dx: 0, dy: 26))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.10)
            if abs(first.frame.minY - y) < 2 { break }
        }
        let older = chatRows(app, containing: "Archived checkpoint").firstMatch
        XCTAssertFalse(older.exists && older.isHittable, "The fixture must not start with the archived page on screen.")
        let before = first.frame.minY
        let start = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.24))
        let end = history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80))
        start.press(forDuration: 0.18, thenDragTo: end)
        // The lazy stack can materialize the newly inserted row just offscreen.
        // Wait for the server page to be incorporated, not merely for the
        // already-onscreen row to exist before the request returns.
        XCTAssertTrue(older.waitForExistence(timeout: 8))
        waitUntil("First visible message remains at the same pixel position after prepending.") {
            abs(first.frame.minY - before) <= 4
        }
        XCTAssertEqual(first.frame.minY, before, accuracy: 4)
        capture("History still anchored after pull")
        if !older.exists || !older.isHittable { history.swipeDown(velocity: .slow) }
        XCTAssertTrue(older.waitForExistence(timeout: 8))
        XCTAssertTrue(older.isHittable)
    }


    @MainActor
    func testSessionOverflowOpensModelAndInsightsDirectly() throws {
        let app = try openChat("sample", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               needsLive: false)
        func choose(_ id: String) {
            let menu = app.buttons["Conversation actions"].firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 10), app.debugDescription)
            menu.tap()
            let item = app.buttons[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 8), app.debugDescription)
            waitUntil("The actual menu action is hittable.") { item.isHittable }
            item.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)).tap()
        }
        choose("chat-menu-model")
        let model = app.buttons["model-browser-choice-harbor"].firstMatch
        XCTAssertTrue(model.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["session-model-picker"].exists, "The first page is the model catalog.")
        capture("Session overflow — direct native model browser")
        XCTAssertTrue(app.buttons["model-browser-close"].exists)
        app.buttons["model-browser-close"].tap()
        choose("chat-menu-model")
        XCTAssertTrue(model.waitForExistence(timeout: 15))
        model.tap()
        app.buttons["model-browser-use"].tap()
        let apply = app.buttons["session-model-apply"].firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: 10), app.debugDescription)
        let current = app.descendants(matching: .any).matching(identifier: "session-model-current").firstMatch
        waitForValue("orbit", in: current)
        XCTAssertTrue(apply.isEnabled)
        apply.tap()
        let confirm = app.buttons["Confirm model change"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 8)); confirm.tap()
        waitForValue("harbor", in: current)
        app.buttons["Done"].firstMatch.tap()

        choose("chat-menu-insights")
        let context = app.descendants(matching: .any)["session-context-used"].firstMatch
        XCTAssertTrue(context.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["session-model-picker"].exists, "Insights is not general settings.")
        XCTAssertFalse(app.buttons["session-compact"].exists)
        XCTAssertTrue(app.navigationBars["Insights"].exists)
        let usage = app.descendants(matching: .any)["session-usage-total"].firstMatch
        if !usage.isHittable { app.swipeUp() }
        XCTAssertTrue(usage.waitForExistence(timeout: 10))
        capture("Session overflow — direct context and usage Insights")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat-composer"].firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor
    func testSessionOverflowKeepTitleAndShareReview() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000386"
        let app = try openChat("sample", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture, needsLive: false)
        func choose(_ id: String) {
            let menu = app.buttons["Conversation actions"].firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 10), app.debugDescription)
            menu.tap()
            let item = app.buttons[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 8), app.debugDescription)
            // The compact native UIMenu has a shorter scrollable viewport
            // than its AX tree. Bring lower actions visibly inside it.
            if UIDevice.current.userInterfaceIdiom == .phone && id == "chat-menu-info" {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.52))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.22))
                start.press(forDuration: 0.12, thenDragTo: end)
            }
            // Wait for the native menu's opening animation, then hit the
            // actual row rather than trusting its transient AX hit point.
            Thread.sleep(forTimeInterval: 0.5)
            XCTAssertTrue(item.isHittable, app.debugDescription)
            item.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)).tap()
        }
        choose("chat-menu-keep-running")
        let keep = app.buttons["session-keep-running-apply"]
        XCTAssertTrue(keep.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(keep.label, "Turn on Keep Running")
        keep.tap()
        let confirm = app.buttons["Confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["session-menu-notice"].waitForExistence(timeout: 8))
        XCTAssertEqual(keep.label, "Turn off Keep Running")
        app.buttons["Done"].firstMatch.tap()

        choose("chat-menu-auto-title")
        let title = app.buttons["session-auto-title-apply"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.tap()
        let generate = app.buttons["Confirm title generation"].firstMatch
        XCTAssertTrue(generate.waitForExistence(timeout: 6))
        generate.tap()
        XCTAssertTrue(app.staticTexts["session-menu-notice"].waitForExistence(timeout: 8))
        app.buttons["Done"].firstMatch.tap()

        choose("chat-menu-share")
        let create = app.buttons["session-share-create"]
        XCTAssertTrue(create.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["session-share-url"].exists)
        create.tap()
        XCTAssertTrue(app.buttons["Create link"].waitForExistence(timeout: 6))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertFalse(app.staticTexts["session-share-url"].exists)
        create.tap()
        app.buttons["Create link"].tap()
        XCTAssertTrue(app.staticTexts["session-share-url"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["session-share-copy"].exists)
        capture("Session read-only snapshot review and explicit-copy action")
        app.buttons["Done"].firstMatch.tap()

        choose("chat-menu-info")
        XCTAssertTrue(app.staticTexts["Task Manager session ID"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["sample"].exists)
        XCTAssertTrue(app.staticTexts["/fixture/menu"].exists)
        capture("Session info identifiers and workspace")
    }

    @MainActor
    func testSessionOverflowFrequentSendExplicitSave() throws {
        let fixture = String(UUID().uuidString.prefix(23)) + "-000000000387"
        let app = try openChat("sample", landscape: UIDevice.current.userInterfaceIdiom == .pad,
                               fixture: fixture, needsLive: false)
        let menu = app.buttons["Conversation actions"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10)); menu.tap()
        let item = app.buttons["chat-menu-frequent-send"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 8)); item.tap()
        let enabled = app.switches["session-freq-enabled"].firstMatch
        XCTAssertTrue(enabled.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(enabled.value as? String, "0")
        enabled.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(enabled.value as? String, "1")
        let message = app.textViews["session-freq-message"]
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        message.tap(); message.typeText("Review fixture notes")
        app.staticTexts["Schedule"].firstMatch.tap()
        let save = app.buttons["session-freq-save"]
        if !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.waitForExistence(timeout: 8)); save.tap()
        let confirm = app.buttons["Confirm schedule"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        confirm.tap()
        XCTAssertTrue(app.staticTexts["session-menu-notice"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Next send"].exists)
        capture("Server-confirmed recurring message schedule")
    }

}
