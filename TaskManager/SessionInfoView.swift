import SwiftUI

struct SessionInfoView: View {
    let api: TaskManagerAPI
    let conversation: Conversation
    @Binding var sending: Bool
    @Binding var streamBusy: Bool?
    private var busy: Bool { sending || streamBusy == true }
    @Binding var compactPending: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var usage: ChatUsage?
    @State private var context: ChatContext?
    @State private var usageRevision = UUID()
    @State private var loadingUsage = true
    @State private var usageError: String?
    @State private var contextError: String?
    @State private var removingPins: Set<String> = []
    @State private var pinRevision = UUID()
    @State private var pins: [ChatPin] = []
    @State private var errors: [String] = []
    @State private var tasks: [AgentTask] = []
    @State private var state: SessionControlState?
    @State private var controls: RunnerControls?
    @State private var catalog: SessionModelCatalog?
    @State private var choice = SessionModelChoice("")
    @State private var confirmingModel = false
    @State private var confirmingCompact = false
    @State private var writing = false
    @State private var loadingControls = true
    @State private var notice: String?
    @State private var controlError: String?
    @State private var loadRevision = UUID()

    private var blocked: Bool {
        loadingControls || writing || compactPending || busy || state?.replying != false || state?.locked != false
    }

    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                if loading { ProgressView("Loading session information") }
                controlSections
                SessionUsageSections(usage: usage, context: context, showsContext: controls?.supports("context_usage") == true,
                                     loading: loadingUsage, usageError: usageError, contextError: contextError)
                if !tasks.isEmpty {
                    Section("Agent tasks") {
                        ForEach(tasks) { task in
                            LabeledContent(task.description ?? task.taskId, value: task.status ?? "Unknown")
                        }
                    }
                }
                Section("Pinned messages") {
                    ForEach(pins) { pin in
                        Text(verbatim: pin.text.isEmpty ? pin.preview : pin.text)
                            .textSelection(.enabled)
                            .contextMenu {
                                Button("Unpin message", systemImage: "pin.slash") { Task { await unpin(pin) } }
                                    .disabled(removingPins.contains(pin.id))
                            }
                    }
                    if !loading && pins.isEmpty && errors.isEmpty { Text("No pinned messages").foregroundStyle(.secondary) }
                }
                ForEach(errors.indices, id: \.self) { Text(errors[$0]).foregroundStyle(.secondary) }
            }
            .navigationTitle("Session information")
            .toolbar { Button("Done") { dismiss() }.disabled(writing) }
            .interactiveDismissDisabled(writing)
            .task { await reload() }
            .refreshable {
                await reload()
                if !writing, !busy, state?.replying == false, controlError == nil { compactPending = false }
            }
            .onChange(of: busy) { _, active in
                if !active { Task { await loadControls(); await refreshUsage() } }
            }
        }
    }

    @ViewBuilder private var controlSections: some View {
        if let state, let catalog, controls?.supports("model_set") == true {
            Section("Session model") {
                Picker("Model", selection: $choice.base) {
                    Text("Runner default").tag("")
                    let choices = catalog.choices
                    if !choice.base.isEmpty && !choices.contains(where: { $0.id == choice.base }) {
                        Text(verbatim: choice.base).tag(choice.base)
                    }
                    ForEach(choices) { Text(verbatim: $0.label).tag($0.id) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("session-model-picker")
                .disabled(blocked)
                .onChange(of: choice.base) { _, base in
                    if base.isEmpty || catalog.supports1M != true { choice.extended = false }
                }
                if catalog.supports1M == true {
                    Toggle("1M context window", isOn: $choice.extended)
                        .disabled(blocked || choice.base.isEmpty)
                        .accessibilityIdentifier("session-model-1m")
                }
                if catalog.choices.isEmpty { Text("The server returned no model choices.").font(.footnote) }
                LabeledContent("Current", value: currentModelLabel(state, catalog))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Current model")
                    .accessibilityValue(currentModelLabel(state, catalog))
                    .accessibilityIdentifier("session-model-current")
                Button(state.running ? "Apply model" : "Save for next resume") { confirmingModel = true }
                    .disabled(blocked || choice.value == (state.model ?? "") || (!state.running && !state.canSaveModelForResume))
                    .accessibilityIdentifier("session-model-apply")
                if state.replying || busy { Text("A reply is in progress.").font(.footnote) }
            }
            .confirmationDialog("Change the session model?", isPresented: $confirmingModel, titleVisibility: .visible) {
                Button("Confirm model change") { Task { await applyModel(state, model: choice.value) } }
            } message: {
                if state.running {
                    Text("The server saves this model for the session and may restart its runner.")
                } else if state.runner == "codex" {
                    Text("Changing a stopped Codex session’s model starts a new Codex thread on its next resume.")
                } else {
                    Text("The server will use this selection the next time the session resumes.")
                }
            }
        }
        if let state, controls?.supports("compact") == true {
            Section("Context management") {
                Button("Compact context") { confirmingCompact = true }
                    .accessibilityIdentifier("session-compact")
                    .disabled(blocked || !state.running)
                if compactPending {
                    Text("Compact requested. Pull to refresh the current context.").font(.footnote)
                } else if !state.running {
                    Text("Resume this session to compact its context.").font(.footnote)
                }
            }
            .confirmationDialog("Compact this conversation?", isPresented: $confirmingCompact, titleVisibility: .visible) {
                Button("Request compact") { Task { await requestCompact(state) } }
            } message: {
                Text("Ask the runner to summarize this conversation’s context. Your unsent draft stays in the composer.")
            }
        }
        if let notice { Text(notice).font(.footnote).accessibilityIdentifier("session-control-notice") }
        if let controlError {
            Text(controlError).foregroundStyle(.secondary)
            Button("Reload session controls") { Task { await loadControls() } }
                .disabled(writing)
        }
    }

    private func currentModelLabel(_ state: SessionControlState, _ catalog: SessionModelCatalog) -> String {
        if let model = state.model, !model.isEmpty { return model }
        if let name = catalog.configuredDefault, !name.isEmpty { return "Default · " + name }
        return "Runner default"
    }

    @MainActor private func loadControls() async {
        guard !writing, let runner = conversation.runner else { return }
        let revision = UUID()
        loadRevision = revision
        loadingControls = true
        controlError = nil
        var receivedState = false
        do {
            async let stateRequest = api.sessionState(conversation.id, runner: runner)
            async let descriptorRequest = api.controls(for: runner)
            let (snapshot, descriptor) = try await (stateRequest, descriptorRequest)
            try Task.checkCancellation()
            guard revision == loadRevision else { return }
            if state == nil || state?.model != snapshot.model { choice = SessionModelChoice(snapshot.model ?? "") }
            receivedState = true
            state = snapshot
            controls = descriptor
            if descriptor.supports("model_set") {
                let options = try await api.modelCatalog(for: snapshot)
                try Task.checkCancellation()
                guard revision == loadRevision else { return }
                catalog = options
            } else {
                catalog = nil
            }
        } catch {
            guard !Task.isCancelled, revision == loadRevision else { return }
            if !receivedState { state = nil; controls = nil }
            catalog = nil
            controlError = error.localizedDescription
        }
        loadingControls = false
    }

    @MainActor private func refreshUsage() async {
        let revision = UUID()
        usageRevision = revision
        loadingUsage = true
        async let billing = api.usage(conversation.id)
        if controls?.supports("context_usage") == true {
            do {
                let result = try await api.context(conversation.id)
                guard !Task.isCancelled, revision == usageRevision else { return }
                context = result
                contextError = nil
            } catch {
                guard !Task.isCancelled, revision == usageRevision else { return }
                context = nil
                contextError = error.localizedDescription
            }
        } else { context = nil }
        do {
            let result = try await billing
            guard !Task.isCancelled, revision == usageRevision else { return }
            usage = result
            usageError = nil
        } catch {
            guard !Task.isCancelled, revision == usageRevision else { return }
            usage = nil
            usageError = error.localizedDescription
        }
        loadingUsage = false
    }

    @MainActor private func applyModel(_ snapshot: SessionControlState, model: String) async {
        guard !blocked else { return }
        writing = true
        notice = nil
        do {
            try await api.changeModel(to: model, from: snapshot)
            notice = snapshot.running ? "Model change accepted." : "Model saved for next resume."
        } catch { notice = error.localizedDescription }
        writing = false
        await loadControls()
        await refreshUsage()
    }

    @MainActor private func requestCompact(_ snapshot: SessionControlState) async {
        guard !blocked, snapshot.running else { return }
        writing = true
        notice = nil
        compactPending = true
        do {
            try await api.compact(snapshot)
            notice = "Compact request accepted."
        } catch {
            compactPending = false
            notice = error.localizedDescription
        }
        writing = false
        await loadControls()
        await refreshUsage()
    }

    @MainActor private func unpin(_ pin: ChatPin) async {
        guard removingPins.insert(pin.id).inserted else { return }
        defer { removingPins.remove(pin.id) }
        do {
            try await api.unpin(pin.id, in: conversation.id)
            pinRevision = UUID()
            pins.removeAll { $0.id == pin.id }
        } catch { errors.append("Unpin: " + error.localizedDescription) }
    }

    @MainActor private func reload() async {
        loading = true
        errors = []
        defer { loading = false }
        async let controlRefresh: Void = loadControls()
        if conversation.runner == "sdk" {
            do { tasks = try await api.nativeTasks(conversation.id) } catch { errors.append("Tasks: " + error.localizedDescription) }
        }
        let revision = UUID()
        pinRevision = revision
        do {
            let result = try await api.pins(conversation.id)
            if pinRevision == revision { pins = result }
        } catch { errors.append("Pins: " + error.localizedDescription) }
        await controlRefresh
        await refreshUsage()
    }
}
