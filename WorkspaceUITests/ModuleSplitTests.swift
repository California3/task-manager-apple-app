import XCTest
import UIKit

final class ModuleSplitTests: XCTestCase {
    @MainActor
    func testWideWikiAndTodosKeepListWhenDetailOpens() throws {
        try openModules(book: false)
    }

    @MainActor
    func testBookWikiAndTodosKeepListWhenDetailOpens() throws {
        try openModules(book: true)
    }

    @MainActor
    private func openModules(book: Bool) throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Uses a local Wiki and Todos fixture")
        #else
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["-taskManagerDemo", "NO", "-taskManagerServer", ""]
        app.launchEnvironment["TM_UI_FIXTURE"] = UUID().uuidString
        app.launchEnvironment["TM_UI_FIXTURE_PORT"] = "18446"
        if book { app.launchEnvironment["TM_UI_DUO_BOOK"] = "1" }
        app.launch()

        func assertPanes(_ name: String, row: XCUIElement, body: XCUIElement) {
            XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
            row.tap()
            XCTAssertTrue(body.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(row.isHittable, "The list should stay usable after opening a detail")
            XCTAssertLessThan(row.frame.midX, body.frame.midX)
            let id = name + (book ? "-book-detail" : "-split-detail")
            let pane = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(pane.exists)
            let searchID = name == "wiki" ? "wiki-search" : "todo-sidebar-search"
            let search = app.descendants(matching: .any)[searchID].firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertLessThanOrEqual(search.frame.maxX, pane.frame.minX + 1,
                                     "Search must stay inside the directory, not span the detail pane.")
            XCTAssertGreaterThan(search.frame.midY, app.windows.firstMatch.frame.midY,
                                 "The native directory search floats at the bottom like Mail.")
            let divider = app.descendants(matching: .any)["module-split-divider"].firstMatch
            if book {
                XCTAssertTrue(pane.exists)
                let screen = app.windows.firstMatch.frame
                XCTAssertLessThan(abs(pane.frame.minX - screen.midX), 45)
                XCTAssertFalse(divider.exists, "On a simulated half fold the divider is pinned to the hinge.")
            } else {
                XCTAssertTrue(divider.waitForExistence(timeout: 5), app.debugDescription)
                let originalX = divider.frame.midX
                let handle = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                handle.press(forDuration: 0.12, thenDragTo: handle.withOffset(CGVector(dx: 68, dy: 0)))
                XCTAssertGreaterThan(divider.frame.midX - originalX, 25,
                                     "\(name): dragging the divider must resize the directory")
                XCTAssertTrue(body.exists, "Resizing preserves the selected detail.")
            }
        }

        let wiki = app.buttons["Wiki"].firstMatch
        XCTAssertTrue(wiki.waitForExistence(timeout: 12))
        wiki.tap()
        assertPanes("wiki", row: app.buttons["wiki-page-fixture-wiki"].firstMatch,
                    body: app.staticTexts["Synthetic evidence"].firstMatch)

        let more = app.buttons["More"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        let todos = app.buttons["more-module-todos"].firstMatch
        XCTAssertTrue(todos.waitForExistence(timeout: 10))
        todos.tap()
        assertPanes("todos", row: app.buttons["workspace-item-todo-waiting"].firstMatch,
                    body: app.staticTexts["Waiting Todo detail fetched"].firstMatch)
        let selected = app.buttons["workspace-item-todo-waiting"].firstMatch
        let list = app.descendants(matching: .any)["todos-split-list"].firstMatch
        XCTAssertTrue(selected.isSelected)
        try assertPaneSelectionGutters(in: app.windows.firstMatch, list: list, selected: selected, title: "Todos")
        let next = app.buttons["workspace-item-todo-cancelled"].firstMatch
        XCTAssertTrue(next.isHittable)
        next.tap()
        XCTAssertTrue(app.staticTexts["Archived Todo detail fetched"].firstMatch.waitForExistence(timeout: 10))
        #endif
    }
}

extension XCTestCase {
    @MainActor
    func assertRightRailMatchesCanvas(_ app: XCUIApplication, _ title: String,
                                      file: StaticString = #filePath, line: UInt = #line) throws {
        guard app.buttons["workspace-side-tab-more"].exists else { return }
        let window = app.windows.firstMatch
        let bounds = window.frame
        let screenshot = window.screenshot()
        let image = screenshot.image
        func color(_ inset: CGFloat) throws -> [UInt8] {
            let x = (bounds.width - inset) * image.size.width / bounds.width
            let y = image.size.height * 0.42
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let pixel = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format)
                .image { _ in image.draw(at: CGPoint(x: -x, y: -y)) }.cgImage)
            var rgba = [UInt8](repeating: 0, count: 4)
            let drew = rgba.withUnsafeMutableBytes { bytes in
                guard let c = CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                        bitsPerComponent: 8, bytesPerRow: 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                c.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                return true
            }
            XCTAssertTrue(drew, file: file, line: line)
            return Array(rgba.prefix(3))
        }
        let pane = try color(70)
        let rail = try color(28)
        let largest = zip(pane, rail).map { abs(Int($0.0) - Int($0.1)) }.max() ?? 0
        if largest > 3 {
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = "\(title) rail color mismatch"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertLessThanOrEqual(largest, 3, "\(title) pane: \(pane), rail: \(rail)", file: file, line: line)
    }

    @MainActor
    func assertPaneSelectionGutters(in window: XCUIElement, list: XCUIElement,
                                   selected: XCUIElement, title: String) throws {
        // Native list accessibility hit areas can extend past the visible
        // selection, so check the actual pixels on either side.
        let screenshot = window.screenshot()
        let clip = XCTAttachment(screenshot: screenshot)
        clip.name = "\(title) symmetric selection gutters"
        clip.lifetime = .keepAlways
        add(clip)
        let image = screenshot.image
        let pane = list.frame
        let viewport = window.frame
        let y = (selected.frame.midY - viewport.minY) * image.size.height / viewport.height
        func brightness(_ x: CGFloat) throws -> Double {
            let px = (x - viewport.minX) * image.size.width / viewport.width
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let pixel = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format)
                .image { _ in image.draw(at: CGPoint(x: -px, y: -y)) }.cgImage)
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let rgb = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
            return (Double(rgb[0]) + Double(rgb[1]) + Double(rgb[2])) / 3
        }
        let leftEdge = try brightness(pane.minX + 5)
        let rightEdge = try brightness(pane.maxX - 5)
        let leftFill = try brightness(pane.minX + 19)
        let rightFill = try brightness(pane.maxX - 19)
        XCTAssertEqual(leftEdge, rightEdge, accuracy: 3, "\(title): no colored selection at either edge")
        XCTAssertEqual(leftFill, rightFill, accuracy: 3, "\(title): inset selection is balanced")
        XCTAssertGreaterThan(abs(leftFill - leftEdge), 2, "\(title): visible leading gutter")
        XCTAssertGreaterThan(abs(rightFill - rightEdge), 2, "\(title): visible divider-side gutter")
    }
}
