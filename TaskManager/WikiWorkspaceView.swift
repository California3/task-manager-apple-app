import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct WikiWorkspaceView: View {
    @Environment(\.workspacePanePalette) private var palette
    let api: TaskManagerAPI?
    @Binding var usesGroupedSurface: Bool
    @Binding var requestedEntity: WorkspaceNotificationNavigation?
    init(api: TaskManagerAPI?, usesGroupedSurface: Binding<Bool> = .constant(false),
         requestedEntity: Binding<WorkspaceNotificationNavigation?> = .constant(nil)) {
        self.api = api
        _usesGroupedSurface = usesGroupedSurface
        _requestedEntity = requestedEntity
    }

    @State private var query = ""
    @State private var tag: String? = nil
    @State private var pages: WikiPageIndex?
    @State private var bridgeCached = false
    @State private var tags: [WikiPageIndex.Tag] = []
    @State private var error: String?
    @State private var configuration = false
    @State private var selectedPage: WikiPageRoute?
    @State private var presentsSearch = false
    @State private var showsAsk = false
    @State private var showsInputs = false
    @State private var showsDeletedPages = false
    @State private var inputUsesGroupedSurface = false
    @State private var pageEditing = false
    @State private var ask = WikiAskState()

    private struct WikiPageRoute: Hashable, Identifiable {
        let id: String
    }

    var body: some View {
        NavigationStack {
            ModuleSplitViewport { layout in
                if layout.split {
                    layout.columns(detailCanvas: palette.detail) {
                        directory(isSplit: true)
                    } detail: {
                        if showsAsk, let api {
                            // An identifier on the outer NavigationStack propagates through
                            // to the composer and obscures each control's identifier.
                            NavigationStack { WikiAskScreen(api: api, state: ask) }
                        } else {
                            NavigationStack {
                                if let selectedPage { pageDetail(selectedPage) }
                                else { ContentUnavailableView(
                                    "Select a Wiki page", systemImage: "book.closed",
                                    description: Text("Search the index or choose a page to read it here.")
                                ) }
                            }
                            .id(selectedPage?.id)
                            .accessibilityIdentifier(layout.book ? "wiki-book-detail" : "wiki-split-detail")
                        }
                    }
                } else {
                    directory(isSplit: false)
                        .navigationDestination(item: $selectedPage) { pageDetail($0) }
                        .navigationDestination(isPresented: $showsAsk) {
                            if let api { WikiAskScreen(api: api, state: ask) }
                        }
                }
            }
            .navigationDestination(isPresented: $showsInputs) {
                if let api {
                    WikiInputQueueScreen(api: api, onGroupedSurface: { inputUsesGroupedSurface = $0 }) {
                        query = ""
                        tag = nil
                        await load()
                    }
                }
            }
            .navigationDestination(isPresented: $showsDeletedPages) {
                if let api { WikiDeletedPagesScreen(api: api) { await load() } }
            }
            .navigationDestination(isPresented: $configuration) {
                if let api { WikiSettingsScreen(api: api) }
            }
        }
        .onChange(of: configuration || showsDeletedPages || (showsInputs ? inputUsesGroupedSurface : pageEditing), initial: true) { _, grouped in
            usesGroupedSurface = grouped
        }
        .onChange(of: requestedEntity?.id, initial: true) { _, _ in
            guard let request = requestedEntity,
                  case .wiki(let id) = request.destination else { return }
            showsAsk = false
            showsInputs = false
            showsDeletedPages = false
            configuration = false
            selectedPage = .init(id: id)
            requestedEntity = nil
        }
        .onChange(of: selectedPage) { _, _ in pageEditing = false }
        .onChange(of: showsInputs) { _, presented in
            if !presented { inputUsesGroupedSurface = false }
        }
        .modifier(BridgeCacheModeMonitor(api: api, cached: $bridgeCached))
        .modifier(BridgeVisibleRefresh(api: api, interval: 180, resources: ["wikiPages", "wikiSearch"]) {
            if query.isEmpty && tag == nil { await load() }
        })
        .task(id: Search(text: query, tag: tag)) {
            if !query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
            }
            await load()
        }
    }

    @ViewBuilder private func pageDetail(_ route: WikiPageRoute) -> some View {
        if let api {
            WikiPageScreen(api: api, id: route.id,
                           onEditingChange: { editing in
                               guard selectedPage == route else { return }
                               pageEditing = editing
                           }) { await load() }
        }
    }

    private func directory(isSplit: Bool) -> some View {
        let index = List {
            if bridgeCached { BridgeCachedListNotice() }
            if pages?.bridgePartial == true {
                Label("Showing cached first 200 pages. Search remains available while the full index refreshes.",
                      systemImage: "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
            if api != nil {
                WorkspaceDirectorySection {
                    Button {
                        presentsSearch = false
                        selectedPage = nil
                        showsAsk = true
                    } label: {
                        WikiActionTile("Ask Wiki", subtitle: "Answers with sources", icon: "sparkles",
                                       selected: isSplit && showsAsk, chevron: !isSplit)
                    }
                    .buttonStyle(.plain)
                    .workspaceSplitDirectoryRow()
                    .accessibilityIdentifier("wiki-ask-entry")
                    .accessibilityAddTraits(isSplit && showsAsk ? .isSelected : [])
                    Button {
                        presentsSearch = false
                        showsInputs = true
                    } label: {
                        WikiActionTile("Wiki inputs", subtitle: "Processing queue", icon: "tray.full",
                                       chevron: !isSplit)
                    }
                    .buttonStyle(.plain)
                    .workspaceSplitDirectoryRow()
                    .accessibilityIdentifier("wiki-inputs-entry")
                    Button {
                        presentsSearch = false
                        showsDeletedPages = true
                    } label: {
                        WikiActionTile("Deleted pages", subtitle: "Recover earlier versions", icon: "trash",
                                       chevron: !isSplit)
                    }
                    .buttonStyle(.plain)
                    .workspaceSplitDirectoryRow()
                    .accessibilityIdentifier("wiki-deleted-pages-entry")
                } header: {
                    Text("Tools").font(.subheadline.weight(.semibold))
                        .foregroundStyle(WorkspaceDesktopHost.isCatalyst ? .secondary : .primary)
                        .textCase(nil).padding(.horizontal, 2)
                }
            }
            if api == nil {
                ContentUnavailableView("Wiki requires a server", systemImage: "book")
                    .listRowBackground(Color.clear)
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn’t load Wiki", systemImage: "exclamationmark.circle")
                } description: { Text(error) } actions: {
                    Button("Retry") { Task { await load() } }
                }
                .listRowBackground(Color.clear)
            } else if let pages {
                if pages.rows.isEmpty {
                    ContentUnavailableView(query.isEmpty && tag == nil ? "No Wiki pages" : "No matching pages",
                                           systemImage: "doc.text.magnifyingglass")
                        .listRowBackground(Color.clear)
                } else {
                    WorkspaceDirectorySection {
                        ForEach(pages.rows) { page in
                            let active = isSplit && !showsAsk && selectedPage?.id == page.id
                            Button {
                                if !isSplit { presentsSearch = false }
                                showsAsk = false
                                selectedPage = WikiPageRoute(id: page.id)
                            } label: {
                                WikiDirectoryRow(page: page, active: active, compact: !isSplit)
                            }
                            .buttonStyle(.plain)
                            .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .accessibilityIdentifier("wiki-page-" + page.id)
                        }
                    } header: {
                        HStack {
                            Text(query.isEmpty ? "Pages" : "Search results").font(.subheadline.weight(.semibold))
                                .foregroundStyle(WorkspaceDesktopHost.isCatalyst ? .secondary : .primary)
                            Spacer(minLength: 8)
                            Text(pages.rows.count, format: .number).font(.caption.monospacedDigit())
                        }
                        .textCase(nil)
                        .padding(.horizontal, 2)
                        .accessibilityAddTraits(.isHeader)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        return index
        .accessibilityIdentifier(isSplit ? "wiki-split-list" : "wiki-list")
        .background {
            // Keep the list and system tab controls inside their native safe areas.
            // Compact Duo moves the rail to the side but still reserves a bottom
            // container inset; continue only the grouped paint through both edges.
            WorkspacePaneSurface(isSplit ? palette.directory : palette.grouped)
                .ignoresSafeArea(.container, edges: isSplit ? [] : [.bottom, .trailing])
        }
        .modifier(WorkspaceNativeSearch(query: $query, enabled: !isSplit && api != nil,
                                        prompt: Text("Search Wiki"), isPresented: $presentsSearch))
        .overlay {
            if api != nil, pages == nil, error == nil {
                WikiCenteredLoading("Loading Wiki…", id: "wiki-list-initial-loading")
            }
        }
        .workspaceBottomSearch(query: $query, prompt: "Search Wiki", id: "wiki-search",
                               enabled: isSplit && api != nil)
        .navigationTitle("Wiki")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await load() }
        .toolbar {
            if api != nil {
                ToolbarItemGroup(placement: .primaryAction) {
                    if !tags.isEmpty { tagFilter }
                    Button("Wiki settings", systemImage: "gearshape") { configuration = true }
                }
            }
        }
    }

    private var tagFilter: some View {
        Menu {
            Button("All tags") { tag = nil }
            ForEach(tags, id: \.tag) { item in
                Button { tag = item.tag } label: {
                    if tag == item.tag { Label(item.tag, systemImage: "checkmark") }
                    else { Text(item.tag) }
                }
            }
        } label: {
            Label(tag.map { "Filter tags: \($0)" } ?? "Filter tags",
                  systemImage: tag == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                .labelStyle(.iconOnly)
        }
        .accessibilityIdentifier("wiki-tag-filter")
    }

    private struct Search: Hashable { let text: String; let tag: String? }
    @MainActor private func load() async {
        guard let api else { return }
        let current = Search(text: query, tag: tag)
        do {
            let fresh = try await api.wikiPages(query: current.text, tag: current.tag)
            guard !Task.isCancelled, current == Search(text: query, tag: tag) else { return }
            if let options = fresh.allTags { tags = options }
            pages = fresh
            error = nil
        } catch {
            guard !Task.isCancelled, current == Search(text: query, tag: tag) else { return }
            self.error = error.localizedDescription
        }
    }
}

private struct WikiDirectoryRow: View {
    let page: WikiPage
    let active: Bool
    let compact: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: active ? "doc.text.fill" : "doc.text")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 35, height: 35)
                .background(Color.accentColor.opacity(active ? 0.15 : 0.08), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(page.title).font(.subheadline.weight(.semibold)).lineLimit(3)
                if let summary = page.summary, !summary.isEmpty {
                    Text(String(summary.prefix(220))).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if let tag = page.tags?.first {
                    let more = max(0, (page.tags?.count ?? 1) - 1)
                    HStack(spacing: 5) {
                        WikiTagChip(tag)
                        if more > 0 { Text("+\(more)").font(.caption2).foregroundStyle(.secondary) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if compact {
                Image(systemName: "chevron.forward").font(.caption.weight(.medium))
                    .foregroundStyle(.tertiary).padding(.top, 9).accessibilityHidden(true)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, minHeight: 59, alignment: .leading)
        .background(active ? Color.accentColor.opacity(0.12) : Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 15))
        .overlay {
            if active {
                RoundedRectangle(cornerRadius: 15).strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 15))
    }
}

private struct WikiTagChip: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(verbatim: text).font(.caption2.weight(.medium))
            .lineLimit(1).foregroundStyle(.secondary)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }
}

// Keep tool entries, queued inputs, and citation links in the existing
// Wiki directory's icon, type, inset and selection vocabulary.
private struct WikiTileIcon: View {
    let symbol: String
    var tint: Color = .accentColor
    var size: CGFloat = 35

    var body: some View {
        Image(systemName: symbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: size > 40 ? 13 : 10))
            .accessibilityHidden(true)
    }
}

private struct WikiTileSurface: ViewModifier {
    @Environment(\.workspacePanePalette) private var palette
    var selected = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15)
        content
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.12) : palette.card, in: shape)
            .overlay {
                if selected { shape.strokeBorder(Color.accentColor.opacity(0.38), lineWidth: 1) }
            }
            .contentShape(shape)
    }
}

