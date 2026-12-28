import SwiftUI
import UIKit

struct NativeSkill: Decodable, Identifiable {
    let id: String
    let name: String
    let source: String
    let description: String?
    let marketplace: String?
    let plugin: String?
    let skillDirName: String?
    let modelDisabled: Bool?
    let pluginInstalled: Bool?
    let size: Int?
    let modifiedAt: Double?
    let companionFiles: [String: Int]?

    var status: String {
        [marketplace, plugin, modelDisabled == true ? "Model invocation off" : nil,
         pluginInstalled == false ? "Not installed" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

struct NativeSkillList: Decodable {
    struct Facets: Decodable {
        let marketplaces: [String]
        let total: Int
        let matching: Int
    }
    let skills: [NativeSkill]
    let facets: Facets
}

struct NativeSkillDocument: Decodable {
    let skill: NativeSkill
    let frontmatter: [String: ChatToolValue]?
    let body: String
    let raw: String
}

private struct NativeSkillArchive: Decodable {
    struct File: Decodable {
        let id: String
        let filename: String
        let size: Int64
    }
    struct Skill: Decodable { let id: String }
    let file: File
    let skill: Skill


}

struct NativeSkillsView: View {
    @Environment(\.workspacePanePalette) private var palette
    let api: TaskManagerAPI
    @State private var query = ""
    @State private var source = ""
    @State private var marketplace = ""
    @State private var sortsByRecent = false
    @State private var page: NativeSkillList?
    @State private var marketplaces: [String] = []
    @State private var error: String?
    @State private var loading = true
    @State private var selected: NativeSkill?

    private var skills: [NativeSkill] {
        (page?.skills ?? []).sorted {
            if sortsByRecent, ($0.modifiedAt ?? 0) != ($1.modifiedAt ?? 0) {
                return ($0.modifiedAt ?? 0) > ($1.modifiedAt ?? 0)
            }
            let name = $0.name.localizedStandardCompare($1.name)
            return name == .orderedSame ? $0.id < $1.id : name == .orderedAscending
        }
    }

    var body: some View {
        ModuleSplitViewport { layout in
            if layout.split {
                layout.columns(detailCanvas: palette.detail) {
                    directory(split: true)
                        .workspaceBottomSearch(query: $query, prompt: "Search skills", id: "skills-bottom-search")
                        .background(WorkspacePaneSurface(palette.directory))
                } detail: {
                    if let selected {
                        NativeSkillDetail(api: api, skillID: selected.id, name: selected.name, embedded: true)
                            .id(selected.id)
                    } else {
                        ContentUnavailableView("Select a skill", systemImage: "lightbulb",
                                               description: Text("Read instructions and inspect source files."))
                            .accessibilityIdentifier("skills-empty-detail")
                    }
                }
                .background(palette.detail)
            } else {
                directory(split: false)
                    .modifier(WorkspaceNativeSearch(query: $query, enabled: true, prompt: Text("Search skills")))
            }
        }
        .navigationTitle("Skills")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Filter skills", systemImage: "line.3.horizontal.decrease") {
                    Picker("Source", selection: $source) {
                        Text("All sources").tag("")
                        Text("User").tag("user")
                        Text("Plugin").tag("plugin")
                    }
                    Picker("Marketplace", selection: $marketplace) {
                        Text("All marketplaces").tag("")
                        ForEach(marketplaces, id: \.self) { Text(verbatim: $0).tag($0) }
                    }
                    Toggle("Recently modified first", isOn: $sortsByRecent)
                }
            }
        }
        .modifier(BridgeVisibleRefresh(api: api, interval: 180, resources: ["skills"]) {
            if query.isEmpty && source.isEmpty && marketplace.isEmpty { await load() }
        })
        .task(id: [query, source, marketplace]) {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            await load()
        }
    }

