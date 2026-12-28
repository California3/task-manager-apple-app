import SwiftUI
import UniformTypeIdentifiers

enum SessionMenuPage: String, Identifiable {
    case keepRunning, runner, autoTitle, frequency, export, share, info
    var id: String { rawValue }
    var title: String {
        switch self {
        case .keepRunning: "Keep Running"
        case .runner: "Runner"
        case .autoTitle: "Auto-title"
        case .frequency: "Frequent send"
        case .export: "Export as Markdown"
        case .share: "Share read-only"
        case .info: "Session info"
        }
    }
}

private struct SessionMarkdownDocument: FileDocument {
    static let markdownType = UTType(filenameExtension: "md") ?? .plainText
    static var readableContentTypes: [UTType] { [markdownType, .plainText] }
    let text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let decoded = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        text = decoded
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { .init(regularFileWithContents: Data(text.utf8)) }
}

struct SessionMenuView: View {
    let api: TaskManagerAPI
    let session: Conversation
    let page: SessionMenuPage
    let changed: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: SessionMenuSnapshot?
    @State private var runners: [RunnerControls] = []
    @State private var chosenRunner = ""
    @State private var schedule: FrequentSendConfiguration?
    @State private var edit: FrequentSendEdit?
    @State private var intervalText = "10"
    @State private var loading = true
    @State private var writing = false
    @State private var needsReopen = false
    @State private var issue: String?
    @State private var notice: String?
    @State private var confirming = false
    @State private var exportDocument: SessionMarkdownDocument?
    @State private var exporting = false
    @State private var share: SessionSnapshotShare?
    @State private var shareCopied = false

