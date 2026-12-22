import XCTest
import UIKit

final class ServerProxyUITests: XCTestCase {
    @MainActor func testScopedArtifactPreviewLoadsScriptAndAPI() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Local simulator fixture")
        #else
        continueAfterFailure = false
        guard let port = ProcessInfo.processInfo.environment["TM_PROXY_WORKSPACE"] else { throw XCTSkip("Requires the isolated workspace proxy fixture") }
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launch()
        let address = app.textFields["Server URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 15))
        address.tap()
        address.typeText("http://test.invalid/qa-artifact")
        let picker = app.descendants(matching: .any).matching(identifier: "server-connection-route").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
        let option = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "HTTP CONNECT proxy")).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 10))
        option.tap()
        let host = app.textFields["proxy-host"]
        XCTAssertTrue(host.waitForExistence(timeout: 10))
        if !host.isHittable { app.swipeUp() }
        host.tap(); host.typeText("127.0.0.1")
        let portField = app.textFields["proxy-port"]
        if !portField.isHittable { app.swipeUp() }
        portField.tap(); portField.typeText(port)
        let connect = app.buttons["Connect"]
        if !connect.isHittable { app.swipeUp() }
        XCTAssertTrue(connect.isEnabled)
        connect.tap()
        let row = app.buttons["chat-session-sample"]
        let list = app.descendants(matching: .any).matching(identifier: "chat-session-list").firstMatch
        let all = app.buttons["chat-scope-all"]
        let deadline = Date.now.addingTimeInterval(40)
        while Date.now < deadline && !row.isHittable {
            if all.exists && all.isHittable { all.tap() }
            if list.exists && list.isHittable { list.swipeUp(velocity: .slow) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(row.isHittable)
        row.tap()
        let artifacts = app.buttons["composer-artifacts"]
        XCTAssertTrue(artifacts.waitForExistence(timeout: 15))
        artifacts.tap()
        let report = app.buttons["artifact-row-report-art"]
        XCTAssertTrue(report.waitForExistence(timeout: 10))
        XCTAssertFalse(app.webViews.firstMatch.exists)
        report.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Preview: Change report"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(web.staticTexts["Scoped script loaded"].waitForExistence(timeout: 8))
        XCTAssertTrue(web.staticTexts["Scoped API loaded"].waitForExistence(timeout: 8))
        XCTAssertTrue(web.staticTexts["Alternate transports disabled"].waitForExistence(timeout: 8))
        web.buttons["Open preview"].tap()
        XCTAssertTrue(web.staticTexts["Artifact preview loaded"].waitForExistence(timeout: 8))
        app.buttons["artifact-preview-done"].tap()
        XCTAssertTrue(report.waitForExistence(timeout: 8))
        #endif
    }

    @MainActor func testHTTPAndSOCKS5HealthAndRestore() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Local simulator fixture")
        #else
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let http = environment["TM_PROXY_HTTP"], let socks = environment["TM_PROXY_SOCKS"] else { throw XCTSkip("Requires the isolated HTTP and SOCKS5 fixtures") }
        for (label, port, path) in [("HTTP CONNECT proxy", http, "qa-http"), ("SOCKS5 proxy", socks, "qa-socks")] {
            let app = XCUIApplication()
            XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
            app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
            app.launch()
            let address = app.textFields["Server URL"]
            XCTAssertTrue(address.waitForExistence(timeout: 15))
            address.tap()
            address.typeText("http://test.invalid/" + path)
            let picker = app.descendants(matching: .any).matching(identifier: "server-connection-route").firstMatch
            XCTAssertTrue(picker.waitForExistence(timeout: 10))
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
            let option = app.descendants(matching: .any).matching(NSPredicate(format:"label == %@", label)).firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 10))
            option.tap()
            let host = app.textFields["proxy-host"]
            XCTAssertTrue(host.waitForExistence(timeout: 10))
            if !host.isHittable { app.swipeUp() }
            host.tap()
            host.typeText("127.0.0.1")
            let portField = app.textFields["proxy-port"]
            if !portField.isHittable { app.swipeUp() }
            portField.tap()
            portField.typeText(port)
            let auth = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Authentication")).firstMatch
            if !auth.isHittable { app.swipeUp() }
            auth.tap()
            let secret = app.secureTextFields["Optional access token"]
            XCTAssertTrue(secret.waitForExistence(timeout: 8))
            if !secret.isHittable { app.swipeUp() }
            secret.tap()
            secret.typeText("local-test-token")
            let connect = app.buttons["Connect"]
            if !connect.isHittable { app.swipeUp() }
            XCTAssertTrue(connect.isEnabled)
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = label + " native connection form"
            attachment.lifetime = .keepAlways
            add(attachment)
            connect.tap()
            XCTAssertTrue(address.waitForNonExistence(timeout: 20), "Proxy route must pass a real API health check.")
            app.terminate()
            app.launchArguments = []
            app.launch()
            let chats = app.buttons.matching(NSPredicate(format: "label == %@", "Chats")).firstMatch
            let work = app.descendants(matching: .any).matching(identifier: "chat-session-list").firstMatch
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline && !chats.exists && !work.exists {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
            XCTAssertTrue(chats.exists || work.exists, "Pinned proxy persists across cold launch.")
            app.terminate()
        }
        #endif
    }
}
