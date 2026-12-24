import SwiftUI

struct SentinelProbeEditor: View {
    let api: TaskManagerAPI
    let existing: SentinelProbe?
    let onSaved: (SentinelProbe) -> Void
    let close: () -> Void
    @Environment(\.workspacePanePalette) private var palette
    @State private var draft: SentinelProbeDraft
    @State private var busy = false
    @State private var error: String?
    @State private var confirmsSave = false
    @State private var confirmsDiscard = false

    init(api: TaskManagerAPI, existing: SentinelProbe?, onSaved: @escaping (SentinelProbe) -> Void, close: @escaping () -> Void) {
        self.api = api; self.existing = existing; self.onSaved = onSaved; self.close = close
        _draft = State(initialValue: existing?.draft ?? .blank)
    }

    private var dirty: Bool { draft != (existing?.draft ?? .blank) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Probe") {
                    TextField("Name", text: $draft.name)
                        .accessibilityIdentifier("sentinel-editor-name")
                    TextField("Description", text: $draft.description, axis: .vertical).lineLimit(2...4)
                    Toggle("Enabled", isOn: $draft.enabled)
                        .accessibilityIdentifier("sentinel-editor-enabled")
                    if draft.enabled {
                        Label("Saving an enabled probe starts its script on the server and schedules future runs.",
                              systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary).font(.footnote)
                    }
                }
                Section("Schedule") {
                    LabeledContent("Interval (seconds)") {
                        TextField("60", value: $draft.intervalSeconds, format: .number.grouping(.never))
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("sentinel-editor-interval")
                    }
                    LabeledContent("Timeout (seconds)") {
                        TextField("15", value: $draft.timeoutSeconds, format: .number.grouping(.never))
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("sentinel-editor-timeout")
                    }
                    Text("Interval: 5–86,400 seconds. Timeout must not exceed the interval.")
                        .foregroundStyle(.secondary).font(.caption)
                }
                Section {
                    TextEditor(text: $draft.script.content)
                        .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .frame(minHeight: 180, idealHeight: 260)
                        .accessibilityIdentifier("sentinel-editor-script")
                    Text("Bash runs on the server, not this device. Return JSON metrics and an optional summary via standard output.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("Shell Script") }
                Section {
                    ForEach(draft.conditions.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Condition \(index + 1)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                Spacer()
                                if index > 0 {
                                    Button("Move Up", systemImage: "arrow.up") { draft.conditions.swapAt(index, index - 1) }
                                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                                }
                                if index + 1 < draft.conditions.count {
                                    Button("Move Down", systemImage: "arrow.down") { draft.conditions.swapAt(index, index + 1) }
                                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                                }
                                Button("Remove Condition", systemImage: "minus.circle", role: .destructive) {
                                    draft.conditions.remove(at: index)
                                }.labelStyle(.iconOnly).buttonStyle(.borderless)
                                    .disabled(draft.conditions.count < 2)
                            }
                            TextField("Name", text: $draft.conditions[index].name)
                            TextField("Expression", text: $draft.conditions[index].expression, axis: .vertical)
                                .font(.subheadline.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                            Picker("Status", selection: $draft.conditions[index].status) {
                                Text("Normal").tag("normal")
                                Text("Warning").tag("warning")
                                Text("Abnormal").tag("abnormal")
                            }
                        }.padding(.vertical, 4)
                    }
                    Button("Add Condition", systemImage: "plus.circle") {
                        draft.conditions.append(.init(name: "", expression: "", status: "normal"))
                    }.disabled(draft.conditions.count >= 30)
                    Text("Conditions are evaluated in order. The first match determines status. Built-in values include exit_code and duration_ms.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("Conditions") }
                Section {
                    ForEach(draft.metrics.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Metric \(index + 1)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                Spacer()
                                Button("Remove Metric", systemImage: "minus.circle", role: .destructive) {
                                    draft.metrics.remove(at: index)
                                }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                            TextField("Key", text: $draft.metrics[index].key)
                                .font(.subheadline.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                            TextField("Label", text: $draft.metrics[index].label)
                            TextField("Unit", text: $draft.metrics[index].unit)
                            Picker("Display", selection: $draft.metrics[index].display) {
                                Text("Primary").tag("primary")
                                Text("Chart").tag("chart")
                                Text("Summary Text").tag("summary")
                                Text("Hidden").tag("hidden")
                            }
                            Picker("Preferred direction", selection: $draft.metrics[index].lowerIsBetter) {
                                Text("Lower is better").tag(true)
                                Text("Higher is better").tag(false)
                            }
                            Stepper("Decimal places: \(draft.metrics[index].precision)", value: $draft.metrics[index].precision, in: 0...6)
                        }.padding(.vertical, 4)
                    }
                    Button("Add Metric", systemImage: "plus.circle") {
                        draft.metrics.append(.init(key: "", label: "", unit: "", display: "chart", lowerIsBetter: true, precision: 2))
                    }.disabled(draft.metrics.count >= 100)
                } header: { Text("Metric Definitions") }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange).font(.subheadline)
                            .accessibilityIdentifier("sentinel-editor-error")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .disabled(busy)
            .navigationTitle(existing == nil ? "New Probe" : "Edit Probe")
            .navigationBarTitleDisplayMode(.inline)
            .workspacePaneCanvas(palette.grouped)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if dirty { confirmsDiscard = true } else { close() } }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let message = draft.validationMessage { error = message; return }
                        if draft.enabled { confirmsSave = true } else { Task { await save() } }
                    }.disabled(busy).accessibilityIdentifier("sentinel-editor-save")
                }
            }
            .overlay(alignment: .center) {
                if busy { ProgressView("Saving…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) }
            }
            .confirmationDialog("Save and Enable Probe?", isPresented: $confirmsSave, titleVisibility: .visible) {
                Button("Save and Run") { Task { await save() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This will store the script, execute it on the server, and enable scheduled runs.")
            }
            .confirmationDialog("Discard unsaved changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive, action: close)
                Button("Keep Editing", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(dirty || busy)
    }

    @MainActor private func save() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        error = nil
        do { onSaved(try await api.sentinelSave(draft, replacing: existing)) }
        catch {
            self.error = error.localizedDescription + " Refresh the probe list before repeating an uncertain save."
        }
    }
}
