import Foundation
import SwiftUI
import WebKit
import UIKit
import Network

extension TaskManagerAPI {
    func scopedPluginResponse(_ incoming: URLRequest, route: ScopedPluginRoute) async throws -> PlainTextTransport.Response {
        guard let local = incoming.url, let method = incoming.httpMethod,
              let upstream = route.upstream(local, method: method),
              Self.sameOrigin(upstream, baseURL), route.base == baseURL else { throw URLError(.unsupportedURL) }
        var request = URLRequest(url: upstream, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method; request.httpBody = incoming.httpBody
        for key in ["Accept", "Content-Type", "Range", "If-None-Match", "If-Modified-Since"] {
            request.setValue(incoming.value(forHTTPHeaderField: key), forHTTPHeaderField: key)
        }
        var nativeAdminToken: String?
        var offeredSettingsToken = incoming.value(forHTTPHeaderField: "X-Settings-Token")
        if offeredSettingsToken == nil, route.needsNativeTokenWithoutMarker(local, method: method) {
            let hasToken = await privilegeSession.hasSettingsToken()
            if hasToken || !privilegedCredentials.adminKey.isEmpty {
                offeredSettingsToken = ScopedPluginRoute.managedAdminMarker
            }
        }
        if route.allowsSettingsToken(local, method: method), let supplied = offeredSettingsToken {
            if supplied == ScopedPluginRoute.managedAdminMarker {
                do {
                    let settings = try await automaticSettingsToken()
                    guard let settings else {
                        return .init(status: 401, headers: ["content-type": "application/json"],
                                     body: Data("{\"detail\":\"Unlock Admin Authentication manually.\"}".utf8))
                    }
                    nativeAdminToken = settings
                    request.setValue(settings, forHTTPHeaderField: "X-Settings-Token")
                } catch {
                    return .init(status: 401, headers: ["content-type": "application/json"],
                                 body: Data("{\"detail\":\"Saved Admin authentication was not accepted.\"}".utf8))
                }
            } else {
                // User-entered short-lived token preserves legacy manual flow.
                request.setValue(supplied, forHTTPHeaderField: "X-Settings-Token")
            }
        }
        if let executorProxy {
            guard executorProxy.authorize(&request, targetToken: token, streaming: false) else { throw URLError(.userAuthenticationRequired) }
        } else if route.builtin && !token.isEmpty {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        let limit = 32 * 1024 * 1024
        let response: PlainTextTransport.Response
        if baseURL.scheme == "http" || scopedProxy != nil {
            response = try await PlainTextTransport.perform(request, timeout: 30, proxy: scopedProxy, maxBodyBytes: limit)
        } else {
            let (bytes, raw) = try await transport.bytes(for: request)
            guard let http = raw as? HTTPURLResponse, http.url == upstream else { throw URLError(.badServerResponse) }
            var data = Data()
            for try await byte in bytes { guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }; data.append(byte) }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields { headers[String(describing: key).lowercased()] = String(describing: value) }
            response = .init(status: http.statusCode, headers: headers, body: data)
        }
        if response.status == 401, let token = nativeAdminToken {
            await privilegeSession.forgetSettingsToken(token)
        }
        // Do not replay a failed mutation after authentication. The user may retry.
        // Do not follow or surface arbitrary Location headers to WebKit.
        guard !(300..<400).contains(response.status) || response.status == 304 else { throw URLError(.redirectToNonExistentLocation) }
        return response
    }
}

@MainActor
private final class PluginWebBridge: NSObject, WKURLSchemeHandler, WKScriptMessageHandlerWithReply {
    let route: ScopedPluginRoute
    let api: TaskManagerAPI
    var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    var fetchTasks: [UUID: Task<Void, Never>] = [:]
    var active = true
    init(route: ScopedPluginRoute, api: TaskManagerAPI) { self.route = route; self.api = api }
    static let responseHeaders: Set<String> = ["content-type", "content-range", "accept-ranges", "etag", "last-modified", "cache-control", "content-disposition"]
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let request = task.request
        guard active, let local = request.url, let method = request.httpMethod, ["GET", "HEAD"].contains(method),
              route.upstream(local, method: method) != nil else { task.didFailWithError(URLError(.unsupportedURL)); return }
        let id = ObjectIdentifier(task as AnyObject)
        tasks[id] = Task {
            do {
                let response = try await api.scopedPluginResponse(request, route: route)
                guard self.tasks.removeValue(forKey: id) != nil, !Task.isCancelled else { return }
                if route.upstream(local, method: method) == route.upstream(route.entry, method: method) && (!(200..<300).contains(response.status) || response.header("content-type")?.lowercased().contains("text/html") != true) {
                    task.didFailWithError(URLError(.badServerResponse)); return
                }
                var headers = response.headers.filter { Self.responseHeaders.contains($0.key) }
                if headers["content-type"]?.lowercased().contains("text/html") == true {
                    headers["content-security-policy"] = "default-src tmplugin:; connect-src tmplugin:; frame-src tmplugin: blob: data:; img-src tmplugin: blob: data:; media-src tmplugin: blob: data:; font-src tmplugin: data:; script-src tmplugin: 'unsafe-inline' 'unsafe-eval' blob:; style-src tmplugin: 'unsafe-inline'; object-src 'none'; form-action 'none'; base-uri 'none'"
                    if let original = response.header("content-security-policy") {
                        headers["content-security-policy"] = original + ", " + headers["content-security-policy"]!
                    }
                    headers["x-dns-prefetch-control"] = "off"
                }
                guard let output = HTTPURLResponse(url: local, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: headers) else {
                    task.didFailWithError(URLError(.badServerResponse)); return
                }
                task.didReceive(output); if method != "HEAD", !response.body.isEmpty { task.didReceive(response.body) }; task.didFinish()
            } catch {
                guard self.tasks.removeValue(forKey: id) != nil, !Task.isCancelled else { return }; task.didFailWithError(error)
            }
        }
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { tasks.removeValue(forKey: ObjectIdentifier(task as AnyObject))?.cancel() }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard active, message.frameInfo.isMainFrame,
              let frame = message.frameInfo.request.url, route.upstream(frame, method: "GET") != nil,
              let input = message.body as? [String: Any], let raw = input["url"] as? String, let url = URL(string: raw),
              let method = input["method"] as? String, route.upstream(url, method: method) != nil,
              let encoded = input["body"] as? String, encoded.utf8.count <= 24 * 1024 * 1024,
              let body = Data(base64Encoded: encoded), body.count <= 16 * 1024 * 1024 else { replyHandler(nil, "Request outside plugin scope."); return }
        var request = URLRequest(url: url); request.httpMethod = method
        if !["GET", "HEAD"].contains(method) { request.httpBody = body }
        if let headers = input["headers"] as? [String: String] {
            for (key, value) in headers where ["accept", "content-type", "range", "if-none-match", "if-modified-since", "x-settings-token"].contains(key.lowercased()) && value.utf8.count < 4096 && !value.contains("\r") && !value.contains("\n") { request.setValue(value, forHTTPHeaderField: key) }
        }
        let id = UUID()
        fetchTasks[id] = Task {
            defer { self.fetchTasks.removeValue(forKey: id) }
            do {
                let response = try await api.scopedPluginResponse(request, route: route)
                guard self.active, !Task.isCancelled else { replyHandler(nil, "Plugin closed."); return }
                replyHandler(["status": response.status, "headers": response.headers.filter { Self.responseHeaders.contains($0.key) },
                              "body": response.body.base64EncodedString()], nil)
            } catch { replyHandler(nil, "Plugin request failed through the selected server connection.") }
        }
    }

