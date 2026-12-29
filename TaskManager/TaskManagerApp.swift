import SwiftUI
import UIKit

#if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
/// Isolated UI fixture: the actual route coordinator has an unconfirmed
/// prior send, and the normal route is a loopback synthetic HTTP peer.
/// Cloud operations are unavailable by construction.
private struct PendingMetadataBridgeFixture: BridgeClientTransport {
    func prepare(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload) async throws -> BridgePendingHandle {
        throw BridgeRoutingError.unavailable
    }
    func submit(_ handle: BridgePendingHandle) async throws { throw BridgeRoutingError.unavailable }
    func awaitResult(_ handle: BridgePendingHandle, wait: TimeInterval) async throws -> BridgeReplyEnvelope {
        throw BridgeRoutingError.unavailable
    }
    func acknowledge(_ handle: BridgePendingHandle) async throws {}
    func downloadAsset(_ handle: BridgePendingHandle, receipt: BridgeAttachmentReceipt, destination: URL) async throws {
        throw BridgeRoutingError.unavailable
    }
    func reconcile(_ ticket: BridgeTicket) async throws -> BridgeReplyEnvelope? { nil }
}

private actor RecoverableChatOutageFixture {
    private var healthy = false
    func mode() -> String { healthy ? "connected" : "offline" }
    func canRead(_ segments: [String]) -> Bool {
        healthy || !(segments.starts(with: ["api", "claudes", "working"]) ||
            segments.starts(with: ["api", "claudes", "runners"]))
    }
    func recover() -> Bool { healthy = true; return true }
}
#endif

@main
struct TaskManagerApp: App {
    var body: some Scene {
        WindowGroup {
            AppWindow()
        }
        #if targetEnvironment(macCatalyst)
        .commands { CatalystWorkspaceMenu() }
        #endif
    }
}

private enum WorkspaceTab: String, CaseIterable {
    case home = "Home", chats = "Chats", wiki = "Wiki", tasks = "Tasks", more = "More"

    var icon: String {
        switch self {
        case .home: "house"
        case .chats: "bubble.left.and.bubble.right"
        case .wiki: "book"
        case .tasks: "checklist"
        case .more: "circle.grid.2x2"
        }
    }

    var railID: String { "workspace-side-tab-" + rawValue.lowercased() }

    var shortcut: KeyEquivalent {
        switch self {
        case .home: "1"
        case .chats: "2"
        case .wiki: "3"
        case .tasks: "4"
        case .more: "5"
        }
    }
}

#if targetEnvironment(macCatalyst)
private struct CatalystWorkspaceActions {
    let canNavigate: Bool
    let openTab: (WorkspaceTab) -> Void
    let openGlobalSearch: () -> Void
    let openSettings: () -> Void
}

private struct CatalystWorkspaceActionsKey: FocusedValueKey {
    typealias Value = CatalystWorkspaceActions
}

private extension FocusedValues {
    var catalystWorkspaceActions: CatalystWorkspaceActions? {
        get { self[CatalystWorkspaceActionsKey.self] }
        set { self[CatalystWorkspaceActionsKey.self] = newValue }
    }
}

private struct CatalystWorkspaceMenu: Commands {
    @FocusedValue(\.catalystWorkspaceActions) private var actions
    var body: some Commands {
        CommandMenu("Workspace") {
            ForEach(WorkspaceTab.allCases, id: \.self) { tab in
                Button(tab.rawValue) { actions?.openTab(tab) }
                    .keyboardShortcut(tab.shortcut, modifiers: .command)
                    .disabled(actions?.canNavigate != true)
            }
            Divider()
            Button("Global Search…") { actions?.openGlobalSearch() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(actions?.canNavigate != true)
            Button("Connection Settings…") { actions?.openSettings() }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(actions?.canNavigate != true)
        }
    }
}
#endif

private struct WorkspaceSideTabsKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

extension EnvironmentValues {
    var workspaceUsesSideTabs: Bool {
        get { self[WorkspaceSideTabsKey.self] }
        set { self[WorkspaceSideTabsKey.self] = newValue }
    }
}

// Wide layouts already have a side rail. Do not mount a second, hidden
// native tab bar: its container can keep a bottom inset after keyboard
// dismissal (also observed in the iPad-compatible Mac host).
private struct SideRailWorkspaceTabs<Content: View>: View {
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
    @State private var tailnet = EmbeddedTailnetController()
    @State private var profileSync = ServerProfileSync()
    @State private var activeRoute: ServerRoute = .direct
    @State private var restoringTailnet = false
    @State private var restoringExecutorLock = false
    @State private var restoreMessage: String?
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingDemo = false
    @State private var showingSettings = false
    @State private var selections: [URL: String] = [:]
    @State private var readingAnchors: [URL: [String: String]] = [:]
    @State private var conversationDrafts = ConversationDraftStore()
    @State private var workspaceID = UUID()

