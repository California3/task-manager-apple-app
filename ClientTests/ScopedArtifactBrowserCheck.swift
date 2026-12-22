import AppKit
import Foundation
import WebKit

@main struct ScopedArtifactBrowserCheck {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        for (route, port) in zip([ServerRoute.httpProxy, .socks5], CommandLine.arguments.dropFirst()) {
            let tunnel = try ServerProxySettings(host: "127.0.0.1", port: port, username: "").tunnel(route: route, password: "")
            let mapping = ScopedArtifactRoute(viewer: URL(string: "http://test.invalid/plugins/artifacts/?embed=1")!)!
            let handler = ScopedArtifactSchemeHandler(route: mapping, proxy: tunnel)
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.setURLSchemeHandler(handler, forURLScheme: ScopedArtifactRoute.scheme)
            configuration.userContentController.add(try await ScopedArtifactSchemeHandler.networkBlockList())
            let browser = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 600), configuration: configuration)
            browser.load(URLRequest(url: mapping.viewerURL!))
            let deadline = Date().addingTimeInterval(12)
            var state = ""
            while Date() < deadline {
                try await Task.sleep(for: .milliseconds(200))
                if let read = try? await browser.evaluateJavaScript("JSON.stringify(document.body?.dataset)"), let parsed = read as? String {
                    state = parsed
                    if state.contains("route-ok") && state.contains("asset-ok") && state.contains("blocked") { break }
                }
            }
            print(route.title, state)
            let asset = state.contains("asset-ok"), api = state.contains("route-ok"), blocked = state.contains("blocked")
            guard asset && api && blocked else { throw URLError(.badServerResponse) }
            browser.stopLoading()
            handler.invalidate()
        }
    }
}
