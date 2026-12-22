import OSLog
import Foundation
import WebKit

/// All scoped WebKit network input is handled using the native API tunnel,
/// never URLSession or WebKit's own proxy routing. The page is a read-only
/// preview, matching the current Artifacts plugin's GET resource/API methods.
@MainActor
final class ScopedArtifactSchemeHandler: NSObject, WKURLSchemeHandler {
    let route: ScopedArtifactRoute
    let proxy: ServerProxyTunnel?
    let executorAPI: TaskManagerAPI?
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(route: ScopedArtifactRoute, proxy: ServerProxyTunnel?, executorAPI: TaskManagerAPI? = nil) {
        self.route = route
        self.proxy = proxy
        self.executorAPI = executorAPI
    }

    static func networkBlockList() async throws -> WKContentRuleList {
        // Also block resource requests, not just top-level navigation:
        // script, fetch, iframe, CSS, font, image, media, etc.
        let rules = """
        [
          {"trigger":{"url-filter":"^https?:","url-filter-is-case-sensitive":false},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^wss?:","url-filter-is-case-sensitive":false},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^ftp:","url-filter-is-case-sensitive":false},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^file:","url-filter-is-case-sensitive":false},"action":{"type":"block"}}
        ]
        """
        guard let result = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "TaskManagerScopedArtifactNetworkIsolation-v1", encodedContentRuleList: rules)
        else { throw URLError(.cannotLoadFromNetwork) }
        return result
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        let incoming = urlSchemeTask.request
        guard let local = incoming.url, let upstream = route.upstream(local),
              let method = incoming.httpMethod, ["GET", "HEAD"].contains(method) else {
            #if DEBUG
            Logger(subsystem: "com.california3.taskmanager.routeui", category: "RouteArtifact").error("Rejected request: routeMatch=\(incoming.url.flatMap(self.route.upstream) != nil, privacy: .public), method=\(incoming.httpMethod ?? "none", privacy: .public)")
            #endif
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL)); return
        }
        var request = URLRequest(url: upstream)
        request.httpMethod = method
        for key in ["Accept", "Accept-Language", "Range", "If-None-Match", "If-Modified-Since"] {
            if let value = incoming.value(forHTTPHeaderField: key),
               !value.contains("\r"), !value.contains("\n") { request.setValue(value, forHTTPHeaderField: key) }
        }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        // Preserve the original artifact browser's no-token-injection
        // behavior; never forward proxy authentication, cookies or referers.
        let tunnel = proxy
        let gatewayClient = executorAPI
        tasks[key] = Task { [weak self] in
            do {
                let response: PlainTextTransport.Response
                if let gatewayClient {
                    // The bridge, never JavaScript, adds the same-origin
                    // gateway authorization to this scoped resource.
                    response = try await gatewayClient.executorArtifactResponse(request)
                } else if let tunnel {
                    response = try await PlainTextTransport.perform(request, timeout: 20, proxy: tunnel, maxBodyBytes: 32 * 1024 * 1024)
                } else { throw URLError(.cannotLoadFromNetwork) }
                guard let self, self.tasks.removeValue(forKey: key) != nil, !Task.isCancelled else { return }
                guard (200..<300).contains(response.status) || response.status >= 400 else {
                    urlSchemeTask.didFailWithError(URLError(.redirectToNonExistentLocation)); return
                }
                // On iOS WebKit exposes custom-scheme navigation responses
                // as URLResponse, losing HTTP status. Enforce success and an
                // HTML document for the exact viewer here before handing it
                // to WebKit. Subresources retain their HTTP error statuses.
                if self.route.isViewerPage(local) {
                    guard (200..<300).contains(response.status),
                          response.header("content-type")?.lowercased().contains("text/html") == true else {
                        urlSchemeTask.didFailWithError(URLError(.badServerResponse)); return
                    }
                }
                var headers = response.headers
                for name in ["connection", "keep-alive", "transfer-encoding", "proxy-authenticate", "proxy-authorization",
                             "set-cookie", "location", "upgrade", "strict-transport-security"] {
                    headers.removeValue(forKey: name)
                }
                // Separate network isolation policy, in addition to any
                // original CSP. It prevents DNS/network subresources even
                // when a browser feature does not honor content rules.
                if headers["content-type"]?.lowercased().contains("text/html") == true {
                    let policy = "connect-src tmartifact:; frame-src tmartifact: blob: data: about:; img-src tmartifact: blob: data:; media-src tmartifact: blob: data:; font-src tmartifact: data:; script-src tmartifact: blob: data: 'unsafe-inline' 'unsafe-eval'; style-src tmartifact: blob: data: 'unsafe-inline'; object-src 'none'; form-action 'none'; base-uri 'none'"
                    headers["content-security-policy"] = headers["content-security-policy"].map { $0 + ", " + policy } ?? policy
                    headers["x-dns-prefetch-control"] = "off"
                }
                if method != "HEAD" { headers["content-length"] = String(response.body.count) }
                guard let output = HTTPURLResponse(url: local, statusCode: response.status,
                                                  httpVersion: "HTTP/1.1", headerFields: headers) else {
                    urlSchemeTask.didFailWithError(URLError(.badServerResponse)); return
                }
                urlSchemeTask.didReceive(output)
                if method != "HEAD", !response.body.isEmpty { urlSchemeTask.didReceive(response.body) }
                urlSchemeTask.didFinish()
            } catch {
                #if DEBUG
                Logger(subsystem: "com.california3.taskmanager.routeui", category: "RouteArtifact").error("Transport failure: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
                #endif
                guard let self, self.tasks.removeValue(forKey: key) != nil, !Task.isCancelled else { return }
                urlSchemeTask.didFailWithError(error)
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        tasks.removeValue(forKey: ObjectIdentifier(urlSchemeTask as AnyObject))?.cancel()
    }

    func invalidate() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }
}
