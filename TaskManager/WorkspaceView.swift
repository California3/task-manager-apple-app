import SwiftUI

struct WorkspaceView: View {
    let api: TaskManagerAPI?
    let openSettings: () -> Void

    @State private var kind: WorkItem.Kind = .tasks
    @State private var query = ""
    @State private var selection: WorkItem.ID?
    @State private var preferredColumn = NavigationSplitViewColumn.sidebar
    @State private var cache: [WorkItem.ID: WorkItem] = [:]
    @State private var rows: [WorkItem] = []
    @State private var loading = false
    @State private var lastLoad = UUID()
    @State private var listError: String?
    @State private var todoDraft = TodoDraft()
    @State private var showingNewTodo = false
    @State private var demo = DemoWorkspace()

    private struct ListRequest: Equatable {
        let kind: WorkItem.Kind
        let query: String
    }

    private var listRequest: ListRequest {
        ListRequest(kind: kind, query: query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $preferredColumn) {
            VStack(spacing: 0) {
                Picker("View", selection: $kind) {
                    ForEach(WorkItem.Kind.allCases) { kind in
                        Label(kind.title, systemImage: kind.icon).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .padding()
                .onChange(of: kind) { _, _ in
                    selection = nil
                    preferredColumn = .sidebar
                    rows = []
                    listError = nil
                }

                List(selection: $selection) {
                    if api == nil {
                        Label("Demo workspace", systemImage: "sparkles")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let listError {
                        Section {
                            Label(listError, systemImage: "exclamationmark.circle")
                                .foregroundStyle(.red)
                            Button("Try Again") { Task { await reload(listRequest) } }
                        }
                    }
                    ForEach(rows.filter { $0.id.kind == kind }) { item in
                        NavigationLink(value: item.id) {
                            WorkRow(item: item)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .overlay {
                    if rows.isEmpty, listError == nil {
                        if loading {
                            ProgressView("Loading…")
                        } else if api != nil || !query.isEmpty {
                            ContentUnavailableView(
                                query.isEmpty ? "No \(kind.title)" : "No Results",
                                systemImage: query.isEmpty ? kind.icon : "magnifyingglass"
                            )
                        }
                    }
                }
                .refreshable { await reload(listRequest) }
            }
            .navigationTitle(kind.title)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if kind == .todos {
                        Button("New Todo", systemImage: "plus") { showingNewTodo = true }
                    }
                }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Server Settings", systemImage: "gearshape", action: openSettings)
                }
            }
        } detail: {
            if let selection, let item = cache[selection] {
                WorkDetail(
                    summary: item,
                    api: api,
                    initialLogs: api == nil ? demo.logs(for: item.id) : [],
                    markDone: { try await markDone(item.id) }
                )
                .id(selection)
            } else {
                ContentUnavailableView("Select an Item", systemImage: kind.icon)
            }
        }
        .task(id: listRequest) {
            let request = listRequest
            if !request.query.isEmpty {
                do {
                    try await Task.sleep(for: .milliseconds(300))
                } catch { return }
            }
            await reload(request)
        }
        .sheet(isPresented: $showingNewTodo) {
            NewTodoView(isDemo: api == nil, draft: $todoDraft, save: create)
        }
    }

    @MainActor private func reload(_ request: ListRequest) async {
        let loadID = UUID()
        lastLoad = loadID
        loading = true
        defer {
            if lastLoad == loadID { loading = false }
        }
        do {
            let results: [WorkItem]
            if let api {
                results = try await api.items(request.kind, search: request.query)
            } else {
                results = demo.items(request.kind, search: request.query)
            }
            guard !Task.isCancelled, lastLoad == loadID, request == listRequest else { return }
            rows = results
            for item in results { cache[item.id] = item }
            listError = nil
        } catch {
            guard !Task.isCancelled, lastLoad == loadID, request == listRequest else { return }
            listError = error.localizedDescription
        }
    }

    @MainActor private func create(_ draft: TodoDraft) async throws {
        let item: WorkItem
        if let api {
            item = try await api.create(draft)
        } else {
            item = demo.create(draft)
        }
        cache[item.id] = item
        todoDraft = TodoDraft()
        selection = item.id
        preferredColumn = .detail
        kind = .todos
        query = ""
        await reload(listRequest)
    }

    @MainActor private func markDone(_ id: WorkItem.ID) async throws -> WorkItem {
        let item: WorkItem
        if let api {
            item = try await api.markDone(id)
        } else {
            item = demo.markDone(id)
        }
        cache[id] = item
        if let index = rows.firstIndex(where: { $0.id == id }) { rows[index] = item }
        await reload(listRequest)
        return item
    }
}

private struct WorkRow: View {
    let item: WorkItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title)
                .font(.headline)
                .lineLimit(2)
            ViewThatFits(in: .horizontal) {
                HStack {
                    StatusLabel(item: item)
                    Spacer(minLength: 8)
                    updated
                }
                VStack(alignment: .leading, spacing: 4) {
                    StatusLabel(item: item)
                    updated
                }
            }
        }
        .padding(.vertical, 5)
    }