    static let script = """
    (() => {
      const native = window.webkit.messageHandlers.tmPluginFetch;
      // Fetch requests, including multipart FormData and JSON writes, go via the same scoped native route.
      window.fetch = async function(input, init) {
        const req = new Request(input instanceof Request ? input : new URL(input, location.href), init);
        const u = new URL(req.url);
        if (u.protocol !== location.protocol || u.host !== location.host) throw new TypeError('Outside plugin route');
        const allowed = new Set(['accept','content-type','range','if-none-match','if-modified-since','x-settings-token']);
        const headers = {};
        req.headers.forEach((v,k) => { if (allowed.has(k)) headers[k] = v; });
        const bytes = req.body ? new Uint8Array(await req.arrayBuffer()) : new Uint8Array();
        if (bytes.length > 16*1024*1024) throw new TypeError('Plugin request too large');
        let binary = '';
        for(let i=0;i<bytes.length;i+=8192) binary += String.fromCharCode(...bytes.subarray(i,i+8192));
        const result = await native.postMessage({url:u.href,method:req.method,headers,body:btoa(binary)});
        let out = null;
        if (![204,205,304].includes(result.status) && req.method !== 'HEAD') {
          const text = atob(result.body); out = new Uint8Array(text.length);
          for (let i=0;i<text.length;i++) out[i] = text.charCodeAt(i);
        }
        return new Response(out,{status:result.status,headers:result.headers});
      };
    })();
    """
    static let managedAdminScript = """
    (() => {
      const marker = 'taskmanager-native-admin-session';
      try { localStorage.setItem('tm-settings-admin-tok', marker); }
      catch (_) {
        // Some WebKit versions give custom schemes opaque storage origins.
        // Provide a page-local Storage lookalike only for this known page.
        try {
          const values = new Map([['tm-settings-admin-tok', marker]]);
          Object.defineProperty(window, 'localStorage', {value: {
            get length(){return values.size;}, key(i){return [...values.keys()][i] ?? null;},
            getItem(k){return values.get(String(k)) ?? null;},
            setItem(k,v){values.set(String(k),String(v));},
            removeItem(k){values.delete(String(k));}, clear(){values.clear();}
          }, configurable:false});
        } catch (_) {}
      }
      // The Codex CLI plugin exposes a short-lived token input. Use only
      // the inert native sentinel in that field, never the real token/key.
      document.addEventListener('DOMContentLoaded', () => {
        const input = document.getElementById('cfg-token');
        if (input && !input.value) input.value = marker;
      }, {once:true});
    })();
    """
    static let isolationScript = """
    (() => {
      for (const name of ['WebSocket','EventSource','RTCPeerConnection','webkitRTCPeerConnection','WebTransport']) {
        try { Object.defineProperty(window, name, {value:undefined, writable:false, configurable:false}); } catch (_) {}
      }
    })();
    """
}

