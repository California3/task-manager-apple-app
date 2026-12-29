import SwiftUI
import UIKit

// The Notebook plugin owns the server records. Local navigation never writes
// a duplicate note, and an edit carries the server revision and original body.
struct NotebookWorkspace: View {
    let api: TaskManagerAPI
    var session: Conversation? = nil
    let homeTarget: HomeNotebookTarget?
    let close: () -> Void
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var phase
    @State private var sync = NotebookLiveSync()
    @State private var activeListRequest = UUID()
    @State private var folders: [TaskManagerAPI.NotebookFolder] = []
    @State private var entries: [TaskManagerAPI.NotebookEntry] = []
    @State private var folder: FolderScope? = .all
    @State private var selected: String?
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var query = ""
    @State private var loading = true
    @State private var hasLoadedIndex = false
    @State private var error: String?
    @State private var folderEdit: FolderEdit?
    @State private var folderName = ""
    @State private var folderToDelete: TaskManagerAPI.NotebookFolder?
    @State private var editorToolbarIsolation = false
    @State private var newNote = false
    @State private var listRevision = UUID()
    @State private var resolvedHomeTarget = false
    @State private var preservingFolderSelection: FolderScope?

    private enum FolderScope: Hashable {
        case all, unfiled, named(String)
        var folderID: String? { if case .named(let id) = self { id } else { nil } }
        var accessibilityID: String {
            switch self {
            case .all: "notebook-scope-all"
            case .unfiled: "notebook-scope-unfiled"
            case .named(let id): "notebook-folder-" + id
            }
        }
    }

    private struct FolderEdit {
        let id: String?
    }

    init(api: TaskManagerAPI, session: Conversation? = nil, homeTarget: HomeNotebookTarget? = nil,
         close: @escaping () -> Void) {
        self.api = api
        self.session = session
        self.homeTarget = homeTarget
        self.close = close
        let targetID = session?.id ?? homeTarget?.noteID
        _selected = State(initialValue: targetID)
        _compactColumn = State(initialValue: targetID == nil ? .sidebar : .detail)
        if let homeTarget {
            _folder = State(initialValue: homeTarget.folderID.map(FolderScope.named) ?? .unfiled)
        }
    }

    private var filtered: [TaskManagerAPI.NotebookEntry] {
        entries.filter { entry in
            switch folder ?? .all {
            case .all: return true
            case .unfiled: return entry.folder == nil || !folders.contains(where: { $0.id == entry.folder })
            case .named(let id): return entry.folder == id
            }
        }
    }

    private var folderTitle: String {
        switch folder ?? .all {
        case .all: "All Notes"
        case .unfiled: "Unfiled"
        case .named(let id): folders.first(where: { $0.id == id })?.name ?? "Notes"
        }
    }

    // Both directory levels share one browsing surface in a split.
    // The outer screen retains the native sidebar/list surface roles.
    private var regularBrowsing: Bool { horizontalSizeClass != .compact }
    private var libraryCanvas: Color { regularBrowsing ? palette.directory : palette.grouped }

    // Match Artifact's desktop isolation: project the covered split to the
    // two-column title slot without changing the user's folder visibility.
    private var effectiveVisibility: Binding<NavigationSplitViewVisibility> {
        guard WorkspaceDesktopHost.isCatalyst else { return $visibility }
        return Binding(get: {
            guard editorToolbarIsolation else { return visibility }
            return visibility == .detailOnly ? .detailOnly : .doubleColumn
        }, set: { value in
            if !editorToolbarIsolation { visibility = value }
        })
    }

