import OSLog
import SwiftUI
import UIKit
import WebKit

/// A selected Mac artifact uses the same independent full-window workspace
/// as plugins. The capsule's Artifact list retains its original sheet UI.
struct WorkspaceArtifactPresentation: Identifiable {
    let id = UUID()
    let api: TaskManagerAPI
    let sessionID: String
    let artifactID: String
    let title: String
    let dismissIdentifier: String
    let onDismiss: () -> Void
}

private struct WorkspaceArtifactPresenterKey: EnvironmentKey {
    static let defaultValue: ((WorkspaceArtifactPresentation) -> Void)? = nil
}

extension EnvironmentValues {
    var openWorkspaceArtifact: ((WorkspaceArtifactPresentation) -> Void)? {
        get { self[WorkspaceArtifactPresenterKey.self] }
        set { self[WorkspaceArtifactPresenterKey.self] = newValue }
    }
}

struct WorkspaceArtifactPage: View {
    let presentation: WorkspaceArtifactPresentation
    let close: () -> Void

    var body: some View {
        ArtifactFullPage(api: presentation.api, sessionID: presentation.sessionID,
                         artifactID: presentation.artifactID, title: presentation.title,
                         dismissIdentifier: presentation.dismissIdentifier, dismiss: close)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ArtifactsListView: View {
    let api: TaskManagerAPI
    let sessionID: String
    let artifacts: [ComposerArtifact]
    let refresh: () async -> Void
    let dismiss: () -> Void
    var openPreview: ((ComposerArtifact) -> Void)? = nil
    var returnAnchor: String? = nil
    @State private var selection: ComposerArtifact?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                ForEach(artifacts) { artifact in
                    Button {
                        if let openPreview { openPreview(artifact) }
                        else { selection = artifact }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.richtext").foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: artifact.title ?? artifact.id)
                                    .foregroundStyle(.primary)
                                if let kind = artifact.kind, !kind.isEmpty {
                                    Text(verbatim: kind).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary).accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("artifact-row-" + artifact.id)
                    .id(artifact.id)
                }
                if artifacts.isEmpty {
                    ContentUnavailableView("No artifacts in this conversation", systemImage: "doc.richtext")
                }
            }
            .navigationTitle("Artifacts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done", action: dismiss).accessibilityIdentifier("artifact-list-done") }
            .refreshable { await refresh() }
            .task(id: returnAnchor) {
                if let returnAnchor {
                    // Returning from the independent reader should bring
                    // the same item into view in the original list sheet.
                    proxy.scrollTo(returnAnchor, anchor: .center)
                }
            }
            }
            .fullScreenCover(item: $selection) { artifact in
                ArtifactFullPage(api: api, sessionID: sessionID, artifactID: artifact.id,
                                 title: artifact.title ?? artifact.id,
                                 dismissIdentifier: "artifact-preview-done") { selection = nil }
            }
        }
    }
}

/// The list stays native and retains its selection/offset. The reader itself
/// uses the entire available window, even when launched from a list sheet.
struct ArtifactFullPage: View {
    let api: TaskManagerAPI
    let sessionID: String
    let artifactID: String
    let title: String
    let dismissIdentifier: String
    let dismiss: () -> Void

    var body: some View {
        NavigationStack {
            ArtifactWebView(api: api, sessionID: sessionID, artifactID: artifactID, title: title)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationBarTitleDisplayMode(.inline)
                .modifier(ArtifactReaderTitleAlignment(title: title))
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Done", action: dismiss)
                            .accessibilityIdentifier(dismissIdentifier)
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}

private struct ArtifactReaderTitleAlignment: ViewModifier {
    let title: String
    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        // Like the session island, the full-page title needs a native center
        // item rather than the split host's leading window-title field.
        content.navigationTitle("")
            .navigationBarBackButtonHidden(true)
            .background(CatalystSessionTitleToolbarHost(active: true, centersInWindow: true, content:
                Text(verbatim: title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 440)
                    .accessibilityIdentifier("artifact-reader-title"))
                .allowsHitTesting(false).accessibilityHidden(true))
        #else
        content
        #endif
    }
}

/// Only a selected artifact uses WebKit; its containing list and chat remain native.
struct ArtifactWebView: View {
    let api: TaskManagerAPI
    let sessionID: String
    let artifactID: String
    let title: String
    @State private var failure: String?
    @State private var loading = true
    @State private var attempt = 0
    @State private var canvas = UIColor.systemBackground
    @State private var bridgeWebReady = false
    @State private var linkedPage: WorkspaceWebPresentation?

