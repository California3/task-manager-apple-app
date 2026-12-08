import SwiftUI

private enum ActivityRows<Item> {
    case loading, ready([Item]), unsupported, failed(String)
}

struct SessionActivityView: View {
    let api: TaskManagerAPI
    let conversation: Conversation
    @State private var workers = ActivityRows<SessionWorker>.loading
    @State private var background = ActivityRows<WorkItem>.loading
    @State private var native = ActivityRows<AgentTask>.loading
    @State private var revision = UUID()

    var body: some View {
        List {
            section("Subagents", workers, empty: "No recent subagents") { worker in
                NavigationLink {
                    List {
                        LabeledContent("Status", value: worker.status)
                        if let runner = worker.runner { LabeledContent("Runner", value: runner) }
                        detail("Prompt preview", worker.promptPreview)
                        detail("Result", worker.finalSummary)
                        detail("Error", worker.error)
                    }.navigationTitle(worker.displayTitle)
                } label: { row(worker.displayTitle, worker.status) }
            }
            section("Background tasks", background, empty: "No linked background tasks") { item in
                NavigationLink {
                    WorkDetail(summary: item, api: api, initialLogs: [], parentSession: conversation.id)
                } label: { row(item.title, item.statusLabel) }
            }
            section("Native tasks", native, empty: "No native tasks") { task in
                NavigationLink {
                    NativeTaskView(api: api, session: conversation.id, task: task)
                } label: { row(task.displayTitle, task.status ?? "Unknown") }
            }
        }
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
            Section(title) { Text(verbatim: value).textSelection(.enabled) }
        }
    }

    private func section<Item: Identifiable, Row: View>(
        _ title: String, _ rows: ActivityRows<Item>, empty: String,
        @ViewBuilder content: @escaping (Item) -> Row
    ) -> some View {
        Section(title) {
            switch rows {
            case .loading: ProgressView()
            case .failed(let message): Text(message).foregroundStyle(.secondary)
            case .unsupported: Text("Unavailable for this runner").foregroundStyle(.secondary)
            case .ready(let items):
                if items.isEmpty { Text(empty).foregroundStyle(.secondary) }
                ForEach(items, content: content)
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
    @State private var output: NativeTaskOutput?
    @State private var error: String?

    var body: some View {
        List {
            LabeledContent("Status", value: task.status ?? "Unknown")
            if let kind = task.taskType { LabeledContent("Type", value: kind) }
            if let uses = task.usage?.toolUses { LabeledContent("Tool calls", value: uses.formatted()) }
            Section("Captured output") {
                if let output {
                    if output.truncated { Text("Showing partial output").font(.caption) }
                    if output.content.isEmpty { Text("Output is empty").foregroundStyle(.secondary) }
                    else { Text(verbatim: output.content).font(.body.monospaced()).textSelection(.enabled) }
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                } else if task.hasOutput { ProgressView("Loading output") }
                else { Text("No output recorded").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(task.displayTitle)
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
