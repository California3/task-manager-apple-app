import SwiftUI

@main
struct TaskManagerApp: App {
    var body: some Scene {
        WindowGroup {
            AppWindow()
        }
    }
}

private struct AppWindow: View {
    @AppStorage("taskManagerServer") private var savedServer = ""
    @AppStorage("taskManagerDemo") private var savedDemo = false
    @State private var api: TaskManagerAPI?
    @State private var showingDemo = false
    @State private var showingSettings = false
    @State private var selections: [URL: String] = [:]
    @State private var readingAnchors: [URL: [String: String]] = [:]
    @State private var drafts: [URL: [String: String]] = [:]
    @State private var workspaceID = UUID()

    var body: some View {
        Group {
            if api != nil || showingDemo {
                Group {
                    if let api {
                        TabView {
                            Tab("Chats", systemImage: "bubble.left.and.bubble.right") {
                                ConversationsView(
                                    api: api,
                                    settings: { showingSettings = true },
                                    selected: Binding(get: { selections[api.baseURL] }, set: { selections[api.baseURL] = $0 }),
                                    readingAnchors: Binding(get: { readingAnchors[api.baseURL] ?? [:] }, set: { readingAnchors[api.baseURL] = $0 }),
                                    drafts: Binding(get: { drafts[api.baseURL] ?? [:] }, set: { drafts[api.baseURL] = $0 })
                                )
                            }
                            Tab("Tasks", systemImage: "checklist") {
                                WorkspaceView(api: api) { showingSettings = true }
                            }
                        }
                    } else {
                        WorkspaceView(api: nil) { showingSettings = true }
                    }
                }
                    .id(workspaceID)
                    .sheet(isPresented: $showingSettings) {
                        settings(allowCancel: true)
                    }
            } else {
                settings(allowCancel: false)
            }
        }
        .task {
            guard api == nil, !showingDemo else { return }
            #if DEBUG && targetEnvironment(simulator)
            if let key = ProcessInfo.processInfo.environment["TM_UI_FIXTURE"],
               let instance = UUID(uuidString: key),
               let url = URL(string: "https://127.0.0.1:18443/test-" + instance.uuidString) {
                api = TaskManagerAPI(baseURL: url, token: "simulator-only")
                return
            }
            #endif
            if savedDemo {
                showingDemo = true
            } else if let url = try? TaskManagerAPI.serverURL(savedServer),
                      let token = try? ServerCredential.read(savedServer) {
                api = TaskManagerAPI(baseURL: url, token: token)
            }
        }
    }

    private func settings(allowCancel: Bool) -> some View {
        ServerSettings(currentAddress: savedServer, allowCancel: allowCancel) { client in
            showingSettings = false
            savedServer = client.baseURL.absoluteString
            savedDemo = false
            showingDemo = false
            api = client
            workspaceID = UUID()
        } onDemo: {
            showingSettings = false
            savedDemo = true
            showingDemo = true
            api = nil
            workspaceID = UUID()
        }
    }
}
