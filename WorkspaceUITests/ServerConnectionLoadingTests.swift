import XCTest
import UIKit

final class ServerConnectionLoadingTests: XCTestCase {
    @MainActor func testConnectingProgressIsCentered() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Requires a local simulator fixture.")
        #else
        continueAfterFailure = false
        guard let port = ProcessInfo.processInfo.environment["TM_SLOW_HEALTH_PORT"] else { throw XCTSkip("Requires the isolated slow health fixture") }
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launch()
        let address = app.textFields["Server URL"]
        XCTAssertTrue(address.waitForExistence(timeout: 12))
        address.tap()
        address.typeText("http://127.0.0.1:" + port)
        let connect = app.buttons["Connect"]
        XCTAssertTrue(connect.isEnabled)
        connect.tap()
        let loading = app.descendants(matching: .any).matching(identifier:"server-connection-loading").firstMatch
        XCTAssertTrue(loading.waitForExistence(timeout: 5))
        let window = app.windows.firstMatch.frame
        let frame = loading.frame
        XCTAssertLessThan(abs(frame.midX - window.midX), 30, "Loading is horizontally centered.")
        XCTAssertLessThan(abs(frame.midY - window.midY), 100, "Loading is centered on the readable viewport rather than a form row.")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Centered native connection loading"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(loading.waitForNonExistence(timeout: 15))
        XCTAssertTrue(address.waitForNonExistence(timeout: 15))
        #endif
    }
}