    @State private var viewportSize: CGSize = .zero
    @State private var selectedTab: WorkspaceTab = .home
    @State private var homeUsesReadingSurface = false
    @State private var chatsUsesGroupedSurface = false
    @State private var wikiUsesGroupedSurface = false
    @State private var moreUsesReadingSurface = false
    @State private var requestedNotification: WorkspaceNotification?
    @State private var requestedHomeModule: HomeModuleShortcut?
    @State private var requestedHomeSearch = false
    @State private var requestedEntity: WorkspaceNotificationNavigation?
    @State private var notificationWebPage: WorkspaceWebPresentation?
    @State private var workspaceArtifactPage: WorkspaceArtifactPresentation?
    @State private var artifactDismissal: (() -> Void)?
    @State private var artifactToolbarIsolation = false

    private var wideViewport: Bool {
        viewportSize.width >= 590 && viewportSize.width > viewportSize.height
    }

    private var usesSideTabs: Bool {
        WorkspaceDesktopHost.isMac ||
            (UIDevice.current.userInterfaceIdiom == .pad && viewportSize.width >= 850)
    }

    private let panePalette = WorkspacePanePalette.native

    var body: some View {
        Group {
            if api != nil || showingDemo {
                Group {
                    if let api {
                        HStack(spacing: 0) {
                            workspaceTabs(api)
                            if usesSideTabs {
                                WorkspaceSideTabRail(selection: $selectedTab)
                            }
                        }
                        .background {
                            if usesSideTabs || wideViewport {
                                // One surface underneath the whole window and
                                // the glass rail, not a separately painted strip.
                                let grouped = (selectedTab == .home && !homeUsesReadingSurface) || selectedTab == .tasks ||
                                    (selectedTab == .chats && chatsUsesGroupedSurface) ||
                                    (selectedTab == .wiki && wikiUsesGroupedSurface) ||
                                    (selectedTab == .more && !moreUsesReadingSurface)
                                let surface = grouped ? panePalette.grouped : panePalette.detail
                                WorkspacePaneSurface(surface).ignoresSafeArea(.container)
                            }
                        }
                        .modifier(WorkspaceLiveNotificationBanner(api: api, enabled: !showingSettings) { item in
                            if let target = item.destination(base: api.baseURL) {
                                openNotificationEntity(target, api: api)
                            } else {
                                requestedNotification = item
                                selectedTab = .more
                            }
                        })
                        .modifier(InternalPluginLinkRouter(api: api, openEntity: { openNotificationEntity($0, api: api) }))
                        .fullScreenCover(item: $notificationWebPage) { page in
                            WorkspaceWebPage(page: page, api: api)
                        }
                        .environment(\.openWorkspaceArtifact) { presentation in
                            guard workspaceArtifactPage == nil else { return }
                            artifactDismissal = presentation.onDismiss
                            // The Catalyst window's native title slot follows
                            // the underlying split even during a full-window
                            // cover. Project the hidden split to two columns,
                            // without changing the user's saved Groups state.
                            if WorkspaceDesktopHost.isCatalyst {
                                var transaction = Transaction(animation: nil)
                                transaction.disablesAnimations = true
                                withTransaction(transaction) {
                                    artifactToolbarIsolation = true
                                    workspaceArtifactPage = presentation
                                }
                            } else {
                                workspaceArtifactPage = presentation
                            }
                        }
                        .fullScreenCover(item: $workspaceArtifactPage, onDismiss: {
                            let finish = artifactDismissal
                            artifactDismissal = nil
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { artifactToolbarIsolation = false }
                            finish?()
                        }) { page in
                            WorkspaceArtifactPage(presentation: page) { workspaceArtifactPage = nil }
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
            } else if restoringExecutorLock {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("Unlocking Executor…").font(.subheadline.weight(.medium))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                .accessibilityIdentifier("executor-lock-restoring")
            } else {
                settings(allowCancel: false)
                    .modifier(WorkspaceSearchHost())
            }
        }
        // One adaptive palette for every entry point, including independent
        // notification/plugin pages and connection settings sheets.
        .environment(\.isWideWorkspace, wideViewport)
        .environment(\.workspaceUsesSideTabs, usesSideTabs)
        .environment(\.workspacePanePalette, panePalette)
        #if targetEnvironment(macCatalyst)
        // Let the native window toolbar merge with the full-height Chat split
        // columns, as it does on the other tabs; keep their native titles.
        .background(CatalystWindowSizeProbe(selection: selectedTab.rawValue)
                    .allowsHitTesting(false))
        .focusedSceneValue(\.catalystWorkspaceActions, CatalystWorkspaceActions(
            canNavigate: api != nil && !showingSettings && notificationWebPage == nil,
            openTab: { tab in guard api != nil, !showingSettings, notificationWebPage == nil else { return }; selectedTab = tab },
            openGlobalSearch: {
                guard api != nil, !showingSettings, notificationWebPage == nil, workspaceArtifactPage == nil else { return }
                requestedHomeSearch = true
                selectedTab = .home
            },
            openSettings: { guard api != nil, !showingSettings, notificationWebPage == nil else { return }; showingSettings = true }
        ))
        #endif
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewportSize = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSUbiquitousKeyValueStore.didChangeExternallyNotification)) {
            profileSync.observed($0)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name.NSUbiquityIdentityDidChange)) { _ in
            profileSync.refresh()
        }
        .task {
            profileSync.refresh()
            guard api == nil, !showingDemo else { return }
            #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
            let launchEnvironment = ProcessInfo.processInfo.environment
            let fixturePort = launchEnvironment["TM_UI_FIXTURE_PORT"].flatMap(UInt16.init).flatMap { $0 > 0 ? $0 : nil } ?? 18443
            let fixtureScheme = launchEnvironment["TM_UI_FIXTURE_HTTP"] == "1" ? "http" : "https"
            if (!WorkspaceDesktopHost.isCatalyst || Bundle.main.bundleIdentifier == "com.california3.taskmanager.catalystqa"),
               let key = launchEnvironment["TM_UI_FIXTURE"],
               let instance = UUID(uuidString: key),
               let url = URL(string: "\(fixtureScheme)://127.0.0.1:\(fixturePort)/test-" + instance.uuidString) {
                if let kind = launchEnvironment["TM_UI_FIXTURE_PROXY_KIND"].flatMap(ServerRoute.init(rawValue:)),
                   kind.isProxy, let port = launchEnvironment["TM_UI_FIXTURE_PROXY_PORT"],
                   var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                    components.host = "tm-browser-fixture.local"
                    if let proxiedURL = components.url,
                       let proxy = try? ServerProxySettings(host: "127.0.0.1", port: port, username: "").tunnel(route: kind, password: "") {
                        api = TaskManagerAPI(baseURL: proxiedURL, token: "simulator-only", appScopedProxy: proxy)
                        return
                    }
                }
                let fixtureClient = TaskManagerAPI(baseURL: url, token: "simulator-only")
                if instance.uuidString == "00000000-0000-4000-8000-000000000363" {
                    let identity = String(repeating: "a", count: 64)
                    let route = BridgeRouteIdentity(serverID: instance, credentialScope: identity)
                    let journal = BridgeJournal(file: FileManager.default.temporaryDirectory
                        .appendingPathComponent("metadata-ui-fixture-" + UUID().uuidString + ".json"))
                    let ticket = BridgeTicket(BridgeRequestEnvelope(route: route, bridgeID: UUID(),
                        operation: .sendMessage, payload: .init(sessionID: "working", text: "synthetic pending send")))
                    do {
                        try await journal.reserve(ticket)
                        try await journal.markSubmitted(ticket.id)
                        try await journal.recordReceipt(id: ticket.id, state: .uncertain, httpStatus: nil, completed: Date())
                        let coordinator = BridgeRouteCoordinator(route: route, direct: fixtureClient,
                            cloud: PendingMetadataBridgeFixture(), journal: journal, identity: identity,
                            identityCheck: { identity }, fallbackCheck: { true })
                        api = fixtureClient.withResourceRouter({ try await coordinator.perform($0) },
                            mode: { await coordinator.currentMode() },
                            probeNormalRoute: { await coordinator.checkNormalRoute() }, cacheID: coordinator.cacheID)
                    } catch {
                        restoreMessage = error.localizedDescription
                    }
                    return
                } else if launchEnvironment["TM_UI_BRIDGE_OUTAGE"] == "recoverable" {
                    let fixture = RecoverableChatOutageFixture()
                    api = fixtureClient.withResourceRouter({ call in
                        guard await fixture.canRead(call.segments) else { throw BridgeRoutingError.unavailable }
                        return try await fixtureClient.directResourceResponse(call)
                    }, mode: { await fixture.mode() }, probeNormalRoute: { await fixture.recover() }, cacheID: UUID())
                } else if launchEnvironment["TM_UI_BRIDGE_OUTAGE"] == "1" {
                    api = fixtureClient.withResourceRouter({ call in
                        if call.segments.starts(with: ["api", "claudes", "working"]) ||
                            call.segments.starts(with: ["api", "claudes", "runners"]) {
                            throw BridgeRoutingError.unavailable
                        }
                        return try await fixtureClient.directResourceResponse(call)
                    }, mode: { "offline" }, probeNormalRoute: { false }, cacheID: UUID())
                } else if launchEnvironment["TM_UI_BRIDGE_INTERACTIONS"] == "1" {
                    // Simulator-only routing fixture: the device cannot open
                    // SSE; the separate host client supplies bounded replay
                    // and revalidates each explicit decision before POST.
                    api = fixtureClient.withResourceRouter({ call in
                        try await fixtureClient.directResourceResponse(call)
                    }, mode: { "bridged" }, probeNormalRoute: { false }, cacheID: UUID())
                } else {
                    api = fixtureClient
                }
                return
            }
            #endif
            if savedDemo {
                showingDemo = true
            } else if let url = try? TaskManagerAPI.serverURL(savedServer) {
                do {
                    let book = try ServerRouteBook.load()
                    let savedRoute = book.route(for: url)
                    let profile = CloudServerProfile.saved(address: url.absoluteString, book: book)
                    let syncedCredentials = profile.flatMap { profileSync.credentials(for: $0) }
                    let privileges = restoredPrivileges(profile, synced: syncedCredentials)
                    activeRoute = savedRoute
                    if ServerConnectionSelection.saved(for: profile) == .bridge {
                        guard let profile, let syncedCredentials else { throw BridgeRoutingError.bridgeUnavailable }
                        // Restore the exact selected Bridge, even while the Mac
                        // or its underlying normal connection is temporarily offline.
                        api = try BridgeMobileConnection.explicitBridge(baseURL: url, profile: profile,
                            sync: profileSync, proposed: syncedCredentials)
                    } else if savedRoute == .tailscale {
                        guard tailnet.isAvailable else { throw ServerRouteError.unavailable }
                        restoringTailnet = true
                        tailnet.connect()
                    } else if savedRoute == .executorLock {
                        // One restore attempt, never silently fall back to a
                        // direct connection if the saved lock is unavailable.
                        restoringExecutorLock = true
                        defer { restoringExecutorLock = false }
                        let proposed = try CloudServerCredentialSet(
                            token: syncedCredentials?.token ?? ServerCredential.read(url.absoluteString),
                            executorPassword: syncedCredentials?.executorPassword ?? ServerCredential.read("executor-lock:" + url.absoluteString),
                            gatewayToken: syncedCredentials?.gatewayToken ?? ServerCredential.read("executor-gateway:" + url.absoluteString),
                            adminKey: privileges.adminKey, executorsAuth: privileges.executorsPassword)
                        let client = try await BridgeMobileConnection.connectConfigured(baseURL: url, profile: profile,
                                                          sync: profileSync, proposed: proposed) {
                            try await TaskManagerAPI.executorLocked(baseURL: url, password: proposed.executorPassword,
                                gatewayToken: proposed.gatewayToken, targetToken: proposed.token)
                                .withPrivilegedCredentials(privileges)
                        }
                        try await client.checkConnection()
                        guard savedServer == url.absoluteString, activeRoute == .executorLock, api == nil else {
                            if !client.hasDeferredNormalRoute { client.transport.invalidateAndCancel() }
                            return
                        }
                        api = client
                    } else {
                        let token = try syncedCredentials?.token ?? ServerCredential.read(url.absoluteString)
                        if savedRoute.isProxy {
                            guard let proxy = try ServerRouteBook.load().proxy(for: url) else { throw ServerRouteError.invalidRouteData }
                            let password = try syncedCredentials?.proxyPassword ?? ServerCredential.read("proxy:" + url.absoluteString)
                            let client = TaskManagerAPI(baseURL: url, token: token, appScopedProxy: try proxy.tunnel(route: savedRoute, password: password))
                                .withPrivilegedCredentials(privileges)
                            api = try BridgeMobileConnection.wrap(client, profile: profile, sync: profileSync)
                        } else {
                            let client = TaskManagerAPI(baseURL: url, token: token).withPrivilegedCredentials(privileges)
                            api = try BridgeMobileConnection.wrap(client, profile: profile, sync: profileSync)
                        }
                    }
                } catch { restoreMessage = error.localizedDescription }
            }
        }
        // Explicit Bridge only checks Bridge health, including after restore
        // or returning to foreground. Offline retries stay on that route;
        // do not materialize the normal provider or touch a raw transport.
        .task(id: "\(api?.bridgeCacheID?.uuidString ?? "")/\(scenePhase == .active)") {
            guard scenePhase == .active, let current = api, current.hasResourceRouter else { return }
            var nextBridgeHealth = Date.distantPast
            while !Task.isCancelled {
                let mode = await current.currentRouteMode()
                if current.usesExplicitBridge, mode != "bridged", Date() >= nextBridgeHealth {
                    nextBridgeHealth = Date().addingTimeInterval(30)
                    try? await current.checkConnection()
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .task(id: api?.hasDeferredNormalRoute == true && api?.usesExplicitBridge != true) {
            while !Task.isCancelled, let current = api, current.hasDeferredNormalRoute, !current.usesExplicitBridge {
                let generation = workspaceID
                let restored = await current.materializedNormalRoute()
                if let restored, workspaceID == generation, api?.hasDeferredNormalRoute == true {
                    api = restored
                    break
                }
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .onChange(of: tailnet.phase) { _, phase in
            if phase == .ready, restoringTailnet { Task { await restoreSavedTailnetServer() } }
            if phase == .disconnected || phase == .failed {
                if activeRoute == .tailscale, api != nil, api?.usesExplicitBridge != true {
                    detachTailnetServer(message: ServerRouteError.proxyUnavailable.localizedDescription)
                }
                if phase == .failed, restoringTailnet {
                    restoringTailnet = false
                    restoreMessage = ServerRouteError.proxyUnavailable.localizedDescription
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                tailnet.pauseStatusPolling()
                if let api { Task { await api.privilegeSession.reset() } }
            }
            if phase == .active {
                profileSync.refresh()
                if activeRoute == .executorLock, let client = api, !client.usesExplicitBridge {
                    let id = workspaceID
                    Task {
                        do { try await client.checkConnection() }
                        catch TaskManagerAPI.Failure.http(let code) where code == 401 || code == 403 {
                            guard id == workspaceID, activeRoute == .executorLock else { return }
                            client.transport.invalidateAndCancel()
                            api = nil
                            restoreMessage = "Executor Lock authorization expired or was rejected. Connect again to unlock."
                        } catch { /* Offline: retain the workspace and its draft. */ }
                    }
                }
                tailnet.resumeStatusPolling()
                if activeRoute == .tailscale, let client = api, !client.usesExplicitBridge {
                    let id = workspaceID
                    Task {
                        do { try await client.checkConnection() }
                        catch {
                            guard id == workspaceID, activeRoute == .tailscale else { return }
                            if BridgeFailureClassifier.classify(error) == .networkUnavailable {
                                return // retain the workspace for a verified route outage
                            }
                            detachTailnetServer(message: ServerRouteError.proxyUnavailable.localizedDescription)
                            await tailnet.disconnect()
                        }
                    }
                }
            }
        }
    }

    private func restoredPrivileges(_ profile: CloudServerProfile?, synced: CloudServerCredentialSet?) -> ServerPrivilegedCredentials {
        guard let profile else { return .init() }
        return .init(adminKey: synced?.adminKey ?? ((try? ServerCredential.read(profile.adminCredentialKey)) ?? ""),
                     executorsPassword: synced?.executorsAuth ?? ((try? ServerCredential.read(profile.executorsCredentialKey)) ?? ""))
    }

    @MainActor private func detachTailnetServer(message: String) {
        api?.revokeConnectionSelection()
        api?.transport.invalidateAndCancel()
        api = nil
        requestedNotification = nil
        requestedHomeModule = nil
        requestedHomeSearch = false
        requestedEntity = nil
        notificationWebPage = nil
        restoringTailnet = false
        restoreMessage = message
    }

    @MainActor private func restoreSavedTailnetServer() async {
        guard restoringTailnet, activeRoute == .tailscale, api == nil else { return }
        restoringTailnet = false
        do {
            let url = try TaskManagerAPI.serverURL(savedServer)
            guard try ServerRouteBook.load().route(for: url) == .tailscale else { throw ServerRouteError.notReady }
            let book = try ServerRouteBook.load()
            let profile = CloudServerProfile.saved(address: url.absoluteString, book: book)
            let synced = profile.flatMap { profileSync.credentials(for: $0) }
            let direct = try await tailnet.client(for: url, token: synced?.token ?? ServerCredential.read(url.absoluteString))
            let client = try BridgeMobileConnection.wrap(direct.withPrivilegedCredentials(restoredPrivileges(profile, synced: synced)),
                                                          profile: profile, sync: profileSync)
            try await client.checkConnection()
            guard activeRoute == .tailscale, api == nil, !showingDemo, tailnet.phase == .ready,
                  savedServer == url.absoluteString else {
                client.transport.invalidateAndCancel()
                return
            }
            api = client
            restoreMessage = nil
        } catch {
            if api == nil { restoreMessage = error.localizedDescription }
        }
    }

    private func openNotificationEntity(_ target: WorkspaceNotificationDestination, api: TaskManagerAPI) {
        guard self.api?.baseURL == api.baseURL else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        switch target {
        case .session:
            requestedEntity = .init(destination: target)
            selectedTab = .chats
        case .task:
            requestedEntity = .init(destination: target)
            selectedTab = .tasks
        case .wiki:
            requestedEntity = .init(destination: target)
            selectedTab = .wiki
        case .web(let url):
            notificationWebPage = WorkspaceWebPresentation(url: url, api: api)
        }
    }

    private func openHomeDestination(_ target: HomeDestination, api: TaskManagerAPI) {
        guard self.api?.baseURL == api.baseURL else { return }
        switch target {
        case .chats: selectedTab = .chats
        case .wiki: selectedTab = .wiki
        case .tasks: selectedTab = .tasks
        case .more: selectedTab = .more
        case .module(let module):
            requestedHomeModule = module
            selectedTab = .more
        case .entity(let entity): openNotificationEntity(entity, api: api)
        case .notification(let item):
            requestedNotification = item
            selectedTab = .more
        }
    }

    @ViewBuilder
    private func workspaceTabs(_ api: TaskManagerAPI) -> some View {
        if usesSideTabs && !WorkspaceDesktopHost.isCatalyst {
            SideRailWorkspaceTabs(selection: selectedTab) { tab in
                workspaceTab(tab, api: api)
            }
        } else {
            TabView(selection: $selectedTab) {
                Tab("Home", systemImage: WorkspaceTab.home.icon, value: .home) {
                    AnyView(workspaceTab(.home, api: api).toolbar(WorkspaceDesktopHost.isCatalyst ? .hidden : .automatic, for: .tabBar))
                }
                Tab("Chats", systemImage: WorkspaceTab.chats.icon, value: .chats) {
                    AnyView(workspaceTab(.chats, api: api).toolbar(WorkspaceDesktopHost.isCatalyst ? .hidden : .automatic, for: .tabBar))
                }
                Tab("Wiki", systemImage: WorkspaceTab.wiki.icon, value: .wiki) {
                    AnyView(workspaceTab(.wiki, api: api).toolbar(WorkspaceDesktopHost.isCatalyst ? .hidden : .automatic, for: .tabBar))
                }
                Tab("Tasks", systemImage: WorkspaceTab.tasks.icon, value: .tasks) {
                    AnyView(workspaceTab(.tasks, api: api).toolbar(WorkspaceDesktopHost.isCatalyst ? .hidden : .automatic, for: .tabBar))
                }
                Tab("More", systemImage: WorkspaceTab.more.icon, value: .more) {
                    AnyView(workspaceTab(.more, api: api).toolbar(WorkspaceDesktopHost.isCatalyst ? .hidden : .automatic, for: .tabBar))
                }
            }
            .toolbar(WorkspaceDesktopHost.isCatalyst ? .hidden : .automatic, for: .tabBar)
        }
    }

    @ViewBuilder
    private func workspaceTab(_ tab: WorkspaceTab, api: TaskManagerAPI) -> some View {
        switch tab {
        case .home:
            HomeDashboardView(api: api, isVisible: selectedTab == .home && !showingSettings,
                              usesReadingSurface: $homeUsesReadingSurface, requestedSearch: $requestedHomeSearch,
                              open: { openHomeDestination($0, api: api) },
                              openSettings: { showingSettings = true })
        case .chats:
            ConversationsView(
                api: api,
                settings: { showingSettings = true },
                selected: Binding(get: { selections[api.baseURL] }, set: { selections[api.baseURL] = $0 }),
                readingAnchors: Binding(get: { readingAnchors[api.baseURL] ?? [:] }, set: { readingAnchors[api.baseURL] = $0 }),
                draftStore: conversationDrafts,
                usesGroupedSurface: $chatsUsesGroupedSurface, requestedEntity: $requestedEntity,
                isolatesArtifactToolbar: artifactToolbarIsolation
            )
            .environment(\.chatContextTabVisible, selectedTab == .chats && !showingSettings)
        case .wiki:
            WikiWorkspaceView(api: api, usesGroupedSurface: $wikiUsesGroupedSurface, requestedEntity: $requestedEntity)
        case .tasks:
            WorkspaceView(api: api, kind: .tasks, requestedEntity: $requestedEntity) { showingSettings = true }
        case .more:
            MoreModulesView(api: api, usesReadingSurface: $moreUsesReadingSurface, requestedNotification: $requestedNotification, requestedHomeModule: $requestedHomeModule, openNotificationEntity: { openNotificationEntity($0, api: api) }) { showingSettings = true }
        }
    }

    private func settings(allowCancel: Bool) -> some View {
        ServerSettings(currentAddress: savedServer, allowCancel: allowCancel, tailnet: tailnet,
                       initialError: restoreMessage, profileSync: profileSync,
                       activeMode: { await api?.currentRouteMode() },
                       activeMetrics: { await api?.bridgeMetrics() },
                       clearLocalCache: { await api?.clearLocalBridgeCache() }) { client, route in
            api?.revokeConnectionSelection()
            if activeRoute != .direct && api?.usesExplicitBridge != true { api?.transport.invalidateAndCancel() }
            restoringTailnet = false
            restoreMessage = nil
            activeRoute = route
            if route != .tailscale || client.usesExplicitBridge { Task { await tailnet.disconnect() } }
            showingSettings = false
            savedServer = client.baseURL.absoluteString
            savedDemo = false
            showingDemo = false
            if api?.baseURL != client.baseURL { selectedTab = .home }
            api = client
            requestedNotification = nil
            requestedHomeModule = nil
            requestedHomeSearch = false
            requestedEntity = nil
            notificationWebPage = nil
            workspaceID = UUID()
        } onDemo: {
            api?.revokeConnectionSelection()
            if activeRoute != .direct && api?.usesExplicitBridge != true { api?.transport.invalidateAndCancel() }
            restoringTailnet = false
            activeRoute = .direct
            Task { await tailnet.disconnect() }
            showingSettings = false
            savedDemo = true
            showingDemo = true
            api = nil
            requestedNotification = nil
            requestedHomeModule = nil
            requestedHomeSearch = false
            requestedEntity = nil
            notificationWebPage = nil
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
                #if targetEnvironment(macCatalyst)
                .help(tab.rawValue)
                #endif
            }
        }
        .padding(3)
    }
}
