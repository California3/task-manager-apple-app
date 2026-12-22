import XCTest
import UIKit

final class EmbeddedTailnetUIProbeTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
    }

    @MainActor func testEmbeddedRouteIsExplicitAndRestoresOnColdLaunch() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Local simulator fixture")
        #else
        let environment = ProcessInfo.processInfo.environment
        guard let control = environment["TM_TAILNET_LOCAL_TEST_CONTROL"] else { throw XCTSkip("Requires the isolated Tailnet control fixture") }
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment = ["TM_TAILNET_LOCAL_TEST_CONTROL": control]
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        let address = app.textFields["Server URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 12))
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertLessThanOrEqual(address.frame.width, 640, "The form must not span the full iPad landscape width.")
        }
        let start = app.buttons["tailscale-start"]
        XCTAssertFalse(start.exists, "Direct is the default and does not start the embedded node.")
        let picker = app.descendants(matching: .any)
            .matching(identifier: "server-connection-route").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: 0.5)).tap()
        let option = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Built-in Tailscale")).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 10))
        option.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        address.tap()
        address.typeText("http://100.64.0.1:8081")
        XCTAssertFalse(app.buttons["Connect"].isEnabled, "A pinned route is not allowed before Tailscale is ready.")
        if !start.isHittable { app.swipeUp() }
        start.tap()
        let ready = app.descendants(matching: .any).matching(identifier: "tailscale-ready").firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 25))
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Tailscale connected in server settings (synthetic fixture)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let auth = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Authentication")).firstMatch
        if !auth.isHittable { app.swipeUp() }
        auth.tap()
        let secret = app.secureTextFields["Optional access token"]
        XCTAssertTrue(secret.waitForExistence(timeout: 8))
        if !secret.isHittable { app.swipeUp() }
        secret.tap()
        secret.typeText("synthetic-route")
        let connect = app.buttons["Connect"]
        if !connect.isHittable { app.swipeUp() }
        XCTAssertTrue(connect.isEnabled)
        connect.tap()
        XCTAssertTrue(address.waitForNonExistence(timeout: 30), "Connect must reach the fixture through the embedded node.")
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(address.waitForNonExistence(timeout: 30), "This check is followed by a positive workspace assertion.")
        let chats = app.buttons.matching(NSPredicate(format: "label == %@", "Chats")).firstMatch
        let work = app.descendants(matching: .any).matching(identifier: "chat-session-list").firstMatch
        let deadline = Date().addingTimeInterval(35)
        while Date() < deadline && !chats.exists && !work.exists {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertTrue(chats.exists || work.exists, "A saved pinned route must restore a real workspace, not just hide the form.")
        // A genuine App lifecycle transition, without switching networks.
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(chats.waitForExistence(timeout: 12) || work.exists)

        // Relaunch without the test control service. The previously selected
        // route must stay pinned, not become a Direct connection.
        app.terminate()
        app.launchEnvironment = ["TM_TAILNET_LOCAL_TEST_CONTROL": "http://127.0.0.1:1"]
        app.launch()
        XCTAssertTrue(address.waitForExistence(timeout: 15))
        XCTAssertEqual(address.value as? String, "http://100.64.0.1:8081")
        XCTAssertFalse(app.buttons["Connect"].isEnabled)
        XCTAssertFalse(work.exists)
        #endif
    }
}