    private func directory(split: Bool) -> some View {
        List {
            if let error {
                Section { Text(verbatim: error).foregroundStyle(.secondary); Button("Retry") { Task { await load() } } }
            } else if !loading && skills.isEmpty {
                ContentUnavailableView("No matching skills", systemImage: "sparkles")
            } else {
                WorkspaceDirectorySection(plainOnCatalyst: split && page != nil) {
                    ForEach(skills) { skill in
                        if split {
                            let active = selected?.id == skill.id
                            Button { selected = skill } label: {
                                row(skill)
                                    .padding(9)
                                    .workspaceDirectorySelection(active)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .workspaceSplitDirectoryRow()
                        } else {
                            NavigationLink {
                                NativeSkillDetail(api: api, skillID: skill.id, name: skill.name, embedded: false)
                            } label: {
                                row(skill)
                            }
                        }
                    }
                } header: {
                    if let page { Text("\(page.facets.matching) of \(page.facets.total) skills") }
                }
            }
        }
        .workspaceSplitDirectoryStyle(split)
        .scrollContentBackground(split ? .hidden : .automatic)
        .refreshable { await load() }
        .accessibilityIdentifier("skills-directory")
        .workspacePaneLoading(loading && page == nil && error == nil, "Loading skills…", id: "skills-initial-loading")
    }

    private func row(_ skill: NativeSkill) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: skill.source == "plugin" ? "puzzlepiece" : "lightbulb")
                .foregroundStyle(.orange).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: skill.name).font(.headline)
                if let desc = skill.description, !desc.isEmpty {
                    Text(verbatim: desc).font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
                }
                Text(verbatim: [skill.source.capitalized, skill.status].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @MainActor private func load() async {
        let requested = [query, source, marketplace]
        let filters = zip(["q", "source", "marketplace"], requested).compactMap { name, value in
            value.isEmpty ? nil : URLQueryItem(name: name, value: value)
        }
        loading = true
        defer { if requested == [query, source, marketplace] { loading = false } }
        do {
            let result: NativeSkillList = try await api.request(["api", "skills"], query: filters)
            try Task.checkCancellation()
            guard requested == [query, source, marketplace] else { return }
            page = result
            marketplaces = result.facets.marketplaces
            error = nil
        } catch {
            guard !Task.isCancelled, requested == [query, source, marketplace] else { return }
            self.error = error.localizedDescription
        }
    }
}

struct NativeSkillDetail: View {
    let api: TaskManagerAPI
    let skillID: String
    let name: String
    let embedded: Bool
    @State private var document: NativeSkillDocument?
    @State private var error: String?
    @State private var raw = false
    @State private var confirmsArchive = false
    @State private var creatingArchive = false
    @State private var archive: NativeSkillArchive?
    @State private var archiveStatus: String?

    var body: some View {
        Group {
            if let document {
                List {
                    if embedded {
                        Section {
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .top) {
                                    detailHeading(document.skill)
                                    Spacer(minLength: 8)
                                    rawButton
                                }
                                VStack(alignment: .leading, spacing: 8) {
                                    detailHeading(document.skill)
                                    rawButton
                                }
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                    } else if let summary = document.skill.description, !summary.isEmpty {
                        Section {
                            Text(verbatim: summary)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    archiveSection
                    Section(raw ? "Raw SKILL.md" : "Skill instructions") {
                        if raw {
                            ScrollView(.horizontal) {
                                Text(verbatim: document.raw).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                            }
                        } else {
                            ChatMarkdown(source: document.body).equatable()
                        }
                    }
                    Section("Source") {
                        LabeledContent("Type", value: document.skill.source.capitalized)
                        if !document.skill.status.isEmpty { Text(verbatim: document.skill.status).font(.footnote) }
                        if let size = document.skill.size {
                            LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                        }
                        if let modified = document.skill.modifiedAt {
                            LabeledContent("Modified", value: Date(timeIntervalSince1970: modified).formatted())
                        }
                    }
                    if let fields = document.frontmatter, !fields.isEmpty {
                        Section("Metadata") {
                            ForEach(fields.keys.sorted(), id: \.self) { key in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: key).font(.caption.weight(.semibold))
                                    Text(verbatim: fields[key]?.formatted ?? "").textSelection(.enabled)
                                }
                            }
                        }
                    }
                    if let files = document.skill.companionFiles, !files.isEmpty {
                        Section("Companion files") {
                            ForEach(files.keys.sorted(), id: \.self) { key in
                                LabeledContent(key, value: "\(files[key] ?? 0)")
                            }
                        }
                    }
                }
                .modifier(SkillDetailReadingPane(embedded: embedded))
                .toolbar {
                    if !embedded {
                        ToolbarItem(placement: .primaryAction) { rawButton }
                    }
                }
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn’t open skill", systemImage: "exclamationmark.circle")
                } description: { Text(verbatim: error) } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else {
                ProgressView("Opening skill…")
            }
        }
        .modifier(SkillDetailNavigation(title: name, embedded: embedded))
        .task { if document == nil { await load() } }
        .alert("Create a skill archive?", isPresented: $confirmsArchive) {
            Button("Cancel", role: .cancel) {}
            Button("Create archive") { Task { await createArchive() } }
        } message: {
            Text("This packages the skill and its companion files into a new item in Files on this server. Only give the download link to people who should have access.")
        }
    }

