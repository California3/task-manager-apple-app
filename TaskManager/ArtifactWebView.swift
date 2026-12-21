import SwiftUI
import WebKit

struct ArtifactsListView: View {
    let api: TaskManagerAPI
    let sessionID: String
    let artifacts: [ComposerArtifact]
    let refresh: () async -> Void
    let dismiss: () -> Void
    @State private var selection: ComposerArtifact?

    var body: some View {
        NavigationStack {
            List {
                ForEach(artifacts) { artifact in
                    Button { selection = artifact } label: {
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
                }
                if artifacts.isEmpty {
                    ContentUnavailableView("No artifacts in this conversation", systemImage: "doc.richtext")
                }
            }
            .navigationTitle("Artifacts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done", action: dismiss).accessibilityIdentifier("artifact-list-done") }
            .refreshable { await refresh() }
            .sheet(item: $selection) { artifact in
                NavigationStack {
                    ArtifactWebView(api: api, sessionID: sessionID, artifactID: artifact.id)
                        .navigationTitle(artifact.title ?? artifact.id)
                        .toolbar {
                            Button("Done") { selection = nil }.accessibilityIdentifier("artifact-preview-done")
                        }
                }
            }
        }
    }
}

/// Only a selected artifact uses WebKit; its containing list and chat remain native.
struct ArtifactWebView: View {
    let api: TaskManagerAPI
    let sessionID: String
    let artifactID: String
    @State private var failure: String?
    @State private var loading = true
    @State private var attempt = 0

    var body: some View {
        Group {
            if let url = api.artifactViewerURL(session: sessionID, artifact: artifactID) {
                ArtifactBrowser(url: url, loading: $loading, failure: $failure)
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
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("artifact-viewer")
    }
}

private struct ArtifactBrowser: UIViewRepresentable {
    let url: URL
    @Binding var loading: Bool
    @Binding var failure: String?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // The plugin normally adds this in its iframe bootstrap. Match its
        // embedded chrome in WebKit without injecting credentials or a bridge.
        config.userContentController.addUserScript(WKUserScript(
            source: "document.documentElement.classList.add('embedded');",
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        let browser = WKWebView(frame: .zero, configuration: config)
        browser.navigationDelegate = context.coordinator
        browser.isOpaque = false
        browser.backgroundColor = .clear
        browser.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        return browser
    }

    func updateUIView(_ browser: WKWebView, context: Context) {
        context.coordinator.owner = self
    }

    static func dismantleUIView(_ browser: WKWebView, coordinator: Coordinator) {
        browser.navigationDelegate = nil
        browser.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var owner: ArtifactBrowser
        init(_ owner: ArtifactBrowser) { self.owner = owner }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let target = action.targetFrame, let url = action.request.url else {
                decisionHandler(.cancel)
                return
            }
            if target.isMainFrame {
                decisionHandler(allowsPluginPage(url) ? .allow : .cancel)
            } else {
                // Existing artifact HTML is already sandboxed by the plugin.
                // Keep its frame navigation on the configured service.
                let localFrame = ["about", "blob"].contains(url.scheme?.lowercased() ?? "")
                decisionHandler(localFrame || TaskManagerAPI.sameOrigin(url, owner.url) ? .allow : .cancel)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            guard response.isForMainFrame else { decisionHandler(.allow); return }
            if let url = response.response.url, allowsPluginPage(url),
               let status = (response.response as? HTTPURLResponse)?.statusCode,
               (200..<300).contains(status), response.canShowMIMEType {
                decisionHandler(.allow)
            } else {
                owner.failure = "The server didn't return the Artifacts viewer."
                owner.loading = false
                decisionHandler(.cancel)
            }
        }

        private func allowsPluginPage(_ url: URL) -> Bool {
            guard TaskManagerAPI.sameOrigin(url, owner.url), url.user == nil, url.password == nil,
                  let actual = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let expected = URLComponents(url: owner.url, resolvingAgainstBaseURL: false) else { return false }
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
            owner.loading = false
            if (error as NSError).code != NSURLErrorCancelled {
                owner.failure = "Check that the server is reachable and the Artifacts plugin is running."
            }
        }
    }
}
