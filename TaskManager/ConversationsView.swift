import SwiftUI

struct ConversationsView: View {
    let api: TaskManagerAPI
    let settings: () -> Void
    @State private var sessions: [Conversation] = []
    @Binding var selected: String?
    @Binding var readingAnchors: [String: String]
    @Binding var drafts: [String: String]
    @State private var search = ""
    @State private var loading = true
    @State private var error: String?

    @State private var starredOnly = false
    @State private var editor: ConversationEditorMode?
    @State private var updatingStars: Set<String> = []
    @State private var listRevision = UUID()
    @State private var preferredColumn = NavigationSplitViewColumn.sidebar

    private var matches: [Conversation] {
        sessions.filter {
            (!starredOnly || $0.starred == true) &&
            (search.isEmpty || $0.displayTitle.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $preferredColumn) {
            List(selection: $selected) {
                if let error { Text(error).foregroundStyle(.red) }
                ForEach(matches) { session in
                    NavigationLink(value: session.id) {
                        HStack {
                            Label(session.displayTitle, systemImage: session.locked == true ? "lock" : "bubble.left")
                            if session.starred == true {
                                Spacer()
                                Image(systemName: "star.fill").accessibilityLabel("Starred")
                            }
                        }
                    }
                    .accessibilityIdentifier("chat-session-\(session.id)")
                    .contextMenu {
                        if session.locked != true {
                            Button("Rename", systemImage: "pencil") { editor = .rename(session) }
                        }
                        Button(session.starred == true ? "Remove star" : "Star conversation",
                               systemImage: session.starred == true ? "star.slash" : "star") {
                            Task { await toggleStar(session) }
                        }.disabled(updatingStars.contains(session.id))
                    }
                }
            }
            .overlay {
                if matches.isEmpty && error == nil {
                    if loading { ProgressView() } else {
                        ContentUnavailableView(search.isEmpty ? (starredOnly ? "No starred conversations" : "No conversations") : "No search results",
                                               systemImage: starredOnly ? "star" : "bubble.left")
                    }
                }
            }
            .navigationTitle("Chats")
            .searchable(text: $search)
            .toolbar {
                Button("New chat", systemImage: "square.and.pencil") { editor = .create }
                Menu {
                    Toggle("Starred only", isOn: $starredOnly)
                    Button("Servers", systemImage: "server.rack", action: settings)
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await reload() } }
                } label: { Label("Chat list options", systemImage: "ellipsis.circle") }
            }
            .refreshable { await reload() }
        } detail: {
            if let conversation = sessions.first(where: { $0.id == selected }) {
                if conversation.locked == true {
                    ContentUnavailableView("Conversation locked", systemImage: "lock",
                                           description: Text("Unlock this session on the server to view its messages."))
                } else {
                    let sid = conversation.id
                    TranscriptView(
                        api: api, conversation: conversation,
                        readingAnchor: Binding(get: { readingAnchors[sid] }, set: { readingAnchors[sid] = $0 }),
                        draft: Binding(get: { drafts[sid] ?? "" }, set: { drafts[sid] = $0 }),
                        openFork: { branch in open(branch, select: selected == sid) }
                    )
                    .id(sid)
                }
            } else {
                ContentUnavailableView("Select a conversation", systemImage: "bubble.left.and.bubble.right")
            }
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(item: $editor) { mode in
            ConversationEditor(mode: mode) { title in
                switch mode {
                case .create:
                    let created = try await api.newConversation(title: title)
                    open(created)
                case .rename(let session):
                    let updated = try await api.rename(session.id, to: title)
                    listRevision = UUID()
                    if let index = sessions.firstIndex(where: { $0.id == updated.id }) {
                        sessions[index] = updated
                    }
                }
            }
        }
        .task { await reload() }
    }

    private func open(_ session: Conversation, select: Bool = true) {
        listRevision = UUID()
        sessions.removeAll { $0.id == session.id }
        sessions.insert(session, at: 0)
        guard select else { return }
        search = ""
        starredOnly = false
        selected = session.id
        preferredColumn = .detail
        error = nil
        loading = false
    }

