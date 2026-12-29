import SwiftUI

struct WorkspaceView: View {
    @Environment(\.workspacePanePalette) private var palette
    let api: TaskManagerAPI?
    let fixedKind: WorkItem.Kind?
    let embedded: Bool
    private let homeTodoTarget: WorkItem.ID?
    let openSettings: () -> Void
    let openLinkedSession: ((String) -> Void)?
    @Binding var requestedEntity: WorkspaceNotificationNavigation?
    @State private var notificationOpenError = false

    @Environment(\.isWideWorkspace) private var isWideWorkspace
    @State private var kind: WorkItem.Kind
    @State private var embeddedDetail: WorkItem.ID?
    @State private var homeTodoLoadedID: WorkItem.ID?
    @State private var homeTodoFailure: String?
    @State private var homeTodoAttempt = 0
    @State private var query = ""
    @State private var showsArchivedTasks = false
    @State private var bulkSelecting = false
    @State private var bulkSelection: [WorkItem] = []
    @State private var bulkConfirming = false
    @State private var bulkRunning = false
    @State private var bulkResults: [TaskManagerAPI.BulkTaskArchiveResult] = []
    @State private var bulkUncertain: Set<WorkItem.ID> = []
    @State private var showsBulkResults = false
    @State private var checkingBulkStatuses: Set<WorkItem.ID> = []
    @State private var bulkCheckError: String?
    @State private var selection: WorkItem.ID?
    @State private var preferredColumn = NavigationSplitViewColumn.sidebar
    @State private var cache: [WorkItem.ID: WorkItem] = [:]
    @State private var rows: [WorkItem] = []
    @State private var locallyDeleted: [WorkItem.ID: Date] = [:]
    @State private var loading = false
    @State private var lastLoad = UUID()
    @State private var listError: String?
    @State private var bridgeCached = false
    @State private var todoDraft = TodoDraft()
    @State private var showingNewTodo = false
    @State private var showingTodoSettings = false
    @State private var demo = DemoWorkspace()

    init(api: TaskManagerAPI?, kind: WorkItem.Kind? = nil, embedded: Bool = false,
         requestedEntity: Binding<WorkspaceNotificationNavigation?> = .constant(nil),
         homeTodoID: String? = nil,
         openLinkedSession: ((String) -> Void)? = nil,
         openSettings: @escaping () -> Void) {
        self.api = api
        fixedKind = kind
        self.embedded = embedded
        let target = embedded && kind == .todos
            ? homeTodoID.map { WorkItem.ID(kind: .todos, value: $0) } : nil
        homeTodoTarget = target
        _embeddedDetail = State(initialValue: target)
        self.openSettings = openSettings
        self.openLinkedSession = openLinkedSession
        _requestedEntity = requestedEntity
        _kind = State(initialValue: kind ?? .tasks)
    }

    private enum RowGroup: CaseIterable {
        case active, queued, done, closed

        init(status: String) {
            switch status {
            case "running", "working", "waiting_user", "paused", "blocked": self = .active
            case "done", "success", "completed": self = .done
            case "failed", "error", "cancelled", "canceled", "skipped", "archived": self = .closed
            default: self = .queued
            }
        }

        var title: String {
            switch self {
            case .active: "In progress"
            case .queued: "To do"
            case .done: "Completed"
            case .closed: "Closed"
            }
        }
    }

    private var groups: [RowGroup: [WorkItem]] {
        var visibleRows = rows.filter { $0.id.kind == kind }
        // A direct Home link can address a Todo beyond the current list window.
        // Only display its actual fetched record, and remain faithful to searches.
        if let id = homeTodoTarget, homeTodoLoadedID == id, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let item = cache[id], !visibleRows.contains(where: { $0.id == id }) {
            visibleRows.append(item)
        }
        return Dictionary(grouping: visibleRows) { RowGroup(status: $0.status) }
    }

    private struct ListRequest: Equatable {
        let kind: WorkItem.Kind
        let query: String
        let archivedOnly: Bool
    }

    private struct HomeTodoRequest: Equatable {
        let id: WorkItem.ID
        let attempt: Int
    }

    private var homeTodoRequest: HomeTodoRequest? {
        homeTodoTarget.map { HomeTodoRequest(id: $0, attempt: homeTodoAttempt) }
    }

    private var listRequest: ListRequest {
        ListRequest(kind: kind, query: query.trimmingCharacters(in: .whitespacesAndNewlines),
                    archivedOnly: kind == .tasks && showsArchivedTasks)
    }

    var body: some View {
        Group {
            if embedded {
                ModuleSplitViewport { layout in
                    if layout.split {
                        layout.columns {
                            itemList(splitEmbedded: true)
                        } detail: {
                            // The selected item's own title is the detail heading.
                            // Avoid a second full-width title bar inside More.
                            homeAwareTodoDetail(embeddedDetail, embeddedInWidePane: true)
                                .id(embeddedDetail)
                                .accessibilityIdentifier(layout.book ? "todos-book-detail" : "todos-split-detail")
                        }
                        .navigationTitle(kind.title)
                    } else if let target = homeTodoTarget {
                        // Home already pushed this page. Present the selected
                        // detail directly, so one Back returns to Home.
                        homeAwareTodoDetail(embeddedDetail ?? target)
                            .id(embeddedDetail ?? target)
                    } else {
                        itemList(splitEmbedded: false)
                            .navigationDestination(item: $embeddedDetail) { detail($0) }
                            .navigationTitle(kind.title)
                    }
                }
            } else if fixedKind == .tasks {
                ModuleSplitViewport { layout in
                    if layout.split {
                        NavigationStack {
                            layout.columns {
                                itemList(splitEmbedded: false, splitTasks: true)
                            } detail: {
                                detail(selection, embeddedInWidePane: true)
                                    .accessibilityIdentifier(layout.book ? "tasks-book-detail" : "tasks-split-detail")
                            }
                            .navigationTitle(kind.title)
                            .navigationBarTitleDisplayMode(.inline)
                        }
                    } else {
                        nativeWorkspaceNavigation
                    }
                }
            } else {
                nativeWorkspaceNavigation
            }
        }
        .task(id: homeTodoRequest) {
            guard let request = homeTodoRequest else { return }
            if homeTodoLoadedID == request.id { return }
            await loadHomeTodo(request)
        }
        .task(id: requestedEntity?.id) {
            guard fixedKind == .tasks, let api, let request = requestedEntity,
                  case .task(let value) = request.destination else { return }
            let id = WorkItem.ID(kind: .tasks, value: value)
            do {
                let item: WorkItem
                if let cached = cache[id] { item = cached }
                else { item = try await api.detail(id) }
                try Task.checkCancellation()
                guard requestedEntity?.id == request.id, item.id == id else { return }
                cache[id] = item
                showsArchivedTasks = item.archived == true
                query = ""
                selection = id
                preferredColumn = .detail
                requestedEntity = nil
            } catch {
                guard !Task.isCancelled, requestedEntity?.id == request.id else { return }
                requestedEntity = nil
                notificationOpenError = true
            }
        }
        .alert("Couldn’t open linked task", isPresented: $notificationOpenError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The task may no longer exist or be reachable on this server.")
        }
        .task(id: listRequest) {
            let request = listRequest
            if !request.query.isEmpty {
                do {
                    try await Task.sleep(for: .milliseconds(300))
                } catch { return }
            }
            await reload(request)
        }
        .modifier(BridgeCacheModeMonitor(api: api, cached: $bridgeCached))
        .modifier(BridgeVisibleRefresh(api: api, interval: 24, resources: [kind == .tasks ? "tasks" : "todos"]) {
            await reload(listRequest)
        })
        .sheet(isPresented: $showingNewTodo) {
            NewTodoView(isDemo: api == nil, draft: $todoDraft, save: create)
                .modifier(WorkspaceSearchHost())
        }
        .sheet(isPresented: $showingTodoSettings) {
            if let api { TodoConcurrencyView(api: api) }
        }
        .confirmationDialog(showsArchivedTasks ? "Restore selected tasks?" : "Archive selected tasks?",
                            isPresented: $bulkConfirming, titleVisibility: .visible) {
            Button(showsArchivedTasks ? "Restore" : "Archive") {
                let selected = bulkSelection
                let target = !showsArchivedTasks
                Task { await executeBulkArchive(selected, target: target) }
            }
            .accessibilityIdentifier("tasks-bulk-confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Change \(bulkSelection.count) selected records? Only unchanged terminal records are eligible. The action changes archive visibility; it does not stop workers or delete records. Each result is checked separately.")
        }
        .sheet(isPresented: $showsBulkResults) { bulkResultsSheet }

    }

    private var nativeWorkspaceNavigation: some View {
        NavigationSplitView(preferredCompactColumn: $preferredColumn) {
            itemList(splitEmbedded: false)
        } detail: {
            detail(selection)
        }
    }

