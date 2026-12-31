import SwiftUI

enum ConversationEditorMode: Identifiable {
    case create
    case rename(Conversation)

    var id: String {
        switch self {
        case .create: return "create"
        case .rename(let session): return "rename-" + session.id
        }
    }

    var initialDraft: ConversationTitleDraft {
        if case .rename(let session) = self { return .init(conversation: session) }
        return .init()
    }
}

struct ConversationEditor: View {
    let mode: ConversationEditorMode
    let save: @MainActor (ConversationTitlePatch) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var draft: ConversationTitleDraft
    @State private var saving = false
    @State private var problem: String?
    @State private var requiresReopen = false

    init(mode: ConversationEditorMode, save: @escaping @MainActor (ConversationTitlePatch) async throws -> Void) {
        self.mode = mode
        self.save = save
        _draft = State(initialValue: mode.initialDraft)
    }

    private var creating: Bool {
        if case .create = mode { return true }
        return false
    }

    private var cleanTitle: String { draft.cleanTitle }
    private var canSave: Bool {
        !saving && !requiresReopen && cleanTitle.unicodeScalars.count <= 200 &&
            (creating ? !cleanTitle.isEmpty : draft.renamePatch.hasChanges)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Conversation name", text: Binding(get: { draft.title }, set: { draft.editTitle($0) }))
                        .accessibilityIdentifier("chat-rename-name")
                        .focused($focused)
                        .disabled(saving)
                        .onSubmit { Task { await submit() } }
                    if draft.keep != nil {
                        Toggle("Keep this title", isOn: Binding(get: { draft.keep == true }, set: { draft.keep = $0 }))
                            .disabled(saving)
                            .workspaceFormToggleChrome()
                            .accessibilityIdentifier("chat-rename-title-lock")
                    } else {
                        Text("Title keep setting is unavailable on this server.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } footer: {
                    if cleanTitle.unicodeScalars.count > 200 {
                        Text("Use at most 200 characters.")
                    } else if creating {
                        Text("Starts a conversation with the server’s SDK runner.")
                    } else if cleanTitle.isEmpty {
                        Text("Leave blank to retain the current title.")
                    } else if draft.keep != nil {
                        Text("Prevents automatic title changes. You can still rename the session.")
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .navigationTitle(creating ? "New chat" : "Rename chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
            }
            .pagePrimaryAction(creating ? "Create" : "Save", identifier: creating ? "chat-create-save" : "chat-rename-save",
                               enabled: canSave) {
                Task { await submit() }
            }
            .interactiveDismissDisabled(saving)
            .onAppear { focused = true }
        }
    }

    @MainActor private func submit() async {
        guard canSave else { return }
        saving = true
        problem = nil
        defer { saving = false }
        let patch = creating ? ConversationTitlePatch(title: cleanTitle, titleLocked: draft.keep) : draft.renamePatch
        do {
            try await save(patch)
            dismiss()
        } catch {
            if !creating, patch.titleLocked != nil {
                requiresReopen = true
                problem = "Keep this title could not be confirmed: \(error.localizedDescription) If using iCloud Bridge, reconnect directly or update Mac Bridge. Close and reopen Rename chat to check the setting before trying again."
            } else {
                problem = error.localizedDescription
            }
        }
    }
}


struct NewSessionEditor: View {
    let api: TaskManagerAPI
    let groups: [ConversationGroup]
    let save: @MainActor (NewConversationOptions) async throws -> Conversation
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ConversationTitleDraft()
    @State private var runner = "sdk"
    @State private var model = SessionModelChoice("")
    @State private var choosingModel = false
    @State private var profile = ""
    @State private var group: String
    @State private var workspace = ""
    @State private var saving = false
    @State private var didCreate = false
    @State private var keepNotConfirmed = false
    @State private var browsing = false
    @State private var runners: [RunnerControls] = []
    @State private var profiles: [String] = []
    @State private var catalog: SessionModelCatalog?
    @State private var loadingModels = true
    @State private var modelFetchFailed = false
    @State private var problem: String?

    init(api: TaskManagerAPI, groups: [ConversationGroup], group: String?, save: @escaping @MainActor (NewConversationOptions) async throws -> Conversation) {
        self.api = api
        self.groups = groups
        self.save = save
        _group = State(initialValue: group ?? "")
    }

    private var cleanTitle: String { draft.cleanTitle }
    private var cleanWorkspace: String { workspace.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var supportedRunners: [RunnerControls] {
        runners.filter { $0.available != false && ["sdk", "codex"].contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title (optional)", text: Binding(get: { draft.title }, set: { draft.editTitle($0) }))
                        .accessibilityIdentifier("new-session-title")
                    Toggle("Keep this title", isOn: Binding(get: { draft.keep == true }, set: { draft.keep = $0 }))
                        .workspaceFormToggleChrome()
                        .accessibilityIdentifier("new-session-title-lock")
                } footer: {
                    Text(cleanTitle.unicodeScalars.count > 200 ? "Use at most 200 characters." :
                        (cleanTitle.isEmpty && draft.keep == true ? "Keeps the server’s initial title." :
                            "Leave the title blank to name the session from its first message."))
                }
                Section("Runner and model") {
                    Picker("Runner", selection: $runner) {
                        if supportedRunners.isEmpty { Text("SDK").tag("sdk") }
                        ForEach(supportedRunners) { item in Text(item.label ?? item.id).tag(item.id) }
                    }.workspaceFormPickerChrome().accessibilityIdentifier("new-session-runner")
                    modelControl
                    Picker("Environment profile", selection: $profile) {
                        Text("No override").tag("")
                        ForEach(profiles, id: \.self) { Text($0).tag($0) }
                    }.workspaceFormPickerChrome().disabled(!cleanWorkspace.isEmpty).accessibilityIdentifier("new-session-profile")
                }
                Section("Organization") {
                    Picker("Group", selection: $group) {
                        Text("Unclassified").tag("")
                        ForEach(groups) { Text($0.name).tag($0.id) }
                    }.workspaceFormPickerChrome().accessibilityIdentifier("new-session-group")
                }
                Section {
                    TextField("Server directory (optional)", text: $workspace)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("new-session-workspace")
                    Button("Browse server directories", systemImage: "folder") { browsing = true }
                } header: {
                    Text("Workspace")
                } footer: {
                    Text(cleanWorkspace.isEmpty ? "Leave blank for a new Task Manager workspace." : "An external workspace uses its existing environment. Profile overrides are only available for managed workspaces.")
                }
                if let problem { Text(problem).foregroundStyle(.red).accessibilityIdentifier("new-session-error") }
            }
            .disabled(saving)
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
            }
            .pagePrimaryAction("Create", enabled: !saving && !didCreate && cleanTitle.unicodeScalars.count <= 200) {
                Task { await submit() }
            }
            .interactiveDismissDisabled(saving)
            .alert("Title keep not confirmed", isPresented: $keepNotConfirmed) {
                Button("Done") { dismiss() }
            } message: {
                Text("Your session was created, but the server did not confirm the Keep this title setting. Check Rename chat before trying to set it again.")
            }
            .task {
                async let available = try? api.newSessionRunners()
                async let names = try? api.environmentProfileNames()
                (runners, profiles) = (await available ?? [], await names ?? [])
                if !supportedRunners.isEmpty && !supportedRunners.contains(where: { $0.id == runner }) {
                    runner = supportedRunners[0].id
                }
            }
            .task(id: runner) {
                model = SessionModelChoice("")
                catalog = nil
                await loadModels(for: runner)
            }
            .fullScreenCover(isPresented: $choosingModel) {
                if let catalog {
                    let selectedRunner = runner
                    SessionModelBrowser(runner: selectedRunner,
                                        runnerLabel: supportedRunners.first(where: { $0.id == selectedRunner })?.label ?? selectedRunner,
                                        catalog: catalog, choice: model, reload: {
                        try await api.newSessionModels(selectedRunner, refresh: true)
                    }) { selection, refreshed in
                        guard runner == selectedRunner, !saving else { return }
                        self.catalog = refreshed
                        model = selection
                    }
                }
            }
            .sheet(isPresented: $browsing) {
                WorkspaceDirectoryPicker(api: api) { workspace = $0; browsing = false }
            }
        }
    }

