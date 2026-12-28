import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct NativeGlobalFilesView: View {
    @Environment(\.workspacePanePalette) private var palette
    let api: TaskManagerAPI
    let homeFileID: String?
    @State private var query = GlobalFileQuery()
    @State private var catalog: GlobalFileCatalog?
    @State private var failure: String?
    @State private var generation = 0
    @State private var selecting = false
    @State private var upload: UploadSelection?
    @State private var taskFilter = false
    @State private var stagedTask = ""
    @State private var showingPickerError = false
    @State private var selected: GlobalFile?
    @State private var homeFile: GlobalFile?
    @State private var homeFailure: String?
    @State private var homeGeneration = 0
    @State private var homeSelectionActive = true

    init(api: TaskManagerAPI, homeFileID: String? = nil) {
        self.api = api
        self.homeFileID = homeFileID
    }

    private struct UploadSelection: Identifiable {
        let url: URL
        var id: URL { url }
    }
    private struct LoadID: Equatable {
        let query: GlobalFileQuery
        let generation: Int
    }

    var body: some View {
        ModuleSplitViewport { layout in
            if !layout.split && homeFileID != nil {
                // The Home route already occupies a navigation entry. Reuse
                // it for the file itself instead of pushing another page.
                if let file = selected ?? homeFile {
                    GlobalFileDetail(api: api, initial: file, embedded: false) { removed(file) }
                        .id(file.id)
                } else {
                    homePreview
                        .navigationTitle("Preview")
                }
            } else {
                catalogWorkspace(layout: layout)
            }
        }
        .task(id: homeGeneration) { await loadHomeFile() }
    }

    private func catalogWorkspace(layout: ModuleSplitLayout) -> some View {
        Group {
            if layout.split {
                layout.columns {
                    fileList(split: true)
                        .workspaceBottomSearch(query: $query.text, prompt: "Search files", id: "global-files-bottom-search")
                        .workspacePaneCanvas(palette.directory)
                } detail: {
                    if let selected {
                        GlobalFileDetail(api: api, initial: selected, embedded: true) { removed(selected) }
                            .id(selected.id)
                            .accessibilityIdentifier("global-files-inline-detail")
                    } else if homeFileID != nil && homeSelectionActive {
                        homePreview
                    } else {
                        emptyPreview
                    }
                }
            } else {
                fileList(split: false)
                    .widePageRail(.directory)
                    .searchable(text: $query.text, prompt: "Search files")
            }
        }
        .navigationTitle("Files")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Source", selection: $query.source) {
                        Text("All sources").tag("")
                        ForEach(catalog?.facets.sources ?? [], id: \.self) { Text($0).tag($0) }
                    }
                    Button {
                        stagedTask = query.taskID
                        taskFilter = true
                    } label: {
                        Label(query.taskID.isEmpty ? "Filter by task ID…" : "Task: \(query.taskID)", systemImage: "checklist")
                    }
                    if !query.source.isEmpty || !query.taskID.isEmpty {
                        Button("Clear filters") { query.source = ""; query.taskID = "" }
                    }
                } label: {
                    Image(systemName: query.source.isEmpty && query.taskID.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("File filters")
            }
        }
        .pagePrimaryAction("Upload", icon: "square.and.arrow.up", identifier: "global-files-upload") { selecting = true }
        .alert("Filter by task ID", isPresented: $taskFilter) {
            TextField("Task ID", text: $stagedTask).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("Apply") { query.taskID = stagedTask }
            Button("Cancel", role: .cancel) {}
        }
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url): upload = UploadSelection(url: url)
            case .failure: showingPickerError = true
            }
        }
        .alert("Couldn’t open the selected file", isPresented: $showingPickerError) { Button("OK", role: .cancel) {} }
        .sheet(item: $upload) { selection in
            GlobalFileUploadScreen(api: api, url: selection.url) { generation += 1 }
        }
        .modifier(BridgeVisibleRefresh(api: api, interval: 60, resources: ["files"]) {
            if query == GlobalFileQuery() { await load(query) }
        })
        .task(id: LoadID(query: query, generation: generation)) {
            let filter = query
            if !filter.text.isEmpty {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            await load(filter)
        }
    }

    @ViewBuilder private var homePreview: some View {
        if let homeFailure {
            ContentUnavailableView {
                Label("Couldn’t open file", systemImage: "doc.badge.exclamationmark")
            } description: {
                Text(homeFailure)
            } actions: {
                Button("Retry") { homeGeneration += 1 }
                    .accessibilityIdentifier("home-global-file-retry")
            }
            .accessibilityIdentifier("home-global-file-error")
        } else {
            ProgressView("Opening file…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("home-global-file-loading")
        }
    }

    @MainActor private func loadHomeFile() async {
        guard let id = homeFileID, homeFile == nil else { return }
        homeFailure = nil
        do {
            let file = try await api.globalFile(id: id)
            try Task.checkCancellation()
            guard file.id == id else { throw TaskManagerAPI.Failure.invalidResponse }
            homeFile = file
            // A user selection during an outstanding request wins.
            if homeSelectionActive { selected = file }
        } catch {
            if !Task.isCancelled { homeFailure = error.localizedDescription }
        }
    }

    private var emptyPreview: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 27, weight: .medium)).foregroundStyle(Color.accentColor)
                .frame(width: 60, height: 60)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))
                .accessibilityHidden(true)
            Text("Select a file").font(.title3.weight(.semibold))
            Text("Open a preview, inspect file information or save the original.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 240)
        }
        .padding(28)
        .background(palette.card, in: RoundedRectangle(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.06)) }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspacePaneSurface(palette.grouped))
    }

    @ViewBuilder private func fileList(split: Bool) -> some View {
        if let catalog {
            VStack(spacing: 0) {
                if split && !catalog.files.isEmpty {
                    WorkspaceDirectoryHeading(title: catalogHeading, summary: catalogSummary(catalog))
                        .accessibilityIdentifier("global-files-directory-heading")
                }
                catalogList(catalog, split: split)
            }
        } else if let failure {
            ContentUnavailableView {
                Label("Couldn’t load files", systemImage: "folder.badge.questionmark")
            } description: {
                Text(failure)
            } actions: {
                Button("Retry") { generation += 1 }
            }
        } else {
            ProgressView("Loading files…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var catalogHeading: Text {
        Text(query.source.isEmpty && query.taskID.isEmpty ? "Recent files" : "Filtered files")
    }

    private func catalogSummary(_ catalog: GlobalFileCatalog) -> Text {
        let count = catalog.files.count
        let total = catalog.facets.totalCount
        let size = ByteCountFormatter.string(fromByteCount: catalog.facets.totalSize, countStyle: .file)
        return Text(count == total ? "\(total) files · \(size)" : "\(count) of \(total) files")
    }

    private func catalogList(_ catalog: GlobalFileCatalog, split: Bool) -> some View {
        List {
            if let failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.circle")
                    Button("Retry") { generation += 1 }
                }
            }
            if split, query == GlobalFileQuery(), let homeFile,
               !catalog.files.contains(where: { $0.id == homeFile.id }) {
                WorkspaceDirectorySection("Opened from Home") {
                    splitRow(homeFile)
                }
            }
            if catalog.files.isEmpty {
                ContentUnavailableView(
                    query.text.isEmpty ? "No matching files" : "No search results",
                    systemImage: "folder",
                    description: Text("Change the filters or upload a file.")
                )
            } else {
                Section {
                    ForEach(catalog.files) { file in
                        if split {
                            splitRow(file)
                        } else {
                            NavigationLink {
                                GlobalFileDetail(api: api, initial: file, embedded: false) { removed(file) }
                            } label: { fileRow(file) }
                                .accessibilityIdentifier("global-file-\(file.id)")
                        }
                    }
                } header: {
                    if !split {
                        VStack(alignment: .leading, spacing: 3) {
                            catalogHeading.font(.headline).foregroundStyle(.primary)
                            catalogSummary(catalog).font(.caption).foregroundStyle(.secondary)
                        }
                        .textCase(nil).padding(.bottom, 5)
                    }
                } footer: {
                    if catalog.files.count == 200 { Text("Showing the newest 200 matches. Search or filter to find other files.") }
                }
            }
        }
        .workspaceSplitDirectoryStyle(split)
        .scrollContentBackground(split ? .hidden : .automatic)
        .refreshable { await load(query) }
        .accessibilityIdentifier("global-files-catalog")
    }

    private func splitRow(_ file: GlobalFile) -> some View {
        let active = selected?.id == file.id
        return Button {
            homeSelectionActive = false
            selected = file
        } label: {
            fileRow(file)
                .padding(.horizontal, 10)
                .workspaceDirectorySelection(active)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .workspaceSplitDirectoryRow()
        .accessibilityIdentifier("global-file-\(file.id)")
    }

    private func fileRow(_ file: GlobalFile) -> some View {
        HStack(spacing: 11) {
            Image(systemName: file.previewKind.icon)
                .font(.body.weight(.semibold)).foregroundStyle(file.previewKind.tint)
                .frame(width: 35, height: 35)
                .background(file.previewKind.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(file.filename).font(.body.weight(.medium)).lineLimit(2)
                HStack(spacing: 7) {
                    Text(file.typeBadge).font(.caption2.weight(.semibold))
                        .foregroundStyle(file.previewKind.tint)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(file.previewKind.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
                    Text(file.bytes).font(.caption).foregroundStyle(.secondary)
                }
                let context = [file.source, file.taskId].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                if !context.isEmpty {
                    Text(context).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private func removed(_ file: GlobalFile) {
        if selected?.id == file.id { selected = nil; homeSelectionActive = false }
        if homeFile?.id == file.id { homeFile = nil }
        if let catalog {
            self.catalog = GlobalFileCatalog(files: catalog.files.filter { $0.id != file.id }, facets: catalog.facets)
        }
        generation += 1
    }

    @MainActor private func load(_ filter: GlobalFileQuery) async {
        do {
            let result = try await api.globalFiles(filter)
            guard !Task.isCancelled, filter == query else { return }
            catalog = result
            if let selected, selected.id != homeFile?.id,
               !result.files.contains(where: { $0.id == selected.id }) { self.selected = nil }
            failure = nil
        } catch {
            if !Task.isCancelled, filter == query { failure = error.localizedDescription }
        }
    }
}

private extension GlobalFile {
    enum PreviewKind {
        case archive, text, image, document, unavailable
        var tint: Color {
            switch self {
            case .archive: .orange
            case .text: .blue
            case .image: .purple
            case .document: .indigo
            case .unavailable: .secondary
            }
        }
        var icon: String {
            switch self {
            case .archive: "archivebox"
            case .text: "doc.text"
            case .image: "photo"
            case .document: "doc.richtext"
            case .unavailable: "doc"
            }
        }
    }

    var typeBadge: String {
        let ext = (filename as NSString).pathExtension
        return ext.isEmpty ? "File" : ext.uppercased()
    }
    var bytes: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
    var mime: String { contentType?.split(separator: ";").first?.lowercased() ?? "" }
    var previewKind: PreviewKind {
        let lower = filename.lowercased()
        let ext = (lower as NSString).pathExtension
        if ["zip", "tar", "tgz", "tbz2", "txz", "jar", "whl", "egg"].contains(ext)
            || [".tar.gz", ".tar.bz2", ".tar.xz"].contains(where: lower.hasSuffix)
            || ["application/zip", "application/x-tar"].contains(mime) { return .archive }
        let type = UTType(filenameExtension: ext)
        if ["svg", "xml", "html"].contains(ext) { return .text }
        if type?.conforms(to: .image) == true || mime.hasPrefix("image/") { return .image }
        if ["pdf", "xlsx", "xls", "numbers", "docx", "doc", "pages", "ppt", "pptx", "key", "rtf"].contains(ext) { return .document }
        if isServerText || type?.conforms(to: .text) == true
            || ["txt", "md", "log", "jsonl", "ndjson", "csv", "tsv", "ini", "cfg", "yml", "yaml", "toml", "sh", "swift", "py", "js", "ts", "css"].contains(ext) { return .text }
        return .unavailable
    }
    var isServerText: Bool {
        mime.hasPrefix("text/") || ["application/json", "application/xml", "application/yaml", "application/x-yaml", "application/toml", "application/x-ndjson"].contains(mime)
    }
}

private struct GlobalFileInspectorCanvas: ViewModifier {
    @Environment(\.workspacePanePalette) private var palette
    let embedded: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if embedded { content.workspacePaneCanvas(palette.grouped) }
        else { content.background(WorkspacePaneSurface(palette.grouped)) }
    }
}

private struct GlobalFileInspectorCard: ViewModifier {
    @Environment(\.workspacePanePalette) private var palette
    let embedded: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if embedded { content.background(palette.card, in: RoundedRectangle(cornerRadius: 16)) }
        else { content.background(.background, in: RoundedRectangle(cornerRadius: 16)) }
    }
}

private struct GlobalFileDetail: View {
    @Environment(\.workspacePanePalette) private var palette
    let api: TaskManagerAPI
    let initial: GlobalFile
    let embedded: Bool
    let didDelete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var metadata: GlobalFile?
    @State private var copy: WorkspaceFileLocalCopy?
    @State private var previewCopy: WorkspaceFileLocalCopy?
    @State private var representation: WorkspaceFileRepresentation?
    @State private var archive: GlobalFileArchive?
    @State private var loading = true
    @State private var loadError: String?
    @State private var previewLimit = false
    @State private var generation = 0
    @State private var exporting = false
    @State private var saving = false
    @State private var saved = false
    @State private var linkCopied = false
    @State private var showingChatReference = false
    @State private var deletePrompt = false
    @State private var deleting = false
    @State private var operationError: String?
    @State private var operation: Task<Void, Never>?
    private var file: GlobalFile { metadata ?? initial }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                fileHeader
                if embedded { inlineActions }
                Button("Add reference to Chat…", systemImage: "bubble.left") {
                    showingChatReference = true
                }
                .buttonStyle(.bordered)
                .disabled(metadata == nil || saving || deleting)
                .accessibilityIdentifier("global-file-add-chat-reference")
                previewSection
                metadataCard
            }
            .padding(embedded ? 24 : 16)
            .frame(maxWidth: 1_000)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if saved || linkCopied {
                Label(linkCopied ? "Download link copied" : "Saved to Files", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .labelStyle(.titleAndIcon)
                    .frame(maxWidth: 1_000, alignment: .leading)
                    .padding(.horizontal, embedded ? 24 : 16)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(WorkspacePaneSurface(palette.grouped))
                    .accessibilityIdentifier(linkCopied ? "global-file-link-receipt" : "global-file-save-receipt")
            }
        }
        .modifier(GlobalFileInspectorCanvas(embedded: embedded))
        .modifier(GlobalFileDetailToolbar(embedded: embedded, saving: saving,
                                          canSave: !saving && !deleting,
                                          save: save, actions: AnyView(actionsMenu)))
        .task(id: generation) { await load() }
        .onDisappear { operation?.cancel() }
        .navigationDestination(isPresented: $showingChatReference) {
            GlobalFileReferencePicker(api: api, file: file)
        }
        .sheet(isPresented: exportBinding(fullScreen: false)) { exportPicker }
        .fullScreenCover(isPresented: exportBinding(fullScreen: true)) { exportPicker }
        .alert("Permanently delete this file?", isPresented: $deletePrompt) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(file.filename) will be removed from the shared server. Existing references to it may stop working.")
        }
        .alert("File operation failed", isPresented: Binding(get: { operationError != nil },
              set: { if !$0 { operationError = nil } })) {
            Button("OK", role: .cancel) { operationError = nil }
        } message: { Text(operationError ?? "") }
    }

    private func exportBinding(fullScreen: Bool) -> Binding<Bool> {
        Binding(get: { exporting && (sizeClass == .compact) == fullScreen },
                set: { if !$0 { exporting = false } })
    }

    @ViewBuilder private var exportPicker: some View {
        if let copy {
            WorkspaceFileExporter(copy: copy) { saved = $0; linkCopied = false; exporting = false }
        }
    }

    private var fileHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: file.previewKind.icon)
                .font(.title2.weight(.semibold)).foregroundStyle(file.previewKind.tint)
                .frame(width: 48, height: 48)
                .background(file.previewKind.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(file.filename).font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("\(file.typeBadge) · \(file.bytes)").font(.subheadline).foregroundStyle(.secondary)
                if let description = file.description, !description.isEmpty {
                    Text(description).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var actionsMenu: some View {
        Menu {
            if let link = api.globalFileDownloadURL(id: file.id) {
                Button("Copy Download Link", systemImage: "link") {
                    UIPasteboard.general.setItems([[UTType.url.identifier: link]], options: [.localOnly: true])
                    linkCopied = true
                }
                .accessibilityIdentifier("global-file-copy-download-link")
            }
            Button("Delete from server…", systemImage: "trash", role: .destructive) { deletePrompt = true }
                .disabled(deleting || saving || metadata == nil)
        } label: { Image(systemName: "ellipsis.circle") }
            .accessibilityLabel("File actions")
            .accessibilityIdentifier("global-file-actions")
    }

    private var inlineActions: some View {
        HStack(spacing: 12) {
            Button(saving ? "Downloading…" : "Save to Files", systemImage: "square.and.arrow.down", action: save)
                .buttonStyle(.borderedProminent).disabled(saving || deleting)
                .accessibilityIdentifier("global-file-save")
            actionsMenu.buttonStyle(.bordered)
        }
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Preview").font(.headline).accessibilityAddTraits(.isHeader)
            preview
        }
        .padding().frame(maxWidth: .infinity, alignment: .leading)
        .modifier(GlobalFileInspectorCard(embedded: embedded))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.06)).allowsHitTesting(false) }
    }

    private var metadataCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("File information").font(.headline).accessibilityAddTraits(.isHeader)
            meta("Size", file.bytes)
            meta("Type", file.contentType)
            meta("Source", file.source)
            meta("Task ID", file.taskId)
            if let uploadedAt = file.uploadedAt { meta("Uploaded", uploadedAt.formatted(date: .abbreviated, time: .shortened)) }
            DisclosureGroup("Technical details") {
                VStack(alignment: .leading, spacing: 10) {
                    meta("File ID", file.id)
                    meta("Sender", file.senderIp)
                    meta("SHA-256", file.sha256)
                    meta("SHA-1", file.sha1)
                    meta("MD5", file.md5)
                }.padding(.vertical, 5)
            }.font(.subheadline)
        }
        .padding().frame(maxWidth: .infinity, alignment: .leading)
        .modifier(GlobalFileInspectorCard(embedded: embedded))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.06)).allowsHitTesting(false) }
    }

    @ViewBuilder private func meta(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(label) {
                Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
            }.font(.footnote)
        }
    }

    @ViewBuilder private var preview: some View {
        if loading {
            ProgressView("Opening preview…").frame(maxWidth: .infinity, minHeight: 150)
        } else if let loadError {
            VStack(alignment: .leading, spacing: 8) {
                Label("Couldn’t open preview", systemImage: "doc.badge.exclamationmark")
                Text(loadError).font(.footnote).foregroundStyle(.secondary)
                Button("Retry preview") { generation += 1 }
            }
        } else if let archive {
            Text(archive.members.count >= 800 ? "First 800 archive entries" : "\(archive.members.count) entries")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(archive.members.indices, id: \.self) { index in
                let member = archive.members[index]
                HStack {
                    Label(member.path, systemImage: member.isDir ? "folder" : "doc")
                    Spacer(minLength: 8)
                    if !member.isDir {
                        Text(ByteCountFormatter.string(fromByteCount: member.size, countStyle: .file)).foregroundStyle(.secondary)
                    }
                }.font(.subheadline).padding(.vertical, 4)
                Divider()
            }
        } else if let representation {
            switch representation {
            case .text(let source, let shortened):
                if shortened || previewLimit { truncated }
                Text(verbatim: source).font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("global-file-text")
            case .grid(let grid):
                if grid.shortened || previewLimit { truncated }
                ScrollView(.horizontal) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(grid.rows.indices, id: \.self) { row in
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(0..<grid.columnCount, id: \.self) { column in
                                    let value = grid.rows[row].indices.contains(column) ? grid.rows[row][column] : ""
                                    Text(verbatim: String(value.prefix(500))).lineLimit(3)
                                        .font(.subheadline.weight(row == 0 ? .semibold : .regular))
                                        .padding(9).frame(width: 140, alignment: .leading)
                                }
                            }
                            .background(row == 0 ? Color.primary.opacity(0.06) : .clear)
                            Divider()
                        }
                    }
                }.accessibilityIdentifier("global-file-grid")
            case .image(let image):
                Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(file.filename)
            case .quickLook:
                if let previewCopy { WorkspaceQuickLook(url: previewCopy.url).frame(minHeight: 500) }
            case .unavailable:
                noPreview
            }
        } else {
            noPreview
        }
    }

    private var truncated: some View {
        Text("Preview is limited. Save the original to view the full file.")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private var noPreview: some View {
        Label("Use Save to Files to open the original.", systemImage: "doc")
            .font(.subheadline).foregroundStyle(.secondary)
    }

    @MainActor private func load() async {
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            let fresh = try await api.globalFile(id: initial.id)
            try Task.checkCancellation()
            guard fresh.id == initial.id else { throw TaskManagerAPI.Failure.invalidResponse }
            metadata = fresh
            switch fresh.previewKind {
            case .archive:
                archive = try await api.globalFileArchive(id: fresh.id)
            case .unavailable:
                return
            case .text, .image, .document:
                let candidate = try WorkspaceFileLocalCopy(path: "./" + fresh.localName)
                if fresh.size > 32 * 1024 * 1024 {
                    guard fresh.previewKind == .text, fresh.isServerText else { return }
                    let text = try await api.globalFileTextPreview(id: fresh.id)
                    try Task.checkCancellation()
                    try Data(text.utf8).write(to: candidate.url)
                    previewLimit = true
                } else {
                    try await api.downloadGlobalFile(id: fresh.id, textPreview: fresh.previewKind == .text, to: candidate.url)
                    previewLimit = fresh.previewKind == .text && fresh.size > 1_048_576
                }
                try Task.checkCancellation()
                let decoded = await Task.detached(priority: .userInitiated) {
                    WorkspaceFileRepresentation.make(from: candidate.url, forceText: fresh.previewKind == .text)
                }.value
                try Task.checkCancellation()
                previewCopy = candidate
                representation = decoded
            }
        } catch {
            if !Task.isCancelled { loadError = error.localizedDescription }
        }
    }

    private func save() {
        saved = false
        if copy != nil { exporting = true; return }
        saving = true
        let selected = file
        operation = Task {
            defer { saving = false }
            do {
                let candidate = try WorkspaceFileLocalCopy(path: "./" + selected.localName)
                try await api.downloadGlobalFile(id: selected.id, to: candidate.url)
                try Task.checkCancellation()
                copy = candidate
                exporting = true
            } catch {
                if !Task.isCancelled { operationError = error.localizedDescription }
            }
        }
    }

    private func delete() {
        deleting = true
        let id = file.id
        operation = Task {
            defer { deleting = false }
            do {
                try await api.deleteGlobalFile(id: id)
                try Task.checkCancellation()
                didDelete()
                if !embedded { dismiss() }
            } catch {
                if !Task.isCancelled { operationError = error.localizedDescription }
            }
        }
    }
}

