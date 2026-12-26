import SwiftUI

struct ChatGroupManagementIntent: Identifiable {
    let id = UUID()
    let source: ConversationGroup?
    let deleting: Bool
    var title: String { deleting ? "Delete group" : "Move conversations" }
    var sourceTitle: String { source?.name ?? "Ungrouped" }
}

/// Management is deliberately separate from the navigable Groups sidebar.
/// A user's selections belong to a fresh direct roster, not live list rows
/// that can reorder when a session changes state.
struct ChatGroupManagementEditor: View {
    let api: TaskManagerAPI
    let intent: ChatGroupManagementIntent
    let apply: @MainActor (ConversationGroupManagementResult) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @State private var roster: ConversationGroupManagementRoster?
    @State private var selected: Set<String> = []
    @State private var destination = Destination.choose
    @State private var loading = true
    @State private var saving = false
    @State private var confirming = false
    @State private var error: String?
    @State private var result: ConversationGroupManagementResult?

    private enum Destination: Hashable {
        case choose, ungrouped, group(String)
    }

    private var rows: [Conversation] {
        roster?.sessions.filter { $0.groupId == intent.source?.id } ?? []
    }

    private var targets: [ConversationGroup] {
        roster?.groups.filter { $0.id != intent.source?.id && $0.hasManagementIdentity } ?? []
    }

    private var destinationTitle: String {
        switch destination {
        case .choose: ""
        case .ungrouped: "Ungrouped"
        case .group(let id): targets.first { $0.id == id }?.name ?? ""
        }
    }