/// One presentation path for native Markdown, notifications, and explicitly
/// tapped plugin links. Known server plugins retain their scoped native auth.
/// Ordinary websites use WebKit's real HTTP(S) origins, isolated from that auth.
struct WorkspaceWebPresentation: Identifiable {
    let id = UUID()
    let url: URL
    let scopedRoute: ScopedPluginRoute?

    init(url: URL, api: TaskManagerAPI) {
        self.url = url
        scopedRoute = ScopedPluginRoute.recognize(url, base: api.baseURL)
    }
}

/// The one launch surface for all known plugins, regardless of where the
/// request originated. Never fetch the web entry for registered native UIs.
struct WorkspacePluginPage: View {
    let route: ScopedPluginRoute
    let api: TaskManagerAPI
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch route.nativeDestination {
        case .notebook(let id):
            NotebookWorkspace(api: api, homeTarget: id.map { HomeNotebookTarget(noteID: $0, folderID: nil) }) { dismiss() }
        case .sentinelProbe(let id):
            SentinelProbeWorkspace(api: api, probeID: id) { dismiss() }
        case .newAPI:
            NewAPIWorkspace(api: api, route: route) { dismiss() }
        case nil:
            PluginWebPage(route: route, api: api)
        }
    }
}

struct WorkspaceWebPage: View {
    let page: WorkspaceWebPresentation
    let api: TaskManagerAPI

    var body: some View {
        if let route = page.scopedRoute {
            WorkspacePluginPage(route: route, api: api)
        } else {
            WorkspaceBrowserPage(url: page.url, api: api)
        }
    }
}

struct InternalPluginLinkRouter: ViewModifier {
    let api: TaskManagerAPI
    let openEntity: (WorkspaceNotificationDestination) -> Void
    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard let target = WorkspaceServerLink.destination(url.absoluteString, base: api.baseURL) else {
                // Malformed HTTP(S) and unsafe loopback links do not escape.
                if ["http", "https"].contains(url.scheme?.lowercased() ?? "") { return .discarded }
                return .systemAction // non-web actions such as mailto, tel
            }
            openEntity(target)
            return .handled
        })
    }
}

/// A native independent page might already be presented above the workspace.
/// Its links need their own presentation boundary rather than asking the root
/// tab to present a second modal behind it. Existing core entity routes return
/// to the root navigation, while plugin URLs use the same destination registry.
struct IndependentWorkspaceLinkRouter: ViewModifier {
    let api: TaskManagerAPI
    let close: () -> Void
    @Environment(\.openURL) private var parentOpenURL
    @State private var linkedPage: WorkspaceWebPresentation?

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard let target = WorkspaceServerLink.destination(url.absoluteString, base: api.baseURL) else {
                return ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .discarded : .systemAction
            }
            switch target {
            case .web(let resolved):
                linkedPage = WorkspaceWebPresentation(url: resolved, api: api)
            default:
                close()
                parentOpenURL(url)
            }
            return .handled
        })
        .fullScreenCover(item: $linkedPage) { page in
            AnyView(WorkspaceWebPage(page: page, api: api))
        }
    }
}

/// Real web pages keep normal WebKit behavior, including navigation, JS and
/// cookies, but use a page-local, nonpersistent store. No Panel, Admin,
/// Executor or Bridge credentials are injected. The same opt-in Network
/// proxy (including the embedded tailnet SOCKS endpoint) handles all WebKit
/// requests and disallows fallback. Executor Lock isn't a generic web proxy.
private struct WorkspaceBrowserPage: View {
    let url: URL
    let api: TaskManagerAPI
    @Environment(\.dismiss) private var dismiss
    @State private var ready = false
    @State private var loading = true
    @State private var failure: String?
    @State private var title: String = ""
    @State private var canvas = UIColor.systemBackground
    @State private var reload = UUID()
    @State private var goBack = UUID()
    @State private var canGoBack = false
    @State private var nativePluginPage: ScopedPluginRoute?