    @ViewBuilder private func homeAwareTodoDetail(_ id: WorkItem.ID?, embeddedInWidePane: Bool = false) -> some View {
        if let id, id == homeTodoTarget, homeTodoLoadedID != id {
            Group {
                if let homeTodoFailure {
                    ContentUnavailableView {
                        Label("Couldn’t open Todo", systemImage: "checklist")
                    } description: {
                        Text(homeTodoFailure)
                    } actions: {
                        Button("Retry") { homeTodoAttempt += 1 }
                            .accessibilityIdentifier("home-todo-retry")
                    }
                    .accessibilityIdentifier("home-todo-open-error")
                } else {
                    ProgressView("Loading Todo…")
                        .accessibilityIdentifier("home-todo-loading")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(WorkInspectorCanvas(enabled: embeddedInWidePane || isWideWorkspace, isList: false))
            .navigationTitle("Todo")
        } else {
            detail(id, embeddedInWidePane: embeddedInWidePane)
        }
    }

    @MainActor private func loadHomeTodo(_ request: HomeTodoRequest) async {
        homeTodoFailure = nil
        do {
            let item: WorkItem
            if let api {
                item = try await api.detail(request.id)
            } else if let target = demo.items(.todos, search: "").first(where: { $0.id == request.id }) {
                item = target
            } else {
                throw TaskManagerAPI.Failure.invalidResponse
            }
            try Task.checkCancellation()
            guard homeTodoRequest == request else { return }
            guard item.id == request.id else { throw TaskManagerAPI.Failure.invalidResponse }
            cache[request.id] = item
            homeTodoLoadedID = request.id
        } catch {
            guard !Task.isCancelled, homeTodoRequest == request else { return }
            homeTodoFailure = "This Todo could not be loaded. It may no longer exist or the server may be unavailable."
        }
    }

    @ViewBuilder private func detail(_ id: WorkItem.ID?, embeddedInWidePane: Bool = false) -> some View {
        if let id, let item = cache[id] {
            WorkDetail(
                summary: item,
                api: api,
                initialLogs: api == nil ? demo.logs(for: id) : [],
                embeddedInWidePane: embeddedInWidePane,
                openLinkedSession: openLinkedSession,
                markDone: { try await markDone(id) },
                onTodoChanged: { updated in
                    cache[updated.id] = updated
                    if let index = rows.firstIndex(where: { $0.id == updated.id }) { rows[index] = updated }
                    await reload(listRequest)
                },
                onTaskArchiveChanged: { updated in
                    cache[updated.id] = updated
                    if let index = rows.firstIndex(where: { $0.id == updated.id }) {
                        if updated.archived == listRequest.archivedOnly { rows[index] = updated }
                        else { rows.remove(at: index) }
                    }
                    await reload(listRequest)
                },
                onDeleted: {
                    locallyDeleted[id] = item.updated
                    lastLoad = UUID()
                    cache[id] = nil
                    rows.removeAll { $0.id == id }
                    if selection == id { selection = nil; preferredColumn = .sidebar }
                    if embeddedDetail == id { embeddedDetail = nil }
                    await reload(listRequest)
                }
            )
            .id(id)
        } else {
            ContentUnavailableView(kind == .tasks ? "Select a task" : "Select a todo",
                                   systemImage: kind.icon,
                                   description: Text(kind == .tasks
                                        ? "Progress, updates, and recent logs appear here."
                                        : "The brief, plan, and completion action appear here."))
                .modifier(WorkInspectorCanvas(enabled: embeddedInWidePane || isWideWorkspace, isList: false))
        }
    }

    private func itemList(splitEmbedded: Bool, splitTasks: Bool = false) -> some View {
        let usesBottomSearch = splitTasks || splitEmbedded
        let inlineSearch = usesBottomSearch || (!embedded && isWideWorkspace)
        let searchPrompt = kind == .tasks ? "Find a task" : "Find a todo"
        let searchID = kind == .tasks ? "task-sidebar-search" : "todo-sidebar-search"
        let groups = groups
        let ownsBackground = inlineSearch || fixedKind == nil
        return VStack(spacing: 0) {
            if inlineSearch && !usesBottomSearch {
                WorkspaceDirectorySearch(query: $query, prompt: searchPrompt, identifier: searchID)
            }
            if fixedKind == nil {
                Picker("View", selection: $kind) {
                    ForEach(WorkItem.Kind.allCases) { kind in
                        Label(kind.title, systemImage: kind.icon).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .padding()
                .onChange(of: kind) { _, _ in
                    selection = nil
                    clearBulkSelection()
                    preferredColumn = .sidebar
                    rows = []
                    listError = nil
                }
            }

            if bulkSelecting { bulkSelectionBar }

            List(selection: embedded || splitTasks || bulkSelecting ? nil : $selection) {
                if bridgeCached { BridgeCachedListNotice().modifier(WorkDirectoryRowSurface(enabled: usesBottomSearch)) }
                if listRequest.archivedOnly {
                    Label("Archived tasks", systemImage: "archivebox.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("tasks-archive-scope")
                        .modifier(WorkDirectoryRowSurface(enabled: usesBottomSearch))
                }
                if api == nil {
                    Label("Demo workspace", systemImage: "sparkles")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .modifier(WorkDirectoryRowSurface(enabled: usesBottomSearch))
                }
                if let listError {
                    Section {
                        Label(listError, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                        Button("Try Again") { Task { await reload(listRequest) } }
                    }
                    .modifier(WorkDirectoryRowSurface(enabled: usesBottomSearch))
                }
                ForEach(RowGroup.allCases.indices, id: \.self) { index in
                    let group = RowGroup.allCases[index]
                    if let groupItems = groups[group], !groupItems.isEmpty {
                        WorkspaceDirectorySection(plainOnCatalyst: usesBottomSearch) {
                            ForEach(groupItems) { item in
                                workRow(item, splitEmbedded: splitEmbedded, splitTasks: splitTasks)
                            }
                        } header: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                if splitTasks {
                                    Circle().fill(groupTint(group)).frame(width: 6, height: 6)
                                        .accessibilityHidden(true)
                                }
                                Text(group.title)
                                Text(groupItems.count.formatted()).font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary).accessibilityHidden(true)
                            }
                            .accessibilityAddTraits(.isHeader)
                        }
                        .modifier(WorkDirectoryRowSurface(enabled: usesBottomSearch))
                    }
                }
            }
            .modifier(WorkDirectoryListStyle(split: usesBottomSearch, splitTasks: splitTasks))
            .scrollContentBackground(ownsBackground ? .hidden : .automatic)
            .accessibilityIdentifier(splitTasks ? "tasks-split-list" : splitEmbedded ? "todos-split-list" : "workspace-items-list")
            .overlay {
                if groups.isEmpty, listError == nil {
                    if loading {
                        ProgressView("Loading…")
                    } else if api != nil || !query.isEmpty {
                        ContentUnavailableView(
                            query.isEmpty
                                ? (listRequest.archivedOnly ? "No archived tasks" : "No \(kind.title)") : "No Results",
                            systemImage: query.isEmpty ? (listRequest.archivedOnly ? "archivebox" : kind.icon) : "magnifyingglass"
                        )
                    }
                }
            }
            .workspaceBottomSearch(query: $query, prompt: searchPrompt, id: searchID, enabled: usesBottomSearch)
            .refreshable { await reload(listRequest) }
        }
        .background {
            if ownsBackground { WorkspacePaneSurface(inlineSearch ? palette.directory : palette.grouped).ignoresSafeArea(.container) }
        }
        .toolbarBackgroundVisibility(ownsBackground ? .hidden : .automatic, for: .navigationBar)
        .navigationTitle(kind.title)
        .modifier(WorkspaceNativeSearch(query: $query, enabled: !inlineSearch))
        .onChange(of: query) { _, _ in
            if bulkSelecting && !bulkRunning { bulkSelection.removeAll() }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if kind == .tasks, api != nil, !bulkSelecting {
                    Button("Select", systemImage: "checkmark.circle") {
                        bulkSelection.removeAll()
                        bulkSelecting = true
                    }
                    .disabled(bulkRunning)
                    .accessibilityIdentifier("tasks-bulk-select")
                }
                if kind == .todos {
                    if api != nil {
                        Button("Todo Settings", systemImage: "gearshape") { showingTodoSettings = true }
                            .accessibilityIdentifier("todo-settings")
                    }
                    Button("New Todo", systemImage: "plus") { showingNewTodo = true }
                }
                // Catalyst maps secondaryAction to title-bar positions rather
                // than iPad's overflow menu. Keep the same actions grouped with
                // primary controls at the trailing edge in a native Menu.
                if WorkspaceDesktopHost.isCatalyst && hasWorkSecondaryActions {
                    Menu {
                        workSecondaryActions
                    } label: {
                        Label("More", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    }
                    .accessibilityIdentifier("work-toolbar-more")
                }
            }
            if !WorkspaceDesktopHost.isCatalyst {
                ToolbarItem(placement: .secondaryAction) {
                    workSecondaryActions
                }
            }
        }
    }

    private var hasWorkSecondaryActions: Bool {
        (kind == .tasks && api != nil) || !embedded
    }

    @ViewBuilder private var workSecondaryActions: some View {
        if kind == .tasks, api != nil {
            if !bulkResults.isEmpty {
                Button("Last archive results", systemImage: "list.bullet.rectangle") {
                    showsBulkResults = true
                }
                .disabled(bulkRunning)
                .accessibilityIdentifier("tasks-bulk-last-results")
            }
            Button(showsArchivedTasks ? "Show main list" : "Show archived tasks",
                   systemImage: showsArchivedTasks ? "tray" : "archivebox") {
                selection = nil
                embeddedDetail = nil
                clearBulkSelection()
                preferredColumn = .sidebar
                rows = []
                listError = nil
                showsArchivedTasks.toggle()
            }
            .disabled(bulkRunning)
            .accessibilityIdentifier("tasks-toggle-archive")
        }
        if !embedded {
            Button("Connection Settings", systemImage: "link", action: openSettings)
        }
    }

    private func groupTint(_ group: RowGroup) -> Color {
        switch group {
        case .active: .accentColor
        case .queued: .secondary
        case .done: .green
        case .closed: .orange
        }
    }

    @ViewBuilder private func workRow(_ item: WorkItem, splitEmbedded: Bool, splitTasks: Bool) -> some View {
        if kind == .tasks && bulkSelecting {
            let chosen = bulkSelection.contains { $0.id == item.id }
            let eligible = TaskManagerAPI.mayBulkArchive(item, target: !showsArchivedTasks)
                && !bulkUncertain.contains(item.id)
            Button {
                if let index = bulkSelection.firstIndex(where: { $0.id == item.id }) {
                    bulkSelection.remove(at: index)
                } else if eligible && bulkSelection.count < TaskManagerAPI.bulkTaskArchiveLimit {
                    // Preserve the selected version rather than silently
                    // accepting a changed row on subsequent list refresh.
                    bulkSelection.append(item)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                        .accessibilityHidden(true)
                    WorkRow(item: item)
                }
                .contentShape(Rectangle())
                .padding(.horizontal, splitTasks ? 8 : 0)
            }
            .buttonStyle(.plain)
            .workspaceSplitDirectoryRow(splitTasks)
            .disabled(bulkRunning || (!chosen && (!eligible || bulkSelection.count >= TaskManagerAPI.bulkTaskArchiveLimit)))
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityValue(chosen ? "Selected" : eligible ? "Not selected" : "Not eligible")
            .accessibilityIdentifier("workspace-bulk-item-" + item.id.value)
        } else if splitTasks {
            let active = selection == item.id
            // An explicit button leaves just our one capsule, instead of
            // stacking the system's grey List selection beneath it.
            Button {
                selection = item.id
                preferredColumn = .detail
            } label: {
                WorkRow(item: item)
                    .padding(.horizontal, 8)
                    .workspaceDirectorySelection(active)
            }
            .buttonStyle(.plain)
            .workspaceSplitDirectoryRow()
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("workspace-item-" + item.id.value)
        } else if embedded {
            let active = splitEmbedded && embeddedDetail == item.id
            Button {
                embeddedDetail = item.id
            } label: {
                HStack(spacing: 9) {
                    WorkRow(item: item)
                    if !splitEmbedded {
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, splitEmbedded ? 8 : 0)
                .workspaceDirectorySelection(active)
            }
            .buttonStyle(.plain)
            .workspaceSplitDirectoryRow(splitEmbedded)
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("workspace-item-" + item.id.value)
        } else {
            NavigationLink(value: item.id) {
                WorkRow(item: item, selected: isWideWorkspace && selection == item.id)
            }
            .accessibilityIdentifier("workspace-item-" + item.id.value)
        }
    }

    private var bulkSelectionBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Cancel") { clearBulkSelection() }
                    .disabled(bulkRunning)
                Spacer()
                Text("\(bulkSelection.count) selected")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("tasks-bulk-count")
                Spacer()
                if bulkRunning {
                    ProgressView().accessibilityLabel("Updating selected tasks")
                } else {
                    Button(showsArchivedTasks ? "Restore" : "Archive") { bulkConfirming = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(bulkSelection.isEmpty)
                        .accessibilityIdentifier("tasks-bulk-action")
                }
            }
            Text("Select up to \(TaskManagerAPI.bulkTaskArchiveLimit) finished tasks. Running tasks cannot be selected.")
                .font(.caption).foregroundStyle(.secondary)
            if !bulkUncertain.isEmpty {
                Button("Review unconfirmed results") { showsBulkResults = true }
                    .font(.caption.weight(.medium))
                    .disabled(bulkRunning)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func clearBulkSelection() {
        guard !bulkRunning else { return }
        bulkSelection.removeAll()
        bulkSelecting = false
    }

    @MainActor private func executeBulkArchive(_ selected: [WorkItem], target: Bool) async {
        guard let api, !selected.isEmpty, !bulkRunning else { return }
        bulkRunning = true
        defer { bulkRunning = false }
        let outcomes = await api.bulkArchiveTasks(selected, archived: target)
        // Keep prior unchecked writes visible until their exact server status
        // is read directly; only new selections can send further requests.
        let previousUncertain = bulkResults.filter { $0.outcome == .uncertain }
        bulkResults = previousUncertain + outcomes
        bulkUncertain.formUnion(outcomes.filter { $0.outcome == .uncertain }.map(\.id))
        let confirmed = Set(outcomes.filter { $0.outcome == .confirmed }.map(\.id))
        lastLoad = UUID()
        for id in confirmed { cache[id] = nil }
        rows.removeAll { confirmed.contains($0.id) }
        if let selection, confirmed.contains(selection) {
            self.selection = nil
            preferredColumn = .sidebar
        }
        if let embeddedDetail, confirmed.contains(embeddedDetail) { self.embeddedDetail = nil }
        bulkSelection.removeAll()
        bulkSelecting = false
        showsBulkResults = true
        // A stale Bridge read is not evidence of the result. Keep the receipts
        // and wait for normal routing to recover before explicitly refreshing.
        if await api.currentRouteMode() == "connected" { await reload(listRequest) }
    }

    private var bulkResultsSheet: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Confirmed", value: String(bulkResults.filter { $0.outcome == .confirmed }.count))
                    LabeledContent("Skipped", value: String(bulkResults.filter {
                        if case .skipped = $0.outcome { return true }; return false
                    }.count))
                    LabeledContent("Unconfirmed", value: String(bulkResults.filter { $0.outcome == .uncertain }.count))
                    let checkedCount = bulkResults.filter {
                        if case .checked = $0.outcome { return true }; return false
                    }.count
                    if checkedCount > 0 {
                        LabeledContent("Status checked", value: String(checkedCount))
                    }
                } footer: {
                    Text("No records were deleted. Archive and restore only change visibility. There is no automatic repeat.")
                }
                if let bulkCheckError { Text(bulkCheckError).foregroundStyle(.red) }
                Section("Selected records") {
                    ForEach(bulkResults) { result in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(result.item.title).font(.body.weight(.medium))
                                .accessibilityIdentifier("tasks-bulk-result-" + result.id.value)
                            Text(result.id.value).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            switch result.outcome {
                            case .confirmed:
                                Label(result.target ? "Archived" : "Restored", systemImage: "checkmark.circle")
                                    .foregroundStyle(.green)
                            case .skipped(let reason):
                                Label(reason, systemImage: "minus.circle").foregroundStyle(.secondary)
                            case .uncertain:
                                Label("Could not confirm the write", systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                                Button(checkingBulkStatuses.contains(result.id) ? "Checking…" : "Check status") {
                                    Task { await checkBulkStatus(result) }
                                }
                                .buttonStyle(.borderless)
                                .disabled(checkingBulkStatuses.contains(result.id))
                                .accessibilityIdentifier("tasks-bulk-check-" + result.id.value)
                            case .checked(let status):
                                Label(status, systemImage: "info.circle").foregroundStyle(.secondary)
                            }
                        }
                        .font(.subheadline)
                    }
                }
            }
            .navigationTitle("Archive Results")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showsBulkResults = false }
                }
            }
        }
    }

    @MainActor private func checkBulkStatus(_ result: TaskManagerAPI.BulkTaskArchiveResult) async {
        guard let api, checkingBulkStatuses.insert(result.id).inserted else { return }
        defer { checkingBulkStatuses.remove(result.id) }
        bulkCheckError = nil
        do {
            let updated = try await api.checkBulkArchiveStatus(result)
            if let index = bulkResults.firstIndex(where: { $0.id == result.id }) {
                bulkResults[index] = updated
            }
            bulkUncertain.remove(result.id)
            await reload(listRequest)
        } catch {
            bulkCheckError = "Could not read current status. No action was sent."
        }
    }

    @MainActor private func reload(_ request: ListRequest) async {
        let loadID = UUID()
        let loadedHomeAtStart = homeTodoLoadedID
        lastLoad = loadID
        loading = true
        defer {
            if lastLoad == loadID { loading = false }
        }
        do {
            let results: [WorkItem]
            if let api {
                results = try await api.items(request.kind, search: request.query, archivedOnly: request.archivedOnly)
            } else {
                results = demo.items(request.kind, search: request.query)
            }
            guard !Task.isCancelled, lastLoad == loadID, request == listRequest else { return }
            for result in results {
                if let previous = locallyDeleted[result.id], result.updated > previous,
                   !bridgeCached { locallyDeleted[result.id] = nil }
            }
            rows = results.filter { locallyDeleted[$0.id] == nil }
            for item in rows {
                // Don't let a simultaneous summary-only list response replace
                // the exact linked Todo detail just fetched above.
                if item.id != homeTodoLoadedID || loadedHomeAtStart == homeTodoLoadedID {
                    cache[item.id] = item
                }
            }
            listError = nil
        } catch {
            guard !Task.isCancelled, lastLoad == loadID, request == listRequest else { return }
            listError = error.localizedDescription
        }
    }

    @MainActor private func create(_ draft: TodoDraft) async throws {
        let item: WorkItem
        if let api {
            item = try await api.create(draft)
        } else {
            item = demo.create(draft)
        }
        cache[item.id] = item
        todoDraft = TodoDraft()
        if embedded { embeddedDetail = item.id }
        else { selection = item.id; preferredColumn = .detail }
        kind = .todos
        query = ""
        await reload(listRequest)
    }

    @MainActor private func markDone(_ id: WorkItem.ID) async throws -> WorkItem {
        let item: WorkItem
        if let api {
            item = try await api.markDone(id)
        } else {
            item = demo.markDone(id)
        }
        cache[id] = item
        if let index = rows.firstIndex(where: { $0.id == id }) { rows[index] = item }
        await reload(listRequest)
        return item
    }
}