    var body: some View {
        BridgeDirectOnlyGate(api: api, ready: $bridgeWebReady) {
        Group {
            if let url = api.artifactViewerURL(session: sessionID, artifact: artifactID) {
                ArtifactBrowser(url: url, proxy: api.scopedProxy,
                                executorAPI: api.executorProxy == nil ? nil : api,
                                loading: $loading, failure: $failure, canvas: $canvas,
                                openLink: { url in
                                    if let mapped = WorkspaceServerLink.resolve(url.absoluteString, base: api.baseURL) {
                                        linkedPage = WorkspaceWebPresentation(url: mapped, api: api)
                                    }
                                })
                    .id(attempt)
                    .overlay {
                        if let failure {
                            ContentUnavailableView {
                                Label("Couldn't open artifact", systemImage: "doc.badge.ellipsis")
                            } description: {
                                Text(failure)
                            } actions: {
                                Button("Retry") {
                                    self.failure = nil
                                    loading = true
                                    attempt += 1
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.background)
                        } else if loading {
                            ProgressView("Opening artifact")
                        }
                    }
            } else {
                ContentUnavailableView("Artifact unavailable", systemImage: "doc")
            }
        }
        }
        .modifier(FullPageWebViewport(canvas: canvas, title: WorkspaceDesktopHost.isCatalyst ? "" : title))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("artifact-viewer")
        .fullScreenCover(item: $linkedPage) { page in
            WorkspaceWebPage(page: page, api: api)
        }
    }
}

private struct ArtifactBrowser: UIViewRepresentable {
    @Environment(\.sideRailWebViewport) private var sideRailWebViewport
    @Environment(\.webNativeTopBoundary) private var webNativeTopBoundary
    @Environment(\.webTitleVisibility) private var webTitleVisibility
    let url: URL
    let proxy: ServerProxyTunnel?
    let executorAPI: TaskManagerAPI?
    @Binding var loading: Bool
    @Binding var failure: String?
    @Binding var canvas: UIColor
    let openLink: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let coordinator = context.coordinator
        if (proxy != nil || executorAPI != nil), let route = ScopedArtifactRoute(viewer: url) {
            let handler = ScopedArtifactSchemeHandler(route: route, proxy: proxy, executorAPI: executorAPI)
            coordinator.handler = handler
            coordinator.scopedURL = route.viewerURL
            config.setURLSchemeHandler(handler, forURLScheme: ScopedArtifactRoute.scheme)
            // The scoped plugin uses HTTP GET resources and local scripts.
            // WebRTC and similar alternate transports are not needed here and
            // cannot be routed through the URL scheme handler. Disable them
            // in every document before its content runs; regular resource
            // loading remains protected by the content rules and CSP.
            config.userContentController.addUserScript(WKUserScript(source: """
                for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'WebTransport', 'WebSocket']) {
                    try { Object.defineProperty(globalThis, name, { value: undefined, writable: false, configurable: false }); } catch (_) {}
                }
                """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            config.userContentController.add(coordinator, name: "tmScopedArtifactShare")
            config.userContentController.addUserScript(WKUserScript(
                source: """
                document.addEventListener('click', event => {
                    const button = event.target instanceof Element ? event.target.closest('#share-button') : null;
                    if (!button || !event.isTrusted) return;
                    const active = document.querySelector('[data-artifact-id][aria-selected="true"]');
                    const id = active?.dataset.artifactId || new URLSearchParams(location.search).get('artifact');
                    if (!id) return;
                    event.preventDefault(); event.stopImmediatePropagation();
                    window.webkit.messageHandlers.tmScopedArtifactShare.postMessage(id);
                    button.textContent = 'Copied';
                    setTimeout(() => { button.textContent = 'Share'; }, 1800);
                }, true);
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // The plugin normally adds this in its iframe bootstrap. Match its
        // embedded chrome in WebKit without injecting credentials or a bridge.
        config.userContentController.addUserScript(WKUserScript(
            source: "document.documentElement.classList.add('embedded');",
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        let browser = FullPageWKWebView(frame: .zero, configuration: config)
        browser.usesSideRail = sideRailWebViewport
        browser.nativeTopBoundary = webNativeTopBoundary
        browser.configureTitleVisibility(webTitleVisibility)
        browser.navigationDelegate = context.coordinator
        browser.uiDelegate = context.coordinator
        context.coordinator.observeCanvas(browser)
        browser.isOpaque = false
        browser.backgroundColor = .clear
        if proxy == nil && executorAPI == nil {
            browser.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        } else if let scopedURL = coordinator.scopedURL, coordinator.handler != nil {
            coordinator.prepare = Task { [weak browser, weak coordinator] in
                do {
                    let rules = try await ScopedArtifactSchemeHandler.networkBlockList()
                    guard !Task.isCancelled, let browser, let coordinator else { return }
                    browser.configuration.userContentController.add(rules)
                    browser.load(URLRequest(url: scopedURL, cachePolicy: .reloadIgnoringLocalCacheData))
                    coordinator.prepare = nil
                } catch {
                    guard !Task.isCancelled, let coordinator else { return }
                    coordinator.owner.failure = "Couldn’t isolate the artifact browser. No direct connection was attempted."
                    coordinator.owner.loading = false
                    coordinator.prepare = nil
                }
            }
        } else {
            coordinator.owner.failure = "Couldn’t prepare the artifact connection."
            coordinator.owner.loading = false
        }
        return browser
    }

    func updateUIView(_ browser: WKWebView, context: Context) {
        context.coordinator.owner = self
        if let browser = browser as? FullPageWKWebView {
            browser.usesSideRail = sideRailWebViewport
            browser.nativeTopBoundary = webNativeTopBoundary
            browser.configureTitleVisibility(webTitleVisibility)
        }
    }

    static func dismantleUIView(_ browser: WKWebView, coordinator: Coordinator) {
        (browser as? FullPageWKWebView)?.configureTitleVisibility(nil)
        coordinator.canvasObserver.stop()
        coordinator.prepare?.cancel()
        browser.navigationDelegate = nil
        browser.stopLoading()
        coordinator.handler?.invalidate()
        if coordinator.handler != nil {
            browser.configuration.userContentController.removeScriptMessageHandler(forName: "tmScopedArtifactShare")
        }
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var owner: ArtifactBrowser
        let canvasObserver = FullPageWebCanvasObserver()
        func observeCanvas(_ web: WKWebView) {
            canvasObserver.start(web) { [weak self] color in
                guard let self, !self.owner.canvas.isEqual(color) else { return }
                self.owner.canvas = color
            }
        }
        var handler: ScopedArtifactSchemeHandler?
        var scopedURL: URL?
        var prepare: Task<Void, Never>?

        private var expectedURL: URL { scopedURL ?? owner.url }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "tmScopedArtifactShare", message.frameInfo.isMainFrame,
                  let current = message.frameInfo.request.url, allowsPluginPage(current),
                  handler != nil, let id = message.body as? String,
                  !id.isEmpty, id.utf8.count <= 256,
                  var components = URLComponents(url: owner.url, resolvingAgainstBaseURL: false),
                  let session = components.queryItems?.first(where: { $0.name == "sid" })?.value
            else { return }
            components.queryItems = [.init(name: "sid", value: session), .init(name: "artifact", value: id)]
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            components.fragment = nil
            if let url = components.url { UIPasteboard.general.string = url.absoluteString }
        }
        init(_ owner: ArtifactBrowser) { self.owner = owner }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else {
                decisionHandler(.cancel)
                return
            }
            let allowedPage = allowsPluginPage(url)
            if !allowedPage, action.navigationType == .linkActivated,
               ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
               url.user == nil, url.password == nil {
                decisionHandler(.cancel)
                owner.openLink(url)
                return
            }
            #if DEBUG
            if handler != nil {
                Logger(subsystem: "com.california3.taskmanager.routeui", category: "RouteArtifact").debug("Action: scheme=\(url.scheme ?? "none", privacy: .public), main=\(action.targetFrame?.isMainFrame ?? false, privacy: .public), frame=\(action.targetFrame != nil, privacy: .public), page=\(allowedPage, privacy: .public), sameOrigin=\(TaskManagerAPI.sameOrigin(url, self.expectedURL), privacy: .public)")
            }
            #endif
            // Some iOS versions do not expose a target frame during the
            // initial application-initiated custom-scheme navigation.
            // Allow only the exact mapped viewer page in that case, never
            // a new-window navigation to another URL.
            if action.targetFrame == nil {
                decisionHandler(handler != nil && allowedPage ? .allow : .cancel)
                return
            }
            if action.targetFrame?.isMainFrame == true {
                decisionHandler(allowedPage ? .allow : .cancel)
            } else {
                // Existing artifact HTML is already sandboxed by the plugin.
                // Keep its frame navigation on the configured service.
                let localFrame = ["about", "blob"].contains(url.scheme?.lowercased() ?? "")
                decisionHandler(localFrame || TaskManagerAPI.sameOrigin(url, expectedURL) ? .allow : .cancel)
            }
        }

        func webView(_ webView: WKWebView, createWebViewWith config: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.navigationType == .linkActivated, let url = action.request.url,
               ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil {
                owner.openLink(url)
            }
            return nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            guard response.isForMainFrame else { decisionHandler(.allow); return }
            #if DEBUG
            if handler != nil {
                let allowedPage = response.response.url.map { allowsPluginPage($0) } ?? false
                Logger(subsystem: "com.california3.taskmanager.routeui", category: "RouteArtifact").debug("Response: page=\(allowedPage, privacy: .public), HTTP=\((response.response as? HTTPURLResponse)?.statusCode ?? -1, privacy: .public), show=\(response.canShowMIMEType, privacy: .public)")
            }
            #endif
            let status = (response.response as? HTTPURLResponse)?.statusCode
            // iOS may discard the HTTP status for a WKURLSchemeHandler
            // response. Our scoped handler validates the exact viewer's
            // upstream HTTP status and MIME before passing it here.
            let validScopedDocument = handler != nil && status == nil &&
                response.response.mimeType?.lowercased() == "text/html"
            if let url = response.response.url, allowsPluginPage(url),
               (status.map { (200..<300).contains($0) } ?? validScopedDocument), response.canShowMIMEType {
                decisionHandler(.allow)
            } else {
                owner.failure = "The server didn't return the Artifacts viewer."
                owner.loading = false
                decisionHandler(.cancel)
            }
        }

        private func allowsPluginPage(_ url: URL) -> Bool {
            if let handler { return handler.route.isViewerPage(url) }
            guard TaskManagerAPI.sameOrigin(url, expectedURL), url.user == nil, url.password == nil,
                  let actual = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let expected = URLComponents(url: expectedURL, resolvingAgainstBaseURL: false) else { return false }
            return actual.percentEncodedPath == expected.percentEncodedPath && actual.queryItems == expected.queryItems
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            owner.loading = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            showFailure(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            showFailure(error)
        }

        private func showFailure(_ error: Error) {
            #if DEBUG
            if handler != nil { Logger(subsystem: "com.california3.taskmanager.routeui", category: "RouteArtifact").error("Navigation failure: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)") }
            #endif
            owner.loading = false
            if owner.failure == nil, (error as NSError).code != NSURLErrorCancelled {
                owner.failure = "Check that the server is reachable and the Artifacts plugin is running."
            }
        }
    }
}