private struct WikiActionTile: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let icon: String
    var selected = false
    var chevron = false
    init(_ title: LocalizedStringKey, subtitle: LocalizedStringKey, icon: String,
         selected: Bool = false, chevron: Bool = false) {
        self.title = title; self.subtitle = subtitle; self.icon = icon
        self.selected = selected; self.chevron = chevron
    }

    var body: some View {
        HStack(spacing: 10) {
            WikiTileIcon(symbol: icon)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if chevron {
                Image(systemName: "chevron.forward").font(.caption.weight(.medium))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
        .modifier(WikiTileSurface(selected: selected))
    }
}

private struct WikiPanePlaceholder: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let symbol: String

    var body: some View {
        VStack(spacing: 10) {
            WikiTileIcon(symbol: symbol, size: 52)
            Text(title).font(.headline)
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 310)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private extension WikiInputSummary.Status {
    var tint: Color {
        switch self {
        case .pending: .orange
        case .processing: .accentColor
        case .done: .green
        case .skipped: .secondary
        case .failed: .red
        }
    }
}

private struct WikiInputStatusBadge: View {
    let status: WikiInputSummary.Status?
    var body: some View {
        Text(status?.title ?? "Unknown status")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background((status?.tint ?? .secondary).opacity(0.13), in: Capsule())
    }
}

private struct WikiInputQueueScreen: View {
    let api: TaskManagerAPI
    let onGroupedSurface: (Bool) -> Void
    let onDirectPageSave: () async -> Void
    @Environment(\.workspacePanePalette) private var palette
    @State private var filter: WikiInputSummary.Status?
    @State private var rows: [WikiInputSummary] = []
    // IDs are generated UUIDs, never reused by the server. Don't resurrect
    // a verified deleted input if a Bridge index arrives late.
    @State private var removedIDs: Set<String> = []
    @State private var counts: [String: Int]?
    @State private var nextOffset = 0
    @State private var hasMore = false
    @State private var busy = false
    @State private var failed = false
    @State private var selection: Selection?
    @State private var resultUsesReadingSurface = false
    @State private var createsInput = false
    @State private var writesPageDirectly = false
    @State private var generation = UUID()
    private struct Selection: Identifiable, Hashable { let id: String }
    private var usesGroupedDetail: Bool { selection != nil && !resultUsesReadingSurface }

    var body: some View {
        ModuleSplitViewport { layout in
            if layout.split {
                layout.columns(detailCanvas: usesGroupedDetail ? palette.grouped : palette.detail) {
                    index(isSplit: true)
                } detail: {
                    NavigationStack {
                        if let selection {
                            WikiInputDetailScreen(api: api, id: selection.id, onResultSurface: { reading in
                                if self.selection == selection { resultUsesReadingSurface = reading }
                            }, onRetried: { await load(reset: true) },
                               onRemoved: { await removeInput($0) })
                        }
                        else {
                            WikiPanePlaceholder(title: "Select an input",
                                subtitle: "Inspect its processing status and open the resulting page.",
                                symbol: "tray.full")
                        }
                    }
                    .id(selection?.id)
                }
            } else {
                index(isSplit: false).navigationDestination(item: $selection) { item in
                    WikiInputDetailScreen(api: api, id: item.id, onRetried: { await load(reset: true) },
                                          onRemoved: { await removeInput($0) })
                }
            }
        }
        .navigationTitle("Wiki inputs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Picker("Status", selection: $filter) {
                        Text("All statuses").tag(nil as WikiInputSummary.Status?)
                        ForEach(WikiInputSummary.Status.allCases) { status in
                            Text(status.title).tag(Optional(status))
                        }
                    }
                } label: {
                    Label("Filter inputs", systemImage: "line.3.horizontal.decrease")
                }
                .accessibilityIdentifier("wiki-inputs-filter")
                Menu {
                    Button("New Wiki Page", systemImage: "tray.and.arrow.down") { createsInput = true }
                        .accessibilityIdentifier("wiki-input-create-page")
                    Button("Write a page directly", systemImage: "square.and.pencil") { writesPageDirectly = true }
                        .accessibilityIdentifier("wiki-input-write-page")
                } label: {
                    Label("Add to Wiki", systemImage: "plus")
                }
                .accessibilityIdentifier("wiki-input-new")
                // The detail contributes its own refresh action. Keep only
                // one refresh icon in the merged wide-screen toolbar.
                if selection == nil {
                    Button("Refresh inputs", systemImage: "arrow.clockwise") { Task { await load(reset: true) } }
                        .disabled(busy)
                }
            }
        }
        .navigationDestination(isPresented: $createsInput) {
            WikiInputEditor(api: api) {
                if filter == nil { await load(reset: true) }
                else { filter = nil }
            }
        }
        .navigationDestination(isPresented: $writesPageDirectly) {
            WikiEditor(api: api, initial: nil) { _ in await onDirectPageSave() }
        }
        .onChange(of: usesGroupedDetail || createsInput || writesPageDirectly, initial: true) { _, grouped in
            onGroupedSurface(grouped)
        }
        .task(id: filter) {
            rows = []
            selection = nil
            hasMore = false
            await load(reset: true)
        }
    }

    private func index(isSplit: Bool) -> some View {
        List {
            if let counts {
                WorkspaceDirectorySection {
                    ViewThatFits(in: .horizontal) {
                        VStack(spacing: 6) {
                            HStack(spacing: 6) { metric(.pending, counts); metric(.processing, counts) }
                            HStack(spacing: 6) { metric(.done, counts); metric(.skipped, counts) }
                            HStack(spacing: 6) { metric(.failed, counts); allMetric }
                        }
                        VStack(spacing: 6) {
                            ForEach(WikiInputSummary.Status.allCases) { metric($0, counts) }
                            allMetric
                        }
                    }
                    .workspaceSplitDirectoryRow()
                } header: { sectionHeading("Queue") }
            }
            WorkspaceDirectorySection {
                ForEach(rows) { item in
                    inputRow(item, isSplit: isSplit)
                        .workspaceSplitDirectoryRow()
                }
                if failed {
                    Button("Retry loading", systemImage: "arrow.clockwise") { Task { await load(reset: true) } }
                        .workspaceSplitDirectoryRow()
                        .accessibilityHint(rows.isEmpty ? "Couldn’t load inputs." : "Couldn’t update inputs.")
                } else if busy && !rows.isEmpty {
                    ProgressView("Loading more…").font(.footnote)
                        .workspaceSplitDirectoryRow()
                } else if !busy && rows.isEmpty && (filter != nil || counts != nil) {
                    Text("No matching inputs").font(.subheadline).foregroundStyle(.secondary)
                        .workspaceSplitDirectoryRow()
                } else if hasMore {
                    Button("Load more inputs", systemImage: "arrow.down") { Task { await load(reset: false) } }
                        .workspaceSplitDirectoryRow()
                }
            } header: {
                sectionHeading(filter.map { $0.title + " inputs" } ?? "Recent inputs")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(WorkspacePaneSurface(isSplit ? palette.directory : palette.grouped))
        .workspacePaneLoading(busy && rows.isEmpty, "Loading inputs…", id: "wiki-inputs-initial-loading")
        .refreshable { await load(reset: true) }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold))
            .foregroundStyle(WorkspaceDesktopHost.isCatalyst ? .secondary : .primary)
            .textCase(nil).padding(.horizontal, 2).accessibilityAddTraits(.isHeader)
    }

    private func metric(_ status: WikiInputSummary.Status, _ counts: [String: Int]) -> some View {
        metricButton(title: status.title, icon: status.icon, tint: status.tint,
                     count: counts[status.rawValue] ?? 0, status: status,
                     id: "wiki-input-filter-" + status.rawValue)
    }

    private var allMetric: some View {
        metricButton(title: "All statuses", icon: "line.3.horizontal.decrease", tint: .accentColor,
                     count: nil, status: nil, id: "wiki-input-filter-all")
    }

    private func metricButton(title: String, icon: String, tint: Color, count: Int?,
                              status: WikiInputSummary.Status?, id: String) -> some View {
        Button { filter = status } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(tint).accessibilityHidden(true)
                Text(title).fixedSize()
                Spacer(minLength: 2)
                if let count { Text(count, format: .number).monospacedDigit().foregroundStyle(.secondary) }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(filter == status ? Color.accentColor.opacity(0.13) : palette.card,
                        in: RoundedRectangle(cornerRadius: 11))
            .overlay {
                if filter == status {
                    RoundedRectangle(cornerRadius: 11).strokeBorder(Color.accentColor.opacity(0.38))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(filter == status ? .isSelected : [])
    }

    private func inputRow(_ item: WikiInputSummary, isSplit: Bool) -> some View {
        let active = isSplit && selection?.id == item.id
        return Button {
            resultUsesReadingSurface = false
            selection = Selection(id: item.id)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                WikiTileIcon(symbol: item.knownStatus?.icon ?? "questionmark.circle",
                             tint: item.knownStatus?.tint ?? .secondary)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: item.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(3)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { WikiInputStatusBadge(status: item.knownStatus); inputDate(item) }
                        VStack(alignment: .leading, spacing: 4) { WikiInputStatusBadge(status: item.knownStatus); inputDate(item) }
                    }
                }
                Spacer(minLength: 0)
                if !isSplit {
                    Image(systemName: "chevron.forward").font(.caption.weight(.medium))
                        .foregroundStyle(.tertiary).padding(.top, 9).accessibilityHidden(true)
                }
            }
            .modifier(WikiTileSurface(selected: active))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("wiki-input-" + item.id)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func inputDate(_ item: WikiInputSummary) -> some View {
        Text(item.createdAt, format: .dateTime.month(.abbreviated).day())
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
    }

    @MainActor private func removeInput(_ item: WikiInputSummary) async {
        removedIDs.insert(item.id)
        rows.removeAll { $0.id == item.id }
        if selection?.id == item.id { selection = nil }
        await load(reset: true)
    }

    @MainActor private func load(reset: Bool) async {
        guard reset || (!busy && hasMore) else { return }
        let token = UUID()
        generation = token
        busy = true
        failed = false
        let status = filter
        let offset = reset ? 0 : nextOffset
        defer { if token == generation { busy = false } }
        do {
            let reply = try await api.wikiInputs(status: status, offset: offset)
            guard token == generation, filter == status, !Task.isCancelled else { return }
            var seen = Set(reset ? [] : rows.map(\.id))
            let fresh = reply.rows.filter { !removedIDs.contains($0.id) && seen.insert($0.id).inserted }
            rows = (reset ? [] : rows) + fresh
            counts = reply.counts
            nextOffset = offset + reply.rows.count
            hasMore = reply.rows.count == 20
        } catch {
            guard token == generation, filter == status, !Task.isCancelled else { return }
            failed = true
        }
    }
}