    var body: some View {
        NavigationStack {
            Group {
                if api.executorProxy != nil {
                    ContentUnavailableView("Web connection unavailable", systemImage: "lock.shield",
                        description: Text("Executor Lock supports authenticated Task Manager pages, not arbitrary website browsing. No direct connection was attempted."))
                } else {
                    BridgeDirectOnlyGate(api: api, ready: $ready) {
                        ZStack {
                            WorkspaceBrowserContainer(url: url, base: api.baseURL, proxy: api.scopedProxy,
                                loading: $loading, failure: $failure, title: $title, canvas: $canvas,
                                canGoBack: $canGoBack, goBack: goBack,
                                openNativePlugin: { nativePluginPage = $0 }).id(reload)
                            if loading { ProgressView().controlSize(.large) }
                            if let failure {
                                ContentUnavailableView {
                                    Label("Couldn’t open page", systemImage: "network.slash")
                                } description: { Text(failure) } actions: {
                                    Button("Retry") { refresh() }.buttonStyle(.borderedProminent)
                                }
                                .background(Color(uiColor: .systemBackground))
                            }
                        }
                    }
                }
            }
            .modifier(FullPageWebViewport(canvas: canvas, title: title.isEmpty ? (url.host ?? "Web page") : title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("workspace-browser-close")
                }
                ToolbarItem(placement: .primaryAction) {
                    if canGoBack {
                        Button("Back", systemImage: "chevron.left") { goBack = UUID() }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    if api.executorProxy == nil && (!api.hasResourceRouter || ready) {
                        Button("Reload", systemImage: "arrow.clockwise") { refresh() }
                    }
                }
            }
        }
        .accessibilityIdentifier("workspace-browser-page")
        .fullScreenCover(item: $nativePluginPage) { route in
            // Break the recursive SwiftUI view type at a presentation boundary.
            AnyView(WorkspacePluginPage(route: route, api: api))
        }
    }

    private func refresh() {
        failure = nil; loading = true; canGoBack = false; reload = UUID()
    }
}

private struct WorkspaceBrowserContainer: UIViewRepresentable {
    @Environment(\.sideRailWebViewport) private var sideRailWebViewport
    @Environment(\.webNativeTopBoundary) private var webNativeTopBoundary
    @Environment(\.webTitleVisibility) private var webTitleVisibility
    let url: URL
    let base: URL
    let proxy: ServerProxyTunnel?
    @Binding var loading: Bool
    @Binding var failure: String?
    @Binding var title: String
    @Binding var canvas: UIColor
    @Binding var canGoBack: Bool
    let goBack: UUID
    let openNativePlugin: (ScopedPluginRoute) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()
        if let proxy { store.proxyConfigurations = [proxy.configuration] }
        config.websiteDataStore = store
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Alternate network transports can circumvent WebKit proxy routing.
        if proxy != nil {
            config.userContentController.addUserScript(WKUserScript(source: """
                for (const name of ['RTCPeerConnection','webkitRTCPeerConnection','WebTransport']) {
                    try { Object.defineProperty(globalThis, name, {value:undefined,writable:false,configurable:false}); } catch (_) {}
                }
                """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        let web = FullPageWKWebView(frame: .zero, configuration: config)
        web.usesSideRail = sideRailWebViewport
        web.nativeTopBoundary = webNativeTopBoundary
        web.configureTitleVisibility(webTitleVisibility)
        web.accessibilityIdentifier = "workspace-browser-webview"
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        context.coordinator.canvasObserver.start(web) { [weak coordinator = context.coordinator] color in
            guard let coordinator, !coordinator.owner.canvas.isEqual(color) else { return }
            coordinator.owner.canvas = color
        }
        web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.owner = self
        if let web = web as? FullPageWKWebView {
            web.usesSideRail = sideRailWebViewport
            web.nativeTopBoundary = webNativeTopBoundary
            web.configureTitleVisibility(webTitleVisibility)
        }
        if context.coordinator.backCommand != goBack {
            context.coordinator.backCommand = goBack
            if web.canGoBack { web.goBack() }
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.canvasObserver.stop()
        (web as? FullPageWKWebView)?.configureTitleVisibility(nil)
        web.stopLoading(); web.navigationDelegate = nil; web.uiDelegate = nil
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var owner: WorkspaceBrowserContainer
        var backCommand: UUID
        let canvasObserver = FullPageWebCanvasObserver()
        init(_ owner: WorkspaceBrowserContainer) { self.owner = owner; backCommand = owner.goBack }

        private func isWeb(_ url: URL) -> Bool {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  ["http","https"].contains(parts.scheme?.lowercased() ?? ""), parts.host != nil,
                  parts.user == nil, parts.password == nil else { return false }
            return true
        }
        private func nativePluginLink(_ action: WKNavigationAction, from web: WKWebView) -> ScopedPluginRoute? {
            guard action.navigationType == .linkActivated, action.targetFrame?.isMainFrame != false,
                  let url = action.request.url, (action.request.httpMethod ?? "GET") == "GET",
                  !WorkspaceServerLink.isLoopbackAlias(url) || web.url.map({ TaskManagerAPI.sameOrigin($0, owner.base) }) == true,
                  let route = ScopedPluginRoute.recognize(url, base: owner.base), route.nativeDestination != nil else { return nil }
            return route
        }

        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            // Allow harmless blank/embedded frames; never invoke another app.
            if action.targetFrame?.isMainFrame == false, ["about","blob","data"].contains(url.scheme ?? "") {
                decisionHandler(.allow); return
            }
            guard isWeb(url) else { decisionHandler(.cancel); return }
            if let route = nativePluginLink(action, from: web) {
                decisionHandler(.cancel); owner.openNativePlugin(route); return
            }
            if WorkspaceServerLink.isLoopbackAlias(url), url != owner.url,
               WorkspaceServerLink.resolve(url.absoluteString, base: owner.base) != url || !TaskManagerAPI.sameOrigin(url, owner.base) {
                // Only explicit links on an already connected service page
                // may translate a service-local alias; never redirects from
                // unrelated external websites.
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated,
                   action.targetFrame?.isMainFrame != false,
                   let source = web.url, TaskManagerAPI.sameOrigin(source, owner.base),
                   let mapped = WorkspaceServerLink.resolve(url.absoluteString, base: owner.base) {
                    web.load(URLRequest(url: mapped))
                }
                return
            }
            decisionHandler(.allow)
        }
        func webView(_ web: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let route = nativePluginLink(action, from: web) {
                owner.openNativePlugin(route)
                return nil
            }
            if action.navigationType == .linkActivated, let url = action.request.url, isWeb(url) {
                if WorkspaceServerLink.isLoopbackAlias(url) {
                    if let source = web.url, TaskManagerAPI.sameOrigin(source, owner.base),
                       let mapped = WorkspaceServerLink.resolve(url.absoluteString, base: owner.base) {
                        web.load(URLRequest(url: mapped))
                    }
                } else { web.load(action.request) }
            }
            return nil
        }
        func webView(_ web: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            owner.loading = true; owner.failure = nil
        }
        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
            owner.loading = false; owner.canGoBack = web.canGoBack; owner.title = web.title ?? ""
        }
        func webView(_ web: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
        private func failed(_ error: Error) {
            guard (error as NSError).code != NSURLErrorCancelled else { return }
            owner.loading = false
            owner.failure = "Check the website and configured connection. The app did not switch to a different connection."
        }
    }
}

// On a real vertical system rail there is no horizontal toolbar gutter to
// reserve. Let the document itself reach both physical edges. On an ordinary
// horizontal toolbar retain SwiftUI/UIKit's automatic safe-area behavior.
private struct SideRailWebViewportKey: EnvironmentKey {
    static let defaultValue = false
}

private struct WebNativeTopBoundaryKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct WebTitleVisibilityKey: EnvironmentKey {
    static let defaultValue: Binding<Bool>? = nil
}

extension EnvironmentValues {
    var webTitleVisibility: Binding<Bool>? {
        get { self[WebTitleVisibilityKey.self] }
        set { self[WebTitleVisibilityKey.self] = newValue }
    }
    var webNativeTopBoundary: CGFloat {
        get { self[WebNativeTopBoundaryKey.self] }
        set { self[WebNativeTopBoundaryKey.self] = newValue }
    }
    var sideRailWebViewport: Bool {
        get { self[SideRailWebViewportKey.self] }
        set { self[SideRailWebViewportKey.self] = newValue }
    }
}

/// Shared cancellation control for independent native web page toolbars.
struct WorkspaceWebCloseButton: View {
    let action: () -> Void
    var body: some View { Button("Close", systemImage: "xmark", action: action) }
}

struct FullPageWebViewport: ViewModifier {
    let canvas: UIColor
    let title: String
    var openConfiguration: (() -> Void)? = nil

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 27.1, *), UIDevice.current.userInterfaceIdiom == .phone,
           !WorkspaceDesktopHost.isMac {
            PhoneWebViewport(content: content, canvas: canvas, title: title, openConfiguration: openConfiguration)
        } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(title)
        }
    }
}

