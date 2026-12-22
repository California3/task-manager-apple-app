import SwiftUI

private enum ActivityRows<Item> {
    case loading, ready([Item]), unsupported, failed(String)
}

struct SessionActivityView: View {
    let api: TaskManagerAPI
    let conversation: Conversation
    let onOpenWorker: (SessionWorker) -> Void
    @State private var workers = ActivityRows<SessionWorker>.loading
    @State private var background = ActivityRows<WorkItem>.loading
    @State private var native = ActivityRows<AgentTask>.loading
    @State private var revision = UUID()

    var body: some View {
        List {
            section("Subagents", workers, empty: "No recent subagents", status: { $0.status }) { worker in
                Button { onOpenWorker(worker) } label: {
                    HStack {
                        row(worker.displayTitle, worker.status)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            section("Background tasks", background, empty: "No linked background tasks", status: { $0.status }) { item in
                NavigationLink {
                    WorkDetail(summary: item, api: api, initialLogs: [], parentSession: conversation.id)
                } label: { row(item.title, item.statusLabel) }
            }
            section("Native tasks", native, empty: "No native tasks", status: { $0.status }) { task in
                NavigationLink {
                    NativeTaskView(api: api, session: conversation.id, task: task)
                } label: { row(task.displayTitle, task.status ?? "Unknown") }
            }
        }
        .widePageRail(.directory)
        .navigationTitle("Session activity")
        .task { await refresh() }
        .refreshable { await refresh() }
        .toolbar {
            Button("Refresh activity", systemImage: "arrow.clockwise") { Task { await refresh() } }
        }
    }

    private func row(_ title: String, _ status: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
            Text(verbatim: status).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func detail(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            Section(title) { ChatMarkdown(source: value).equatable() }
        }
    }

    private func section<Item: Identifiable, Row: View>(
        _ title: String, _ rows: ActivityRows<Item>, empty: String, status: (Item) -> String?,
        @ViewBuilder content: @escaping (Item) -> Row
    ) -> some View {
        Section(title) {
            switch rows {
            case .loading: ProgressView()
            case .failed(let message): Text(message).foregroundStyle(.secondary)
            case .unsupported: Text("Unavailable for this runner").foregroundStyle(.secondary)
            case .ready(let items):
                if items.isEmpty { Text(empty).foregroundStyle(.secondary) }
                ForEach(WorkerActivityOrder.runningFirst(items, status: status), content: content)
            }
        }
    }

    @MainActor private func refresh() async {
        let request = UUID()
        revision = request
        async let first: Void = read($workers, request) { try await api.subagents(conversation.id) }
        async let second: Void = read($background, request) { try await api.backgroundTasks(conversation.id) }
        async let third: Void = read($native, request) {
            guard let runner = conversation.runner, try await api.controls(for: runner).supports("tasks") else { return nil }
            return try await api.nativeTasks(conversation.id)
        }
        _ = await (first, second, third)
    }

    @MainActor private func read<Item>(_ destination: Binding<ActivityRows<Item>>, _ request: UUID,
                                      fetch: () async throws -> [Item]?) async {
        let result: ActivityRows<Item>
        do { result = try await fetch().map(ActivityRows.ready) ?? .unsupported }
        catch { result = .failed(error.localizedDescription) }
        guard !Task.isCancelled, revision == request else { return }
        destination.wrappedValue = result
    }
}

private struct NativeTaskView: View {
    let api: TaskManagerAPI
    let session: String
    let task: AgentTask
    @Environment(\.workspacePanePalette) private var palette
    @State private var output: NativeTaskOutput?
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Text(verbatim: task.displayTitle)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("native-task-detail-title")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            Section {
                LabeledContent("Status", value: task.status ?? "Unknown")
                    .accessibilityIdentifier("native-task-detail-status")
                if let kind = task.taskType { LabeledContent("Type", value: kind) }
                if let uses = task.usage?.toolUses { LabeledContent("Tool calls", value: uses.formatted()) }
            }
            Section("Captured output") {
                if let output {
                    if output.truncated { Text("Showing partial output").font(.caption) }
                    if output.content.isEmpty { Text("Output is empty").foregroundStyle(.secondary) }
                    else { ChatMarkdown(source: output.content).equatable() }
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                } else if task.hasOutput { ProgressView("Loading output") }
                else { Text("No output recorded").foregroundStyle(.secondary) }
            }
        }
        .listStyle(.insetGrouped)
        .widePageRail(.reading, paneOwnsBackground: true)
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle("Native Task")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    @MainActor private func load() async {
        guard task.hasOutput else { return }
        do {
            let result = try await api.taskOutput(task.taskId, session: session)
            try Task.checkCancellation()
            output = result
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            output = nil
            self.error = error.localizedDescription
        }
    }
}


struct MessageForkRoute: Identifiable, Hashable {
    enum Mode: Hashable { case ask, subagent }
    let mode: Mode
    let messageID: String
    let preview: String
    var existingWorker: SessionWorker? = nil
    let id = UUID()
    var title: String { mode == .ask ? "Fork to Ask" : "Fork as subagent" }
}

/// Opening a branch only reads its transcript and status. Mutations are explicit
/// and scoped to the parent and worker through the worker control endpoints.
struct MessageForkView: View {
    let api: TaskManagerAPI
    let parent: Conversation
    let route: MessageForkRoute
    let hingeClosed: Bool?
    let onReturnToActivity: (() -> Void)?
    let onSpawn: () -> Void
    @State private var worker: SessionWorker?
    @State private var prompt = ""
    @State private var posting = false
    @State private var messageError: String?
    @State private var needsLocalExecutor = false
    @State private var confirmsLocalExecutor = false
    @State private var workerError: String?
    @State private var mutation = UUID()
    @State private var history = ConversationHistory()
    @State private var fetchingOlder = false
    @State private var fetchingLatest = false
    @State private var nearBottom = true
    @State private var scrollRequest: ScrollRequest?
    @State private var historyScope: String?

    private struct ScrollRequest: Equatable {
        let id: String
        let bottom: Bool
        private let revision = UUID()
    }

    private static let transcriptEnd = "worker-transcript-end"
    private var turns: [ChatEvent] { history.turns }
    @FocusState private var composing: Bool
    @State private var confirmsInterruption = false
    @Environment(\.workspacePanePalette) private var palette
    @State private var selectedTab = WorkerTab.chat

    private enum WorkerTab: String, CaseIterable {
        case chat = "Chat", model = "Model", info = "Info"
    }

    init(api: TaskManagerAPI, parent: Conversation, route: MessageForkRoute,
         hingeClosed: Bool?, onReturnToActivity: (() -> Void)? = nil, onSpawn: @escaping () -> Void) {
        self.api = api
        self.parent = parent
        self.route = route
        self.hingeClosed = hingeClosed
        self.onReturnToActivity = onReturnToActivity
        self.onSpawn = onSpawn
        _worker = State(initialValue: route.existingWorker)
        _needsLocalExecutor = State(initialValue: route.existingWorker == nil && !(parent.subagentExecutorPref ?? "").isEmpty)
    }

    private var readyToSend: Bool {
        !posting && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (worker == nil ? !needsLocalExecutor : worker?.acceptsFollowUp == true)
    }

    var body: some View {
        Group {
            if let worker { workerWorkspace(worker) }
            else { forkSetup }
        }
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle(worker == nil ? route.title : "Subagent")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(onReturnToActivity != nil)
        .toolbar {
            if let onReturnToActivity {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Session activity", systemImage: "chevron.left", action: onReturnToActivity)
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("worker-back-to-activity")
                }
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .confirmationDialog("Terminate this subagent?", isPresented: $confirmsInterruption, titleVisibility: .visible) {
            Button("Terminate", role: .destructive) { Task { await manage(.interrupt) } }
        }
        .confirmationDialog("Use Local for future subagents?", isPresented: $confirmsLocalExecutor, titleVisibility: .visible) {
            Button("Use Local") { Task { await selectLocalExecutor() } }
        } message: {
            Text("The server requires a local executor for message forks. This changes the session’s default for future subagents, not existing workers.")
        }
        .task(id: worker?.id) {
            guard let id = worker?.id else { return }
            while !Task.isCancelled {
                await refresh(workerID: id)
                let isActive = worker.map { $0.canManageRunning || ["pending", "redirecting", "controlled"].contains($0.status) } ?? false
                do { try await Task.sleep(for: .seconds(isActive ? 2 : 5)) } catch { return }
            }
        }
    }

    private var forkSetup: some View {
        List {
            Section("Fork point") {
                if !route.preview.isEmpty { Text(route.preview).lineLimit(4) }
                Text(route.mode == .ask
                     ? "Ask against the conversation up to this message. The answer stays here."
                     : "Start a worker with the conversation up to this message. Its result returns to the original chat.")
                    .foregroundStyle(.secondary)
            }
            if needsLocalExecutor {
                Section {
                    Label("This session uses a remote subagent executor. Message forks require Local.", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                    Button("Use Local executor", systemImage: "desktopcomputer") { confirmsLocalExecutor = true }
                        .disabled(posting)
                        .accessibilityIdentifier("message-fork-use-local")
                }
            }
            Section(route.mode == .ask ? "Question" : "Task") { promptEditor }
        }
        .widePageRail(.reading)
        .workspacePaneCanvas(palette.grouped)
        .pagePrimaryAction(route.mode == .ask ? "Ask" : "Start subagent", icon: "arrow.up",
                           identifier: "message-fork-send", enabled: readyToSend, hingeClosed: hingeClosed) {
            Task { await sendPrompt() }
        }
    }

    private func modelName(_ worker: SessionWorker) -> String? {
        worker.model.flatMap { $0.isEmpty ? nil : $0 } ?? turns.reversed().compactMap(\.model).first { !$0.isEmpty }
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "running", "pending", "redirecting", "controlled": .accentColor
        case "done", "completed", "success": .green
        case "failed", "interrupted": .red
        case "waiting": .orange
        default: .secondary
        }
    }

    private func workerWorkspace(_ worker: SessionWorker) -> some View {
        VStack(spacing: 0) {
            workerHeader(worker)
            Divider()
            ZStack {
                // Keep the transcript alive behind the other tabs, including its reading position.
                ScrollViewReader { proxy in
                    workerTranscript(worker)
                        .onChange(of: scrollRequest) { _, request in
                            guard let request else { return }
                            proxy.scrollTo(request.id, anchor: request.bottom ? .bottom : .top)
                        }
                }
                .opacity(selectedTab == .chat ? 1 : 0)
                .allowsHitTesting(selectedTab == .chat)
                .accessibilityHidden(selectedTab != .chat)
                if selectedTab == .model { workerModel(worker) }
                if selectedTab == .info { workerInfo(worker) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selectedTab == .chat { workerComposer(worker) }
        }
        .onChange(of: selectedTab) { _, _ in composing = false }
        .refreshable { await refresh(workerID: worker.id) }
    }

    private func workerHeader(_ worker: SessionWorker) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(worker.displayTitle)
                .font(.title2.weight(.semibold))
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 9) {
                    statusBadge(worker)
                    workerIdentity(worker)
                    Spacer(minLength: 10)
                    workerMetrics(worker)
                }
                VStack(alignment: .leading, spacing: 6) {
                    statusBadge(worker)
                    workerIdentity(worker)
                    workerMetrics(worker)
                }
            }
            Picker("Subagent view", selection: $selectedTab) {
                ForEach(WorkerTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("worker-workspace-tabs")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func statusBadge(_ worker: SessionWorker) -> some View {
        let tint = statusColor(worker.status)
        return Label(worker.status.capitalized, systemImage: "circle.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.10), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }

    private func workerIdentity(_ worker: SessionWorker) -> some View {
        Text([worker.runner, modelName(worker)].compactMap { $0 }.joined(separator: " · "))
            .font(.subheadline).foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private func workerMetrics(_ worker: SessionWorker) -> some View {
        HStack(spacing: 8) {
            if ["running", "pending", "redirecting", "controlled"].contains(worker.status),
               let spawnAt = worker.spawnAt, spawnAt > 0, spawnAt < Date.distantFuture.timeIntervalSince1970 {
                Text(timerInterval: Date(timeIntervalSince1970: spawnAt)...Date.distantFuture,
                     countsDown: false)
            } else if let seconds = worker.durationMs.map({ $0 / 1000 }) ?? worker.elapsedSecs, seconds >= 0 {
                Text(Duration.seconds(seconds), format: .units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2))
            }
            if let cost = worker.costUsd { Text(cost, format: .currency(code: "USD").precision(.fractionLength(3))) }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func workerModel(_ worker: SessionWorker) -> some View {
        List {
            Section("Current model") {
                LabeledContent("Runner", value: worker.runner ?? "Unknown")
                LabeledContent("Model", value: modelName(worker) ?? "Not reported")
                    .accessibilityIdentifier("worker-current-model")
            }
            Section {
                Text("Changing a subagent’s model is not available in this app yet.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .widePageRail(.reading)
        .workspacePaneCanvas(palette.grouped)
    }

    private func workerInfo(_ worker: SessionWorker) -> some View {
        List {
            Section("Worker") {
                LabeledContent("Status", value: worker.status.capitalized)
                if let runner = worker.runner { LabeledContent("Runner", value: runner) }
                if let type = worker.type { LabeledContent("Type", value: type.capitalized) }
                if let workerError { Text(workerError).font(.footnote).foregroundStyle(.secondary) }
                if let messageError { Text(messageError).font(.footnote).foregroundStyle(.red) }
            }
            workerControls(worker)
            if let preview = worker.promptPreview, !preview.isEmpty {
                Section("Prompt preview") { ChatMarkdown(source: preview).equatable() }
            }
            if let summary = worker.finalSummary, !summary.isEmpty {
                Section("Result") { ChatMarkdown(source: summary).equatable() }
            }
            if let error = worker.error, !error.isEmpty {
                Section("Worker error") { Text(error).foregroundStyle(.secondary) }
            }
        }
        .widePageRail(.reading)
        .workspacePaneCanvas(palette.grouped)
    }

    @ViewBuilder private func workerControls(_ worker: SessionWorker) -> some View {
        if worker.canManageRunning || worker.status == "controlled" {
            Section("Worker controls") {
                if worker.canManageRunning {
                    if worker.supportsLiveIntervention {
                        Button("Take over", systemImage: "hand.raised") { Task { await manage(.takeControl) } }
                        Button("Redirect using draft", systemImage: "arrow.triangle.branch") { Task { await manage(.redirect) } }
                            .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Button("Terminate", systemImage: "stop.circle", role: .destructive) { confirmsInterruption = true }
                } else {
                    Button("Return control", systemImage: "arrow.uturn.backward") { Task { await manage(.returnControl) } }
                }
            }
            .disabled(posting)
        }
    }

    private func workerTranscript(_ worker: SessionWorker) -> some View {
        List {
            if turns.isEmpty, let preview = worker.promptPreview, !preview.isEmpty {
                Section("Prompt preview") { ChatMarkdown(source: preview).equatable() }
            }
            if turns.isEmpty, let summary = worker.finalSummary, !summary.isEmpty {
                Section("Result") { ChatMarkdown(source: summary).equatable() }
            }
            if let workerError { Text(workerError).font(.footnote).foregroundStyle(.secondary) }
            if turns.isEmpty, let error = worker.error, !error.isEmpty {
                Section("Worker error") { Text(error).foregroundStyle(.secondary) }
            }
            if history.before != nil {
                Button("Load earlier messages", systemImage: "arrow.up") { Task { await loadOlder() } }
                    .accessibilityIdentifier("worker-load-older")
                    .disabled(fetchingOlder)
            }
            ForEach(turns) { turn in
                workerTranscriptRow(turn)
                    .id(turn.id)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            Color.clear.frame(height: 1)
                .id(Self.transcriptEnd)
                .accessibilityHidden(true)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY >= geometry.contentSize.height - 32
        } action: { _, isNearBottom in
            nearBottom = isNearBottom
        }
        .overlay(alignment: .bottomTrailing) {
            if worker != nil, !turns.isEmpty, !nearBottom {
                Button("Jump to latest", systemImage: "arrow.down") { scrollToLatest() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .modifier(WorkspaceNoticeSurface(radius: 22, raised: true, interactive: true))
                    .padding(.trailing, 12)
                    .padding(.bottom, 6)
                    .accessibilityIdentifier("worker-jump-latest")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .widePageRail(.reading)
        .workspacePaneCanvas(palette.grouped)
    }

    @ViewBuilder private func workerComposer(_ worker: SessionWorker) -> some View {
        let canRedirect = worker.supportsLiveIntervention && worker.canManageRunning
        if worker.acceptsFollowUp || canRedirect || messageError != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let messageError {
                    Label(messageError, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if worker.acceptsFollowUp || canRedirect {
                    HStack(alignment: .bottom, spacing: 4) {
                        TextField(worker.acceptsFollowUp ? "Message this subagent" : "Draft a redirect",
                                  text: $prompt, axis: .vertical)
                            .lineLimit(1...4)
                            .focused($composing)
                            .frame(minHeight: 44, alignment: .center)
                            .padding(.leading, 14)
                            .accessibilityIdentifier("message-fork-prompt")
                        if posting {
                            ProgressView()
                                .frame(width: 44, height: 44)
                                .accessibilityLabel("Sending")
                        } else if worker.acceptsFollowUp {
                            Button {
                                Task { await sendPrompt() }
                            } label: {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(readyToSend ? Color.white : Color.secondary)
                                    .frame(width: 31, height: 31)
                                    .background(readyToSend ? Color.accentColor : Color.secondary.opacity(0.10), in: Circle())
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Send follow-up")
                            .accessibilityIdentifier("message-fork-send")
                            .disabled(!readyToSend)
                        }
                    }
                    .padding(4)
                    .background { ChatComposerSurface() }
                    if !worker.acceptsFollowUp && canRedirect {
                        Text("Use Info → Redirect using draft to steer this running subagent.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 8)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, composing && !ProcessInfo.processInfo.isiOSAppOnMac ? 6 : 12)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func workerTranscriptRow(_ turn: ChatEvent) -> some View {
        if turn.hasToolCalls || turn.hasThinking {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(turn.assistantParts.enumerated()), id: \.offset) { _, part in
                    switch part {
                    case .tool(let call):
                        workerTool(call)
                    case .thinking(let text):
                        ChatThinkingRecord(text: text)
                    case .text(let text):
                        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ChatBubble(turn: ChatEvent(id: turn.id, uuid: turn.uuid, timestamp: turn.timestamp,
                                                       role: turn.role, text: text, model: turn.model),
                                       pinned: false, highlighted: false)
                        }
                    }
                }
            }
        } else {
            ChatBubble(turn: turn, pinned: false, highlighted: false)
        }
    }

    @ViewBuilder private func workerTool(_ call: ChatToolCall) -> some View {
        let result = history.toolResults[call.id]
        // Archived tool calls do not attest to a pending request. Never send
        // an answer via the parent session, or open a stream just to check.
        if call.name == "AskUserQuestion", let input = call.input,
           let json = try? JSONEncoder().encode(input) {
            AskUserQuestionCard(toolUseID: call.id, inputJSON: json, pending: false, result: result?.text) { _ in
                throw CancellationError()
            }
        } else if call.name == "ExitPlanMode" {
            ChatPermissionDecisionCard(call: call, pending: false, result: result) { _, _, _ in
                throw CancellationError()
            }
        } else {
            ChatToolRecordView(call: call, result: result, sessionBusy: worker?.canManageRunning == true)
        }
    }

    @ViewBuilder private var promptEditor: some View {
        TextField(worker == nil ? (route.mode == .ask ? "Ask a question" : "Describe the task") : "Message this subagent",
                  text: $prompt, axis: .vertical)
            .lineLimit(worker == nil ? 3...6 : 1...4)
            .focused($composing)
            .accessibilityIdentifier("message-fork-prompt")
        if posting { ProgressView() }
        if let messageError { Text(messageError).font(.footnote).foregroundStyle(.red) }
    }

    @MainActor private func sendPrompt() async {
        guard readyToSend else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        mutation = UUID()
        posting = true
        composing = false
        messageError = nil
        defer { posting = false }
        do {
            if let worker {
                let body = route.mode == .ask ? ComposerMode.ask.encode(text) : text
                self.worker = try await api.sendToMessageFork(body, in: parent.id, workerID: worker.id)
            } else {
                worker = try await api.spawnMessageFork(parent.id, through: route.messageID, prompt: text, ask: route.mode == .ask)
                onSpawn()
            }
            if prompt.trimmingCharacters(in: .whitespacesAndNewlines) == text { prompt = "" }
            scrollToLatest()
        } catch TaskManagerAPI.Failure.messageForkRequiresLocalExecutor {
            needsLocalExecutor = true
            messageError = TaskManagerAPI.Failure.messageForkRequiresLocalExecutor.localizedDescription
        } catch { messageError = error.localizedDescription }
    }

    @MainActor private func selectLocalExecutor() async {
        guard worker == nil, needsLocalExecutor, !posting else { return }
        posting = true
        defer { posting = false }
        do {
            try await api.selectLocalExecutorForMessageFork(parent.id)
            needsLocalExecutor = false
            messageError = nil
        } catch { messageError = error.localizedDescription }
    }

    @MainActor private func manage(_ action: TaskManagerAPI.WorkerAction) async {
        guard !posting, let worker else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if action == .redirect && text.isEmpty { return }
        mutation = UUID()
        posting = true
        messageError = nil
        defer { posting = false }
        do {
            self.worker = try await api.manageWorker(action, in: parent.id, workerID: worker.id,
                                                     text: action == .redirect ? text : nil)
            if action == .redirect && prompt.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                prompt = ""
            }
            onSpawn()
        } catch { messageError = error.localizedDescription }
    }

    private func localTranscriptSID(for worker: SessionWorker?) -> String? {
        guard let worker, (worker.executorId ?? "").isEmpty, let sid = worker.workerSid,
              !sid.isEmpty, sid != parent.id else { return nil }
        return sid
    }

    @MainActor private func scrollToLatest() {
        nearBottom = true
        scrollRequest = ScrollRequest(id: Self.transcriptEnd, bottom: true)
    }

    @MainActor private func loadOlder() async {
        guard !fetchingOlder, let cursor = history.before,
              let sid = localTranscriptSID(for: worker), sid == historyScope else { return }
        fetchingOlder = true
        let anchor = turns.first?.id
        let visibleIDs = Set(turns.map(\.id))
        defer { fetchingOlder = false }
        do {
            let first = try await api.history(sid, before: cursor)
            let page = try await first.throughVisibleRow(before: cursor, excluding: visibleIDs) {
                try await api.history(sid, before: $0)
            }
            try Task.checkCancellation()
            guard sid == historyScope, sid == localTranscriptSID(for: worker) else { return }
            history.prepend(page, requested: cursor)
            if let anchor { scrollRequest = ScrollRequest(id: anchor, bottom: false) }
            else if !turns.isEmpty { scrollToLatest() }
        } catch {
            guard !Task.isCancelled else { return }
            workerError = "Could not load earlier messages: " + error.localizedDescription
        }
    }

    @MainActor private func refresh(workerID: Int) async {
        guard !posting, !fetchingLatest, worker?.id == workerID else { return }
        fetchingLatest = true
        defer { fetchingLatest = false }
        let revision = mutation
        do {
            let latest = try await api.subagents(parent.id).first(where: { $0.id == workerID })
            try Task.checkCancellation()
            guard !posting, mutation == revision, worker?.id == workerID else { return }
            if let latest { worker = latest }
            if let sid = localTranscriptSID(for: worker) {
                if historyScope != sid {
                    historyScope = sid
                    history = ConversationHistory()
                }
                let first = try await api.history(sid)
                let page = history.loaded ? first : try await first.throughVisibleRow { try await api.history(sid, before: $0) }
                try Task.checkCancellation()
                guard !posting, mutation == revision, worker?.id == workerID,
                      sid == localTranscriptSID(for: worker) else { return }
                let initial = history.turns.isEmpty
                let oldTail = history.turns.last
                let wasFollowing = nearBottom && !fetchingOlder
                history.receiveLatest(page)
                if !history.turns.isEmpty, initial || (wasFollowing && history.turns.last != oldTail) {
                    scrollToLatest()
                }
            }
            workerError = nil
        } catch {
            if !Task.isCancelled, mutation == revision { workerError = error.localizedDescription }
        }
    }
}