private struct WikiInputDetailScreen: View {
    let api: TaskManagerAPI
    let id: String
    var onResultSurface: (Bool) -> Void = { _ in }
    var onRetried: () async -> Void
    var onRemoved: (WikiInputSummary) async -> Void
    @State private var confirmsDelete = false
    @State private var deleteCandidate: WikiInputSummary?
    @State private var deleting = false
    @State private var deletionCheckRequired = false
    @State private var deleteNotice: String?
    @State private var confirmsRetry = false
    @State private var retrying = false
    @State private var retryNotice: String?
    @State private var retryMayHaveSent = false
    @State private var presentedResult: ResultRoute?
    private struct ResultRoute: Identifiable, Hashable { let id: String }
    @State private var input: WikiInputSummary?
    @State private var unavailable = false
    @State private var loading = false
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.scenePhase) private var scenePhase

    private var followsStatus: Bool {
        guard scenePhase == .active, !unavailable else { return false }
        return input?.knownStatus == .pending || input?.knownStatus == .processing
    }

    var body: some View {
        Group {
            if let input {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        HStack(alignment: .top, spacing: 12) {
                            WikiTileIcon(symbol: input.knownStatus?.icon ?? "tray",
                                         tint: input.knownStatus?.tint ?? .accentColor, size: 46)
                            VStack(alignment: .leading, spacing: 7) {
                                Text(verbatim: input.displayTitle)
                                    .font(.title3.weight(.semibold))
                                    .accessibilityAddTraits(.isHeader)
                                WikiInputStatusBadge(status: input.knownStatus)
                            }
                        }
                        .modifier(WikiTileSurface())
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Processing").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                            VStack(spacing: 10) {
                                LabeledContent("Source type", value: input.kindLabel)
                                Divider()
                                LabeledContent("Received") {
                                    Text(input.createdAt, format: .dateTime.month().day().hour().minute())
                                }
                                if let date = input.processedAt {
                                    Divider()
                                    LabeledContent("Finished") {
                                        Text(date, format: .dateTime.month().day().hour().minute())
                                    }
                                }
                            }
                            .font(.subheadline)
                            .modifier(WikiTileSurface())
                        }
                        if unavailable {
                            WorkspaceStatusNotice("Couldn’t refresh. Showing the last loaded status.",
                                                  icon: "exclamationmark.circle")
                        }
                        if let retryNotice {
                            WorkspaceStatusNotice(retryNotice, icon: "info.circle")
                                .accessibilityIdentifier("wiki-input-retry-notice")
                        }
                        if let deleteNotice {
                            WorkspaceStatusNotice(deleteNotice, icon: "info.circle",
                                identifier: "wiki-input-delete-notice",
                                actionTitle: deletionCheckRequired ? "Check server status" : nil,
                                actionIdentifier: "wiki-input-verify-deletion",
                                action: deletionCheckRequired ? { Task { await verifyDeletion() } } : nil)
                        }
                        resultPage(input)
                        if (input.knownStatus == .failed || input.canDelete) && !unavailable {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Actions").font(.subheadline.weight(.semibold))
                                    .accessibilityAddTraits(.isHeader)
                                if input.knownStatus == .failed {
                                    Button { confirmsRetry = true } label: {
                                        WikiActionTile("Retry input", subtitle: "Put this input back in the processing queue",
                                                       icon: "arrow.clockwise", chevron: false)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(retrying || retryMayHaveSent || deleting || deletionCheckRequired)
                                    .accessibilityIdentifier("wiki-input-retry")
                                }
                                if input.canDelete {
                                    Button(role: .destructive) {
                                        deleteCandidate = input
                                        confirmsDelete = true
                                    } label: {
                                        HStack(spacing: 10) {
                                            WikiTileIcon(symbol: "trash", tint: .red)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text("Delete input").font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.red)
                                                Text("Remove the source record; keep resulting pages.")
                                                    .font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .modifier(WikiTileSurface())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(loading || retrying || retryMayHaveSent || deleting || deletionCheckRequired)
                                    .accessibilityIdentifier("wiki-input-delete")
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 620, alignment: .leading)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                }
                .background(WorkspacePaneSurface(palette.grouped).ignoresSafeArea(.container, edges: [.top, .bottom]))
                .refreshable {
                    if deletionCheckRequired { await verifyDeletion() }
                    else if !retrying && !deleting { await load() }
                }
            } else if unavailable {
                ContentUnavailableView {
                    Label("Couldn’t open input", systemImage: "tray")
                } actions: {
                    Button("Retry loading") { Task { await load() } }
                }
            } else {
                WikiCenteredLoading("Loading input…", id: "wiki-input-loading")
            }
        }
        .alert("Retry this input?", isPresented: $confirmsRetry) {
            Button("Cancel", role: .cancel) {}
            Button("Requeue") { Task { await retryInput() } }
        } message: {
            Text("The server will process the original input again. This may create or update Wiki pages.")
        }
        .alert("Delete this input?", isPresented: $confirmsDelete, presenting: deleteCandidate) { candidate in
            Button("Cancel", role: .cancel) {}
            Button("Delete input", role: .destructive) { Task { await deleteInput(candidate) } }
        } message: { candidate in
            Text("This permanently removes the input record and its original source. Any resulting Wiki page and its revisions remain. Delete only if no one is retrying the input.\n\n" + candidate.displayTitle)
        }
        .navigationTitle("Input details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Refresh status", systemImage: "arrow.clockwise") {
                Task {
                    if deletionCheckRequired { await verifyDeletion() }
                    else {
                        await load()
                        if !unavailable { retryMayHaveSent = false }
                    }
                }
            }
            .disabled(loading || retrying || deleting)
        }
        .navigationDestination(item: $presentedResult) { page in
            WikiPageScreen(api: api, id: page.id, onSave: {})
        }
        .onChange(of: presentedResult != nil, initial: true) { _, reading in onResultSurface(reading) }
        .task(id: id) { await load() }
        .task(id: followsStatus) {
            guard followsStatus else { return }
            // Only follow the open detail and bound polling per foreground visit.
            for _ in 0..<24 {
                do { try await Task.sleep(for: .seconds(5)) }
                catch { return }
                guard !Task.isCancelled, followsStatus else { return }
                await load()
            }
        }
    }

    @ViewBuilder private func resultPage(_ input: WikiInputSummary) -> some View {
        if let page = input.page {
            VStack(alignment: .leading, spacing: 8) {
                Text("Result").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if page.deleted {
                    Label("The resulting page was deleted.", systemImage: "doc.badge.ellipsis")
                        .foregroundStyle(.secondary).modifier(WikiTileSurface())
                } else if !page.id.isEmpty, page.id != ".", page.id != "..",
                          !page.id.contains("/"), !page.id.contains("\\") {
                    Button {
                        presentedResult = ResultRoute(id: page.id)
                    } label: {
                        HStack(spacing: 10) {
                            WikiTileIcon(symbol: "doc.text")
                            Text(verbatim: page.title).font(.subheadline.weight(.semibold))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.forward").font(.caption.weight(.medium))
                                .foregroundStyle(.tertiary).accessibilityHidden(true)
                        }
                        .modifier(WikiTileSurface())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("wiki-input-result-page")
                }
            }
        }
    }

    @MainActor private func deleteInput(_ expected: WikiInputSummary) async {
        guard !deleting, !deletionCheckRequired, !retrying, !retryMayHaveSent, !loading,
              let current = input, current.matchesDeletionSnapshot(expected), expected.canDelete else { return }
        deleting = true
        deleteNotice = nil
        defer { deleting = false }
        do {
            try await api.deleteWikiInput(expected)
            await onRemoved(expected)
        } catch TaskManagerAPI.WikiInputDeletionIssue.routeRequired {
            deleteNotice = "Connect to the server normally before deleting. Nothing was sent."
        } catch TaskManagerAPI.WikiInputDeletionIssue.changed {
            deleteNotice = "The input changed on the server. Nothing was sent. Check its status before deleting."
            deletionCheckRequired = true
        } catch TaskManagerAPI.WikiInputDeletionIssue.uncertain {
            deleteNotice = "Couldn’t verify deletion. Check the server status before trying again."
            deletionCheckRequired = true
        } catch {
            deleteNotice = "Couldn’t verify the latest input before deletion. Nothing was sent."
            deletionCheckRequired = true
        }
    }

    @MainActor private func verifyDeletion() async {
        guard deletionCheckRequired, !loading, !retrying, !deleting, let expected = input else { return }
        loading = true
        defer { loading = false }
        do {
            if let current = try await api.normalWikiInput(id) {
                input = current
                unavailable = false
                deletionCheckRequired = false
                deleteNotice = "The input is still on the server. Review its current status before taking another action."
            } else {
                await api.clearLocalBridgeCache()
                await onRemoved(expected)
            }
        } catch {
            deleteNotice = "Couldn’t check the server status. Connect normally and check again."
        }
    }

    @MainActor private func retryInput() async {
        guard !retrying, !retryMayHaveSent, !loading, !deleting, !deletionCheckRequired, let original = input,
              original.knownStatus == .failed else { return }
        retrying = true
        retryNotice = nil
        defer { retrying = false }
        do {
            let current = try await api.wikiInput(id)
            input = current
            unavailable = false
            guard current.knownStatus == .failed, current.processedAt == original.processedAt else {
                retryNotice = "The input changed on the server. Review its current status before retrying."
                return
            }
        } catch {
            retryNotice = "Couldn’t check the latest status. Nothing was sent."
            return
        }
        do {
            let receipt = try await api.requeueFailedWikiInput(id)
            input = receipt
            retryNotice = "Input requeued."
            await load()
            await onRetried()
        } catch {
            retryMayHaveSent = true
            retryNotice = "Couldn’t verify the retry. Refresh the status before trying again."
        }
    }

    @MainActor private func load() async {
        guard !loading, !deleting, !deletionCheckRequired else { return }
        loading = true
        defer { loading = false }
        do {
            let reply = try await api.wikiInput(id)
            guard !Task.isCancelled else { return }
            input = reply
            unavailable = false
        } catch {
            if !Task.isCancelled { unavailable = true }
        }
    }
}

