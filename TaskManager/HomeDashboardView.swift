import SwiftUI
import Observation

// The shell owns tab/module navigation so Home never presents duplicate copies
// of the same workspace module or opens a web view for a native destination.
enum HomeModuleShortcut: String, Equatable {
    case todos, files, mails, notifications, systemStatus, notebook
}

enum HomeDestination: Equatable {
    case chats, wiki, tasks, more
    case module(HomeModuleShortcut)
    case entity(WorkspaceNotificationDestination)
    case notification(WorkspaceNotification)
}

// Opaque message IDs are scoped to an account, not necessarily globally
// unique. EWS additionally requires its list response's changekey.
struct HomeMailTarget: Hashable, Identifiable {
    let accountID: String
    let messageID: String
    let changekey: String?
    var id: Self { self }
}

// Exact IDs from Home summaries, not filenames, titles, or list positions.
private enum HomeInspectorTarget: Hashable, Identifiable {
    case file(String)
    case todo(String)
    var id: Self { self }
}

struct HomeNotebookTarget: Hashable, Identifiable {
    let noteID: String
    let folderID: String?
    var id: Self { self }
}

// A small, finite dashboard doesn't need a lazy row grid. Keep each card in
// a fixed column by source index so a refresh changing heights never shuffles
// cards, then advance just that column's next origin. SwiftUI still performs
// measurement, layout, hit testing and accessibility in source order.
private struct HomeMasonryColumn: LayoutValueKey {
    static let defaultValue: Int? = nil
}

private struct HomeMasonryLayout: Layout {
    let columns: Int
    let spacing: CGFloat

    typealias Grid = (width: CGFloat, sizes: [CGSize], y: [CGFloat], height: CGFloat)
    struct Cache {
        var width: CGFloat?
        var columns: Int?
        var spacing: CGFloat?
        var grid: Grid?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    private func geometry(_ subviews: Subviews, width: CGFloat) -> Grid {
        let count = max(1, columns)
        let cellWidth = max(1, (width - CGFloat(count - 1) * spacing) / CGFloat(count))
        var heights = Array(repeating: CGFloat.zero, count: count)
        var sizes: [CGSize] = []
        var positions: [CGFloat] = []
        for (index, card) in subviews.enumerated() {
            let column = (card[HomeMasonryColumn.self] ?? index) % count
            let size = card.sizeThatFits(ProposedViewSize(width: cellWidth, height: nil))
            sizes.append(size)
            positions.append(heights[column])
            heights[column] += size.height + spacing
        }
        return (cellWidth, sizes, positions, max(0, (heights.max() ?? 0) - spacing))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let count = max(1, columns)
        let width: CGFloat
        if let proposed = proposal.width, proposed.isFinite {
            width = max(1, proposed)
        } else {
            width = max(1, (subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0) * CGFloat(count)
                + CGFloat(count - 1) * spacing)
        }
        let grid = geometry(subviews, width: width)
        // Size is measured for every fresh SwiftUI proposal. Reuse only
        // this measurement for the matching immediate placement, not a
        // future layout pass whose dynamic content may have changed.
        cache = Cache(width: width, columns: columns, spacing: spacing, grid: grid)
        return CGSize(width: width, height: grid.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let grid: Grid
        if let measured = cache.grid, cache.width == bounds.width,
           cache.columns == columns, cache.spacing == spacing, measured.sizes.count == subviews.count {
            grid = measured
        } else {
            grid = geometry(subviews, width: bounds.width)
        }
        cache = Cache()
        let count = max(1, columns)
        for (index, card) in subviews.enumerated() {
            let column = (card[HomeMasonryColumn.self] ?? index) % count
            card.place(at: CGPoint(x: bounds.minX + CGFloat(column) * (grid.width + spacing),
                                     y: bounds.minY + grid.y[index]),
                       anchor: .topLeading, proposal: ProposedViewSize(width: grid.width, height: grid.sizes[index].height))
        }
    }
}

@Observable private final class HomeRefreshStatus {
    var lastSuccess: Date?
}

struct HomeDashboardView: View {
    let api: TaskManagerAPI
    let isVisible: Bool
    @Binding var usesReadingSurface: Bool
    @Binding var requestedSearch: Bool
    let open: (HomeDestination) -> Void
    let openSettings: () -> Void

    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var slices: [Section: Snapshot] = [:]
    @State private var failed: Set<Section> = []
    @State private var running = false
    @State private var lastSecondary: Date?
    @State private var cacheMode = ""
    @State private var refreshStatus = HomeRefreshStatus()
    @State private var partiallyOpen = false
    @State private var horizontalDivision: CGRect?
    @State private var openedMail: HomeMailTarget?
    @State private var openedNote: HomeNotebookTarget?
    @State private var openedInspector: HomeInspectorTarget?
    @State private var detailShowsMailSettings = false
    @AppStorage("tm-home-card-order-v1") private var savedLayout = ""
    @State private var layoutEdit: LayoutEdit?
    @State private var searchingWorkspace = false
    @State private var dashboardScrolling = false
    private struct LayoutEdit: Identifiable {
        let id = UUID()
        let cards: [Section]
    }

    private enum Section: String, CaseIterable {
        // This is the intentional default priority, not a server ordering.
        case attention, chats, tasks, wiki, sentinel, notifications, todos, files, mail, notebook, system

