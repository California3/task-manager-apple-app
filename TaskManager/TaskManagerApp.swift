import SwiftUI
import UIKit

@main
struct TaskManagerApp: App {
    var body: some Scene {
        WindowGroup {
            AppWindow()
        }
    }
}

private enum WorkspaceTab: String, CaseIterable {
    case chats = "Chats", wiki = "Wiki", tasks = "Tasks", more = "More"

    var icon: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right"
        case .wiki: "book"
        case .tasks: "checklist"
        case .more: "circle.grid.2x2"
        }
    }

    var railID: String { "workspace-side-tab-" + rawValue.lowercased() }
}

private struct WorkspaceSideTabsKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

extension EnvironmentValues {
    var workspaceUsesSideTabs: Bool {
        get { self[WorkspaceSideTabsKey.self] }
        set { self[WorkspaceSideTabsKey.self] = newValue }
    }
}

// The Mac compatibility host can reserve space for an invisible native tab bar.
private struct MacWorkspaceTabs<Content: View>: View {
    let selection: WorkspaceTab
    @ViewBuilder let content: (WorkspaceTab) -> Content
    @State private var visited: Set<WorkspaceTab> = []

    var body: some View {
        ZStack {
            ForEach(WorkspaceTab.allCases, id: \.self) { tab in
                let isActive = tab == selection
                if isActive || visited.contains(tab) {
                    content(tab)
                        .opacity(isActive ? 1 : 0)
                        .allowsHitTesting(isActive)
                        .accessibilityHidden(!isActive)
                        .zIndex(isActive ? 1 : 0)
                }
            }
        }
        .onChange(of: selection, initial: true) { previous, current in
            visited.insert(previous)
            visited.insert(current)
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
    @State private var draftFiles: [URL: [String: [DraftChatAttachment]]] = [:]
    @State private var workspaceID = UUID()

    @State private var viewportSize: CGSize = .zero
    @State private var selectedTab: WorkspaceTab = .chats
    @State private var chatsUsesGroupedSurface = false
    @State private var wikiUsesGroupedSurface = false
    @State private var moreUsesReadingSurface = false
    @Environment(\.colorScheme) private var colorScheme

    private var wideViewport: Bool {
        viewportSize.width >= 590 && viewportSize.width > viewportSize.height
    }

    private var usesSideTabs: Bool {
        ProcessInfo.processInfo.isiOSAppOnMac ||
            (UIDevice.current.userInterfaceIdiom == .pad && viewportSize.width >= 850)
    }

    private var panePalette: WorkspacePanePalette { usesSideTabs ? .duo(colorScheme) : .native }

    private var systemTabVisibility: Visibility { usesSideTabs ? .hidden : .automatic }

    var body: some View {
        Group {
            if api != nil || showingDemo {
                Group {
                    if let api {
                        HStack(spacing: 0) {
                            workspaceTabs(api)
                                .environment(\.isWideWorkspace, wideViewport)
                                .environment(\.workspaceUsesSideTabs, usesSideTabs)
                                .environment(\.workspacePanePalette, panePalette)
                            if usesSideTabs {
                                WorkspaceSideTabRail(selection: $selectedTab)
                            }
                        }
                        .background {
                            if usesSideTabs || wideViewport {
                                // One surface underneath the whole window and
                                // the glass rail, not a separately painted strip.
                                let grouped = selectedTab == .tasks ||
                                    (selectedTab == .chats && chatsUsesGroupedSurface) ||
                                    (selectedTab == .wiki && wikiUsesGroupedSurface) ||
                                    (selectedTab == .more && !moreUsesReadingSurface)
                                let surface = grouped ? panePalette.grouped : panePalette.detail
                                surface.ignoresSafeArea(.container)
                            }
                        }
                    } else {
                        WorkspaceView(api: nil) { showingSettings = true }
                    }
                }
                    .id(workspaceID)
                    .modifier(WorkspaceSearchHost())
                    .sheet(isPresented: $showingSettings) {
                        settings(allowCancel: true)
                            .modifier(WorkspaceSearchHost())
                    }
            } else {
                settings(allowCancel: false)
                    .modifier(WorkspaceSearchHost())
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewportSize = $0 }
        .task {
            guard api == nil, !showingDemo else { return }
            #if DEBUG && targetEnvironment(simulator)
            let launchEnvironment = ProcessInfo.processInfo.environment
            let fixturePort = launchEnvironment["TM_UI_FIXTURE_PORT"].flatMap(UInt16.init).flatMap { $0 > 0 ? $0 : nil } ?? 18443
            let fixtureScheme = launchEnvironment["TM_UI_FIXTURE_HTTP"] == "1" ? "http" : "https"
            if let key = launchEnvironment["TM_UI_FIXTURE"],
               let instance = UUID(uuidString: key),
               let url = URL(string: "\(fixtureScheme)://127.0.0.1:\(fixturePort)/test-" + instance.uuidString) {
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

    @ViewBuilder
    private func workspaceTabs(_ api: TaskManagerAPI) -> some View {
        if ProcessInfo.processInfo.isiOSAppOnMac {
            MacWorkspaceTabs(selection: selectedTab) { tab in
                workspaceTab(tab, api: api)
            }
        } else {
            TabView(selection: $selectedTab) {
                Tab("Chats", systemImage: WorkspaceTab.chats.icon, value: .chats) {
                    AnyView(workspaceTab(.chats, api: api).toolbar(systemTabVisibility, for: .tabBar))
                }
                Tab("Wiki", systemImage: WorkspaceTab.wiki.icon, value: .wiki) {
                    AnyView(workspaceTab(.wiki, api: api).toolbar(systemTabVisibility, for: .tabBar))
                }
                Tab("Tasks", systemImage: WorkspaceTab.tasks.icon, value: .tasks) {
                    AnyView(workspaceTab(.tasks, api: api).toolbar(systemTabVisibility, for: .tabBar))
                }
                Tab("More", systemImage: WorkspaceTab.more.icon, value: .more) {
                    AnyView(workspaceTab(.more, api: api).toolbar(systemTabVisibility, for: .tabBar))
                }
            }
            .toolbar(systemTabVisibility, for: .tabBar)
        }
    }

    @ViewBuilder
    private func workspaceTab(_ tab: WorkspaceTab, api: TaskManagerAPI) -> some View {
        switch tab {
        case .chats:
            ConversationsView(
                api: api,
                settings: { showingSettings = true },
                selected: Binding(get: { selections[api.baseURL] }, set: { selections[api.baseURL] = $0 }),
                readingAnchors: Binding(get: { readingAnchors[api.baseURL] ?? [:] }, set: { readingAnchors[api.baseURL] = $0 }),
                drafts: Binding(get: { drafts[api.baseURL] ?? [:] }, set: { drafts[api.baseURL] = $0 }),
                draftFiles: Binding(get: { draftFiles[api.baseURL] ?? [:] }, set: { draftFiles[api.baseURL] = $0 }),
                usesGroupedSurface: $chatsUsesGroupedSurface
            )
            .environment(\.chatContextTabVisible, selectedTab == .chats && !showingSettings)
        case .wiki:
            WikiWorkspaceView(api: api, usesGroupedSurface: $wikiUsesGroupedSurface)
        case .tasks:
            WorkspaceView(api: api, kind: .tasks) { showingSettings = true }
        case .more:
            MoreModulesView(api: api, usesReadingSurface: $moreUsesReadingSurface) { showingSettings = true }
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

private struct WorkspaceSideTabRail: View {
    @Binding var selection: WorkspaceTab
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if #available(iOS 26.0, *), !reduceTransparency {
                buttons.glassEffect(.regular, in: Capsule())
            } else {
                buttons.background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            }
        }
        .padding(.horizontal, 7)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace-side-tab-rail")
    }

    private var buttons: some View {
        VStack(spacing: 0) {
            ForEach(WorkspaceTab.allCases, id: \.self) { tab in
                Button {
                    selection = tab
                } label: {
                    Image(systemName: tab.icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(selection == tab ? Color.accentColor : Color.primary)
                        .frame(width: 44, height: 44)
                        .background(selection == tab ? Color.primary.opacity(0.08) : .clear, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(tab.rawValue))
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
                .accessibilityIdentifier(tab.railID)
            }
        }
        .padding(3)
    }
}