/// An offline cache is explicitly indicated without adding a permanent bar
/// or changing the normal immersive layout. This only reads local route state.
struct BridgeCachedListNotice: View {
    var body: some View {
        Label("Showing cached data", systemImage: "icloud.slash")
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityIdentifier("bridge-cached-data")
    }
}

struct BridgeCacheModeMonitor: ViewModifier {
    let api: TaskManagerAPI?
    @Binding var cached: Bool
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.task(id: scenePhase) {
            guard let api, api.hasResourceRouter, scenePhase == .active else { cached = false; return }
            while !Task.isCancelled {
                let next = await api.presentationRouteMode() == "cached"
                if cached != next { cached = next }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
}

/// Bridge does not hold a live stream. The visible list checks the private
/// cached record at its own cadence; subsequent cache notifications update it.
struct BridgeVisibleRefresh: ViewModifier {
    let api: TaskManagerAPI?
    let interval: TimeInterval
    let resources: Set<String>
    let refresh: @MainActor () async -> Void
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.task(id: phase) {
            guard let api, api.hasResourceRouter, phase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                let mode = await api.presentationRouteMode()
                if mode == "bridged" || mode == "cached" { await refresh() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bridgeReadCacheUpdated)) { event in
            guard phase == .active, api?.matchesBridgeCacheUpdate(event, resources: resources) == true else { return }
            Task { await refresh() }
        }
    }
}

private struct WorkDirectoryRowSurface: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.listRowBackground(Color.clear) }
        else { content }
    }
}

