import SwiftUI

// All targets carry server-issued identities, not names or positions. This
// search is scoped to the already authenticated workspace transport.
enum HomeSearchTarget: Hashable, Identifiable {
    case entity(WorkspaceNotificationDestination)
    case todo(String), file(String)
    case mail(HomeMailTarget), notebook(HomeNotebookTarget)

    var id: Self { self }

    var accessibilityID: String {
        switch self {
        case .entity(.session(let id, let event)): id + (event.map { ":" + $0 } ?? "")
        case .entity(.task(let id)), .entity(.wiki(let id)), .todo(let id), .file(let id): id
        case .entity(.web): "unsupported"
        case .mail(let target): target.accountID + ":" + target.messageID
        case .notebook(let target): target.noteID
        }
    }
}

enum HomeSearchCategory: String, CaseIterable, Identifiable {
    case chats, messages, pins, wiki, tasks, todos, files, mail, notebook
    var id: Self { self }
    var title: String {
        switch self {
        case .chats: "Chats"
        case .messages: "Chat messages"
        case .pins: "Pinned messages"
        case .wiki: "Wiki"
        case .tasks: "Tasks"
        case .todos: "Todos"
        case .files: "Files"
        case .mail: "Mail"
        case .notebook: "Notebook"
        }
    }
    var icon: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right"
        case .messages: "text.bubble"
        case .pins: "pin"
        case .wiki: "book"
        case .tasks: "checklist"
        case .todos: "checkmark.circle"
        case .files: "folder"
        case .mail: "envelope"
        case .notebook: "note.text"
        }
    }
}

struct HomeSearchHit: Identifiable {
    let target: HomeSearchTarget
    let title: String
    let detail: String
    var id: HomeSearchTarget { target }
}

struct HomeSearchSection {
    var hits: [HomeSearchHit] = []
    var note: String? = nil
    var unavailable = false

    static let failed = Self(note: "Unavailable for this search", unavailable: true)
    static func bounded(_ rows: [HomeSearchHit], note: String? = nil) -> Self {
        var seen = Set<HomeSearchTarget>()
        let unique = rows.filter { seen.insert($0.target).inserted }
        let limit = 12
        let omitted = unique.count > limit ? "Showing first \(limit) matches" : nil
        return .init(hits: Array(unique.prefix(limit)), note: [note, omitted].compactMap { $0 }.joined(separator: " · ").nonempty)
    }
}

private extension String {
    var nonempty: String? { isEmpty ? nil : self }
}

/// Each provider only accesses the same authenticated API used in its native
/// module. No detail, file content, email body, secret value or cross-server
/// fallback is requested to populate the search list.
struct HomeSearchService {
    let api: TaskManagerAPI
    let term: String
    static let maxQueryLength = 200
    static let requestLimit = 36

