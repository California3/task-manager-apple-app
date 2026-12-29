import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

struct NotebookEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.scenePhase) private var phase
    @FocusState private var titleFocused: Bool
    let api: TaskManagerAPI
    let name: String
    let wasNewNote: Bool
    let folder: String?
    let sync: NotebookLiveSync
    let onSaved: (TaskManagerAPI.NotebookNote) throws -> Void
    @State private var note: TaskManagerAPI.NotebookNote?
    @State private var title: String
    @State private var content: String
    @State private var syncedTitle: String
    @State private var syncedContent: String
    @State private var latestRemote: TaskManagerAPI.NotebookNote?
    @State private var remoteDeleted = false
    @State private var mergeConflict = false
    @State private var showsLatest = false
    @State private var acceptsLatest = false
    @State private var wantsLatestAfterDismiss = false
    @State private var readingRemote = false
    @State private var remoteReadID = UUID()
    @State private var controller = NotebookTextController()
    @State private var mode = Mode.markdown
    @State private var saving = false
    @State private var importing = false
    @State private var discard = false
    @State private var error: String?
    @State private var pending: [NotebookPendingAsset] = []
    @State private var choosingFiles = false
    @State private var choosingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var exporting = false
    @State private var exportDocument = MarkdownDocument(text: "")

    private enum Mode: String, CaseIterable, Identifiable {
        case markdown = "Markdown", split = "Split", preview = "Preview"
        var id: Self { self }
    }

    init(api: TaskManagerAPI, note: TaskManagerAPI.NotebookNote?, folder: String?, name: String,
         sync: NotebookLiveSync,
         onSaved: @escaping (TaskManagerAPI.NotebookNote) throws -> Void) {
        self.api = api; self.name = name; self.folder = folder; self.onSaved = onSaved
        self.sync = sync; self.wasNewNote = note == nil
        _note = State(initialValue: note)
        _title = State(initialValue: note?.title ?? "")
        _content = State(initialValue: note?.content ?? "")
        _syncedTitle = State(initialValue: note?.title ?? "")
        _syncedContent = State(initialValue: note?.content ?? "")
    }

    private var dirty: Bool { title != syncedTitle || content != syncedContent || !pending.isEmpty }
    private var busy: Bool { saving || importing }
    private var composing: Bool { titleFocused || controller.view?.markedTextRange != nil }
    // Saving is an explicit user action, not an indicator of the background
    // SSE connection or a delayed SwiftUI dirty-state update.
    private var canSave: Bool { !busy && !remoteDeleted }
    private struct RemoteReadTrigger: Equatable {
        let id: String?
        let revision: NotebookRefreshStamp?
        let busy: Bool
        let titleFocused: Bool
        let phase: ScenePhase
    }
    private var remoteReadTrigger: RemoteReadTrigger {
        .init(id: note?.id, revision: note?.id.map { sync.revision(for: $0) },
              busy: busy, titleFocused: titleFocused, phase: phase)
    }
    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let wide = geo.size.width >= 760
                VStack(alignment: .leading, spacing: 0) {
                    titleRow
                    modeSelector(wide: wide)
                    if mode != .preview || (mode == .split && wide) { formatBar }
                    remoteNotice
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(.red).padding(12)
                    }
                    if saving || importing {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(saving ? "Saving note…" : "Preparing attachments…").font(.caption)
                        }.padding(.horizontal, 14).padding(.vertical, 6)
                    }
                    if mode == .split && wide {
                        HStack(spacing: 0) {
                            sourcePane
                            Divider()
                            previewPane
                        }
                    } else if mode == .preview {
                        previewPane
                    } else {
                        sourcePane
                    }
                }
                .onChange(of: wide) { _, isWide in if !isWide && mode == .split { mode = .markdown } }
            }
            .workspacePaneCanvas(palette.detail)
            .navigationTitle(WorkspaceDesktopHost.isCatalyst ? "" : name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if targetEnvironment(macCatalyst)
                // The independent editor can inherit a split view's
                // principal title slot. Use the native leading toolbar
                // item instead to place its heading next to window controls.
                ToolbarItem(placement: .topBarLeading) {
                    Text(name).font(.headline).lineLimit(1).fixedSize()
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("notebook-editor-window-title")
                }
                #endif
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if dirty { discard = true } else { dismiss() } }.disabled(busy)
                }
                ToolbarItemGroup(placement: .confirmationAction) {
                    Menu {
                        Button("Export Markdown", systemImage: "square.and.arrow.up") {
                            exportDocument = .init(text: content)
                            exporting = true
                        }.disabled(pending.contains { content.contains($0.reference) })
                        Button("Copy Markdown", systemImage: "document.on.document") { UIPasteboard.general.string = content }
                        if let id = note?.id, let url = api.notebookLink(id) {
                            Button("Copy Link", systemImage: "link") {
                                UIPasteboard.general.string = url.absoluteString
                                UIAccessibility.post(notification: .announcement, argument: "Link copied")
                            }
                            .accessibilityIdentifier("notebook-editor-copy-link")
                        }
                    } label: { Label("Document actions", systemImage: "ellipsis.circle") }
                    Button("Save") { runSave() }.disabled(!canSave)
                        .keyboardShortcut("s", modifiers: .command)
                        .accessibilityIdentifier("notebook-editor-save")
                }
            }
            .alert("Discard unsaved changes?", isPresented: $discard) {
                Button("Keep Editing", role: .cancel) {}
                Button("Discard", role: .destructive) { dismiss() }
            } message: {
                Text(wasNewNote && note != nil ?
                     "A draft may already exist on the server if attachment saving started." :
                     "Changes that have not been saved will be lost.")
            }
            .task(id: phase) {
                if phase == .active { await sync.observe(api: api) }
            }
            .task(id: remoteReadTrigger) {
                guard phase == .active, !busy else { return }
                await reconcileRemote()
            }
            .fullScreenCover(isPresented: $showsLatest, onDismiss: {
                guard wantsLatestAfterDismiss else { return }
                wantsLatestAfterDismiss = false
                if dirty || composing { acceptsLatest = true }
                else if let latestRemote { adopt(latestRemote, discardDraft: true) }
            }) { latestPreview }
            .alert("Replace your draft with the latest version?", isPresented: $acceptsLatest) {
                Button("Keep Draft", role: .cancel) {}
                Button("Load Latest", role: .destructive) {
                    if let latestRemote { adopt(latestRemote, discardDraft: true); showsLatest = false }
                }
            } message: {
                Text("This discards your unsaved title, Markdown and staged attachments. No changes are sent to the server.")
            }
            .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { Task { await importFiles(urls) } }
                else if case .failure(let e) = result { error = e.localizedDescription }
            }
            .photosPicker(isPresented: $choosingPhotos, selection: $photos, maxSelectionCount: 10, matching: .images)
            .onChange(of: photos) { _, items in if !items.isEmpty { Task { await importPhotos(items) } } }
            .fileExporter(isPresented: $exporting, document: exportDocument,
                          contentType: MarkdownDocument.markdownType, defaultFilename: exportName) { result in
                if case .failure(let e) = result { error = e.localizedDescription }
            }
        }
        .interactiveDismissDisabled(dirty || busy)
    }

    private var exportName: String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = clean.map { "/\\:".contains($0) ? "-" : $0 }
        return clean.isEmpty ? "Note.md" : String(safe.prefix(90)) + ".md"
    }

    private var titleRow: some View {
        TextField("Title", text: $title)
            .focused($titleFocused)
            .font(.title2.bold())
            .padding(.horizontal, 20).padding(.vertical, 12)
            .disabled(busy).accessibilityIdentifier("notebook-editor-title")
    }

    private func modeSelector(wide: Bool) -> some View {
        Picker("Mode", selection: $mode) {
            Text("Markdown").tag(Mode.markdown)
            if wide { Text("Split").tag(Mode.split) }
            Text("Preview").tag(Mode.preview)
        }
        .pickerStyle(.segmented).frame(maxWidth: 360).frame(maxWidth: .infinity)
        .padding(.horizontal, 12).padding(.bottom, 10)
        .accessibilityIdentifier("notebook-editor-mode")
    }

    private var sourcePane: some View {
        NotebookMarkdownTextView(content: $content, controller: controller, enabled: !busy, onSave: runSave,
                                 onPaste: { bytes, name, mime in stage(bytes, name: name, mime: mime) })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty, !busy else { return false }
                Task { await importFiles(files) }; return true
            }
    }

    private var previewPane: some View {
        ScrollView {
            if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView("Nothing to preview", systemImage: "doc.richtext")
            } else {
                NotebookMarkdownPreview(source: content, api: api, noteID: note?.id, pending: pending,
                                        assetRevision: note?.id.map { sync.assetRevision(for: $0) })
                    .padding(20).frame(maxWidth: 760, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("notebook-editor-preview")
    }

    private var formatBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    actionLabel("Heading 1", icon: "textformat.size.larger", .heading1)
                    actionLabel("Heading 2", icon: "textformat.size", .heading2)
                    actionLabel("Heading 3", icon: "textformat.size.smaller", .heading3)
                } label: { Label("Heading", systemImage: "textformat.size").labelStyle(.iconOnly).frame(width: 36, height: 36) }
                .accessibilityIdentifier("notebook-format-heading")
                tool("Bold", icon: "bold", action: .bold)
                tool("Italic", icon: "italic", action: .italic)
                tool("Strikethrough", icon: "strikethrough", action: .strike)
                Divider().frame(height: 22)
                Menu {
                    actionLabel("Bullet List", icon: "list.bullet", .bullet)
                    actionLabel("Numbered List", icon: "list.number", .ordered)
                    actionLabel("Checklist", icon: "checklist", .checklist)
                    actionLabel("Block Quote", icon: "quote.opening", .quote)
                    actionLabel("Divider", icon: "minus", .divider)
                } label: { Label("Lists and blocks", systemImage: "list.bullet").labelStyle(.iconOnly).frame(width: 36, height: 36) }
                .accessibilityIdentifier("notebook-format-list")
                Menu {
                    actionLabel("Inline Code", icon: "chevron.left.forwardslash.chevron.right", .inlineCode)
                    actionLabel("Code Block", icon: "rectangle.and.text.magnifyingglass", .codeBlock)
                    actionLabel("Table", icon: "tablecells", .table)
                } label: { Label("Code and table", systemImage: "chevron.left.forwardslash.chevron.right").labelStyle(.iconOnly).frame(width: 36, height: 36) }
                .accessibilityIdentifier("notebook-format-code")
                tool("Link", icon: "link", action: .link)
                Menu {
                    Button("Choose Photos", systemImage: "photo") { choosingPhotos = true }
                    Button("Choose Files", systemImage: "paperclip") { choosingFiles = true }
                    actionLabel("Image URL", icon: "link", .imageLink)
                } label: { Label("Insert Attachment", systemImage: "paperclip").labelStyle(.iconOnly).frame(width: 36, height: 36) }
                .accessibilityIdentifier("notebook-format-attachment")
                Divider().frame(height: 22)
                Button("Undo", systemImage: "arrow.uturn.backward") { controller.undo() }.labelStyle(.iconOnly).frame(width: 36, height: 36)
                Button("Redo", systemImage: "arrow.uturn.forward") { controller.redo() }.labelStyle(.iconOnly).frame(width: 36, height: 36)
            }
            .font(.body.weight(.medium))
            .padding(.horizontal, 8)
        }
        .padding(.vertical, 4)
        .background(WorkspacePaneSurface(palette.grouped))
        .disabled(busy)
        .accessibilityIdentifier("notebook-format-bar")
    }

    private func tool(_ title: String, icon: String, action: NotebookMarkdownAction) -> some View {
        Button(title, systemImage: icon) { controller.apply(action) }
            .labelStyle(.iconOnly).frame(width: 36, height: 36)
            .accessibilityIdentifier("notebook-format-" + action.rawValue)
    }

    private func actionLabel(_ title: String, icon: String, _ action: NotebookMarkdownAction) -> some View {
        Button(title, systemImage: icon) { controller.apply(action) }
    }

    @MainActor private func stage(_ bytes: Data, name: String, mime: String) {
        let total = pending.reduce(0) { $0 + $1.bytes.count }
        guard !bytes.isEmpty, bytes.count <= ChatAttachment.maxBytes,
              total + bytes.count <= 100 * 1024 * 1024 else {
            error = "Each attachment must be up to 50 MB; a draft may hold up to 100 MB."
            return
        }
        let item = NotebookPendingAsset(name: name, mime: mime, bytes: bytes)
        pending.append(item)
        if mode == .preview { mode = .markdown }
        if let view = controller.view, view.window != nil {
            controller.insert(item.markdown)
        } else {
            if !content.isEmpty && !content.hasSuffix("\n") { content += "\n" }
            content += item.markdown + "\n"
        }
        error = nil
    }

    @MainActor private func importFiles(_ urls: [URL]) async {
        guard !busy else { return }
        importing = true; defer { importing = false }
        for url in urls.prefix(10) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentTypeKey])
                guard values.isRegularFile == true, let size = values.fileSize, size <= ChatAttachment.maxBytes else { throw ChatAttachment.Failure.size }
                let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
                stage(bytes, name: url.lastPathComponent, mime: values.contentType?.preferredMIMEType ?? "application/octet-stream")
            } catch { self.error = error.localizedDescription }
        }
    }

    @MainActor private func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !busy else { return }
        importing = true; defer { importing = false; photos = [] }
        for item in items {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw TaskManagerAPI.Failure.invalidResponse }
                let type = item.supportedContentTypes.first(where: { $0.conforms(to: .image) })
                let suffix = type?.preferredFilenameExtension ?? "png"
                stage(data, name: "Photo-" + UUID().uuidString.prefix(8) + "." + suffix,
                      mime: type?.preferredMIMEType ?? "image/png")
            } catch { self.error = error.localizedDescription }
        }
    }

    @MainActor private func runSave() {
        guard canSave else { return }
        // If the active native editor has input not yet reflected by a
        // toolbar refresh, read its committed buffer before taking the save
        // snapshot. Do not replace an inactive view's newer SwiftUI draft.
        if let editor = controller.view, editor.window != nil,
           editor.isFirstResponder || editor.markedTextRange != nil {
            if editor.markedTextRange != nil { editor.unmarkText() }
            guard editor.markedTextRange == nil else {
                error = "Finish converting the selected input before saving. Your draft is preserved."
                return
            }
            let visible = editor.text ?? ""
            if content != visible { content = visible }
        }
        saving = true
        error = nil
        // Ending title input commits the native field before the next main
        // actor turn. Mark the operation busy first so no reconciliation
        // can race with this explicit save or duplicate submission.
        titleFocused = false
        Task { @MainActor in
            await Task.yield()
            await persist()
        }
    }

    @MainActor private func persist() async {
        defer { saving = false }
        guard !remoteDeleted else { return }
        // Existing unchanged notes can always be closed with Save, but
        // must not issue a redundant revision write or overwrite remotely.
        if !dirty, let note {
            if wasNewNote {
                do { try onSaved(note) } catch { self.error = error.localizedDescription }
            } else {
                dismiss()
            }
            return
        }
        // The live stream can lag normal-route recovery by 15 seconds.
        // An explicit Save checks the authenticated normal path now rather
        // than disabling the button on a stale SSE status. Still no Bridge
        // notebook mutations and no retry of an ambiguous write.
        if sync.status == .directRequired {
            guard await api.normalRouteAvailable() else {
                error = "The normal server connection is unavailable. Your draft is preserved; retry Save when connected."
                return
            }
        }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = clean.isEmpty ? "Untitled" : clean
        do {
            // Removed references never result in an upload. A new note is
            // created only when Save is pressed, once, before its assets.
            pending.removeAll { !content.contains($0.reference) }
            if note == nil && pending.isEmpty {
                let created = try await api.newNotebookNote(title: finalTitle, content: content, folder: folder)
                try onSaved(created); return
            }
            if note == nil {
                let created = try await api.newNotebookNote(title: finalTitle, content: "", folder: folder)
                note = created
                // This receipt establishes the intentionally empty body.
                syncedTitle = created.title ?? finalTitle
                syncedContent = created.content ?? ""
            }
            guard let baseline = note, let id = baseline.id else { throw TaskManagerAPI.Failure.invalidResponse }
            if baseline.rev == nil || baseline.content == nil {
                // Missing a confirmed base revision is not permission to
                // silently treat a different remote body as our baseline.
                let fresh = try await api.notebookNote(id)
                guard fresh.rev != nil, fresh.content == syncedContent,
                      fresh.title == syncedTitle else {
                    latestRemote = fresh; mergeConflict = true; return
                }
                note = fresh
            }
            guard let baseline = note else { throw TaskManagerAPI.Failure.invalidResponse }
            for item in pending {
                let asset = try await api.uploadNotebookAsset(item.bytes, filename: item.name, mime: item.mime, in: id)
                // Persist replacement immediately in the draft. A subsequent
                // PUT failure never reuploads an already-received asset.
                content = content.replacingOccurrences(of: item.reference, with: asset.url)
                pending.removeAll { $0.id == item.id }
            }
            guard !content.contains("notebook-draft://") else { throw TaskManagerAPI.Failure.invalidResponse }
            let titleEdit = NotebookDraftPolicy.titleForSave(title, baseline: syncedTitle)
            // The exact last-confirmed revision and base body travel with
            // the edit. Never rebase a rejected draft blindly to force a PUT.
            let saved = try await api.updateNotebookNote(baseline, title: titleEdit, content: content)
            try onSaved(saved)
        } catch TaskManagerAPI.Failure.http(409) {
            mergeConflict = true
            error = nil
        } catch TaskManagerAPI.Failure.http(404) {
            error = "Couldn’t save. Checking whether the note still exists; your draft is preserved."
        } catch { self.error = error.localizedDescription }
    }

    @ViewBuilder private var remoteNotice: some View {
        if remoteDeleted {
            VStack(alignment: .leading, spacing: 5) {
                Label("Deleted elsewhere", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.orange)
                    .accessibilityIdentifier("notebook-remote-deleted-banner")
                Text("Your draft is still here. Saving to the deleted note is disabled. Copy or export Markdown before closing.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Copy Draft") { UIPasteboard.general.string = content }
                    if latestRemote != nil {
                        Button("View Latest") { showsLatest = true }
                            .accessibilityIdentifier("notebook-remote-latest")
                    } else {
                        Button("Check Again") { Task { await reconcileRemote() } }
                    }
                }
                .font(.caption.weight(.semibold))
                .disabled(busy || readingRemote)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.10))
        } else if latestRemote != nil || mergeConflict {
            VStack(alignment: .leading, spacing: 6) {
                Label(mergeConflict ? "Couldn’t merge automatically" : "Updated elsewhere",
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.orange)
                    .accessibilityIdentifier("notebook-remote-change-banner")
                Text(mergeConflict
                     ? "Your draft is unchanged. Review the latest version before deciding what to keep."
                     : "Your draft is unchanged. Save requests a server merge; your edited title, if any, takes precedence.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    if latestRemote != nil {
                        Button("View Latest") { showsLatest = true }
                            .accessibilityIdentifier("notebook-remote-latest")
                    } else {
                        Button("Check Latest") { Task { await reconcileRemote() } }
                    }
                    Button("Copy Draft") { UIPasteboard.general.string = content }
                }
                .font(.caption.weight(.semibold))
                .disabled(busy || readingRemote)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.10))
        }
        if sync.status == .retrying || sync.status == .directRequired {
            Label(sync.status == .directRequired ? "Notebook sync requires the normal server connection." : "Live sync interrupted. Retrying…",
                  systemImage: "icloud.slash")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .accessibilityIdentifier("notebook-live-sync-status")
        }
    }

    private var latestPreview: some View {
        NavigationStack {
            if let latestRemote {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(latestRemote.title ?? "Untitled")
                            .font(.largeTitle.bold()).textSelection(.enabled)
                        NotebookMarkdownPreview(source: latestRemote.content ?? "", api: api, noteID: latestRemote.id)
                    }
                    .padding(24).frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .workspacePaneCanvas(palette.detail)
                .navigationTitle("Latest Version").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { showsLatest = false }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Load Latest") {
                            wantsLatestAfterDismiss = true
                            showsLatest = false
                        }
                    }
                }
            } else {
                ContentUnavailableView("Latest version unavailable", systemImage: "doc")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { showsLatest = false } } }
            }
        }
    }

    @MainActor private func adopt(_ remote: TaskManagerAPI.NotebookNote, discardDraft: Bool = false) {
        if discardDraft { pending.removeAll() }
        syncedTitle = remote.title ?? ""
        syncedContent = remote.content ?? ""
        title = syncedTitle
        content = syncedContent
        note = remote
        latestRemote = nil
        remoteDeleted = false
        mergeConflict = false
        error = nil
    }

    @MainActor private func reconcileRemote() async {
        guard !busy, sync.status != .directRequired, let baseline = note, let id = baseline.id else { return }
        let request = UUID()
        remoteReadID = request
        readingRemote = true
        defer { if remoteReadID == request { readingRemote = false } }
        do {
            let fresh = try await api.notebookNote(id)
            guard !Task.isCancelled, remoteReadID == request, !busy, note?.id == id,
                  note?.rev == baseline.rev else { return }
            // A deleted session-note ID may later be re-created. It is a
            // different baseline; never silently merge a draft into it.
            if remoteDeleted { latestRemote = fresh; return }
            let disposition = NotebookDraftPolicy.disposition(
                baseRevision: baseline.rev, baseTitle: syncedTitle, baseContent: syncedContent,
                remoteRevision: fresh.rev, remoteTitle: fresh.title ?? "", remoteContent: fresh.content ?? "",
                dirtyOrComposing: dirty || composing || mergeConflict || showsLatest)
            switch disposition {
            case .stale: break
            case .metadataOnly:
                // Move and asset events need no body replacement and must not
                // alter the edit base or overwrite the editor's current input.
                note = fresh
            case .adopt: adopt(fresh)
            case .preserveDraft:
                latestRemote = fresh
            }
        } catch TaskManagerAPI.Failure.http(404) {
            guard !Task.isCancelled, remoteReadID == request, !busy, note?.id == id else { return }
            // Keep the editor mounted, even after deletion. Copy/export and
            // existing local input remain available until the user closes it.
            remoteDeleted = true; latestRemote = nil; mergeConflict = false; error = nil
        } catch {
            // A failed read is not a delete or a change. Keep the last note/
            // original revision and wait for the next live reconciliation.
        }
    }
}

private struct MarkdownDocument: FileDocument {
    static let markdownType = UTType(filenameExtension: "md") ?? .plainText
    static var readableContentTypes: [UTType] { [markdownType, .plainText] }
    let text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(data: configuration.file.regularFileContents ?? Data(), encoding: .utf8) ?? "" }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { .init(regularFileWithContents: Data(text.utf8)) }
}