    @MainActor private func toggleStar(_ session: Conversation) async {
        guard updatingStars.insert(session.id).inserted else { return }
        defer { updatingStars.remove(session.id) }
        do {
            let starred = try await api.setStarred(session.starred != true, for: session.id)
            listRevision = UUID()
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[index].starred = starred
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    @MainActor private func reload() async {
        let revision = UUID()
        listRevision = revision
        do {
            let result = try await api.conversations()
            try Task.checkCancellation()
            guard listRevision == revision else { return }
            sessions = result
            error = nil
        } catch {
            if !Task.isCancelled && listRevision == revision { self.error = error.localizedDescription }
        }
        loading = false
    }
}

private enum ConversationPanel: String, Identifiable {
    case information, pins, activity
    var id: Self { self }
}

private struct TranscriptView: View {
    let api: TaskManagerAPI
    let conversation: Conversation
    @Binding var readingAnchor: String?
    @Binding var draft: String
    let openFork: (Conversation) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visibleTurn: String?
    @FocusState private var composerFocused: Bool
    @State private var panel: ConversationPanel?
    @State private var pins = SessionPins()
    @State private var pendingReveal: String?
    @State private var revealID: String?
    @State private var restoringPosition = false
    @State private var focusedMessage: String?
    @State private var confirmFork = false
    @State private var forkPoint: ChatEvent?
    @State private var forking = false
    @State private var history = ConversationHistory()
    @State private var fetchingOlder = false
    @State private var sending = false
    @State private var streamBusy: Bool?
    @State private var compactPending = false
    @State private var streamError: String?
    @State private var actionError: String?
    @State private var generation = 0
    @State private var followsLatest = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if history.before != nil {
                        Button("Load older messages") {
                            Task { await older() }
                        }.disabled(fetchingOlder || revealID != nil)
                    }
                    if !history.loaded && streamError == nil { ProgressView("Loading conversation") }
                    if history.loaded && history.turns.isEmpty { Text("No text messages yet").foregroundStyle(.secondary) }
                    ForEach(history.turns) { turn in
                        ChatBubble(turn: turn, pinned: pins.ids.contains(turn.id), highlighted: focusedMessage == turn.id)
                        .contextMenu {
                            if let uuid = turn.uuid, !uuid.isEmpty {
                                Button("Fork through this message", systemImage: "arrow.triangle.branch") {
                                    forkPoint = turn
                                    confirmFork = true
                                }.disabled(forking)
                                let saved = pins.ids.contains(uuid)
                                Button(saved ? "Unpin message" : "Pin message", systemImage: saved ? "pin.slash" : "pin") {
                                    Task {
                                        if saved { await pins.remove(uuid, api: api, session: conversation.id) }
                                        else { await pins.save(turn, api: api, session: conversation.id) }
                                        actionError = pins.error
                                    }
                                }.disabled(!pins.loaded || pins.pending.contains(uuid))
                            }
                        }
                        .accessibilityIdentifier("chat-turn-" + turn.id)
                        .id(turn.id)
                    }
                    Color.clear.frame(height: 1).id("chat-bottom")
                }
                .scrollTargetLayout()
                .padding()
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition(id: $visibleTurn, anchor: .top)
            .onChange(of: visibleTurn) { _, turn in
                if history.loaded, revealID == nil, !followsLatest, let turn, turn != "chat-bottom" {
                    readingAnchor = turn
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height - 60
            } action: { _, nearBottom in
                followsLatest = nearBottom
                if nearBottom && history.loaded && revealID == nil { readingAnchor = nil }
            }
            .defaultScrollAnchor(followsLatest ? .bottom : nil, for: .sizeChanges)
            .onChange(of: history.turns.last?.id) { previous, _ in
                if followsLatest && revealID == nil {
                    withAnimation(reduceMotion || previous == nil ? nil : .easeOut(duration: 0.18)) {
                        proxy.scrollTo("chat-bottom", anchor: .bottom)
                    }
                }
            }
            .task(id: revealID) {
                guard let id = revealID else { return }
                do {
                    if !history.loaded { try await refreshHistory() }
                    let pages = try await history.pagesToReveal(id) { try await api.history(conversation.id, before: $0) }
                    try Task.checkCancellation()
                    for (cursor, page) in pages { history.prepend(page, requested: cursor) }
                    if !restoringPosition { focusedMessage = id }
                    followsLatest = false
                    await Task.yield()
                    try Task.checkCancellation()
                    proxy.scrollTo(id, anchor: .center)
                } catch {
                    if !Task.isCancelled {
                        if restoringPosition { readingAnchor = nil } else { actionError = error.localizedDescription }
                    }
                }
                if !Task.isCancelled { revealID = nil; restoringPosition = false }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading) {
                    if revealID != nil {
                        HStack {
                            ProgressView(restoringPosition ? "Restoring reading position" : "Finding pinned message")
                            Button("Cancel") { revealID = nil }
                        }
                    }
                    if let actionError {
                        Text(actionError).font(.footnote)
                    }
                    if let streamError {
                        HStack {
                            Text(streamError).font(.footnote)
                            Button("Reconnect") { generation += 1 }
                        }
                    }
                    if ["sdk", "codex"].contains(conversation.runner ?? "") && conversation.locked != true {
                        HStack(alignment: .bottom, spacing: 8) {
                            Menu {
                                Button("Model and usage", systemImage: "slider.horizontal.3") {
                                    composerFocused = false
                                    panel = .information
                                }
                                Button("Session activity", systemImage: "list.bullet.rectangle") {
                                    composerFocused = false
                                    panel = .activity
                                }
                            } label: {
                                Image(systemName: "plus").frame(width: 44, height: 44)
                            }.accessibilityLabel("Composer tools")
                            TextField("Message", text: $draft, axis: .vertical)
                                .focused($composerFocused)
                                .accessibilityIdentifier("chat-composer")
                                .lineLimit(1...6).textFieldStyle(.plain).padding(.vertical, 11)
                            ChatSendButton { Task { await send() } }
                                .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .padding(.horizontal, 4).padding(.vertical, 3)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 25, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 25).strokeBorder(.quaternary) }
                    } else {
                        Text(conversation.locked == true ? "This conversation is locked." : "Message sending is available for SDK and Codex sessions.").font(.footnote)
                    }
                }
                .padding(.horizontal).padding(.vertical, 6)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
        .navigationTitle(conversation.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button("Session information", systemImage: "info.circle") {
                    composerFocused = false
                    panel = .information
                }
                Button("Session activity", systemImage: "list.bullet.rectangle") {
                    composerFocused = false
                    panel = .activity
                }
                Button("Pinned messages", systemImage: "pin") {
                    composerFocused = false
                    panel = .pins
                }
                if conversation.locked != true {
                    Button("Fork conversation", systemImage: "arrow.triangle.branch") {
                        forkPoint = nil
                        confirmFork = true
                    }
                        .disabled(forking)
                }
            } label: { Label("Conversation actions", systemImage: "ellipsis.circle") }
        }
        .sheet(item: $panel, onDismiss: {
            if let target = pendingReveal {
                pendingReveal = nil
                actionError = nil
                restoringPosition = false
                revealID = target
            }
        }) { sheet in
            switch sheet {
            case .information:
                SessionInfoView(api: api, conversation: conversation, pins: pins, revealPin: revealPin,
                                sending: $sending, streamBusy: $streamBusy, compactPending: $compactPending)
            case .activity:
                NavigationStack {
                    SessionActivityView(api: api, conversation: conversation)
                        .toolbar { Button("Done") { panel = nil } }
                }
            case .pins:
                NavigationStack {
                    PinnedMessagesView(pins: pins, api: api, session: conversation.id, reveal: revealPin)
                        .toolbar { Button("Done") { panel = nil } }
                }
            }
        }
        .task { await pins.reload(api, session: conversation.id) }
        .confirmationDialog(forkPoint == nil ? "Fork conversation?" : "Fork through this message?",
                            isPresented: $confirmFork, titleVisibility: .visible) {
            Button("Create fork") {
                let boundary = forkPoint?.uuid
                Task {
                    guard !forking else { return }
                    forking = true
                    defer { forking = false }
                    do { openFork(try await api.fork(conversation.id, through: boundary)) }
                    catch { actionError = error.localizedDescription }
                }
            }
        } message: {
            if let forkPoint {
                Text("The new conversation will include history through this message: \(String(forkPoint.text.prefix(120)))")
            } else {
                Text("The new conversation will include the full history.")
            }
        }
        .task(id: generation) { await connect() }
    }

    private func revealPin(_ id: String) {
        pendingReveal = id
        panel = nil
    }

    @MainActor private func refreshHistory() async throws {
        let latest = try await api.history(conversation.id)
        let pages = try await history.catchUpPages(latest: latest) { cursor in
            try await api.history(conversation.id, before: cursor)
        }
        try Task.checkCancellation()
        for page in pages { history.receiveLatest(page) }
    }

    @MainActor private func connect() async {
        streamBusy = nil
        streamError = nil
        let restore = !history.loaded ? readingAnchor : nil
        do {
            try await refreshHistory()
            if let restore { restoringPosition = true; revealID = restore }
            let bytes = try await api.live(conversation.id)
            try await refreshHistory()
            for try await line in bytes.lines where line.hasPrefix("data:") {
                try Task.checkCancellation()
                let frame = try JSONDecoder().decode(ChatFrame.self, from: Data(line.dropFirst(5).utf8))
                if frame.type == "sdk_busy" {
                    streamBusy = frame.busy
                    if frame.busy == false { compactPending = false }
                }
                if frame.type == "jsonl" { history.append(frame.events ?? []) }
            }
            if !Task.isCancelled { streamError = "Live updates disconnected." }
        } catch {
            if !Task.isCancelled { streamError = error.localizedDescription }
        }
    }

    @MainActor private func older() async {
        guard !fetchingOlder, let cursor = history.before else { return }
        fetchingOlder = true
        defer { fetchingOlder = false }
        do {
            let page = try await api.history(conversation.id, before: cursor)
            try Task.checkCancellation()
            history.prepend(page, requested: cursor)
            actionError = nil
        } catch { actionError = error.localizedDescription }
    }

    @MainActor private func send() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        let message = draft
        do {
            try await api.send(message, to: conversation.id)
            if draft == message { draft = "" }
            actionError = nil
            followsLatest = true
            if streamError != nil { generation += 1 }
        } catch { actionError = error.localizedDescription }
    }
}

private struct ChatSendButton: View {
    let action: () -> Void

    var body: some View {
        if #available(iOS 26.0, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    private var button: some View {
        Button("Send", systemImage: "arrow.up", action: action)
            .accessibilityIdentifier("chat-send")
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .frame(minWidth: 44, minHeight: 44)
    }
}