private struct GlobalFileDetailToolbar: ViewModifier {
    let embedded: Bool
    let saving: Bool
    let canSave: Bool
    let save: () -> Void
    let actions: AnyView

    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content.navigationTitle("Preview").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { actions } }
                .pagePrimaryAction(saving ? "Downloading…" : "Save to Files", icon: "square.and.arrow.down",
                                   identifier: "global-file-save", enabled: canSave, action: save)
        }
    }
}

private struct GlobalFileReferencePicker: View {
    let api: TaskManagerAPI
    let file: GlobalFile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @State private var chats: [Conversation]?
    @State private var selected: Conversation?
    @State private var receipt: String?
    @State private var failure: String?
    @State private var busy = false
    @State private var unconfirmed = false
    @State private var confirming = false

    var body: some View {
        List {
            Section {
                Label(file.filename, systemImage: "doc")
                Text("Adds a small file with a link to the original. No chat message is sent and a paused session stays paused.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let receipt, let selected {
                Section {
                    Label("Reference added", systemImage: "checkmark.circle")
                        .accessibilityIdentifier("global-file-reference-added")
                    LabeledContent("Session", value: selected.displayTitle)
                    Text(verbatim: receipt).font(.caption.monospaced()).textSelection(.enabled)
                }
            } else if let chats {
                Section("Choose a session") {
                    if chats.isEmpty { Text("No unlocked local sessions").foregroundStyle(.secondary) }
                    ForEach(chats) { chat in
                        Button {
                            selected = chat
                            confirming = true
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: chat.displayTitle)
                                Text(chat.running == true ? "Running · " + chat.id : "Not running · " + chat.id)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .disabled(busy || unconfirmed)
                        .accessibilityIdentifier("global-file-reference-chat-" + chat.id)
                    }
                }
            } else if failure == nil {
                ProgressView("Loading sessions…")
            }
            if let failure { Text(failure).foregroundStyle(.secondary) }
            if busy { ProgressView("Adding reference…") }
        }
        .listStyle(.insetGrouped)
        .widePageRail(.settings, paneOwnsBackground: true)
        .workspacePaneCanvas(palette.grouped)
        .navigationBarBackButtonHidden(busy)
        .navigationTitle("Add reference to Chat")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(busy) }
        }
        .alert("Add this file reference?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) { selected = nil }
            Button("Add reference") { add() }
        } message: {
            Text("Add a reference to \(file.filename) to \(selected?.displayTitle ?? ""). No message will be sent.")
        }
        .task {
            do {
                chats = try await api.conversations().filter(\.canReceiveFileReference)
                    .sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
            } catch {
                if !Task.isCancelled { failure = "Couldn’t load Chat sessions. Go back and try again." }
            }
        }
    }

    private func add() {
        guard !busy, !unconfirmed, receipt == nil, let selected else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                receipt = try await api.addGlobalFileReference(file, to: selected)
            } catch {
                if case GlobalFileReferenceError.unknownReceipt = error { unconfirmed = true }
                failure = error.localizedDescription
            }
        }
    }
}

