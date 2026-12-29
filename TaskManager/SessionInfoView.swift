import SwiftUI

enum SessionInfoDestination: String, Identifiable {
    case settings, model, insights
    var id: String { rawValue }
    var title: String {
        switch self {
        case .settings: "Session settings"
        case .model: "Session Model"
        case .insights: "Insights"
        }
    }
}

struct SessionInfoView: View {
    let api: TaskManagerAPI
    let conversation: Conversation
    @Binding var sending: Bool
    @Binding var streamBusy: Bool?
    private var busy: Bool { sending || streamBusy == true }
    @Binding var compactPending: Bool
    var embedded = false
    var destination: SessionInfoDestination = .settings
    var modelChanged: (() -> Void)? = nil
    @State private var reviewModelSelection = false
    @Environment(\.dismiss) private var dismiss
    @State private var usage: ChatUsage?
    @State private var context: ChatContext?
    @State private var usageRevision = UUID()
    @State private var loadingUsage = true
    @State private var usageError: String?
    @State private var contextError: String?
    @State private var state: SessionControlState?
    @State private var controls: RunnerControls?
    @State private var catalog: SessionModelCatalog?
    @State private var choice = SessionModelChoice("")
    @State private var choosingModel = false
    @State private var effort = ""
    @State private var thinking = ThinkingMode.adaptive
    @State private var budgetText = "16000"
    @FocusState private var budgetFocused: Bool

    private enum ThinkingMode: String, CaseIterable {
        case adaptive = "Adaptive"
        case off = "Off"
        case fixed = "Fixed budget"
    }

    private static let effortOptions = [("", "Default"), ("low", "Low"), ("medium", "Medium"),
                                        ("high", "High"), ("xhigh", "Extra high"), ("max", "Max")]