private struct WorkDirectoryListStyle: ViewModifier {
    let split: Bool
    let splitTasks: Bool

    func body(content: Content) -> some View {
        if splitTasks {
            content
                .workspaceSplitDirectoryStyle(true)
                .contentMargins(.top, 0, for: .scrollContent)
                .listSectionSpacing(8)
        } else {
            content.workspaceSplitDirectoryStyle(split)
        }
    }
}

/// A system search bar for panes without their own navigation-bar search slot.
struct WorkspaceDirectorySearch: View {
    @Binding var query: String
    let prompt: String
    let identifier: String

    var body: some View {
        WorkspaceSystemSearchBar(text: $query, prompt: prompt, identifier: identifier)
            .frame(height: 46)
            .padding(.horizontal, 8)
            .padding(.top, 7)
            .padding(.bottom, 5)
    }
}

struct WorkspaceSystemSearchBar: UIViewRepresentable {
    @Binding var text: String
    let prompt: String
    let identifier: String
    var onSubmit: (() -> Void)? = nil
    var canAutofocus: (() -> Bool)? = nil
    var onEndEditing: (() -> Void)? = nil
    var allowsEditing = true

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = NativeSearchBar()
        bar.canAutofocus = canAutofocus
        bar.searchBarStyle = .minimal
        bar.isUserInteractionEnabled = allowsEditing
        bar.accessibilityElementsHidden = !allowsEditing
        bar.delegate = context.coordinator
        bar.searchTextField.accessibilityIdentifier = identifier
        bar.searchTextField.autocorrectionType = .no
        bar.searchTextField.autocapitalizationType = .none
        bar.searchTextField.clearButtonMode = .whileEditing
        bar.searchTextField.returnKeyType = .search
        bar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return bar
    }

    func updateUIView(_ bar: UISearchBar, context: Context) {
        context.coordinator.parent = self
        bar.placeholder = prompt
        // UIKit owns the active editor. A filter-result render can still
        // carry an older binding value while typing or composing with an IME.
        if !bar.searchTextField.isFirstResponder, bar.text != text,
           bar.searchTextField.markedTextRange == nil { bar.text = text }
    }

    static func dismantleUIView(_ bar: UISearchBar, coordinator: Coordinator) {
        (bar as? NativeSearchBar)?.canAutofocus = nil
        bar.delegate = nil
    }

    private final class NativeSearchBar: UISearchBar {
        var canAutofocus: (() -> Bool)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, let canAutofocus else { return }
            self.canAutofocus = nil
            // Wait until the new field is attached to the foreground window.
            Task { @MainActor [weak self] in
                guard let self, window != nil, canAutofocus() else { return }
                searchTextField.becomeFirstResponder()
            }
        }
    }

    @MainActor final class Coordinator: NSObject, UISearchBarDelegate {
        var parent: WorkspaceSystemSearchBar
        init(_ parent: WorkspaceSystemSearchBar) { self.parent = parent }

        func searchBarShouldBeginEditing(_ searchBar: UISearchBar) -> Bool {
            parent.allowsEditing
        }

        func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
            guard let endEditing = parent.onEndEditing else { return }
            Task { @MainActor in endEditing() }
        }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            parent.text = searchText
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            parent.text = searchBar.text ?? parent.text
            parent.onSubmit?()
            searchBar.searchTextField.resignFirstResponder()
        }
    }
}

struct WorkspaceNativeSearch: ViewModifier {
    @Binding var query: String
    let enabled: Bool
    var prompt: Text? = nil
    var isPresented: Binding<Bool>? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled, let isPresented {
            content.searchable(text: $query, isPresented: isPresented,
                               placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        } else if enabled {
            content.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        } else { content }
    }
}

private struct WorkRow: View {
    let item: WorkItem
    var selected = false
    private var style: WorkStateStyle { WorkStateStyle(status: item.status) }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: style.symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 31, height: 31)
                .foregroundStyle(style.tint)
                .background(style.tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        rowStatus.fixedSize()
                        Spacer(minLength: 0)
                        updated.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        rowStatus
                        updated
                    }
                }
                if item.id.kind == .tasks, item.status == "running", let progress = item.progress, progress.isFinite {
                    ProgressView(value: min(max(progress, 0), 100), total: 100)
                        .tint(style.tint)
                        .accessibilityLabel("Progress")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 7)
        .padding(.horizontal, 3)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.accentColor.opacity(0.12))
                    .padding(.horizontal, -7)
                    .padding(.vertical, -2)
            }
        }
    }

    private var rowStatus: some View {
        Text(item.statusLabel).font(.caption.weight(.medium)).foregroundStyle(style.tint)
    }

    private var updated: some View {
        Text(item.updated, style: .relative)
            .font(.caption2).monospacedDigit()
            .foregroundStyle(.secondary)
    }
}

private struct WorkStateStyle {
    let status: String

    var symbol: String {
        switch status {
        case "done", "success", "completed": "checkmark"
        case "running", "working": "bolt"
        case "failed", "error": "exclamationmark"
        case "paused", "waiting_user", "blocked": "pause"
        case "cancelled", "canceled", "archived": "xmark"
        default: "clock"
        }
    }

    var tint: Color {
        switch status {
        case "done", "success", "completed": .green
        case "failed", "error": .red
        case "paused", "waiting_user", "blocked": .orange
        case "running", "working": .accentColor
        default: .secondary
        }
    }
}

private struct StatusLabel: View {
    let item: WorkItem

    var body: some View {
        let style = WorkStateStyle(status: item.status)
        Label(item.statusLabel, systemImage: style.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(style.tint)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(style.tint.opacity(0.11), in: Capsule())
    }
}

private struct TaskDetailSplitInset: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .listStyle(.insetGrouped)
                .listSectionSpacing(20)
                .padding(.horizontal, 14)
        } else {
            content
        }
    }
}

private struct WorkInspectorSectionSurface: ViewModifier {
    @Environment(\.workspacePanePalette) private var palette
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.listRowBackground(palette.card) }
        else { content }
    }
}

private struct WorkInspectorCanvas: ViewModifier {
    @Environment(\.workspacePanePalette) private var palette
    let enabled: Bool
    var isList = true

    @ViewBuilder func body(content: Content) -> some View {
        if enabled && isList {
            content
                .listStyle(.insetGrouped)
                .widePageRail(.reading, paneOwnsBackground: true)
                .workspacePaneCanvas(palette.grouped)
        } else if enabled {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                .workspacePaneCanvas(palette.grouped)
        } else if isList {
            content.widePageRail(.reading)
        } else {
            content
        }
    }
}