        var title: String {
            switch self {
            case .attention: "Needs attention"
            case .chats: "Chats"
            case .tasks: "Tasks"
            case .wiki: "Wiki"
            case .sentinel: "Sentinel Probe"
            case .notifications: "Notifications"
            case .todos: "Todos"
            case .files: "Files"
            case .mail: "Mail"
            case .notebook: "Notebook"
            case .system: "System status"
            }
        }
        var icon: String {
            switch self {
            case .attention: "exclamationmark.circle.fill"
            case .chats: "bubble.left.and.bubble.right.fill"
            case .tasks: "checklist"
            case .wiki: "book.fill"
            case .sentinel: "waveform.path.ecg"
            case .notifications: "bell.fill"
            case .todos: "checkmark.circle.fill"
            case .files: "folder.fill"
            case .mail: "envelope.fill"
            case .notebook: "note.text"
            case .system: "gauge.with.dots.needle.67percent"
            }
        }
        var tint: Color {
            switch self {
            case .attention: .orange
            case .chats: .blue
            case .tasks: .teal
            case .wiki: .indigo
            case .sentinel: .green
            case .notifications: .orange
            case .todos: .green
            case .files: .blue
            case .mail: .purple
            case .notebook: .orange
            case .system: .secondary
            }
        }
        func destination(base: URL) -> HomeDestination {
            switch self {
            case .attention: .chats // Priority card routes each row individually.
            case .chats: .chats
            case .tasks: .tasks
            case .wiki: .wiki
            case .sentinel: HomeDashboardView.sentinelDestination(base: base)
            case .notifications: .module(.notifications)
            case .todos: .module(.todos)
            case .files: .module(.files)
            case .mail: .module(.mails)
            case .notebook: .module(.notebook)
            case .system: .module(.systemStatus)
            }
        }
    }

    private nonisolated static func sentinelDestination(base: URL, probeID: String? = nil) -> HomeDestination {
        let root = base.appendingPathComponent("plugins", isDirectory: true)
            .appendingPathComponent("sentinel-probe", isDirectory: true)
        guard let probeID, var parts = URLComponents(url: root, resolvingAgainstBaseURL: false) else {
            return .entity(.web(root))
        }
        var query = URLComponents()
        query.queryItems = [URLQueryItem(name: "probe", value: probeID)]
        parts.percentEncodedFragment = query.percentEncodedQuery
        return .entity(.web(parts.url ?? root))
    }

    // Preserve the user's ordering of still-known cards; discard obsolete /
    // duplicate IDs and append new cards in the current default order.
    private var orderedCards: [Section] {
        var seen: Set<Section> = []
        let restored = savedLayout.split(separator: ",").compactMap { Section(rawValue: String($0)) }
        return (restored + Section.allCases).filter { seen.insert($0).inserted }
    }

    private struct Entry: Identifiable, Equatable {
        let id: String
        let title: String
        let detail: String
        var date: Date? = nil
        var tint: Color = .secondary
        var icon: String = "circle.fill"
        var progress: Double? = nil
        let destination: HomeDestination
        var mailTarget: HomeMailTarget? = nil
        var notebookTarget: HomeNotebookTarget? = nil
        var inspectorTarget: HomeInspectorTarget? = nil
        var chat: ChatCardInfo? = nil
    }

    // Each independently completed HTTP read may advance the timestamp.
    // Observe it in its own tiny view, rather than rebuilding the entire
    // masonry dashboard for a time-only change.
    private struct LastChecked: View {
        let status: HomeRefreshStatus
        let hasFailures: Bool
        var body: some View {
            if let lastSuccess = status.lastSuccess {
                HStack(spacing: 4) {
                    Text("Last checked")
                    Text(lastSuccess, style: .time)
                    if hasFailures { Text("· Some updates unavailable") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("home-last-updated")
            }
        }
    }

    private struct Snapshot: Equatable {
        var detail: String
        var rows: [Entry]
        var attention: [Entry] = []
        var primaryCount: Int? = nil
        var secondaryCount: Int? = nil
        var gauges: [GaugeValue] = []
    }

    private struct GaugeValue: Identifiable, Equatable {
        let title: String
        let value: Double?
        var id: String { title }
        var measured: Double? { value.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil } }
        var percentage: String {
            measured.map { $0.formatted(.number.precision(.fractionLength(0))) + "%" } ?? "Not reported"
        }
        var level: String? {
            guard let measured else { return nil }
            if measured >= 90 { return "Critical" }
            if measured >= 80 { return "High" }
            return nil
        }
        var tint: Color {
            if level == "Critical" { return .red }
            if level == "High" { return .orange }
            return .teal
        }
        var accessibilitySummary: String {
            level.map { percentage + ", " + $0 + " usage" } ?? percentage
        }
    }

    // Except for one visible unlocked Chats preview on a normal connection,
    // Home reads aggregate metadata only, never attachments or protected values.
    private struct MailboxIndex: Decodable {
        struct Account: Decodable { let id: String }
        let accounts: [Account]
    }

    private struct MailIndex: Decodable {
        struct Message: Decodable {
            let id: String
            let subject: String?
            let changekey: String?
            let datetimeReceived: Double?
        }
        let messages: [Message]
    }

    var body: some View {
        if #available(iOS 27.1, *) {
            dashboard.onHingeChange { _, context in
                partiallyOpen = context.hinge?.status == .partiallyOpen
            }
        } else {
            dashboard
        }
    }