    var body: some View {
        NavigationStack {
            Form {
                if let snapshot {
                    Section {
                        LabeledContent("Session", value: snapshot.displayTitle)
                    }
                    pageContent(snapshot)
                }
                if loading {
                    Section { ProgressView("Loading session…").frame(maxWidth: .infinity, alignment: .center) }
                }
                if let issue { Section { Text(verbatim: issue).foregroundStyle(.red).accessibilityIdentifier("session-menu-error") } }
                if let notice { Section { Text(verbatim: notice).foregroundStyle(.secondary).accessibilityIdentifier("session-menu-notice") } }
                if !loading && snapshot == nil && !needsReopen {
                    Button("Retry") { Task { await load() } }
                }
            }
            .navigationTitle(page.title)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(writing) }
            }
            .fileExporter(isPresented: $exporting, document: exportDocument,
                          contentType: SessionMarkdownDocument.markdownType, defaultFilename: exportFilename) { result in
                if case .failure(let error) = result { issue = error.localizedDescription }
                exportDocument = nil
            }
            .confirmationDialog(confirmTitle, isPresented: Binding(
                get: { page != .share && confirming },
                set: { if page != .share { confirming = $0 } }), titleVisibility: .visible) {
                Button(confirmAction, role: page == .runner ? .destructive : nil) {
                    Task { await perform() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: confirmationText)
            }
            // The iPad confirmation popover omits cancel. Sharing exposes an
            // immutable password-free snapshot, so always present an explicit
            // cancel and review pair rather than relying on outside dismissal.
            .alert(confirmTitle, isPresented: Binding(
                get: { page == .share && confirming },
                set: { if page == .share { confirming = $0 } })) {
                Button("Cancel", role: .cancel) {}
                Button("Create link", role: .destructive) { Task { await perform() } }
            } message: {
                Text(verbatim: confirmationText)
            }
            .task { await load() }
        }
        .interactiveDismissDisabled(writing)
    }

    @ViewBuilder private func pageContent(_ state: SessionMenuSnapshot) -> some View {
        switch page {
        case .keepRunning:
            Section {
                LabeledContent("Keep Running", value: state.keepRunning.map { $0 ? "On" : "Off" } ?? "Unavailable")
                Button(state.keepRunning == true ? "Turn off Keep Running" : "Turn on Keep Running") {
                    confirming = true
                }
                .disabled(writing || needsReopen || state.keepRunning == nil)
                .accessibilityIdentifier("session-keep-running-apply")
            } footer: {
                Text("When on, the server can restart this session if its runner stops. Explicit Stop session clears the setting.")
            }
        case .runner:
            Section {
                LabeledContent("Current runner", value: state.runner ?? "Unavailable")
                Picker("Next runner", selection: $chosenRunner) {
                    if !runners.contains(where: { $0.id == chosenRunner }) {
                        Text(state.runner ?? "Unavailable").tag(chosenRunner)
                    }
                    ForEach(runners) { item in Text(item.label ?? item.id).tag(item.id) }
                }
                .accessibilityIdentifier("session-menu-runner-picker")
                Button("Change runner") { confirming = true }
                    .disabled(writing || needsReopen || state.running || state.replying != false ||
                              state.keepRunning != false || chosenRunner == state.runner ||
                              !runners.contains(where: { $0.id == chosenRunner }))
                    .accessibilityIdentifier("session-menu-runner-apply")
            } footer: {
                Text(state.running ? "Stop this session first. The server will use the new runner on the next Resume." :
                        "Native runner switching supports SDK and Codex. Turn off Keep Running before changing the runner.")
            }
        case .autoTitle:
            Section {
                Button("Generate title", systemImage: "sparkles") { confirming = true }
                    .disabled(writing || needsReopen || state.titleLocked != false)
                    .accessibilityIdentifier("session-auto-title-apply")
                if state.titleLocked != false {
                    Text("Title is locked or unavailable. Review Keep this title in Rename chat.").font(.footnote)
                }
            } footer: {
                Text("The server uses the latest Timeline title if available; otherwise it may use the configured AI worker to generate one.")
            }
        case .frequency:
            if let edit {
                Section {
                    Toggle("Enabled", isOn: field(\.enabled, fallback: edit.enabled))
                        .accessibilityIdentifier("session-freq-enabled")
                    TextField("Interval (minutes)", text: $intervalText)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("session-freq-interval")
                    TextEditor(text: field(\.message, fallback: edit.message))
                        .frame(minHeight: 120)
                        .accessibilityLabel("Repeated message")
                        .accessibilityIdentifier("session-freq-message")
                    Toggle("Skip while replying", isOn: field(\.skipWhileReplying, fallback: edit.skipWhileReplying))
                    Toggle("Ignore past conversation", isOn: field(\.ignorePastConversation, fallback: edit.ignorePastConversation))
                } header: { Text("Schedule") } footer: {
                    Text("The server sends this message repeatedly even when the app is closed. The first send occurs after the full interval. Ignore past conversation requests a fresh context for these sends. Choose 1–1440 minutes.")
                }
                if let schedule {
                    Section("Server status") {
                        if let next = schedule.nextFireAt {
                            LabeledContent("Next send", value: Date(timeIntervalSince1970: next).formatted(date: .abbreviated, time: .shortened))
                        }
                        if let last = schedule.lastFiredAt {
                            LabeledContent("Last sent", value: Date(timeIntervalSince1970: last).formatted(date: .abbreviated, time: .shortened))
                        }
                        if !schedule.enabled { Text("Not scheduled").foregroundStyle(.secondary) }
                    }
                }
                Section {
                    Button("Save schedule") { confirming = true }
                        .disabled(writing || needsReopen || proposedSchedule?.valid != true ||
                                  proposedSchedule?.normalized == schedule.map(FrequentSendEdit.init))
                        .accessibilityIdentifier("session-freq-save")
                }
            }
        case .export:
            Section {
                Button("Save Markdown file", systemImage: "square.and.arrow.down") {
                    Task { await perform() }
                }
                .disabled(writing || needsReopen)
                .accessibilityIdentifier("session-markdown-export")
            } footer: {
                Text("Download the server's complete transcript as a Markdown document, including tool records where supported. It is not uploaded or sent elsewhere by this action.")
            }
        case .share:
            Section {
                if let share {
                    Text("Snapshot created").font(.headline)
                    Text(verbatim: share.url.absoluteString).textSelection(.enabled)
                        .font(.footnote)
                        .accessibilityIdentifier("session-share-url")
                    LabeledContent("Captured turns", value: String(share.turns))
                    Button(shareCopied ? "Copied" : "Copy link", systemImage: "document.on.document") {
                        UIPasteboard.general.string = share.url.absoluteString
                        shareCopied = true
                    }
                    .accessibilityIdentifier("session-share-copy")
                } else {
                    Button("Create read-only link", systemImage: "link") { confirming = true }
                        .disabled(writing || needsReopen || state.replying != false)
                        .accessibilityIdentifier("session-share-create")
                }
            } footer: {
                Text("This creates a frozen HTML copy of conversation history including messages, thinking and tool output. Anyone with the link who can reach the server may view it without a session password. This server does not provide a revoke or expiry control. Do not share sensitive material.")
            }
        case .info:
            Section("Identifiers") {
                infoRow("Task Manager session ID", state.id)
                infoRow(state.runner == "codex" ? "Codex thread ID" : "Runner session ID", state.claudeSessionId)
                infoRow("Runner", state.runner)
                infoRow("Workspace directory", state.workspaceDir)
                infoRow("Resume command", resumeCommand(state))
                infoRow("Session URL", sessionURL(state.id)?.absoluteString)
            }
        }
        if writing { ProgressView("Working…").frame(maxWidth: .infinity, alignment: .center) }
    }

    private func field<T>(_ key: WritableKeyPath<FrequentSendEdit, T>, fallback: T) -> Binding<T> {
        Binding(get: { edit?[keyPath: key] ?? fallback },
                set: { value in edit?[keyPath: key] = value })
    }

    private var proposedSchedule: FrequentSendEdit? {
        guard var draft = edit, let minutes = Int(intervalText), (1...1440).contains(minutes) else { return nil }
        draft.intervalSeconds = minutes * 60
        return draft
    }

    private func infoRow(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value.flatMap { $0.isEmpty ? nil : $0 } ?? "Unavailable")
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private func resumeCommand(_ state: SessionMenuSnapshot) -> String? {
        guard let cwd = state.workspaceDir, let id = state.claudeSessionId, !cwd.isEmpty, !id.isEmpty else { return nil }
        switch state.runner {
        case "codex": return "cd \(quote(cwd)) && codex exec resume \(quote(id))"
        case "sdk", "claude": return "cd \(quote(cwd)) && claude --resume \(quote(id))"
        default: return nil
        }
    }
    private func sessionURL(_ sid: String) -> URL? {
        guard api.executorProxy == nil, var parts = URLComponents(url: api.baseURL, resolvingAgainstBaseURL: false),
              let encoded = sid.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) else { return nil }
        if !parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath += "/" }
        parts.percentEncodedFragment = "tab=claudes&claude=\(encoded)"
        return parts.url
    }
    private var exportFilename: String {
        let title = snapshot?.displayTitle ?? session.displayTitle
        let safe = title.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
        let slug = String(String.UnicodeScalarView(safe).prefix(60))
        let suffix = String(session.id.filter { $0.isLetter || $0.isNumber }.prefix(8))
        return (slug.isEmpty ? "Session" : slug) + "-" + suffix + ".md"
    }

    private var confirmTitle: String { "\(page.title)?" }
    private var confirmAction: String {
        switch page {
        case .share: "Create link"
        case .frequency: "Confirm schedule"
        case .runner: "Confirm runner change"
        case .keepRunning: "Confirm"
        case .autoTitle: "Confirm title generation"
        default: "Confirm"
        }
    }
    private var confirmationText: String {
        let title = snapshot?.displayTitle ?? session.displayTitle
        switch page {
        case .share: return "Create an unauthenticated frozen snapshot of “\(title)” including conversation text, thinking and tool output? A link holder can view it. This server has no revoke or expiry control."
        case .frequency:
            if let next = proposedSchedule, next.enabled {
                return "Send the displayed message to “\(title)” every \(next.intervalSeconds / 60) minutes, including while this app is closed?"
            }
            return "Disable recurring messages for “\(title)”?"
        case .runner: return "Change “\(title)” to \(chosenRunner) on its next Resume? Its previous history remains; the runner may start a different thread."
        case .keepRunning: return snapshot?.keepRunning == true ? "Stop the server watchdog from restarting “\(title)”?" : "Allow the server watchdog to start or restart “\(title)”, including while the app is closed?"
        case .autoTitle: return "Ask the server to regenerate the title of “\(title)”? It may use an AI model."
        default: return ""
        }
    }
    @MainActor private func load() async {
        loading = true
        issue = nil
        defer { loading = false }
        do {
            let value = try await api.liveSessionMenu(session.id)
            guard value.id == session.id else { throw SessionMenuIssue.changed }
            if page == .frequency {
                let config = try await api.sessionFrequentSend(session.id)
                schedule = config
                edit = .init(config)
                intervalText = String(max(1, min(1440, config.intervalSeconds / 60)))
            } else if page == .runner {
                runners = try await api.sessionMenuRunners(session.id)
                chosenRunner = value.runner ?? ""
            }
            snapshot = value
        } catch { issue = error.localizedDescription }
    }
    @MainActor private func perform() async {
        guard let state = snapshot, !writing, !needsReopen else { return }
        writing = true
        issue = nil
        notice = nil
        defer { writing = false }
        do {
            switch page {
            case .keepRunning:
                guard let old = state.keepRunning else { throw SessionMenuIssue.unavailable }
                snapshot = try await api.setSessionKeepRunning(!old, expected: state)
                notice = "Keep Running updated."
                changed(false)
            case .runner:
                snapshot = try await api.changeSessionRunner(chosenRunner, expected: state)
                notice = "Runner saved for the next Resume."
                changed(true)
                dismiss()
            case .autoTitle:
                snapshot = try await api.generateSessionTitle(expected: state)
                notice = "Title updated."
                changed(false)
            case .frequency:
                guard let schedule, let proposedSchedule else { throw SessionMenuIssue.invalidSchedule }
                let saved = try await api.saveSessionFrequentSend(proposedSchedule, previous: schedule, expected: state)
                self.schedule = saved
                edit = .init(saved)
                intervalText = String(saved.intervalSeconds / 60)
                snapshot = try await api.liveSessionMenu(state.id)
                notice = "Schedule saved."
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                changed(false)
            case .export:
                exportDocument = .init(text: try await api.exportSessionMarkdown(expected: state))
                exporting = true
            case .share:
                share = try await api.createSessionReadOnlyShare(expected: state)
            case .info: break
            }
        } catch {
            issue = error.localizedDescription
            if case SessionMenuIssue.uncertain = error { needsReopen = true; changed(false) }
            if case SessionMenuIssue.changed = error { needsReopen = true }
        }
    }
}