struct WorkDetail: View {
    let summary: WorkItem
    let api: TaskManagerAPI?
    let initialLogs: [TaskLog]
    var parentSession: String? = nil
    var embeddedInWidePane = false
    var openLinkedSession: ((String) -> Void)? = nil
    var markDone: (@MainActor () async throws -> WorkItem)? = nil
    var onTodoChanged: (@MainActor (WorkItem) async -> Void)? = nil
    var onTaskArchiveChanged: (@MainActor (WorkItem) async -> Void)? = nil
    var onDeleted: (@MainActor () async -> Void)? = nil

    @Environment(\.isWideWorkspace) private var wideWorkspace
    private var ownsInspectorPalette: Bool {
        parentSession == nil && (embeddedInWidePane || wideWorkspace)
    }
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var detailWidth: CGFloat = 0
    @State private var detail: WorkItem?
    @State private var logs: [TaskLog]?
    @State private var error: String?
    @State private var confirmDone = false
    @State private var editingTodo = false
    @State private var todoBeforeEdit = TodoDraft()
    @State private var todoToEdit = TodoDraft()
    @State private var discussionSummary: TaskManagerAPI.TodoDiscussionSummary?
    @State private var showingTodoWorkspaceFiles = false
    @State private var todoLinkConfirmation: TodoLinkConfirmation?
    @State private var requestedTodoAction: TaskManagerAPI.TodoLifecycleAction?
    @State private var todoActionNotice: String?
    @State private var todoActionNeedsRefresh = false
    @State private var confirmTaskArchive = false
    @State private var archiveTarget = false
    @State private var archiveNotice: String?
    @State private var archiveNeedsRefresh = false
    @State private var deletionCandidate: WorkItem?
    @State private var deletionNotice: String?
    @State private var deletionNeedsCheck = false
    private var deletionPresented: Binding<Bool> {
        Binding(get: { deletionCandidate != nil }, set: { if !$0 { deletionCandidate = nil } })
    }
    private var recordNoun: String { item.id.kind == .tasks ? "task" : "todo" }

    private var lifecycleAction: TaskManagerAPI.TodoLifecycleAction? {
        [TaskManagerAPI.TodoLifecycleAction.cancel, .resume].first { $0.permits(item.status) }
    }

    private var confirmsTodoAction: Binding<Bool> {
        Binding(get: { requestedTodoAction != nil }, set: { visible in
            if !visible { requestedTodoAction = nil }
        })
    }

    @State private var saving = false
    @State private var lastLoad = UUID()

    private var item: WorkItem { detail ?? summary }

    private func newestFirst(_ entries: [TaskLog]) -> [TaskLog] {
        entries.sorted {
            if $0.ts != $1.ts { return $0.ts > $1.ts }
            return $0.id > $1.id
        }
    }

