import SwiftUI
import Observation
import CryptoKit

// The Mac compatibility split host owns the area above the detail stack.
// A page background alone can leave that area white while the adjacent rail
// has already switched to the grouped canvas. Keep native navigation controls.
private struct ConversationSplitDetailsCanvas: ViewModifier {
    let color: Color
    let active: Bool

    func body(content: Content) -> some View {
        content
            .background {
                if active { WorkspacePaneSurface(color).ignoresSafeArea(.container) }
            }
    }
}

private struct CatalystGroupHeaderTitle: ViewModifier {
    @Environment(\.horizontalSizeClass) private var width
    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content.toolbar {
            if width == .regular {
                ToolbarItem(placement: .principal) {
                    Text("Groups").font(.headline).lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        #else
        content
        #endif
    }
}

struct ConversationsView: View {
    let api: TaskManagerAPI
    let settings: () -> Void
    @State private var sessions: [Conversation] = []
    @State private var bridgeCached = false
    @State private var groups: [ConversationGroup] = []
    @State private var scope: ConversationScope = .all
    @State private var chosenScope: ConversationScope?
    @Environment(\.scenePhase) private var scenePhase
    @State private var transcriptAtEnd: String?
    @State private var unreadCompletions: [String: Date] = [:]
    @AppStorage("taskManagerUnreadCompletionsV1") private var rememberedCompletions = Data()
    private static let completionLifetime: TimeInterval = 7 * 24 * 60 * 60

    private var completionNamespace: String {
        SHA256.hash(data: Data(api.baseURL.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func loadRememberedCompletions() {
        let saved = (try? JSONDecoder().decode([String: [String: Date]].self, from: rememberedCompletions)) ?? [:]
        unreadCompletions = (saved[completionNamespace] ?? [:]).filter {
            Date().timeIntervalSince($0.value) < Self.completionLifetime
        }
    }

    private func saveRememberedCompletions() {
        var saved = (try? JSONDecoder().decode([String: [String: Date]].self, from: rememberedCompletions)) ?? [:]
        let now = Date()
        saved = saved.mapValues { $0.filter { now.timeIntervalSince($0.value) < Self.completionLifetime } }
            .filter { !$0.value.isEmpty }
        saved[completionNamespace] = unreadCompletions.isEmpty ? nil : unreadCompletions
        if let bytes = try? JSONEncoder().encode(saved) { rememberedCompletions = bytes }
    }

    @State private var rosterPollID = UUID()
    @State private var confirmedAwaitingSessions: Set<String> = []
    @State private var awaitingFromHistory: Set<String> = []
    @State private var lastAwaitingScan: Date?

    @State private var groupName = ""
    @State private var addingGroup = false
    @State private var groupToRename: ConversationGroup?
    @State private var renamingGroup = false
    @State private var groupManagement: ChatGroupManagementIntent?
    @Environment(\.horizontalSizeClass) private var navigationWidth
    @State private var groupSearch = ""
    @State private var lastSelection: [ConversationScope: String] = [:]
    @State private var changingGroup = false
    private struct NewSessionRoute: Identifiable {
        let id = UUID()
        let group: String?
    }
    @State private var newSessionRoute: NewSessionRoute?
    @State private var newSessionStart: String?
    @State private var rowPanel: SessionRowPanel?
    @State private var forkCandidate: Conversation?
    @State private var forkingSession = false
    @State private var maintenanceCandidate: SessionMaintenance?
    @State private var maintainingSessions: Set<String> = []

    private enum SessionMaintenance {
        case stop(Conversation)
        case delete(Conversation)

        var session: Conversation {
            switch self {
            case .stop(let session), .delete(let session): session
            }
        }
        var action: String {
            switch self {
            case .stop: "Stop session"
            case .delete: "Delete session"
            }
        }
        var warning: String {
            switch self {
            case .stop(let session):
                return "Stop “\(session.displayTitle)” and interrupt its current work? This also turns off Keep Running. You can still read its conversation history."
            case .delete(let session):
                let workspace: String
                if session.isTmForkSubdir == true {
                    workspace = "The workspace folder Task Manager created for this fork may also be deleted."
                } else if session.isExternalWs == true {
                    workspace = "The external workspace folder is kept."
                } else {
                    workspace = "The managed workspace may also be deleted."
                }
                return "Permanently delete “\(session.displayTitle)”? Its conversation history may be removed. \(workspace)"
            }
        }
    }

    private enum SessionRowPanel: Identifiable {
        case preview(Conversation)
        case files(Conversation)
        case notebook(Conversation)

        var id: String {
            switch self {
            case .preview(let session): "preview-" + session.id
            case .files(let session): "files-" + session.id
            case .notebook(let session): "notebook-" + session.id
            }
        }
    }

    @Binding var selected: String?
    @Binding var readingAnchors: [String: String]
    let draftStore: ConversationDraftStore
    @Binding var usesGroupedSurface: Bool
    @Binding var requestedEntity: WorkspaceNotificationNavigation?
    var isolatesArtifactToolbar = false
    @State private var notificationOpenError = false
    @Environment(\.workspacePanePalette) private var palette
    @State private var groupedSurfaceSession: String?
    @State private var search = ""
    @State private var messageSearch: MessageSearch?
    @State private var messageSearchRetry = UUID()
    @State private var searchDestination: TaskManagerAPI.MessageSearchHit.ID?
    @State private var conversationMounts: [String: UUID] = [:]
    @State private var reloadProbeSession: String?

    private struct MessageSearch {
        let term: String
        let server: URL
        let result: Result<[TaskManagerAPI.MessageSearchHit], Error>
    }

    private struct MessageSearchRequest: Equatable {
        let term: String
        let retry: UUID
        let server: URL
    }

    private var searchTerm: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSearchMessages: Bool { searchTerm.unicodeScalars.count >= 2 }
    @State private var loading = true
    @State private var error: String?

    @State private var composerModes: [String: ComposerMode] = [:]
    @State private var starredOnly = false
    @State private var editor: ConversationEditorMode?
    @State private var updatingStars: Set<String> = []
    @State private var listRevision = UUID()
    @State private var previews: [String: RowPreview] = [:]
    @State private var loadingPreviews: Set<String> = []

    private struct RowPreview {
        let version: RowPreviewKey
        let text: String?
    }

    private struct RowPreviewKey: Equatable {
        let revision: UUID
        let updatedAt: Double?
    }
    @State private var visibility = NavigationSplitViewVisibility.all
    #if targetEnvironment(macCatalyst)
    @Environment(\.chatContextTabVisible) private var desktopChatsVisible
    @State private var appliedDesktopGroupsDefault = false

    private var initialDesktopGroups: some View {
        CatalystInitialChatGroups(
            active: desktopChatsVisible && !isolatesArtifactToolbar && !appliedDesktopGroupsDefault,
            claim: {
                guard desktopChatsVisible, !isolatesArtifactToolbar, !appliedDesktopGroupsDefault else { return false }
                appliedDesktopGroupsDefault = true
                visibility = .all
                return true
            }
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    #endif

    private var effectiveSplitVisibility: Binding<NavigationSplitViewVisibility> {
        guard WorkspaceDesktopHost.isCatalyst else { return $visibility }
        return Binding(get: {
            guard isolatesArtifactToolbar else { return visibility }
            // A full-window Artifact must use the same native title slot
            // whether Groups was shown or hidden. Preserve the original
            // visibility as the source of truth and ignore temporary writes
            // from the covered native split during the reader's lifetime.
            return visibility == .detailOnly ? .detailOnly : .doubleColumn
        }, set: { value in
            if !isolatesArtifactToolbar { visibility = value }
        })
    }
    @State private var preferredColumn = NavigationSplitViewColumn.sidebar
    @State private var duoHingeClosed: Bool?
    @State private var duoFullyOpen = false
    @State private var duoPartiallyOpen = false
    @State private var horizontalDivision: CGRect?
    @State private var bookShowsGroups = false
    @State private var compactSessionPushNotBefore: TimeInterval = 0
    @State private var conversationWindowSize: CGSize = .zero

    private enum CompactRoute: Hashable {
        case sessions(ConversationScope)
        case conversation(String)
    }

    private var isCompactNavigation: Bool { navigationWidth == .compact || horizontalDivision != nil }

    private var conversationWindowIsLandscape: Bool {
        conversationWindowSize.width > conversationWindowSize.height
    }

    private var usesDuoBookLayout: Bool {
        #if DEBUG && targetEnvironment(simulator)
        // Lets layout regression run without relying on an XCTest hinge driver.
        let fixture = ProcessInfo.processInfo.environment["TM_UI_FIXTURE"] != nil
            && ProcessInfo.processInfo.environment["TM_UI_DUO_BOOK"] == "1"
        #else
        let fixture = false
        #endif
        return horizontalDivision == nil && (duoPartiallyOpen || fixture) && conversationWindowIsLandscape && navigationWidth == .regular
    }

    private var collapsesGroupsAfterPicking: Bool {
        navigationWidth == .regular && (duoFullyOpen || usesDuoBookLayout)
    }

    private var matches: [Conversation] {
        sessions.filter {
            scope.includes($0) && (!starredOnly || $0.starred == true) &&
            (searchTerm.isEmpty || $0.displayTitle.localizedCaseInsensitiveContains(searchTerm))
        }
    }

    var body: some View {
        if #available(iOS 27.1, *) {
            conversationsNavigation.onHingeChange { _, context in
                duoHingeClosed = context.hinge.map { $0.status == .closed }
                duoFullyOpen = context.hinge?.status == .fullyOpen
                duoPartiallyOpen = context.hinge?.status == .partiallyOpen
            }
        } else {
            conversationsNavigation
        }
    }

    private var conversationsNavigation: some View {
        Group {
            if #available(iOS 27.1, *), usesDuoBookLayout {
                bookNavigation
            } else if isCompactNavigation {
                CompactNavigationHost(routes: compactRoutes, onNavigate: applyCompactRoutes) {
                    groupDirectory
                } sessions: {
                    sessionList
                } detail: { id in
                    conversationDetail(id)
                }
            } else {
                NavigationSplitView(columnVisibility: effectiveSplitVisibility, preferredCompactColumn: $preferredColumn) {
                    groupDirectory
                } content: {
                    sessionList
                        #if targetEnvironment(macCatalyst)
                        .background(initialDesktopGroups)
                        #endif
                } detail: {
                    // The detail column owns push navigation independently
                    // of the group and session selection columns.
                    NavigationStack {
                        conversationDetail(selected)
                            #if targetEnvironment(macCatalyst)
                            .background(initialDesktopGroups)
                            #endif
                    }
                }
                .navigationSplitViewStyle(.balanced)
                #if targetEnvironment(macCatalyst)
                // The hidden native titlebar must not reserve a second band
                // above the three navigation columns. SwiftUI still owns the
                // individual navigation bars, scroll insets and toolbar items.
                .ignoresSafeArea(.container, edges: .top)
                .navigationTitle(scope.title(groups))
                #endif
                .modifier(ConversationSplitDetailsCanvas(
                    color: palette.grouped,
                    active: WorkspaceDesktopHost.isMac && usesGroupedSurface
                ))
            }
        }
        .background {
            if #available(iOS 27.1, *) {
                DuoHorizontalDivisionProbe(observesHinge: duoPartiallyOpen) { horizontalDivision = $0 }
            }
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            conversationWindowSize = size
        }
        .onChange(of: groupedSurfaceSession != nil && groupedSurfaceSession == selected, initial: true) { _, grouped in
            usesGroupedSurface = grouped
        }
        .onChange(of: usesDuoBookLayout) { _, book in
            // Enter book posture on the existing conversation, not on Groups.
            if book { bookShowsGroups = false }
        }
        .onChange(of: navigationWidth, initial: true) { _, width in
            if width == .regular, chosenScope == nil {
                chosenScope = scope
            }
        }
        .onChange(of: collapsesGroupsAfterPicking) { _, opened in
            // Carry the active chat into the two-column layout. Presenting
            // Groups over it would intercept the first gesture after unfolding.
            if opened, selected != nil { visibility = .doubleColumn }
        }
        .task(id: requestedEntity?.id) {
            guard let request = requestedEntity,
                  case .session(let sid, let event) = request.destination else { return }
            do {
                let session: Conversation
                if let existing = sessions.first(where: { $0.id == sid }) {
                    session = existing
                } else {
                    session = try await api.request(["api", "claudes", sid])
                }
                try Task.checkCancellation()
                guard requestedEntity?.id == request.id, session.id == sid else { return }
                // Reading an old session is not an explicit Resume.
                newSessionStart = nil
                if let event { searchDestination = .init(sessionID: sid, eventID: event) }
                else { searchDestination = nil }
                open(session)
                bookShowsGroups = false
                if collapsesGroupsAfterPicking { visibility = .doubleColumn }
                requestedEntity = nil
            } catch {
                guard !Task.isCancelled, requestedEntity?.id == request.id else { return }
                requestedEntity = nil
                notificationOpenError = true
            }
        }
        .alert("Couldn’t open linked conversation", isPresented: $notificationOpenError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The session may no longer exist or be reachable on this server.")
        }
        .onChange(of: selected) { _, sid in
            if newSessionStart != sid { newSessionStart = nil }
            if let sid, sessions.contains(where: { $0.id == sid && scope.includes($0) }) {
                lastSelection[scope] = sid
            }
        }
        .sheet(item: $newSessionRoute) { route in
            NewSessionEditor(api: api, groups: groups, group: route.group) { options in
                let created = try await api.newConversation(options)
                // Create is an explicit user request to start a brand-new
                // conversation; revisiting an old stopped session is not.
                newSessionStart = created.id
                open(created)
                return created
            }
        }
        .fullScreenCover(item: $rowPanel) { panel in
            if case .notebook(let session) = panel {
                NotebookWorkspace(api: api, session: session) { rowPanel = nil }
            } else {
            NavigationStack {
                Group {
                    switch panel {
                    case .preview(let session):
                        SessionHistoryPreview(api: api, session: session)
                    case .files(let session):
                        WorkspaceFilesScreen(api: api, sessionID: session.id)
                    case .notebook:
                        EmptyView()
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { rowPanel = nil }
                    }
                }
            }
            }
        }
        .alert("Fork conversation?", isPresented: Binding(
            get: { forkCandidate != nil }, set: { if !$0 { forkCandidate = nil } }
        ), presenting: forkCandidate) { session in
            Button("Cancel", role: .cancel) {}
            Button("Fork") { Task { await forkFromList(session) } }
        } message: { session in
            Text("Create a new conversation from “\(session.displayTitle)”? The original stays unchanged.")
        }
        .alert(maintenanceCandidate?.action ?? "", isPresented: Binding(
            get: { maintenanceCandidate != nil }, set: { if !$0 { maintenanceCandidate = nil } }
        ), presenting: maintenanceCandidate) { action in
            Button("Cancel", role: .cancel) {}
            Button(action.action, role: .destructive) { Task { await performMaintenance(action) } }
        } message: { action in
            Text(verbatim: action.warning)
        }
        .alert("New group", isPresented: $addingGroup) {
            TextField("Group name", text: $groupName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { Task { await createGroup() } }.disabled(groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .fullScreenCover(item: $groupToRename) { original in
            ChatGroupRenameEditor(original: original) { name in
                try await renameGroup(original, to: name)
            }
        }
        .fullScreenCover(item: $groupManagement) { intent in
            ChatGroupManagementEditor(api: api, intent: intent, apply: applyGroupManagement)
        }
        .sheet(item: $editor) { mode in
            ConversationEditor(mode: mode) { patch in
                switch mode {
                case .create:
                    guard let title = patch.title else { throw TaskManagerAPI.Failure.invalidResponse }
                    let created = try await api.newConversation(.init(runner: "sdk", title: title,
                        titleLocked: patch.titleLocked == true, model: nil, envProfile: nil, groupId: nil, workspaceDir: nil))
                    open(created)
                    if patch.titleLocked == true && created.titleLocked != true {
                        error = "Session created, but the server did not confirm Keep this title."
                    }
                case .rename(let session):
                    let updated = try await api.updateConversationTitle(session.id, patch: patch)
                    // Reject pre-mutation in-flight roster updates so the
                    // editor always reopens with the confirmed server pin.
                    rosterPollID = UUID()
                    listRevision = UUID()
                    if let index = sessions.firstIndex(where: { $0.id == updated.id }) {
                        sessions[index] = updated
                    }
                    error = nil
                }
            }
        }
        .task {
            loadRememberedCompletions()
            await reload()
        }
        .modifier(BridgeCacheModeMonitor(api: api, cached: $bridgeCached))
        .onReceive(NotificationCenter.default.publisher(for: .bridgeReadCacheUpdated)) { event in
            guard api.matchesBridgeCacheUpdate(event, resources: ["sessions", "groups"]) else { return }
            Task { await reload(invalidatePreviews: false) }
        }
        .onChange(of: unreadCompletions) { _, _ in saveRememberedCompletions() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                let revision = rosterPollID
                // Full roster includes transcript-backed asks; keep most polls lightweight.
                let routeMode = await api.presentationRouteMode()
                let scan = routeMode != "bridged" && routeMode != "cached" &&
                    (lastAwaitingScan.map { Date.now.timeIntervalSince($0) >= 48 } ?? true)
                if let refreshed = try? await api.conversations(includeAwaitingHistory: scan),
                   !Task.isCancelled, rosterPollID == revision {
                    if scan { applyAwaitingScan(refreshed) }
                    applyRoster(refreshed)
                }
            }
        }
    }

    // The native split view treats column widths as preferences. Book posture
    // needs an exact boundary, independently of the directory's visibility.
    @available(iOS 27.1, *)
    private var bookNavigation: some View {
        GeometryReader { proxy in
            // The outer edge can reserve room for the Duo system rail. The
            // hinge bisects the physical window, not this asymmetric safe area.
            let insets = proxy.safeAreaInsets
            let half = max(0, ((proxy.size.width + insets.trailing - insets.leading - 1) / 2).rounded(.down))
            HStack(spacing: 0) {
                NavigationStack {
                    Group {
                        if bookShowsGroups { groupDirectory } else { sessionList }
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(bookShowsGroups ? "Conversations" : "Groups",
                                   systemImage: "sidebar.left") { bookShowsGroups.toggle() }
                                .accessibilityIdentifier("chat-book-groups-toggle")
                        }
                        .axisBehavior(.horizontalOnly)
                    }
                }
                .frame(width: half)
                Rectangle().fill(.separator).frame(width: 1)
                NavigationStack { conversationDetail(selected) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var compactRoutes: [CompactRoute] {
        if let selected { return [.sessions(scope), .conversation(selected)] }
        return chosenScope == nil ? [] : [.sessions(scope)]
    }

    private func applyCompactRoutes(_ path: [CompactRoute]) {
        if case .sessions(let next) = path.first, next != scope {
            selectScope(next, resetSearch: true)
        }
        chosenScope = path.isEmpty ? nil : scope
        if case .conversation(let id) = path.last {
            selected = id
        } else {
            selected = nil
        }
    }

    private func chooseCompactScope(_ next: ConversationScope) {
        guard chosenScope == nil, selected == nil else { return }
        selectScope(next, resetSearch: true)
        chosenScope = next
        // Prevent a second tap on the departing Groups row from reaching a
        // conversation before the Sessions animation completes.
        compactSessionPushNotBefore = ProcessInfo.processInfo.systemUptime + 0.35
    }

    private func chooseCompactSession(_ id: String) {
        guard chosenScope != nil, selected == nil,
              ProcessInfo.processInfo.systemUptime >= compactSessionPushNotBefore else { return }
        selected = id
    }

    // Native navigation can publish its reset path while an adaptive layout
    // mounts. Keep that path local, and only propagate a pop once the current
    // destination has appeared. Real Back and swipe gestures still use the
    // native stack, including a direct pop to Groups from its back menu.
    private struct CompactNavigationHost<Root: View, Sessions: View, Detail: View>: View {
        let routes: [CompactRoute]
        let onNavigate: ([CompactRoute]) -> Void
        let root: () -> Root
        let sessions: () -> Sessions
        let detail: (String) -> Detail
        @State private var path: [CompactRoute]
        @State private var displayedRoute: CompactRoute?

        init(routes: [CompactRoute], onNavigate: @escaping ([CompactRoute]) -> Void,
             @ViewBuilder root: @escaping () -> Root,
             @ViewBuilder sessions: @escaping () -> Sessions,
             @ViewBuilder detail: @escaping (String) -> Detail) {
            self.routes = routes
            self.onNavigate = onNavigate
            self.root = root
            self.sessions = sessions
            self.detail = detail
            _path = State(initialValue: routes)
        }

        var body: some View {
            NavigationStack(path: Binding(get: { path }, set: acceptNativePath)) {
                root()
                    .navigationDestination(for: CompactRoute.self) { route in
                        Group {
                            switch route {
                            case .sessions:
                                sessions()
                            case .conversation(let id):
                                detail(id)
                            }
                        }
                        .onAppear {
                            if path.last == route { displayedRoute = route }
                        }
                    }
            }
            .onChange(of: routes) { _, next in
                guard next != path else { return }
                displayedRoute = nil
                path = next
            }
        }

        private func acceptNativePath(_ proposed: [CompactRoute]) {
            guard proposed != path else { return }
            // Pushes are explicit actions on the parent route, independent of
            // row identity. SwiftUI can remove/recreate a List row when its
            // polling status changes; that must not own the presented route.
            guard routes == path, proposed.count < path.count,
                  displayedRoute == path.last, path.starts(with: proposed) else { return }
            path = proposed
            onNavigate(proposed)
        }
    }

    private var directorySelection: Binding<ConversationScope?> {
        Binding(get: { chosenScope }, set: { next in
            // A dismantled split view sheds List selections; this is not
            // equivalent to navigating back in the new compact stack.
            if let next { chooseDirectoryScope(next) }
        })
    }

    private var splitSessionSelection: Binding<String?> {
        Binding(get: { selected }, set: { next in
            if let next { selected = next }
        })
    }

    private func chooseDirectoryScope(_ next: ConversationScope) {
        chosenScope = next
        selectScope(next, resetSearch: true)
        // Keep the session list and chat side by side on the Duo inner
        // display; the system sidebar button still reopens the directory.
        if usesDuoBookLayout {
            bookShowsGroups = false
            visibility = .doubleColumn
        } else if collapsesGroupsAfterPicking {
            visibility = .doubleColumn
        }
    }

    private var groupCounts: [String: Int] {
        sessions.reduce(into: [:]) { counts, session in
            if let group = session.groupId { counts[group, default: 0] += 1 }
        }
    }

    private var groupDirectory: some View {
        let term = groupSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleGroups = groups.filter { term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) }
        let counts = groupCounts
        return List(selection: isCompactNavigation || usesDuoBookLayout ? nil : directorySelection) {
            if let error { Text(error).foregroundStyle(.red) }
            if term.isEmpty {
                Section("Quick Access") {
                    directoryRow("All", icon: "square.grid.2x2", value: .all)
                    directoryRow("Active", icon: "waveform", value: .active)
                    directoryRow("Today", icon: "calendar", value: .today)
                    directoryRow("Loop", icon: "repeat", value: .loop)
                }
            }
            Section("Session groups") {
                if term.isEmpty {
                    directoryRow("Ungrouped", icon: "tray", value: .unclassified,
                                 count: sessions.filter { $0.groupId == nil }.count)
                        .contextMenu { moveGroupConversationsAction(nil) }
                }
                ForEach(visibleGroups) { group in
                    directoryRow(group.name, icon: "folder", value: .group(group.id), count: counts[group.id, default: 0])
                        .contextMenu {
                            renameGroupAction(group)
                            moveGroupConversationsAction(group)
                            Divider()
                            deleteGroupAction(group)
                        }
                }
                if !term.isEmpty && visibleGroups.isEmpty {
                    Text("No matching groups").foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Groups")
        .navigationBarTitleDisplayMode(navigationWidth == .regular ? .inline : .automatic)
        .accessibilityIdentifier("chat-group-directory")
        .overlay { if loading && sessions.isEmpty { ProgressView() } }
        .modifier(ConversationDirectorySearch(query: $groupSearch, compact: isCompactNavigation,
                                              prompt: "Find a group", id: "chat-group-bottom-search",
                                              showsCompactSearch: true))
        .toolbar {
            if navigationWidth != .regular {
                Button("New group", systemImage: "folder.badge.plus", action: presentNewGroup)
            }
            Menu {
                if navigationWidth == .regular {
                    Button("New group", systemImage: "folder.badge.plus", action: presentNewGroup)
                }
                Button("Servers", systemImage: "server.rack", action: settings)
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await reload() } }
            } label: { Label("Group options", systemImage: "ellipsis.circle") }
        }
        .modifier(CatalystGroupHeaderTitle())
        .refreshable { await reload() }
        .navigationSplitViewColumnWidth(min: 205, ideal: 228, max: 290)
    }

    private func presentNewGroup() {
        groupName = ""
        addingGroup = true
    }

    private func directoryRow(_ title: String, icon: String, value: ConversationScope, count: Int? = nil) -> some View {
        Group {
            if isCompactNavigation {
                Button { chooseCompactScope(value) } label: {
                    HStack {
                        directoryRowLabel(title, icon: icon, count: count)
                        compactDisclosure
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if collapsesGroupsAfterPicking {
                // A selected NavigationLink may not emit another selection
                // change. This also closes the drawer when re-picking a group.
                Button { chooseDirectoryScope(value) } label: {
                    directoryRowLabel(title, icon: icon, count: count)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosenScope == value ? .isSelected : [])
            } else {
                NavigationLink(value: value) {
                    directoryRowLabel(title, icon: icon, count: count)
                }
            }
        }
        .accessibilityIdentifier(value.accessibilityID)
        .accessibilityValue(count.map { "\($0) conversations" } ?? "")
    }

    private var compactDisclosure: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private func directoryRowLabel(_ title: String, icon: String, count: Int?) -> some View {
        HStack(spacing: 8) {
            if WorkspaceDesktopHost.isCatalyst {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: icon)
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(WorkspaceSidebarSymbolStyle())
                }
                .font(.subheadline)
                .lineLimit(1).truncationMode(.tail)
            } else {
                Label(title, systemImage: icon)
                    .font(.subheadline)
                    .lineLimit(1).truncationMode(.tail)
            }
            if let count {
                Spacer(minLength: 3)
                Text(count.formatted())
                    .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    // With Groups collapsed, Catalyst combines the traffic lights, sidebar
    // toggle, directory title and both list actions into the first native
    // toolbar segment. Give that segment enough room instead of letting its
    // actions leak across the split divider. The covered Artifact uses the
    // same effective split width regardless of the saved Groups state.
    private var usesLeadingDesktopSessionColumn: Bool {
        WorkspaceDesktopHost.isCatalyst && effectiveSplitVisibility.wrappedValue == .doubleColumn
    }

    private var sessionList: some View {
        List(selection: isCompactNavigation || usesDuoBookLayout ? nil : splitSessionSelection) {
            if bridgeCached { BridgeCachedListNotice() }
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(ConversationListStatus.allCases) { status in
                let rows = matches.filter {
                    $0.listStatus(unreadCompletion: unreadCompletions[$0.id] != nil,
                                  confirmedAwaiting: isAwaitingOnRoster($0.id)) == status
                }
                if !rows.isEmpty {
                    WorkspaceDirectorySection {
                        ForEach(rows) { session in sessionRow(session) }
                    } header: {
                        HStack(spacing: 6) {
                            Circle().fill(status.tint).frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(status.title)
                            Text(rows.count.formatted()).monospacedDigit()
                                .foregroundStyle(.secondary).accessibilityLabel("\(rows.count) conversations")
                        }
                        .accessibilityIdentifier("chat-status-section-" + status.id)
                    }
                }
            }
            if canSearchMessages {
                messageSearchSection
            }
            if matches.isEmpty && !canSearchMessages && !loading && error == nil {
                ContentUnavailableView(
                    search.isEmpty ? "No conversations" : "No search results",
                    systemImage: search.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass"
                )
            }
        }
        .overlay { if loading && sessions.isEmpty { ProgressView() } }
        .accessibilityIdentifier("chat-session-list")
        .navigationTitle(scope.title(groups))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(ConversationDirectorySearch(query: $search, compact: isCompactNavigation,
                                              prompt: "Search chats and messages", id: "chat-session-bottom-search",
                                              showsCompactSearch: false))
        .toolbar {
            Button("New chat", systemImage: "square.and.pencil") { newSessionRoute = NewSessionRoute(group: scope.groupId) }
            Menu {
                if let id = scope.groupId, let group = groups.first(where: { $0.id == id }) {
                    renameGroupAction(group)
                    moveGroupConversationsAction(group)
                    deleteGroupAction(group)
                    Divider()
                } else if scope == .unclassified {
                    moveGroupConversationsAction(nil)
                    Divider()
                }
                Toggle("Starred only", isOn: $starredOnly)
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await reload() } }
            } label: { Label("Chat list options", systemImage: "ellipsis.circle") }
                .accessibilityIdentifier("chat-list-options")
        }
        .refreshable { await reload() }
        .task(id: MessageSearchRequest(term: searchTerm, retry: messageSearchRetry, server: api.baseURL)) {
            await runMessageSearch(searchTerm)
        }
        .navigationSplitViewColumnWidth(
            min: usesLeadingDesktopSessionColumn ? 400 : 270,
            ideal: usesLeadingDesktopSessionColumn ? 420 : 310,
            max: usesLeadingDesktopSessionColumn ? 500 : 380
        )
    }

    private var messageSearchSection: some View {
        WorkspaceDirectorySection("Messages") {
            if let state = messageSearch, state.term == searchTerm, state.server == api.baseURL {
                switch state.result {
                case .success(let hits):
                    messageSearchRows(hits)
                case .failure:
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Couldn’t search messages").foregroundStyle(.secondary)
                        Button("Try again") { messageSearch = nil; messageSearchRetry = UUID() }
                    }
                }
            } else {
                ProgressView("Searching messages…").controlSize(.small)
            }
        }
    }

    private func messageSearchRows(_ hits: [TaskManagerAPI.MessageSearchHit]) -> some View {
        let eligible = sessions.filter {
            $0.locked != true && scope.includes($0) && (!starredOnly || $0.starred == true)
        }
        let allowed = Dictionary(eligible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let visible = hits.filter { allowed[$0.sessionID] != nil }
        return Group {
            if visible.isEmpty {
                Text("No matching messages in this list").foregroundStyle(.secondary)
            }
            ForEach(visible) { hit in
                if let session = allowed[hit.sessionID] {
                    messageSearchRow(hit, title: session.displayTitle)
                }
            }
        }
    }

    private func messageSearchRow(_ hit: TaskManagerAPI.MessageSearchHit, title: String) -> some View {
        let snippet = hit.snippet?.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") ?? ""
        return Button {
            openSearchHit(hit)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(snippet.isEmpty ? "Message" : snippet)
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                if let role = hit.role?.lowercased(), role == "user" || role == "assistant" {
                    Text(role == "user" ? "You" : "Assistant")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat-search-hit-" + hit.id.eventID)
    }

    @MainActor private func runMessageSearch(_ term: String) async {
        guard term.unicodeScalars.count >= 2 else { messageSearch = nil; return }
        guard messageSearch?.term != term || messageSearch?.server != api.baseURL else { return }
        messageSearch = nil
        do {
            try await Task.sleep(for: .milliseconds(300))
            let hits = try await api.searchMessages(term)
            try Task.checkCancellation()
            guard searchTerm == term else { return }
            messageSearch = MessageSearch(term: term, server: api.baseURL, result: .success(hits))
        } catch {
            guard !Task.isCancelled, searchTerm == term else { return }
            messageSearch = MessageSearch(term: term, server: api.baseURL, result: .failure(error))
        }
    }

    private func openSearchHit(_ hit: TaskManagerAPI.MessageSearchHit) {
        guard sessions.contains(where: {
            $0.id == hit.sessionID && $0.locked != true && scope.includes($0)
        }) else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        searchDestination = hit.id
        selected = hit.sessionID
        preferredColumn = .detail
    }

    @ViewBuilder private func conversationDetail(_ id: String?) -> some View {
        if let conversation = sessions.first(where: { $0.id == id }) {
            if conversation.locked == true {
                ContentUnavailableView("Conversation locked", systemImage: "lock",
                                       description: Text("Unlock this session on the server to view its messages."))
            } else {
                let sid = conversation.id
                @Bindable var storedDraft = draftStore.entry(server: api.baseURL, session: sid)
                TranscriptView(
                    api: api, conversation: conversation, desktopDirectoryTitle: scope.title(groups), duoHingeClosed: duoHingeClosed,
                    duoInnerLayout: duoFullyOpen || usesDuoBookLayout || horizontalDivision != nil,
                    duoPartiallyOpen: duoPartiallyOpen,
                    allowsTimelinePreview: conversationWindowIsLandscape && (WorkspaceDesktopHost.isMac || UIDevice.current.userInterfaceIdiom == .pad || duoFullyOpen),
                    searchEvent: Binding(
                        get: { searchDestination?.sessionID == sid ? searchDestination?.eventID : nil },
                        set: { if $0 == nil, searchDestination?.sessionID == sid { searchDestination = nil } }
                    ),
                    readingAnchor: Binding(get: { readingAnchors[sid] }, set: { readingAnchors[sid] = $0 }),
                    draft: $storedDraft.text,
                    draftSelection: $storedDraft.selection,
                    draftFiles: $storedDraft.attachments,
                    composerMode: Binding(get: { composerModes[sid] ?? .agent }, set: { composerModes[sid] = $0 }),
                    openFork: { branch in open(branch, select: selected == sid) },
                    openSessionMaintenance: { delete in
                        guard let current = sessions.first(where: { $0.id == sid }), current.locked == false else { return }
                        maintenanceCandidate = delete ? .delete(current) : .stop(current)
                    },
                    refreshSessionMenu: { remount in
                        Task {
                            await reload()
                            if remount && selected == sid { conversationMounts[sid] = UUID() }
                        }
                    },
                    mentionSessions: sessions,
                    openMentionFork: { branch, carried in
                        // New branch owns its own draft. Never copy source
                        // upload references to a different workspace.
                        let target = draftStore.entry(server: api.baseURL, session: branch.id)
                        target.text = carried
                        target.selection = NSRange(location: carried.utf16.count, length: 0)
                        let stillSelected = selected == sid
                        if stillSelected { newSessionStart = branch.id }
                        open(branch, select: stillSelected)
                    },
                    reloadConversation: {
                        guard selected == sid else { return }
                        readingAnchors[sid] = nil
                        if searchDestination?.sessionID == sid { searchDestination = nil }
                        reloadProbeSession = sid
                        conversationMounts[sid] = UUID()
                    },
                    consumeReloadProbe: {
                        guard reloadProbeSession == sid else { return false }
                        reloadProbeSession = nil
                        return true
                    },
                    consumeNewSessionStart: {
                        guard newSessionStart == sid else { return false }
                        newSessionStart = nil
                        return true
                    },
                    onDetailSurface: { grouped in
                        if grouped, selected == sid { groupedSurfaceSession = sid }
                        else if groupedSurfaceSession == sid { groupedSurfaceSession = nil }
                    },
                    onReplyState: { noteReplyState($0, in: sid) },
                    onAwaitingState: { pending in
                        if pending { confirmedAwaitingSessions.insert(sid) }
                        else {
                            confirmedAwaitingSessions.remove(sid)
                            awaitingFromHistory.remove(sid)
                        }
                    },
                    onAtEnd: { atEnd in
                        if atEnd, selected == sid, scenePhase == .active {
                            transcriptAtEnd = sid
                            if unreadCompletions.removeValue(forKey: sid) != nil { saveRememberedCompletions() }
                        } else if transcriptAtEnd == sid {
                            transcriptAtEnd = nil
                        }
                    }
                )
                .id(sid + "/" + (conversationMounts[sid]?.uuidString ?? "initial"))
            }
        } else if id != nil {
            ContentUnavailableView {
                Label("Conversation unavailable", systemImage: "bubble.left.and.exclamationmark.bubble.right")
            } description: {
                Text("This conversation is not in the latest list. Stay here and retry when the server is reachable.")
            } actions: {
                Button("Retry") { Task { await reload() } }
                    .accessibilityIdentifier("chat-missing-session-retry")
            }
        } else {
            ContentUnavailableView("Select a conversation", systemImage: "bubble.left.and.bubble.right")
        }
    }

    private func selectScope(_ next: ConversationScope, resetSearch: Bool) {
        guard scope != next else { return }
        if let selected { lastSelection[scope] = selected }
        if resetSearch { search = "" }
        scope = next
        // Compact and tabletop navigation open the list, never an old chat.
        if isCompactNavigation {
            selected = nil
        } else if let last = lastSelection[next],
                  sessions.contains(where: { $0.id == last && next.includes($0) }) {
            selected = last
        } else if let selected, !sessions.contains(where: { $0.id == selected && next.includes($0) }) {
            self.selected = nil
        }
    }

    @ViewBuilder private func sessionLink<Label: View>(
        _ id: String, @ViewBuilder label: () -> Label
    ) -> some View {
        if isCompactNavigation {
            Button { chooseCompactSession(id) } label: {
                HStack {
                    label()
                    compactDisclosure
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else if usesDuoBookLayout {
            Button { selected = id } label: {
                label().contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected == id ? .isSelected : [])
            .listRowBackground(selected == id ? Color.accentColor.opacity(0.14) : Color.clear)
        } else {
            NavigationLink(value: id, label: label)
        }
    }

    private func sessionRow(_ session: Conversation) -> some View {
        let version = RowPreviewKey(revision: listRevision, updatedAt: session.updatedAt)
        let preview = session.locked == true ? nil : previews[session.id]?.text
        return sessionLink(session.id) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: session.locked == true ? "lock" : "bubble.left")
                    .font(.subheadline)
                    .foregroundStyle(selected == session.id ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    if let preview {
                        Text(verbatim: preview)
                            .font(.footnote)
                            .foregroundStyle(selected == session.id ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            .lineLimit(2)
                            .accessibilityIdentifier("chat-session-preview-\(session.id)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if session.starred == true {
                    Image(systemName: "star.fill").font(.caption).accessibilityLabel("Starred")
                }
            }
            .padding(.vertical, 3)
        }
        .accessibilityIdentifier("chat-session-\(session.id)")
        .task(id: version) { await loadPreview(for: session, version: version) }
        .contextMenu {
            Button(session.starred == true ? "Remove star" : "Star conversation",
                   systemImage: session.starred == true ? "star.slash" : "star") {
                Task { await toggleStar(session) }
            }
            .accessibilityIdentifier("chat-session-action-star")
            .disabled(updatingStars.contains(session.id))
            if !groups.isEmpty || session.groupId != nil {
                Menu("Move to group", systemImage: "folder") {
                    if session.groupId != nil {
                        Button("Ungrouped") { Task { await move(session, to: nil) } }
                    }
                    ForEach(groups.filter { $0.id != session.groupId }) { group in
                        Button(group.name) { Task { await move(session, to: group.id) } }
                    }
                }
                .accessibilityIdentifier("chat-session-action-move")
                .disabled(changingGroup)
            }
            if session.locked != true {
                Divider()
                Button("Preview", systemImage: "eye") { rowPanel = .preview(session) }
                    .accessibilityIdentifier("chat-session-action-preview")
                Button("Fork", systemImage: "arrow.triangle.branch") { forkCandidate = session }
                    .accessibilityIdentifier("chat-session-action-fork")
                    .disabled(forkingSession)
                Button("Workspace files", systemImage: "folder") { rowPanel = .files(session) }
                    .accessibilityIdentifier("chat-session-action-files")
                Button("Session Note", systemImage: "note.text") { rowPanel = .notebook(session) }
                    .accessibilityIdentifier("chat-session-action-note")
                Button("Rename", systemImage: "pencil") { editor = .rename(session) }
                    .accessibilityIdentifier("chat-session-action-rename")
                Divider()
                if session.running == true {
                    Button("Stop session", systemImage: "power", role: .destructive) {
                        maintenanceCandidate = .stop(session)
                    }
                    .accessibilityIdentifier("chat-session-action-stop")
                    .disabled(maintainingSessions.contains(session.id))
                }
                Button("Delete session", systemImage: "trash", role: .destructive) {
                    maintenanceCandidate = .delete(session)
                }
                .accessibilityIdentifier("chat-session-action-delete")
                .disabled(maintainingSessions.contains(session.id))
            }
        }
    }

    @MainActor private func forkFromList(_ session: Conversation) async {
        guard !forkingSession, sessions.contains(where: { $0.id == session.id && $0.locked != true }) else { return }
        forkingSession = true
        defer { forkingSession = false }
        do {
            let branch = try await api.forkMention(session.id)
            rosterPollID = UUID()
            open(branch)
        } catch { self.error = error.localizedDescription }
    }

    @MainActor private func performMaintenance(_ action: SessionMaintenance) async {
        let sid = action.session.id
        guard let current = sessions.first(where: { $0.id == sid }), current.locked == false,
              current.title == action.session.title, current.runner == action.session.runner,
              maintainingSessions.insert(sid).inserted else { return }
        defer { maintainingSessions.remove(sid) }
        do {
            switch action {
            case .stop:
                guard current.running == true else { return }
                try await api.verifiedSessionMaintenance(action.session, delete: false)
            case .delete:
                try await api.verifiedSessionMaintenance(action.session, delete: true)
                rosterPollID = UUID()
                listRevision = UUID()
                applyRoster(sessions.filter { $0.id != sid })
                previews[sid] = nil
                lastSelection = lastSelection.filter { $0.value != sid }
                if selected == sid {
                    selected = nil
                    preferredColumn = .content
                }
            }
            await reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private struct SessionHistoryPreview: View {
        let api: TaskManagerAPI
        let session: Conversation
        @State private var entries: [ChatEvent]?
        @State private var error: String?

        var body: some View {
            Group {
                if let error {
                    ContentUnavailableView {
                        Label("Couldn’t load preview", systemImage: "bubble.left")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") { Task { await load() } }
                    }
                } else if let entries, entries.isEmpty {
                    ContentUnavailableView("No recent messages to preview", systemImage: "bubble.left")
                } else if let entries {
                    List {
                        Section("Recent messages · Read only") {
                            ForEach(entries) { event in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(verbatim: String(displayText(event).prefix(2400)))
                                        .font(.subheadline)
                                        .textSelection(.enabled)
                                    ChatMessageMetadata(model: event.displayModel, timestamp: event.messageDate,
                                                        outgoing: event.role == "user")
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                            }
                        }
                    }
                    .refreshable { await load() }
                } else {
                    ProgressView("Loading preview…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(session.displayTitle)
            .accessibilityIdentifier("chat-session-history-preview")
            .task { await load() }
        }

        private func displayText(_ event: ChatEvent) -> String {
            let text = event.role == "assistant" ? event.text : ChatArtifactReference.plainDisplay(event.text)
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        @MainActor private func load() async {
            error = nil
            do {
                let page = try await api.history(session.id)
                try Task.checkCancellation()
                var seen = Set<String>()
                entries = Array(page.messages.filter {
                    $0.hasText && !displayText($0).isEmpty && seen.insert($0.id).inserted
                }.suffix(12))
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    // List rows are lazy. Reuse previews until the session list changes, and
    // cap concurrent tail requests instead of fetching all session histories.
    @MainActor private func loadPreview(for session: Conversation, version: RowPreviewKey) async {
        guard session.locked != true, previews[session.id]?.version != version else { return }
        // A Bridge has high per-request latency. Do not create a CloudKit
        // job for each visible list row; explicit history preview still works.
        if api.hasResourceRouter, await api.presentationRouteMode() != "connected" { return }
        do {
            try await Task.sleep(for: .milliseconds(120))
            while loadingPreviews.count >= 4 || loadingPreviews.contains(session.id) {
                try await Task.sleep(for: .milliseconds(90))
            }
            try Task.checkCancellation()
            guard previews[session.id]?.version != version, listRevision == version.revision else { return }
            if api.hasResourceRouter, await api.presentationRouteMode() != "connected" { return }
            loadingPreviews.insert(session.id)
            defer { loadingPreviews.remove(session.id) }
            let preview = try await api.conversationPreview(session.id)
            try Task.checkCancellation()
            guard listRevision == version.revision else { return }
            previews[session.id] = RowPreview(version: version, text: preview)
        } catch {
            // A preview failing must not replace the list or block opening a chat.
        }
    }

    private func renameGroupAction(_ group: ConversationGroup) -> some View {
        Button("Rename group…", systemImage: "pencil") {
            groupToRename = group
        }
        .accessibilityIdentifier("chat-group-rename")
        .disabled(renamingGroup)
    }

    private func moveGroupConversationsAction(_ group: ConversationGroup?) -> some View {
        Button("Move conversations…", systemImage: "folder") {
            groupManagement = .init(source: group, deleting: false)
        }
        .accessibilityIdentifier("chat-group-move-batch")
        .disabled(renamingGroup || changingGroup || groupManagement != nil)
    }

    private func deleteGroupAction(_ group: ConversationGroup) -> some View {
        Button("Delete group…", systemImage: "trash", role: .destructive) {
            groupManagement = .init(source: group, deleting: true)
        }
        .accessibilityIdentifier("chat-group-delete")
        .disabled(renamingGroup || changingGroup || groupManagement != nil)
    }

    @MainActor private func applyGroupManagement(_ result: ConversationGroupManagementResult) {
        // The editor returns a verified fresh direct roster even if only
        // part of an attempted change can be reconciled. Invalidate in-flight
        // polling before using it, and never discard drafts or chat position.
        rosterPollID = UUID()
        listRevision = UUID()
        groups = result.roster.groups
        applyRoster(result.roster.sessions)
        lastSelection = lastSelection.filter { entry in
            entry.key.groupId.map { id in groups.contains { $0.id == id } } ?? true
        }
        if let id = scope.groupId, !groups.contains(where: { $0.id == id }) {
            // A removed group no longer has a valid compact destination.
            // Return directly to Groups rather than replacing that stack
            // destination with All just before the user can navigate back.
            scope = .all
            if isCompactNavigation && selected == nil {
                chosenScope = nil
            } else if chosenScope != nil {
                chosenScope = .all
            }
        } else if let selected, let current = sessions.first(where: { $0.id == selected }), !scope.includes(current) {
            // A wide split can be reading a session that just moved. Keep
            // the existing detail and follow its new group rather than pop.
            scope = current.groupId.map(ConversationScope.group) ?? .unclassified
            if chosenScope != nil { chosenScope = scope }
        }
        error = nil
    }

    static fileprivate func normalizedGroupName(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static fileprivate func validGroupName(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.count <= 80
            && !["unclassified", "未分类"].contains(name.lowercased())
            && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    @MainActor private func renameGroup(_ original: ConversationGroup, to name: String) async throws {
        guard !renamingGroup, Self.validGroupName(name), original.name != name else {
            throw ConversationGroupRenameFailure.invalid
        }
        renamingGroup = true
        defer { renamingGroup = false }
        do {
            let refreshed = try await api.renameConversationGroup(original, to: name)
            listRevision = UUID() // Do not let an older directory refresh replace this receipt.
            groups = refreshed
        } catch ConversationGroupRenameFailure.stale {
            await reload()
            throw ConversationGroupRenameFailure.stale
        } catch ConversationGroupRenameFailure.unverified {
            await reload()
            throw ConversationGroupRenameFailure.unverified
        } catch ConversationGroupRenameFailure.duplicate {
            throw ConversationGroupRenameFailure.duplicate
        } catch {
            throw ConversationGroupRenameFailure.unavailable
        }
    }

    @MainActor private func createGroup() async {
        let name = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            let group = try await api.createGroup(name)
            groups.append(group)
            let next = ConversationScope.group(group.id)
            selectScope(next, resetSearch: true)
            chosenScope = next
            preferredColumn = .content
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    @MainActor private func move(_ session: Conversation, to group: String?) async {
        guard !changingGroup else { return }
        changingGroup = true
        defer { changingGroup = false }
        do {
            try await api.moveConversation(session.id, from: session.groupId, to: group)
            rosterPollID = UUID()
            listRevision = UUID()
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[index].groupId = group
                if selected == session.id, !scope.includes(sessions[index]) {
                    selected = nil
                    preferredColumn = .content
                }
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func open(_ session: Conversation, select: Bool = true) {
        // An already in-flight roster predates the newly-created entry.
        rosterPollID = UUID()
        listRevision = UUID()
        sessions.removeAll { $0.id == session.id }
        sessions.insert(session, at: 0)
        guard select else { return }
        search = ""
        starredOnly = false
        if !scope.includes(session) { scope = session.groupId.map(ConversationScope.group) ?? .all }
        chosenScope = scope
        selected = session.id
        preferredColumn = .detail
        error = nil
        loading = false
    }

    @MainActor private func toggleStar(_ session: Conversation) async {
        guard updatingStars.insert(session.id).inserted else { return }
        defer { updatingStars.remove(session.id) }
        do {
            let starred = try await api.setStarred(session.starred != true, for: session.id)
            rosterPollID = UUID()
            listRevision = UUID()
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[index].starred = starred
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func isAwaitingOnRoster(_ id: String) -> Bool {
        confirmedAwaitingSessions.contains(id) || awaitingFromHistory.contains(id)
    }

    private func applyAwaitingScan(_ roster: [Conversation]) {
        awaitingFromHistory = Set(roster.filter {
            $0.running != false && $0.locked != true && $0.awaitingUserQuestion == true
        }.map(\.id))
        lastAwaitingScan = .now
    }

    @MainActor private func noteReplyState(_ busy: Bool, in sid: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sid }), sessions[index].replying != busy else { return }
        var updated = sessions
        updated[index].replying = busy
        // A poll already in flight may describe a state older than the SSE frame.
        rosterPollID = UUID()
        applyRoster(updated)
    }

    @MainActor private func applyRoster(_ next: [Conversation]) {
        let previous = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Date()
        let liveIDs = Set(next.filter { $0.running != false && $0.locked != true }.map(\.id))
        let confirmed = confirmedAwaitingSessions.intersection(liveIDs)
        let historyAwaiting = awaitingFromHistory.intersection(liveIDs)
        if confirmedAwaitingSessions != confirmed { confirmedAwaitingSessions = confirmed }
        if awaitingFromHistory != historyAwaiting { awaitingFromHistory = historyAwaiting }
        let existing = Set(next.map(\.id))
        var completions = unreadCompletions.filter { existing.contains($0.key) && now.timeIntervalSince($0.value) < Self.completionLifetime }
        for current in next {
            if current.replying == true || current.running != true {
                completions.removeValue(forKey: current.id)
            } else if let old = previous[current.id],
                      (old.replying == true || old.hasBackgroundWork),
                      !current.hasBackgroundWork, current.awaitingUserQuestion != true,
                      !isAwaitingOnRoster(current.id),
                      transcriptAtEnd != current.id {
                completions[current.id] = now
            }
        }
        if sessions != next { sessions = next }
        if let atEnd = transcriptAtEnd { completions.removeValue(forKey: atEnd) }
        if unreadCompletions != completions { unreadCompletions = completions }
    }

    @MainActor private func reload(invalidatePreviews: Bool = true) async {
        let revision = UUID()
        rosterPollID = revision
        if invalidatePreviews { listRevision = UUID() }
        let previewRevision = listRevision
        do {
            async let groupRequest = try? api.groups()
            let result = try await api.conversations()
            try Task.checkCancellation()
            guard rosterPollID == revision, listRevision == previewRevision else { return }
            applyRoster(result)
            loading = false
            let visibleIDs = Set(result.filter { $0.locked != true }.map(\.id))
            if previews.keys.contains(where: { !visibleIDs.contains($0) }) {
                previews = previews.filter { visibleIDs.contains($0.key) }
            }
            let updatedGroups = await groupRequest
            try Task.checkCancellation()
            guard rosterPollID == revision, listRevision == previewRevision else { return }
            if let updatedGroups {
                if groups != updatedGroups { groups = updatedGroups }
                // Group metadata can briefly be absent on a partial/cache
                // refresh. Never dismiss an open conversation as a side effect.
                if selected == nil, let id = scope.groupId, !groups.contains(where: { $0.id == id }) {
                    selectScope(.all, resetSearch: false)
                    if chosenScope != nil { chosenScope = .all }
                }
            }
            error = nil
        } catch {
            if !Task.isCancelled && rosterPollID == revision && listRevision == previewRevision { self.error = error.localizedDescription }
        }
        loading = false
    }
}

private struct ChatGroupRenameEditor: View {
    let original: ConversationGroup
    let save: @MainActor (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @FocusState private var focused: Bool
    @State private var draft: String
    @State private var saving = false
    @State private var problem: ConversationGroupRenameFailure?

    init(original: ConversationGroup, save: @escaping @MainActor (String) async throws -> Void) {
        self.original = original
        self.save = save
        _draft = State(initialValue: original.name)
    }

    private var cleanName: String { ConversationsView.normalizedGroupName(draft) }
    private var canSave: Bool {
        !saving && (problem == nil || problem == .duplicate || problem == .unavailable)
            && cleanName != original.name && ConversationsView.validGroupName(cleanName)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Group name", text: $draft)
                        .focused($focused)
                        .submitLabel(.done)
                        .disabled(saving)
                        .accessibilityIdentifier("chat-group-rename-name")
                        .onSubmit { Task { await submit() } }
                } footer: {
                    Text("Group names are shared across devices. Use up to 80 characters.")
                }
                if saving {
                    Section { ProgressView("Saving…") }
                } else if let problem {
                    Section {
                        Label(problem.localizedDescription, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .workspacePaneCanvas(palette.grouped)
            .navigationTitle("Rename group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await submit() } }
                        .disabled(!canSave)
                        .accessibilityIdentifier("chat-group-rename-save")
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    @MainActor private func submit() async {
        guard canSave else { return }
        let name = cleanName
        saving = true
        focused = false
        problem = nil
        defer { saving = false }
        do {
            try await save(name)
            dismiss()
        } catch {
            problem = error as? ConversationGroupRenameFailure ?? .unavailable
        }
    }
}

private enum ConversationGroupRenameFailure: LocalizedError, Equatable {
    case invalid, stale, duplicate, unavailable, unverified

    var errorDescription: String? {
        switch self {
        case .invalid: "Enter a valid, different group name."
        case .stale: "This group changed on the server. Reopen Rename to review its current name."
        case .duplicate: "A group with this name already exists."
        case .unavailable: "Couldn’t check this group. Try again after reconnecting."
        case .unverified: "The save could not be verified. Check the current name before trying again."
        }
    }
}

private extension TaskManagerAPI {
    func renameConversationGroup(_ original: ConversationGroup, to name: String) async throws -> [ConversationGroup] {
        guard let current = try await groups().first(where: { $0.id == original.id }),
              current.name == original.name else { throw ConversationGroupRenameFailure.stale }
        do {
            let updated: ConversationGroup = try await request(
                ["api", "claudes", "groups", original.id], method: "PATCH",
                body: JSONEncoder().encode(["name": name])
            )
            guard updated.id == original.id, updated.name == name else {
                throw ConversationGroupRenameFailure.unverified
            }
            let refreshed = try await groups()
            guard refreshed.contains(where: { $0.id == original.id && $0.name == name }) else {
                throw ConversationGroupRenameFailure.unverified
            }
            return refreshed
        } catch TaskManagerAPI.Failure.http(409) {
            throw ConversationGroupRenameFailure.duplicate
        } catch TaskManagerAPI.Failure.http(404) {
            throw ConversationGroupRenameFailure.stale
        } catch {
            // The PATCH may already have succeeded. Do not re-send it automatically.
            throw ConversationGroupRenameFailure.unverified
        }
    }
}

private extension ConversationListStatus {
    var tint: Color {
        switch self {
        case .awaiting: .orange
        case .attending: .blue
        case .working: .purple
        case .watching: .teal
        case .finished: .orange
        case .idle: .green
        case .ended: .secondary
        }
    }
}

private struct ConversationDirectorySearch: ViewModifier {
    @Binding var query: String
    let compact: Bool
    let prompt: String
    let id: String
    let showsCompactSearch: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if compact {
            if showsCompactSearch {
                content.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                                   prompt: Text(verbatim: prompt))
            } else {
                content.searchable(text: $query, prompt: Text(verbatim: prompt))
            }
        } else {
            content.workspaceBottomSearch(query: $query, prompt: prompt, id: id)
        }
    }
}

/// A docked software keyboard changes the available height, not the footer's
/// vertical alignment. Give the composer first claim on its measured height
/// and always place its send row against the current safe-area bottom.
private struct BottomAnchoredChatLayout: Layout {
    let spacing: CGFloat
    var overlaysFooter = false
    var expandedFooterTopClearance: CGFloat? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let measured = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        return CGSize(width: proposal.width ?? measured.map(\.width).max() ?? 0,
                      height: proposal.height ?? max(0, measured.map(\.height).reduce(0, +) + spacing))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let footer = subviews[1]
        // The expanded editor consumes the keyboard-adjusted pane, leaving
        // a small edge gutter. The normal footer still uses its intrinsic size.
        let expandedHeight = expandedFooterTopClearance.map { max(0, bounds.height - $0) }
        let footerHeight = min(bounds.height, expandedHeight ?? footer.sizeThatFits(.init(width: bounds.width, height: nil)).height)
        let contentHeight = overlaysFooter ? bounds.height : min(bounds.height, max(0, bounds.height - footerHeight - spacing))
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: .init(width: bounds.width, height: contentHeight))
        footer.place(at: CGPoint(x: bounds.midX, y: bounds.maxY), anchor: .bottom,
                     proposal: .init(width: bounds.width, height: footerHeight))
    }
}

struct ChatScrollEdgeEffect: ViewModifier {
    let showsBottomGlass: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .scrollEdgeEffectHidden(true, for: .top)
                .scrollEdgeEffectHidden(showsBottomGlass, for: .bottom)
        } else {
            content
        }
    }
}

private struct SessionTitleGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(uiColor: .systemBackground), in: Capsule())
        } else if #available(iOS 26.0, *) {
            if WorkspaceDesktopHost.isMac {
                // Match the composer’s regular glass, rather than adding a
                // second opaque system-color wash to the native toolbar.
                content.glassEffect(.regular.interactive(), in: Capsule())
                    .overlay { Capsule().strokeBorder(Color.secondary.opacity(0.10)).allowsHitTesting(false) }
            } else {
                content.glassEffect(.regular.tint(Color(uiColor: .systemBackground).opacity(0.18)).interactive(), in: Capsule())
            }
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}

private struct FixedChatTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            content.toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else {
            content
        }
    }
}

private enum ConversationScope: Hashable {
    case all, active, today, loop, unclassified, group(String)

    var groupId: String? { if case .group(let id) = self { return id }; return nil }
    var isGroup: Bool { groupId != nil || self == .unclassified }
    var accessibilityID: String {
        if let groupId { return "chat-group-" + groupId }
        return "chat-scope-" + String(describing: self)
    }

    func title(_ groups: [ConversationGroup]) -> String {
        switch self {
        case .all: "All Chats"
        case .active: "Active Chats"
        case .today: "Today"
        case .loop: "Loop"
        case .unclassified: "Unclassified"
        case .group(let id): groups.first(where: { $0.id == id })?.name ?? "Group"
        }
    }

    func includes(_ session: Conversation) -> Bool {
        switch self {
        case .all: return true
        case .active: return session.running == true || session.replying == true
        case .today:
            guard let stamp = session.updatedAt ?? session.createdAt else { return false }
            return Calendar.current.isDateInToday(Date(timeIntervalSince1970: stamp))
        case .loop: return session.scheduleArmed == true || session.freqEnabled == true
        case .unclassified: return session.groupId == nil
        case .group(let id): return session.groupId == id
        }
    }
}

private enum ConversationPanel: String, Identifiable {
    case pins, activity, watchers, artifacts, queue

    var id: Self { self }
}

/// A narrow window alone doesn't identify the outer display: an ordinary
/// iPhone and an inner-screen split window can have the same size class.
@available(iOS 27.1, *)
struct DuoOuterToolbarObserver<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var edge
    @Environment(\.horizontalSizeClass) private var width
    let hingeClosed: Bool?
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        // Resolve placement in this render rather than inserting a horizontal
        // strip for one frame and relocating it via a State callback.
        let outer = UIDevice.current.userInterfaceIdiom == .phone
            && edge == .trailing && width == .compact && hingeClosed != false
        content(outer)
            .toolbarVerticalCompressionBehavior(outer ? .prefersToolbarItems : .automatic)
    }
}

// Form-level actions are distinct from row actions and the chat composer.
private struct PagePrimaryAction: ViewModifier {
    let title: String
    let icon: String
    let identifier: String
    let enabled: Bool
    let visible: Bool
    let hingeClosed: Bool?
    let action: () -> Void

    func body(content: Content) -> some View {
        if visible {
            if WorkspaceDesktopHost.isCatalyst {
                // Catalyst can retain a disabled confirmation item in the
                // merged native window toolbar even after the form updates.
                // Keep the action trailing and refresh its identity only when
                // the actual availability changes, without rebuilding the form.
                content.toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        button(iconOnly: false).id(enabled)
                    }
                }
            } else if #available(iOS 27.1, *), UIDevice.current.userInterfaceIdiom == .phone {
                DuoOuterToolbarObserver(hingeClosed: hingeClosed) { outer in
                    content.toolbar {
                        if outer {
                            ToolbarItem(placement: .topBarTrailing) { button(iconOnly: true) }
                                .axisBehavior(.verticalPreferred)
                                .visibilityPriority(.high)
                        } else {
                            ToolbarItem(placement: .topBarTrailing) { button(iconOnly: false) }
                                .axisBehavior(.horizontalOnly)
                        }
                    }
                }
            } else {
                content.toolbar {
                    ToolbarItem(placement: .confirmationAction) { button(iconOnly: false) }
                }
            }
        } else {
            content
        }
    }

    @ViewBuilder private func button(iconOnly: Bool) -> some View {
        let control = Button(action: action) {
            if iconOnly { Image(systemName: icon).accessibilityHidden(true) }
            else { Text(title) }
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
        .disabled(!enabled)
        if #available(iOS 26.0, *) {
            control.buttonStyle(.glassProminent)
        } else {
            control.buttonStyle(.borderedProminent)
        }
    }
}

extension View {
    func pagePrimaryAction(_ title: String, icon: String = "checkmark", identifier: String? = nil,
                           enabled: Bool = true, visible: Bool = true, hingeClosed: Bool? = nil,
                           action: @escaping () -> Void) -> some View {
        modifier(PagePrimaryAction(title: title, icon: icon, identifier: identifier ?? title,
                                   enabled: enabled, visible: visible, hingeClosed: hingeClosed, action: action))
    }
}

private struct SessionDetailToolbarCompression: ViewModifier {
    let preferItems: Bool
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *), preferItems {
            content.toolbarVerticalCompressionBehavior(.prefersToolbarItems)
        } else {
            content
        }
    }
}

// These high-frequency native scroll updates must not invalidate the
// entire TranscriptView (and its offscreen message/context-menu bodies).
// The modifier observes the binding; reading/restore actions use the same
// owner and still see the latest position.
#if targetEnvironment(macCatalyst)
@Observable private final class TranscriptScrollPositionOwner {
    var position = ScrollPosition(idType: String.self)
}

/// Fetch lifecycle is not transcript content. Observe it only in the
/// cancellable request task and the visible loading glyph.
@Observable private final class CatalystOlderLoadOwner {
    var request: UUID?
    var fetching = false
}

private struct CatalystOlderLoadTask: ViewModifier {
    let owner: CatalystOlderLoadOwner
    let load: @MainActor (UUID) async -> Void

    func body(content: Content) -> some View {
        content.task(id: owner.request) {
            guard let request = owner.request else { return }
            await load(request)
        }
    }
}

private struct CatalystOlderLoadIndicator: View {
    let owner: CatalystOlderLoadOwner
    let showsLookup: Bool
    let reduceMotion: Bool

    var body: some View {
        if owner.fetching && !showsLookup {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color(uiColor: .label))
                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: !reduceMotion)
                .frame(width: 18, height: 18)
                .padding(9)
                .modifier(WorkspaceNoticeSurface(radius: 22, raised: true))
                .padding(.top, 4)
                .accessibilityLabel("Loading older messages")
                .accessibilityIdentifier("chat-older-progress")
                .allowsHitTesting(false)
        }
    }
}

private struct TranscriptScrollPositionBinding: ViewModifier {
    @Bindable var owner: TranscriptScrollPositionOwner
    func body(content: Content) -> some View {
        content.scrollPosition($owner.position, anchor: .top)
    }
}
#endif

private struct TranscriptView: View {
    @Environment(\.colorScheme) private var titleColorScheme
    @Environment(\.dynamicTypeSize) private var titleDynamicType
    @Environment(\.accessibilityReduceTransparency) private var titleReduceTransparency
    @Environment(\.workspaceUsesSideTabs) private var workspaceUsesSideTabs
    @Environment(\.chatContextTabVisible) private var chatTabVisible
    @Environment(\.openWorkspaceArtifact) private var openWorkspaceArtifact
    let api: TaskManagerAPI
    let conversation: Conversation
    let desktopDirectoryTitle: String
    let duoHingeClosed: Bool?
    let duoInnerLayout: Bool
    let duoPartiallyOpen: Bool
    @State private var tabletopDivision: CGRect?
    let allowsTimelinePreview: Bool
    @State private var timelinePreviewFits = false
    @State private var latestTimeline: SessionTimelineEntry?
    @Binding var searchEvent: String?
    @Binding var readingAnchor: String?
    @Binding var draft: String
    @Binding var draftSelection: NSRange
    @Binding var draftFiles: [DraftChatAttachment]
    @Binding var composerMode: ComposerMode
    let openFork: (Conversation) -> Void
    let openSessionMaintenance: (Bool) -> Void
    let refreshSessionMenu: (Bool) -> Void
    let mentionSessions: [Conversation]
    let openMentionFork: (Conversation, String) -> Void
    let reloadConversation: () -> Void
    let consumeReloadProbe: () -> Bool
    let consumeNewSessionStart: () -> Bool
    let onDetailSurface: (Bool) -> Void
    let onReplyState: (Bool) -> Void
    let onAwaitingState: (Bool) -> Void
    let onAtEnd: (Bool) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let transcriptEnd = "chat-transcript-end"
    #if targetEnvironment(macCatalyst)
    @State private var scrollPositionOwner = TranscriptScrollPositionOwner()
    private var transcriptPosition: ScrollPosition {
        get { scrollPositionOwner.position }
        nonmutating set { scrollPositionOwner.position = newValue }
    }
    #else
    @State private var transcriptPosition = ScrollPosition(idType: String.self)
    #endif
    @State private var composerFocused = false
    @State private var composerExpanded = false
    @State private var panel: ConversationPanel?
    @State private var inlineArtifactReference: ChatArtifactReference.Item?
    @State private var desktopArtifactOpen = false
    @State private var pendingDesktopArtifact: ComposerArtifact?
    @State private var artifactListReturnAnchor: String?
    @State private var pendingInlineArtifactReference: ChatArtifactReference.Item?
    @State private var navigation = TranscriptNavigation()
    @State private var disclosureLayoutRequest: UUID?
    @State private var disclosureTailVisible = false
    @State private var renderedTailNear = false
    @State private var manualTailSettle: UUID?
    @State private var pendingReveal: TranscriptNavigation.Target?
    @State private var deferredPanel: ConversationPanel?
    @State private var pins = SessionPins()
    @State private var focusedMessage: String?
    @State private var confirmFork = false
    @State private var sessionMenuPage: SessionMenuPage?
    @State private var pendingSessionMenuPage: SessionMenuPage?
    @State private var forkPoint: ChatEvent?
    @State private var messageFork: MessageForkRoute?
    @State private var pendingWorkerRoute: MessageForkRoute?
    @State private var selectionMessage: SelectableChatMessage?
    @State private var menuNotice: String?
    @State private var savingMessageNote = false
    @State private var messageForkCapability: Bool?

    @State private var forking = false
    @State private var history = ConversationHistory()
    #if targetEnvironment(macCatalyst)
    @State private var livePreview = LiveTranscriptPreview()
    #else
    @State private var livePreview = StreamPreview()
    #endif
    @State private var livePreviewID = "chat-live-" + UUID().uuidString
    @State private var settledPreviewIDs: [String: String] = [:]
    @State private var canonicalIDsByPreview: [String: String] = [:]
    #if targetEnvironment(macCatalyst)
    @State private var olderLoadOwner = CatalystOlderLoadOwner()
    private var fetchingOlder: Bool {
        get { olderLoadOwner.fetching }
        nonmutating set { if olderLoadOwner.fetching != newValue { olderLoadOwner.fetching = newValue } }
    }
    private var olderRequest: UUID? {
        get { olderLoadOwner.request }
        nonmutating set { if olderLoadOwner.request != newValue { olderLoadOwner.request = newValue } }
    }
    #else
    @State private var fetchingOlder = false
    @State private var olderRequest: UUID?
    #endif
    @State private var historyTrackingPull = false
    @State private var historyPullArmed = false
    @State private var tailRequest = 0
    @State private var viewportRevision = 0
    @State private var lastAnchoredViewport: TailViewport?
    @State private var finishedPreview: UUID?
    @State private var receiptRefreshRevision = 0
    @State private var historyIdle = true
    @State private var historyAtTop = false
    #if targetEnvironment(macCatalyst)
    // A fetched page is not visual state until the reader is back at the
    // top and the page is committed. Do not redraw the transcript simply
    // because network bytes arrived while the reader is elsewhere.
    private var bufferedOlder: (cursor: String, page: ChatPage)? {
        get { sceneViewport.bufferedOlder }
        nonmutating set { sceneViewport.bufferedOlder = newValue }
    }
    #else
    @State private var bufferedOlder: (cursor: String, page: ChatPage)?
    #endif
    @State private var suppressHistoryIndicator = false
    @State private var useLazyTranscript = false
    @State private var sending = false
    @State private var canChooseMode = false
    @State private var supportsContextUsage = false
    @State private var fetchedWatchers: ComposerWatchers?
    private var watchers: ComposerWatchers? { conversation.rosterWatchers ?? fetchedWatchers }
    @State private var artifacts: [ComposerArtifact] = []
    @State private var queue: ComposerQueue?
    @State private var queueRevision = 0
    @State private var queueMutating = false
    @State private var queueError: String?
    @State private var confirmClearQueue = false
    @State private var activeSubagents: Int?
    @State private var nativeTaskFallback = 0
    @State private var backgroundTaskFallback = 0
    private var workerCount: Int {
        (activeSubagents ?? conversation.runningSubagents ?? 0)
            + (paused ? 0 : (conversation.runningTasks ?? nativeTaskFallback))
            + (conversation.runningBgTasks ?? backgroundTaskFallback)
    }
    @State private var confirmedSend: ConfirmedChatSend?
    @State private var runnerRetry: ChatRetryPresentation?
    @State private var uncertainOutgoing: Set<String> = []
    @State private var retryConfirmation: PendingRetry?

    private struct PendingRetry {
        let id: String
        let text: String
    }

    private var turnBusy: Bool { runnerRetry != nil || (streamBusy ?? conversation.replying ?? false) }

    @Environment(\.isWideWorkspace) private var wideWorkspace
    @Environment(\.workspacePanePalette) private var palette
    @State private var restoredDraft: ComposerReplacement?
    @State private var streamBusy: Bool?
    @State private var chatPermissions: [ChatPermissionRequest] = []
    @State private var chatPermissionStreamOwner: UUID?
    @State private var runnerQuestionStreamOwner: UUID?
    @State private var runnerQuestions: [RunnerQuestion] = []
    @State private var bridgedPermissions: [ChatPermissionRequest] = []
    @State private var bridgedRunnerQuestions: [RunnerQuestion] = []
    @State private var bridgeInteractionError: String?
    @State private var bridgeInteractionRefresh = UUID()
    @State private var bridgeInteractionVerifiedAt: Date?

    private var bridgeCardsConfirmed: Bool {
        bridgePolling && bridgeRunningConfirmed && scenePhase == .active &&
            bridgeInteractionVerifiedAt.map { Date().timeIntervalSince($0) < 45 } == true
    }
    private var visiblePermissions: [ChatPermissionRequest] {
        bridgePolling ? bridgedPermissions : chatPermissions
    }
    private var visibleRunnerQuestions: [RunnerQuestion] {
        bridgePolling ? bridgedRunnerQuestions : runnerQuestions
    }

    @State private var sendingRunnerQuestions: Set<String> = []
    @State private var answeredRunnerQuestions: Set<String> = []
    @State private var unconfirmedRunnerQuestions: Set<String> = []
    @State private var submittedChatPermissions: Set<String> = []
    @State private var sendingChatPermissions: Set<String> = []

    @State private var streamReplyPhase: String?
    @State private var compactPending = false
    @State private var reconnecting = false
    @State private var actionError: String?
    @State private var composerActionError: String?
    @State private var floatingFooterHeight: CGFloat = 0
    @State private var generation = 0
    @State private var liveConfirmed = false
    // The authenticated session-state endpoint, not the SSE header, proves
    // that the runner can accept a message. Live permission controls still
    // require the actual SSE channel and its current request owner.
    @State private var normalRunningConfirmed = false
    @State private var bridgeRunningConfirmed = false
    @State private var bridgePolling = false
    @State private var resuming = false
    @State private var serverStopped = false
    @State private var showsSessionDetails = false
    @State private var focusedSessionInfo: SessionInfoDestination?
    @State private var showsNotebook = false
    @State private var showsWorkspaceFiles = false
    @State private var deferredWorkspaceFiles = false
    @State private var detailPage: SessionPage = .chat
    @State private var selectedDetailFile: WorkspaceFileRoute?
    @State private var selectedMemoryNote: SessionMemoryRoute?
    @State private var pendingTimelineDate: Date?

    private var paused: Bool { !(liveConfirmed || normalRunningConfirmed || bridgeRunningConfirmed) && (conversation.running != true || serverStopped) }

    private var hasLiveAwaitingInput: Bool {
        guard !serverStopped, conversation.locked != true else { return false }
        let permission = (bridgeCardsConfirmed || (liveConfirmed && chatPermissionStreamOwner != nil)) && visiblePermissions.contains {
            !submittedChatPermissions.contains($0.id) && history.toolResults[$0.id] == nil
        }
        let question = (bridgeCardsConfirmed || (liveConfirmed && runnerQuestionStreamOwner != nil)) && visibleRunnerQuestions.contains {
            !answeredRunnerQuestions.contains($0.id) && !unconfirmedRunnerQuestions.contains($0.id)
        }
        return permission || question
    }

    private var chatPhase: String {
        if resuming { return "Resuming…" }
        if paused { return "Session paused" }
        if hasLiveAwaitingInput || conversation.awaitingUserQuestion == true { return "Awaiting input" }
        if let runnerRetry { return runnerRetry.status.shortTitle }
        if streamBusy ?? conversation.replying ?? false {
            switch streamReplyPhase ?? conversation.replyingPhase {
            case "thinking": return "Thinking"
            case "tool": return "Tooling"
            case "responding": return "Responding"
            case "working": return "Working"
            default: return "Replying"
            }
        }
        if conversation.hasBackgroundWork { return "Working" }
        if conversation.hasWatchers { return "Watching" }
        return "Running"
    }
    @State private var showsSessionTitle = true
    @State private var isPastJumpThreshold = false
    // Per-gesture bookkeeping is deliberately not observable. Only real
    // visibility changes should invalidate the chat body during a fling.
    @State private var titleMotion = TranscriptTitleMotion()
    @State private var visibleCompletionRow: String?
    @State private var restoringSceneReadingPosition = false
    @State private var transcriptRowVisible = false
    @State private var viewportRecoveryFailed = false
    @State private var attemptedViewportRecovery = false
    #if targetEnvironment(macCatalyst)
    private var lastVisibleCanonicalRow: String? {
        get { sceneViewport.lastVisibleCanonicalRow }
        nonmutating set { sceneViewport.lastVisibleCanonicalRow = newValue }
    }
    #else
    @State private var lastVisibleCanonicalRow: String?
    #endif
    @State private var sceneViewport = SceneTranscriptViewport()
    @State private var transcriptViewportID = UUID()
    @State private var transcriptReloadRequest: UUID?
    @State private var initialProgressVisible = false
    @State private var initialTranscriptPresented = false
    @State private var retryConfiguredRoute = false
    @State private var explicitResumeRequested = false
    @State private var initialHistoryError: String?
    @State private var initialLifecycleSettled = false

    // Only the history and core lifecycle/queue/capability requests compete
    // for startup capacity. All optional decorations start after the first
    // canonical page and lifecycle attempt, independently of one another.
    private var canLoadAuxiliary: Bool {
        history.loaded && initialLifecycleSettled && scenePhase == .active && chatTabVisible
    }

    private var supportsComposer: Bool {
        ["sdk", "codex"].contains(conversation.runner ?? "") && conversation.locked != true
    }

    private func composerBottomGutter(usesDuoOuterToolbar: Bool) -> CGFloat {
        // Keep spacing outside the glass composer, including when a native tab bar
        // is visible. Never subtract from the safe area: Duo posture changes and
        // the system keyboard can both change that inset independently.
        if WorkspaceDesktopHost.isMac || UIDevice.current.userInterfaceIdiom == .pad {
            return 12
        }
        // Duo uses floating side controls, not a bottom tab bar. Its system
        // inset is sufficient, so use a smaller visual clearance.
        if duoInnerLayout || usesDuoOuterToolbar { return 6 }
        return composerFocused ? 8 : 10
    }

    private var viewportMayBeBlank: Bool {
        history.loaded && !history.turns.isEmpty && livePreview.isEmpty
            && !transcriptRowVisible && navigation.target == nil && !navigation.dragging && !historyTrackingPull
    }

    /// Only viewport changes, never scroll offset or streaming row height.
    /// Coarsen to whole points so fractional keyboard/layout updates coalesce.
    private struct Viewport: Equatable {
        var size: CGSize
        var top: CGFloat
        var bottom: CGFloat

        init(_ geometry: ScrollGeometry) {
            size = CGSize(width: geometry.containerSize.width.rounded(),
                          height: geometry.containerSize.height.rounded())
            top = geometry.contentInsets.top.rounded()
            bottom = geometry.contentInsets.bottom.rounded()
        }
    }

    private struct TitleScrollSample: Equatable {
        let viewport: Viewport
        let offset: CGFloat
        let distanceFromBottom: CGFloat

        init(_ geometry: ScrollGeometry) {
            viewport = Viewport(geometry)
            let minimum = -geometry.contentInsets.top
            let maximum = max(minimum, geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height)
            offset = min(maximum, max(minimum, geometry.contentOffset.y)).rounded()
            distanceFromBottom = (maximum - geometry.contentOffset.y).rounded()
        }
    }

    private struct ReadingOffset: Equatable {
        let width: CGFloat
        let y: CGFloat
        let distanceFromBottom: CGFloat

        init(_ geometry: ScrollGeometry) {
            width = geometry.containerSize.width.rounded()
            let extent = max(0, geometry.contentSize.height + geometry.contentInsets.top
                             + geometry.contentInsets.bottom - geometry.containerSize.height)
            y = min(extent, max(0, geometry.contentOffset.y + geometry.contentInsets.top)).rounded()
            distanceFromBottom = max(0, extent - y)
        }
    }

    // Non-observable: recording the scroll offset must not redraw the chat
    // or the workspace on every frame of a drag.
    private final class SceneTranscriptViewport {
        var current: ReadingOffset?
        var lastActive: ReadingOffset?
        // Only used to recover reading position. Publishing it for every
        // visible-row change rebuilt the entire transcript during scrolling.
        var lastVisibleCanonicalRow: String?
        var suspended: ReadingOffset?
        var bufferedOlder: (cursor: String, page: ChatPage)?
    }

    private struct TailViewport: Equatable {
        let request: Int
        let revision: Int
        let keyboardFocused: Bool
    }

    private struct TailLayoutPass: Equatable {
        let viewport: TailViewport
        let canAnchor: Bool
    }

    private var tailLayoutPass: TailLayoutPass {
        TailLayoutPass(viewport: TailViewport(request: tailRequest, revision: viewportRevision,
                                              keyboardFocused: composerFocused),
                       canAnchor: !composerExpanded && scenePhase == .active && historyIdle && navigation.tracksBottom && !historyTrackingPull
                           && !settlingInitialTail && (!history.turns.isEmpty || !livePreview.isEmpty))
    }

    private var hasTranscriptContent: Bool {
        !history.turns.isEmpty || !livePreview.isEmpty || !visiblePermissions.isEmpty || !visibleRunnerQuestions.isEmpty
    }

    private var waitingForInitialHistory: Bool {
        !history.loaded && !hasTranscriptContent && initialHistoryError == nil
    }

    // Hold the first latest-message presentation behind the existing
    // skeleton until measured floating controls and terminal anchor agree.
    // Subsequent scrolling, live messages and restored reading positions are
    // not gated by this one-time first-frame operation.
    private var settlingInitialTail: Bool {
        !initialTranscriptPresented && history.loaded && hasTranscriptContent &&
            navigation.target == nil && navigation.tracksBottom
    }

    private struct InitialTailPass: Equatable {
        let settling: Bool
        let loaded: Bool
        let footer: CGFloat
        let folded: Bool
        let mode: Bool
        let revision: Int
    }

    private var initialTailPass: InitialTailPass {
        .init(settling: settlingInitialTail, loaded: history.loaded,
              footer: floatingFooterHeight, folded: tabletopDivision != nil,
              mode: canChooseMode, revision: viewportRevision)
    }

    private func returnToSessionActivity() {
        messageFork = nil
        deferredPanel = .activity
    }

    var body: some View {
        if #available(iOS 27.1, *) {
            DuoOuterToolbarObserver(hingeClosed: duoHingeClosed) { outer in
                transcript(usesDuoOuterToolbar: outer)
            }
        } else {
            transcript(usesDuoOuterToolbar: false)
        }
    }

    private func transcriptSpacing(before turn: ChatEvent) -> CGFloat {
        ChatTranscriptMessage<EmptyView>.spacing(before: turn, preceding: history.precedingTurn(before: turn.id))
    }

    private var orphanedChatPermissions: [ChatPermissionRequest] {
        guard !visiblePermissions.isEmpty else { return [] }
        let rendered = Set(history.turns.flatMap { event in
            event.assistantParts.compactMap { part -> String? in
                if case .tool(let call) = part { return call.id }
                return nil
            }
        })
        return visiblePermissions.filter { !rendered.contains($0.id) && history.toolResults[$0.id] == nil }
    }

    @ViewBuilder private func permissionOrTool(_ call: ChatToolCall) -> some View {
        let result = history.toolResults[call.id]
        let request = visiblePermissions.first { $0.id == call.id && $0.tool == call.name }
        let confirmed = bridgeCardsConfirmed || (chatPermissionStreamOwner != nil && liveConfirmed)
        let pending = request != nil && result == nil && confirmed &&
            scenePhase == .active && !serverStopped &&
            conversation.locked != true && !submittedChatPermissions.contains(call.id)
        let actual = request?.call ?? call
        let checking = !pending && result == nil && conversation.awaitingUserQuestion == true &&
            !submittedChatPermissions.contains(call.id)
        let status = checking ? (bridgeInteractionError ?? "Confirming the session’s pending request…") : nil
        if call.name == "AskUserQuestion",
           let input = actual.input, let json = try? JSONEncoder().encode(input) {
            AskUserQuestionCard(toolUseID: call.id, inputJSON: json, pending: pending, result: result?.text,
                waitingStatus: status, retryPending: checking ? { bridgeInteractionRefresh = UUID(); if !bridgePolling { generation += 1 } } : nil) { content in
                try await submitChatPermission(call, allow: false, content: content)
            }
        } else if call.name == "ExitPlanMode" || request != nil || submittedChatPermissions.contains(call.id) {
            ChatPermissionDecisionCard(call: actual, pending: pending, result: result,
                waitingStatus: status, retryPending: checking ? { bridgeInteractionRefresh = UUID(); if !bridgePolling { generation += 1 } } : nil) { allow, mode, content in
                try await submitChatPermission(call, allow: allow, mode: mode, content: content)
            }
        } else {
            ChatToolRecordView(call: call, result: result, sessionBusy: streamBusy ?? conversation.replying ?? false)
        }
    }

    @MainActor private func submitChatPermission(_ call: ChatToolCall, allow: Bool,
                                               mode: String? = nil, content: String? = nil) async throws {
        let useBridge = bridgeCardsConfirmed
        guard scenePhase == .active, useBridge || (chatPermissionStreamOwner != nil && liveConfirmed),
              !serverStopped, conversation.locked != true, history.toolResults[call.id] == nil,
              visiblePermissions.contains(where: { $0.id == call.id && $0.tool == call.name }),
              !submittedChatPermissions.contains(call.id),
              sendingChatPermissions.insert(call.id).inserted else { throw ChatPermissionIssue.noLongerConfirmed }
        defer { sendingChatPermissions.remove(call.id) }
        do {
            if useBridge, let runner = conversation.runner {
                try await api.answerBridgeInteraction(in: conversation.id, selection: .init(runner: runner,
                    kind: "permission", id: call.id, tool: call.name, behavior: allow ? "allow" : "deny",
                    mode: mode, content: content))
            } else {
                try await api.answerChatPermission(in: conversation.id, toolUseID: call.id,
                                                   allow: allow, mode: mode, content: content)
            }
        } catch {
            if TaskManagerAPI.sendResultIsUncertain(error) {
                // A reply could have been accepted before the connection failed. The
                // server must emit this request again before another deliberate attempt.
                chatPermissions.removeAll { $0.id == call.id }
                bridgedPermissions.removeAll { $0.id == call.id }
                bridgeInteractionRefresh = UUID()
                throw ChatPermissionIssue.noLongerConfirmed
            }
            throw error
        }
        submittedChatPermissions.insert(call.id)
        if useBridge { bridgeInteractionRefresh = UUID() }
        if navigation.tracksBottom { tailRequest += 1 }
        // Keep a pre-transcript card visible until its transcript record arrives.
    }

    @MainActor private func submitRunnerQuestion(_ question: RunnerQuestion, choice: RunnerQuestion.Choice) async throws {
        let useBridge = bridgeCardsConfirmed
        let owner = runnerQuestionStreamOwner
        guard conversation.runner == "pi", useBridge || (owner != nil && liveConfirmed),
              !serverStopped, conversation.locked != true,
              scenePhase == .active, visibleRunnerQuestions.contains(question),
              !answeredRunnerQuestions.contains(question.id), !unconfirmedRunnerQuestions.contains(question.id),
              sendingRunnerQuestions.insert(question.id).inserted else { throw ChatPermissionIssue.noLongerConfirmed }
        defer { sendingRunnerQuestions.remove(question.id) }
        do {
            if useBridge, let answer = question.answer(choice) {
                try await api.answerBridgeInteraction(in: conversation.id, selection: .init(runner: "pi",
                    kind: "runner", id: answer.id, value: answer.value, confirmed: answer.confirmed, cancelled: answer.cancelled))
            } else {
                try await api.answerRunnerQuestion(in: conversation.id, request: question, choice: choice)
            }
        } catch {
            if TaskManagerAPI.sendResultIsUncertain(error) {
                if useBridge || runnerQuestionStreamOwner == owner { unconfirmedRunnerQuestions.insert(question.id) }
                bridgeInteractionRefresh = UUID()
                throw ChatPermissionIssue.noLongerConfirmed
            }
            throw error
        }
        answeredRunnerQuestions.insert(question.id)
        if useBridge {
            bridgedRunnerQuestions.removeAll { $0.id == question.id }
            bridgeInteractionRefresh = UUID()
        } else if runnerQuestionStreamOwner == owner { runnerQuestions.removeAll { $0.id == question.id } }
        if navigation.tracksBottom { tailRequest += 1 }
    }

    // Keep the preview and its confirmed message in the same lazy layout
    // slot. The collection adds only one virtual row, not a copy of history.
    private struct TranscriptRows: RandomAccessCollection {
        struct Row: Identifiable {
            let id: String
            let turn: ChatEvent
            let streaming: Bool
        }

        let turns: [ChatEvent]
        let preview: ChatEvent?
        let settledIDs: [String: String]

        var startIndex: Int { 0 }
        var endIndex: Int { turns.count + (preview == nil ? 0 : 1) }

        subscript(position: Int) -> Row {
            if position == turns.count, let preview {
                return Row(id: preview.id, turn: preview, streaming: true)
            }
            let turn = turns[position]
            return Row(id: settledIDs[turn.id] ?? turn.id, turn: turn, streaming: false)
        }
    }

    private var transcriptRows: TranscriptRows {
        #if targetEnvironment(macCatalyst)
        // The collection only needs the preview row identity/presence. The
        // individual renderer observes its text, keeping the parent and
        // offscreen canonical rows out of every SSE delta update.
        let preview = livePreview.isEmpty ? nil :
            ChatEvent(id: livePreviewID, uuid: nil, timestamp: "", role: "assistant",
                      text: "", model: conversation.model)
        #else
        let preview = livePreview.isEmpty ? nil :
            ChatEvent(id: livePreviewID, uuid: nil, timestamp: "", role: "assistant",
                      text: livePreview.text, model: livePreview.model ?? conversation.model)
        #endif
        return TranscriptRows(turns: history.presentedTurns, preview: preview,
                              settledIDs: settledPreviewIDs)
    }

    // The final saved output, not a streaming placeholder or pending echo,
    // is what the Finished marker represents.
    private var completionRow: String? {
        (history.turns.last { $0.role == "assistant" && !$0.isLocalEcho }
         ?? history.turns.last { !$0.isLocalEcho })?.id
    }

    private func previewOwner(for row: TranscriptRows.Row) -> LiveTranscriptPreview? {
        #if targetEnvironment(macCatalyst)
        return row.streaming ? livePreview : nil
        #else
        return nil
        #endif
    }

    private func transcriptRowID(_ canonicalID: String) -> String {
        settledPreviewIDs[canonicalID] ?? canonicalID
    }

    private func canonicalTranscriptID(_ rowID: String) -> String {
        canonicalIDsByPreview[rowID] ?? rowID
    }

    @discardableResult
    private func adoptPreviewIfMatched(among added: [ChatEvent]) -> Bool {
        // Do not reidentify an older replay, an unmatched replacement, or
        // multiple split turns as the single transient preview row.
        guard !livePreview.isEmpty else { return false }
        let textTurns = added.filter { $0.role == "assistant" && !$0.trimmedText.isEmpty }
        guard textTurns.count == 1, let turn = textTurns.first,
              turn.trimmedText == livePreview.text.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        settledPreviewIDs[turn.id] = livePreviewID
        canonicalIDsByPreview[livePreviewID] = turn.id
        return true
    }

    // A lazy stack estimates the height of hidden rows. Mixed chat rows
    // (short bubbles, tables, tools) can revise that estimate during a fling,
    // changing the native thumb even though the reader moves smoothly.
    // Measure bounded text transcripts exactly; keep large/attachment-heavy
    // history lazy, so opening a chat doesn't start offscreen image work.
    private func canMeasureEntireTranscript(_ turns: [ChatEvent]) -> Bool {
        guard turns.count <= 120 else { return false }
        var remainingBytes = 96_000
        var remainingParts = 240
        for turn in turns {
            guard turn.photos.isEmpty, !turn.text.contains("./uploads/") else { return false }
            remainingBytes -= turn.text.utf8.count
            remainingParts -= turn.assistantParts.count
            guard remainingBytes >= 0, remainingParts >= 0 else { return false }
        }
        return true
    }

    @ViewBuilder
    private func transcriptStack(glassOverlap: CGFloat) -> some View {
        if useLazyTranscript {
            LazyVStack(alignment: .leading, spacing: 0) { transcriptContents(glassOverlap: glassOverlap) }
                .scrollTargetLayout()
        } else {
            VStack(alignment: .leading, spacing: 0) { transcriptContents(glassOverlap: glassOverlap) }
                .scrollTargetLayout()
        }
    }

    @ViewBuilder
    private func transcriptContents(glassOverlap: CGFloat) -> some View {
        let completionRow = self.completionRow
        ForEach(transcriptRows) { row in
            let turn = row.turn
            // Each server turn occupies exactly one layout slot,
            // even when its tool/thinking/text presentation changes.
            ChatTranscriptMessage(
                turn: turn, pinned: pins.ids.contains(turn.id), highlighted: focusedMessage == turn.id,
                streaming: row.streaming, keepMetadataHeight: row.id != turn.id,
                retry: {
                    guard turn.isLocalEcho, let clientID = turn.clientID else { return }
                    Task { await retrySend(clientID: clientID, text: turn.text) }
                },
                editInComposer: {
                    guard turn.isLocalEcho, let clientID = turn.clientID else { return }
                    history.removeLocal(clientID)
                    let recovered = ComposerMode.decode(turn.text)
                    if draft.isEmpty && draftFiles.isEmpty && canChooseMode { composerMode = recovered.mode }
                    let editable = ChatArtifactReference.editableBody(recovered.text, session: conversation.id)
                    restoreDraft(draft.isEmpty ? editable : editable + "\n\n" + draft)
                    composerFocused = true
                },
                artifactSessionID: conversation.id,
                openArtifact: { artifact in
                    openInlineArtifact(artifact)
                },
                openFullMessage: { source in readFullMessage(turn.id, source: source) },
                openWorker: { id in Task { await openWorkerFromTranscript(id) } },
                imageAPI: api, imageSessionID: conversation.id,
                livePreview: previewOwner(for: row),
                tool: permissionOrTool
            )
            .contextMenu {
                if let uuid = turn.uuid, !uuid.isEmpty, !turn.isLocalEcho {
                    messageActions(turn, uuid: uuid)
                }
            }
            .accessibilityIdentifier(row.streaming ? "chat-stream-preview" : "chat-turn-" + turn.id)
            .overlay(alignment: .bottomLeading) {
                if !row.streaming, turn.id == completionRow {
                    Color.clear.frame(width: 1, height: 1)
                        .onGeometryChange(for: Bool.self) { proxy in
                            let end = proxy.frame(in: .scrollView).maxY
                            guard let viewport = proxy.bounds(of: .scrollView) else { return false }
                            return end > 1 && end <= viewport.height - glassOverlap + 2
                        } action: { shown in
                            if shown { visibleCompletionRow = turn.id }
                            else if visibleCompletionRow == turn.id { visibleCompletionRow = nil }
                        }
                        .id(turn.id)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            // Keep the same identity and gap before and after finalization.
            .padding(.top, transcriptSpacing(before: turn))
            .id(row.id)
        }
        ForEach(orphanedChatPermissions) { request in
            permissionOrTool(request.call)
                .padding(.bottom, 8)
        }
        ForEach(visibleRunnerQuestions) { question in
            RunnerQuestionCard(request: question,
                               isPending: (bridgeCardsConfirmed || (runnerQuestionStreamOwner != nil && liveConfirmed))
                                   && !serverStopped && scenePhase == .active
                                   && !unconfirmedRunnerQuestions.contains(question.id)) { choice in
                try await submitRunnerQuestion(question, choice: choice)
            }
            .padding(.bottom, 8)
        }
        Color.clear.frame(height: 17 + glassOverlap)
            .overlay(alignment: .bottom) {
                // SwiftUI can keep the previous disclosure's estimated
                // content size after its collapse. Observe the rendered
                // terminal pixel as well, independently of that estimate.
                Color.clear.frame(width: 1, height: 1)
                    .onGeometryChange(for: TranscriptTerminalVisibility.self) { proxy in
                        guard let viewport = proxy.bounds(of: .scrollView) else { return TranscriptTerminalVisibility() }
                        return TranscriptTerminalVisibility(end: proxy.frame(in: .scrollView).maxY,
                                                            viewportHeight: viewport.height)
                    } action: { visible in
                        disclosureTailVisible = visible.exact
                        renderedTailNear = visible.near
                        if scenePhase == .active, let current = sceneViewport.current {
                            // Unlike a LazyVStack extent, this comes from the
                            // actual final rendered pixel, including composer
                            // clearance. Only a real gesture may change intent.
                            updateReadingIntent(nearBottom: TranscriptTailBoundary.reached(
                                distance: current.distanceFromBottom, terminalNear: visible.near),
                                settling: !historyTrackingPull)
                            if disclosureLayoutRequest == nil { settleTranscriptDisclosure(current) }
                        }
                    }
                    .onDisappear {
                        renderedTailNear = false
                        disclosureTailVisible = false
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .id(Self.transcriptEnd)
    }

    private func updateTranscriptLayout() {
        // Only graduate to lazy layout; never swap stacks during a user's
        // drag, fling, or while reading older messages. Images are the
        // exception on initial load so their offscreen tasks won't start.
        guard !useLazyTranscript, !canMeasureEntireTranscript(history.turns),
              historyIdle, !historyTrackingPull, navigation.tracksBottom else { return }
        useLazyTranscript = true
        tailRequest += 1
    }

    @ViewBuilder
    private func transcriptNotice(showsLookup: Bool, initialFailure: Bool, separateActionError: String?,
                                  routeFailed: Bool, floating: Bool) -> some View {
        if !initialFailure && (showsLookup || menuNotice != nil || separateActionError != nil || routeFailed || bridgePolling) {
            VStack(alignment: .leading, spacing: 6) {
                if showsLookup, let target = navigation.target {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityHidden(true)
                        Text(lookupTitle(target))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("chat-reveal-status")
                        Button("Cancel") {
                            if case .restore = target { readingAnchor = nil }
                            navigation.cancelLookup()
                        }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.borderless)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("chat-reveal-cancel")
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(WorkspaceNoticeSurface())
                } else if let separateActionError {
                    WorkspaceStatusNotice(separateActionError, icon: "exclamationmark.circle")
                } else if routeFailed {
                    WorkspaceStatusNotice(api.usesExplicitBridge ? "Bridge connection lost. Reconnecting…" : "Connection lost. Reconnecting…", icon: "wifi.slash",
                                          identifier: "chat-stream-error", actionTitle: "Retry now",
                                          actionIdentifier: "chat-stream-reconnect", action: retryConversationConnection)
                } else if let menuNotice {
                    WorkspaceStatusNotice(menuNotice, icon: "info.circle", identifier: "chat-message-action-notice")
                } else if bridgePolling {
                    WorkspaceStatusNotice("iCloud Bridge · replies sync periodically", icon: "icloud.and.arrow.up",
                                          identifier: "chat-bridge-sync")
                }
            }
            .padding(.horizontal, floating ? (wideWorkspace ? 22 : 14) : 0)
            .padding(.top, floating ? 8 : 0)
            .frame(maxWidth: floating ? 760 : .infinity)
            .frame(maxWidth: .infinity)
        }
    }

    private func transcript(usesDuoOuterToolbar: Bool) -> some View {
        // The scroll viewport never changes when a status notice arrives.
        // Only the terminal clearance follows the measured floating footer;
        // readers away from the tail keep their current offset. Keep the
        // physical hinge split independent when a device is half-folded.
        let showsLookup = history.loaded && navigation.target != nil && hasTranscriptContent
        let immersive = tabletopDivision == nil
        let expandedEditor = composerExpanded && !paused && supportsComposer
        let glassOverlap = immersive ? floatingFooterHeight : 0
        let canRecoverViewport = viewportRecoveryFailed && viewportMayBeBlank
        let initialFailure = initialHistoryError != nil && !history.loaded && !hasTranscriptContent
        let routeUnavailable = (api.usesExplicitBridge ? BridgeRoutingError.bridgeUnavailable : BridgeRoutingError.unavailable).localizedDescription
        let routeFailed = reconnecting || actionError == routeUnavailable || composerActionError == routeUnavailable
        let separateActionError = [actionError, composerActionError].compactMap { $0 }.first { $0 != routeUnavailable }
        let layout: AnyLayout
        if let tabletopDivision {
            layout = AnyLayout(DuoTabletopChatLayout(division: tabletopDivision))
        } else {
            // The Mac split intentionally extends under its native title
            // bar. Do not put editable controls and their hit targets there.
            let clearance: CGFloat = WorkspaceDesktopHost.isCatalyst ? 56 : 8
            layout = AnyLayout(BottomAnchoredChatLayout(spacing: 0, overlaysFooter: true,
                                                      expandedFooterTopClearance: expandedEditor ? clearance : nil))
        }
        return layout {
            ScrollView {
                transcriptStack(glassOverlap: glassOverlap)
                .environment(\.transcriptDisclosureChange, prepareTranscriptDisclosureChange)
                .opacity(settlingInitialTail || (expandedEditor && immersive) ? 0 : 1)
                .accessibilityHidden(settlingInitialTail)
                .allowsHitTesting(!settlingInitialTail)
                .padding(.horizontal, wideWorkspace ? 22 : 16)
                #if targetEnvironment(macCatalyst)
                .background(CatalystScrollStyleProbe().allowsHitTesting(false).accessibilityHidden(true))
                #endif
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .id(transcriptViewportID)
            .allowsHitTesting(!expandedEditor || !immersive)
            .accessibilityHidden(expandedEditor && immersive)
            .onChange(of: canMeasureEntireTranscript(history.turns)) { _, _ in updateTranscriptLayout() }
            .onChange(of: navigation.tracksBottom) { _, _ in updateTranscriptLayout() }
            .accessibilityIdentifier("chat-history")
#if DEBUG
            .modifier(TranscriptExtentTestProbe())

#endif
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded {
                if composerFocused { composerFocused = false }
            })
            .modifier(ChatScrollEdgeEffect(showsBottomGlass: immersive))
            .scrollBounceBehavior(history.before == nil ? .basedOnSize : .always)
            .scrollIndicators(suppressHistoryIndicator ? .never : .automatic, axes: .vertical)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                abs(geometry.contentOffset.y + geometry.contentInsets.top) <= 2
            } action: { _, atTop in
                historyAtTop = atTop
                applyBufferedHistoryIfAtTop()
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                Self.isHistoryPull(geometry)
            } action: { _, overThreshold in
                if overThreshold, historyTrackingPull, history.before != nil, !fetchingOlder {
                    historyPullArmed = true
                }
            }
            .onScrollPhaseChange { previous, phase, context in
                guard scenePhase == .active else { return }
                if phase == .tracking || phase == .interacting {
                    // A new finger gesture always takes precedence over a
                    // pending foreground correction. A tap on the disclosure
                    // itself also emits .tracking, so only a real drag may
                    // cancel the separate disclosure settle.
                    if phase == .interacting { disclosureLayoutRequest = nil }
                    sceneViewport.suspended = nil
                    restoringSceneReadingPosition = false
                }
                // SwiftUI can batch the geometry and finger-lift callbacks on
                // iPad. Read the last authoritative geometry while leaving the
                // gesture too, before resetting the pull latch.
                if (previous == .tracking || previous == .interacting),
                   Self.isHistoryPull(context.geometry), history.before != nil, !fetchingOlder {
                    historyPullArmed = true
                }
                historyIdle = phase == .idle
                switch phase {
                case .tracking:
                    if manualTailSettle != nil {
                        manualTailSettle = nil
                        updateReadingIntent(nearBottom: Self.isNearBottom(context.geometry) || renderedTailNear,
                                            ended: true, settling: true, correctTail: false)
                    }
                    titleMotion.beginGesture(at: TitleScrollSample(context.geometry).offset)
                case .interacting:
                    if previous != .tracking {
                        titleMotion.beginGesture(at: TitleScrollSample(context.geometry).offset)
                    }
                    manualTailSettle = nil
                    navigation.beginDrag()
                    updateSessionTitle(at: TitleScrollSample(context.geometry), isDirect: true)
                    updateReadingIntent(nearBottom: Self.isNearBottom(context.geometry) || renderedTailNear)
                case .decelerating:
                    if navigation.dragging { updateSessionTitle(at: TitleScrollSample(context.geometry), isDirect: false) }
                    updateReadingIntent(nearBottom: Self.isNearBottom(context.geometry) || renderedTailNear,
                                        settling: true)
                case .idle:
                    if navigation.dragging {
                        updateSessionTitle(at: TitleScrollSample(context.geometry), isDirect: false)
                        updateReadingIntent(nearBottom: Self.isNearBottom(context.geometry) || renderedTailNear,
                                            settling: true)
                        // The terminal pixel and idle callback may arrive in
                        // either order after a bounce. Wait a short bounded
                        // interval before publishing the final reading anchor.
                        manualTailSettle = UUID()
                    }
                    if disclosureLayoutRequest == nil { settleTranscriptDisclosure(ReadingOffset(context.geometry)) }
                default: break
                }
                switch phase {
                case .tracking, .interacting:
                    historyTrackingPull = true
                case .idle:
                    let shouldLoad = historyPullArmed
                    historyTrackingPull = false
                    historyPullArmed = false
                    applyBufferedHistoryIfAtTop()
                    if shouldLoad { olderRequest = UUID() }
                default:
                    historyTrackingPull = false
                }
            }
            .onScrollGeometryChange(for: TitleScrollSample?.self) { geometry in
                // Mac keeps its title in the toolbar permanently. Skip
                // per-frame title geometry for that platform; the reading
                // anchor and jump-to-latest observers remain independent.
                WorkspaceDesktopHost.isMac ? nil : TitleScrollSample(geometry)
            } action: { previous, current in
                guard navigation.dragging, let previous, let current else { return }
                // A LazyVStack revises its height estimate during real finger
                // scrolling; only a viewport resize resets the direction.
                guard previous.viewport == current.viewport else {
                    titleMotion.rebase(at: current.offset)
                    return
                }
                updateSessionTitle(at: current, isDirect: historyTrackingPull)
            }
            .onScrollGeometryChange(for: TranscriptJumpZone.self) { geometry in
                TranscriptJumpZone(distance: Self.distanceFromBottom(geometry))
            } action: { _, zone in
                if let visible = zone.visibility, visible != isPastJumpThreshold { isPastJumpThreshold = visible }
                if zone == .near { setSessionTitleVisibility(true) }
            }
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.001) { ids in
                let visible = ids.contains { $0 != Self.transcriptEnd }
                if transcriptRowVisible != visible { transcriptRowVisible = visible }
                if scenePhase == .active, sceneViewport.suspended == nil,
                   !navigation.tracksBottom, let row = ids.lazy.map(canonicalTranscriptID).first(where: history.isCanonicalTurn),
                   lastVisibleCanonicalRow != row {
                    lastVisibleCanonicalRow = row
                }
            }
            .overlay {
                if canRecoverViewport {
                    VStack(spacing: 6) {
                        Text("Can’t see the messages?")
                            .font(.footnote)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                        Button("Show latest") { resetTranscriptViewport() }
                            .font(.footnote.weight(.semibold))
                            .buttonStyle(.borderless)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("chat-recover-viewport")
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .modifier(WorkspaceNoticeSurface(raised: true))
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("chat-viewport-recovery-notice")
                } else if (waitingForInitialHistory && initialProgressVisible) || settlingInitialTail {
                    ChatHistorySkeleton(wide: wideWorkspace, bottomClearance: glassOverlap)
                } else if history.loaded && !hasTranscriptContent, let target = navigation.target {
                    VStack(spacing: 10) {
                        ProgressView(lookupTitle(target))
                            .font(.footnote)
                            .accessibilityIdentifier("chat-locate-progress")
                        Button("Show latest") { jumpToLatest() }
                            .font(.footnote.weight(.semibold))
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("chat-locate-show-latest")
                    }
                    .padding(12)
                    .modifier(WorkspaceNoticeSurface(raised: true))
                    .padding(.horizontal, 16)
                } else if history.loaded && !hasTranscriptContent && navigation.target == nil {
                    if history.before != nil {
                        Button { olderRequest = UUID() } label: {
                            VStack(spacing: 7) {
                                Image(systemName: "bubble.left.and.bubble.right")
                                    .font(.title2).accessibilityHidden(true)
                                Text("Show earlier messages").font(.subheadline.weight(.medium))
                            }
                            .padding(12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .accessibilityIdentifier("chat-show-earlier")
                        .disabled(fetchingOlder)
                    } else {
                        VStack(spacing: 7) {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.title2).accessibilityHidden(true)
                            Text((streamBusy ?? conversation.replying ?? false)
                                 ? "Waiting for a reply…" : "No messages yet")
                                .font(.subheadline.weight(.medium))
                        }
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("chat-empty-transcript")
                        .allowsHitTesting(false)
                    }
                } else if let initialHistoryError, !history.loaded, !hasTranscriptContent {
                    ContentUnavailableView {
                        Label("Couldn’t load conversation", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                    } description: {
                        Text(initialHistoryError)
                    } actions: {
                        Button("Retry", action: retryConversationConnection)
                            .accessibilityIdentifier("chat-retry-history")
                    }
                    .padding(.bottom, glassOverlap)
                }
            }
            #if targetEnvironment(macCatalyst)
            .modifier(CatalystOlderLoadTask(owner: olderLoadOwner) { request in
                await older()
                if olderRequest == request { olderRequest = nil }
            })
            #else
            .task(id: olderRequest) {
                guard let request = olderRequest else { return }
                await older()
                if olderRequest == request { olderRequest = nil }
            }
            #endif
            .task(id: waitingForInitialHistory) {
                initialProgressVisible = false
                guard waitingForInitialHistory else { return }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                initialProgressVisible = waitingForInitialHistory
            }
            .overlay(alignment: .top) {
                // Expanded mode renders the same notice on the editing
                // foreground, rather than under the editor or twice.
                if !expandedEditor || !immersive {
                    transcriptNotice(showsLookup: showsLookup, initialFailure: initialFailure,
                                     separateActionError: separateActionError, routeFailed: routeFailed, floating: true)
                }
            }
            #if targetEnvironment(macCatalyst)
            .overlay(alignment: .top) {
                CatalystOlderLoadIndicator(owner: olderLoadOwner, showsLookup: showsLookup, reduceMotion: reduceMotion)
            }
            #else
            .overlay(alignment: .top) {
                if fetchingOlder && !showsLookup {
                    Group {
                        if WorkspaceDesktopHost.isMac {
                            // Catalyst's small indeterminate ProgressView can
                            // render only the glass surface. An explicit system
                            // glyph keeps the loading state visible in both
                            // appearances, with optional native symbol motion.
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Color(uiColor: .label))
                                .symbolEffect(.rotate, options: .repeat(.continuous), isActive: !reduceMotion)
                                .frame(width: 18, height: 18)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                        .padding(9)
                        .modifier(WorkspaceNoticeSurface(radius: 22, raised: true))
                        .padding(.top, 4)
                        .accessibilityLabel("Loading older messages")
                        .accessibilityIdentifier("chat-older-progress")
                        .allowsHitTesting(false)
                }
            }
            #endif
            #if targetEnvironment(macCatalyst)
            .modifier(TranscriptScrollPositionBinding(owner: scrollPositionOwner))
            #else
            .scrollPosition($transcriptPosition, anchor: .top)
            #endif
            .onScrollGeometryChange(for: ReadingOffset.self) { ReadingOffset($0) } action: { _, current in
                sceneViewport.current = current
                if scenePhase == .active && sceneViewport.suspended == nil {
                    sceneViewport.lastActive = current
                    // Geometry is authoritative if the final native animation
                    // arrives after the initial quiet layout interval.
                    if disclosureLayoutRequest == nil { settleTranscriptDisclosure(current) }
                }
            }
            .onChange(of: scenePhase) { old, new in
                guard old == .active, new != .active else { return }
                manualTailSettle = nil
                if navigation.dragging {
                    updateReadingIntent(nearBottom: navigation.followsLatest, ended: true, correctTail: false)
                }
                historyIdle = true
                historyTrackingPull = false
                historyPullArmed = false
                sceneViewport.suspended = navigation.target == nil && !navigation.tracksBottom
                    ? (sceneViewport.suspended ?? sceneViewport.lastActive) : nil
                restoringSceneReadingPosition = sceneViewport.suspended != nil
            }
            .task(id: scenePhase) {
                guard scenePhase == .active, history.loaded else { return }
                await restoreForegroundViewport()
            }
            .task(id: manualTailSettle) {
                guard let request = manualTailSettle else { return }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                guard !Task.isCancelled, manualTailSettle == request, historyIdle,
                      scenePhase == .active, navigation.dragging else { return }
                manualTailSettle = nil
                let distance = sceneViewport.current?.distanceFromBottom ?? .infinity
                updateReadingIntent(nearBottom: TranscriptTailBoundary.reached(
                    distance: distance, terminalNear: renderedTailNear), ended: true, settling: true)
            }
            .task(id: disclosureLayoutRequest) {
                guard let request = disclosureLayoutRequest else { return }
                // The native DisclosureGroup animates its height. Resume
                // following only after it has settled and the tail still fits.
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                guard !Task.isCancelled, disclosureLayoutRequest == request,
                      scenePhase == .active else { return }
                disclosureLayoutRequest = nil
                if let current = sceneViewport.current { settleTranscriptDisclosure(current) }
            }
            .task(id: suppressHistoryIndicator) {
                guard suppressHistoryIndicator else { return }
                do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
                suppressHistoryIndicator = false
            }
            .scrollDismissesKeyboard(.interactively)
            // During a Duo navigation transition history can arrive before the
            // toolbar and composer insets settle. Let layout anchor the first
            // page; reserve explicit jumps for sends and the jump button.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                Self.isNearBottom(geometry)
            } action: { _, nearBottom in
                // Layout changes (keyboard, hinge, or a growing reply) do not
                // imply the reader scrolled. Only their gesture changes intent.
                if scenePhase == .active {
                    updateReadingIntent(nearBottom: nearBottom || renderedTailNear,
                                        settling: !historyTrackingPull)
                }
            }
            .defaultScrollAnchor(navigation.tracksBottom ? .bottom : nil, for: .sizeChanges)
            .onScrollGeometryChange(for: Viewport.self) { Viewport($0) } action: { _, viewport in
                if navigation.tracksBottom { viewportRevision += 1 }
            }
            .task(id: initialTailPass) {
                guard !initialTranscriptPresented, history.loaded else { return }
                let pass = initialTailPass
                guard pass.settling else {
                    // Empty chats and explicit reading-position restores do
                    // not wait for a new latest-message anchor.
                    initialTranscriptPresented = true
                    return
                }
                guard pass.folded || pass.footer > 0 else { return }
                // One quiet layout interval accommodates measurements of the
                // status rail, composer and keyboard. Keep the real rows
                // mounted but invisible until the final anchor is placed.
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                guard !Task.isCancelled, pass == initialTailPass else { return }
                scrollToTranscriptEnd(useTailRow: true)
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                guard !Task.isCancelled, pass == initialTailPass else { return }
                lastAnchoredViewport = tailLayoutPass.viewport
                initialTranscriptPresented = true
            }
            .task(id: tailLayoutPass) {
                let pass = tailLayoutPass
                guard pass.canAnchor, pass.viewport != lastAnchoredViewport else { return }
                // Happy's chat keeps keyboard/inset updates separate from
                // changes to the rows. Let SwiftUI finish the viewport update
                // (and any native scroll animation) before correcting once.
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard pass == tailLayoutPass, !Task.isCancelled,
                      pass.viewport != lastAnchoredViewport else { return }
                // Mark first: the correction itself may publish a new scroll
                // phase. Never run another correction for that same layout.
                lastAnchoredViewport = pass.viewport
                // An estimated content edge can appear correct with the last
                // real rows still outside the viewport. Anchor the stable
                // terminal row once, after the resized viewport is ready.
                scrollToTranscriptEnd(useTailRow: true)
            }
            .task(id: viewportMayBeBlank && historyIdle) {
                guard viewportMayBeBlank, historyIdle else {
                    if transcriptRowVisible { attemptedViewportRecovery = false }
                    viewportRecoveryFailed = false
                    return
                }
                do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                guard scenePhase == .active, sceneViewport.suspended == nil,
                      viewportMayBeBlank, historyIdle else { return }
                if !attemptedViewportRecovery && recoverVisibleTranscriptLocally() {
                    attemptedViewportRecovery = true
                    do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
                }
                viewportRecoveryFailed = viewportMayBeBlank && historyIdle
            }
            .task(id: history.loaded ? navigation.target : nil) {
                guard history.loaded, let target = navigation.target else { return }
                await reveal(target)
            }
            .frame(maxHeight: .infinity)
            DuoTabletopComposerArea(active: tabletopDivision != nil, expanded: expandedEditor) {
                let footer = expandedEditor ? AnyLayout(ComposerStretchStack(spacing: 8)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                footer {
                    if expandedEditor && immersive {
                        transcriptNotice(showsLookup: showsLookup, initialFailure: false,
                                         separateActionError: separateActionError ?? (initialFailure ? initialHistoryError : nil),
                                         routeFailed: routeFailed, floating: false)
                    }
                    if paused {
                        VStack(spacing: 7) {
                            Label(chatPhase, systemImage: "pause.circle")
                                .font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("chat-paused")
                            if supportsComposer {
                                Button("Resume") {
                                    guard paused, !resuming else { return }
                                    resuming = true
                                    explicitResumeRequested = true
                                    actionError = nil
                                    generation += 1
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(resuming)
                                .accessibilityIdentifier("chat-resume")
                            } else {
                                Text("Open the web app to resume this runner.").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    } else if supportsComposer {
                        ChatComposer(api: api, conversation: conversation, mentionSessions: mentionSessions,
                                     mentionArtifacts: artifacts,
                                     branchMention: { submitted, carried in
                                         Task { await forkMentionSelf(submitted: submitted, carried: carried) }
                                     },
                                     draft: $draft, selection: $draftSelection,
                                     attachments: $draftFiles, focused: $composerFocused, expanded: $composerExpanded,
                                     mode: $composerMode, toolError: $composerActionError, canChooseMode: canChooseMode,
                                     supportsContextUsage: supportsContextUsage && canLoadAuxiliary && !showsSessionDetails
                                         && !showsWorkspaceFiles && detailPage == .chat && panel == nil
                                         && inlineArtifactReference == nil && !desktopArtifactOpen,
                                     showsInlineSessionTools: !usesDuoOuterToolbar, pinCount: pins.ids.count,
                                     workerCount: workerCount, watcherCount: watchers?.count ?? 0, artifactCount: artifacts.count,
                                     queueCount: queue?.count ?? 0, queueAvailable: queue != nil,
                                     confirmedSend: confirmedSend, restoredDraft: restoredDraft, sending: sending || resuming, busy: turnBusy,
                                     replyPhase: streamReplyPhase ?? conversation.replyingPhase, runnerRetry: runnerRetry,
                                     latestTimeline: allowsTimelinePreview && timelinePreviewFits ? latestTimeline : nil,
                                     openSettings: openSessionSettings, openWorkspaceFiles: openWorkspacePicker, forkDisabled: forking, openFork: askToForkSession,
                                     openActivity: { composerFocused = false; panel = .activity },
                                     openPins: { composerFocused = false; panel = .pins },
                                     openWatchers: { composerFocused = false; panel = .watchers },
                                     openArtifacts: { composerFocused = false; panel = .artifacts },
                                     openQueue: { showConversationPanel(.queue) },
                                     jumpToLatest: showsJumpToLatest ? {
                                         jumpToLatest(userInitiated: true)
                                     } : nil,
                                     forkBusyDraft: busyForkPoint == nil ? nil : { Task { await forkBusyComposerDraft() } },
                                     send: { Task { await send() } })
                        .layoutValue(key: ComposerStretchKey.self, value: true)
                    } else {
                        Text(conversation.locked == true ? "This conversation is locked." : "Message sending is available for SDK and Codex sessions.").font(.footnote)
                    }
                }
                .padding(.horizontal, wideWorkspace ? 22 : 14)
                .padding(.bottom, composerBottomGutter(usesDuoOuterToolbar: usesDuoOuterToolbar))
                .frame(maxWidth: expandedEditor ? .infinity : 760)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { height in
                    // Expanding is a foreground editing overlay, not a
                    // transcript resize. Retain the last compact clearance;
                    // only the collapsed measurements affect reading anchors.
                    guard immersive, !expandedEditor, floatingFooterHeight != height else { return }
                    floatingFooterHeight = height
                    // Only tail following is permitted to correct the end.
                    // Never scroll a reader away from an older message.
                    if navigation.tracksBottom { viewportRevision += 1 }
                }
            }
        }
        .onChange(of: paused || !supportsComposer) { _, unavailable in
            if unavailable { composerExpanded = false }
        }
        .task(id: scenePhase == .active && chatTabVisible) {
            guard scenePhase == .active, chatTabVisible, api.hasResourceRouter else { return }
            while !Task.isCancelled {
                // The workspace owns authoritative route recovery every
                // five seconds. This only displays the reconciled hint and
                // must not repeatedly read the account/keychain on main.
                let mode = await api.presentationRouteMode()
                if mode == "connected" || mode == "bridged" {
                    // This is a route-status error, not a failed/uncertain
                    // send receipt. Keep those per-message errors intact.
                    if actionError == (api.usesExplicitBridge ? BridgeRoutingError.bridgeUnavailable : BridgeRoutingError.unavailable).localizedDescription {
                        actionError = nil
                    }
                    if composerActionError == (api.usesExplicitBridge ? BridgeRoutingError.bridgeUnavailable : BridgeRoutingError.unavailable).localizedDescription {
                        composerActionError = nil
                    }
                    if mode == "connected", bridgePolling,
                       await api.currentRouteMode() == "connected", !Task.isCancelled {
                        bridgePolling = false
                        reconnecting = false
                    }
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .background {
            if #available(iOS 27.1, *) {
                DuoHorizontalDivisionProbe(observesHinge: duoPartiallyOpen) { tabletopDivision = $0 }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 550 } action: { fits in
            timelinePreviewFits = fits
        }
        .task(id: canLoadAuxiliary && allowsTimelinePreview && timelinePreviewFits && !showsSessionDetails
              && supportsComposer && !paused) {
            guard canLoadAuxiliary, allowsTimelinePreview, timelinePreviewFits, !showsSessionDetails,
                  supportsComposer, !paused else { return }
            while !Task.isCancelled {
                if let timeline = try? await api.sessionTimeline(conversation.id), !Task.isCancelled {
                    let newest = SessionTimelineEntry.parse(timeline.markdown).first(where: { $0.clock != nil })
                    if latestTimeline != newest { latestTimeline = newest }
                }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .navigationTitle(WorkspaceDesktopHost.isCatalyst ? desktopDirectoryTitle : conversation.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(FixedChatTitle())
        #if targetEnvironment(macCatalyst)
        .background(CatalystSessionTitleToolbarHost(active: chatTabVisible && !showsSessionDetails,
            presentation: CatalystSessionTitlePresentation(sessionID: conversation.id, title: conversation.displayTitle,
                phase: chatPhase, paused: paused, colorScheme: titleColorScheme, dynamicTypeSize: titleDynamicType,
                reduceTransparency: titleReduceTransparency), content: sessionTitleControl)
            .allowsHitTesting(false).accessibilityHidden(true))
        #endif
        .onChange(of: !composerExpanded && panel == nil && inlineArtifactReference == nil && !desktopArtifactOpen && !showsSessionDetails && !showsWorkspaceFiles && !showsNotebook
                  && messageFork == nil && selectionMessage == nil && history.loaded
                  && visibleCompletionRow != nil && visibleCompletionRow == completionRow
                  && navigation.target == nil && !restoringSceneReadingPosition && scenePhase == .active,
                  initial: true) { _, atEnd in
            onAtEnd(atEnd)
        }
        .onDisappear {
            // A navigation or posture change can interrupt an active fling.
            // Save once on exit instead of rebinding the parent for every row.
            if navigation.dragging { saveReadingAnchor(nearBottom: navigation.followsLatest) }
            onAtEnd(false)
        }
        .toolbar(workspaceUsesSideTabs || horizontalSizeClass == .compact ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            #if !targetEnvironment(macCatalyst)
            ToolbarItem(placement: .principal) { sessionTitleControl }
            #endif
            if #available(iOS 27.1, *), usesDuoOuterToolbar {
                duoSessionTool("Workers", icon: "person.2", count: workerCount, id: "composer-workers", panel: .activity)
                if let watchers, watchers.count > 0 {
                    duoSessionTool("Watchers", icon: "eye", count: watchers.count, id: "composer-watchers", panel: .watchers)
                }
                if !artifacts.isEmpty {
                    duoSessionTool("Artifacts", icon: "doc.richtext", count: artifacts.count,
                                   id: "composer-artifacts", panel: .artifacts)
                }
                if let queue, queue.count > 0 {
                    duoSessionTool("Queue", icon: "clock", count: queue.count, id: "composer-queue", panel: .queue)
                }
                if !pins.ids.isEmpty {
                    duoSessionTool("Pinned", icon: "pin", count: pins.ids.count, id: "composer-pins", panel: .pins)
                }
            }
            if #available(iOS 27.1, *), duoInnerLayout {
                // Keep the inner menu out of the vertical glass group that
                // hosts session actions on the outer display.
                ToolbarItem(placement: .topBarTrailing) {
                    conversationActions(hasSessionToolStrip: supportsComposer)
                }
                .axisBehavior(.horizontalOnly)
            } else {
                ToolbarItem(placement: .primaryAction) {
                    conversationActions(hasSessionToolStrip: usesDuoOuterToolbar || supportsComposer)
                }
            }
        }
        .task(id: deferredPanel) {
            guard let destination = deferredPanel else { return }
            do { try await Task.sleep(for: .milliseconds(330)) } catch { return }
            guard deferredPanel == destination else { return }
            panel = destination
            deferredPanel = nil
        }
        .navigationDestination(isPresented: $showsSessionDetails) {
            sessionDetailsPage(usesSideTabs: usesDuoOuterToolbar)
        }
        .navigationDestination(item: $messageFork) { route in
            MessageForkView(api: api, parent: conversation, route: route, hingeClosed: duoHingeClosed,
                            onReturnToActivity: route.existingWorker != nil && route.returnsToActivity ? returnToSessionActivity : nil,
                            onSurfaceChange: onDetailSurface) {
                Task { await refreshComposerCapsules() }
            }
        }
        .navigationDestination(item: $selectionMessage) { message in
            ChatMessageSelectionView(text: message.text, fullMessage: message.fullMessage)
        }
        .task(id: menuNotice) {
            guard menuNotice != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            menuNotice = nil
        }
        .task(id: deferredWorkspaceFiles) {
            guard deferredWorkspaceFiles else { return }
            do { try await Task.sleep(for: .milliseconds(330)) } catch { return }
            guard deferredWorkspaceFiles else { return }
            deferredWorkspaceFiles = false
            showsWorkspaceFiles = true
        }
        .navigationDestination(isPresented: $showsWorkspaceFiles) {
            SessionWorkspaceFilesView(api: api, sessionID: conversation.id) { file in
                if !draftFiles.contains(where: { $0.reference == file.reference }) { draftFiles.append(file) }
                dismissComposerKeyboard()
                showsWorkspaceFiles = false
            }
        }
        .onChange(of: searchEvent, initial: true) { _, event in
            guard let event else { return }
            searchEvent = nil
            actionError = nil
            cancelOlder()
            navigation.locate(.search(event))
        }
        .onAppear(perform: revealTimelineAfterReturning)
        .onChange(of: showsSessionDetails, initial: true) { _, presented in
            // The side tab rail is a sibling of the native tab content.
            // Follow the navigation route, including an interactive Back,
            // rather than tinting the glass itself or painting a new strip.
            onDetailSurface(presented)
            if !presented { revealTimelineAfterReturning() }
        }
        .fullScreenCover(item: $focusedSessionInfo) { destination in
            SessionInfoView(api: api, conversation: conversation, sending: $sending,
                            streamBusy: $streamBusy, compactPending: $compactPending,
                            destination: destination, modelChanged: { refreshSessionMenu(false) })
        }
        .sheet(item: $sessionMenuPage) { item in
            SessionMenuView(api: api, session: conversation, page: item, changed: refreshSessionMenu)
        }
        .task(id: pendingSessionMenuPage) {
            guard let page = pendingSessionMenuPage else { return }
            do { try await Task.sleep(for: .milliseconds(330)) } catch { return }
            guard pendingSessionMenuPage == page else { return }
            pendingSessionMenuPage = nil
            sessionMenuPage = page
        }
        .fullScreenCover(isPresented: $showsNotebook) {
            NotebookWorkspace(api: api, session: conversation) { showsNotebook = false }
        }
        .fullScreenCover(item: $inlineArtifactReference) { artifact in
            ArtifactFullPage(api: api, sessionID: conversation.id, artifactID: artifact.id,
                             title: artifact.label, dismissIdentifier: "artifact-reference-done") {
                inlineArtifactReference = nil
            }
        }
        .task(id: pendingInlineArtifactReference?.id) {
            guard let artifact = pendingInlineArtifactReference else { return }
            do { try await Task.sleep(for: .milliseconds(330)) } catch { return }
            guard pendingInlineArtifactReference == artifact else { return }
            pendingInlineArtifactReference = nil
            presentInlineArtifact(artifact)
        }
        .sheet(item: $panel, onDismiss: {
            if let artifact = pendingDesktopArtifact, let openWorkspaceArtifact {
                pendingDesktopArtifact = nil
                presentDesktopArtifact(id: artifact.id, title: artifact.title ?? artifact.id,
                                       dismissIdentifier: "artifact-preview-done", returnToList: true,
                                       via: openWorkspaceArtifact)
            }
            if let route = pendingWorkerRoute {
                pendingWorkerRoute = nil
                messageFork = route
            }
            if let target = pendingReveal {
                pendingReveal = nil
                actionError = nil
                cancelOlder()
                navigation.locate(target)
            }
        }) { sheet in
            switch sheet {
            case .activity:
                NavigationStack {
                    SessionActivityView(api: api, conversation: conversation) { worker in
                        pendingWorkerRoute = MessageForkRoute(mode: .subagent, messageID: "", preview: "",
                                                              existingWorker: worker)
                        panel = nil
                    }
                    .toolbar { Button("Done") { panel = nil } }
                }
            case .pins:
                NavigationStack {
                    PinnedMessagesView(pins: pins, api: api, session: conversation.id, reveal: revealPin)
                        .toolbar { Button("Done") { panel = nil } }
                }
            case .watchers:
                composerPanel("Watchers") {
                    if let watchers, let wake = watchers.wake {
                        Section("Scheduled wake") {
                            Text(watchers.scheduleWakeTitle ?? watchers.scheduleWakeReason ?? "Session timer")
                            Text(wake, format: .dateTime.hour().minute()).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(watchers?.tracked ?? []) { tracker in
                        LabeledContent(tracker.name ?? tracker.id, value: tracker.status ?? "Watching")
                    }
                    if watchers?.count ?? 0 == 0 { Text("No active watchers").foregroundStyle(.secondary) }
                }
            case .artifacts:
                ArtifactsListView(api: api, sessionID: conversation.id, artifacts: artifacts,
                                  refresh: { await refreshComposerCapsules() },
                                  dismiss: { panel = nil; artifactListReturnAnchor = nil },
                                  openPreview: WorkspaceDesktopHost.isMac && openWorkspaceArtifact != nil ? { artifact in
                                      pendingDesktopArtifact = artifact
                                      artifactListReturnAnchor = artifact.id
                                      panel = nil
                                  } : nil,
                                  returnAnchor: artifactListReturnAnchor)
            case .queue:
                composerPanel("Queued messages") {
                    let messages = queue?.queue ?? []
                    if let queueError {
                        Section { Label(queueError, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                    }
                    if messages.isEmpty {
                        ContentUnavailableView("No queued messages", systemImage: "clock")
                    } else {
                        Section {
                            ForEach(Array(messages.enumerated()), id: \.offset) { index, message in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(index == 0 ? "Up next" : "Position \(index + 1)")
                                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    ChatMarkdown(source: ChatArtifactReference.plainDisplay(message)).equatable()
                                }
                            }
                        } footer: {
                            Text("Messages send in order when the session is ready.")
                        }
                        Section {
                            Button("Edit last queued message", systemImage: "pencil") {
                                Task { await editLastQueuedMessage() }
                            }
                            .accessibilityIdentifier("chat-queue-edit-last")
                            Button("Clear queue", systemImage: "trash", role: .destructive) {
                                confirmClearQueue = true
                            }
                            .accessibilityIdentifier("chat-queue-clear")
                        }
                        .disabled(queueMutating || sending)
                    }
                }
                .confirmationDialog("Clear all queued messages?", isPresented: $confirmClearQueue, titleVisibility: .visible) {
                    Button("Clear all queued messages", role: .destructive) { Task { await clearQueue() } }
                } message: {
                    Text("This removes unsent messages. It does not stop the current reply.")
                }
            }
        }
        .task(id: canLoadAuxiliary) {
            guard canLoadAuxiliary else { return }
            while !Task.isCancelled {
                await pins.reload(api, session: conversation.id)
                if pins.loaded && pins.error == nil { return }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        .task(id: conversation.runner) {
            canChooseMode = false
            supportsContextUsage = false
            messageForkCapability = nil
            guard let runner = conversation.runner else { return }
            var retry: Double = 15
            // Mode/capability availability is useful to the composer but may
            // arrive later than the canonical history. Never fail the chat.
            while !Task.isCancelled {
                if let controls = try? await api.controls(for: runner), !Task.isCancelled {
                    canChooseMode = controls.supports("composer_modes")
                    supportsContextUsage = controls.supports("context_usage")
                    if let fork = controls.features?["fork"] ?? controls.capabilities?["fork"] {
                        messageForkCapability = controls.available != false && fork.supported
                    }
                    return
                }
                do { try await Task.sleep(for: .seconds(retry)) } catch { return }
                retry = min(retry * 2, 60)
            }
        }
        .confirmationDialog(forkPoint == nil ? "Fork conversation?" : "Fork through this message?",
                            isPresented: $confirmFork, titleVisibility: .visible) {
            Button("Create fork") {
                let boundary = forkPoint?.uuid
                Task {
                    guard !forking else { return }
                    forking = true
                    defer { forking = false }
                    do {
                        if let boundary { openFork(try await api.fork(conversation.id, through: boundary)) }
                        else { openFork(try await api.forkMention(conversation.id)) }
                    }
                    catch { actionError = error.localizedDescription }
                }
            }
        } message: {
            if let forkPoint {
                Text("The new conversation will include history through this message: \(String(forkPoint.text.prefix(120)))")
            } else {
                Text("The new conversation will include the full history.")
            }
        }
        .alert("Delivery not confirmed", isPresented: Binding(
            get: { retryConfirmation != nil },
            set: { if !$0 { retryConfirmation = nil } }
        ), presenting: retryConfirmation) { pending in
            Button("Send again") { Task { await retrySend(clientID: pending.id, text: pending.text, confirmedRisk: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The server may already have received this message. Sending again could create a duplicate.")
        }
        .task(id: transcriptReloadRequest) {
            guard let request = transcriptReloadRequest else { return }
            defer { if transcriptReloadRequest == request { transcriptReloadRequest = nil } }
            do {
                try await refreshHistory()
            } catch {
                guard !Task.isCancelled else { return }
                if !history.loaded && history.turns.isEmpty { initialHistoryError = error.localizedDescription }
                else { actionError = error.localizedDescription }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bridgeReadCacheUpdated)) { event in
            guard paused || bridgePolling, api.matchesBridgeCacheUpdate(event, resources: ["messages"]),
                  event.userInfo?["ids"] as? [String] == [conversation.id],
                  event.userInfo?["isLatestHistory"] as? Bool == true else { return }
            Task { try? await refreshHistory() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                // A suspended SSE connection cannot be trusted after iOS
                // resumes. Keep the transcript and draft, restart only the
                // read/stream owner when the scene becomes active again.
                retryConfiguredRoute = true
            }
        }
        .task(id: [generation, scenePhase == .active ? 1 : 0]) {
            guard scenePhase == .active else { return }
            let reloadProbe = consumeReloadProbe()
            let probe = retryConfiguredRoute || reloadProbe
            retryConfiguredRoute = false
            if probe, await api.currentRouteMode() != "connected" {
                await api.retryNormalRoute()
            }
            guard !Task.isCancelled else { return }
            await connect()
        }
        .task(id: "\(bridgePolling && bridgeRunningConfirmed && chatTabVisible && scenePhase == .active && conversation.awaitingUserQuestion == true)/\(bridgeInteractionRefresh)") {
            bridgeInteractionVerifiedAt = nil
            guard bridgePolling, bridgeRunningConfirmed, chatTabVisible, scenePhase == .active,
                  conversation.awaitingUserQuestion == true,
                  let runner = conversation.runner, ["sdk", "codex", "pi"].contains(runner) else {
                bridgedPermissions.removeAll(); bridgedRunnerQuestions.removeAll()
                bridgeInteractionError = nil
                return
            }
            while !Task.isCancelled {
                do {
                    let snapshot = try await api.bridgePendingInteractions(in: conversation.id, runner: runner)
                    guard !Task.isCancelled, bridgePolling, bridgeRunningConfirmed else { return }
                    let stillPending = snapshot.permissions.filter { !submittedChatPermissions.contains($0.id) && history.toolResults[$0.id] == nil }
                    bridgedPermissions = stillPending
                    bridgedRunnerQuestions = snapshot.questions.filter { !answeredRunnerQuestions.contains($0.id) }
                    bridgeInteractionVerifiedAt = Date()
                    bridgeInteractionError = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    bridgeInteractionVerifiedAt = nil
                    bridgeInteractionError = error.localizedDescription
                }
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
            }
        }
        // A roster awaiting signal and no current permission replay can occur
        // after a direct stream reconnect. Re-subscribing obtains authoritative
        // pending events; don't unlock a historical tool based on its title.
        .task(id: conversation.awaitingUserQuestion == true && chatTabVisible && scenePhase == .active && !bridgePolling) {
            guard conversation.awaitingUserQuestion == true, chatTabVisible, scenePhase == .active, !bridgePolling else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                guard !Task.isCancelled, conversation.awaitingUserQuestion == true, !paused,
                      !hasLiveAwaitingInput, liveConfirmed, !sending, !resuming,
                      sendingChatPermissions.isEmpty, sendingRunnerQuestions.isEmpty else { continue }
                if await api.currentRouteMode() == "connected" { generation += 1 }
                do { try await Task.sleep(for: .seconds(22)) } catch { return }
            }
        }
        // Some runners are running before the server flushes SSE headers.
        // While a user-initiated start is pending, use independent, live
        // authenticated lifecycle reads to unlock sending as soon as safe.
        .task(id: resuming) {
            guard resuming else { return }
            await confirmResumeWhileConnecting()
        }
        .task(id: resuming) {
            guard resuming else { return }
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            guard resuming, !Task.isCancelled else { return }
            resuming = false
            normalRunningConfirmed = false
            serverStopped = true
            liveConfirmed = false
            actionError = "Resume is taking longer than expected. Check the connection and try again."
            // Cancel the old stream attempt, then do a read-only lifecycle
            // check. It may reconnect to an already-running session but
            // cannot start another stopped one without the user's action.
            generation += 1
        }
        .task(id: [scenePhase == .active, normalRunningConfirmed, liveConfirmed]) {
            guard scenePhase == .active, normalRunningConfirmed, !liveConfirmed else { return }
            // A live runner can have a slow or interrupted SSE handshake.
            // Reconcile canonical user/assistant events while it reconnects.
            while !Task.isCancelled && normalRunningConfirmed && !liveConfirmed {
                if await api.currentRouteMode() == "connected" { try? await refreshHistory() }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .onChange(of: hasLiveAwaitingInput) { _, awaiting in onAwaitingState(awaiting) }
        .onDisappear {
            if hasLiveAwaitingInput { onAwaitingState(false) }
        }
        .onChange(of: conversation.running) { old, running in
            if running == true {
                serverStopped = false
                if !resuming && !liveConfirmed && !normalRunningConfirmed && !bridgeRunningConfirmed { generation += 1 }
            } else if old == true && !resuming {
                liveConfirmed = false
                normalRunningConfirmed = false
                bridgeRunningConfirmed = false
                serverStopped = true
                generation += 1
            }
        }
        .task(id: finishedPreview) {
            if finishedPreview != nil { await reconcilePreview() }
        }
        .task(id: [receiptRefreshRevision, scenePhase == .active ? 1 : 0]) {
            guard receiptRefreshRevision > 0, scenePhase == .active else { return }
            // A successful send may have no SSE user event at all. Read back
            // authoritative history regardless of stream readiness, without
            // blocking the composer or resending the POST.
            for delay in [0, 600, 1_400, 3_000, 6_000] {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
                guard !Task.isCancelled else { return }
                try? await refreshHistory()
                if delay >= 600 && !history.hasAcceptedEcho { return }
            }
        }
        .task(id: [canLoadAuxiliary, streamBusy == true]) {
            guard canLoadAuxiliary else { return }
            while !Task.isCancelled {
                await refreshComposerArtifacts()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .task(id: [canLoadAuxiliary, paused, streamBusy == true,
                   conversation.runningTasks != nil, conversation.runningBgTasks != nil,
                   conversation.rosterWatchers != nil]) {
            guard canLoadAuxiliary else { return }
            while !Task.isCancelled {
                await refreshWorkerAndWatcherCounts()
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
        .task(id: [scenePhase == .active, streamBusy ?? conversation.replying ?? false, (queue?.count ?? 0) > 0]) {
            guard scenePhase == .active, conversation.locked != true else { return }
            // A successful GET is capability detection; unsupported servers retain normal send.
            while !Task.isCancelled {
                await refreshQueue()
                guard queue != nil, (queue?.count ?? 0) > 0 || (streamBusy ?? conversation.replying ?? false) else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private static func isHistoryPull(_ geometry: ScrollGeometry) -> Bool {
        geometry.contentOffset.y + geometry.contentInsets.top < -40
    }

    private static func distanceFromBottom(_ geometry: ScrollGeometry) -> CGFloat {
        let maximumOffset = max(-geometry.contentInsets.top,
                                geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height)
        return maximumOffset - geometry.contentOffset.y
    }

    private static func isNearBottom(_ geometry: ScrollGeometry) -> Bool {
        TranscriptTailBoundary.reached(distance: distanceFromBottom(geometry))
    }

    private func prepareTranscriptDisclosureChange(_ expanding: Bool) {
        guard scenePhase == .active else { return }
        if expanding, navigation.beginDisclosureExpansion() {
            disclosureTailVisible = false
            // Replace the former bottom-row scroll target with the current
            // pixel offset before adding the disclosure's content. The top
            // remains exactly where the reader tapped as the block grows down.
            if let current = sceneViewport.current {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { transcriptPosition.scrollTo(y: current.y) }
            }
        }
        if navigation.readingDisclosure { disclosureLayoutRequest = UUID() }
    }

    private func settleTranscriptDisclosure(_ current: ReadingOffset) {
        guard historyIdle, scenePhase == .active,
              navigation.settleDisclosure(nearBottom: current.distanceFromBottom <= 24 || disclosureTailVisible) else { return }
        readingAnchor = nil
        lastAnchoredViewport = tailLayoutPass.viewport
    }

    private func updateReadingIntent(nearBottom: Bool, ended: Bool = false,
                                     settling: Bool = false, correctTail: Bool = true) {
        guard navigation.dragging else { return }
        let follows = nearBottom || (settling && navigation.followsLatest)
        if ended || navigation.followsLatest != follows {
            navigation.updateDrag(nearBottom: nearBottom, ended: ended, settling: settling)
        }
        if navigation.followsLatest {
            if isPastJumpThreshold { isPastJumpThreshold = false }
            setSessionTitleVisibility(true)
        } else if let current = sceneViewport.current,
                  TranscriptJumpZone(distance: current.distanceFromBottom) == .away {
            // Reconcile the affordance when leaving a rendered tail whose
            // estimated zone was already .away (and won't emit a change).
            if !isPastJumpThreshold { isPastJumpThreshold = true }
        }
        // Publish the final resolved intent, never the transient estimate.
        // A single terminal-row anchor re-establishes native size-change
        // following after a manual return; no per-frame correction.
        if ended {
            saveReadingAnchor(nearBottom: navigation.followsLatest)
            if navigation.followsLatest && correctTail { tailRequest += 1 }
        }
    }

    private func saveReadingAnchor(nearBottom: Bool) {
        guard history.loaded else { return }
        if nearBottom {
            if readingAnchor != nil { readingAnchor = nil }
        } else if let row = transcriptPosition.viewID(type: String.self) {
            let turn = canonicalTranscriptID(row)
            if history.isCanonicalTurn(turn), readingAnchor != turn { readingAnchor = turn }
        }
    }

    @MainActor private func restoreForegroundViewport() async {
        guard let saved = sceneViewport.suspended else {
            if navigation.tracksBottom { tailRequest += 1 }
            return
        }
        // Wait for UIKit to settle its safe area when the app becomes active;
        // never force an offset when iOS already kept it in place.
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        guard scenePhase == .active, !Task.isCancelled, sceneViewport.suspended == saved else { return }
        sceneViewport.suspended = nil
        sceneViewport.lastActive = saved
        defer { restoringSceneReadingPosition = false }
        guard !navigation.tracksBottom, !navigation.dragging, navigation.target == nil else { return }
        if let current = sceneViewport.current, abs(current.width - saved.width) > 1 {
            // If the app was rotated in the background, old pixel offsets
            // cannot describe rewrapped messages. Restore the visible row.
            _ = recoverVisibleTranscriptLocally()
        } else if let current = sceneViewport.current, abs(current.y - saved.y) > 2 {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { transcriptPosition.scrollTo(y: saved.y) }
        }
    }

    private func cancelOlder() {
        historyPullArmed = false
        olderRequest = nil
        bufferedOlder = nil
    }

    private func recoverVisibleTranscriptLocally() -> Bool {
        // Keep the loaded history and preserve reading intent. Never make a
        // new request or touch the draft just because SwiftUI lost its offset.
        if navigation.tracksBottom {
            scrollToTranscriptEnd(useTailRow: true)
            return true
        }
        guard let anchor = [lastVisibleCanonicalRow, readingAnchor].compactMap({ $0 }).first(where: history.isCanonicalTurn) else {
            return false
        }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            transcriptPosition.scrollTo(id: transcriptRowID(anchor), anchor: .top)
        }
        return true
    }

    private func resetTranscriptViewport() {
        transcriptPosition = ScrollPosition(idType: String.self)
        jumpToLatest()
        transcriptRowVisible = false
        viewportRecoveryFailed = false
        // Rebuild only the ScrollView. No reconnect/resume, and no mutation
        // of the chat, draft, staged attachments or queue.
        transcriptViewportID = UUID()
    }

    private var sessionTitleControl: some View {
        ZStack {
            sessionTitleLabel.hidden().accessibilityHidden(true).allowsHitTesting(false)
            // Native Mac toolbar slots do not disappear with SwiftUI's
            // content. Keep their actual title/status and hit target visible.
            if WorkspaceDesktopHost.isMac || showsSessionTitle {
                Button(action: openSessionSettings) {
                    sessionTitleLabel.modifier(SessionTitleGlass())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: conversation.displayTitle))
                .accessibilityValue(chatPhase)
                .accessibilityHint("Shows session details")
                .accessibilityIdentifier("fixed-chat-title")
                .transition(.opacity)
            }
        }
    }

    private var sessionTitleLabel: some View {
        VStack(spacing: 1) {
            Text(verbatim: conversation.displayTitle)
                .font(.headline).lineLimit(1).truncationMode(.tail).foregroundStyle(.primary)
            Text(chatPhase)
                .font(.caption2.weight(.medium)).lineLimit(1)
                .foregroundStyle(paused ? Color.secondary : Color.accentColor)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
    }

    private func updateSessionTitle(at sample: TitleScrollSample, isDirect: Bool) {
        let distance = renderedTailNear || (!isDirect && navigation.followsLatest) ? 0 : sample.distanceFromBottom
        if let visible = titleMotion.visibility(after: sample.offset, distanceFromBottom: distance,
                                                isDirect: isDirect, currentlyVisible: showsSessionTitle,
                                                keepsVisible: WorkspaceDesktopHost.isMac) {
            setSessionTitleVisibility(visible)
        }
    }

    private func setSessionTitleVisibility(_ visible: Bool) {
        let resolved = WorkspaceDesktopHost.isMac || visible
        guard resolved != showsSessionTitle else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { showsSessionTitle = resolved }
    }

    private func jumpToLatest(userInitiated: Bool = false) {
        manualTailSettle = nil
        isPastJumpThreshold = false
        disclosureLayoutRequest = nil
        sceneViewport.suspended = nil
        restoringSceneReadingPosition = false
        setSessionTitleVisibility(true)
        cancelOlder()
        pendingReveal = nil
        navigation.jumpToLatest()
        readingAnchor = nil
        if userInitiated {
            // The button scrolls directly to the final layout target. Do not
            // queue the send/initial-load correction for this same viewport:
            // switching from an estimated edge to a row after the animation
            // can momentarily redraw the tail at another offset.
            lastAnchoredViewport = tailLayoutPass.viewport
            if !reduceMotion, !composerFocused {
                withAnimation(.easeOut(duration: 0.22)) {
                    transcriptPosition.scrollTo(id: Self.transcriptEnd, anchor: .bottom)
                }
            } else {
                // The keyboard's own transition must not compete with a
                // separate scrolling animation.
                scrollToTranscriptEnd(useTailRow: true)
            }
        } else {
            // A newly inserted send echo may not have laid out yet.
            tailRequest += 1
            scrollToTranscriptEnd(useTailRow: true)
        }
    }

    private func scrollToTranscriptEnd(useTailRow: Bool = false) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if useTailRow {
                transcriptPosition.scrollTo(id: Self.transcriptEnd, anchor: .bottom)
            } else {
                transcriptPosition.scrollTo(edge: .bottom)
            }
        }
    }

    @MainActor private func refreshQueue() async {
        guard !sending, !queueMutating else { return }
        let revision = queueRevision
        if let current = try? await api.composerQueue(conversation.id),
           !Task.isCancelled, !sending, !queueMutating, revision == queueRevision, current != queue {
            queue = current
        }
    }

    private func restoreDraft(_ text: String) {
        draft = text
        draftSelection = NSRange(location: text.utf16.count, length: 0)
        restoredDraft = ComposerReplacement(text: text, selection: draftSelection)
    }

    @MainActor private func editLastQueuedMessage() async {
        guard !queueMutating, !sending, (queue?.count ?? 0) > 0 else { return }
        queueMutating = true
        queueRevision += 1
        defer { queueMutating = false }
        do {
            let result = try await api.popQueuedMessage(in: conversation.id)
            let recovered = ComposerMode.decode(result.message)
            let editable = ChatArtifactReference.editableBody(recovered.text, session: conversation.id)
            if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draftFiles.isEmpty {
                restoreDraft(editable)
                if canChooseMode { composerMode = recovered.mode }
            } else {
                restoreDraft(editable + "\n\n" + draft)
            }
            queueError = nil
            if result.count == 0 { queue = ComposerQueue(count: 0, queue: []) }
            else if let current = try? await api.composerQueue(conversation.id) { queue = current }
            // Restore the editable draft without re-opening the keyboard
            // while the system sheet is still animating off Duo's display.
            panel = nil
        } catch {
            queueError = "Could not move the last message to the composer. It may already have been sent."
            if let current = try? await api.composerQueue(conversation.id) { queue = current }
        }
    }

    @MainActor private func clearQueue() async {
        guard !queueMutating, !sending, (queue?.count ?? 0) > 0 else { return }
        queueMutating = true
        queueRevision += 1
        defer { queueMutating = false }
        do {
            try await api.clearComposerQueue(conversation.id)
            queue = ComposerQueue(count: 0, queue: [])
            queueError = nil
        } catch {
            queueError = "Could not clear the queue: " + error.localizedDescription
        }
    }

    private var showsJumpToLatest: Bool {
        history.loaded && !history.turns.isEmpty && isPastJumpThreshold && !navigation.followsLatest
            && navigation.target == nil && !suppressHistoryIndicator
    }

    private func sessionDetailsPage(usesSideTabs: Bool) -> some View {
        VStack(spacing: 0) {
            if !usesSideTabs {
                Picker("Session details", selection: $detailPage) {
                    ForEach(SessionPage.allCases) { page in
                        Text(page.detailsTitle).tag(page)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 480)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .accessibilityIdentifier("session-detail-pages")
            }

            GeometryReader { viewport in
                let bottom = viewport.safeAreaInsets.bottom
                SessionDetailsPager(selection: $detailPage) { page in
                    AnyView(detailContent(page).safeAreaPadding(.bottom, bottom))
                }
                .frame(width: viewport.size.width, height: viewport.size.height + bottom)
                .clipped()
                .contentShape(Rectangle())
                .ignoresSafeArea(.container, edges: .bottom)
            }
        }
        .workspacePaneCanvas(palette.grouped)
        .toolbarBackground(palette.grouped, for: .navigationBar)
        .toolbarBackgroundVisibility(WorkspaceDesktopHost.isMac ? .visible : .hidden,
                                     for: .navigationBar)
        .navigationTitle(detailPage.detailsTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if usesSideTabs {
                ToolbarItemGroup(placement: .primaryAction) {
                    ForEach(SessionPage.allCases) { page in
                        let title = page.detailsTitle
                        Button {
                            detailPage = page
                        } label: {
                            Label(title, systemImage: detailTabIcon(page))
                                .labelStyle(.iconOnly)
                                .foregroundStyle(detailPage == page ? Color.accentColor : Color.primary)
                        }
                        .accessibilityLabel(title)
                        .accessibilityAddTraits(detailPage == page ? .isSelected : [])
                        .accessibilityValue(detailPage == page ? "Selected" : "")
                        .accessibilityIdentifier("session-detail-tab-" + page.id)
                    }
                }
            }
        }
        .modifier(SessionDetailToolbarCompression(preferItems: usesSideTabs))
        .navigationDestination(item: $selectedDetailFile) { route in
            WorkspaceFilePreviewScreen(api: api, sessionID: conversation.id, path: route.path)
        }
        .navigationDestination(item: $selectedMemoryNote) { route in
            SessionMemoryPreviewScreen(api: api, sessionID: conversation.id, route: route)
        }
    }

    private func readFullMessage(_ id: String, source: String) {
        dismissComposerKeyboard()
        selectionMessage = SelectableChatMessage(id: id, text: source, fullMessage: true)
    }

    @ViewBuilder private func messageActions(_ turn: ChatEvent, uuid: String) -> some View {
        let text = turn.messageActionText
        let canFork = conversation.locked != true &&
            (messageForkCapability ?? ["sdk", "codex", "claude", "happy"].contains(conversation.runner ?? ""))
        Section {
            let pinned = pins.ids.contains(uuid)
            Button(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin") {
                Task {
                    if pinned { await pins.remove(uuid, api: api, session: conversation.id) }
                    else { await pins.save(turn, api: api, session: conversation.id) }
                    actionError = pins.error
                }
            }
            .disabled(!pins.loaded || pins.pending.contains(uuid))
            .accessibilityIdentifier("chat-message-pin-action")

            Button("Fork as new session", systemImage: "arrow.triangle.branch") {
                dismissComposerKeyboard()
                forkPoint = turn
                confirmFork = true
            }
            .disabled(!canFork || forking)
            .accessibilityIdentifier("chat-message-fork-session")
            Button("Fork to Ask", systemImage: "questionmark.bubble") {
                openMessageFork(.ask, through: uuid, text: text)
            }
            .disabled(!canFork)
            .accessibilityIdentifier("chat-message-fork-ask")
            Button("Fork as subagent", systemImage: "person.badge.plus") {
                openMessageFork(.subagent, through: uuid, text: text)
            }
            .disabled(!canFork)
            .accessibilityIdentifier("chat-message-fork-subagent")
        }
        Section {
            Button("Prepend to Notes", systemImage: "text.insert") {
                Task { await saveMessageNote(text, prepend: true) }
            }
            .disabled(text.isEmpty || savingMessageNote)
            .accessibilityIdentifier("chat-message-prepend-note")
            Button("Create a Note", systemImage: "square.and.pencil") {
                Task { await saveMessageNote(text, prepend: false) }
            }
            .disabled(text.isEmpty || savingMessageNote)
            .accessibilityIdentifier("chat-message-create-note")
            Button("Copy", systemImage: "document.on.document") {
                UIPasteboard.general.string = text
                menuNotice = "Copied message"
            }
            .disabled(text.isEmpty)
            .accessibilityIdentifier("chat-message-copy")
            Button("Select text", systemImage: "selection.pin.in.out") {
                dismissComposerKeyboard()
                selectionMessage = SelectableChatMessage(id: uuid, text: text)
            }
            .disabled(text.isEmpty)
            .accessibilityIdentifier("chat-message-select-text")
            Button("Quote to input", systemImage: "quote.bubble") {
                guard let quote = turn.messageQuote else { return }
                restoreDraft(quote + "\n\n" + draft)
                composerFocused = true
            }
            .disabled(text.isEmpty || paused || !supportsComposer)
            .accessibilityIdentifier("chat-message-quote")
            Button("Copy link", systemImage: "link") {
                guard let link = api.messageLink(in: conversation.id, messageID: uuid) else { return }
                UIPasteboard.general.url = link
                menuNotice = "Link copied"
            }
            .accessibilityIdentifier("chat-message-copy-link")
        }
    }

    @MainActor private func openWorkerFromTranscript(_ id: Int) async {
        guard id > 0, messageFork == nil else { return }
        do {
            // Historical cards are read-only entry points. Resolve the
            // worker under this parent; never revive or release from history.
            let list = try await api.subagents(conversation.id, limit: 200)
            try Task.checkCancellation()
            guard messageFork == nil, let worker = list.first(where: { $0.id == id }) else {
                if messageFork == nil { actionError = "This subagent is no longer in the server’s recent worker history." }
                return
            }
            dismissComposerKeyboard()
            messageFork = MessageForkRoute(mode: .subagent, messageID: "", preview: "", existingWorker: worker,
                                          returnsToActivity: false)
        } catch {
            if !Task.isCancelled { actionError = error.localizedDescription }
        }
    }

    private func openMessageFork(_ mode: MessageForkRoute.Mode, through uuid: String, text: String) {
        dismissComposerKeyboard()
        messageFork = MessageForkRoute(mode: mode, messageID: uuid, preview: String(text.prefix(220)))
    }

    @MainActor private func saveMessageNote(_ text: String, prepend: Bool) async {
        guard !savingMessageNote, !text.isEmpty else { return }
        savingMessageNote = true
        defer { savingMessageNote = false }
        do {
            if prepend {
                try await api.prependMessageToSessionNotes(text, in: conversation)
                menuNotice = "Prepended to Notes"
            } else {
                _ = try await api.createNotebookNote(from: text)
                menuNotice = "Note created"
            }
            actionError = nil
        } catch {
            actionError = "Could not update NoteBook: " + error.localizedDescription
        }
    }

    private func detailTabIcon(_ page: SessionPage) -> String {
        let name: String
        switch page {
        case .chat: name = "info.circle"
        case .memory: name = "book"
        case .timeline: name = "clock"
        case .report: name = "doc.text"
        case .files: name = "folder"
        }
        return detailPage == page ? name + ".fill" : name
    }

    @ViewBuilder private func detailContent(_ page: SessionPage) -> some View {
        if page == .chat {
            SessionInfoView(api: api, conversation: conversation, sending: $sending,
                            streamBusy: $streamBusy, compactPending: $compactPending, embedded: true)
        } else if page == .files {
            WorkspaceFilesPane(api: api, sessionID: conversation.id, paneOwnsBackground: true) {
                selectedDetailFile = WorkspaceFileRoute(path: $0)
            }
        } else {
            SessionInsightView(api: api, sessionID: conversation.id, page: page) { file in
                selectedMemoryNote = SessionMemoryRoute(file)
            } jump: { date in
                pendingTimelineDate = date
                showsSessionDetails = false
            }
        }
    }

    private func revealTimelineAfterReturning() {
        guard !showsSessionDetails, let date = pendingTimelineDate else { return }
        pendingTimelineDate = nil
        actionError = nil
        cancelOlder()
        navigation.locate(.timeline(date))
    }

    private func dismissComposerKeyboard() {
        composerFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func openWorkspacePicker() {
        guard !showsWorkspaceFiles, !deferredWorkspaceFiles else { return }
        let keyboardWasOpen = composerFocused
        dismissComposerKeyboard()
        if keyboardWasOpen && !WorkspaceDesktopHost.isMac { deferredWorkspaceFiles = true }
        else { showsWorkspaceFiles = true }
    }

    private func openSessionSettings() {
        guard !showsSessionDetails else { return }
        composerFocused = false
        detailPage = .chat
        showsSessionDetails = true
    }

    private func openFocusedSessionInfo(_ destination: SessionInfoDestination) {
        guard focusedSessionInfo == nil else { return }
        dismissComposerKeyboard()
        focusedSessionInfo = destination
    }

    private func askToForkSession() {
        composerFocused = false
        forkPoint = nil
        confirmFork = true
    }

    private func presentSessionMenu(_ page: SessionMenuPage) {
        let keyboardOpen = composerFocused
        dismissComposerKeyboard()
        if keyboardOpen && !WorkspaceDesktopHost.isMac { pendingSessionMenuPage = page }
        else { sessionMenuPage = page }
    }

    private func conversationActions(hasSessionToolStrip: Bool) -> some View {
        Menu {
            #if targetEnvironment(macCatalyst)
            Button("Session details", systemImage: "info.circle", action: openSessionSettings)
                .accessibilityIdentifier("chat-session-details-action")
            #endif
            Button("Reload messages", systemImage: "arrow.clockwise") {
                // Discard the same transient state as leaving/re-entering
                // the session, but do not navigate away or erase its draft.
                // Never discard an unresolved local send or active mutation.
                guard !sending, !queueMutating, !resuming,
                      sendingChatPermissions.isEmpty, sendingRunnerQuestions.isEmpty,
                      !history.turns.contains(where: \.isLocalEcho) else {
                    retryConversationConnection()
                    return
                }
                dismissComposerKeyboard()
                reloadConversation()
            }
                .accessibilityIdentifier("chat-reload-messages")
            if conversation.locked != true {
                Button("Session Note", systemImage: "note.text") {
                    dismissComposerKeyboard()
                    showsNotebook = true
                }
                .accessibilityIdentifier("chat-session-note")
            }
            Button("Copy session title", systemImage: "document.on.document") {
                UIPasteboard.general.string = conversation.displayTitle
            }
            if conversation.locked == false, conversation.builtin != true,
               conversation.id != "agents", !conversation.id.hasPrefix("agents:") {
                Divider()
                Button(conversation.keepRunning.map { $0 ? "Keep Running: on…" : "Keep Running: off…" } ?? "Keep Running…", systemImage: "pin") { presentSessionMenu(.keepRunning) }
                    .accessibilityIdentifier("chat-menu-keep-running")
                Button("Runner: \(conversation.runner ?? "Unknown")", systemImage: "bolt.circle") { presentSessionMenu(.runner) }
                    .accessibilityIdentifier("chat-menu-runner")
                Button("Model: \(conversation.model.flatMap { $0.isEmpty ? nil : $0 } ?? "Default")",
                       systemImage: "brain") { openFocusedSessionInfo(.model) }
                    .accessibilityIdentifier("chat-menu-model")
                Button("Insights", systemImage: "chart.bar") { openFocusedSessionInfo(.insights) }
                    .accessibilityIdentifier("chat-menu-insights")
                Button("Auto-title…", systemImage: "sparkles") { presentSessionMenu(.autoTitle) }
                    .disabled(conversation.titleLocked != false)
                    .accessibilityIdentifier("chat-menu-auto-title")
                Button(conversation.freqEnabled == true ? "Frequent send: on…" : "Frequent send…", systemImage: "clock") { presentSessionMenu(.frequency) }
                    .accessibilityIdentifier("chat-menu-frequent-send")
                Button("Export as Markdown…", systemImage: "doc.text") { presentSessionMenu(.export) }
                    .accessibilityIdentifier("chat-menu-markdown")
                Button("Share read-only…", systemImage: "link") { presentSessionMenu(.share) }
                    .accessibilityIdentifier("chat-menu-share")
                Button("Fork conversation…", systemImage: "arrow.triangle.branch", action: askToForkSession)
                    .disabled(forking)
                    .accessibilityIdentifier("chat-menu-fork")
                Button("Session info…", systemImage: "info.circle") { presentSessionMenu(.info) }
                    .accessibilityIdentifier("chat-menu-info")
                Divider()
                if conversation.running == true {
                    Button("Stop session", systemImage: "power", role: .destructive) {
                        dismissComposerKeyboard()
                        openSessionMaintenance(false)
                    }
                    .accessibilityIdentifier("chat-menu-stop")
                }
                Button("Delete session", systemImage: "trash", role: .destructive) {
                    dismissComposerKeyboard()
                    openSessionMaintenance(true)
                }
                .accessibilityIdentifier("chat-menu-delete")
            }
            if !hasSessionToolStrip {
                Button("Session activity", systemImage: "list.bullet.rectangle") {
                    composerFocused = false
                    panel = .activity
                }
            }
            if !hasSessionToolStrip || pins.ids.isEmpty {
                Button("Pinned messages", systemImage: "pin") {
                    composerFocused = false
                    panel = .pins
                }
            }
        } label: { Label("Conversation actions", systemImage: "ellipsis.circle") }
    }

    private func openInlineArtifact(_ artifact: ChatArtifactReference.Item) {
        let focused = composerFocused
        dismissComposerKeyboard()
        if focused && !WorkspaceDesktopHost.isMac { pendingInlineArtifactReference = artifact }
        else { presentInlineArtifact(artifact) }
    }

    private func presentInlineArtifact(_ artifact: ChatArtifactReference.Item) {
        if WorkspaceDesktopHost.isMac, let openWorkspaceArtifact {
            presentDesktopArtifact(id: artifact.id, title: artifact.label,
                                   dismissIdentifier: "artifact-reference-done", returnToList: false,
                                   via: openWorkspaceArtifact)
        } else { inlineArtifactReference = artifact }
    }

    private func presentDesktopArtifact(id: String, title: String, dismissIdentifier: String,
                                        returnToList: Bool,
                                        via present: (WorkspaceArtifactPresentation) -> Void) {
        guard !desktopArtifactOpen else { return }
        desktopArtifactOpen = true
        composerFocused = false
        present(WorkspaceArtifactPresentation(api: api, sessionID: conversation.id,
            artifactID: id, title: title, dismissIdentifier: dismissIdentifier,
            onDismiss: {
                desktopArtifactOpen = false
                if returnToList { panel = .artifacts }
            }))
    }

    private func showConversationPanel(_ destination: ConversationPanel) {
        if destination == .queue { queueError = nil }
        if WorkspaceDesktopHost.isMac {
            composerFocused = false
            deferredPanel = nil
            panel = destination
            return
        }
        if composerFocused {
            // On Duo the vertical toolbar reflows while the keyboard retracts.
            // Present the sheet after that transition instead of competing with it.
            composerFocused = false
            deferredPanel = destination
        } else if deferredPanel != nil {
            deferredPanel = destination
        } else {
            panel = destination
        }
    }

    @available(iOS 27.1, *)
    private func duoSessionTool(_ title: String, icon: String, count: Int, id: String,
                                panel destination: ConversationPanel) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(title, systemImage: icon) {
                showConversationPanel(destination)
            }
            .badge(count)
            .accessibilityValue(count > 0 ? "\(count)" : "")
            .accessibilityIdentifier(id)
        }
        .axisBehavior(.verticalPreferred)
        // The reply queue is the most relevant status while the keyboard
        // squeezes the outer-screen toolbar down to a single action.
        .visibilityPriority(destination == .queue ? .init(higherThan: .high) : (count > 0 ? .high : .automatic))
    }

    private func composerPanel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            List { content() }
                .navigationTitle(title)
                .toolbar { Button("Done") { panel = nil } }
                .refreshable { await refreshComposerCapsules() }
        }
    }

    @MainActor private func refreshComposerCapsules() async {
        async let status: Void = refreshWorkerAndWatcherCounts()
        await refreshComposerArtifacts()
        await status
    }

    @MainActor private func refreshComposerArtifacts() async {
        if let updated = try? await api.composerArtifacts(conversation.id), !Task.isCancelled {
            artifacts = updated
        }
    }

    @MainActor private func refreshWorkerAndWatcherCounts() async {
        let sid = conversation.id
        // Use the roster's live session-scoped totals when offered. Only
        // older backends need the extra task-list requests.
        if paused { nativeTaskFallback = 0 }
        async let pendingWatchers = conversation.rosterWatchers == nil ? try? api.composerWatchers(sid) : nil
        async let pendingWorkers = try? api.subagents(sid)
        async let pendingNative = !paused && conversation.runningTasks == nil && conversation.runner == "sdk"
            ? try? api.nativeTasks(sid) : nil
        async let pendingBackground = conversation.runningBgTasks == nil ? try? api.backgroundTasks(sid) : nil
        let (updatedWatchers, updatedWorkers, native, background) =
            await (pendingWatchers, pendingWorkers, pendingNative, pendingBackground)
        guard !Task.isCancelled else { return }
        if let updatedWatchers { fetchedWatchers = updatedWatchers }
        if let updatedWorkers {
            activeSubagents = updatedWorkers.filter { WorkerActivityOrder.isActiveSubagent($0.status) }.count
        }
        if let native { nativeTaskFallback = native.filter { WorkerActivityOrder.isRunning($0.status) }.count }
        if let background {
            backgroundTaskFallback = background.filter { WorkerActivityOrder.isActiveBackground($0.status) }.count
        }
    }

    private func lookupTitle(_ target: TranscriptNavigation.Target) -> String {
        switch target {
        case .restore: "Restoring reading position"
        case .pin: "Finding pinned message"
        case .search: "Finding search result"
        case .timeline: "Finding timeline message"
        }
    }

    @MainActor private func reveal(_ target: TranscriptNavigation.Target) async {
        do {
            let id: String
            let restoring: Bool
            switch target {
            case .restore(let row), .pin(let row), .search(let row):
                id = row
                restoring = target == .restore(row)
                // Automatic restoration is an optimization, not a prerequisite
                // for viewing the latest history. Manual pin lookups stay exhaustive.
                let pages = try await history.pagesToReveal(id, pageLimit: restoring ? 6 : .max,
                                                           budget: restoring ? .seconds(2) : nil) {
                    try await api.history(conversation.id, before: $0)
                }
                try Task.checkCancellation()
                guard navigation.target == target else { return }
                for (cursor, page) in pages { history.prepend(page, requested: cursor) }
            case .timeline(let date):
                id = try await locateTimelineMessage(date)
                restoring = false
            }
            // Let the lazy stack register the fetched rows. A send, new
            // lookup or drag during either suspension owns the viewport now.
            await Task.yield()
            try Task.checkCancellation()
            guard navigation.target == target else { return }
            navigation.readHistory()
            readingAnchor = id
            if !restoring { focusedMessage = id }
            transcriptPosition.scrollTo(id: transcriptRowID(id), anchor: restoring ? .top : .center)
        } catch {
            guard !Task.isCancelled, navigation.target == target else { return }
            navigation.cancelLookup()
            switch target {
            case .restore:
                jumpToLatest()
            case .pin:
                actionError = error.localizedDescription
            case .search:
                actionError = "Couldn’t locate this search result in the conversation."
            case .timeline:
                actionError = "Couldn’t locate this timeline entry in chat."
            }
        }
    }

    @MainActor private func locateTimelineMessage(_ date: Date) async throws -> String {
        let matcher = SessionTimelineAnchor()
        var older = history.before
        var seen: Set<String> = []
        var pages: [(String, ChatPage)] = []
        // Use the same bounded event lookback as Web. A cursor is provided
        // by the backend; the displayed date is not an API cursor.
        while let cursor = older, seen.insert(cursor).inserted, pages.count < 120,
              (matcher.date(cursor) ?? history.turns.compactMap { matcher.date($0.timestamp) }.min() ?? .distantFuture) > date {
            let page = try await api.history(conversation.id, before: cursor)
            try Task.checkCancellation()
            pages.append((cursor, page))
            if page.messages.contains(where: { turn in
                if let time = matcher.date(turn.timestamp) { return time <= date }
                return false
            }) { break }
            older = page.hasMore && page.oldestTs != cursor ? page.oldestTs : nil
        }
        try Task.checkCancellation()
        var updated = history
        for (cursor, page) in pages { updated.prepend(page, requested: cursor) }
        guard let match = matcher.choose(updated.turns, near: date) else { throw PinLocationError.missing }
        if pages.count == 120, updated.before != nil,
           let oldest = updated.turns.compactMap({ matcher.date($0.timestamp) }).min(), oldest > date {
            throw PinLocationError.missing
        }
        guard navigation.target == .timeline(date) else { throw CancellationError() }
        history = updated
        return match
    }

    private func revealPin(_ id: String) {
        pendingReveal = .pin(id)
        panel = nil
    }

    @MainActor private func refreshHistory() async throws {
        let latest = try await api.history(conversation.id)
        let pages = try await history.catchUpPages(latest: latest) { cursor in
            try await api.history(conversation.id, before: cursor)
        }
        try Task.checkCancellation()
        var snapshot = history
        let added = pages.flatMap { snapshot.receiveLatest($0) }
        // Select before the first page renders: eager layout must not mount
        // the offscreen image cells of a photo-heavy conversation first.
        if !history.loaded && !canMeasureEntireTranscript(snapshot.turns) { useLazyTranscript = true }
        // A read-only reconnect/receipt poll often yields exactly the
        // transcript already displayed. Do not invalidate an entire native
        // transcript and force text/layout work for an identical snapshot.
        if history != snapshot { history = snapshot }
        initialHistoryError = nil
        if actionError == (api.usesExplicitBridge ? BridgeRoutingError.bridgeUnavailable : BridgeRoutingError.unavailable).localizedDescription {
            let mode = await api.currentRouteMode()
            if mode == "connected" || mode == "bridged" { actionError = nil }
        }
        // An older reply with the same words is not evidence the live turn
        // landed. Only consider canonical events added by this catch-up.
        if livePreview.isOrphaned(snapshot: livePreview.text, among: added) {
            adoptPreviewIfMatched(among: added)
            livePreview.clear()
        }
    }

    @MainActor private func confirmRunning(_ state: SessionControlState) {
        guard state.running, !state.locked else { return }
        normalRunningConfirmed = true
        serverStopped = false
        if resuming {
            resuming = false
            actionError = nil
        }
        streamBusy = state.replying
        onReplyState(state.replying)
    }

    @MainActor private func confirmResumeWhileConnecting() async {
        guard let runner = conversation.runner else { return }
        while resuming && !Task.isCancelled {
            if await api.currentRouteMode() == "connected",
               let state = try? await api.sessionState(conversation.id, runner: runner, timeout: 4),
               !Task.isCancelled, resuming, await api.currentRouteMode() == "connected" {
                guard !Task.isCancelled, resuming, !state.locked else { return }
                if state.running { confirmRunning(state); return }
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    /// Reconnect loop for the SSE feed. A dropped stream is retried
    /// automatically with 2/4/8/16/30s backoff so the user never has to leave
    /// the conversation to see later replies; `Retry now` in the footer just
    /// skips the wait. Each successful (re)connect catches the history up so
    /// events that landed during the gap appear without duplicates.
    private func retryConversationConnection() {
        retryConfiguredRoute = true
        bridgeInteractionRefresh = UUID()
        generation += 1
    }

    @MainActor private func connect() async {
        let requestedNewStart = consumeNewSessionStart()
        if requestedNewStart && supportsComposer {
            resuming = true
            actionError = nil
            if !draft.isEmpty { composerFocused = true }
        }
        // Capture the explicit intent before an independent status read may
        // complete it. A retry/revisit must never start an ended session.
        var canStart = explicitResumeRequested || (requestedNewStart && supportsComposer)
        explicitResumeRequested = false
        if resuming && !canStart { resuming = false }
        let permissionOwner = UUID()
        func resetPermissions() {
            if chatPermissionStreamOwner == permissionOwner {
                chatPermissionStreamOwner = nil
                chatPermissions.removeAll()
            }
        }
        defer { resetPermissions() }
        let runnerOwner = UUID()
        func resetRunnerQuestions() {
            guard runnerQuestionStreamOwner == runnerOwner else { return }
            runnerQuestionStreamOwner = nil
            runnerQuestions.removeAll()
        }
        defer { resetRunnerQuestions() }
        runnerRetry = nil
        streamBusy = nil
        streamReplyPhase = nil
        bridgePolling = false
        bridgeRunningConfirmed = false
        liveConfirmed = false
        if !history.loaded { initialHistoryError = nil }
        if !history.loaded, navigation.target == nil, let readingAnchor {
            navigation.locate(.restore(readingAnchor))
        }
        if canStart {
            // History pagination or iCloud latency must not delay a new
            // start request. The independent history task keeps it readable.
            if !history.loaded { transcriptReloadRequest = UUID() }
        } else {
            do {
                try await refreshHistory()
            } catch {
                if !Task.isCancelled {
                    if !history.loaded { initialHistoryError = error.localizedDescription }
                    else { reconnecting = true }
                }
            }
        }
        guard !Task.isCancelled else { return }
        guard conversation.locked != true, let runner = conversation.runner else {
            initialLifecycleSettled = true
            return
        }
        var attempt = 0
        while !Task.isCancelled {
            let explicit = canStart
            canStart = false
            if attempt > 0 && !history.loaded && !explicit {
                do { try await refreshHistory() }
                catch {
                    guard !Task.isCancelled else { return }
                    initialHistoryError = error.localizedDescription
                }
            }
            do {
                // The Web runner starts on stream open. A retry is not another
                // Resume: read lifecycle state before opening any stream.
                let before = await api.currentRouteMode()
                let isBridgePresentation = !explicit && !paused && (before == "bridged" || before == "cached")
                let state = try await api.sessionState(conversation.id, runner: runner,
                    bridgePresentationOnly: isBridgePresentation)
                try Task.checkCancellation()
                initialLifecycleSettled = true
                let currentRoute = await api.currentRouteMode()
                if currentRoute == "bridged" || currentRoute == "cached" {
                    // Poll canonical history instead of opening or faking a
                    // live SSE feed. Only an actual live direct stream can
                    // expose pending permission/runner approval controls.
                    bridgePolling = true
                    liveConfirmed = false
                    normalRunningConfirmed = false
                    resetPermissions(); resetRunnerQuestions()
                    guard !state.locked, state.running else {
                        bridgeRunningConfirmed = false; serverStopped = true; resuming = false
                        reconnecting = false
                        if explicit { actionError = "Resume requires the normal server connection." }
                        return
                    }
                    bridgeRunningConfirmed = currentRoute == "bridged"; serverStopped = false
                    resuming = false; reconnecting = currentRoute == "cached"; attempt = 0
                    streamBusy = state.replying
                    onReplyState(state.replying)
                    try await refreshHistory()
                    try await Task.sleep(for: .seconds(6))
                    continue
                }
                // If the configured route recovered while a cached state
                // read was in flight, recheck live lifecycle on the next
                // iteration before opening the stream (never auto-Resume).
                if isBridgePresentation && currentRoute == "connected" { continue }
                bridgePolling = false
                bridgeRunningConfirmed = false
                guard !state.locked, state.running || explicit else {
                    if explicit { throw ChatFailure.resume }
                    liveConfirmed = false
                    normalRunningConfirmed = false
                    serverStopped = true
                    reconnecting = false
                    return
                }
                if state.running {
                    confirmRunning(state)
                } else {
                    normalRunningConfirmed = false
                }
                let lines = try await api.liveLines(conversation.id)
                try Task.checkCancellation()
                if explicit && !normalRunningConfirmed {
                    // SSE headers may arrive before runner startup. Allow the
                    // independent read-only confirmation to complete, rather
                    // than treating the first false state as a failed start.
                    while resuming && !normalRunningConfirmed {
                        try await Task.sleep(for: .milliseconds(250))
                        try Task.checkCancellation()
                    }
                    guard normalRunningConfirmed else { throw ChatFailure.resume }
                }
                liveConfirmed = true
                normalRunningConfirmed = true
                serverStopped = false
                resuming = false
                attempt = 0
                reconnecting = false
                streamBusy = nil
                streamReplyPhase = nil
                chatPermissionStreamOwner = permissionOwner
                chatPermissions.removeAll()
                if runner == "pi" {
                    runnerQuestionStreamOwner = runnerOwner
                    runnerQuestions.removeAll()
                    unconfirmedRunnerQuestions.removeAll()
                }
                // Bridge messages that landed while the stream was down.
                do { try await refreshHistory() } catch { /* live feed still up */ }
                for try await line in lines where line.hasPrefix("data:") {
                    try Task.checkCancellation()
                    let bytes = Data(line.dropFirst(5).utf8)
                    let frame = try JSONDecoder().decode(ChatFrame.self, from: bytes)
                    switch frame.type {
                    case "runner_ui_request":
                        if runner == "pi", runnerQuestionStreamOwner == runnerOwner,
                           let question = try? JSONDecoder().decode(RunnerQuestion.self, from: bytes),
                           !question.id.isEmpty, !answeredRunnerQuestions.contains(question.id) {
                            if let index = runnerQuestions.firstIndex(where: { $0.id == question.id }) {
                                runnerQuestions[index] = question
                            } else { runnerQuestions.append(question) }
                        }
                    case "sdk_permission_request":
                        if chatPermissionStreamOwner == permissionOwner,
                           let request = try? JSONDecoder().decode(ChatPermissionRequest.self, from: bytes),
                           !request.id.isEmpty, !request.tool.isEmpty,
                           !submittedChatPermissions.contains(request.id) {
                            chatPermissions.removeAll { $0.id == request.id }
                            chatPermissions.append(request)
                        }
                    case "sdk_busy":
                        streamBusy = frame.busy
                        if let busy = frame.busy { onReplyState(busy) }
                        if frame.busy == false, chatPermissionStreamOwner == permissionOwner {
                            chatPermissions.removeAll()
                        }
                        streamReplyPhase = frame.busy == true ? (frame.phase.flatMap { $0.isEmpty ? nil : $0 } ?? "working") : nil
                        if frame.busy == false { compactPending = false; runnerRetry = nil }
                    case "sdk_retry":
                        if let retry = frame.retry {
                            if retry.isActive {
                                if runnerRetry?.status != retry { runnerRetry = ChatRetryPresentation(retry) }
                            } else {
                                runnerRetry = nil
                                if retry.state == "exhausted" {
                                    actionError = "The runner finished retrying without a response."
                                }
                            }
                        }
                    case "jsonl":
                        let events = frame.events ?? []
                        let added = history.append(events)
                        if adoptPreviewIfMatched(among: added) {
                            livePreview.clear()
                        } else {
                            livePreview.settle(with: added)
                        }
                        if let retry = RunnerRetryStatus.gateway(in: bytes),
                           runnerRetry == nil || runnerRetry?.status.source == "gateway" {
                            if runnerRetry?.status != retry { runnerRetry = ChatRetryPresentation(retry) }
                        } else if runnerRetry?.status.source == "gateway", added.contains(where: {
                            $0.role == "assistant" && $0.hasText
                        }) { runnerRetry = nil }
                    case "sdk_assistant_delta":
                        if let delta = frame.text, !delta.isEmpty {
                            if runnerRetry?.status.source == "gateway" { runnerRetry = nil }
                            if streamBusy != true {
                                streamBusy = true
                                onReplyState(true)
                                streamReplyPhase = "responding"
                            }
                            finishedPreview = nil
                            if livePreview.isEmpty { livePreviewID = "chat-live-" + UUID().uuidString }
                            livePreview.append(delta: delta, model: frame.model)
                        }
                    case "sdk_turn_done":
                        if runnerQuestionStreamOwner == runnerOwner { runnerQuestions.removeAll() }
                        runnerRetry = nil
                        finishedPreview = UUID()
                    case "exit":
                        runnerRetry = nil
                        streamBusy = nil
                        streamReplyPhase = nil
                        liveConfirmed = false
                        normalRunningConfirmed = false
                        serverStopped = true
                        resetPermissions()
                        onReplyState(false)
                        return
                    default:
                        break // heartbeat / unknown lifecycle frames
                    }
                }
                liveConfirmed = false
                resetPermissions()
                resetRunnerQuestions()
            } catch {
                if Task.isCancelled { return }
                initialLifecycleSettled = true
                liveConfirmed = false
                bridgeRunningConfirmed = false
                if explicit && resuming {
                    resuming = false
                    liveConfirmed = false
                    normalRunningConfirmed = false
                    serverStopped = true
                    actionError = "Could not resume the session. Try again."
                    return
                }
                resetPermissions()
                resetRunnerQuestions()
            }
            if Task.isCancelled { break }
            attempt += 1
            let delay = min(30, 1 << min(attempt, 5))
            reconnecting = true
            try? await Task.sleep(for: .seconds(Double(delay)))
        }
    }

    /// Stream frames keep arriving while we look for a delayed canonical
    /// turn. Never hide preview text just because a timer or status expired.
    @MainActor private func reconcilePreview() async {
        let snapshot = livePreview.text
        if snapshot.isEmpty {
            try? await refreshHistory()
            return
        }
        for delay in [350, 850, 1_600] {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard !Task.isCancelled, livePreview.text == snapshot else { return }
            try? await refreshHistory()
        }
    }

    @MainActor private func older() async {
        guard !fetchingOlder, bufferedOlder == nil, navigation.target == nil,
              let cursor = history.before else { return }
        fetchingOlder = true
        defer { fetchingOlder = false }
        do {
            let first = try await api.history(conversation.id, before: cursor)
            let page = try await first.throughVisibleRow(before: cursor, excluding: Set(history.turns.map(\.id))) {
                try await api.history(conversation.id, before: $0)
            }
            try Task.checkCancellation()
            guard olderRequest != nil, navigation.target == nil, history.before == cursor else { return }
            bufferedOlder = (cursor, page)
            applyBufferedHistoryIfAtTop()
            actionError = nil
        } catch {
            if !Task.isCancelled { actionError = error.localizedDescription }
        }
    }

    @MainActor private func applyBufferedHistoryIfAtTop() {
        guard let bufferedOlder else { return }
        guard history.before == bufferedOlder.cursor else {
            self.bufferedOlder = nil
            return
        }
        // Never rebase the viewport under a moving finger or interrupt a fling.
        // If the request came back after the reader left the top, keep its page
        // ready and insert it the next time they stop at the old top.
        guard scenePhase == .active, sceneViewport.suspended == nil,
              historyIdle, (historyAtTop || history.turns.isEmpty), navigation.target == nil else { return }
        self.bufferedOlder = nil
        let anchor = history.turns.first?.id
        var insertion = Transaction(animation: nil)
        insertion.disablesAnimations = true
        withTransaction(insertion) {
            let oldCount = history.turns.count
            history.prepend(bufferedOlder.page, requested: bufferedOlder.cursor)
            if let anchor, history.turns.count > oldCount {
                // The old thumb is invalid while content length and offset are
                // being updated in separate layout steps. Show the real native
                // indicator again after the single unanimated rebase.
                navigation.readHistory()
                suppressHistoryIndicator = true
                readingAnchor = anchor
                transcriptPosition.scrollTo(id: transcriptRowID(anchor), anchor: .top)
            } else if anchor == nil, !history.turns.isEmpty {
                transcriptPosition.scrollTo(id: Self.transcriptEnd, anchor: .bottom)
            }
        }
    }

    private var busyForkPoint: String? {
        guard turnBusy, conversation.locked != true,
              (messageForkCapability ?? ["sdk", "codex", "claude", "happy"].contains(conversation.runner ?? "")) else { return nil }
        return history.turns.reversed().compactMap(\.uuid).first(where: { !$0.isEmpty })
    }

    @MainActor private func forkBusyComposerDraft() async {
        guard !paused, !resuming, !sending, !queueMutating, busyForkPoint != nil else { return }
        let submittedDraft = draft
        let submittedFiles = draftFiles
        do {
            let mention = try ComposerMentionMessage.parse(submittedDraft)
            guard mention.sessionID == nil, mention.artifactIDs.isEmpty else {
                actionError = "Use the message send action for @ references, rather than branching again."
                return
            }
        } catch { actionError = error.localizedDescription; return }
        let text = submittedDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = ((text.isEmpty ? [] : [text]) + submittedFiles.map(\.reference)).joined(separator: "\n")
        guard !prompt.isEmpty else { return }
        sending = true
        actionError = nil
        defer { sending = false }
        var didSubmit = false
        do {
            // A streamed event may still be provisional. Pin the fork to a
            // durable server message so the backend never copies a torn turn.
            let recent = try await api.history(conversation.id)
            guard let point = recent.messages.reversed().first(where: { $0.visible && !($0.uuid ?? "").isEmpty })?.uuid else {
                actionError = "No saved fork point yet. You can add the draft to the queue."
                return
            }
            didSubmit = true
            let worker = try await api.spawnMessageFork(conversation.id, through: point, prompt: prompt, ask: false)
            if draft == submittedDraft {
                draft = ""
                draftSelection = NSRange(location: 0, length: 0)
                confirmedSend = ConfirmedChatSend(submitted: submittedDraft)
                composerExpanded = false
            }
            let submittedIDs = Set(submittedFiles.map(\.id))
            draftFiles.removeAll { submittedIDs.contains($0.id) }
            composerFocused = false
            messageFork = MessageForkRoute(mode: .subagent, messageID: point, preview: "", existingWorker: worker)
            await refreshComposerCapsules()
        } catch {
            if didSubmit && TaskManagerAPI.sendResultIsUncertain(error) {
                actionError = "Subagent creation not confirmed. Check Workers before trying again. Your draft is still here."
                await refreshComposerCapsules()
            } else {
                actionError = "Could not fork draft: " + error.localizedDescription
            }
        }
    }

    @MainActor private func forkMentionSelf(submitted: String, carried: String) async {
        guard !paused, !resuming, !sending, !queueMutating, !forking, submitted == draft else { return }
        guard draftFiles.isEmpty else { actionError = ComposerMentionError.attachments.localizedDescription; return }
        forking = true
        sending = true
        defer { forking = false; sending = false }
        do {
            let branch = try await api.forkMention(conversation.id)
            // Preserve any text typed while creating the branch, and consume
            // the source draft only once the server verifies the new identity.
            if draft == submitted {
                draft = ""
                draftSelection = NSRange(location: 0, length: 0)
                confirmedSend = ConfirmedChatSend(submitted: submitted)
                composerExpanded = false
            }
            actionError = nil
            openMentionFork(branch, carried)
        } catch { actionError = error.localizedDescription }
    }

    @MainActor private func sendMentionToWorker(_ target: String, submitted: String, prompt: String) async {
        guard draftFiles.isEmpty else { actionError = ComposerMentionError.attachments.localizedDescription; return }
        guard let source = mentionSessions.first(where: { $0.id == target && $0.locked != true && $0.builtin != true }) else {
            actionError = ComposerMentionError.unsupportedSource.localizedDescription
            return
        }
        sending = true
        defer { sending = false }
        do {
            _ = try await api.spawnMention(conversation.id, source: source.id, prompt: prompt)
            if draft == submitted {
                draft = ""
                draftSelection = NSRange(location: 0, length: 0)
                confirmedSend = ConfirmedChatSend(submitted: submitted)
                composerExpanded = false
            }
            actionError = nil
            await refreshComposerCapsules()
        } catch {
            actionError = error.localizedDescription
            // Read-only refresh reconciles a possibly-created worker. No
            // automatic retry or optimistic transcript echo for this action.
            await refreshComposerCapsules()
        }
    }

    @MainActor private func send() async {
        guard !paused, !resuming, !sending, !queueMutating, !forking else { return }
        let submittedDraft = draft
        let sentFiles = draftFiles
        let mention: ComposerMentionMessage
        do { mention = try ComposerMentionMessage.parse(submittedDraft) }
        catch { actionError = error.localizedDescription; return }
        if let target = mention.sessionID {
            if target == conversation.id { await forkMentionSelf(submitted: submittedDraft, carried: mention.text) }
            else { await sendMentionToWorker(target, submitted: submittedDraft, prompt: mention.text) }
            return
        }
        if let first = mention.text.split(whereSeparator: { $0.isWhitespace }).first,
           SlashOption.requiresControl(String(first), runner: conversation.runner) {
            actionError = ["/model", "/compact"].contains(first.lowercased())
                ? "Open Session settings to confirm this change."
                : "This command requires a dedicated control on the desktop."
            return
        }
        let written = mention.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = (written.isEmpty ? [] : [mention.text]) + sentFiles.map(\.reference)
        let wireText = payload.joined(separator: "\n")
        guard !wireText.isEmpty else { return }
        sending = true
        defer { sending = false }
        var context = ""
        if !mention.artifactIDs.isEmpty {
            do {
                context = try await api.verifiedMentionArtifacts(conversation.id, ids: mention.artifactIDs)
            } catch { actionError = error.localizedDescription; return }
            guard !Task.isCancelled else { return }
        }
        // The regular/queued send uses the same verified context and never
        // emits raw @ tokens to the agent as a substitute for reference data.
        let queuedSend = turnBusy || (queue?.count ?? 0) > 0
        guard !queuedSend || queue != nil else { return }
        let decorated = context + wireText
        let message = canChooseMode ? composerMode.encode(decorated) : decorated
        let sentIDs = Set(sentFiles.map(\.id))
        func clearSubmitted() {
            if draft == submittedDraft {
                draft = ""
                draftSelection = NSRange(location: 0, length: 0)
                confirmedSend = ConfirmedChatSend(submitted: submittedDraft)
                composerExpanded = false
            }
            draftFiles.removeAll { sentIDs.contains($0.id) }
        }
        if queuedSend {
            queueRevision += 1
            let previousCount = queue?.queue.filter { $0 == message }.count ?? 0
            do {
                queue = try await api.enqueue(message, in: conversation.id)
                clearSubmitted()
                actionError = nil
            } catch {
                if TaskManagerAPI.sendResultIsUncertain(error) {
                    if let observed = try? await api.composerQueue(conversation.id) {
                        queue = observed
                        if observed.queue.filter({ $0 == message }).count > previousCount {
                            clearSubmitted()
                            actionError = nil
                            return
                        }
                    }
                    actionError = "Queue update not confirmed. Check Queue before sending again."
                } else {
                    actionError = "Could not queue message: " + error.localizedDescription
                }
            }
            return // Not a transcript bubble until the runner actually sends it.
        }
        let clientID = UUID().uuidString
        // Optimistic echo: the bubble is on screen before the round-trip.
        history.appendPending(message, clientID: clientID)
        clearSubmitted()
        jumpToLatest()
        // Make sure the live stream is up so the reply streams back in-session.
        if reconnecting { generation += 1 }
        await deliverExistingEcho(clientID: clientID, text: message)
    }

    @MainActor private func deliverExistingEcho(clientID: String, text: String) async {
        do {
            try await api.send(text, to: conversation.id)
            uncertainOutgoing.remove(clientID)
            actionError = nil
            history.markAccepted(clientID)
            // Acknowledged is not the same as canonical, but must no longer
            // show Sending. Reconciliation is read-only and asynchronous.
            receiptRefreshRevision += 1
        } catch {
            if TaskManagerAPI.sendResultIsUncertain(error) {
                // A timed-out response can conceal a successful POST. First
                // let the live feed and read-only history reconcile the echo.
                for delay in [0, 400, 1000] {
                    if delay > 0 {
                        do { try await Task.sleep(for: .milliseconds(delay)) } catch { break }
                    }
                    if !history.containsLocal(clientID) { return }
                    try? await refreshHistory()
                    if !history.containsLocal(clientID) { return }
                }
                uncertainOutgoing.insert(clientID)
                history.markFailed(clientID, reason: "Delivery not confirmed.")
            } else {
                uncertainOutgoing.remove(clientID)
                history.markFailed(clientID, reason: error.localizedDescription)
            }
        }
    }

    @MainActor private func retrySend(clientID: String, text: String, confirmedRisk: Bool = false) async {
        guard !paused, !resuming else {
            actionError = "Resume the session before retrying."
            return
        }
        guard !sending, history.containsLocal(clientID) else { return }
        sending = true
        defer { sending = false }
        // If an echo arrived between tapping Retry and this request, do not
        // submit the same message again. Identity-first reconciliation is
        // shared with live feeds so historical replays cannot claim this row.
        try? await refreshHistory()
        guard history.containsLocal(clientID) else { return }
        if uncertainOutgoing.contains(clientID), !confirmedRisk {
            retryConfirmation = PendingRetry(id: clientID, text: text)
            return
        }
        guard let runner = conversation.runner else { return }
        do {
            let state = try await api.sessionState(conversation.id, runner: runner)
            guard state.running, !state.locked else {
                actionError = state.locked ? "This conversation is locked." : "Resume the session before retrying."
                return
            }
            guard !state.replying, !turnBusy, (queue?.count ?? 0) == 0 else {
                actionError = "Wait for the current reply and queue to finish before retrying."
                return
            }
        } catch {
            actionError = error.localizedDescription
            return
        }
        guard history.containsLocal(clientID) else { return }
        history.markSending(clientID)
        jumpToLatest()
        if reconnecting { generation += 1 }
        await deliverExistingEcho(clientID: clientID, text: text)
    }
}

struct ChatSendButton: View {
    let action: () -> Void

    var body: some View {
        if #available(iOS 26.0, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    private var button: some View {
        Button("Send", systemImage: "arrow.up", action: action)
            .accessibilityIdentifier("chat-send")
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .frame(minWidth: 44, minHeight: 44)
    }
}

#if DEBUG
/// A test-only accessibility probe exposes the native extent that determines
/// scrollbar thumb size. It does not affect content layout.
private struct TranscriptExtentTestProbe: ViewModifier {
    @State private var height: Int = 0
    @State private var offset: Int = 0

    func body(content: Content) -> some View {
        if ProcessInfo.processInfo.environment["TM_UI_TRANSCRIPT_EXTENT"] == "1" {
            content
                .onScrollGeometryChange(for: Int.self) { Int($0.contentSize.height.rounded()) } action: { _, next in
                    height = next
                }
                .onScrollGeometryChange(for: Int.self) {
                    Int(($0.contentOffset.y + $0.contentInsets.top).rounded())
                } action: { _, next in
                    offset = next
                }
                .overlay(alignment: .topLeading) {
                    HStack {
                        Text(String(height)).accessibilityIdentifier("chat-scroll-extent")
                        Text(String(offset)).accessibilityIdentifier("chat-scroll-offset")
                    }
                    .font(.caption2)
                    .allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}
#endif