    private static func pathID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 512 && value != "." && value != ".." &&
        !value.contains("/") && !value.contains("\\") && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
    private static func opaqueID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 4096 && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
    private func matches(_ fields: String?...) -> Bool {
        fields.compactMap { $0 }.contains { $0.localizedStandardContains(term) }
    }
    private func text(_ source: String?, fallback: String = "", limit: Int = 160) -> String {
        let normalized = (source ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return normalized.isEmpty ? fallback : String(normalized.prefix(limit))
    }
    private var query: [URLQueryItem] { [.init(name: "q", value: term), .init(name: "limit", value: String(Self.requestLimit))] }
    private var valid: Bool { !term.isEmpty && term.unicodeScalars.count <= Self.maxQueryLength }
    private struct ChatSearchPage: Decodable {
        struct Message: Decodable { let sid: String; let eventUuid: String?; let snippet: String?; let role: String? }
        struct Session: Decodable { let sid: String; let source: String?; let snippet: String? }
        let results: [Message]
        let sessionResults: [Session]?
        let truncated: Bool?
        let ok: Bool?
    }
    private struct PinSearchPage: Decodable {
        struct Pin: Decodable { let sid: String; let uuid: String; let preview: String?; let role: String? }
        let pins: [Pin]
        let hasMore: Bool?
    }

    // A single fresh roster protects both transcript and session metadata
    // hits. Never surface locked/missing-session snippets returned by stale
    // or older servers. The backend also independently excludes them.
    func chats() async -> [HomeSearchCategory: HomeSearchSection] {
        guard valid else { return [:] }
        do {
            let roster = try await api.conversations()
            let counts = Dictionary(grouping: roster, by: \.id).mapValues(\.count)
            let sessions = roster.filter { Self.pathID($0.id) && $0.locked == false && counts[$0.id] == 1 }
            try Task.checkCancellation()
            let allowed = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let ordered = sessions.sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }
            var titles = ordered.filter { matches($0.title, $0.id) }.map { session in
                HomeSearchHit(target: .entity(.session(session.id, event: nil)), title: session.displayTitle,
                              detail: session.listStatus(unreadCompletion: false).title)
            }
            var sections: [HomeSearchCategory: HomeSearchSection] = [:]
            if term.unicodeScalars.count >= 2 {
                do {
                    // Do not surface cached transcript snippets after a route
                    // becomes unavailable; the server lock may have changed.
                    guard await api.currentRouteMode() != "cached" else { throw TaskManagerAPI.Failure.invalidResponse }
                    let result: ChatSearchPage = try await api.request(["api", "claudes", "search"], query: query)
                    guard result.ok != false, await api.currentRouteMode() != "cached" else { throw TaskManagerAPI.Failure.invalidResponse }
                    try Task.checkCancellation()
                    titles += (result.sessionResults ?? []).compactMap { row in
                        guard let session = allowed[row.sid] else { return nil }
                        return HomeSearchHit(target: .entity(.session(session.id, event: nil)), title: session.displayTitle,
                                             detail: text(row.snippet, fallback: "Session metadata match"))
                    }
                    sections[.messages] = .bounded(result.results.compactMap { row in
                        guard let session = allowed[row.sid], let event = row.eventUuid, Self.pathID(event) else { return nil }
                        return HomeSearchHit(target: .entity(.session(session.id, event: event)),
                                             title: text(row.snippet, fallback: "Message"),
                                             detail: session.displayTitle + " · " + (row.role == "user" ? "You" : "Assistant"))
                    }, note: result.truncated == true ? "Server limited the history search" : "Recent history only")
                } catch {
                    sections[.messages] = .failed
                }
            } else {
                sections[.messages] = .init(note: "Enter at least two characters to search messages", unavailable: true)
            }
            sections[.chats] = .bounded(titles, note: sections[.messages]?.unavailable == true && term.unicodeScalars.count >= 2 ? "Title matches only" : nil)
            // This endpoint is not in the installed Bridge's global read
            // catalog. Do not broaden its remote scope or route to a new host.
            do {
                guard !Task.isCancelled, await api.currentRouteMode() == "connected" else { throw TaskManagerAPI.Failure.invalidResponse }
                let pins: PinSearchPage = try await api.request(["api", "claudes", "pins"], query: [.init(name: "q", value: term), .init(name: "limit", value: "12")])
                sections[.pins] = .bounded(pins.pins.compactMap { row in
                    guard let session = allowed[row.sid], Self.pathID(row.uuid) else { return nil }
                    return HomeSearchHit(target: .entity(.session(session.id, event: row.uuid)),
                                         title: text(row.preview, fallback: "Pinned message"), detail: session.displayTitle)
                }, note: pins.hasMore == true ? "More matching pins exist" : nil)
            } catch { sections[.pins] = .init(note: "Pinned search requires a compatible normal connection", unavailable: true) }
            return sections
        } catch {
            return [.chats: .failed, .messages: .failed, .pins: .failed]
        }
    }

