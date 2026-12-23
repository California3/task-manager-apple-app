import SwiftUI
import UIKit

// The Notebook plugin owns the server records. Local navigation never writes
// a duplicate note, and an edit carries the server revision and original body.
struct NotebookWorkspace: View {
    let api: TaskManagerAPI
    var session: Conversation? = nil
    let close: () -> Void
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var folders: [TaskManagerAPI.NotebookFolder] = []
    @State private var entries: [TaskManagerAPI.NotebookEntry] = []
    @State private var folder: FolderScope? = .all
    @State private var selected: String?
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var query = ""
    @State private var loading = false
    @State private var error: String?
    @State private var folderEdit: FolderEdit?
    @State private var folderName = ""
    @State private var folderToDelete: TaskManagerAPI.NotebookFolder?
    @State private var newNote = false
    @State private var listRevision = UUID()

    private enum FolderScope: Hashable {
        case all, unfiled, named(String)
        var folderID: String? { if case .named(let id) = self { id } else { nil } }
    }

    private struct FolderEdit {
        let id: String?
    }

    init(api: TaskManagerAPI, session: Conversation? = nil, close: @escaping () -> Void) {
        self.api = api
        self.session = session
        self.close = close
        _selected = State(initialValue: session?.id)
        _compactColumn = State(initialValue: session == nil ? .sidebar : .detail)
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

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $compactColumn) {
            List(selection: $folder) {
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
                    Button("New Folder", systemImage: "folder.badge.plus") {
                        folderName = ""; folderEdit = FolderEdit(id: nil)
                    }
                    .accessibilityIdentifier("notebook-new-folder")
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Notebook")
            .navigationSplitViewColumnWidth(min: 170, ideal: 220, max: 270)
            .toolbar { ToolbarItem(placement: .cancellationAction) { closeButton } }
            .workspacePaneCanvas(palette.grouped)
        } content: {
            List(selection: $selected) {
                if let error {
                    Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.secondary)
                }
                if loading && entries.isEmpty {
                    ProgressView("Loading notes…")
                } else if filtered.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "No Notes" : "No matching notes", systemImage: "note.text")
                } else {
                    ForEach(filtered) { entry in
                        NavigationLink(value: entry.id) {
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
                            .padding(.vertical, 7)
                            .padding(.horizontal, 9)
                            .workspaceDirectorySelection(selected == entry.id)
                        }
                        .workspaceSplitDirectoryRow()
                        .accessibilityIdentifier("notebook-note-" + entry.id)
                    }
                }
            }
            .listStyle(.plain)
            .workspaceBottomSearch(query: $query, prompt: "Search Notes", id: "notebook-search")
            .refreshable { await load() }
            .navigationTitle(folderTitle)
            .navigationBarTitleDisplayMode(.inline)
            .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 340)
            .toolbar {
                if horizontalSizeClass == .compact || visibility == .doubleColumn {
                    ToolbarItem(placement: .cancellationAction) { closeButton }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New Note", systemImage: "square.and.pencil") { newNote = true }
                        .accessibilityIdentifier("notebook-new-note")
                }
            }
            .workspacePaneCanvas(palette.directory)
        } detail: {
            NavigationStack {
                if let selected {
                    NotebookDetail(api: api, id: selected, session: session?.id == selected ? session : nil,
                                   folders: folders, onChange: { listRevision = UUID() },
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
        .task(id: Query(text: query, revision: listRevision)) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(280)) }
            guard !Task.isCancelled else { return }
            await load()
        }
        .onChange(of: folder) { _, next in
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
        .fullScreenCover(isPresented: $newNote) {
            NotebookEditor(title: "", content: "", name: "New Note") { title, content in
                let result = try await api.newNotebookNote(title: title, content: content, folder: folder?.folderID)
                guard let id = result.id else { throw TaskManagerAPI.Failure.invalidResponse }
                selected = id
                compactColumn = .detail
                listRevision = UUID()
                newNote = false
            }
        }
    }

    private struct Query: Hashable { let text: String; let revision: UUID }
    private var closeButton: some View {
        Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly)
            .accessibilityIdentifier("notebook-close")
    }

    private func scopeRow(_ scope: FolderScope, title: String, icon: String, count: Int) -> some View {
        NavigationLink(value: scope) {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Text(count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    @MainActor private func load() async {
        loading = true
        let q = query
        defer { if !Task.isCancelled { loading = false } }
        do {
            async let list = api.notebookEntries(query: q)
            async let groups = api.notebookFolders()
            let result = try await (list, groups)
            guard !Task.isCancelled, query == q else { return }
            entries = result.0
            folders = result.1
            if case .named(let id) = folder, !folders.contains(where: { $0.id == id }) { folder = .all }
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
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
    let onChange: () -> Void
    let onDelete: () -> Void
    @Environment(\.workspacePanePalette) private var palette
    @State private var note: TaskManagerAPI.NotebookNote?
    @State private var loading = true
    @State private var missing = false
    @State private var error: String?
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var mutating = false
    @State private var webPage: ScopedPluginRoute?

    var body: some View {
        Group {
            if let note {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let session {
                            Label(session.displayTitle, systemImage: "bubble.left")
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Text(note.title?.isEmpty == false ? note.title! : "Untitled")
                            .font(.largeTitle.bold()).textSelection(.enabled)
                            .accessibilityIdentifier("notebook-detail-title")
                        if let error { Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.secondary) }
                        if let body = note.content, !body.isEmpty {
                            ChatMarkdown(source: body).frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("notebook-detail-content")
                        } else {
                            Text("No content yet").font(.body).foregroundStyle(.secondary)
                        }
                    }
                    .padding(24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                }
                .refreshable { await load() }
            } else if loading {
                ProgressView("Loading note…")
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
                    Button("Edit Note", systemImage: "square.and.pencil") { editing = true }
                        .disabled(note.rev == nil || mutating)
                        .accessibilityIdentifier("notebook-edit-note")
                    Menu {
                        Menu("Move to Folder", systemImage: "folder") {
                            Button("Unfiled") { Task { await move(nil) } }
                            ForEach(folders) { folder in Button(folder.name) { Task { await move(folder.id) } } }
                        }
                        Button("Copy Markdown", systemImage: "document.on.document") { UIPasteboard.general.string = note.content ?? "" }
                        Button("Open Web Editor", systemImage: "globe") { openWebEditor() }
                        Button("Delete Note", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                    } label: { Label("Note actions", systemImage: "ellipsis.circle") }
                    .disabled(mutating)
                }
            }
        }
        .task { await load() }
        .fullScreenCover(item: $webPage, onDismiss: { Task { await load(); onChange() } }) { page in
            PluginWebPage(route: page, api: api)
        }
        .fullScreenCover(isPresented: $editing) {
            if let note {
                NotebookEditor(title: note.title ?? "", content: note.content ?? "", name: "Edit Note") { title, content in
                    let saved = try await api.updateNotebookNote(note, title: title, content: content)
                    self.note = saved
                    error = saved.merged == true ? "Merged changes from another device." : nil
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

    private func openWebEditor() {
        let root = api.baseURL.appendingPathComponent("plugins", isDirectory: true).appendingPathComponent("notebook", isDirectory: true)
        guard var parts = URLComponents(url: root, resolvingAgainstBaseURL: false) else { return }
        parts.fragment = "note=" + id
        if let url = parts.url { webPage = ScopedPluginRoute.recognize(url, base: api.baseURL) }
    }

    @MainActor private func load() async {
        loading = note == nil; defer { loading = false }
        do { let result = try await api.notebookNote(id); guard !Task.isCancelled else { return }; note = result; missing = false; error = nil }
        catch TaskManagerAPI.Failure.http(404) { if !Task.isCancelled { missing = true; note = nil } }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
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

private struct NotebookEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    let name: String
    let initialTitle: String
    let initialContent: String
    let save: (String, String) async throws -> Void
    @State private var title: String
    @State private var content: String
    @State private var preview = false
    @State private var saving = false
    @State private var discard = false
    @State private var error: String?

    init(title: String, content: String, name: String, save: @escaping (String, String) async throws -> Void) {
        self.name = name
        initialTitle = title; initialContent = content
        _title = State(initialValue: title); _content = State(initialValue: content)
        self.save = save
    }

    private var dirty: Bool { title != initialTitle || content != initialContent }
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Title", text: $title).font(.title2.bold()).padding(.horizontal, 16).padding(.top, 12)
                    .accessibilityIdentifier("notebook-editor-title")
                Picker("Mode", selection: $preview) {
                    Text("Markdown").tag(false)
                    Text("Preview").tag(true)
                }.pickerStyle(.segmented).frame(maxWidth: 320).frame(maxWidth: .infinity)
                if let error {
                    Label(error, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                        .padding(.horizontal)
                }
                if preview {
                    ScrollView {
                        ChatMarkdown(source: content).frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    }
                } else {
                    TextEditor(text: $content).font(.body).scrollContentBackground(.hidden)
                        .padding(.horizontal, 12).accessibilityIdentifier("notebook-editor-content")
                }
            }
            .padding(12).frame(maxWidth: 820).frame(maxWidth: .infinity, maxHeight: .infinity)
            .workspacePaneCanvas(palette.detail)
            .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if dirty { discard = true } else { dismiss() } }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            saving = true; defer { saving = false }
                            do {
                                let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
                                try await save(clean.isEmpty ? "Untitled" : clean, content)
                            } catch TaskManagerAPI.Failure.http(409) {
                                error = "Updated on another device. Your draft is preserved; copy your changes before reopening the latest version."
                            } catch { self.error = error.localizedDescription }
                        }
                    }.disabled(saving || !dirty).accessibilityIdentifier("notebook-editor-save")
                }
            }
            .alert("Discard unsaved changes?", isPresented: $discard) {
                Button("Keep Editing", role: .cancel) {}
                Button("Discard", role: .destructive) { dismiss() }
            }
        }
        .interactiveDismissDisabled(dirty || saving)
    }
}