private struct WikiInputEditor: View {
    let api: TaskManagerAPI
    var onQueued: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @State private var title = ""
    @State private var content = ""
    @State private var link = ""
    @State private var mode: Mode = .paste
    @State private var selectingFile = false
    @State private var readingFile = false
    @State private var file: WikiSourceDocument?
    @State private var fileError: String?
    private enum Field: Hashable { case title, paste, link }
    @FocusState private var focused: Field?
    private enum Mode: String, CaseIterable, Identifiable {
        case paste = "Paste", link = "Link", file = "File"
        var id: Self { self }
    }
    @State private var confirming = false
    @State private var saving = false
    @State private var queued = false
    @State private var notice: String?
    @State private var submissionUncertain = false

    private var canEdit: Bool { !saving && !queued && !submissionUncertain }

    private var validLink: URL? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 4096,
              let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) ||
                                                    CharacterSet.controlCharacters.contains($0) }) else { return nil }
        var normalized = parts
        normalized.scheme = scheme
        return normalized.url
    }

    private var canQueue: Bool {
        guard canEdit, title.utf8.count <= 512 else { return false }
        switch mode {
        case .paste: return !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            content.utf8.count <= 200_000
        case .link: return validLink != nil
        case .file: return file != nil && !readingFile
        }
    }

    var body: some View {
        editorForm
            .toolbar {
                ToolbarItem(placement: .primaryAction) { submitToolbar }
            }
            .fileImporter(isPresented: $selectingFile, allowedContentTypes: supportedFileTypes,
                          onCompletion: receiveFile)
            .alert("Add to the Wiki queue?", isPresented: $confirming) {
                Button("Cancel", role: .cancel) {}
                Button("Queue input") { Task { await submit() } }
            } message: {
                Text(confirmationMessage)
            }
    }

    private var editorForm: some View {
        Form {
            sourceKind
            sourceDetails
            if let notice {
                Section {
                    WorkspaceStatusNotice(notice, icon: queued ? "checkmark.circle" : "exclamationmark.circle")
                        .accessibilityIdentifier("wiki-input-submit-notice")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .background(WorkspacePaneSurface(palette.grouped).ignoresSafeArea(.container))
        .navigationTitle("New Wiki Page")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
    }

    private var sourceKind: some View {
    Section {
        Picker("Source", selection: $mode) {
            ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .disabled(!canEdit)
        .accessibilityIdentifier("wiki-input-source-mode")
        TextField("Title (optional)", text: $title)
            .focused($focused, equals: .title)
            .disabled(!canEdit)
            .accessibilityIdentifier("wiki-input-title")
    } header: {
        EmptyView()
    } footer: {
        Text(title.utf8.count > 512 ? "The title is too long." :
            "The server processes sources in the background and may create or update Wiki pages.")
    }
    }

    private var sourceDetails: some View {
    Section {
        switch mode {
        case .paste:
            TextEditor(text: $content)
                .frame(minHeight: 150)
                .focused($focused, equals: .paste)
                .disabled(!canEdit)
                .accessibilityLabel("Text or Markdown")
                .accessibilityIdentifier("wiki-input-content")
        case .link:
            TextField("https://example.com", text: $link)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused, equals: .link)
                .disabled(!canEdit)
                .accessibilityIdentifier("wiki-input-url")
        case .file:
            fileRows
        }
    } header: {
        switch mode {
        case .paste: Text("Text or Markdown")
        case .link: Text("Web address")
        case .file: Text("Text or Markdown file")
        }
    } footer: {
        switch mode {
        case .paste:
            if content.utf8.count > 200_000 { Text("This source is too long. Shorten it before submitting.") }
        case .link:
            if !link.isEmpty && validLink == nil { Text("Enter an HTTP or HTTPS URL without embedded credentials.") }
            else if validLink?.scheme == "http" { Text("The server will fetch this address over unencrypted HTTP.") }
            else { Text("The Task Manager server fetches this URL. Don’t include credentials or private links you do not intend to share.") }
        case .file:
            Text("Choose a UTF-8 text or Markdown file, up to 10 MB.")
        }
    }
    }

    @ViewBuilder private var fileRows: some View {
        if let file {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: file.name).font(.body).lineLimit(2)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "doc.text")
            }
            .accessibilityIdentifier("wiki-input-selected-file")
        }
        if readingFile {
            ProgressView("Reading file…")
        } else {
            Button(file == nil ? "Choose a file" : "Replace file", systemImage: "folder") {
                focused = nil
                selectingFile = true
            }
            .disabled(!canEdit)
            .accessibilityIdentifier("wiki-input-choose-file")
        }
        if let fileError { Text(fileError).font(.footnote).foregroundStyle(.red) }
    }

    @ViewBuilder private var submitToolbar: some View {
        if queued {
            Button("Done") { dismiss() }
                .accessibilityIdentifier("wiki-input-done")
        } else if saving {
            ProgressView().accessibilityLabel("Adding input")
        } else {
            Button("Add to queue") {
                focused = nil
                confirming = true
            }
            .disabled(!canQueue)
            .accessibilityIdentifier("wiki-input-submit")
        }
    }

    private var supportedFileTypes: [UTType] {
        [UTType.plainText, UTType(filenameExtension: "md"), UTType(filenameExtension: "markdown")]
            .compactMap { $0 }
    }

    private var confirmationMessage: LocalizedStringKey {
        switch mode {
        case .paste: "This sends the text to the connected Task Manager server for processing."
        case .link: "The connected Task Manager server will fetch this link and process the page."
        case .file: "This uploads the selected file to the connected Task Manager server for processing."
        }
    }

    @MainActor private func receiveFile(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        readingFile = true
        fileError = nil
        Task {
            defer { readingFile = false }
            do { file = try await Task.detached { try WikiSourceDocument.read(url) }.value }
            catch {
                fileError = (error as? WikiSourceDocument.Invalid)?.errorDescription ??
                    "Couldn’t read this file. Choose a local UTF-8 text or Markdown document."
            }
        }
    }

    @MainActor private func submit() async {
        guard canQueue else { return }
        saving = true
        notice = nil
        defer { saving = false }
        do {
            let id: String
            switch mode {
            case .paste: id = try await api.enqueueWikiSource(title: title, content: content, address: nil)
            case .link:
                guard let validLink else { return }
                id = try await api.enqueueWikiSource(title: title, content: validLink.absoluteString, address: validLink)
            case .file:
                guard let file else { return }
                id = try await api.uploadWikiSource(title: title, document: file)
            }
            queued = true
            notice = "Added to the Wiki queue."
            do { _ = try await api.wikiInput(id) }
            catch { notice = "The server accepted the input. Its latest status couldn’t be loaded." }
            await onQueued()
        } catch TaskManagerAPI.Failure.http(let code) where [400, 401, 403, 413, 422].contains(code) {
            notice = "The server rejected the input. Check the connection, permissions, and source length."
        } catch {
            submissionUncertain = true
            notice = "Couldn’t confirm that the input was added. Go back and check the queue before submitting again."
        }
    }
}

private struct WikiSourceDocument: Sendable {
    let name: String
    let data: Data
    let mime: String

    enum Invalid: LocalizedError {
        case wrongType, tooLarge, notText
        var errorDescription: String? {
            switch self {
            case .wrongType: "Choose a .md, .markdown, or .txt file."
            case .tooLarge: "Choose a file smaller than 10 MB."
            case .notText: "The file must contain non-empty UTF-8 text."
            }
        }
    }

    nonisolated static func read(_ url: URL) throws -> Self {
        let ext = url.pathExtension.lowercased()
        guard ["md", "markdown", "txt"].contains(ext) else { throw Invalid.wrongType }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let max = 10 * 1024 * 1024
        let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard attributes.isRegularFile == true, let size = attributes.fileSize, size > 0 else {
            throw Invalid.notText
        }
        guard size <= max else { throw Invalid.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let bytes = try handle.read(upToCount: min(256 * 1024, max - data.count + 1)), !bytes.isEmpty {
            data.append(bytes)
            guard data.count <= max else { throw Invalid.tooLarge }
        }
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0"),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Invalid.notText }
        // Preserve Unicode display names, but never let a filename escape a multipart header.
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\"\\/"))
        let base = String(url.deletingPathExtension().lastPathComponent.unicodeScalars.prefix(140))
            .components(separatedBy: forbidden).joined(separator: "_")
        return Self(name: (base.isEmpty ? "Source" : base) + "." + ext, data: data,
                    mime: ext == "txt" ? "text/plain" : "text/markdown")
    }
}