    @ViewBuilder private var modelControl: some View {
        if let catalog {
            Button { choosingModel = true } label: {
                LabeledContent("Model", value: catalog.displayName(for: model))
            }
            .disabled(loadingModels || catalog.catalogSource == "unsupported")
            .accessibilityIdentifier("new-session-model")
        } else if loadingModels {
            ProgressView("Loading models…")
        } else if modelFetchFailed {
            Button("Retry model catalog", systemImage: "arrow.clockwise") {
                Task { await loadModels(for: runner, refresh: true) }
            }
            Text("You can still create this session with the runner default.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @MainActor private func loadModels(for runnerID: String, refresh: Bool = false) async {
        loadingModels = true
        modelFetchFailed = false
        let updated = try? await api.newSessionModels(runnerID, refresh: refresh)
        guard runnerID == runner, !Task.isCancelled else { return }
        catalog = updated
        modelFetchFailed = updated == nil
        loadingModels = false
    }

    @MainActor private func submit() async {
        guard !saving, !didCreate, cleanTitle.unicodeScalars.count <= 200 else { return }
        saving = true
        problem = nil
        defer { saving = false }
        let modelName: String? = model.base.isEmpty ? nil : model.value
        let options = NewConversationOptions(runner: runner, title: cleanTitle.isEmpty ? nil : cleanTitle,
            titleLocked: draft.keep == true, model: modelName,
            envProfile: profile.isEmpty || !cleanWorkspace.isEmpty ? nil : profile,
            groupId: group.isEmpty ? nil : group, workspaceDir: cleanWorkspace.isEmpty ? nil : cleanWorkspace)
        do {
            let created = try await save(options)
            didCreate = true
            // A missing or different pin receipt must not invite a second
            // create. The session already exists; report it as such.
            if created.titleLocked != options.titleLocked &&
                (options.titleLocked || options.title != nil || created.titleLocked != nil) {
                keepNotConfirmed = true
            } else { dismiss() }
        } catch { problem = error.localizedDescription }
    }
}

private struct WorkspaceDirectoryPicker: View {
    let api: TaskManagerAPI
    let select: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var target = ""
    @State private var folder: WorkspaceDirectory?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if let folder {
                    Section {
                        if let parent = folder.parent {
                            Button("Parent folder", systemImage: "arrow.up") { target = parent }
                        }
                        ForEach(folder.entries) { child in
                            Button(child.name, systemImage: "folder") { target = child.path }
                        }
                    } header: { Text(folder.path).textCase(nil) }
                }
                if let error { Text(error).foregroundStyle(.red) }
                else if folder == nil { ProgressView() }
            }
            .navigationTitle("Server directories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .pagePrimaryAction("Use Folder", enabled: folder != nil && error == nil) {
                if let folder, error == nil { select(folder.path) }
            }
            .task(id: target) {
                let requested = target
                folder = nil; error = nil
                do {
                    let result = try await api.workspaceDirectories(requested)
                    if !Task.isCancelled { folder = result }
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        }
    }
}