@available(iOS 27.1, *)
private struct PhoneWebViewport<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var edge
    let content: Content
    let canvas: UIColor
    let title: String
    let openConfiguration: (() -> Void)?
    @State private var scrollTitleVisible = true
    @State private var manuallyHidden = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var floatingTitle: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["TM_UI_WEB_FLOATING_TITLE"] == "1" { return true }
        #endif
        return edge == .trailing
    }

    private var sideRail: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["TM_UI_WEB_SIDE_RAIL"] == "1" || floatingTitle { return true }
        #endif
        return edge == .trailing
    }

    var body: some View {
        GeometryReader { native in
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: sideRail ? [.top, .bottom] : [])
                // Capture the native content boundary *before* extending the
                // document. The window's own physical safe area is subtracted
                // in WebKit, leaving only a real horizontal navigation bar.
                .environment(\.webNativeTopBoundary, native.frame(in: .global).minY)
                .environment(\.sideRailWebViewport, sideRail)
                .environment(\.webTitleVisibility, floatingTitle ? $scrollTitleVisible : nil)
        }
        .overlay(alignment: .bottom) {
            if floatingTitle && scrollTitleVisible && !manuallyHidden && !title.isEmpty {
                titleCapsule
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                    .transition(.opacity)
            }
        }
        .onChange(of: scrollTitleVisible) { _, visible in
            if visible { manuallyHidden = false }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: scrollTitleVisible)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: manuallyHidden)
        .navigationTitle(floatingTitle ? "" : title)
        .background {
            Color(uiColor: canvas)
                .ignoresSafeArea(.container, edges: [.top, .bottom])
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .toolbarVerticalCompressionBehavior(edge == .trailing ? .prefersToolbarItems : .automatic)
    }

    private var titleCapsule: some View {
        HStack(spacing: 8) {
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            if openConfiguration != nil {
                Image(systemName: "gearshape")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 17)
        .frame(minHeight: 44)
        .frame(maxWidth: 340)
        .fixedSize(horizontal: true, vertical: false)
        .modifier(WebFloatingTitleGlass(reduceTransparency: reduceTransparency, interactive: openConfiguration != nil))
        .contentShape(Capsule())
        .gesture(
            LongPressGesture(minimumDuration: 0.45)
                .exclusively(before: TapGesture())
                .onEnded { action in
                    switch action {
                    case .first: manuallyHidden = true
                    case .second: openConfiguration?()
                    }
                }
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("floating-web-title")
        .accessibilityHint(openConfiguration == nil ? "Long press to hide title" : "Open plugin configuration. Long press to hide title.")
        .accessibilityAddTraits(openConfiguration == nil ? [] : .isButton)
        .accessibilityAction { openConfiguration?() }
        .accessibilityAction(named: Text("Hide title")) { manuallyHidden = true }
    }
}

@available(iOS 27.1, *)
private struct WebFloatingTitleGlass: ViewModifier {
    let reduceTransparency: Bool
    let interactive: Bool
    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(uiColor: .systemBackground), in: Capsule())
        } else {
            content.glassEffect(.regular.tint(Color(uiColor: .systemBackground).opacity(0.18)).interactive(interactive), in: Capsule())
        }
    }
}

