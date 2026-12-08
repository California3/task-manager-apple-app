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

    var initialTitle: String {
        if case .rename(let session) = self { return session.title }
        return ""
    }
}

struct ConversationEditor: View {
    let mode: ConversationEditorMode
    let save: @MainActor (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var title: String
    @State private var saving = false
    @State private var problem: String?

    init(mode: ConversationEditorMode, save: @escaping @MainActor (String) async throws -> Void) {
        self.mode = mode
        self.save = save
        _title = State(initialValue: mode.initialTitle)
    }

    private var creating: Bool {
        if case .create = mode { return true }
        return false
    }

    private var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Conversation name", text: $title)
                        .focused($focused)
                        .disabled(saving)
                        .onSubmit { Task { await submit() } }
                } footer: {
                    if cleanTitle.unicodeScalars.count > 200 {
                        Text("Use at most 200 characters.")
                    } else if creating {
                        Text("Starts a conversation with the server’s SDK runner.")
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
                ToolbarItem(placement: .confirmationAction) {
                    Button(creating ? "Create" : "Save") { Task { await submit() } }
                        .disabled(saving || cleanTitle.isEmpty || cleanTitle.unicodeScalars.count > 200)
                }
            }
            .interactiveDismissDisabled(saving)
            .onAppear { focused = true }
        }
    }

    @MainActor private func submit() async {
        guard !saving, !cleanTitle.isEmpty, cleanTitle.unicodeScalars.count <= 200 else { return }
        saving = true
        defer { saving = false }
        do {
            try await save(cleanTitle)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