    private func isolateEditorToolbar(_ isolate: Bool) {
        guard WorkspaceDesktopHost.isCatalyst else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            editorToolbarIsolation = isolate
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: effectiveVisibility, preferredCompactColumn: $compactColumn) {
            List {
                Section("Library") {
                    scopeRow(.all, title: "All Notes", icon: "note.text", count: entries.count)
                    scopeRow(.unfiled, title: "Unfiled", icon: "tray", count: entries.filter { entry in
                        entry.folder == nil || !folders.contains(where: { $0.id == entry.folder })
                    }.count)
                }
                Section("Folders") {
                    ForEach(folders) { item in
                        scopeRow(.named(item.id), title: item.name, icon: "folder",
                                 count: entries.filter { $0.folder == item.id }.count)
                        .contextMenu {
                            Button("Rename", systemImage: "pencil") { folderName = item.name; folderEdit = FolderEdit(id: item.id) }
                            Button("Delete folder", systemImage: "trash", role: .destructive) { folderToDelete = item }
                        }
                    }
                    Button {
                        folderName = ""; folderEdit = FolderEdit(id: nil)
                    } label: {
                        Label("New Folder", systemImage: "folder.badge.plus")
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, regularBrowsing ? 9 : 0)
                            .padding(.vertical, regularBrowsing ? 9 : 0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .workspaceSplitDirectoryRow(regularBrowsing)
                    .accessibilityIdentifier("notebook-new-folder")
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(regularBrowsing ? .hidden : .automatic)
            .navigationTitle("Notebook")
            .navigationSplitViewColumnWidth(min: 170, ideal: 220, max: 270)
            .toolbar { ToolbarItem(placement: .cancellationAction) { closeButton } }
            .workspacePaneCanvas(libraryCanvas)
        } content: {
            List {
                if hasLoadedIndex, let message = syncMessage {
                    Label(message, systemImage: "icloud.slash")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("notebook-live-sync-status")
                        .workspaceSplitDirectoryRow()
                }
                if let error, hasLoadedIndex {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                        .workspaceSplitDirectoryRow()
                }
                if !hasLoadedIndex {
                    if !loading, let error {
                        ContentUnavailableView {
                            Label("Couldn’t load notes", systemImage: "note.text")
                        } description: { Text(error) } actions: {
                            Button("Retry") { Task { await load() } }
                        }
                        .workspaceSplitDirectoryRow()
                    }
                    // Initial loading is painted on the pane, not inserted
                    // into the selectable directory as a fake list item.
                } else if filtered.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "No Notes" : "No matching notes", systemImage: "note.text")
                        .workspaceSplitDirectoryRow()
                } else {
                    ForEach(filtered) { entry in
                        Button {
                            selected = entry.id
                            compactColumn = .detail
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.title?.isEmpty == false ? entry.title! : "Untitled")
                                    .font(.subheadline.weight(.semibold)).lineLimit(2)
                                if let timestamp = entry.updatedAt {
                                    Text(Date(timeIntervalSince1970: timestamp), style: .relative)
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                if let snippet = entry.excerpt, !snippet.isEmpty {
                                    Text(snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                            .foregroundStyle(.primary)
                            .padding(.vertical, 7)
                            .padding(.horizontal, 9)
                            .workspaceDirectorySelection(selected == entry.id)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected == entry.id ? .isSelected : [])
                        .workspaceSplitDirectoryRow()
                        .accessibilityIdentifier("notebook-note-" + entry.id)
                        .contextMenu {
                            if let url = api.notebookLink(entry.id) {
                                Button("Copy Link", systemImage: "link") {
                                    UIPasteboard.general.string = url.absoluteString
                                    UIAccessibility.post(notification: .announcement, argument: "Link copied")
                                }
                                .accessibilityIdentifier("notebook-row-copy-link")
                            }
                        }
                    }
                }
            }
            .workspaceSplitDirectoryStyle(true)
            .overlay(alignment: .top) {
                if !hasLoadedIndex && loading {
                    NotebookLoadingSkeleton(kind: .directory)
                }
            }
            .workspaceBottomSearch(query: $query, prompt: "Search Notes", id: "notebook-search",
                                   dockEnabled: horizontalSizeClass != .compact && !WorkspaceDesktopHost.isMac)
            .refreshable { await load() }
            .navigationTitle(folderTitle)
            .navigationBarTitleDisplayMode(.inline)
            .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 340)
            .toolbar {
                if horizontalSizeClass == .compact || visibility == .doubleColumn {
                    ToolbarItem(placement: .cancellationAction) { closeButton }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New Note", systemImage: "square.and.pencil") { isolateEditorToolbar(true); newNote = true }
                        .accessibilityIdentifier("notebook-new-note")
                }
            }
            .workspacePaneCanvas(palette.directory)
        } detail: {
            NavigationStack {
                if let selected {
                    NotebookDetail(api: api, id: selected, session: session?.id == selected ? session : nil,
                                   folders: folders, sync: sync, isolateEditorToolbar: isolateEditorToolbar, onChange: { listRevision = UUID() },
                                   onDelete: { self.selected = nil; listRevision = UUID(); compactColumn = .content })
                    .id(selected)
                } else {
                    ContentUnavailableView("Select a Note", systemImage: "note.text",
                                           description: Text("Choose a note to read or edit it."))
                }
            }
            .toolbar {
                if horizontalSizeClass == .compact || visibility == .detailOnly {
                    ToolbarItem(placement: .cancellationAction) { closeButton }
                }
            }
            .workspacePaneCanvas(palette.detail)
        }
        .navigationSplitViewStyle(.balanced)
        // Only the paint extends behind the native split-view host; each
        // column retains its own canvas, native controls and safe areas.
        .background {
            if regularBrowsing { palette.detail.ignoresSafeArea(.container) }
        }
        // Own the keyboard overlay in this presented page. It follows the
        // mobile keyboard’s safe area; Mac uses a native inline search field.
        .modifier(WorkspaceSearchHost())
        .modifier(IndependentWorkspaceLinkRouter(api: api, close: close))
        .task(id: phase) {
            if phase == .active { await sync.observe(api: api) }
        }
        .task(id: Query(text: query, revision: listRevision, remoteRevision: sync.indexRevision)) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(280)) }
            guard !Task.isCancelled else { return }
            // Keep the last successful list if the plugin is only reachable
            // through its unsupported Bridge path. Reconcile on reconnect.
            if hasLoadedIndex, sync.status == .directRequired { return }
            await load()
        }
        .onChange(of: folder) { _, next in
            if let retained = preservingFolderSelection, next == retained {
                preservingFolderSelection = nil
                return
            }
            preservingFolderSelection = nil
            if next != nil { compactColumn = .content }
            selected = nil
        }
        .onChange(of: selected) { _, next in if next != nil { compactColumn = .detail } }
        .alert(folderEdit?.id == nil ? "New Folder" : "Rename Folder",
               isPresented: Binding(get: { folderEdit != nil }, set: { if !$0 { folderEdit = nil } }),
               presenting: folderEdit) { edit in
            TextField("Folder name", text: $folderName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                Task { await perform { try await api.saveNotebookFolder(id: edit.id, name: name) } }
            }.disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("Delete folder?", isPresented: Binding(get: { folderToDelete != nil }, set: { if !$0 { folderToDelete = nil } }),
               presenting: folderToDelete) { item in
            Button("Cancel", role: .cancel) {}
            Button("Delete Folder", role: .destructive) {
                Task { await perform { try await api.deleteNotebookFolder(item.id) }; if folder == .named(item.id) { folder = .all } }
            }
        } message: { item in
            Text("Delete “\(item.name)”? Its notes will be moved to Unfiled.")
        }
        .fullScreenCover(isPresented: $newNote, onDismiss: { isolateEditorToolbar(false) }) {
            NotebookEditor(api: api, note: nil, folder: folder?.folderID, name: "New Note", sync: sync) { result in
                guard let id = result.id else { throw TaskManagerAPI.Failure.invalidResponse }
                selected = id
                compactColumn = .detail
                listRevision = UUID()
                newNote = false
            }
        }
    }

    private struct Query: Hashable { let text: String; let revision: UUID; let remoteRevision: UUID }
    private var syncMessage: String? {
        switch sync.status {
        case .retrying: "Live sync interrupted. Retrying…"
        case .directRequired: "Notebook sync requires the normal server connection."
        default: nil
        }
    }
    private var closeButton: some View {
        Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly)
            .accessibilityIdentifier("notebook-close")
    }

    private func scopeRow(_ scope: FolderScope, title: String, icon: String, count: Int) -> some View {
        let active = (folder ?? .all) == scope
        return Button {
            folder = scope
            // All Notes is already selected at launch. Selecting it again
            // still advances into the compact directory.
            compactColumn = .content
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: regularBrowsing ? 20 : nil)
                    .accessibilityHidden(true)
                Text(title)
                    .font(regularBrowsing ? .subheadline : .body)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 3)
                if hasLoadedIndex {
                    Text(count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else if loading {
                    Capsule().fill(Color.primary.opacity(0.10))
                        .frame(width: 14, height: 7)
                        .accessibilityHidden(true)
                }
                if horizontalSizeClass == .compact {
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, regularBrowsing ? 9 : 0)
            .padding(.vertical, regularBrowsing ? 9 : 0)
            .workspaceDirectorySelection(regularBrowsing && active)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(scope.accessibilityID)
        .workspaceSplitDirectoryRow(regularBrowsing)
    }

    @MainActor private func load() async {
        let request = UUID()
        activeListRequest = request
        loading = true
        let q = query
        defer { if activeListRequest == request, !Task.isCancelled { loading = false } }
        do {
            async let list = api.notebookEntries(query: q)
            async let groups = api.notebookFolders()
            let result = try await (list, groups)
            guard !Task.isCancelled, activeListRequest == request, query == q else { return }
            entries = result.0
            folders = result.1
            hasLoadedIndex = true
            if let target = homeTarget, !resolvedHomeTarget, selected == target.noteID {
                // The note may have moved since Home fetched its metadata.
                // Resolve its actual folder from the fresh index, but keep
                // the original note ID selected even if it is now missing.
                let existing = entries.first(where: { $0.id == target.noteID })
                let scope: FolderScope
                if let existing {
                    if let id = existing.folder, folders.contains(where: { $0.id == id }) { scope = .named(id) }
                    else { scope = .unfiled }
                } else { scope = .all }
                if folder != scope {
                    preservingFolderSelection = scope
                    folder = scope
                }
                compactColumn = .detail
                resolvedHomeTarget = true
            } else if case .named(let id) = folder, !folders.contains(where: { $0.id == id }) {
                // A remote folder deletion must not destroy the selected
                // note's detail (or its independent dirty editor).
                if selected != nil { preservingFolderSelection = .all }
                folder = .all
            }
            error = nil
        } catch {
            if !Task.isCancelled, activeListRequest == request { self.error = error.localizedDescription }
        }
    }

    @MainActor private func perform(_ action: () async throws -> Void) async {
        do { try await action(); listRevision = UUID(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct NotebookDetail: View {
    let api: TaskManagerAPI
    let id: String
    let session: Conversation?
    let folders: [TaskManagerAPI.NotebookFolder]
    let sync: NotebookLiveSync
    let isolateEditorToolbar: (Bool) -> Void
    let onChange: () -> Void
    let onDelete: () -> Void
    @Environment(\.workspacePanePalette) private var palette
    @State private var note: TaskManagerAPI.NotebookNote?
    @State private var activeRead = UUID()
    @State private var loading = true
    @State private var missing = false
    @State private var error: String?
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var mutating = false
    @State private var mergedReceipt = false

    private struct ReadTrigger: Hashable {
        let revision: NotebookRefreshStamp
        let editing: Bool
        let mutating: Bool
    }

    var body: some View {
        Group {
            if let note {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let session {
                            Label(session.displayTitle, systemImage: "bubble.left")
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        } else if let folderID = note.folder, let folder = folders.first(where: { $0.id == folderID }) {
                            Label(folder.name, systemImage: "folder")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .accessibilityIdentifier("notebook-detail-folder")
                        } else {
                            Label("Unfiled", systemImage: "tray")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .accessibilityIdentifier("notebook-detail-folder")
                        }
                        Text(note.title?.isEmpty == false ? note.title! : "Untitled")
                            .font(.largeTitle.bold()).textSelection(.enabled)
                            .accessibilityIdentifier("notebook-detail-title")
                        if let error {
                            Label(error, systemImage: "exclamationmark.circle")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if mergedReceipt {
                            Label("Merged changes from another device.", systemImage: "checkmark.circle")
                                .font(.footnote).foregroundStyle(.secondary)
                                .accessibilityIdentifier("notebook-merged-banner")
                        }
                        if let body = note.content, !body.isEmpty {
                            NotebookMarkdownPreview(source: body, api: api, noteID: note.id,
                                                    assetRevision: sync.assetRevision(for: id))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("notebook-detail-content")
                        } else {
                            Text("No content yet").font(.body).foregroundStyle(.secondary)
                        }
                    }
                    .padding(24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                }
                .refreshable { await load() }
            } else if loading {
                NotebookLoadingSkeleton(kind: .detail)
            } else if missing, let session {
                ContentUnavailableView {
                    Label("Session Note", systemImage: "note.text")
                } description: {
                    Text("There is no Notebook note for “\(session.displayTitle)” yet.")
                } actions: {
                    Button("Create Session Note") { Task { await ensure(session) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(mutating)
                        .accessibilityIdentifier("session-note-create")
                    if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
                }
            } else {
                ContentUnavailableView {
                    Label("Couldn’t open note", systemImage: "note.text")
                } description: { Text(error ?? "This note is no longer available.") } actions: {
                    Button("Retry") { Task { await load() } }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .workspacePaneCanvas(palette.detail)
        .navigationTitle(session == nil ? "Note" : "Session Note")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let note {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Edit Note", systemImage: "square.and.pencil") {
                        activeRead = UUID()
                        isolateEditorToolbar(true)
                        editing = true
                    }
                        .disabled(note.rev == nil || mutating)
                        .accessibilityIdentifier("notebook-edit-note")
                    Menu {
                        Menu("Move to Folder", systemImage: "folder") {
                            Button("Unfiled") { Task { await move(nil) } }
                            ForEach(folders) { folder in Button(folder.name) { Task { await move(folder.id) } } }
                        }
                        Button("Copy Markdown", systemImage: "document.on.document") { UIPasteboard.general.string = note.content ?? "" }
                        if let id = note.id, let url = api.notebookLink(id) {
                            Button("Copy Link", systemImage: "link") {
                                UIPasteboard.general.string = url.absoluteString
                                UIAccessibility.post(notification: .announcement, argument: "Link copied")
                            }
                            .accessibilityIdentifier("notebook-copy-link")
                        }
                        Button("Delete Note", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                    } label: { Label("Note actions", systemImage: "ellipsis.circle") }
                    .disabled(mutating)
                }
            }
        }
        .task(id: ReadTrigger(revision: sync.revision(for: id), editing: editing, mutating: mutating)) {
            guard !editing, !mutating else { return }
            if note != nil, sync.status == .directRequired { return }
            await load()
        }
        .fullScreenCover(isPresented: $editing, onDismiss: { isolateEditorToolbar(false) }) {
            if let note {
                NotebookEditor(api: api, note: note, folder: note.folder, name: "Edit Note", sync: sync) { saved in
                    // Refreshes from the detail are suspended while editing,
                    // so a late delete or update cannot unmount the editor.
                    activeRead = UUID()
                    self.note = saved
                    mergedReceipt = saved.merged == true
                    error = nil
                    onChange()
                    editing = false
                }
            }
        }
        .alert("Delete note?", isPresented: $confirmingDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task {
                    mutating = true; defer { mutating = false }
                    do { try await api.deleteNotebookNote(id); onDelete() }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { Text("This deletes the shared Notebook document on the server.") }
    }

    @MainActor private func load() async {
        guard !editing else { return }
        let request = UUID()
        activeRead = request
        loading = note == nil && !missing
        defer { if activeRead == request { loading = false } }
        do {
            let result = try await api.notebookNote(id)
            guard !Task.isCancelled, activeRead == request, !editing else { return }
            // Keep the existing ScrollView identity and reading position.
            // Reject a delayed older revision, not a newer server snapshot.
            if let old = note?.rev, let fresh = result.rev, fresh < old { return }
            note = result; missing = false; error = nil
        } catch TaskManagerAPI.Failure.http(404) {
            guard !Task.isCancelled, activeRead == request, !editing else { return }
            if note != nil { error = "This note was deleted elsewhere." }
            missing = true; note = nil; mergedReceipt = false
        } catch {
            if !Task.isCancelled, activeRead == request, !editing { self.error = error.localizedDescription }
        }
    }

    @MainActor private func ensure(_ session: Conversation) async {
        mutating = true; defer { mutating = false }
        do { note = try await api.ensureSessionNotebook(session); missing = false; error = nil; onChange() }
        catch { self.error = error.localizedDescription }
    }

    @MainActor private func move(_ folder: String?) async {
        mutating = true; defer { mutating = false }
        do { try await api.moveNotebookNote(id, folder: folder); await load(); onChange() }
        catch { self.error = error.localizedDescription }
    }
}

// Native pane silhouettes, with the same quiet bounded pulse as Chat history.
// They have no model IDs, selection targets or fake content, and disappear
// as soon as the real index/document (including a valid empty index) arrives.
private struct NotebookLoadingSkeleton: View {
    enum Kind { case directory, detail }
    let kind: Kind

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    private var rowScale: CGFloat { min(max(scale, 1), 1.35) }

    var body: some View {
        GeometryReader { geometry in
            if reduceMotion || phase != .active {
                silhouettes(size: geometry.size, timestamp: nil)
            } else {
                TimelineView(.animation(minimumInterval: 0.05)) { frame in
                    silhouettes(size: geometry.size, timestamp: frame.date)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind == .directory ? "Loading notes" : "Loading note")
        .accessibilityIdentifier(kind == .directory ? "notebook-index-loading" : "notebook-detail-loading")
        .allowsHitTesting(false)
    }

    @ViewBuilder private func silhouettes(size: CGSize, timestamp: Date?) -> some View {
        let gutter: CGFloat = kind == .directory ? 23 : 24
        let width = max(0, min(size.width, kind == .directory ? size.width : 760) - 2 * gutter)
        if width >= 40 {
            switch kind {
            case .directory:
                // The placeholder spacing mirrors the title, timestamp and
                // excerpt of the native directory row, rather than a card.
                let rowHeight = 64 * rowScale
                let rows = max(1, min(7, Int(max(0, size.height - 18) / rowHeight)))
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<rows, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 7 * rowScale) {
                            line(width: width * [0.78, 0.58, 0.85, 0.65, 0.72, 0.52, 0.68][index], height: 11)
                            line(width: min(65 * rowScale, width * 0.40), height: 6, subdued: true)
                            line(width: width * [0.91, 0.76, 0.63, 0.88, 0.70, 0.80, 0.61][index], height: 8, subdued: true)
                        }
                        .frame(width: width, height: rowHeight, alignment: .leading)
                        .opacity(pulse(index, timestamp))
                    }
                }
                .padding(.top, 9)
                .padding(.horizontal, gutter)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            case .detail:
                VStack(alignment: .leading, spacing: 19 * rowScale) {
                    line(width: min(100 * rowScale, width * 0.46), height: 10, subdued: true)
                        .opacity(pulse(0, timestamp))
                    line(width: min(360 * rowScale, width * 0.82), height: 27)
                        .opacity(pulse(1, timestamp))
                        .padding(.bottom, 6 * rowScale)
                    ForEach(0..<3, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 12 * rowScale) {
                            line(width: width * 0.94, height: 9)
                            line(width: width * 0.88, height: 9)
                            line(width: width * [0.70, 0.54, 0.82][index], height: 9)
                        }
                        .opacity(pulse(index + 2, timestamp))
                    }
                }
                .padding(gutter)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
    }

    private func line(width: CGFloat, height: CGFloat, subdued: Bool = false) -> some View {
        Capsule()
            .fill(Color.primary.opacity(subdued ? 0.075 : 0.13))
            .frame(width: width, height: height * rowScale)
    }

    private func pulse(_ index: Int, _ timestamp: Date?) -> Double {
        guard let timestamp else { return 1 }
        let offset = timestamp.timeIntervalSinceReferenceDate - Double(index) * 0.13
        let moment = offset.truncatingRemainder(dividingBy: 2.8)
        guard moment >= 0, moment < 1.8 else { return 0.70 }
        return 0.70 + 0.30 * (1 - cos(2 * .pi * moment / 1.8)) / 2
    }
}
