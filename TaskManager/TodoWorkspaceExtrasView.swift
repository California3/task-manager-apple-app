import SwiftUI

struct TodoLinkConfirmation {
    let link: TodoSessionLink
    let confirm: () -> Void
}

struct TodoWorkspaceExtras: View {
    let api: TaskManagerAPI
    let item: WorkItem
    let usesInspectorPalette: Bool
    let openLinkedSession: ((String) -> Void)?

    let showWorkspaceFiles: () -> Void
    let requestUnlink: (TodoLinkConfirmation) -> Void

    @Environment(\.workspacePanePalette) private var palette
    @State private var links: [TodoSessionLink]?
    @State private var loadError: String?
    @State private var loading = false
    @State private var actionNotice: String?
    @State private var uncertain = false
    @State private var unlinking = false

    var body: some View {
        Section {
            if let links {
                if links.isEmpty {
                    Text("No linked session").foregroundStyle(.secondary)
                }
                ForEach(links) { link in
                    HStack {
                        if let openLinkedSession {
                            Button {
                                openLinkedSession(link.sid)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Label(link.sid, systemImage: "bubble.left.and.bubble.right")
                                        .font(.subheadline)
                                    Text(link.source == "owner" ? "Owner" : "Linked session")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("todo-linked-session-" + link.sid)
                        } else {
                            Text(link.sid).font(.subheadline)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            requestUnlink(.init(link: link) { Task { await unlink(link) } })
                        } label: {
                            Label("Unlink", systemImage: "minus.circle")
                                .font(.subheadline)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                        .disabled(unlinking || loading || uncertain || loadError != nil)
                        .accessibilityIdentifier("todo-unlink-" + link.sid)
                    }
                }
            } else if loading {
                ProgressView("Loading linked sessions…")
            }
            if let actionNotice {
                Text(actionNotice).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("todo-link-notice")
            }
            if let loadError { Text(loadError).font(.footnote).foregroundStyle(.secondary) }
            Button("Refresh linked sessions", systemImage: "arrow.clockwise") { Task { await load() } }
                .disabled(loading || unlinking)
                .accessibilityIdentifier("todo-links-refresh")
        } header: {
            Label("Linked sessions", systemImage: "link")
        }
        .listRowBackground(usesInspectorPalette ? palette.card : nil)
        .task(id: item.id) { await load() }


        Section {
            if let path = item.todoWorkspacePath, !path.isEmpty {
                Text(verbatim: path).font(.caption.monospaced()).textSelection(.enabled)
            }
            Button("Workspace files", systemImage: "folder", action: showWorkspaceFiles)
                .accessibilityIdentifier("todo-workspace-files")
        } header: {
            Label("Workspace", systemImage: "folder")
        }
        .listRowBackground(usesInspectorPalette ? palette.card : nil)


        if let overrides = item.todoModelOverrides, !overrides.isEmpty {
            Section {
                ForEach(overrides.keys.sorted(), id: \.self) { role in
                    LabeledContent(role.capitalized, value: overrides[role] ?? "")
                        .textSelection(.enabled)
                }
                Text("Per-todo overrides. Other worker roles use server model settings.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Label("Model overrides", systemImage: "cpu") }
            .listRowBackground(usesInspectorPalette ? palette.card : nil)
        }
    }

    @MainActor private func load() async {
        guard !loading, !unlinking else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await api.todoSessionLinks(item.id)
            try Task.checkCancellation()
            links = result
            loadError = nil
            actionNotice = nil
            uncertain = false
        } catch is CancellationError {
        } catch { loadError = error.localizedDescription }
    }

    @MainActor private func unlink(_ link: TodoSessionLink) async {
        guard !loading, !unlinking, !uncertain, loadError == nil else { return }
        unlinking = true
        defer { unlinking = false }
        do {
            links = try await api.unlinkTodoSession(link, from: item.id)
            actionNotice = "Session unlinked. The todo and workspace are kept."
        } catch TodoWorkspaceIssue.uncertain {
            uncertain = true
            actionNotice = TodoWorkspaceIssue.uncertain.localizedDescription
        } catch {
            uncertain = true
            actionNotice = error.localizedDescription
        }
    }
}

struct TodoWorkspaceFilesScreen: View {
    let api: TaskManagerAPI
    let id: WorkItem.ID
    @State private var files: [TodoWorkspaceFile]?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        List {
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                Button("Try Again") { Task { await reload() } }
            }
            if let files {
                if files.isEmpty { ContentUnavailableView("No workspace files", systemImage: "folder") }
                ForEach(files) { file in
                    NavigationLink {
                        TodoWorkspaceFileScreen(api: api, id: id, file: file)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(file.name, systemImage: "doc")
                            HStack {
                                Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                                Text(file.mtime, format: .dateTime.month().day().hour().minute())
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("todo-file-" + file.path)
                }
            } else if loading { ProgressView("Loading files…") }
        }
        .navigationTitle("Workspace files")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .refreshable { await reload() }
    }

    @MainActor private func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await api.todoWorkspaceFiles(id)
            try Task.checkCancellation()
            files = result
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}

private struct TodoWorkspaceFileScreen: View {
    let api: TaskManagerAPI
    let id: WorkItem.ID
    let file: TodoWorkspaceFile
    @State private var document: TodoWorkspaceDocument?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let error {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                    Button("Try Again") { Task { await reload() } }
                }
                if let document {
                    if document.truncated {
                        Label("Preview truncated by the server.", systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if file.path.lowercased().hasSuffix(".md") {
                        ChatMarkdown(source: document.text).equatable().textSelection(.enabled)
                            .accessibilityIdentifier("todo-file-preview")
                    } else {
                        Text(verbatim: document.text).font(.body.monospaced()).textSelection(.enabled)
                            .accessibilityIdentifier("todo-file-preview")
                    }
                } else if loading { ProgressView("Loading file…") }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(20).frame(maxWidth: .infinity)
        }
        .navigationTitle(file.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .refreshable { await reload() }
    }

    @MainActor private func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await api.todoWorkspaceFile(id, path: file.path)
            try Task.checkCancellation()
            document = result
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}