/// An edge-to-edge WebKit viewport may still briefly have a horizontal title
/// during system-tool-bar transitions. Use the actual overlapping navigation
/// bar geometry, not a fixed padding or a guessed device orientation.
/// Native WebKit adjusts fixed/sticky elements for obscured content as well.
final class FullPageWKWebView: WKWebView {
    private var titleVisibility: Binding<Bool>?
    private var scrollObservation: NSKeyValueObservation?

    func configureTitleVisibility(_ binding: Binding<Bool>?) {
        titleVisibility = binding
        if binding == nil {
            scrollObservation?.invalidate()
            scrollObservation = nil
        } else if scrollObservation == nil {
            scrollObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.updateFloatingTitle() }
            }
        }
    }

    private func updateFloatingTitle() {
        guard let titleVisibility else { return }
        let offset = max(0, scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
        let next = offset < 5 ? true : offset > 24 ? false : titleVisibility.wrappedValue
        if next != titleVisibility.wrappedValue { titleVisibility.wrappedValue = next }
    }

    var usesSideRail = false {
        didSet {
            guard oldValue != usesSideRail else { return }
            scrollView.contentInsetAdjustmentBehavior = usesSideRail ? .never : .automatic
            if !usesSideRail {
                if #available(iOS 26.0, *) { obscuredContentInsets = .zero }
                scrollView.contentInset = .zero
            }
            updateToolbarOcclusion()
            setNeedsLayout()
        }
    }

    var nativeTopBoundary: CGFloat = 0 {
        didSet {
            guard abs(oldValue - nativeTopBoundary) > 0.5 else { return }
            updateToolbarOcclusion()
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateToolbarOcclusion()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateToolbarOcclusion()
    }

    private func updateToolbarOcclusion() {
        guard #available(iOS 26.0, *), usesSideRail, let window else { return }
        let top = convert(bounds.origin, to: window).y
        // When there is only the side rail, the native top boundary equals
        // the physical safe area. No vertical viewport space is reserved.
        // During a horizontal-title transition, protect its actual bounds.
        let protectedTop = nativeTopBoundary > window.safeAreaInsets.top + 1
            ? max(0, nativeTopBoundary - top) : 0
        let insets = UIEdgeInsets(top: min(protectedTop, bounds.height), left: 0, bottom: 0, right: 0)
        if obscuredContentInsets != insets {
            obscuredContentInsets = insets
        }
        if scrollView.contentInset != insets {
            let atTop = scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 2
            scrollView.contentInset = insets
            if atTop {
                scrollView.contentOffset.y = -scrollView.adjustedContentInset.top
            }
        }
    }
}

// WebKit provides a live, KVO-compliant color derived from the HTML/body
// background. Follow that color through light/dark and navigation changes
// without injecting CSS, JavaScript, tokens or altering page layout.
@MainActor final class FullPageWebCanvasObserver {
    private var observation: NSKeyValueObservation?
    private weak var webView: WKWebView?
    private var onColor: ((UIColor) -> Void)?

    func start(_ webView: WKWebView, onColor: @escaping (UIColor) -> Void) {
        stop()
        guard UIDevice.current.userInterfaceIdiom == .phone && !WorkspaceDesktopHost.isMac else { return }
        self.webView = webView
        self.onColor = onColor
        observation = webView.observe(\.underPageBackgroundColor, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, let webView = self.webView else { return }
                let color = webView.underPageBackgroundColor ?? .systemBackground
                self.onColor?(color.cgColor.alpha > 0 ? color : .systemBackground)
            }
        }
    }

    func stop() {
        observation?.invalidate()
        observation = nil
        onColor = nil
        webView = nil
    }
}