    func provider(_ category: HomeSearchCategory) async -> HomeSearchSection {
        guard valid, !Task.isCancelled else { return .failed }
        do {
            switch category {
            case .wiki:
                let result = try await api.wikiPages(query: term, tag: nil)
                return .bounded(result.rows.filter { Self.pathID($0.id) }.map {
                    .init(target: .entity(.wiki($0.id)), title: $0.title, detail: text($0.summary, fallback: ($0.tags ?? []).joined(separator: ", ")))
                }, note: result.bridgePartial == true ? "Cached subset" : nil)
            case .tasks:
                struct Page: Decodable {
                    struct Row: Decodable { let id: String; let name: String; let status: String; let message: String?; let archived: Bool? }
                    let tasks: [Row]
                }
                let page: Page = try await api.request(["api", "tasks"], query: query + [.init(name: "archived", value: "all")])
                return .bounded(page.tasks.filter { Self.pathID($0.id) && matches($0.name, $0.id, $0.message) }.map {
                    .init(target: .entity(.task($0.id)), title: text($0.name, fallback: $0.id),
                          detail: ($0.archived == true ? "Archived · " : "") + $0.status.capitalized)
                }, note: page.tasks.count >= Self.requestLimit ? "Server result limit" : nil)
            case .todos:
                let items = try await api.items(.todos, search: term)
                return .bounded(items.filter { Self.pathID($0.id.value) && matches($0.title, $0.brief, $0.id.value) }.map {
                    .init(target: .todo($0.id.value), title: text($0.title, fallback: $0.id.value), detail: $0.statusLabel)
                }, note: items.count >= 200 ? "Server result limit" : nil)
            case .files:
                let catalog: GlobalFileCatalog = try await api.request(["api", "files"], query: query)
                return .bounded(catalog.files.filter { Self.pathID($0.id) && matches($0.filename, $0.description, $0.id) }.map {
                    .init(target: .file($0.id), title: text($0.filename, fallback: $0.id), detail: ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file))
                }, note: catalog.files.count >= Self.requestLimit ? "Server result limit" : nil)
            case .mail: return try await mail()
            case .notebook:
                let notes = try await api.notebookEntries(query: term)
                return .bounded(notes.filter { Self.pathID($0.id) }.map {
                    .init(target: .notebook(.init(noteID: $0.id, folderID: $0.folder)), title: text($0.title, fallback: "Untitled"), detail: text($0.excerpt, fallback: "Notebook"))
                }, note: notes.count >= 200 ? "Server result limit" : nil)
            default: return .failed
            }
        } catch { return .failed }
    }

    private struct MailAccounts: Decodable {
        struct Account: Decodable {
            let id: String; let name: String?; let email: String?; let protocolName: String?
            enum CodingKeys: String, CodingKey { case id, name, email; case protocolName = "protocol" }
        }
        let accounts: [Account]
    }
    private struct MailRows: Decodable {
        struct Message: Decodable {
            let id: String; let subject: String?; let fromName: String?; let from: String?; let changekey: String?
            let datetimeReceived: Double?
        }
        let messages: [Message]
    }
    private func mail() async throws -> HomeSearchSection {
        let all: MailAccounts = try await api.request(["api", "mails", "accounts"])
        let accountCounts = Dictionary(grouping: all.accounts, by: \.id).mapValues(\.count)
        let eligible = all.accounts.filter { Self.pathID($0.id) && accountCounts[$0.id] == 1 }
        var rows: [(HomeSearchHit, Double)] = []
        var successes = 0
        var attempts = 0
        // Bound mailbox-provider work: never force refresh or search body.
        // Only explicitly submitted searches run these subject/sender filters.
        for account in eligible.prefix(4) {
            for field in ["subject", "from"] {
                try Task.checkCancellation()
                attempts += 1
                do {
                    let page: MailRows = try await api.request(["api", "mails", "accounts", account.id, "messages"], query: [
                        .init(name: field, value: term), .init(name: "limit", value: "12")
                    ])
                    successes += 1
                    rows += page.messages.filter {
                        Self.opaqueID($0.id) && (account.protocolName?.lowercased() != "ews" || $0.changekey?.isEmpty == false) &&
                        matches($0.subject, $0.fromName, $0.from)
                    }.map {
                        let hit = HomeSearchHit(target: .mail(.init(accountID: account.id, messageID: $0.id, changekey: $0.changekey)),
                                                title: text($0.subject, fallback: "No subject"),
                                                detail: text($0.fromName, fallback: $0.from ?? "Unknown sender") + " · " + text(account.name, fallback: account.email ?? account.id))
                        return (hit, $0.datetimeReceived ?? 0)
                    }
                } catch { try Task.checkCancellation() }
            }
        }
        if attempts > 0 && successes == 0 { return .failed }
        let scope = eligible.isEmpty ? "No configured inboxes" : "Inbox subjects and senders" + (all.accounts.count > 4 ? " · First 4 accounts" : "")
        let note = successes < attempts || eligible.count < all.accounts.count ? scope + " · Some searches unavailable" : scope
        struct MailIdentity: Hashable { let account: String; let message: String }
        var seen = Set<MailIdentity>()
        let ordered = rows.sorted { $0.1 > $1.1 }.map(\.0).filter { hit in
            guard case .mail(let target) = hit.target else { return false }
            return seen.insert(.init(account: target.accountID, message: target.messageID)).inserted
        }
        return .bounded(ordered, note: note)
    }
}