private struct GlobalFileUploadScreen: View {
    let api: TaskManagerAPI
    let url: URL
    let onComplete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var description = ""
    @State private var source = ""
    @State private var taskID = ""
    @State private var busy = false
    @State private var attempted = false
    @State private var uncertain = false
    @State private var fraction: Double?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Selected file") {
                    Label(url.lastPathComponent, systemImage: "doc")
                    Text("Files are checked for duplicates before their bytes are sent. If interrupted, reselect the same file and use the same metadata to resume.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Optional metadata") {
                    TextField("Description", text: $description)
                    TextField("Source", text: $source)
                    TextField("Task ID", text: $taskID).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                .disabled(attempted)
                if busy {
                    Section("Progress") {
                        if let fraction {
                            ProgressView(value: fraction) { Text(fraction < 1 ? "Uploading…" : "Verifying on server…") }
                        } else {
                            ProgressView("Checking file…")
                        }
                    }
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("Upload file")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(attempted ? "Close" : "Cancel") { dismiss() }.disabled(busy) }
            }
            .pagePrimaryAction(busy ? "Uploading…" : (attempted ? "Resume upload" : "Upload"), icon: "square.and.arrow.up",
                               identifier: "global-file-upload-confirm", enabled: !busy && !uncertain) { send() }
        }.interactiveDismissDisabled(busy)
    }

    private func send() {
        guard !busy, !uncertain else { return }
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        busy = true
        attempted = true
        fraction = nil
        failure = nil
        Task {
            defer { busy = false }
            do {
                _ = try await api.uploadResumableGlobalFile(url, contentType: type,
                    description: description, source: source, taskID: taskID) { received, size in
                        await MainActor.run { fraction = size == 0 ? 1 : Double(received) / Double(size) }
                    }
                onComplete()
                dismiss()
            } catch {
                if case ResumableFileError.unconfirmedCommit = error {
                    uncertain = true
                    onComplete()
                }
                failure = error.localizedDescription
            }
        }
    }
}
