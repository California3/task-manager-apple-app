import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

struct NotebookEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    let api: TaskManagerAPI
    let name: String
    let initialTitle: String
    let initialContent: String
    let folder: String?
    let onSaved: (TaskManagerAPI.NotebookNote) throws -> Void
    @State private var note: TaskManagerAPI.NotebookNote?
    @State private var title: String
    @State private var content: String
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
         onSaved: @escaping (TaskManagerAPI.NotebookNote) throws -> Void) {
        self.api = api; self.name = name; self.folder = folder; self.onSaved = onSaved
        initialTitle = note?.title ?? ""; initialContent = note?.content ?? ""
        _note = State(initialValue: note)
        _title = State(initialValue: note?.title ?? "")
        _content = State(initialValue: note?.content ?? "")
    }

    private var dirty: Bool { title != initialTitle || content != initialContent || !pending.isEmpty }
    private var busy: Bool { saving || importing }
    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let wide = geo.size.width >= 760
                VStack(alignment: .leading, spacing: 0) {
                    titleRow
                    modeSelector(wide: wide)
                    if mode != .preview || (mode == .split && wide) { formatBar }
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
            .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
                    } label: { Label("Document actions", systemImage: "ellipsis.circle") }
                    Button("Save") { runSave() }.disabled(busy || !dirty)
                        .keyboardShortcut("s", modifiers: .command)
                        .accessibilityIdentifier("notebook-editor-save")
                }
            }
            .alert("Discard unsaved changes?", isPresented: $discard) {
                Button("Keep Editing", role: .cancel) {}
                Button("Discard", role: .destructive) { dismiss() }
            } message: {
                Text(note != nil && initialTitle.isEmpty && initialContent.isEmpty ?
                     "A draft may already exist on the server if attachment saving started." :
                     "Changes that have not been saved will be lost.")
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
                NotebookMarkdownPreview(source: content, api: api, noteID: note?.id, pending: pending)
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
        .background(palette.grouped)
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

    private func runSave() {
        guard !busy, dirty else { return }
        Task { await persist() }
    }

    @MainActor private func persist() async {
        guard !busy, dirty else { return }
        saving = true; error = nil; defer { saving = false }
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
            }
            guard let baseline = note, let id = baseline.id else { throw TaskManagerAPI.Failure.invalidResponse }
            if baseline.rev == nil || baseline.content == nil { note = try await api.notebookNote(id) }
            guard let baseline = note else { throw TaskManagerAPI.Failure.invalidResponse }
            for item in pending {
                let asset = try await api.uploadNotebookAsset(item.bytes, filename: item.name, mime: item.mime, in: id)
                // Persist replacement immediately in the draft. A subsequent
                // PUT failure never reuploads an already-received asset.
                content = content.replacingOccurrences(of: item.reference, with: asset.url)
                pending.removeAll { $0.id == item.id }
            }
            guard !content.contains("notebook-draft://") else { throw TaskManagerAPI.Failure.invalidResponse }
            let saved = try await api.updateNotebookNote(baseline, title: finalTitle, content: content)
            try onSaved(saved)
        } catch TaskManagerAPI.Failure.http(409) {
            error = "Updated on another device. Your draft is preserved; copy your changes before reopening the latest version."
        } catch { self.error = error.localizedDescription }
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