    var body: some View {
        List {
            Section {
                if wideWorkspace && detailWidth >= 600 && !dynamicType.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 24) {
                            VStack(alignment: .leading, spacing: 9) {
                                titleAndStatus
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .leading, spacing: 8) { itemMetadata }
                                .font(.caption)
                                .padding(12)
                                .frame(width: 218, alignment: .leading)
                                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 13))
                        }
                        if item.progress != nil {
                            Divider()
                            progressSection
                        }
                    }
                    .padding(.vertical, 11)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        titleAndStatus
                        progressSection
                        VStack(alignment: .leading, spacing: 7) { itemMetadata }
                            .font(.caption)
                            .padding(.top, 2)
                    }
                    .padding(.vertical, 9)
                }
            }
            .modifier(WorkInspectorSectionSurface(enabled: ownsInspectorPalette))
            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    Button("Try Again") { Task { await load() } }
                }
                .modifier(WorkInspectorSectionSurface(enabled: ownsInspectorPalette))
            }
            detailSection("Brief", icon: "text.alignleft", content: item.brief)
            detailSection("Latest update", icon: "sparkle", content: item.message)
            detailSection("Plan", icon: "list.bullet.rectangle", content: item.plan)
            if item.id.kind == .todos, let api {
                Section {
                    Button("Edit todo", systemImage: "square.and.pencil") {
                        let draft = TodoDraft(title: item.title, body: item.brief ?? "", priority: item.priority ?? 0)
                        todoBeforeEdit = draft
                        todoToEdit = draft
                        editingTodo = true
                    }
                    .disabled(detail == nil)
                    .accessibilityIdentifier("todo-edit")
                    .sheet(isPresented: $editingTodo) {
                        NewTodoView(isDemo: false, editing: true, draft: $todoToEdit) { draft in
                            let changes = TodoPatch(previous: todoBeforeEdit, draft: draft)
                            guard changes.hasChanges else { return }
                            let edited = try await api.editTodo(item.id, changes: changes)
                            lastLoad = UUID()
                            detail = edited
                            await onTodoChanged?(edited)
                        }
                        .modifier(WorkspaceSearchHost())
                    }
                }
                .modifier(WorkInspectorSectionSurface(enabled: ownsInspectorPalette))
                TodoDiscussionSection(api: api, id: item.id, usesInspectorPalette: ownsInspectorPalette, summary: $discussionSummary)
                if lifecycleAction != nil || todoActionNotice != nil {
                    Section("Todo actions") {
                        if let action = lifecycleAction {
                            let stop = action == .cancel
                            Button(role: stop ? .destructive : nil) { requestedTodoAction = action } label: {
                                Label(stop ? "Cancel todo" : "Resume todo", systemImage: stop ? "stop.circle" : "play.circle")
                            }
                            .disabled(saving || detail == nil || todoActionNeedsRefresh)
                            .accessibilityIdentifier(stop ? "todo-cancel" : "todo-resume")
                        }
                        if let todoActionNotice { Text(todoActionNotice).font(.footnote).foregroundStyle(.secondary) }
                        if todoActionNeedsRefresh {
                            Button("Check current status", systemImage: "arrow.clockwise") {
                                Task { await checkTodoLifecycle() }
                            }
                            .disabled(saving)
                        }
                    }
                    .modifier(WorkInspectorSectionSurface(enabled: ownsInspectorPalette))
                }
            }
            if item.id.kind == .tasks, let api, parentSession == nil {
                if detail?.archived != nil, onTaskArchiveChanged != nil {
                    Section("Task organization") {
                        Button(item.archived == true ? "Restore task" : "Archive task",
                               systemImage: item.archived == true ? "arrow.uturn.backward" : "archivebox") {
                            archiveTarget = item.archived == false
                            confirmTaskArchive = true
                        }
                        .accessibilityIdentifier("task-toggle-archive")
                        .disabled(saving || archiveNeedsRefresh)
                        if let archiveNotice { Text(archiveNotice).font(.footnote).foregroundStyle(.secondary) }
                        if archiveNeedsRefresh {
                            Button("Check archive status", systemImage: "arrow.clockwise") {
                                Task { await refreshArchiveStatus(using: api) }
                            }
                            .disabled(saving)
                        }
                    }
                    .modifier(WorkInspectorSectionSurface(enabled: ownsInspectorPalette))
                }
                TaskFeedbackSection(api: api, item: item, usesInspectorPalette: ownsInspectorPalette) { await load() }
            }
            if item.id.kind == .tasks {
                Section {
                    if let logs {
                        if logs.isEmpty { Text("No log entries").foregroundStyle(.secondary) }
                        ForEach(logs) { log in
                            VStack(alignment: .leading, spacing: 7) {
                                HStack(spacing: 8) {
                                    Text(verbatim: log.level.uppercased())
                                        .font(.caption2.monospaced().weight(.semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 3)
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                                    Text(log.ts, format: .dateTime.hour().minute().second())
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Text(verbatim: log.content).font(.callout.monospaced())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 5)
                            .textSelection(.enabled)
                        }
                    } else if error == nil {
                        ProgressView("Loading logs…")
                    }
                } header: {
                    Label("Recent logs", systemImage: "terminal")
                }
                .modifier(WorkInspectorSectionSurface(enabled: ownsInspectorPalette))
            }
            if api != nil, onDeleted != nil, parentSession == nil {
                Section {
                    Button(role: .destructive) { deletionCandidate = detail } label: {
                        Label("Delete " + recordNoun, systemImage: "trash")
                    }
                    .disabled(saving || detail == nil || deletionNeedsCheck)
                    .accessibilityIdentifier("work-delete-record")
                    if let deletionNotice {
                        Text(deletionNotice).font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("work-delete-notice")
                    }
                    if deletionNeedsCheck {
                        Button("Check current status", systemImage: "arrow.clockwise") {
                            Task { await checkDeletionStatus() }
                        }
                        .disabled(saving)
                        .accessibilityIdentifier("work-delete-check")
                    }
                }
                .modifier(WorkInspectorSectionSurface(enabled: ownsInspectorPalette))
            }
            if item.id.kind == .todos, let api {
                TodoWorkspaceExtras(api: api, item: item, usesInspectorPalette: ownsInspectorPalette,
                                    openLinkedSession: openLinkedSession,
                                    showWorkspaceFiles: { showingTodoWorkspaceFiles = true },
                                    requestUnlink: { todoLinkConfirmation = $0 })
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
        .modifier(TaskDetailSplitInset(enabled: embeddedInWidePane && item.id.kind == .tasks))
        .modifier(WorkInspectorCanvas(enabled: ownsInspectorPalette))
        .modifier(WorkDetailNavigationTitle(item: item, hidden: embeddedInWidePane))
        .navigationBarTitleDisplayMode(.inline)
        .pagePrimaryAction("Mark Done", enabled: !saving && !todoActionNeedsRefresh,
                           visible: item.id.kind == .todos && !["done", "cancelled"].contains(item.status) && markDone != nil) {
            confirmDone = true
        }
        .task(id: summary.updated) { await load() }
        .refreshable { await load() }
        .fullScreenCover(isPresented: $showingTodoWorkspaceFiles) {
            if let api {
                NavigationStack {
                    TodoWorkspaceFilesScreen(api: api, id: item.id)
                        .toolbar { ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { showingTodoWorkspaceFiles = false }
                        } }
                }
            }
        }
        .alert("Unlink this session?", isPresented: Binding(
            get: { todoLinkConfirmation != nil },
            set: { if !$0 { todoLinkConfirmation = nil } }
        ), presenting: todoLinkConfirmation) { confirmation in
            Button("Cancel", role: .cancel) {}
            Button("Unlink", role: .destructive, action: confirmation.confirm)
        } message: { confirmation in
            Text("Remove the link to \(confirmation.link.sid)? The todo, its workspace and the session will remain.")
        }
        .fullScreenCover(item: $discussionSummary) { document in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if document.truncated {
                            Label("This preview is truncated by the server.", systemImage: "info.circle")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        ChatMarkdown(source: document.text).equatable().textSelection(.enabled)
                            .accessibilityIdentifier("todo-discussion-summary-body")
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
                .navigationTitle("Discussion summary")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { discussionSummary = nil }
                    }
                }
            }
        }
        .confirmationDialog(requestedTodoAction == .cancel ? "Cancel this todo?" : "Resume this todo?",
                            isPresented: confirmsTodoAction, titleVisibility: .visible, presenting: requestedTodoAction) { action in
            let stop = action == .cancel
            Button(stop ? "Confirm cancellation" : "Confirm resume", role: stop ? .destructive : nil) {
                Task { await changeTodoLifecycle(action) }
            }
        } message: { action in
            Text(action == .cancel
                 ? "The server marks the todo as cancelled. Its workspace and files are kept."
                 : "The todo returns to the queue and its iteration count resets. Its workspace and files are kept.")
        }
        .alert(archiveTarget ? "Archive this task?" : "Restore this task?", isPresented: $confirmTaskArchive) {
            Button("Cancel", role: .cancel) {}
            Button(archiveTarget ? "Archive" : "Restore") {
                let target = archiveTarget
                Task { await changeTaskArchive(to: target) }
            }
        } message: {
            Text(archiveTarget
                 ? "The task will move to Archived tasks. Its status and logs are not changed."
                 : "The task will return to the main list. Its status and logs are not changed.")
        }
        .alert("Delete this " + recordNoun + "?", isPresented: deletionPresented, presenting: deletionCandidate) { candidate in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { Task { await deleteRecord(candidate) } }
        } message: { candidate in
            if candidate.id.kind == .tasks {
                Text("Permanently delete “" + candidate.title + "” and its task records? Deleting does not stop a running worker.")
            } else {
                Text("Permanently delete “" + candidate.title + "” and its Todo history? Workspace files will be kept. This does not stop a running worker.")
            }
        }
        .confirmationDialog("Mark this todo done?", isPresented: $confirmDone, titleVisibility: .visible) {
            Button("Mark Done") { Task { await complete() } }
        } message: {
            Text("This accepts the todo and marks it complete.")
        }
    }

    @ViewBuilder private var titleAndStatus: some View {
        Text(item.id.kind == .tasks ? "Task" : "Todo")
            .font(.caption.weight(.semibold)).textCase(.uppercase)
            .tracking(0.8).foregroundStyle(.secondary).accessibilityHidden(true)
        Text(item.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
        StatusLabel(item: item)
        if item.archived == true {
            Label("Archived", systemImage: "archivebox.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("task-archived-label")
        }
    }

    @ViewBuilder private var progressSection: some View {
        if let progress = item.progress {
            ProgressView(
                value: min(max(progress, 0), 100), total: 100,
                label: { Text("Progress") },
                currentValueLabel: { Text(progress / 100, format: .percent.precision(.fractionLength(0))) }
            )
        }
    }

    @ViewBuilder private var itemMetadata: some View {
        if let category = item.category, !category.isEmpty {
            LabeledContent("Type", value: category)
        }
        if let priority = item.priority {
            LabeledContent("Priority", value: "P\(priority)")
        }
        LabeledContent("Updated") {
            Text(item.updated, format: .dateTime.month().day().hour().minute())
        }
    }

    @ViewBuilder private func detailSection(_ title: String, icon: String, content: String?) -> some View {
        if let content, !content.isEmpty {
            Section {
                ChatMarkdown(source: content).equatable()
                    .padding(.vertical, 3)
            } header: { Label(title, systemImage: icon) }
            .modifier(WorkInspectorSectionSurface(enabled: ownsInspectorPalette))
        }
    }

    @MainActor private func load() async {
        let loadID = UUID()
        lastLoad = loadID
        guard let api else {
            detail = summary
            logs = newestFirst(initialLogs)
            error = nil
            return
        }
        do {
            let result: WorkItem
            if let parentSession { result = try await api.backgroundDetail(summary.id, session: parentSession) }
            else { result = try await api.detail(summary.id) }
            guard !Task.isCancelled, lastLoad == loadID else { return }
            guard result.id == summary.id else { throw TaskManagerAPI.Failure.invalidResponse }
            detail = result
            if summary.id.kind == .tasks {
                let entries = try await api.logs(summary.id)
                guard !Task.isCancelled, lastLoad == loadID else { return }
                logs = newestFirst(entries)
            }
            error = nil
        } catch {
            guard !Task.isCancelled, lastLoad == loadID else { return }
            if parentSession != nil { detail = nil; logs = nil }
            self.error = error.localizedDescription
        }
    }

    @MainActor private func deleteRecord(_ expected: WorkItem) async {
        guard let api, onDeleted != nil, !saving, !deletionNeedsCheck,
              expected.id == summary.id else { return }
        saving = true
        deletionNotice = nil
        defer { saving = false }
        do {
            try await api.deleteWorkRecord(expected)
            lastLoad = UUID()
            await onDeleted?()
        } catch let issue as TaskManagerAPI.WorkDeletionIssue {
            deletionNotice = issue.localizedDescription
            if case .uncertain = issue { deletionNeedsCheck = true }
            if case .changed = issue { await load() }
        } catch {
            deletionNotice = "Couldn’t verify the current record. No deletion was sent."
        }
    }

    @MainActor private func checkDeletionStatus() async {
        guard let api, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            if let current = try await api.normalWorkRecord(summary.id) {
                detail = current
                deletionNeedsCheck = false
                deletionNotice = "The record still exists. Review it before trying again."
            } else {
                lastLoad = UUID()
                await api.clearLocalBridgeCache()
                await onDeleted?()
            }
        } catch {
            deletionNotice = "Couldn’t verify deletion. No further action was sent."
        }
    }

    @MainActor private func changeTaskArchive(to target: Bool) async {
        guard let api, item.id.kind == .tasks, parentSession == nil,
              !saving, !archiveNeedsRefresh, item.archived == !target else { return }
        let id = item.id
        saving = true
        archiveNotice = nil
        defer { saving = false }
        do {
            let latest = try await api.detail(id)
            guard latest.id == id, let archived = latest.archived else { throw TaskManagerAPI.Failure.invalidResponse }
            guard archived != target else {
                await applyArchiveStatus(latest)
                archiveNotice = "The archive status changed on the server. No action was sent."
                return
            }
        } catch {
            archiveNotice = "Couldn’t check the archive status. No action was sent."
            return
        }
        do {
            try await api.setTaskArchived(id, archived: target)
            let confirmed = try await api.detail(id)
            guard confirmed.id == id, confirmed.archived == target else { throw TaskManagerAPI.Failure.invalidResponse }
            await applyArchiveStatus(confirmed)
            archiveNotice = target ? "Task archived." : "Task restored."
        } catch {
            archiveNeedsRefresh = true
            archiveNotice = "Couldn’t confirm the archive status. Check it before trying again."
        }
    }

    @MainActor private func refreshArchiveStatus(using api: TaskManagerAPI) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let latest = try await api.detail(item.id)
            guard latest.id == item.id, let archived = latest.archived else { throw TaskManagerAPI.Failure.invalidResponse }
            await applyArchiveStatus(latest)
            archiveNeedsRefresh = false
            archiveNotice = archived ? "Server status: archived." : "Server status: not archived."
        } catch {
            archiveNotice = "Couldn’t check the archive status."
        }
    }

    @MainActor private func applyArchiveStatus(_ latest: WorkItem) async {
        lastLoad = UUID()
        detail = latest
        await onTaskArchiveChanged?(latest)
    }

    @MainActor private func readCurrentTodo(using api: TaskManagerAPI, id: WorkItem.ID) async throws -> WorkItem {
        let updated = try await api.detail(id)
        guard updated.id == id else { throw TaskManagerAPI.Failure.invalidResponse }
        return updated
    }

    @MainActor private func applyCurrentTodo(_ updated: WorkItem) async {
        lastLoad = UUID()
        detail = updated
        error = nil
        await onTodoChanged?(updated)
    }

    @MainActor private func changeTodoLifecycle(_ action: TaskManagerAPI.TodoLifecycleAction) async {
        guard let api, item.id.kind == .todos, !saving, !todoActionNeedsRefresh else { return }
        let id = item.id
        saving = true
        todoActionNotice = nil
        defer { saving = false }
        do {
            let latest = try await readCurrentTodo(using: api, id: id)
            guard action.permits(latest.status) else {
                await applyCurrentTodo(latest)
                todoActionNotice = "The todo’s status changed. No action was sent."
                return
            }
        } catch {
            todoActionNotice = "Couldn’t check the todo’s status. No action was sent."
            return
        }

        do {
            try await api.changeTodoLifecycle(action, id: id)
        } catch {
            todoActionNeedsRefresh = true
            todoActionNotice = "The server didn’t confirm the action. Check the current status before trying again."
            return
        }

        do {
            let latest = try await readCurrentTodo(using: api, id: id)
            await applyCurrentTodo(latest)
            todoActionNotice = "Server status: " + latest.statusLabel
        } catch {
            todoActionNeedsRefresh = true
            todoActionNotice = "The server accepted the action, but the current status couldn’t be loaded."
        }
    }

    @MainActor private func checkTodoLifecycle() async {
        guard let api, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let latest = try await readCurrentTodo(using: api, id: item.id)
            await applyCurrentTodo(latest)
            todoActionNeedsRefresh = false
            todoActionNotice = "Server status: " + latest.statusLabel
        } catch {
            todoActionNotice = "Couldn’t load the current status. Try again."
        }
    }

    @MainActor private func complete() async {
        guard !saving, let markDone else { return }
        saving = true
        defer { saving = false }
        do {
            detail = try await markDone()
            lastLoad = UUID()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct TaskFeedbackSection: View {
    let api: TaskManagerAPI
    let item: WorkItem
    let usesInspectorPalette: Bool
    let onAcknowledgment: @MainActor () async -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var records: [TaskFeedbackRecord] = []
    @State private var loaded = false
    @State private var loading = false
    @State private var readFailed = false
    @State private var sending: TaskFeedbackAction?
    @State private var submissionUnconfirmed = false
    @State private var confirmingCancel = false
    @State private var composingNote = false
    @State private var note = ""
    @State private var showingAll = false

    private var hasPendingRequest: Bool {
        records.contains { $0.ackedAt == nil && $0.action != "note" }
    }
    private var hasPending: Bool { records.contains { $0.ackedAt == nil } }
    private var actions: [TaskFeedbackAction] {
        TaskFeedbackAction.allCases.filter { $0 != .note && $0.isAvailable(for: item.status) }
    }
    private var trimmedNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Section {
            if !actions.isEmpty {
                Menu {
                    ForEach(actions, id: \.self) { action in
                        Button(role: action == .cancel ? .destructive : nil) {
                            if action == .cancel {
                                // Let the native menu close before presenting the confirmation.
                                Task { @MainActor in
                                    await Task.yield()
                                    confirmingCancel = true
                                }
                            }
                            else { Task { await send(action) } }
                        } label: { Label(action.title, systemImage: action.symbol) }
                    }
                } label: {
                    Label("Task actions", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .disabled(!loaded || sending != nil || hasPendingRequest || submissionUnconfirmed)
                .accessibilityIdentifier("task-feedback-actions")
                .alert("Request task cancellation?", isPresented: $confirmingCancel) {
                    Button("Keep running", role: .cancel) {}
                    Button("Request cancellation", role: .destructive) { Task { await send(.cancel) } }
                } message: {
                    Text("The worker will receive a request to stop “\(item.title)”.")
                }
            }
            Button("Add note", systemImage: "square.and.pencil") { composingNote = true }
                .disabled(!loaded || sending != nil || submissionUnconfirmed)
                .accessibilityIdentifier("task-feedback-note")
                .sheet(isPresented: $composingNote) {
                    NavigationStack {
                        Form {
                            Section {
                                TextEditor(text: $note)
                                    .frame(minHeight: 110)
                                    .accessibilityLabel("Note to the task worker")
                                    .accessibilityIdentifier("task-feedback-note-editor")
                            }
                        }
                        .navigationTitle("Add task note")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { composingNote = false }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Send") {
                                    composingNote = false
                                    Task { await send(.note) }
                                }
                                .disabled(trimmedNote.isEmpty || sending != nil)
                            }
                        }
                    }
                    .presentationDetents([.medium, .large])
                }
            if sending != nil {
                ProgressView("Sending request…")
            }
            if submissionUnconfirmed {
                Label("Delivery not confirmed. Refresh before sending again.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
                Button("Check delivery", systemImage: "arrow.clockwise") {
                    Task { if await refresh() { submissionUnconfirmed = false } }
                }
            } else if readFailed {
                Label("Couldn’t load feedback", systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                Button("Try again") { Task { _ = await refresh() } }
            } else if !loaded {
                ProgressView("Loading feedback…")
            } else if records.isEmpty {
                Text("No feedback yet").foregroundStyle(.secondary)
            }
            ForEach(records.prefix(3)) { record in feedbackRow(record) }
            if records.count > 3 {
                DisclosureGroup("Earlier feedback", isExpanded: $showingAll) {
                    ForEach(records.dropFirst(3)) { record in feedbackRow(record) }
                }
            }
        } header: {
            Label("Feedback", systemImage: "text.bubble")
        } footer: {
            Text("Actions are requests to the task’s worker. Acknowledgment does not guarantee completion.")
        }
        .modifier(WorkInspectorSectionSurface(enabled: usesInspectorPalette))
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            _ = await refresh()
            // Keep receipt updates limited to the visible detail, while requests await acknowledgment.
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                if hasPending && sending == nil { _ = await refresh() }
            }
        }

    }

    private func feedbackRow(_ record: TaskFeedbackRecord) -> some View {
        let action = TaskFeedbackAction(rawValue: record.action)
        let symbol = action?.symbol ?? "text.bubble"
        let label = action == .note ? "Note" : action?.title ?? record.action
        return VStack(alignment: .leading, spacing: 5) {
            Label(label, systemImage: symbol).font(.subheadline.weight(.semibold))
            if let note = record.note, !note.isEmpty { Text(note).font(.callout).textSelection(.enabled) }
            HStack(spacing: 6) {
                Text(record.ackedAt == nil ? "Awaiting acknowledgment" : "Acknowledged")
                Text(record.ackedAt ?? record.createdAt, format: .dateTime.month().day().hour().minute())
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .accessibilityIdentifier("task-feedback-record-\(record.id)")
    }

    @MainActor private func refresh() async -> Bool {
        guard !loading else { return false }
        loading = true
        defer { loading = false }
        do {
            async let history = api.taskFeedback(item.id)
            async let pending = api.taskFeedback(item.id, unacknowledgedOnly: true)
            let (all, waiting) = try await (history, pending)
            try Task.checkCancellation()
            var merged = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for record in waiting + all { merged[record.id] = record }
            let newlyAcknowledged = records.contains { $0.ackedAt == nil && merged[$0.id]?.ackedAt != nil }
            records = merged.values.sorted { $0.id > $1.id }
            loaded = true
            readFailed = false
            if newlyAcknowledged { await onAcknowledgment() }
            return true
        } catch {
            if !Task.isCancelled { readFailed = true }
            return false
        }
    }

    @MainActor private func send(_ action: TaskFeedbackAction) async {
        guard loaded, sending == nil, !submissionUnconfirmed,
              action.isAvailable(for: item.status), action == .note || !hasPendingRequest else { return }
        let text = action == .note ? trimmedNote : ""
        guard action != .note || !text.isEmpty else { return }
        sending = action
        defer { sending = nil }
        do {
            let record = try await api.submitTaskFeedback(action, note: text, to: item.id)
            records.removeAll { $0.id == record.id }
            records.insert(record, at: 0)
            if action == .note { note = "" }
            _ = await refresh()
        } catch {
            // Posting feedback is not idempotent. Do not retry blindly on a dropped response.
            submissionUnconfirmed = true
        }
    }
}

private struct WorkDetailNavigationTitle: ViewModifier {
    let item: WorkItem
    let hidden: Bool

    func body(content: Content) -> some View {
        if hidden { content }
        else { content.navigationTitle(item.id.kind == .tasks ? "Task Details" : "Todo Details") }
    }
}

private struct TodoDiscussionSection: View {
    let api: TaskManagerAPI
    let id: WorkItem.ID
    let usesInspectorPalette: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var questions: [TodoQuestion]?
    @State private var showingQuestionForm = false
    @State private var question = ""
    @State private var sending = false
    @State private var refreshing = false
    @State private var readFailed = false
    @State private var deliveryUnconfirmed = false
    @State private var showPrevious = false
    @State private var confirmsTidy = false
    @State private var tidying = false
    @State private var loadingSummary = false
    @Binding var summary: TaskManagerAPI.TodoDiscussionSummary?
    @State private var tidyNotice: String?
    private var hasAnswers: Bool { questions?.contains { $0.status == "answered" } == true }

    private var questionText: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Section {
            Button("Ask a question", systemImage: "question.bubble") { showingQuestionForm = true }
                .disabled(sending || deliveryUnconfirmed || questions == nil)
                .accessibilityIdentifier("todo-ask-question")
                .sheet(isPresented: $showingQuestionForm) { questionForm }
            if sending { ProgressView("Sending question…") }
            if deliveryUnconfirmed {
                Label("Delivery not confirmed. Check the discussion before sending again.",
                      systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
                Button("Check discussion") {
                    Task { if await refresh() { deliveryUnconfirmed = false } }
                }
            } else if readFailed {
                Label("Couldn’t load the discussion", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
                Button("Try again") { Task { _ = await refresh() } }
            } else if let questions {
                if questions.isEmpty { Text("No questions yet").foregroundStyle(.secondary) }
                if questions.count > 3 {
                    DisclosureGroup("Earlier questions", isExpanded: $showPrevious) {
                        ForEach(questions.dropLast(3)) { questionRow($0) }
                    }
                }
                ForEach(questions.suffix(3)) { questionRow($0) }
            } else {
                ProgressView("Loading discussion…")
            }
            if hasAnswers {
                Button("Tidy discussion", systemImage: "text.badge.checkmark") { confirmsTidy = true }
                    .disabled(tidying || loadingSummary || sending)
                    .accessibilityIdentifier("todo-discussion-tidy")
                Button("Open saved summary", systemImage: "doc.text") { Task { await openSummary() } }
                    .disabled(tidying || loadingSummary)
                    .accessibilityIdentifier("todo-discussion-summary-open")
            }
            if tidying { ProgressView("Tidying discussion…") }
            if loadingSummary { ProgressView("Opening summary…") }
            if let tidyNotice { Text(tidyNotice).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Label("Discussion", systemImage: "bubble.left.and.bubble.right")
        }
        .modifier(WorkInspectorSectionSurface(enabled: usesInspectorPalette))
        .confirmationDialog("Tidy answered questions?", isPresented: $confirmsTidy, titleVisibility: .visible) {
            Button("Generate summary") { Task { await tidyDiscussion() } }
        } message: {
            Text("The server uses its configured model and may incur costs. It replaces the saved discussion summary without changing your questions.")
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            _ = await refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                if sending == false && questions?.contains(where: \.pending) == true {
                    _ = await refresh()
                }
            }
        }
    }

    @MainActor private func tidyDiscussion() async {
        guard hasAnswers, !tidying, !loadingSummary, !sending else { return }
        tidying = true
        tidyNotice = nil
        defer { tidying = false }
        do {
            try await api.tidyTodoDiscussion(id)
            await openSummary(generated: true)
        } catch {
            tidyNotice = "The server didn’t confirm the new summary. Check the saved summary before trying again."
        }
    }

    @MainActor private func openSummary(generated: Bool = false) async {
        guard !loadingSummary, !tidying || generated else { return }
        loadingSummary = true
        tidyNotice = nil
        defer { loadingSummary = false }
        do {
            summary = try await api.todoDiscussionSummary(id)
        } catch TaskManagerAPI.Failure.http(404) {
            tidyNotice = generated ? "Summary generated, but the file could not be opened." : "No saved summary yet."
        } catch {
            tidyNotice = generated ? "Summary generated, but the file could not be opened." : "Couldn’t open the saved summary."
        }
    }

    private func questionRow(_ row: TodoQuestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.question).font(.subheadline.weight(.semibold))
            Text(row.displayStatus).font(.caption).foregroundStyle(.secondary)
            if let answer = row.answer, !answer.isEmpty {
                ChatMarkdown(source: answer).equatable()
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("todo-question-\(row.id)")
    }

    private var questionForm: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Your question", text: $question, axis: .vertical)
                        .lineLimit(4...10)
                        .accessibilityIdentifier("todo-question-input")
                } footer: {
                    Text("The todo’s agent answers when it next processes this question.")
                }
            }
            .navigationTitle("Ask a question")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingQuestionForm = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Ask") {
                        showingQuestionForm = false
                        Task { await submit() }
                    }
                    .disabled(!(1...5000).contains(questionText.unicodeScalars.count))
                    .accessibilityIdentifier("todo-question-send")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @MainActor private func refresh() async -> Bool {
        guard !refreshing else { return false }
        refreshing = true
        defer { refreshing = false }
        do {
            let rows = try await api.todoQuestions(id)
            try Task.checkCancellation()
            guard !sending else { return false }
            questions = rows
            readFailed = false
            return true
        } catch {
            if !Task.isCancelled { readFailed = true }
            return false
        }
    }

    @MainActor private func submit() async {
        let text = questionText
        guard !sending, !deliveryUnconfirmed, (1...5000).contains(text.unicodeScalars.count) else { return }
        sending = true
        defer { sending = false }
        do {
            let row = try await api.askTodoQuestion(text, in: id)
            questions = (questions ?? []).filter { $0.id != row.id } + [row]
            question = ""
        } catch {
            deliveryUnconfirmed = true
        }
    }
}