    private var proposedThinkingBudget: Int? {
        switch thinking {
        case .adaptive: return nil
        case .off: return 0
        case .fixed: return Int(budgetText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private var thinkingBudgetValid: Bool { thinking != .fixed || (proposedThinkingBudget ?? 0) > 0 }

    @State private var confirmingModel = false
    @State private var confirmingCompact = false
    @State private var writing = false
    @State private var loadingControls = true
    @State private var notice: String?
    @State private var reasoningNotice: String?
    @State private var controlError: String?
    @State private var loadRevision = UUID()

    private var blocked: Bool {
        loadingControls || writing || compactPending || busy || state?.replying != false || state?.locked != false
    }

    var body: some View {
        ZStack {
            // The menu's Model action starts with the actual browser rather
            // than requiring another tap in general session settings.
            if destination == .model, !reviewModelSelection,
               let snapshot = state, let catalog, controls?.supports("model_set") == true,
               catalog.catalogSource != "unsupported", snapshot.locked == false {
                SessionModelBrowser(runner: snapshot.runner, runnerLabel: controls?.label ?? snapshot.runner,
                                    catalog: catalog, choice: choice, current: SessionModelChoice(snapshot.model ?? ""), reload: {
                    try await api.modelCatalog(for: snapshot, refresh: true)
                }, dismissOnUse: false, useDisabled: blocked || (!snapshot.running && !snapshot.canSaveModelForResume)) { selection, refreshed in
                    guard !blocked, state?.id == snapshot.id, state?.model == snapshot.model else { return }
                    self.catalog = refreshed
                    choice = selection
                    reviewModelSelection = true
                }
            } else if embedded { contents }
            else {
                NavigationStack {
                    contents.navigationTitle(destination.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Done") { dismiss() }.disabled(writing) }
                }
            }
        }
        .task { await reload() }
        .onChange(of: busy) { _, active in
            if !active { Task { await reload() } }
        }
        .interactiveDismissDisabled(writing)
    }

    private var contents: some View {
        Group {
            if loadingControls && catalog == nil && (state == nil || (destination != .insights && controls?.supports("model_set") == true)) && controlError == nil {
                ProgressView("Loading session settings")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("session-settings-progress")
            } else {
                List {
                    if destination == .settings {
                        Section("Session information") {
                        if let runner = state?.runner ?? conversation.runner {
                            LabeledContent("Runner", value: runner)
                        }
                        let isRunning = state?.running ?? conversation.running
                        if let isRunning {
                            LabeledContent("Status", value: isRunning ? "Running" : "Session paused")
                        }
                        }
                    }
                    if destination != .insights { controlSections }
                    if destination == .settings { reasoningSection }
                    if destination != .model {
                        SessionUsageSections(usage: usage, context: context, showsContext: state?.running == true && controls?.supports("context_usage") == true,
                                             loading: loadingUsage, usageError: usageError, contextError: contextError)
                        SessionDiagnosticsSection(api: api, session: conversation, active: state?.running == true && state?.locked == false)
                    }
                    if destination == .model, !loadingControls, (catalog == nil || controls?.supports("model_set") != true) {
                        Section { Text("Model selection is unavailable for this runner.").foregroundStyle(.secondary) }
                    }
                    if destination == .insights, let controlError {
                        Section { Text(controlError).foregroundStyle(.secondary); Button("Retry") { Task { await reload() } } }
                    }
                }
                .widePageRail(.settings, paneOwnsBackground: embedded)
                .scrollDismissesKeyboard(.interactively)
                .refreshable {
                    await reload()
                    if !writing, !busy, state?.replying == false, controlError == nil { compactPending = false }
                }
            }
        }
        .fullScreenCover(isPresented: $choosingModel) {
            if let snapshot = state, let catalog {
                SessionModelBrowser(runner: snapshot.runner, runnerLabel: controls?.label ?? snapshot.runner,
                                    catalog: catalog, choice: choice, current: SessionModelChoice(snapshot.model ?? ""), reload: {
                    try await api.modelCatalog(for: snapshot, refresh: true)
                }) { selection, refreshed in
                    guard !blocked, state?.id == snapshot.id, state?.model == snapshot.model else { return }
                    self.catalog = refreshed
                    choice = selection
                }
            }
        }
    }

    @ViewBuilder private var controlSections: some View {
        if let state, let catalog, controls?.supports("model_set") == true {
            Section("Session model") {
                Button { choosingModel = true } label: {
                    LabeledContent("Model", value: catalog.displayName(for: choice))
                }
                .accessibilityIdentifier("session-model-picker")
                .disabled(blocked || catalog.catalogSource == "unsupported")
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
        if destination == .settings, let state, controls?.supports("compact") == true {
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

    @ViewBuilder private var reasoningSection: some View {
        if let state, let controls, controls.supports("effort_set") || controls.supports("thinking_set") {
            let disabled = blocked || !state.running
            Section {
                if controls.supports("effort_set") {
                    Picker("Reasoning effort", selection: $effort) {
                        ForEach(Self.effortOptions, id: \.0) { option in
                            Text(option.1).tag(option.0)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("session-reasoning-effort")
                    .disabled(disabled)
                    Button("Apply effort") { Task { await applyEffort(state) } }
                        .accessibilityIdentifier("session-reasoning-apply")
                        .disabled(disabled || effort == state.reasoningEffort)
                }
                if controls.supports("thinking_set") {
                    Picker("Extended thinking", selection: $thinking) {
                        ForEach(ThinkingMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("session-thinking-mode")
                    .disabled(disabled)
                    if thinking == .fixed {
                        TextField("Token budget", text: $budgetText)
                            .keyboardType(.numberPad)
                            .focused($budgetFocused)
                            .accessibilityIdentifier("session-thinking-budget")
                            .disabled(disabled)
                    }
                    Button("Apply thinking") {
                        budgetFocused = false
                        Task { await applyThinking(state) }
                    }
                    .accessibilityIdentifier("session-thinking-apply")
                    .disabled(disabled || !thinkingBudgetValid || proposedThinkingBudget == state.thinkingBudget)
                }
            } header: {
                Text("Reasoning")
            } footer: {
                if let reasoningNotice { Text(reasoningNotice).accessibilityIdentifier("session-reasoning-notice") }
                if !state.running { Text("Resume the session before changing its reasoning settings.") }
                else if state.replying || busy { Text("Wait for the current reply to finish before applying changes.") }
            }
        }
    }

    private func currentModelLabel(_ state: SessionControlState, _ catalog: SessionModelCatalog) -> String {
        if let model = state.model, !model.isEmpty { return model }
        if let name = catalog.configuredDefault, !name.isEmpty { return "Default · " + name }
        return "Runner default"
    }

    @MainActor private func loadControls() async {
        guard !writing else { return }
        guard let runner = conversation.runner else { loadingControls = false; return }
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
            if state == nil || state?.reasoningEffort != snapshot.reasoningEffort { effort = snapshot.reasoningEffort }
            if state == nil || state?.thinkingBudget != snapshot.thinkingBudget {
                switch snapshot.thinkingBudget {
                case .none: thinking = .adaptive
                case .some(0): thinking = .off
                case .some(let budget):
                    thinking = .fixed
                    budgetText = String(budget)
                }
            }
            receivedState = true
            state = snapshot
            controls = descriptor
            if destination != .insights, descriptor.supports("model_set") {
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
        if state?.running == true && controls?.supports("context_usage") == true {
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
            modelChanged?()
        } catch { notice = error.localizedDescription }
        writing = false
        await loadControls()
        if destination != .model { await refreshUsage() }
    }

    @MainActor private func applyEffort(_ snapshot: SessionControlState) async {
        guard !blocked, snapshot.running else { return }
        let selected = effort
        writing = true
        reasoningNotice = nil
        do {
            try await api.setReasoningEffort(selected, from: snapshot)
            reasoningNotice = "Reasoning effort saved."
        } catch { reasoningNotice = error.localizedDescription }
        writing = false
        await loadControls()
    }

    @MainActor private func applyThinking(_ snapshot: SessionControlState) async {
        guard !blocked, snapshot.running, thinkingBudgetValid else { return }
        let selected = proposedThinkingBudget
        writing = true
        reasoningNotice = nil
        do {
            try await api.setThinkingBudget(selected, from: snapshot)
            reasoningNotice = "Extended thinking saved."
        } catch { reasoningNotice = error.localizedDescription }
        writing = false
        await loadControls()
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

    @MainActor private func reload() async {
        await loadControls()
        if destination != .model { await refreshUsage() }
    }
}