/// Existing native Settings/usage screen also serves as the Insights entry.
/// These read-only diagnostics never resume a paused session or expose MCP
/// configuration, input payloads or credentials.
struct SessionDiagnosticsSection: View {
    let api: TaskManagerAPI
    let session: Conversation
    var active: Bool
    @State private var tasks: [SessionDiagnosticTask]?
    @State private var mcp: [SessionDiagnosticMCP]?
    @State private var error = false
    @State private var loading = false
    @State private var stoppingTask: SessionDiagnosticTask?
    @State private var mutating = false
    @State private var operationError: String?

    var body: some View {
        Section("Runner diagnostics") {
            if !active { Text("Resume this session to view live diagnostics.").foregroundStyle(.secondary) }
            else if loading { ProgressView("Loading diagnostics…").frame(maxWidth: .infinity) }
            else {
                if error { Text("Live diagnostics unavailable.").foregroundStyle(.secondary) }
                if let tasks {
                    Text("Native tasks").font(.headline)
                    if tasks.isEmpty { Text("No native tasks").foregroundStyle(.secondary) }
                    ForEach(Array(tasks.prefix(100))) { task in
                        VStack(alignment: .leading) {
                            LabeledContent(task.label, value: task.status ?? "Unknown")
                            if task.status == "running", task.taskType != "codex-collab" {
                                Button("Stop task", role: .destructive) { stoppingTask = task }
                                    .disabled(mutating)
                            }
                        }
                    }
                }
                if let mcp {
                    Text("MCP servers").font(.headline)
                    if mcp.isEmpty { Text("No MCP servers").foregroundStyle(.secondary) }
                    ForEach(Array(mcp.prefix(100))) { server in
                        LabeledContent(server.name, value: server.status ?? "Unknown")
                    }
                }
                if let operationError { Text(verbatim: operationError).foregroundStyle(.secondary) }
                if !loading { Button("Refresh diagnostics") { Task { await refresh() } }.disabled(mutating) }
            }
        }
        .confirmationDialog("Stop native task?", isPresented: Binding(
            get: { stoppingTask != nil }, set: { if !$0 { stoppingTask = nil } }),
            titleVisibility: .visible, presenting: stoppingTask) { task in
                Button("Stop task", role: .destructive) { Task { await stop(task) } }
        } message: { task in Text("Stop “\(task.label)” in “\(session.displayTitle)”?") }
        .task(id: active) {
            if active { await refresh() }
            else { tasks = nil; mcp = nil }
        }
    }
    @MainActor private func stop(_ task: SessionDiagnosticTask) async {
        guard active, !mutating else { return }
        mutating = true; operationError = nil
        defer { mutating = false }
        do {
            try await api.stopSessionDiagnosticTask(task, in: session.id)
            try? await Task.sleep(for: .milliseconds(500))
            await refresh()
            operationError = "Stop requested. Check the latest task status."
        } catch {
            operationError = error.localizedDescription
            await refresh()
        }
    }
    @MainActor private func refresh() async {
        guard active, !loading else { return }
        loading = true; error = false
        defer { loading = false }
        do {
            let values = try await api.sessionDiagnostics(session.id)
            tasks = values.0; mcp = values.1
            error = tasks == nil && mcp == nil
        } catch { tasks = nil; mcp = nil; self.error = true }
    }
}