private struct TodoConcurrencyView: View {
    let api: TaskManagerAPI
    @Environment(\.dismiss) private var dismiss
    @State private var current: Int?
    @State private var draft = 1
    @State private var loading = false
    @State private var saving = false
    @State private var error: String?
    @State private var showConfirmation = false
    private let limits = TaskManagerAPI.todoConcurrencyRange

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let applied = current {
                        LabeledContent("Current limit", value: applied.formatted())
                            .accessibilityIdentifier("todo-concurrency-current")
                        if !limits.contains(applied) && draft == applied {
                            Button("Set to \(limits.upperBound)") { draft = limits.upperBound }
                                .accessibilityIdentifier("todo-concurrency-replace")
                        } else {
                            Stepper(value: $draft, in: limits) {
                                LabeledContent("New limit", value: draft.formatted())
                            }
                            .accessibilityIdentifier("todo-concurrency-stepper")
                        }
                    } else if error == nil {
                        ProgressView("Loading Todo settings…")
                    }
                    if let message = error {
                        Text(message).foregroundStyle(.secondary)
                        Button("Reload settings") { Task { await load() } }
                    }
                } header: {
                    Text("Worker concurrency")
                } footer: {
                    Text("This limit applies to the whole server, including other devices. It controls how many todos the worker can process at once.")
                }
            }
            .disabled(loading || saving)
            .navigationTitle("Todo Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { showConfirmation = true }
                        .disabled(saving || loading || current == nil || draft == current || !limits.contains(draft))
                        .accessibilityIdentifier("todo-concurrency-save")
                }
            }
            .alert("Change server concurrency?", isPresented: $showConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button("Apply") { Task { await save() } }
            } message: {
                Text("Allow the server to process up to \(draft) todos at once.")
            }
            .interactiveDismissDisabled(saving)
            .task { await load() }
        }
    }

    @MainActor private func load() async {
        guard !loading, !saving else { return }
        loading = true
        defer { loading = false }
        do {
            let value = try await api.todoConcurrency()
            current = value
            draft = value
            error = nil
        } catch {
            if !Task.isCancelled { self.error = "Couldn’t load the server’s Todo settings." }
        }
    }

    @MainActor private func save() async {
        guard !loading, !saving, let original = current, draft != original else { return }
        saving = true
        defer { saving = false }
        let requested = draft
        do {
            let latest = try await api.todoConcurrency()
            guard latest == original else {
                current = latest
                draft = latest
                error = "The limit changed on the server. Review the current value and try again."
                return
            }
            let actual = try await api.saveTodoConcurrency(requested)
            current = actual
            draft = actual
            error = actual == requested ? nil : "The server returned a different limit."
        } catch {
            self.error = "The change wasn’t confirmed. Reload settings before trying again."
            current = nil
        }
    }
}