    private var updated: some View {
        Text(item.updated, style: .relative)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

private struct StatusLabel: View {
    let item: WorkItem

    var body: some View {
        Label(item.statusLabel, systemImage: icon)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(color)
    }

    private var icon: String {
        switch item.status {
        case "done", "success": return "checkmark.circle"
        case "running": return "bolt.circle"
        case "failed": return "exclamationmark.circle"
        case "paused", "waiting_user": return "pause.circle"
        case "cancelled": return "xmark.circle"
        default: return "clock"
        }
    }

    private var color: Color {
        switch item.status {
        case "done", "success": return .green
        case "failed": return .red
        case "paused", "waiting_user": return .orange
        case "running": return .accentColor
        default: return .secondary
        }
    }
}

struct WorkDetail: View {
    let summary: WorkItem
    let api: TaskManagerAPI?
    let initialLogs: [TaskLog]
    var parentSession: String? = nil
    var markDone: (@MainActor () async throws -> WorkItem)? = nil

    @State private var detail: WorkItem?
    @State private var logs: [TaskLog]?
    @State private var error: String?
    @State private var confirmDone = false
    @State private var saving = false
    @State private var lastLoad = UUID()

    private var item: WorkItem { detail ?? summary }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text(item.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    StatusLabel(item: item)
                    if let progress = item.progress {
                        ProgressView(
                            value: min(max(progress, 0), 100), total: 100,
                            label: { Text("Progress") },
                            currentValueLabel: { Text(progress / 100, format: .percent.precision(.fractionLength(0))) }
                        )
                    }
                    if let category = item.category, !category.isEmpty {
                        LabeledContent("Type", value: category)
                    }
                    if let priority = item.priority {
                        LabeledContent("Priority", value: "P\(priority)")
                    }
                    LabeledContent("Updated") {
                        Text(item.updated, format: .dateTime.month().day().hour().minute())
                    }
                }
                .padding(.vertical, 8)
            }
            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    Button("Try Again") { Task { await load() } }
                }
            }
            detailSection("Brief", content: item.brief)
            detailSection("Latest update", content: item.message)
            detailSection("Plan", content: item.plan)
            if item.id.kind == .tasks {
                Section {
                    if let logs {
                        if logs.isEmpty { Text("No log entries").foregroundStyle(.secondary) }
                        ForEach(logs) { log in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(log.level.uppercased()) · \(log.ts.formatted(date: .omitted, time: .standard))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(verbatim: log.content).font(.body.monospaced())
                            }
                            .textSelection(.enabled)
                        }
                    } else if error == nil {
                        ProgressView("Loading logs…")
                    }
                } header: {
                    Text("Recent logs")
                }
            }
            if item.id.kind == .todos, item.status != "done", markDone != nil {
                Section {
                    Button("Mark Done", systemImage: "checkmark.circle") { confirmDone = true }
                        .disabled(saving)
                }
            }
        }
        .navigationTitle(item.id.kind == .tasks ? "Task Details" : "Todo Details")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: summary.updated) { await load() }
        .refreshable { await load() }
        .confirmationDialog("Mark this todo done?", isPresented: $confirmDone, titleVisibility: .visible) {
            Button("Mark Done") { Task { await complete() } }
        } message: {
            Text("This accepts the todo and marks it complete.")
        }
    }

    @ViewBuilder private func detailSection(_ title: String, content: String?) -> some View {
        if let content, !content.isEmpty {
            Section {
                Text(verbatim: content).textSelection(.enabled)
            } header: { Text(title) }
        }
    }

    @MainActor private func load() async {
        let loadID = UUID()
        lastLoad = loadID
        guard let api else {
            detail = summary
            logs = initialLogs
            error = nil
            return
        }
        do {
            let result: WorkItem
            if let parentSession { result = try await api.backgroundDetail(summary.id, session: parentSession) }
            else { result = try await api.detail(summary.id) }
            guard !Task.isCancelled, lastLoad == loadID else { return }
            detail = result
            if summary.id.kind == .tasks {
                let entries = try await api.logs(summary.id)
                guard !Task.isCancelled, lastLoad == loadID else { return }
                logs = entries
            }
            error = nil
        } catch {
            guard !Task.isCancelled, lastLoad == loadID else { return }
            if parentSession != nil { detail = nil; logs = nil }
            self.error = error.localizedDescription
        }
    }

    @MainActor private func complete() async {
        guard !saving, let markDone else { return }
        saving = true
        defer { saving = false }
        do {
            detail = try await markDone()
            lastLoad = UUID()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct NewTodoView: View {
    let isDemo: Bool
    @Binding var draft: TodoDraft
    let save: @MainActor (TodoDraft) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?

    private var title: String { draft.title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $draft.title)
                    Picker("Priority", selection: $draft.priority) {
                        ForEach([-1, 0, 1, 2], id: \.self) { Text("P\($0)").tag($0) }
                    }
                }
                Section {
                    TextField("What should be done?", text: $draft.body, axis: .vertical)
                        .lineLimit(4...10)
                } header: {
                    Text("Brief")
                } footer: {
                    if !isDemo {
                        Text("Creating a todo queues it for the server’s workers and may use its configured model budget.")
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .disabled(saving)
            .navigationTitle("New Todo")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        draft = TodoDraft()
                        dismiss()
                    }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { Task { await submit() } }
                        .disabled(saving || title.isEmpty || title.unicodeScalars.count > 300)
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    @MainActor private func submit() async {
        guard !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await save(TodoDraft(title: title, body: draft.body, priority: draft.priority))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