    private var dashboard: some View {
        NavigationStack {
            GeometryReader { viewport in
                let width = viewport.size.width
                let height = viewport.size.height
                let columns = typeSize.isAccessibilitySize || width < 650 ? 1 : (width >= 1130 ? 3 : 2)
                let inset: CGFloat = width < 650 ? 16 : 24
                if let division = horizontalDivision, division.minY > 48, division.maxY < height - 48 {
                    // Portrait half-fold has an actual reserved horizontal
                    // division. Keep both panes independently scrollable.
                    VStack(spacing: 0) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                overview(width: width)
                            }
                            .padding(inset)
                        }
                        .refreshable { await refresh(force: true) }
                        .frame(height: max(0, division.minY - 8))
                        .accessibilityIdentifier("home-tabletop-summary")
                        Color.clear.frame(height: division.height + 16)
                            .accessibilityHidden(true)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                cardGrid(orderedCards, columns: columns)
                            }
                            .padding(inset)
                        }
                        .frame(maxHeight: .infinity)
                        .accessibilityIdentifier("home-tabletop-modules")
                        .onScrollPhaseChange { _, phase in updateDashboardScrollPhase(phase) }
                    }
                    .workspacePaneCanvas(palette.grouped)
                } else if bookFixtureOrHinge && width >= 590 && width > height {
                    // Align a deliberate gap to the book hinge in window
                    // coordinates, compensating for the asymmetric system rail.
                    let hinge = ((width + viewport.safeAreaInsets.trailing - viewport.safeAreaInsets.leading) / 2)
                    let leading = min(width - 220, max(220, hinge - 8))
                    HStack(spacing: 16) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                overview(width: leading)
                                cardGrid(Array(orderedCards.prefix(5)), columns: 1)
                            }
                            .padding(12)
                        }
                        .refreshable { await refresh(force: true) }
                        .frame(width: leading)
                        .accessibilityIdentifier("home-book-primary")
                        .onScrollPhaseChange { _, phase in updateDashboardScrollPhase(phase) }
                        ScrollView {
                            cardGrid(Array(orderedCards.dropFirst(5)), columns: 1)
                                .padding(12)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("home-book-secondary")
                        .onScrollPhaseChange { _, phase in updateDashboardScrollPhase(phase) }
                    }
                    .workspacePaneCanvas(palette.grouped)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            overview(width: width)
                            cardGrid(orderedCards, columns: columns)
                        }
                        .padding(.horizontal, inset)
                        .padding(.top, 12)
                        .padding(.bottom, 22)
                        .frame(maxWidth: 1220)
                        .frame(maxWidth: .infinity)
                    }
                    .refreshable { await refresh(force: true) }
                    .accessibilityIdentifier("home-dashboard")
                        .onScrollPhaseChange { _, phase in updateDashboardScrollPhase(phase) }
                    .workspacePaneCanvas(palette.grouped)
                }
            }
            .background {
                if #available(iOS 27.1, *) {
                    DuoHorizontalDivisionProbe(observesHinge: partiallyOpen) { horizontalDivision = $0 }
                }
            }
            .navigationDestination(isPresented: $searchingWorkspace) {
                HomeSearchView(api: api, isVisible: isVisible, usesReadingSurface: $usesReadingSurface,
                               open: openSearchResult, openSettings: openSettings)
            }
            .navigationDestination(item: $openedMail) { target in
                NativeMailView(api: api, showsMailSettings: $detailShowsMailSettings, homeMessage: target)
                    .background(palette.detail.ignoresSafeArea(.container))
            }
            .navigationDestination(item: $openedInspector) { target in
                switch target {
                case .file(let id):
                    NativeGlobalFilesView(api: api, homeFileID: id)
                case .todo(let id):
                    WorkspaceView(api: api, kind: .todos, embedded: true, homeTodoID: id,
                                  openLinkedSession: { open(.entity(.session($0, event: nil))) }, openSettings: openSettings)
                }
            }
            .navigationTitle("Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Refresh Home", systemImage: "arrow.clockwise") {
                        Task { await refresh(force: true) }
                    }
                    .disabled(running)
                    .accessibilityIdentifier("home-refresh")
                    Button("Edit Layout", systemImage: "square.grid.2x2") {
                        layoutEdit = LayoutEdit(cards: orderedCards)
                    }
                    .accessibilityIdentifier("home-edit-layout")
                    Button("Connection Settings", systemImage: "gearshape", action: openSettings)
                        .accessibilityIdentifier("home-settings")
                }
            }
        }
        .sheet(item: $layoutEdit) { edit in
            HomeLayoutEditor(cards: edit.cards, onDone: { cards in
                savedLayout = cards.map(\.rawValue).joined(separator: ",")
                layoutEdit = nil
            }, onCancel: { layoutEdit = nil })
        }
        .fullScreenCover(item: $openedNote) { target in
            NotebookWorkspace(api: api, homeTarget: target) { openedNote = nil }
        }
        .onChange(of: isVisible) { _, visible in
            if !visible { dashboardScrolling = false }
        }
        .onChange(of: isVisible && requestedSearch && openedMail == nil && openedNote == nil && openedInspector == nil && layoutEdit == nil, initial: true) { _, ready in
            if ready { requestedSearch = false; searchingWorkspace = true }
        }
        .onChange(of: openedMail != nil && !detailShowsMailSettings, initial: true) { _, reading in
            usesReadingSurface = reading
        }
        .onChange(of: openedMail) { _, route in
            if route == nil { detailShowsMailSettings = false }
        }
        .task(id: api.usesExplicitBridge && isVisible && scenePhase == .active) {
            guard api.usesExplicitBridge, isVisible, scenePhase == .active else { return }
            while !Task.isCancelled {
                let mode = await api.presentationRouteMode()
                if cacheMode != mode { cacheMode = mode }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .task(id: isVisible && scenePhase == .active && openedMail == nil && openedNote == nil && openedInspector == nil && !searchingWorkspace) {
            guard isVisible && scenePhase == .active && openedMail == nil && openedNote == nil && openedInspector == nil && !searchingWorkspace else { return }
            // Lifecycle-bound, read-only polling. Other tabs and background
            // scenes do not keep the dashboard querying the server.
            while !Task.isCancelled {
                await refresh(force: lastSecondary == nil)
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private func updateDashboardScrollPhase(_ phase: ScrollPhase) {
        let moving = phase != .idle
        if dashboardScrolling != moving { dashboardScrolling = moving }
    }

    private var bookFixtureOrHinge: Bool {
        #if DEBUG && targetEnvironment(simulator)
        let fixture = ProcessInfo.processInfo.environment["TM_UI_FIXTURE"] != nil
            && ProcessInfo.processInfo.environment["TM_UI_DUO_BOOK"] == "1"
        #else
        let fixture = false
        #endif
        return partiallyOpen || fixture
    }

    private var attentionEntries: [Entry] {
        [Section.chats, .tasks, .todos].flatMap { slices[$0]?.attention ?? [] }
            .sorted {
                let lhs = $0.date ?? .distantPast
                let rhs = $1.date ?? .distantPast
                return lhs == rhs ? $0.id < $1.id : lhs > rhs
            }
    }

    private var prioritizedAttention: [Entry] { Array(attentionEntries.prefix(4)) }

    private func cardGrid(_ sections: [Section], columns: Int) -> some View {
        let alerts = prioritizedAttention
        let displayed = Array(sections.enumerated()).filter { $0.element != .attention || !alerts.isEmpty }
        return HomeMasonryLayout(columns: columns, spacing: 14) {
            ForEach(displayed, id: \.element) { index, section in
                // Attention is conditional. Allocate it the next module's
                // column without shifting any module when it appears/disappears.
                let column = sections.prefix(index).filter { $0 != .attention }.count
                if section == .attention {
                    attentionCard(alerts)
                        .layoutValue(key: HomeMasonryColumn.self, value: column)
                } else {
                    moduleCard(section)
                        .layoutValue(key: HomeMasonryColumn.self, value: column)
                }
            }
        }
    }

    /// The edit transaction belongs to the presented view. A value-carrying
    /// sheet avoids the empty first frame from separately mutating two parent
    /// @State values before presenting the sheet.
    private struct HomeLayoutEditor: View {
        @State private var layoutDraft: [Section]
        let onDone: ([Section]) -> Void
        let onCancel: () -> Void

        init(cards: [Section], onDone: @escaping ([Section]) -> Void, onCancel: @escaping () -> Void) {
            _layoutDraft = State(initialValue: cards)
            self.onDone = onDone; self.onCancel = onCancel
        }

        var body: some View {
        NavigationStack {
            List {
                SwiftUI.Section {
                    ForEach(layoutDraft, id: \.self) { card in
                        Label {
                            Text(card.title)
                        } icon: {
                            Image(systemName: card.icon)
                                .foregroundStyle(card.tint)
                                .frame(width: 28)
                        }
                        .accessibilityIdentifier("home-layout-" + card.rawValue)
                        .accessibilityAction(named: Text("Move earlier")) {
                            guard let i = layoutDraft.firstIndex(of: card), i > 0 else { return }
                            layoutDraft.move(fromOffsets: IndexSet(integer: i), toOffset: i - 1)
                        }
                        .accessibilityAction(named: Text("Move later")) {
                            guard let i = layoutDraft.firstIndex(of: card), i + 1 < layoutDraft.count else { return }
                            layoutDraft.move(fromOffsets: IndexSet(integer: i), toOffset: i + 2)
                        }
                    }
                    .onMove { source, destination in
                        layoutDraft.move(fromOffsets: source, toOffset: destination)
                    }
                } header: {
                    Text("Card order")
                } footer: {
                    Text("Drag the handles to change the order on Home. Needs attention only appears when there are items to review. Your order is saved on this device.")
                }
                SwiftUI.Section {
                    Button("Reset to Default", systemImage: "arrow.counterclockwise") {
                        layoutDraft = Section.allCases
                    }
                    .accessibilityIdentifier("home-layout-reset")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Edit Home Layout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .accessibilityIdentifier("home-layout-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onDone(layoutDraft)
                    }
                    .accessibilityIdentifier("home-layout-done")
                }
            }
        }
    }

    }

    private func overview(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Workspace").font(.title.bold())
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 6) {
                        Image(systemName: cacheMode == "cached" ? "clock.arrow.circlepath" :
                                (api.usesExplicitBridge || cacheMode == "bridged") ? "icloud" : "server.rack")
                            .foregroundStyle(.secondary)
                        Text(api.baseURL.host ?? "Task Manager")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if api.usesExplicitBridge || cacheMode == "bridged" || cacheMode == "cached" {
                            Text(api.usesExplicitBridge
                                 ? (cacheMode == "bridged" ? "Bridge · Connected" : cacheMode == "cached" ? "Bridge · Cached" : "Bridge · Offline")
                                 : (cacheMode == "cached" ? "Cached" : "Bridged"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.subheadline)
                    .accessibilityIdentifier("home-server")
                }
                Spacer(minLength: 0)
                if running { ProgressView().controlSize(.small).accessibilityLabel("Refreshing") }
            }
            Button {
                searchingWorkspace = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.body.weight(.medium))
                    Text("Search workspace").font(.body)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .foregroundStyle(.secondary)
                .padding(12)
                .background(palette.card, in: RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home-global-search-entry")
            let columns = typeSize.isAccessibilitySize || width < 295 ? 1 : (width >= 650 ? 4 : 2)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 10), count: columns), spacing: 10) {
                summaryTile("Awaiting", count: slices[.chats]?.primaryCount,
                            icon: "questionmark.bubble", tint: .orange, destination: .chats)
                summaryTile("Active chats", count: slices[.chats]?.secondaryCount,
                            icon: "bubble.left.and.bubble.right", tint: .blue, destination: .chats)
                summaryTile("Active tasks", count: slices[.tasks]?.primaryCount,
                            icon: "checklist", tint: .teal, destination: .tasks)
                summaryTile("Events · 12h", count: slices[.notifications]?.primaryCount,
                            icon: "bell", tint: .purple, destination: .module(.notifications))
            }
            LastChecked(status: refreshStatus, hasFailures: !failed.isEmpty)
        }
    }

    private func summaryTile(_ label: String, count: Int?, icon: String, tint: Color,
                             destination: HomeDestination) -> some View {
        Button { open(destination) } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon).font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(count.map { $0.formatted() } ?? "—")
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(.primary)
                    Text(label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(count.map { $0.formatted() } ?? "Not available")
        .accessibilityIdentifier("home-overview-" + label.lowercased().replacingOccurrences(of: " ", with: "-"))
    }

    private func attentionCard(_ entries: [Entry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.orange)
                    .frame(width: 32, height: 32)
                    .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text("Needs attention")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 3)
            }
            Text(entries.count == 1 ? "1 recent item" : "\(entries.count) recent items")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(entries) { entry in
                Divider()
                activityRow(entry)
            }
            if attentionEntries.count > entries.count {
                Text("More in Chats, Tasks and Todos")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home-attention")
    }

    private func moduleCard(_ section: Section) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { open(section.destination(base: api.baseURL)) } label: {
                HStack(spacing: 10) {
                    Image(systemName: section.icon)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(section.tint)
                        .frame(width: 32, height: 32)
                        .background(section.tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)
                    Text(section.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 3)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home-module-" + section.rawValue)
            if let data = slices[section] {
                Text(data.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("home-summary-" + section.rawValue)
                if failed.contains(section) {
                    Label("Update unavailable · last loaded snapshot", systemImage: "clock.arrow.circlepath")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !data.gauges.isEmpty {
                    systemGauges(data.gauges)
                }
                if section == .chats, !data.rows.isEmpty {
                    ChatCarousel(entries: data.rows, api: api,
                                 presented: isVisible && scenePhase == .active && !dashboardScrolling
                                     && openedMail == nil && openedNote == nil && openedInspector == nil
                                     && layoutEdit == nil && !searchingWorkspace,
                                 allowPreview: !failed.contains(.chats), open: open)
                } else {
                    let attentionIDs = Set(prioritizedAttention.map(\.id))
                    let recentRows = data.rows.filter { !attentionIDs.contains($0.id) }.prefix(3)
                    if recentRows.isEmpty && data.gauges.isEmpty {
                        Text(data.rows.isEmpty
                             ? (section == .notifications ? "No events in the last 12 hours" :
                                section == .sentinel ? "No probes configured" : "No recent items")
                             : "Recent items in Needs attention")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(Array(recentRows)) { row in
                            Divider()
                            activityRow(row)
                        }
                    }
                }
            } else if failed.contains(section) {
                Label("Unavailable", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 10)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading…").font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.vertical, 10)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private struct ChatCardInfo: Equatable {
        let sessionID: String
        let caption: String
    }

    // Own the rotation state here, not in the parent dashboard. Switching
    // sessions does not poll the roster or change the masonry column heights.
    private struct ChatCarousel: View {
        let entries: [Entry]
        let api: TaskManagerAPI
        let presented: Bool
        let allowPreview: Bool
        let open: (HomeDestination) -> Void
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
        @State private var selectedID: String?
        @State private var inViewport = false
        @State private var hovered = false
        @State private var pressed = false
        @State private var paused = false
        @State private var previews: [String: CachedPreview] = [:]

        private struct PreviewKey: Equatable {
            let sessionID: String
            let date: Date?
        }
        private struct CachedPreview {
            let key: PreviewKey
            let text: String?
        }
        private var currentIndex: Int {
            entries.firstIndex { $0.id == selectedID } ?? 0
        }
        private var current: Entry? { entries.indices.contains(currentIndex) ? entries[currentIndex] : nil }
        private var canRotate: Bool {
            presented && inViewport && !hovered && !pressed && !paused && !reduceMotion && !voiceOver && entries.count > 1
        }
        private var rotationID: String? { canRotate ? current?.id : nil }
        private var previewKey: PreviewKey? {
            guard presented, inViewport, allowPreview, !api.usesExplicitBridge,
                  let row = current, let chat = row.chat else { return nil }
            return PreviewKey(sessionID: chat.sessionID, date: row.date)
        }

        var body: some View {
            VStack(spacing: 8) {
                if let row = current {
                    Button { open(row.destination) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 5) {
                                Image(systemName: row.icon)
                                Text(row.detail).lineLimit(1)
                                Spacer(minLength: 2)
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(row.tint)
                            // Reserve the combined reading area, not blank lines
                            // between the title and summary on short sessions.
                            ZStack(alignment: .topLeading) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Session title")
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(2, reservesSpace: true)
                                    Text("Session preview")
                                        .font(.footnote)
                                        .lineLimit(3, reservesSpace: true)
                                }
                                .hidden().accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(row.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    let text = row.chat.flatMap { chat -> String? in
                                        guard allowPreview, !api.usesExplicitBridge else { return nil }
                                        // The same session's last confirmed preview stays
                                        // readable while its next roster revision loads.
                                        return previews[chat.sessionID]?.text
                                    }
                                    Text(text ?? row.chat?.caption ?? row.detail)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(3)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            HStack {
                                if let date = row.date { Text(date, style: .relative) }
                                else { Text("No recent update") }
                                Spacer(minLength: 4)
                                Text("Open session").fontWeight(.medium).foregroundStyle(.blue)
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(Rectangle())
                        .contentTransition(reduceMotion ? .identity : .opacity)
                    }
                    .buttonStyle(PressTrackingStyle(pressed: $pressed))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("home-row-" + row.id)
                    if entries.count > 1 {
                        HStack(spacing: 2) {
                            Button { move(by: -1, manual: true) } label: {
                                Image(systemName: "chevron.up").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Previous session")
                            .accessibilityIdentifier("home-chat-previous")
                            Text("\(currentIndex + 1) / \(entries.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .accessibilityLabel("Session \(currentIndex + 1) of \(entries.count)")
                                .accessibilityIdentifier("home-chat-position")
                            Button { move(by: 1, manual: true) } label: {
                                Image(systemName: "chevron.down").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Next session")
                            .accessibilityIdentifier("home-chat-next")
                            Spacer(minLength: 0)
                            if !reduceMotion && !voiceOver {
                                Button { paused.toggle() } label: {
                                    Image(systemName: paused ? "play.fill" : "pause.fill").frame(width: 44, height: 44)
                                }
                                .accessibilityLabel(paused ? "Resume session rotation" : "Pause session rotation")
                                .accessibilityIdentifier("home-chat-playback")
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.caption.weight(.semibold))
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home-chat-carousel")
            .onScrollVisibilityChange(threshold: 0.6) { inViewport = $0 }
            .onHover { hovered = $0 }
            .onDisappear { inViewport = false; hovered = false; pressed = false }
            .onChange(of: entries.map(\.id), initial: true) { _, ids in
                if selectedID.map({ !ids.contains($0) }) ?? true { selectedID = ids.first }
                let available = Set(entries.compactMap { $0.chat?.sessionID })
                previews = previews.filter { available.contains($0.key) }
            }
            .task(id: rotationID) {
                guard let sid = rotationID else { return }
                do { try await Task.sleep(for: .seconds(7)) } catch { return }
                guard !Task.isCancelled, canRotate, current?.id == sid else { return }
                move(by: 1, manual: false)
            }
            .task(id: previewKey) {
                guard let key = previewKey, previews[key.sessionID]?.key != key else { return }
                // Never create a Bridge job or a live stream for rotating cards.
                if api.hasResourceRouter, await api.presentationRouteMode() != "connected" { return }
                do {
                    try await Task.sleep(for: .milliseconds(180))
                    let text = try await api.conversationPreview(key.sessionID)
                    try Task.checkCancellation()
                    guard previewKey == key else { return }
                    previews[key.sessionID] = CachedPreview(key: key, text: text)
                } catch {
                    // A transport/HTTP failure is not a confirmed empty preview.
                    // Keep any last confirmed preview and leave this revision
                    // uncached so the next visible activation can try once.
                    // The task ID is unchanged while this card stays visible,
                    // therefore there is no immediate retry or background poll.
                    return
                }
            }
        }

        private func move(by delta: Int, manual: Bool) {
            guard entries.count > 1 else { return }
            // Manual paging pauses rotation until play is explicitly tapped.
            if manual { paused = true }
            let next = entries[(currentIndex + delta + entries.count) % entries.count].id
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { selectedID = next }
        }

        private struct PressTrackingStyle: ButtonStyle {
            @Binding var pressed: Bool
            func makeBody(configuration: Configuration) -> some View {
                configuration.label
                    .opacity(configuration.isPressed ? 0.83 : 1)
                    .onChange(of: configuration.isPressed) { _, value in pressed = value }
            }
        }
    }

    private func openSearchResult(_ target: HomeSearchTarget) {
        switch target {
        case .entity(let entity):
            searchingWorkspace = false
            open(.entity(entity))
        case .todo(let id): openedInspector = .todo(id)
        case .file(let id): openedInspector = .file(id)
        case .mail(let value): openedMail = value
        case .notebook(let target): openedNote = target
        }
    }

    private func activityRow(_ entry: Entry) -> some View {
        Button {
            if let mail = entry.mailTarget { openedMail = mail }
            else if let note = entry.notebookTarget { openedNote = note }
            else if let inspector = entry.inspectorTarget { openedInspector = inspector }
            else { open(entry.destination) }
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: entry.icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(entry.tint)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        if !entry.detail.isEmpty {
                            Text(entry.detail)
                                .foregroundStyle(entry.tint)
                        }
                        if let date = entry.date {
                            Text(date, style: .relative)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    if let progress = entry.progress {
                        ProgressView(value: min(100, max(0, progress)), total: 100)
                            .tint(entry.tint)
                            .accessibilityLabel("Progress")
                    }
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home-row-" + entry.id)
    }

    @ViewBuilder private func systemGauges(_ metrics: [GaugeValue]) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 10) { ForEach(metrics) { compactGauge($0) } }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(metrics) { metric in
                        gaugeRing(metric).fixedSize(horizontal: true, vertical: false)
                    }
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 10) {
                    ForEach(metrics) { compactGauge($0) }
                }
            }
        }
    }

    private func gaugeRing(_ metric: GaugeValue) -> some View {
        VStack(spacing: 5) {
            if let value = metric.measured {
                Gauge(value: value, in: 0...100) {
                    Text(metric.title)
                } currentValueLabel: {
                    Text(metric.percentage)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(metric.tint)
                .frame(width: 62, height: 62)
                .accessibilityHidden(true)
            } else {
                ZStack {
                    Circle().strokeBorder(.secondary.opacity(0.20), lineWidth: 5)
                        .padding(6)
                    Text("—").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                .frame(width: 62, height: 62)
            }
            Text(metric.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
            if let level = metric.level {
                HStack(spacing: 3) {
                    Image(systemName: level == "Critical" ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(metric.tint)
                    Text(level).foregroundStyle(.secondary)
                }
                .font(.caption2)
            }
            if metric.measured == nil {
                Text("N/A").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 65)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metric.title)
        .accessibilityValue(metric.accessibilitySummary)
        .accessibilityIdentifier("home-system-" + metric.title.lowercased())
    }

    private func compactGauge(_ metric: GaugeValue) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(metric.title).font(.subheadline.weight(.medium))
                Spacer(minLength: 6)
                Text(metric.percentage).font(.subheadline.monospacedDigit())
            }
            if let value = metric.measured {
                ProgressView(value: value, total: 100)
                    .tint(metric.tint)
                if let level = metric.level {
                    Label(level + " usage", systemImage: level == "Critical" ? "exclamationmark.circle" : "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metric.title)
        .accessibilityValue(metric.accessibilitySummary)
        .accessibilityIdentifier("home-system-" + metric.title.lowercased())
    }

    @MainActor private func refresh(force: Bool) async {
        guard !running, isVisible, scenePhase == .active, openedMail == nil, openedNote == nil, !searchingWorkspace, !Task.isCancelled else { return }
        running = true
        defer { running = false }

        let nextMode = await api.presentationRouteMode()
        if cacheMode != nextMode { cacheMode = nextMode }
        let secondary = force || lastSecondary.map { Date().timeIntervalSince($0) >= 180 } != false

        // Three core requests at a time; never fan out across every module on
        // every tick. Each section publishes independently, including failures.
        async let chats: Void = update(.chats) { try await chatSnapshot() }
        async let tasks: Void = update(.tasks) { try await workSnapshot(.tasks) }
        async let notices: Void = update(.notifications) { try await noticeSnapshot() }
        _ = await (chats, tasks, notices)
        guard !Task.isCancelled else { return }
        if secondary {
            async let wiki: Void = update(.wiki) { try await wikiSnapshot() }
            async let todos: Void = update(.todos) { try await workSnapshot(.todos) }
            // Sentinel is aggregated once per secondary refresh (3 minutes),
            // not on the 30-second active Chats/Tasks cadence.
            async let sentinel: Void = update(.sentinel) { try await sentinelSnapshot() }
            _ = await (wiki, todos, sentinel)
            guard !Task.isCancelled else { return }
            async let files: Void = update(.files) { try await fileSnapshot() }
            async let mail: Void = update(.mail) { try await mailSnapshot() }
            async let system: Void = update(.system) { try await systemSnapshot() }
            _ = await (files, mail, system)
            guard !Task.isCancelled else { return }
            await update(.notebook) { try await notebookSnapshot() }
            if !Task.isCancelled { lastSecondary = Date() }
        }
    }

    @MainActor private func update(_ section: Section, load: () async throws -> Snapshot) async {
        do {
            let data = try await load()
            guard !Task.isCancelled else { return }
            if slices[section] != data { slices[section] = data }
            if failed.contains(section) { failed.remove(section) }
            refreshStatus.lastSuccess = Date()
        } catch {
            guard !Task.isCancelled else { return }
            if !failed.contains(section) { failed.insert(section) }
        }
    }

    private func date(_ epoch: Double?) -> Date? {
        guard let epoch, epoch.isFinite, epoch > 0 else { return nil }
        return Date(timeIntervalSince1970: epoch)
    }

    private func chatSnapshot() async throws -> Snapshot {
        let sessions = try await api.conversations().filter { $0.locked != true && $0.builtin != true }
        let ordered = sessions.sorted {
            let lhs = $0.updatedAt ?? $0.createdAt ?? 0, rhs = $1.updatedAt ?? $1.createdAt ?? 0
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }
        let awaiting = ordered.filter { $0.running != false && $0.awaitingUserQuestion == true }
        let active = ordered.filter { $0.listStatus(unreadCompletion: false) != .ended }
        // Web Dashboard prioritizes live phases and awaiting input. The
        // Chats header retains access to the complete roster.
        func priority(_ chat: Conversation) -> Int {
            switch chat.listStatus(unreadCompletion: false) {
            case .awaiting: 0
            case .attending: 1
            case .working: 2
            case .watching: 3
            case .finished: 4
            case .idle: 5
            case .ended: 6
            }
        }
        let rotation = ordered.enumerated().sorted {
            let lhs = priority($0.element), rhs = priority($1.element)
            return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
        }.map(\.element)
        func entry(_ chat: Conversation) -> Entry {
            let status = chat.listStatus(unreadCompletion: false)
            let tint: Color = status == .awaiting ? .orange :
                ([.attending, .working, .watching].contains(status) ? .blue : .secondary)
            var details = [chat.runner?.uppercased(), chat.model].compactMap { $0 }.filter { !$0.isEmpty }
            let workers = [chat.runningSubagents, chat.runningTasks, chat.runningBgTasks]
                .compactMap { $0 }.filter { $0 > 0 }.map(String.init)
            if !workers.isEmpty { details.append("Background work") }
            if details.isEmpty { details.append(status.title) }
            return Entry(id: "chat-" + chat.id, title: chat.displayTitle, detail: status.title,
                         date: date(chat.updatedAt ?? chat.createdAt), tint: tint,
                         icon: status == .awaiting ? "questionmark.bubble" : "bubble.left",
                         destination: .entity(.session(chat.id, event: nil)),
                         chat: ChatCardInfo(sessionID: chat.id, caption: details.joined(separator: " · ")))
        }
        return Snapshot(detail: "\(active.count) active · \(awaiting.count) awaiting",
                        rows: rotation.prefix(16).map(entry), attention: awaiting.prefix(4).map(entry),
                        primaryCount: awaiting.count, secondaryCount: active.count)
    }

    private func workSnapshot(_ kind: WorkItem.Kind) async throws -> Snapshot {
        let rows = try await api.items(kind).filter { $0.archived != true }.sorted { $0.updated > $1.updated }
        let inProgress = Set(["running", "working", "waiting_user", "paused", "blocked"])
        let completed = Set(["done", "success", "completed", "failed", "error", "cancelled", "canceled", "skipped", "archived"])
        let issues = Set(["waiting_user", "blocked", "failed", "error"])
        let active = rows.filter { inProgress.contains($0.status) }
        let terminalBoundary = Date().addingTimeInterval(-86400)
        let attention = rows.filter {
            issues.contains($0.status) && (!completed.contains($0.status) || $0.updated >= terminalBoundary)
        }
        func entry(_ item: WorkItem) -> Entry {
            let failed = item.status == "failed" || item.status == "error"
            let tint: Color = failed ? .red : issues.contains(item.status) ? .orange :
                inProgress.contains(item.status) ? .teal : .secondary
            return Entry(id: kind.rawValue + "-" + item.id.value, title: item.title,
                         detail: item.statusLabel, date: item.updated.timeIntervalSince1970 > 946684800 ? item.updated : nil, tint: tint,
                         icon: failed ? "xmark.circle" : issues.contains(item.status) ? "exclamationmark.circle" :
                            (completed.contains(item.status) ? "checkmark.circle" : "circle.dashed"),
                         progress: item.progress.flatMap { $0.isFinite && inProgress.contains(item.status) ? $0 : nil },
                         destination: kind == .tasks ? .entity(.task(item.id.value)) : .module(.todos),
                         inspectorTarget: kind == .todos ? .todo(item.id.value) : nil)
        }
        let queued = rows.filter { !completed.contains($0.status) && !inProgress.contains($0.status) }.count
        return Snapshot(detail: "\(active.count) in progress · \(queued) queued",
                        rows: rows.prefix(7).map(entry), attention: attention.prefix(4).map(entry),
                        primaryCount: active.count, secondaryCount: queued)
    }

    private func wikiSnapshot() async throws -> Snapshot {
        let index = try await api.wikiPages(query: "", tag: nil)
        let ordered = index.rows.sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
        let recent = ordered.filter { (date($0.updatedAt) ?? .distantPast) >= Date().addingTimeInterval(-86400) }.count
        let text = index.bridgePartial == true ? "\(recent) updated · cached pages, last 24h" :
            "\(recent) updated in the last 24h"
        return Snapshot(detail: text, rows: ordered.prefix(3).map {
            Entry(id: "wiki-" + $0.id, title: $0.title, detail: ($0.tags ?? []).prefix(2).joined(separator: " · "),
                  date: date($0.updatedAt), icon: "doc.text", destination: .entity(.wiki($0.id)))
        })
    }

    private func sentinelSnapshot() async throws -> Snapshot {
        let probes = try await api.sentinelProbes().items
        func health(_ probe: SentinelProbe) -> String {
            if probe.running { return "Running" }
            if !probe.enabled { return "Paused" }
            switch probe.latestRun?.status.lowercased() {
            case "normal": return "Healthy"
            case "warning": return "Warning"
            case "abnormal": return "Abnormal"
            default: return "Not reported"
            }
        }
        func priority(_ probe: SentinelProbe) -> Int {
            // Recent problems and active executions surface before ordinary
            // healthy results; disabled probes remain visible but last.
            switch health(probe) {
            case "Abnormal": 0
            case "Warning": 1
            case "Running": 2
            case "Not reported": 3
            case "Healthy": 4
            default: 5
            }
        }
        func timestamp(_ probe: SentinelProbe) -> Double {
            let raw = probe.latestRun?.startedAt ?? probe.updatedAt ?? 0
            return raw.isFinite ? raw : 0
        }
        let sorted = probes.sorted {
            if priority($0) != priority($1) { return priority($0) < priority($1) }
            if timestamp($0) != timestamp($1) { return timestamp($0) > timestamp($1) }
            return $0.id < $1.id
        }
        let counts = Dictionary(grouping: probes, by: health).mapValues(\.count)
        let issues = (counts["Warning"] ?? 0) + (counts["Abnormal"] ?? 0)
        var summary = "\(counts["Healthy"] ?? 0) healthy · \(issues) attention · \(counts["Running"] ?? 0) running"
        if let paused = counts["Paused"], paused > 0 { summary += " · \(paused) paused" }
        if let unknown = counts["Not reported"], unknown > 0 { summary += " · \(unknown) not reported" }
        if probes.isEmpty { summary = "0 probes" }
        let rows = sorted.filter {
            $0.id.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$"#, options: .regularExpression) != nil
        }.prefix(3).map { probe -> Entry in
            let state = health(probe)
            let tint: Color = state == "Abnormal" ? .red : state == "Warning" ? .orange :
                state == "Healthy" ? .green : state == "Running" ? .teal : .secondary
            let icon: String = state == "Abnormal" ? "xmark.circle" : state == "Warning" ? "exclamationmark.triangle" :
                state == "Healthy" ? "checkmark.circle" : state == "Running" ? "circle.dashed" : "pause.circle"
            // Show status and time, never shell source, output or arbitrary
            // metric contents, in this Home summary.
            return Entry(id: "sentinel-" + probe.id, title: probe.name, detail: state,
                         date: date(timestamp(probe)), tint: tint, icon: icon,
                         destination: Self.sentinelDestination(base: api.baseURL, probeID: probe.id))
        }
        return Snapshot(detail: summary, rows: rows)
    }

    private func noticeSnapshot() async throws -> Snapshot {
        let notices = try await api.notificationHistory()
        return Snapshot(detail: "\(notices.count) events in the last 12 hours", rows: notices.prefix(3).map {
            Entry(id: "notice-\($0.id)", title: $0.title, detail: $0.kind, date: $0.date,
                  icon: "bell", destination: $0.destination(base: api.baseURL).map(HomeDestination.entity) ?? .notification($0))
        }, primaryCount: notices.count)
    }

    private func fileSnapshot() async throws -> Snapshot {
        let catalog = try await api.globalFiles(.init())
        let rows = catalog.files.sorted { ($0.uploadedAt ?? .distantPast) > ($1.uploadedAt ?? .distantPast) }
        return Snapshot(detail: "\(catalog.facets.totalCount) files · recent uploads", rows: rows.prefix(3).map {
            Entry(id: "file-" + $0.id, title: $0.localName, detail: ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file),
                  date: $0.uploadedAt, icon: "doc", destination: .module(.files), inspectorTarget: .file($0.id))
        })
    }

    private func mailSnapshot() async throws -> Snapshot {
        // Use the same read-only accounts and inbox API/bridge route as Mail.
        // No force sync, mailbox mutation, or fetching entire message bodies.
        let accounts: MailboxIndex = try await api.request(["api", "mails", "accounts"])
        guard !accounts.accounts.isEmpty else { return Snapshot(detail: "No configured accounts", rows: []) }
        var entries: [Entry] = []
        var success = 0
        for account in accounts.accounts.prefix(4) {
            try Task.checkCancellation()
            if let page: MailIndex = try? await api.request(["api", "mails", "accounts", account.id, "messages"],
                                                             query: [.init(name: "limit", value: "100")]) {
                success += 1
                entries += page.messages.filter { !$0.id.isEmpty }.map { message in
                    Entry(id: "mail-" + account.id + ":" + message.id, title: message.subject.flatMap { $0.isEmpty ? nil : $0 } ?? "No subject",
                          detail: "Received", date: date(message.datetimeReceived), icon: "envelope", destination: .module(.mails),
                          mailTarget: .init(accountID: account.id, messageID: message.id, changekey: message.changekey))
                }
            }
        }
        guard success > 0 else { throw TaskManagerAPI.Failure.invalidResponse }
        let detail = "\(success) of \(accounts.accounts.count) inboxes checked"
        return Snapshot(detail: detail, rows: entries.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }.prefix(3).map { $0 })
    }

    private func notebookSnapshot() async throws -> Snapshot {
        // Direct-only when the existing Notebook API is not available via the
        // CloudKit bridge allow-list; do not fall back to a different server.
        let notes = try await api.notebookEntries(query: "").filter { !$0.id.isEmpty }.sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
        return Snapshot(detail: "\(notes.count) notes · recent edits", rows: notes.prefix(3).map {
            Entry(id: "note-" + $0.id, title: $0.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled",
                  detail: "Updated", date: date($0.updatedAt), icon: "note.text",
                  destination: .module(.notebook), notebookTarget: .init(noteID: $0.id, folderID: $0.folder))
        })
    }

    private func systemSnapshot() async throws -> Snapshot {
        let status = try await api.workspaceSystemStatus()
        var detail = "Server resource usage"
        if let measured = date(status.ts), Date().timeIntervalSince(measured) > 90 {
            detail = "Last reported resource usage"
        }
        return Snapshot(detail: detail, rows: [], gauges: [
            GaugeValue(title: "CPU", value: status.cpu?.percent),
            GaugeValue(title: "Memory", value: status.memory?.virtual?.measuredPercent),
            GaugeValue(title: "Disk", value: status.disk?.measuredPercent)
        ])
    }
}