private extension TaskManagerAPI {
    func enqueueWikiSource(title: String, content: String, address: URL?) async throws -> String {
        struct Draft: Encodable {
            let kind: String
            let title: String
            let raw_content: String
            let source_meta: [String: String]?
        }
        let body = try JSONEncoder().encode(Draft(kind: address == nil ? "paste" : "link",
            title: title.trimmingCharacters(in: .whitespacesAndNewlines), raw_content: content,
            source_meta: address.map { ["url": $0.absoluteString] }))
        let receipt: WikiQueueReceipt = try await request(["api", "wiki", "inputs"], method: "POST",
                                                         body: body, contentType: "application/json")
        return try verifiedWikiQueueReceipt(receipt)
    }

    func uploadWikiSource(title: String, document: WikiSourceDocument) async throws -> String {
        let boundary = "WikiInput-" + UUID().uuidString
        var body = Data()
        func append(_ text: String) { body.append(contentsOf: text.utf8) }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\n\(cleanTitle)\r\n")
        }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(document.name)\"\r\n")
        append("Content-Type: \(document.mime)\r\n\r\n")
        body.append(document.data)
        append("\r\n--\(boundary)--\r\n")
        let receipt: WikiQueueReceipt = try await request(["api", "wiki", "inputs", "upload"], method: "POST",
            body: body, contentType: "multipart/form-data; boundary=\(boundary)", timeout: 60)
        return try verifiedWikiQueueReceipt(receipt)
    }

    private struct WikiQueueReceipt: Decodable { let id: String; let status: String }

    private func verifiedWikiQueueReceipt(_ receipt: WikiQueueReceipt) throws -> String {
        guard UUID(uuidString: receipt.id) != nil, receipt.status == "pending" else { throw Failure.invalidResponse }
        return receipt.id
    }

    func requeueFailedWikiInput(_ id: String) async throws -> WikiInputSummary {
        guard UUID(uuidString: id) != nil else { throw Failure.invalidResponse }
        let receipt: WikiInputSummary = try await request(["api", "wiki", "inputs", id, "retry"], method: "POST")
        guard receipt.id == id, receipt.knownStatus == .pending else { throw Failure.invalidResponse }
        return receipt
    }
}

@MainActor @Observable private final class WikiAskState {
    var draft = ""
    var turns: [WikiQueryTurn] = []
    var pending: String?
    var failure: String?
    var editorSend: ConfirmedChatSend?
    var recoveredDraft: ComposerReplacement?

    var question: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canAsk: Bool { pending == nil && !question.isEmpty && question.unicodeScalars.count <= 2000 }

    func send(using api: TaskManagerAPI) {
        guard canAsk else { return }
        let input = question
        let previous = turns
        pending = input
        failure = nil
        editorSend = ConfirmedChatSend(submitted: draft)
        draft = ""
        Task {
            defer { pending = nil }
            do {
                let reply = try await api.askWiki(input, history: previous)
                turns.append(WikiQueryTurn(question: input, result: reply))
            } catch {
                if draft.isEmpty {
                    draft = input
                    editorSend = nil
                    recoveredDraft = ComposerReplacement(text: input, selection: NSRange(location: input.utf16.count, length: 0))
                }
                failure = "Couldn’t get a Wiki answer. The request was not retried."
            }
        }
    }
}

private struct WikiAskScreen: View {
    let api: TaskManagerAPI
    @Bindable var state: WikiAskState
    @Environment(\.workspacePanePalette) private var palette
    @State private var confirm = false
    @State private var questionFocused = false
    @State private var questionSelection = NSRange(location: 0, length: 0)
    @State private var composing = false

    private var isEmpty: Bool { state.turns.isEmpty && state.pending == nil && state.failure == nil }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(state.turns) { turn in
                        answerTurn(turn).id(turn.id)
                    }
                    if let pending = state.pending {
                        questionBubble(pending)
                        HStack(spacing: 9) {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                            Text("Looking up Wiki sources…").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                    }
                    if let failure = state.failure {
                        WorkspaceStatusNotice(failure, icon: "exclamationmark.circle")
                    }
                    Color.clear.frame(height: 1).id("wiki-ask-end")
                }
                .frame(maxWidth: 660, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .overlay {
                if isEmpty {
                    WikiPanePlaceholder(title: "Ask a question",
                        subtitle: "Get an answer grounded in your Wiki and open any citation to read its source.",
                        symbol: "sparkles")
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("wiki-ask-empty")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: state.turns.last?.id) { _, id in
                if let id { scroll.scrollTo(id, anchor: .top) }
            }
            .onChange(of: state.pending != nil) { _, busy in
                if busy { scroll.scrollTo("wiki-ask-end", anchor: .bottom) }
            }
        }
        .background(palette.detail.ignoresSafeArea(.container))
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .navigationTitle("Ask Wiki")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Ask the Wiki model?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Ask Wiki") { state.send(using: api) }
        } message: {
            Text("Your question and recent answers are sent to the server’s configured model. This may incur model usage costs.")
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if state.question.unicodeScalars.count > 2000 {
                Text("Use 2,000 characters or fewer.")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 12)
            }
            HStack(alignment: .bottom, spacing: 3) {
                ComposerTextView(text: $state.draft, selection: $questionSelection,
                                 focused: $questionFocused, composing: $composing,
                                 replacement: state.recoveredDraft, confirmedSend: state.editorSend,
                                 choices: false, accessibilityTitle: "Ask about your Wiki",
                                 accessibilityID: "wiki-ask-question", handle: { _ in })
                    .overlay(alignment: .topLeading) {
                        if state.draft.isEmpty && !composing {
                            Text("Ask about your Wiki").foregroundStyle(.secondary)
                                .lineLimit(1).padding(.top, 10)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                Button {
                    questionFocused = false
                    confirm = true
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(state.canAsk ? Color.white : Color.secondary)
                        .frame(width: 31, height: 31)
                        .background(state.canAsk ? Color.accentColor : Color.secondary.opacity(0.12), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!state.canAsk || composing)
                .accessibilityLabel("Ask")
                .accessibilityIdentifier("wiki-ask-submit")
            }
            .padding(.leading, 15).padding(.trailing, 4).padding(.vertical, 3)
            .background { composerSurface }
        }
        .frame(maxWidth: 660)
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, questionFocused ? 4 : 12)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var composerSurface: some View {
        let shape = RoundedRectangle(cornerRadius: 22)
        if #available(iOS 26.0, *) {
            shape.fill(.clear)
                .glassEffect(.regular, in: shape)
                .overlay { shape.strokeBorder(Color.secondary.opacity(0.12)) }
                .allowsHitTesting(false)
        } else {
            shape.fill(.regularMaterial)
                .overlay { shape.strokeBorder(Color.secondary.opacity(0.17)) }
                .allowsHitTesting(false)
        }
    }

    private func questionBubble(_ question: String) -> some View {
        Text(verbatim: question)
            .font(.body.weight(.medium))
            .textSelection(.enabled)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func answerTurn(_ turn: WikiQueryTurn) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            questionBubble(turn.question)
            HStack(spacing: 8) {
                WikiTileIcon(symbol: "sparkles", size: 29)
                Text("Wiki answer").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let model = turn.result.model, !model.isEmpty {
                    Text(verbatim: model).font(.caption).foregroundStyle(.secondary)
                }
            }
            ChatMarkdown(source: turn.result.answer, selectsText: true)
                .environment(\.openURL, OpenURLAction { _ in .discarded })
            let citations = turn.result.citedSources
            if !citations.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Citations").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    ForEach(citations) { source in
                        NavigationLink {
                            WikiPageScreen(api: api, id: source.pageId, onSave: {})
                        } label: {
                            HStack(alignment: .top, spacing: 9) {
                                WikiTileIcon(symbol: "book")
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: source.pageTitle).font(.subheadline.weight(.semibold))
                                    Text(verbatim: source.id + " · " + source.heading)
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let snippet = source.snippet, !snippet.isEmpty {
                                        Text(verbatim: snippet).font(.caption)
                                            .foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.forward").font(.caption.weight(.medium))
                                    .foregroundStyle(.tertiary).padding(.top, 7).accessibilityHidden(true)
                            }
                            .modifier(WikiTileSurface())
                            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(.quaternary).allowsHitTesting(false) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("wiki-citation-" + source.id)
                    }
                }
            }
        }
    }
}

// Management routes are deliberately scoped to actual Wiki pages, never the
// read-only pseudo-pages that expose Notebook or Artifact content.
private struct WikiManagedPage: Decodable, Equatable, Identifiable {
    let page: WikiPage
    let deleted: Bool?
    var id: String { page.id }

    private enum CodingKeys: String, CodingKey { case deleted }
    init(page: WikiPage, deleted: Bool?) { self.page = page; self.deleted = deleted }
    init(from decoder: Decoder) throws {
        page = try WikiPage(from: decoder)
        deleted = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Bool.self, forKey: .deleted)
    }

    static func permitsID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && id.utf8.count <= 256 &&
        !id.contains(where: { $0.isWhitespace || $0.isNewline || ":/\\%?#".contains($0) })
    }
    var manageable: Bool { Self.permitsID(id) && deleted != nil && page.content != nil }
}

private struct WikiRevision: Decodable, Equatable, Identifiable {
    let id: String
    let pageId: String
    let operation: String
    let prevContent: String?
    let newContent: String?
    let prevTags: [String]?
    let newTags: [String]?
    let createdAt: Date

    // The backend stores the new version in the snapshot. DELETE snapshots
    // deliberately have an empty body; choose an earlier revision instead.
    var canRestore: Bool { operation.uppercased() != "DELETE" && newContent != nil }
}

private enum WikiManagementIssue: LocalizedError {
    case directRequired, changed, missingState
    var errorDescription: String? {
        switch self {
        case .directRequired: "Connect to the server normally to manage Wiki history. iCloud Bridge does not support these actions."
        case .changed: "The page or revision changed on the server. Review the latest content before trying again."
        case .missingState: "The server did not provide the page state needed for this action."
        }
    }
}

private extension TaskManagerAPI {
    func wikiManagedPage(_ id: String, presentation: Bool = false) async throws -> WikiManagedPage {
        struct Response: Decodable { let page: WikiManagedPage }
        let response: Response = try await request(["api", "wiki", "pages", id], bridgePresentationOnly: presentation)
        guard response.page.id == id else { throw Failure.invalidResponse }
        return response.page
    }

    // Use the authorized configured transport directly for management
    // preflights. A concurrent recovery probe must never turn a stale
    // Bridge presentation snapshot into a valid write precondition.
    private func wikiManagementRoute() async throws -> TaskManagerAPI {
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.normalRouteAvailable() else {
            throw WikiManagementIssue.directRequired
        }
        return route
    }