    private func detailHeading(_ skill: NativeSkill) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label { Text(verbatim: name) } icon: {
                Image(systemName: skill.source == "plugin" ? "puzzlepiece.extension" : "lightbulb")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
            }
            .font(.title2.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("skill-detail-title")
            if let summary = skill.description, !summary.isEmpty {
                Text(verbatim: summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var archiveSection: some View {
        Section {
            if let archive, let link = api.globalFileDownloadURL(id: archive.file.id) {
                LabeledContent {
                    Text(ByteCountFormatter.string(fromByteCount: archive.file.size, countStyle: .file))
                } label: {
                    Label(archive.file.filename, systemImage: "archivebox")
                }
                Button("Copy download link", systemImage: "link") {
                    UIPasteboard.general.setItems([["public.url": link]], options: [.localOnly: true])
                    archiveStatus = "Download link copied."
                }
                .accessibilityIdentifier("skill-copy-archive-link")
            } else if creatingArchive {
                ProgressView("Creating archive…")
            } else {
                Button("Create archive", systemImage: "archivebox") { confirmsArchive = true }
                    .accessibilityIdentifier("skill-create-archive")
            }
        } header: {
            Text("Share")
        } footer: {
            if let archiveStatus {
                Text(verbatim: archiveStatus)
                    .accessibilityIdentifier("skill-archive-feedback")
            }
        }
    }

    @MainActor private func createArchive() async {
        guard !creatingArchive, archive == nil, document?.skill.id == skillID else { return }
        creatingArchive = true
        archiveStatus = nil
        defer { creatingArchive = false }
        struct Body: Encodable { let id: String }
        do {
            let data = try JSONEncoder().encode(Body(id: skillID))
            let receipt: NativeSkillArchive = try await api.request(["api", "skills", "share"],
                method: "POST", body: data, contentType: "application/json")
            guard receipt.skill.id == skillID, !receipt.file.filename.isEmpty,
                  receipt.file.size >= 0, api.globalFileDownloadURL(id: receipt.file.id) != nil else {
                throw TaskManagerAPI.Failure.invalidResponse
            }
            archive = receipt
            archiveStatus = "Archive added to Files."
        } catch {
            // A failed response may arrive after the archive was already created.
            archiveStatus = "Couldn’t confirm the archive. Check Files before trying again."
        }
    }

    private var rawButton: some View {
        Button(raw ? "Show formatted" : "Show raw", systemImage: raw ? "text.alignleft" : "chevron.left.forwardslash.chevron.right") {
            raw.toggle()
        }
        .buttonStyle(.borderless)
    }

    @MainActor private func load() async {
        error = nil
        do {
            let result: NativeSkillDocument = try await api.request(["api", "skills", "content"],
                                                                   query: [URLQueryItem(name: "id", value: skillID)])
            try Task.checkCancellation()
            guard result.skill.id == skillID else { throw TaskManagerAPI.Failure.invalidResponse }
            document = result
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}


private struct SkillDetailReadingPane: ViewModifier {
    let embedded: Bool

    func body(content: Content) -> some View {
        if embedded {
            // Keep the divider and outer glass rail outside the reading
            // column, including on narrow foldable split panes where a
            // general wide-page gutter would not yet apply.
            content
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 18)
                .frame(maxWidth: 746)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            content
        }
    }
}

private struct SkillDetailNavigation: ViewModifier {
    let title: String
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        }
    }
}
