import SwiftUI
import QuickLook
import UniformTypeIdentifiers
import ImageIO

struct WorkspaceFileRoute: Identifiable, Hashable {
    let path: String
    var id: String { path }
}

struct WorkspaceFilesScreen: View {
    let api: TaskManagerAPI
    let sessionID: String
    @State private var selection: WorkspaceFileRoute?

    var body: some View {
        WorkspaceFilesPane(api: api, sessionID: sessionID) { path in
            selection = WorkspaceFileRoute(path: path)
        }
        .navigationTitle("Workspace files")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selection) { file in
            WorkspaceFilePreviewScreen(api: api, sessionID: sessionID, path: file.path)
        }
    }
}

struct WorkspaceFilesPane: View {
    let api: TaskManagerAPI
    let sessionID: String
    var paneOwnsBackground = false
    let open: (String) -> Void
    @State private var query = ""
    @State private var page: ChatWorkspaceFilePage?
    @State private var error: String?

    var body: some View {
        List {
            WorkspaceSystemSearchBar(text: $query, prompt: "Search workspace files", identifier: "workspace-file-search")
                .frame(height: 46)
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                .listRowBackground(Color.clear)
            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                    Button("Retry") { Task { await load(query) } }
                }
            } else if let page {
                Section {
                    if page.files.isEmpty {
                        ContentUnavailableView(query.isEmpty ? "No workspace files" : "No matching files",
                                               systemImage: "folder")
                    }
                    ForEach(page.files) { file in
                        Button { open(file.path) } label: {
                            HStack(spacing: 9) {
                                Image(systemName: icon(file.path))
                                    .foregroundStyle(.tint).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: file.name).foregroundStyle(.primary).lineLimit(1)
                                    let directory = String(file.path.dropFirst(2)).split(separator: "/").dropLast().joined(separator: "/")
                                    if !directory.isEmpty {
                                        Text(verbatim: directory).font(.caption)
                                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                }
                                Spacer(minLength: 4)
                                if let size = file.size, size >= 0 {
                                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary).accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("workspace-file-" + file.path)
                        .contextMenu {
                            Button("Copy path", systemImage: "document.on.document") {
                                UIPasteboard.general.string = file.path
                            }
                        }
                    }
                } footer: {
                    if page.truncated { Text("More files are available. Refine your search.") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(paneOwnsBackground ? .hidden : .automatic)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("chat-session-workspace-files")
        .workspacePaneLoading(page == nil && error == nil, "Loading workspace…", id: "workspace-files-initial-loading")
        .refreshable { await load(query) }
        .task(id: query) {
            if !query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            }
            await load(query)
        }
    }

    private func icon(_ path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        if ["csv", "tsv", "xlsx", "xls", "numbers"].contains(ext) { return "tablecells" }
        if UTType(filenameExtension: ext)?.conforms(to: .image) == true { return "photo" }
        if ["json", "yaml", "yml", "xml"].contains(ext) { return "curlybraces" }
        return "doc.text"
    }

    @MainActor private func load(_ term: String) async {
        error = nil
        do {
            let result = try await api.workspaceFiles(sessionID, matching: term.trimmingCharacters(in: .whitespacesAndNewlines))
            try Task.checkCancellation()
            guard term == query else { return }
            page = ChatWorkspaceFilePage(files: result.files.filter {
                (try? ChatAttachment.workspaceReference($0.path)) != nil
            }, truncated: result.truncated)
        } catch {
            if !Task.isCancelled, term == query { self.error = error.localizedDescription }
        }
    }
}

struct WorkspaceFilePreviewScreen: View {
    let api: TaskManagerAPI
    let sessionID: String
    let path: String
    @Environment(\.horizontalSizeClass) private var width
    @State private var localCopy: WorkspaceFileLocalCopy?
    @State private var preview: WorkspaceFileRepresentation = .unavailable
    @State private var loading = true
    @State private var error: String?
    @State private var exporting = false
    @State private var saved = false
    @State private var generation = 0

    private var name: String { (path as NSString).lastPathComponent }

    var body: some View {
        Group {
            if let localCopy {
                switch preview {
                case .text(let text, let shortened):
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            if shortened { Text("Preview limited to the first 1 MB. Save to Files for the full file.").font(.footnote).foregroundStyle(.secondary) }
                            Text(verbatim: text).font(.system(.body, design: .monospaced))
                                .textSelection(.enabled).accessibilityIdentifier("workspace-text-preview")
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .grid(let grid):
                    VStack(alignment: .leading, spacing: 0) {
                        if grid.shortened {
                            Text("Preview limited to 100 rows and 24 columns. Save to Files for the full table.")
                                .font(.footnote).foregroundStyle(.secondary).padding()
                        }
                        ScrollView([.horizontal, .vertical]) {
                            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                                ForEach(grid.rows.indices, id: \.self) { row in
                                    GridRow {
                                        ForEach(0..<grid.columnCount, id: \.self) { column in
                                            let cell = grid.rows[row].indices.contains(column) ? grid.rows[row][column] : ""
                                            Text(verbatim: String(cell.prefix(500)))
                                                .fontWeight(row == 0 ? .semibold : .regular)
                                                .lineLimit(3)
                                                .padding(.horizontal, 9).padding(.vertical, 6)
                                                .frame(minWidth: 96, maxWidth: 240, alignment: .leading)
                                                .background(row == 0 || row.isMultiple(of: 2) ? Color(uiColor: .secondarySystemGroupedBackground) : .clear)
                                                .overlay(alignment: .bottom) { Divider() }
                                                .overlay(alignment: .trailing) {
                                                    Rectangle().fill(.quaternary).frame(width: 1)
                                                }
                                        }
                                    }
                                }
                            }.padding(12)
                        }
                        .accessibilityIdentifier("workspace-grid-preview")
                    }
                case .image(let image):
                    GeometryReader { area in
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: area.size.width, height: area.size.height)
                            .accessibilityLabel(name).accessibilityIdentifier("workspace-image-preview")
                    }
                case .quickLook:
                    WorkspaceQuickLook(url: localCopy.url)
                case .unavailable:
                    ContentUnavailableView("No preview for this file", systemImage: "doc",
                                           description: Text("Use Save to Files to open it in another app."))
                }
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn’t open file", systemImage: "doc.badge.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { generation += 1 }
                }
            } else if loading {
                ProgressView("Opening file…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .pagePrimaryAction("Save to Files", icon: "square.and.arrow.down",
                           identifier: "workspace-file-save", enabled: localCopy != nil) {
            exporting = true
        }
        .task(id: generation) {
            loading = true
            error = nil
            defer { loading = false }
            do {
                let copy = try WorkspaceFileLocalCopy(path: path)
                try await api.downloadWorkspaceFile(sessionID, path: path, to: copy.url)
                try Task.checkCancellation()
                let result = await Task.detached(priority: .userInitiated) {
                    WorkspaceFileRepresentation.make(from: copy.url)
                }.value
                try Task.checkCancellation()
                preview = result
                localCopy = copy
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .sheet(isPresented: exportBinding(fullScreen: false)) { exportPicker }
        .fullScreenCover(isPresented: exportBinding(fullScreen: true)) { exportPicker }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if saved {
                Label("Saved to Files", systemImage: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                    .padding(.bottom, 12)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("workspace-file-exported")
                    .task {
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        saved = false
                    }
            }
        }
    }

    private func exportBinding(fullScreen: Bool) -> Binding<Bool> {
        Binding(get: { exporting && (width == .compact) == fullScreen },
                set: { showing in if !showing { exporting = false } })
    }

    @ViewBuilder private var exportPicker: some View {
        if let localCopy {
            WorkspaceFileExporter(copy: localCopy) { didSave in
                exporting = false
                if didSave { saved = true }
            }
        }
    }
}

final class WorkspaceFileLocalCopy: @unchecked Sendable {
    let directory: URL
    let url: URL

    init(path: String) throws {
        _ = try ChatAttachment.workspaceReference(path)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TMFile-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        self.directory = directory
        self.url = directory.appendingPathComponent((path as NSString).lastPathComponent, isDirectory: false)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

struct WorkspaceFileExporter: UIViewControllerRepresentable {
    let copy: WorkspaceFileLocalCopy
    let finish: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [copy.url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: (Bool) -> Void
        init(finish: @escaping (Bool) -> Void) { self.finish = finish }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish(!urls.isEmpty)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(false) }
    }
}

struct WorkspaceQuickLook: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}

enum WorkspaceFileRepresentation {
    case text(String, shortened: Bool), grid(WorkspaceGrid), image(UIImage), quickLook, unavailable

    static func make(from url: URL, forceText: Bool = false) -> WorkspaceFileRepresentation {
        let ext = url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        if !forceText, type?.conforms(to: .image) == true,
           let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: 2400
           ] as CFDictionary) {
            return .image(UIImage(cgImage: thumbnail))
        }
        let textExtensions: Set<String> = ["txt", "log", "md", "markdown", "json", "jsonl", "ndjson", "tsv", "csv", "yaml", "yml", "xml", "html", "htm", "svg", "py", "swift", "js", "ts", "css", "sh", "ini", "cfg", "toml"]
        if forceText || textExtensions.contains(ext) || type?.conforms(to: .text) == true {
            return readText(url, extension: ext)
        }
        let documentTypes: Set<String> = ["pdf", "xlsx", "xls", "numbers", "docx", "doc", "pages", "ppt", "pptx", "key", "rtf"]
        return documentTypes.contains(ext) ? .quickLook : .unavailable
    }

    private static func readText(_ url: URL, extension ext: String) -> WorkspaceFileRepresentation {
        let limit = 1_048_576
        guard let reader = try? FileHandle(forReadingFrom: url) else { return .unavailable }
        defer { try? reader.close() }
        let read = (try? reader.read(upToCount: limit + 1)) ?? Data()
        let short = read.count > limit
        let data = Data(read.prefix(limit))
        let source: String
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let utf16 = String(data: data, encoding: .utf16) else { return .unavailable }
            source = utf16
        } else {
            source = String(decoding: data, as: UTF8.self)
        }
        let text = source.first == "\u{FEFF}" ? String(source.dropFirst()) : source
        if ext == "csv" || ext == "tsv" {
            let grid = WorkspaceGrid.parse(text, delimiter: ext == "csv" ? "," : "\t", shortened: short)
            if !grid.rows.isEmpty { return .grid(grid) }
        }
        if ext == "json", !short,
           let value = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]),
           let serialized = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]),
           let pretty = String(data: serialized, encoding: .utf8) {
            return .text(pretty, shortened: false)
        }
        return .text(text.isEmpty ? "Empty file" : text, shortened: short)
    }
}