    private var operation: ConversationGroupManagementOperation? {
        guard let roster, error == nil, result == nil, !saving else { return nil }
        if intent.deleting {
            guard let source = intent.source else { return nil }
            return .delete(group: source, visibleMembers: roster.members(of: source.id))
        }
        guard (1...100).contains(selected.count) else { return nil }
        switch destination {
        case .choose: return nil
        case .ungrouped:
            guard intent.source != nil else { return nil }
            return .move(source: intent.source, destination: nil, selected: selected)
        case .group(let id):
            guard let target = targets.first(where: { $0.id == id }) else { return nil }
            return .move(source: intent.source, destination: target, selected: selected)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if loading {
                    Section { ProgressView("Checking current groups…") }
                } else if saving {
                    Section { ProgressView("Verifying change…") }
                } else if let result {
                    resultSection(result)
                } else if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("chat-group-management-error")
                    }
                } else if intent.deleting, roster != nil {
                    Section {
                        Label(intent.sourceTitle, systemImage: "folder")
                        LabeledContent("Visible conversations", value: rows.count.formatted())
                    } footer: {
                        Text("Deleting this group makes all its conversations Ungrouped, including members not visible in this list or added before the deletion. Conversation histories, workspace files and running work are not deleted or stopped.")
                    }
                    Section {
                        Button("Delete group…", role: .destructive) { confirming = true }
                            .accessibilityIdentifier("chat-group-management-submit")
                            .disabled(operation == nil)
                    }
                } else if roster != nil {
                    Section("From") { Label(intent.sourceTitle, systemImage: "folder") }
                    Section("To") {
                        Picker("Destination", selection: $destination) {
                            Text("Choose group").tag(Destination.choose)
                            if intent.source != nil { Text("Ungrouped").tag(Destination.ungrouped) }
                            ForEach(targets) { group in Text(group.name).tag(Destination.group(group.id)) }
                        }
                        .accessibilityIdentifier("chat-group-management-destination")
                        if targets.isEmpty && intent.source == nil {
                            Text("Create a group first, then return to move these conversations.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        if !rows.isEmpty {
                            if rows.count <= 100 {
                                Button(selected.count == rows.count ? "Deselect all" : "Select all") {
                                    selected = selected.count == rows.count ? [] : Set(rows.map(\.id))
                                }
                                .accessibilityIdentifier("chat-group-management-select-all")
                            } else if !selected.isEmpty {
                                Button("Deselect all") { selected = [] }
                            }
                            ForEach(rows) { session in
                                Button {
                                    if selected.contains(session.id) { selected.remove(session.id) }
                                    else if selected.count < 100 { selected.insert(session.id) }
                                } label: {
                                    HStack {
                                        Image(systemName: selected.contains(session.id) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(selected.contains(session.id) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                        Image(systemName: session.locked == true ? "lock" : "bubble.left").foregroundStyle(.secondary)
                                        Text(session.displayTitle).foregroundStyle(.primary)
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected.contains(session.id) ? .isSelected : [])
                                .disabled(selected.count >= 100 && !selected.contains(session.id))
                                .accessibilityIdentifier("chat-group-management-member-\(session.id)")
                            }
                        } else {
                            Text("No conversations").foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Conversations · \(selected.count) selected")
                    } footer: {
                        Text("Move up to 100 conversations at once. They remain intact; only group membership changes.")
                    }
                }
            }
            .workspacePaneCanvas(palette.grouped)
            .navigationTitle(intent.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(result == nil ? "Cancel" : "Done") { dismiss() }.disabled(saving)
                }
                if !intent.deleting && result == nil && error == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Review move") { confirming = true }
                            .disabled(operation == nil)
                            .accessibilityIdentifier("chat-group-management-submit")
                    }
                }
            }
            .alert(intent.deleting ? "Delete group?" : "Move \(selected.count) conversations?", isPresented: $confirming) {
                Button("Cancel", role: .cancel) {}
                if intent.deleting {
                    Button("Delete group", role: .destructive) { Task { await submit() } }
                } else {
                    Button("Move conversations") { Task { await submit() } }
                }
            } message: {
                if intent.deleting {
                    Text("Delete “\(intent.sourceTitle)”? All its conversations will become Ungrouped. No conversation, history or workspace will be deleted.")
                } else {
                    Text("Move \(selected.count) selected conversations from “\(intent.sourceTitle)” to “\(destinationTitle)”?")
                }
            }
            .task { await load() }
        }
        .interactiveDismissDisabled(saving)
    }

    @ViewBuilder private func resultSection(_ result: ConversationGroupManagementResult) -> some View {
        Section {
            Label(result.stateVerified ? "Current state verified" : "Change not fully verified",
                  systemImage: result.stateVerified ? "checkmark.circle" : "exclamationmark.circle")
                .foregroundStyle(.secondary)
            if intent.deleting {
                Text(result.groupStateMatches ? "The group is no longer present." : "The group is still present.")
            }
            Text(intent.deleting
                 ? "\(result.confirmedMembers.count) of \(result.memberIDs.count) visible conversations are now Ungrouped."
                 : "\(result.confirmedMembers.count) of \(result.memberIDs.count) selected conversations are now in “\(destinationTitle)”.")
                .accessibilityIdentifier("chat-group-management-result")
            if !result.receiptVerified {
                Text("The original response could not be verified. This result is based only on a fresh server read; no change was retried.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        if !result.stateVerified {
            Section {
                ForEach(result.memberIDs.sorted(), id: \.self) { id in
                    let title = rows.first { $0.id == id }?.displayTitle ?? id
                    Label(title, systemImage: result.confirmedMembers.contains(id) ? "checkmark.circle" : "questionmark.circle")
                        .accessibilityLabel("\(title), \(result.confirmedMembers.contains(id) ? "verified" : "not verified")")
                }
            } header: {
                Text("Conversations")
            } footer: {
                Text("Refresh Groups before taking further action. No change will be sent automatically.")
            }
        }
    }

    @MainActor private func load() async {
        defer { loading = false }
        do {
            let current = try await api.groupManagementRoster()
            if let source = intent.source {
                guard source.hasManagementIdentity else { throw ConversationGroupManagementIssue.missingVersion }
                guard current.group(source.id) == source else { throw ConversationGroupManagementIssue.changed }
            }
            roster = current
        } catch {
            self.error = (error as? ConversationGroupManagementIssue ?? .unavailable).localizedDescription
        }
    }

    @MainActor private func submit() async {
        guard let operation else { return }
        saving = true
        defer { saving = false }
        do {
            let reply = try await api.performGroupManagement(operation)
            apply(reply)
            if reply.verified { dismiss() }
            else { result = reply }
        } catch {
            self.error = (error as? ConversationGroupManagementIssue ?? .unavailable).localizedDescription
        }
    }
}