    private func wikiDirectRequest<T: Decodable>(_ path: [String], query: [URLQueryItem] = [],
        method: String = "GET", body: Data? = nil) async throws -> T {
        let result = try await directResourceResponse(.init(segments: path, query: query,
            method: method, body: body, contentType: body == nil ? nil : "application/json",
            headers: [:], rawText: false, timeout: 15, includeToken: true))
        guard (200..<300).contains(result.status) else { throw Failure.http(result.status) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(T.self, from: result.data) }
        catch { throw Failure.invalidResponse }
    }

    func wikiLiveRead<T: Decodable>(_ path: [String], query: [URLQueryItem] = []) async throws -> T {
        try await wikiManagementRoute().wikiDirectRequest(path, query: query)
    }

    private func wikiDirectPage(_ id: String) async throws -> WikiManagedPage {
        struct Response: Decodable { let page: WikiManagedPage }
        guard WikiManagedPage.permitsID(id) else { throw Failure.invalidResponse }
        let value: Response = try await wikiDirectRequest(["api", "wiki", "pages", id])
        guard value.page.id == id, value.page.manageable else { throw WikiManagementIssue.missingState }
        return value.page
    }

    func wikiLivePage(_ id: String) async throws -> WikiManagedPage {
        try await wikiManagementRoute().wikiDirectPage(id)
    }

    func wikiDeletedPages() async throws -> (pages: [WikiManagedPage], limited: Bool) {
        struct Response: Decodable { let rows: [WikiManagedPage] }
        let result: Response = try await wikiLiveRead(["api", "wiki", "pages"], query: [
            .init(name: "fields", value: "meta"), .init(name: "include_deleted", value: "true"),
            .init(name: "limit", value: "2000")])
        guard result.rows.count <= 2000, result.rows.allSatisfy({ $0.deleted != nil }) else {
            throw WikiManagementIssue.missingState
        }
        var seen: Set<String> = []
        let filtered = result.rows.filter { $0.deleted == true && WikiManagedPage.permitsID($0.id) && seen.insert($0.id).inserted }
        return (filtered, result.rows.count == 2000)
    }

    func wikiRevisionIndex(page id: String, limit: Int) async throws -> [WikiRevision] {
        struct Response: Decodable { let rows: [WikiRevision] }
        guard WikiManagedPage.permitsID(id), (1...100).contains(limit) else { throw Failure.invalidResponse }
        let response: Response = try await wikiLiveRead(["api", "wiki", "pages", id, "revisions"],
            query: [.init(name: "limit", value: String(limit))])
        var seen: Set<String> = []
        guard response.rows.count <= limit, response.rows.allSatisfy({
            $0.pageId == id && WikiManagedPage.permitsID($0.id) && seen.insert($0.id).inserted
        }) else { throw Failure.invalidResponse }
        return response.rows
    }

    private func wikiDirectRevision(page id: String, revision rid: String) async throws -> WikiRevision {
        guard WikiManagedPage.permitsID(id), WikiManagedPage.permitsID(rid) else { throw Failure.invalidResponse }
        let result: WikiRevision = try await wikiDirectRequest(["api", "wiki", "pages", id, "revisions", rid])
        guard result.id == rid, result.pageId == id else { throw Failure.invalidResponse }
        return result
    }

    func wikiRevision(page id: String, revision rid: String) async throws -> WikiRevision {
        try await wikiManagementRoute().wikiDirectRevision(page: id, revision: rid)
    }

    func deleteWikiManagedPage(_ initial: WikiManagedPage) async throws -> WikiManagedPage {
        struct Receipt: Decodable { let deleted: String }
        guard initial.manageable, initial.deleted == false else { throw WikiManagementIssue.missingState }
        let route = try await wikiManagementRoute()
        guard try await route.wikiDirectPage(initial.id) == initial else { throw WikiManagementIssue.changed }
        try Task.checkCancellation()
        do {
            let receipt: Receipt = try await route.wikiDirectRequest(["api", "wiki", "pages", initial.id], method: "DELETE")
            guard receipt.deleted == initial.id else { throw Failure.invalidResponse }
            let current = try await route.wikiDirectPage(initial.id)
            guard current.deleted == true else { throw Failure.invalidResponse }
            await clearLocalBridgeCache()
            return current
        } catch {
            await clearLocalBridgeCache()
            throw error
        }
    }

    func restoreWikiRevision(_ revision: WikiRevision, to initial: WikiManagedPage) async throws -> WikiManagedPage {
        guard initial.manageable, revision.pageId == initial.id, revision.canRestore else { throw WikiManagementIssue.missingState }
        let route = try await wikiManagementRoute()
        guard try await route.wikiDirectRevision(page: initial.id, revision: revision.id) == revision,
              try await route.wikiDirectPage(initial.id) == initial else { throw WikiManagementIssue.changed }
        try Task.checkCancellation()
        do {
            let body = try JSONEncoder().encode(["revision_id": revision.id])
            let saved: WikiManagedPage = try await route.wikiDirectRequest(["api", "wiki", "pages", initial.id, "restore"], method: "POST", body: body)
            guard saved.id == initial.id, saved.deleted == false,
                  saved.page.content == revision.newContent, (saved.page.tags ?? []) == (revision.newTags ?? []) else {
                throw Failure.invalidResponse
            }
            await clearLocalBridgeCache()
            return saved
        } catch {
            await clearLocalBridgeCache()
            throw error
        }
    }

}

private struct WikiDeletedPagesScreen: View {
    let api: TaskManagerAPI
    let onChange: () async -> Void
    @Environment(\.workspacePanePalette) private var palette
    @State private var pages: [WikiManagedPage]?
    @State private var failure: String?
    @State private var limited = false
    @State private var loading = false