struct WorkspaceGrid {
    let rows: [[String]]
    let columnCount: Int
    let shortened: Bool

    static func parse(_ source: String, delimiter: Character, shortened: Bool) -> Self {
        var rows: [[String]] = [], fields: [String] = []
        var field = "", insideQuote = false, clipped = shortened, sawField = false
        var index = source.startIndex
        func finishField() {
            if fields.count < 24 { fields.append(field) } else { clipped = true }
            field = ""
            sawField = false
        }
        while index < source.endIndex {
            if rows.count >= 100 { clipped = true; break }
            let character = source[index]
            index = source.index(after: index)
            if character == "\"" {
                if insideQuote {
                    if index < source.endIndex, source[index] == "\"" {
                        field.append(character); index = source.index(after: index)
                    } else { insideQuote = false }
                } else if !sawField {
                    insideQuote = true
                } else { field.append(character) }
                sawField = true
            } else if !insideQuote, character == delimiter {
                finishField()
            } else if !insideQuote, character.isNewline {
                finishField()
                rows.append(fields)
                fields = []
            } else {
                field.append(character)
                sawField = true
            }
        }
        if rows.count < 100, !fields.isEmpty || sawField {
            finishField()
            rows.append(fields)
        }
        return Self(rows: rows, columnCount: rows.map(\.count).max() ?? 0, shortened: clipped)
    }
}