struct PluginWebPage: View {
    let route: ScopedPluginRoute
    let api: TaskManagerAPI
    @Environment(\.dismiss) private var dismiss
    @State private var reload = UUID()
    @State private var canvas = UIColor.systemBackground
    @State private var loading = true
    @State private var error: String?
    @State private var outside: URL?
    @State private var linkedPage: WorkspaceWebPresentation?
    @State private var showPluginConfiguration = false
    @State private var showAdminUnlock = false
    @State private var manualAdminKey = ""
    @State private var adminUnlockError: String?
    @State private var unlockingAdmin = false
    @State private var bridgeWebReady = false
    var body: some View {
        NavigationStack {
            BridgeDirectOnlyGate(api: api, ready: $bridgeWebReady) {
            ZStack {
                PluginWebContainer(route: route, api: api, loading: $loading, error: $error, outside: $outside, canvas: $canvas).id(reload)
                if loading { ProgressView().controlSize(.large) }
                if let error {
                    ContentUnavailableView { Label("Couldn’t open plugin", systemImage: "network.slash") } description: { Text(error) } actions: {
                        Button("Retry") { refresh() }.buttonStyle(.borderedProminent)
                    }.background(Color(uiColor: .systemBackground))
                }
            }
            }
            .modifier(FullPageWebViewport(canvas: canvas, title: route.title,
                openConfiguration: route.configurationPluginID == nil || (api.hasResourceRouter && !bridgeWebReady)
                    ? nil : { showPluginConfiguration = true }))
            .navigationBarTitleDisplayMode(.inline)
            .fullScreenCover(isPresented: $showPluginConfiguration) {
                if let id = route.configurationPluginID {
                    NativePluginConfigurationPage(api: api, pluginID: id)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { WorkspaceWebCloseButton { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if route.supportsAdminAuthentication && (!api.hasResourceRouter || bridgeWebReady) {
                        Button("Admin Authentication", systemImage: "lock.shield") { showAdminUnlock = true }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    if !api.hasResourceRouter || bridgeWebReady {
                        Button("Reload", systemImage: "arrow.clockwise") { refresh() }
                    }
                }
            }
            .sheet(isPresented: $showAdminUnlock, onDismiss: { manualAdminKey = ""; adminUnlockError = nil }) {
                NavigationStack {
                    Form {
                        Section {
                            SecureField("Admin key", text: $manualAdminKey)
                                .textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                                .accessibilityIdentifier("plugin-manual-admin-key")
                            if api.baseURL.scheme == "http" {
                                Text("HTTP is not encrypted. Use only a trusted network.").font(.footnote).foregroundStyle(.orange)
                            }
                            if let adminUnlockError { Text(adminUnlockError).foregroundStyle(.secondary) }
                        } footer: { Text("The key is sent only to the configured Task Manager server. The plugin receives no raw key.") }
                    }
                    .navigationTitle("Admin Authentication").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showAdminUnlock = false }.disabled(unlockingAdmin) }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Unlock") { Task { await manualUnlock() } }
                                .disabled(manualAdminKey.isEmpty || unlockingAdmin)
                        }
                    }
                }
            }
            .onChange(of: outside) { _, value in
                guard let value else { return }
                linkedPage = WorkspaceWebPresentation(url: value, api: api)
                outside = nil
            }
            .fullScreenCover(item: $linkedPage) { page in
                // Break recursive opaque View types at the navigation boundary.
                AnyView(WorkspaceWebPage(page: page, api: api))
            }
        }
    }
    private func refresh() { error = nil; loading = true; reload = UUID() }

    @MainActor private func manualUnlock() async {
        guard !unlockingAdmin, !manualAdminKey.isEmpty else { return }
        let key = manualAdminKey
        manualAdminKey = ""
        unlockingAdmin = true
        defer { unlockingAdmin = false }
        do {
            let token = try await api.nativeSettingsUnlock(key)
            await api.privilegeSession.installSettingsToken(token)
            showAdminUnlock = false
            refresh()
        } catch TaskManagerAPI.Failure.http(401) { adminUnlockError = "Admin key was not accepted." }
        catch TaskManagerAPI.Failure.http(429) { adminUnlockError = "Too many attempts. Try again later." }
        catch { adminUnlockError = "Couldn’t authenticate with the configured server." }
    }
}