    var body: some View {
        List {
            if let failure {
                Section {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }
                }
            }
            if let pages {
                if pages.isEmpty && failure == nil {
                    ContentUnavailableView("No deleted pages", systemImage: "trash")
                        .listRowBackground(Color.clear)
                }
                if limited {
                    Text("Showing deleted pages among the server’s latest 2,000 pages.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(pages) { record in
                    NavigationLink {
                        WikiPageScreen(api: api, id: record.id, onSave: {
                            await load()
                            await onChange()
                        })
                    } label: {
                        WikiDirectoryRow(page: record.page, active: false, compact: false)
                    }
                    .accessibilityIdentifier("wiki-deleted-page-" + record.id)
                    .listRowBackground(Color.clear)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .workspacePaneCanvas(palette.grouped)
        .overlay { if loading && pages == nil { WikiCenteredLoading("Loading deleted pages…", id: "wiki-deleted-loading") } }
        .navigationTitle("Deleted pages")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    @MainActor private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await api.wikiDeletedPages()
            guard !Task.isCancelled else { return }
            pages = result.pages
            limited = result.limited
            failure = nil
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

private struct WikiHistoryScreen: View {
    let api: TaskManagerAPI
    let initial: WikiManagedPage
    let onRestore: (WikiManagedPage) async -> Void
    @Environment(\.workspacePanePalette) private var palette
    @State private var current: WikiManagedPage?
    @State private var entries: [WikiRevision]?
    @State private var failure: String?
    @State private var loading = false
    @State private var limit = 30

    var body: some View {
        List {
            if let failure {
                Section {
                    Text(failure).foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }
                }
            }
            if let entries {
                if entries.isEmpty && failure == nil {
                    ContentUnavailableView("No page history", systemImage: "clock.arrow.circlepath")
                        .listRowBackground(Color.clear)
                }
                ForEach(entries) { entry in
                    NavigationLink {
                        if let current {
                            WikiRevisionScreen(api: api, current: current, revisionID: entry.id) { restored in
                                await onRestore(restored)
                                await load()
                            }
                        }
                    } label: {
                        HStack(alignment: .center, spacing: 12) {
                            WikiTileIcon(symbol: entry.operation.uppercased() == "DELETE" ? "trash" : "clock.arrow.circlepath")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: entry.operation.capitalized).font(.subheadline.weight(.semibold))
                                Text(entry.createdAt, format: .dateTime.month().day().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(current == nil || failure != nil || loading)
                    .accessibilityIdentifier("wiki-revision-" + entry.id)
                }
                if entries.count == limit {
                    if limit < 100 {
                        Button("Load more revisions") { limit = 100; Task { await load() } }
                    } else {
                        Text("Showing the latest 100 revisions.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Page history")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)
        .workspacePaneCanvas(palette.grouped)
        .overlay { if loading && entries == nil { WikiCenteredLoading("Loading history…", id: "wiki-history-loading") } }
        .task { await load() }
        .refreshable { await load() }
    }

    @MainActor private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await api.wikiLivePage(initial.id)
            let revisions = try await api.wikiRevisionIndex(page: initial.id, limit: limit)
            guard !Task.isCancelled else { return }
            current = page
            entries = revisions
            failure = nil
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

private struct WikiRevisionScreen: View {
    let api: TaskManagerAPI
    let current: WikiManagedPage
    let revisionID: String
    let onRestore: (WikiManagedPage) async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @State private var revision: WikiRevision?
    @State private var loading = false
    @State private var confirmRestore = false
    @State private var restoring = false
    @State private var blocked = false
    @State private var failure: String?
    @State private var previous = false

    var body: some View {
        Group {
            if let revision {
                VStack(spacing: 12) {
                    if let failure {
                        WorkspaceStatusNotice(failure, icon: "exclamationmark.circle", identifier: "wiki-restore-notice")
                            .padding(.horizontal)
                    }
                    HStack {
                        Text(revision.operation.capitalized).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(revision.createdAt, format: .dateTime.month().day().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.horizontal)
                    Picker("Revision snapshot", selection: $previous) {
                        Text("After").tag(false)
                        Text("Before").tag(true)
                    }.pickerStyle(.segmented).padding(.horizontal)
                    if let tags = previous ? revision.prevTags : revision.newTags, !tags.isEmpty {
                        Text(tags.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal)
                    }
                    WikiDocumentReader(summary: nil,
                        document: (previous ? revision.prevContent : revision.newContent) ?? "",
                        emptyMessage: "This snapshot is empty.")
                        .id(previous)
                }
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn’t load revision", systemImage: "clock.arrow.circlepath")
                } description: { Text(failure) } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else {
                WikiCenteredLoading("Loading revision…", id: "wiki-revision-loading")
            }
        }
        .navigationTitle("Revision")
        .navigationBarTitleDisplayMode(.inline)
        .workspacePaneCanvas(palette.detail)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if revision?.canRestore == true {
                    Button("Restore version", systemImage: "arrow.uturn.backward") { confirmRestore = true }
                        .accessibilityIdentifier("wiki-restore-version")
                        .disabled(restoring || blocked || previous || loading)
                }
            }
        }
        .alert("Restore this version?", isPresented: $confirmRestore) {
            Button("Cancel", role: .cancel) {}
            Button("Restore", role: .destructive) { Task { await restore() } }
        } message: {
            Text("This replaces the current page content and tags with the displayed version, makes the page visible if deleted, and records a new revision.")
        }
        .task { await load() }
    }

    @MainActor private func load() async {
        guard !loading, !restoring else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await api.wikiRevision(page: current.id, revision: revisionID)
            guard !Task.isCancelled else { return }
            revision = result
            failure = nil
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }

    @MainActor private func restore() async {
        guard !restoring, !blocked, !previous, let revision, revision.canRestore else { return }
        restoring = true
        defer { restoring = false }
        do {
            let result = try await api.restoreWikiRevision(revision, to: current)
            await onRestore(result)
            dismiss()
        } catch {
            blocked = true
            failure = "Restore not confirmed. Return to page history and refresh before trying again. " + error.localizedDescription
        }
    }
}

private struct WikiPageScreen: View {
    let api: TaskManagerAPI
    let id: String
    var onEditingChange: (Bool) -> Void = { _ in }
    let onSave: () async -> Void
    @State private var record: WikiManagedPage?
    @State private var documentVersion = UUID()
    @State private var failure: String?
    @State private var editing = false
    @State private var showsHistory = false
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var awaitingRecheck = false
    @State private var loadGeneration = UUID()
    private var page: WikiPage? { record?.page }

    var body: some View {
        Group {
            if let page {
                VStack(spacing: 8) {
                    if record?.deleted == true {
                        WorkspaceStatusNotice("This page is deleted. Restore an earlier version in Page history.", icon: "trash",
                                              identifier: "wiki-page-deleted-notice")
                            .padding(.horizontal)
                    }
                    if let failure {
                        WorkspaceStatusNotice(failure, icon: "exclamationmark.circle")
                            .padding(.horizontal)
                        Button("Check page status") { Task { await load(requireLive: awaitingRecheck) } }
                            .disabled(deleting)
                            .accessibilityIdentifier("wiki-page-check-status")
                    }
                    WikiDocumentReader(summary: page.summary, document: page.content ?? "", article: page)
                        .id(documentVersion)
                        .accessibilityIdentifier("wiki-page-content")
                        .refreshable { await load(requireLive: awaitingRecheck) }
                }
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn’t open page", systemImage: "doc")
                } description: { Text(failure) } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else {
                WikiCenteredLoading("Opening page…", id: "wiki-page-initial-loading")
            }
        }
        .navigationTitle(page?.title ?? "Wiki page")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let content = page?.content, !content.isEmpty {
                    Button("Copy Markdown", systemImage: "document.on.document") {
                        UIPasteboard.general.string = content
                    }
                }
                if page?.editable == true && record?.deleted != true {
                    Button("Edit page", systemImage: "pencil") { editing = true }
                        .disabled(deleting || awaitingRecheck)
                }
                if record?.manageable == true {
                    Menu {
                        Button("Page history", systemImage: "clock.arrow.circlepath") { showsHistory = true }
                            .accessibilityIdentifier("wiki-page-history")
                        if record?.deleted == false {
                            Button("Delete page", systemImage: "trash", role: .destructive) { confirmDelete = true }
                                .accessibilityIdentifier("wiki-delete-page")
                                .disabled(awaitingRecheck || failure != nil)
                        }
                    } label: {
                        Label("Page actions", systemImage: "ellipsis.circle")
                    }
                    .accessibilityIdentifier("wiki-page-actions")
                    .disabled(deleting)
                }
            }
        }
        .alert("Delete this Wiki page?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { Task { await deletePage() } }
        } message: { Text("The page will be hidden from the shared index. Its history is retained so you can restore an earlier version.") }
        .onChange(of: editing || showsHistory, initial: true) { _, active in onEditingChange(active) }
        .navigationDestination(isPresented: $editing) {
            if let page {
                WikiEditor(api: api, initial: page) { saved in
                    loadGeneration = UUID()
                    apply(WikiManagedPage(page: saved, deleted: record?.deleted))
                    failure = nil
                    await onSave()
                }
            }
        }
        .navigationDestination(isPresented: $showsHistory) {
            if let record {
                WikiHistoryScreen(api: api, initial: record) { restored in
                    apply(restored)
                    failure = nil
                    awaitingRecheck = false
                    await onSave()
                }
            }
        }
        .task { await load() }
        .modifier(BridgeVisibleRefresh(api: api, interval: 180, resources: ["wikiPage"]) {
            if !editing && !showsHistory && !deleting && !awaitingRecheck { await load() }
        })
    }

    @MainActor private func apply(_ fresh: WikiManagedPage) {
        if record != fresh { documentVersion = UUID() }
        record = fresh
    }

    @MainActor private func load(requireLive: Bool = false) async {
        guard !deleting else { return }
        let generation = UUID()
        loadGeneration = generation
        do {
            let fresh = try await (requireLive ? api.wikiLivePage(id) : api.wikiManagedPage(id, presentation: true))
            guard !Task.isCancelled, generation == loadGeneration else { return }
            apply(fresh)
            failure = nil
            if requireLive { awaitingRecheck = false; await onSave() }
        } catch {
            if !Task.isCancelled && generation == loadGeneration { self.failure = error.localizedDescription }
        }
    }

    @MainActor private func deletePage() async {
        guard !deleting, !awaitingRecheck, let record, record.deleted == false else { return }
        deleting = true
        loadGeneration = UUID()
        defer { deleting = false }
        do {
            let deleted = try await api.deleteWikiManagedPage(record)
            apply(deleted)
            failure = nil
            await onSave()
        } catch {
            awaitingRecheck = true
            failure = "Deletion not confirmed. Check the latest page status before trying again. " + error.localizedDescription
        }
    }
}

// Bound each window before parsing; carry Markdown constructs across windows.
// Selection remains a single target for source pages and disabled per formatted node.
struct WikiDocumentReader: View {
    let summary: String?
    let document: String
    var emptyMessage: LocalizedStringKey = "This page is empty."
    var article: WikiPage? = nil
    @State private var windows: [WikiMarkdownWindow] = []
    @State private var showSource = false
    @Environment(\.isWideWorkspace) private var isWideWorkspace

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let article, document.isEmpty || !windows.isEmpty {
                    articleHeader(article)
                } else if !windows.isEmpty, let summary, !summary.isEmpty {
                    Text(String(summary.unicodeScalars.prefix(400))).foregroundStyle(.secondary)
                }
                if document.isEmpty {
                    Text(emptyMessage).foregroundStyle(.secondary)
                } else if !windows.isEmpty {
                    if article == nil {
                        Button(showSource ? "Show Markdown" : "Show source") { showSource.toggle() }
                            .buttonStyle(.bordered)
                    }
                    ForEach(Array(windows.enumerated()), id: \.offset) { index, window in
                        region(window, index: index)
                    }
                    if windows.last?.next != nil {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .task(id: windows.count) { await appendWindows() }
                    }
                }
            }
            .frame(maxWidth: article == nil ? (isWideWorkspace ? 678 : 720) : 660, alignment: .leading)
            .padding(.horizontal, article == nil ? (isWideWorkspace ? 27 : 18) : (isWideWorkspace ? 28 : 20))
            .padding(.vertical, article == nil ? (isWideWorkspace ? 22 : 18) : 22)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("wiki-article-scroll")
        .overlay {
            if !document.isEmpty && windows.isEmpty {
                WikiCenteredLoading("Preparing article…", id: "wiki-reader-initial-loading")
            }
        }
        .task {
            if windows.isEmpty { await appendWindows() }
        }
    }

    private func articleHeader(_ page: WikiPage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Wiki article", systemImage: "book")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            Text(page.title)
                .font(.largeTitle.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("wiki-article-title")
            if let summary, !summary.isEmpty {
                Text(String(summary.unicodeScalars.prefix(400)))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let tags = page.tags, !tags.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) { articleTags(tags) }
                    VStack(alignment: .leading, spacing: 5) { articleTags(tags) }
                }
            }
            HStack(alignment: .firstTextBaseline) {
                if let stamp = page.updatedAt, stamp.isFinite, stamp > 0 {
                    Text(Date(timeIntervalSince1970: stamp), format: .dateTime.month(.abbreviated).day().year())
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Last updated \(Date(timeIntervalSince1970: stamp).formatted(date: .abbreviated, time: .omitted))"))
                }
                Spacer(minLength: 8)
                if !document.isEmpty {
                    Button {
                        showSource.toggle()
                    } label: {
                        Label(showSource ? "Show Markdown" : "Show source",
                              systemImage: showSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }
            }
            Divider().padding(.top, 3)
        }
        .padding(.bottom, 5)
    }

    @ViewBuilder private func articleTags(_ tags: [String]) -> some View {
        ForEach(Array(tags.prefix(5).enumerated()), id: \.offset) { _, tag in WikiTagChip(tag) }
        if tags.count > 5 { Text("+\(tags.count - 5)").font(.caption2).foregroundStyle(.secondary) }
    }

    private func region(_ window: WikiMarkdownWindow, index: Int) -> some View {
        Group {
            if !showSource, let markdown = window.markdown {
                ChatMarkdown(source: markdown, selectsText: false, continuedTable: window.continuedTable).equatable()
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    if !showSource {
                        Label("This part is too wide or long to format.", systemImage: "doc.plaintext")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(verbatim: window.source).font(.body.monospaced()).textSelection(.enabled)
                }
            }
        }
        .accessibilityIdentifier("wiki-markdown-region-\(index)")
    }

    @MainActor private func appendWindows() async {
        let count = windows.count
        guard !document.isEmpty, let start = count == 0
                ? WikiMarkdownWindow.Position(index: document.startIndex) : windows.last?.next else { return }
        let work = Task.detached(priority: .userInitiated) { [document] in
            var batch: [WikiMarkdownWindow] = []
            var position: WikiMarkdownWindow.Position? = start
            for _ in 0..<6 {
                guard let current = position, !Task.isCancelled else { break }
                let window = WikiMarkdownWindow.read(document, from: current)
                batch.append(window)
                position = window.next
            }
            return batch
        }
        let batch = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled, count == windows.count else { return }
        windows.append(contentsOf: batch)
    }

}

struct WikiMarkdownWindow {
    struct Fence {
        let marker: Character
        let length: Int
        let opening: String
    }
    struct Table {
        let header: String
        let separator: String
        let columns: Int
    }
    struct Position {
        let index: String.Index
        var fence: Fence? = nil
        var table: Table? = nil
        var insideLongLine = false
    }
    let source: String
    let markdown: String?
    let continuedTable: Bool
    let next: Position?

    static func read(_ document: String, from start: Position) -> Self {
        let scalars = document.unicodeScalars
        var index = start.index
        var fence = start.fence
        var table = start.table
        var rendered = fence.map { $0.opening + "\n" }
            ?? table.map { $0.header + "\n" + $0.separator + "\n" } ?? ""
        var lines = 0
        var length = 0
        var cells = table?.columns ?? 0
        var continuation = start.insideLongLine
        func line(_ from: String.Index, limit: Int = 6000) -> (String, String.Index, Int, Bool) {
            var end = from
            for n in 0..<limit {
                guard end < scalars.endIndex else { return (String(scalars[from..<end]), end, n, true) }
                let scalar = scalars[end]
                end = scalars.index(after: end)
                if scalar == "\n" { return (String(scalars[from..<end]), end, n + 1, true) }
            }
            return (String(scalars[from..<end]), end, limit, end == scalars.endIndex || scalars[end] == "\n")
        }
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func marker(_ text: String) -> Fence? {
            let clean = trimmed(text)
            guard let char = clean.first, char == "`" || char == "~" else { return nil }
            let count = clean.prefix(while: { $0 == char }).count
            guard count >= 3 else { return nil }
            return Fence(marker: char, length: count, opening: clean)
        }
        func columnCount(_ text: String) -> Int {
            let clean = trimmed(text)
            let pipes = clean.filter { $0 == "|" }.count
            return max(1, pipes + 1 - (clean.first == "|" ? 1 : 0) - (clean.last == "|" ? 1 : 0))
        }
        func divider(_ text: String) -> Bool {
            let clean = trimmed(text)
            return clean.contains("-") && clean.unicodeScalars.allSatisfy {
                $0 == "|" || $0 == "-" || $0 == ":" || $0 == " " || $0 == "\t"
            }
        }
        func result(_ markdown: String?) -> Self {
            let current = String(scalars[start.index..<index])
            return Self(source: current, markdown: markdown, continuedTable: start.table != nil, next: index == scalars.endIndex ? nil
                : Position(index: index, fence: fence, table: table, insideLongLine: continuation))
        }
        while index < scalars.endIndex && lines < 90 {
            let (text, end, count, complete) = line(index)
            if continuation || !complete {
                if lines > 0 { break }
                index = end
                continuation = !complete
                if fence != nil && marker(text) != nil { fence = nil }
                return result(nil)
            }
            // A table header plus separator must travel together. Repeated headers
            // are synthetic Markdown only; the source view exposes original text.
            if fence == nil, table == nil, text.contains("|"), end < scalars.endIndex {
                let (separator, after, separatorLength, separatorComplete) = line(end)
                if separatorComplete && divider(separator) {
                    let columns = columnCount(text)
                    if lines > 0 && (columns > 64 || length + count + separatorLength > 6000
                                     || cells + columns > 128) { break }
                    index = after
                    if columns > 64 || count + separatorLength > 6000 { return result(nil) }
                    table = Table(header: trimmed(text), separator: trimmed(separator), columns: columns)
                    rendered += text + separator
                    cells += columns
                    length += count + separatorLength
                    lines += 2
                    continue
                }
            }
            if let active = table {
                if fence == nil && text.contains("|") && !trimmed(text).isEmpty {
                    let columns = max(active.columns, columnCount(text))
                    if length + count > 6000 || cells + columns > 128 {
                        if lines > 0 { break }
                        if columns > 64 { index = end; return result(nil) }
                    }
                    cells += columns
                } else {
                    table = nil
                    if lines > 0 { break }
                    rendered = ""
                    cells = 0
                }
            }
            if lines > 0 && length + count > 6000 { break }
            if let new = marker(text) {
                if let active = fence {
                    if new.marker == active.marker && new.length >= active.length
                        && new.opening.dropFirst(new.length).trimmingCharacters(in: .whitespaces).isEmpty {
                        fence = nil
                    }
                } else { fence = new }
            }
            rendered += text
            index = end
            lines += 1
            length += count
        }
        if let fence {
            rendered += "\n" + String(repeating: String(fence.marker), count: fence.length) + "\n"
        }
        return result(rendered)
    }
}

private struct WikiEditor: View {
    @Environment(\.workspacePanePalette) private var palette
    let api: TaskManagerAPI
    let initial: WikiPage?
    let onSave: (WikiPage) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var content: String
    @State private var confirm = false
    @State private var saving = false
    @State private var failure: String?
    @State private var uncertain = false

    init(api: TaskManagerAPI, initial: WikiPage?, onSave: @escaping (WikiPage) async -> Void) {
        self.api = api
        self.initial = initial
        self.onSave = onSave
        _title = State(initialValue: initial?.title ?? "")
        _content = State(initialValue: initial?.content ?? "")
    }

    var body: some View {
        Form {
            Section("Title") { TextField("Page title", text: $title).accessibilityIdentifier("wiki-edit-title") }
            Section("Markdown") {
                TextEditor(text: $content).frame(minHeight: 240).accessibilityIdentifier("wiki-edit-content")
            }
            if let failure { Section { Text(failure).foregroundStyle(.red) } }
        }
        .scrollContentBackground(.hidden)
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle(initial == nil ? "New Wiki page" : "Edit Wiki page")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Save", systemImage: "checkmark") {
                    if initial == nil { Task { await save() } } else { confirm = true }
                }
                .disabled(saving || uncertain || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || (initial?.title == title && initial?.content == content))
            }
        }
        .alert("Update shared Wiki page?", isPresented: $confirm) {
            Button("Save changes") { Task { await save() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The changes will be visible to other people using this Wiki.") }
    }

    @MainActor private func save() async {
        guard !saving, !uncertain else { return }
        saving = true
        failure = nil
        defer { saving = false }
        do {
            let saved = try await api.saveWikiPage(title: title, content: content, initial: initial)
            await onSave(saved)
            dismiss()
        } catch {
            if case WikiIssue.changed = error { uncertain = true }
            if TaskManagerAPI.sendResultIsUncertain(error) {
                uncertain = true
                failure = "Save not confirmed. Copy your draft and reopen the page before trying again."
            } else { failure = error.localizedDescription }
        }
    }
}

private struct WikiSettingsScreen: View {
    @Environment(\.workspacePanePalette) private var palette
    let api: TaskManagerAPI
    @State private var baseline: WikiConfiguration?
    @State private var draft: [String: String] = [:]
    @State private var failure: String?
    @State private var saving = false
    @State private var confirm = false

    private let groups: [(String, [(String, String)])] = [
        ("Search", [("search_strategy", "Matching"), ("search_alias_enabled", "Expand aliases"),
                    ("search_related_enabled", "Include related pages")]),
        ("Curator", [("claude_model", "Model"), ("claude_budget", "Budget (USD)"), ("claude_timeout", "Timeout (seconds)")]),
        ("Consolidation", [("dream_enabled", "Automatic consolidation"), ("dream_interval_hours", "Interval (hours)"),
                           ("dream_max_actions", "Maximum actions")]),
        ("Wiki answers", [("query_budget", "Budget (USD)"), ("query_timeout", "Timeout (seconds)"),
                          ("query_topn", "Pages to retrieve")])
    ]
    private var changes: [String: String] {
        draft.filter { baseline?.config[$0.key] != $0.value }
    }

    var body: some View {
        Form {
            if let baseline {
                ForEach(groups, id: \.0) { group in
                    Section(group.0) {
                        ForEach(group.1, id: \.0) { key, label in
                            if baseline.config[key] != nil {
                                setting(key: key, label: label)
                            }
                        }
                    }
                }
            }
            if let failure {
                Section {
                    Text(failure).foregroundStyle(.red)
                    if baseline == nil { Button("Retry") { Task { await load() } } }
                }
            }
        }
        .overlay {
            if baseline == nil && failure == nil {
                WikiCenteredLoading("Loading settings…", id: "wiki-settings-initial-loading")
            }
        }
        .widePageRail(.settings, paneOwnsBackground: true)
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle("Wiki settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Save", systemImage: "checkmark") { confirm = true }.disabled(saving || changes.isEmpty)
            }
        }
        .alert("Update Wiki settings?", isPresented: $confirm) {
            Button("Save settings") { Task { await save() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("These settings affect the shared Wiki server.") }
        .task { if baseline == nil { await load() } }
    }

    @ViewBuilder private func setting(key: String, label: String) -> some View {
        if key.hasSuffix("_enabled") {
            Toggle(label, isOn: Binding(get: { draft[key] == "1" }, set: { draft[key] = $0 ? "1" : "0" }))
        } else if key == "search_strategy" {
            Picker(label, selection: Binding(get: { draft[key] ?? "" }, set: { draft[key] = $0 })) {
                Text("Multiple terms").tag("multi")
                Text("Exact phrase").tag("phrase")
            }
        } else {
            LabeledContent(label) {
                TextField(label, text: Binding(get: { draft[key] ?? "" }, set: { draft[key] = $0 }))
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
        }
    }

    @MainActor private func load() async {
        do {
            let config = try await api.wikiConfiguration()
            baseline = config
            draft = config.config.filter { WikiConfiguration.editableKeys.contains($0.key) }
            failure = nil
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }

    @MainActor private func save() async {
        guard let baseline, !saving, !changes.isEmpty else { return }
        saving = true
        defer { saving = false }
        do {
            let saved = try await api.saveWikiConfiguration(changes, initial: baseline)
            self.baseline = saved
            draft = saved.config.filter { WikiConfiguration.editableKeys.contains($0.key) }
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}

private struct WikiCenteredLoading: View {
    let title: LocalizedStringKey
    let id: String

    init(_ title: LocalizedStringKey, id: String) {
        self.title = title
        self.id = id
    }

    var body: some View {
        VStack(spacing: 8) {
            ProgressView().accessibilityHidden(true)
            Text(title).font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier(id)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .allowsHitTesting(false)
    }
}