private struct NewTodoView: View {
    let isDemo: Bool
    var editing = false
    @Binding var draft: TodoDraft
    let save: @MainActor (TodoDraft) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?

    private var title: String { draft.title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $draft.title)
                    Picker("Priority", selection: $draft.priority) {
                        ForEach([-1, 0, 1, 2], id: \.self) { Text("P\($0)").tag($0) }
                    }
                }
                Section {
                    TextField("What should be done?", text: $draft.body, axis: .vertical)
                        .lineLimit(4...10)
                } header: {
                    Text("Brief")
                } footer: {
                    if editing {
                        Text("Saving updates the brief for the next worker step. It doesn’t resume a paused todo.")
                    } else if !isDemo {
                        Text("Creating a todo queues it for the server’s workers and may use its configured model budget.")
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .disabled(saving)
            .navigationTitle(editing ? "Edit Todo" : "New Todo")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        draft = TodoDraft()
                        dismiss()
                    }.disabled(saving)
                }
            }
            .pagePrimaryAction(editing ? "Save" : "Create", enabled: !saving && !title.isEmpty && title.unicodeScalars.count <= 300) {
                Task { await submit() }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    @MainActor private func submit() async {
        guard !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await save(TodoDraft(title: title, body: draft.body, priority: draft.priority))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
