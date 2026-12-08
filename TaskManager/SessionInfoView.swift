import SwiftUI

struct SessionInfoView: View {
    let api: TaskManagerAPI
    let conversation: Conversation
    @Environment(\.dismiss) private var dismiss
    @State private var usage: ChatUsage?
    @State private var context: ChatContext?
    @State private var removingPins: Set<String> = []
    @State private var pinRevision = UUID()
    @State private var pins: [ChatPin] = []
    @State private var errors: [String] = []
    @State private var models: [ChatModel] = []
    @State private var tasks: [AgentTask] = []
    @State private var modelChoice: String?
    @State private var modelNotice: String?
    @State private var changingModel = false
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                if loading { ProgressView("Loading session information") }
                Section("Usage") {
                    if let tokens = usage?.totalTokens { LabeledContent("Tokens", value: tokens.formatted()) }
                    if let cost = usage?.costUsd {
                        LabeledContent("Estimated cost", value: cost.formatted(.currency(code: "USD").precision(.fractionLength(2...5))))
                    }
                    if let used = context?.totalTokens, let max = context?.maxTokens {
                        LabeledContent("Context", value: "\(used.formatted()) / \(max.formatted())")
                    }
                    if let percent = context?.percentage {
                        LabeledContent("Context used", value: (percent / 100).formatted(.percent.precision(.fractionLength(0...1))))
                    }
                    if !loading, usage?.totalTokens == nil, context == nil { Text("Usage unavailable").foregroundStyle(.secondary) }
                }
                if conversation.runner == "sdk", !models.isEmpty {
                    Section("Model") {
                        Menu("Change model") {
                            ForEach(models) { choice in
                                Button(choice.label) { modelChoice = choice.model }
                                if ["opus", "sonnet"].contains(where: { choice.model.lowercased().contains($0) }) {
                                    Button(choice.label + " (1M)") { modelChoice = choice.model + "[1m]" }
                                }
                            }
                        }.disabled(changingModel)
                        if let modelNotice { Text(modelNotice).font(.footnote) }
                    }
                }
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
            .toolbar { Button("Done") { dismiss() } }
            .alert("Change the session model?", isPresented: Binding(
                get: { modelChoice != nil }, set: { if !$0 { modelChoice = nil } }
            ), presenting: modelChoice) { model in
                Button("Change model") {
                    Task {
                        changingModel = true
                        defer { changingModel = false }
                        do { try await api.setModel(model, in: conversation.id); modelNotice = model }
                        catch { modelNotice = error.localizedDescription }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { model in
                Text("The server can save this choice and restart the runner when required. Model: " + model)
            }
            .task { await reload() }
            .refreshable { await reload() }
        }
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
        do { usage = try await api.usage(conversation.id) } catch { errors.append("Usage: " + error.localizedDescription) }
        if conversation.runner == "sdk" {
            do { models = try await api.modelChoices() } catch { errors.append("Models: " + error.localizedDescription) }
            do { tasks = try await api.nativeTasks(conversation.id) } catch { errors.append("Tasks: " + error.localizedDescription) }
            do { context = try await api.context(conversation.id) } catch { errors.append("Context: " + error.localizedDescription) }
        }
        let revision = UUID()
        pinRevision = revision
        do {
            let result = try await api.pins(conversation.id)
            if pinRevision == revision { pins = result }
        } catch { errors.append("Pins: " + error.localizedDescription) }
    }
}
