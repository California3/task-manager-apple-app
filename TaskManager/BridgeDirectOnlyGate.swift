import SwiftUI

/// Full-page WebViews retain their existing immersive UI when the configured
/// route is reachable. Bridge never becomes an arbitrary web proxy.
struct BridgeDirectOnlyGate<Content: View>: View {
    let api: TaskManagerAPI
    @Binding var ready: Bool
    @ViewBuilder let content: () -> Content
    @State private var checking = false

    var body: some View {
        if !api.hasResourceRouter {
            content()
        } else {
            Group {
                if ready { content() }
                else if checking && !api.usesExplicitBridge { ProgressView("Checking normal connection…") }
                else {
                    ContentUnavailableView {
                        Label("Normal connection required", systemImage: "network.slash")
                    } description: {
                        Text(api.usesExplicitBridge ? "Switch to Normal connection in Server Settings to open this web page." : "This web page needs a normal server connection. iCloud Bridge supports native requests, not interactive web content.")
                    } actions: {
                        if !api.usesExplicitBridge {
                            Button("Check connection") { Task { await check() } }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .accessibilityIdentifier("bridge-direct-only")
                }
            }
            .task {
                ready = false
                await check()
            }
        }
    }

    @MainActor private func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        ready = await api.normalRouteAvailable()
    }
}