struct HomeSearchView: View {
    let api: TaskManagerAPI
    let isVisible: Bool
    @Binding var usesReadingSurface: Bool
    let open: (HomeSearchTarget) -> Void
    let openSettings: () -> Void
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var submission: Submission?
    @State private var results: [HomeSearchCategory: HomeSearchSection] = [:]
    @State private var searching = false
    @State private var completed: Submission?
    @State private var openedResult: HomeSearchTarget?
    @State private var openedNote: HomeNotebookTarget?
    @State private var showsMailSettings = false
    private var readingMail: Bool {
        if case .mail? = openedResult { return !showsMailSettings }
        return false
    }
    private struct Submission: Hashable { let id = UUID(); let term: String }
    private struct SearchRun: Hashable { let submission: Submission?; let active: Bool }
    private var cleaned: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSearch: Bool { !cleaned.isEmpty && cleaned.unicodeScalars.count <= HomeSearchService.maxQueryLength }

    var body: some View {
        GeometryReader { viewport in
            // Keep the full window canvas and native scrolling viewport,
            // while avoiding edge-to-edge result rows on a desktop display.
            // The compact layout retains Apple's ordinary grouped margins.
            let inset = viewport.size.width >= 700
                ? max(24, (viewport.size.width - 800) / 2)
                : 16
            VStack(spacing: 0) {
                searchControls
                    .padding(.horizontal, inset)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
                if cleaned.unicodeScalars.count > HomeSearchService.maxQueryLength {
                    Text("Use at most 200 characters.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal, inset)
                }
                if submission == nil {
                    ContentUnavailableView("Search workspace", systemImage: "magnifyingglass",
                        description: Text("Find chats, messages, pinned messages, Wiki pages, tasks, todos, files, inbox mail and notebook notes. Enter a term, then Search."))
                        .frame(maxWidth: 540)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewport.size.width >= 700 {
                    // Cap the list viewport, not its scroll-content margins.
                    // Native inset-grouped rows then preserve their own safe
                    // area and card gutters on every window, including Duo.
                    resultsList
                        .frame(maxWidth: 800)
                        .frame(maxWidth: .infinity)
                } else {
                    // Match the Chats directory: preserve the native List's
                    // safe-area-aware grouped card background and separators.
                    resultsList
                }
            }
        }
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        // These item destinations are owned by the presented search screen,
        // not by the Home root's separate inspection routes. Back should
        // restore the search submission and its exact grouped results.
        .navigationDestination(item: $openedResult) { target in
            switch target {
            case .file(let id): NativeGlobalFilesView(api: api, homeFileID: id)
            case .todo(let id):
                WorkspaceView(api: api, kind: .todos, embedded: true, homeTodoID: id,
                              openLinkedSession: { open(.entity(.session($0, event: nil))) }, openSettings: openSettings)
            case .mail(let mail):
                NativeMailView(api: api, showsMailSettings: $showsMailSettings, homeMessage: mail)
                    .background(palette.detail.ignoresSafeArea(.container))
            default: EmptyView()
            }
        }
        .fullScreenCover(item: $openedNote) { target in
            NotebookWorkspace(api: api, homeTarget: target) { openedNote = nil }
        }
        .onChange(of: readingMail, initial: true) { _, reading in usesReadingSurface = reading }
        .onChange(of: openedResult) { _, value in if value == nil { showsMailSettings = false } }
        .onAppear { if submission == nil { focused = true } }
        .onChange(of: query) { _, _ in
            if submission?.term != cleaned { submission = nil; completed = nil; results = [:]; searching = false }
        }
        .onChange(of: isVisible) { _, visible in
            if !visible { focused = false; query = ""; submission = nil; completed = nil; results = [:] }
        }
        .task(id: SearchRun(submission: submission, active: isVisible && scenePhase == .active)) {
            guard let request = submission, request != completed, isVisible, scenePhase == .active else { return }
            await perform(request)
        }
    }

    private var searchControls: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search workspace", text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .submitLabel(.search).onSubmit(submit)
                    .accessibilityIdentifier("home-global-search-field")
                if !query.isEmpty {
                    Button { query = ""; focused = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .modifier(HomeSearchFieldSurface(reduceTransparency: reduceTransparency))
            searchButton
        }
    }

    @ViewBuilder private var searchButton: some View {
        let button = Button("Search", action: submit)
            .controlSize(.large)
            .disabled(!canSearch || (searching && submission?.term == cleaned))
            .accessibilityIdentifier("home-global-search-submit")
        if #available(iOS 26.0, *), WorkspaceDesktopHost.isCatalyst, !reduceTransparency {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    private var resultsList: some View {
        List {
            ForEach(HomeSearchCategory.allCases) { category in
                if let section = results[category] {
                    Section {
                        if section.hits.isEmpty {
                            Text(section.unavailable ? (section.note ?? "Unavailable") : "No matches")
                                .foregroundStyle(.secondary).font(.subheadline)
                            if !section.unavailable, let note = section.note {
                                Text(note).font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            ForEach(section.hits) { hit in
                                Button {
                                    focused = false
                                    route(hit.target)
                                } label: {
                                    HStack(spacing: 14) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(verbatim: hit.title)
                                                .font(.body.weight(.medium)).lineLimit(2)
                                                .foregroundStyle(.primary)
                                            if !hit.detail.isEmpty {
                                                Text(verbatim: hit.detail)
                                                    .font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                            .accessibilityHidden(true)
                                    }
                                    .padding(.vertical, 3)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("home-search-hit-" + category.rawValue + "-" + hit.target.accessibilityID)
                            }
                            if let note = section.note {
                                Text(note).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        HStack {
                            Label(category.title, systemImage: category.icon)
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 8)
                            if !section.hits.isEmpty {
                                Text(section.hits.count, format: .number)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                        .accessibilityIdentifier("home-search-section-" + category.rawValue)
                    }
                }
            }
            if searching {
                HStack { Spacer(); ProgressView("Searching…"); Spacer() }
                    .accessibilityIdentifier("home-global-search-loading")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("home-global-search-results")
    }

    private func route(_ target: HomeSearchTarget) {
        switch target {
        case .entity: open(target)
        case .notebook(let note): openedNote = note
        case .file, .todo, .mail: openedResult = target
        }
    }

    private func submit() {
        guard canSearch, !searching || submission?.term != cleaned else { return }
        focused = false; completed = nil; results = [:]; searching = true
        submission = Submission(term: cleaned)
    }

    @MainActor private func perform(_ request: Submission) async {
        let service = HomeSearchService(api: api, term: request.term)
        searching = true
        defer { if submission == request && !Task.isCancelled { searching = false } }
        // Three independent lanes: a slow full-history search cannot block
        // Files/Todos or Notebook. Mail is deliberately last in its lane.
        async let chats: Void = publishChats(service, request: request)
        async let documentLane: Void = publishLane([.wiki, .todos, .notebook], service: service, request: request)
        async let workLane: Void = publishLane([.tasks, .files, .mail], service: service, request: request)
        _ = await (chats, documentLane, workLane)
        guard !Task.isCancelled, submission == request else { return }
        completed = request
    }
    @MainActor private func publishLane(_ categories: [HomeSearchCategory], service: HomeSearchService, request: Submission) async {
        for category in categories {
            guard !Task.isCancelled, submission == request else { return }
            if results[category] != nil { continue }
            await publish(category, service: service, request: request)
        }
    }
    @MainActor private func publishChats(_ service: HomeSearchService, request: Submission) async {
        guard results[.chats] == nil else { return }
        let found = await service.chats()
        guard !Task.isCancelled, submission == request else { return }
        results.merge(found) { _, new in new }
    }
    @MainActor private func publish(_ category: HomeSearchCategory, service: HomeSearchService, request: Submission) async {
        let found = await service.provider(category)
        guard !Task.isCancelled, submission == request else { return }
        results[category] = found
    }
}


private struct HomeSearchFieldSurface: ViewModifier {
    let reduceTransparency: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *), WorkspaceDesktopHost.isCatalyst, !reduceTransparency {
            content.glassEffect(.regular, in: Capsule())
        } else {
            // Preserve the existing lightweight mobile control material;
            // the independent glass adaptation above is for desktop.
            content.background(.quaternary, in: Capsule())
        }
    }
}