private struct PluginWebContainer: UIViewRepresentable {
    @Environment(\.sideRailWebViewport) private var sideRailWebViewport
    @Environment(\.webNativeTopBoundary) private var webNativeTopBoundary
    @Environment(\.webTitleVisibility) private var webTitleVisibility
    let route: ScopedPluginRoute
    let api: TaskManagerAPI
    @Binding var loading: Bool
    @Binding var error: String?
    @Binding var outside: URL?
    @Binding var canvas: UIColor
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.setURLSchemeHandler(context.coordinator.bridge, forURLScheme: ScopedPluginRoute.scheme)
        config.userContentController.addScriptMessageHandler(context.coordinator.bridge, contentWorld: .page, name: "tmPluginFetch")
        config.userContentController.addUserScript(WKUserScript(source: PluginWebBridge.isolationScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addUserScript(WKUserScript(source: PluginWebBridge.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = FullPageWKWebView(frame: .zero, configuration: config)
        web.usesSideRail = sideRailWebViewport
        web.nativeTopBoundary = webNativeTopBoundary
        web.configureTitleVisibility(webTitleVisibility)
        web.accessibilityIdentifier = "plugin-web-view"
        context.coordinator.observeCanvas(web)
        web.navigationDelegate = context.coordinator; web.uiDelegate = context.coordinator
        Task { @MainActor in
            do {
                let rules = try await ScopedArtifactSchemeHandler.networkBlockList()
                config.userContentController.add(rules)
                if route.supportsAdminAuthentication {
                    let hasToken = await api.privilegeSession.hasSettingsToken()
                    if hasToken || !api.privilegedCredentials.adminKey.isEmpty {
                        config.userContentController.addUserScript(WKUserScript(
                            source: PluginWebBridge.managedAdminScript,
                            injectionTime: .atDocumentStart, forMainFrameOnly: true))
                    }
                }
                web.load(URLRequest(url: route.entry))
            } catch { loading = false; self.error = "Could not establish an isolated browser connection." }
        }
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        if let web = web as? FullPageWKWebView {
            web.usesSideRail = sideRailWebViewport
            web.nativeTopBoundary = webNativeTopBoundary
            web.configureTitleVisibility(webTitleVisibility)
        }
    }
    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        (web as? FullPageWKWebView)?.configureTitleVisibility(nil)
        coordinator.canvasObserver.stop()
        coordinator.bridge.active = false
        web.stopLoading()
        for task in coordinator.bridge.fetchTasks.values { task.cancel() }; coordinator.bridge.fetchTasks.removeAll()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "tmPluginFetch", contentWorld: .page)
        for task in coordinator.bridge.tasks.values { task.cancel() }; coordinator.bridge.tasks.removeAll()
    }
    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: PluginWebContainer
        let bridge: PluginWebBridge
        let canvasObserver = FullPageWebCanvasObserver()
        func observeCanvas(_ web: WKWebView) {
            canvasObserver.start(web) { [weak self] color in
                guard let self, !self.parent.canvas.isEqual(color) else { return }
                self.parent.canvas = color
            }
        }
        init(_ parent: PluginWebContainer) { self.parent = parent; bridge = PluginWebBridge(route: parent.route, api: parent.api) }
        private func nativeUIURL(_ url: URL) -> URL? {
            parent.route.nativeLinkedURL(url)
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame != false,
               (action.request.httpMethod ?? "GET") == "GET", let native = nativeUIURL(url) {
                decisionHandler(.cancel); parent.outside = native; return
            }
            if parent.route.upstream(url, method: action.request.httpMethod ?? "GET") != nil {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated {
                    if let local = parent.route.localLoopbackLink(url) { webView.load(URLRequest(url: local)) }
                    else if let resolved = WorkspaceServerLink.resolve(url.absoluteString, base: parent.api.baseURL) { parent.outside = resolved }
                }
            }
        }
        func webView(_ webView: WKWebView, createWebViewWith config: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, action.navigationType == .linkActivated {
                if let native = nativeUIURL(url) { parent.outside = native }
                else if parent.route.upstream(url, method: "GET") != nil { webView.load(action.request) }
                else if let local = parent.route.localLoopbackLink(url) { webView.load(URLRequest(url: local)) }
                else if let resolved = WorkspaceServerLink.resolve(url.absoluteString, base: parent.api.baseURL) { parent.outside = resolved }
            }; return nil
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { parent.loading = false }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
        private func fail(_ error: Error) { if (error as NSError).code != NSURLErrorCancelled { parent.loading = false; parent.error = "Check the selected server connection and plugin availability." } }
    }
}
