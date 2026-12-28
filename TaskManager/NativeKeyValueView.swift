import SwiftUI
import UIKit

struct NativeKVEntry: Decodable, Identifiable {
    let key: String
    let value: String?
    let kind: String?
    let description: String?
    let masked: Bool?
    let createdAt: Double?
    let updatedAt: Double?
    var id: String { key }
    var protected: Bool { kind == "secret" || masked == true }
}

struct NativeKVList: Decodable {
    let entries: [NativeKVEntry]
    let total: Int
}

private let kvTypes = ["", "text", "path", "url", "config", "json", "yaml", "secret"]

private func kvSymbol(_ type: String, isProtected: Bool) -> String {
    if isProtected { return "lock.fill" }
    switch type {
    case "json", "yaml", "config": return "curlybraces"
    case "url": return "link"
    case "path": return "folder"
    default: return "text.alignleft"
    }
}


struct NativeKeyValueView: View {
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.isWideWorkspace) private var isWideWorkspace
    let api: TaskManagerAPI
    @State private var query = ""
    @State private var kind = ""
    @State private var result: NativeKVList?
    @State private var error: String?
    @State private var creating = false
    @State private var openingKey: String?
    @State private var selectedKey: String?

    var body: some View {
        ModuleSplitViewport { layout in
            if layout.split {
                layout.columns {
                    directory(split: true)
                        .workspaceBottomSearch(query: $query, prompt: "Search keys and descriptions", id: "keyvalue-bottom-search")
                        .background(WorkspacePaneSurface(palette.directory))
                } detail: {
                    if let selectedKey {
                        NativeKVDetail(api: api, entryKey: selectedKey, embedded: true) { replacement in
                            self.selectedKey = replacement
                            await load()
                        }
                        .id(selectedKey)
                    } else {
                        ContentUnavailableView("Select an entry", systemImage: "curlybraces",
                                               description: Text("View an entry and copy its reference."))
                            .accessibilityIdentifier("keyvalue-empty-detail")
                    }
                }
            } else {
                directory(split: false)
                    .modifier(WorkspaceNativeSearch(query: $query, enabled: true, prompt: Text("Search keys and descriptions")))
                    .navigationDestination(item: $openingKey) { key in
                        NativeKVDetail(api: api, entryKey: key, embedded: false) { _ in await load() }
                    }
            }
        }
        .navigationTitle("Key–Value")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu("Filter entries", systemImage: "line.3.horizontal.decrease") {
                    Picker("Kind", selection: $kind) {
                        ForEach(kvTypes, id: \.self) { Text($0.isEmpty ? "All kinds" : $0.capitalized).tag($0) }
                    }
                }
                Button("New entry", systemImage: "plus") { creating = true }
            }
        }
        .sheet(isPresented: $creating) {
            NavigationStack {
                NativeKVDetail(api: api, entryKey: nil, embedded: false) { _ in await load() }
            }
            .modifier(WorkspaceSearchHost())
        }
        .task(id: [query, kind]) {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            await load()
        }
    }

    private func directory(split: Bool) -> some View {
        VStack(spacing: 0) {
            if split, let result, !result.entries.isEmpty, error == nil {
                WorkspaceDirectoryHeading(summary: entryCount(result))
                    .accessibilityIdentifier("keyvalue-directory-heading")
                    .padding(.bottom, 4)
            }
            entryList(split: split)
        }
        .adminPaneCanvas(palette.grouped, enabled: !split && isWideWorkspace)
    }

    private func entryCount(_ list: NativeKVList) -> Text {
        Text("\(list.entries.count) of \(list.total) entries")
    }

    private func entryList(split: Bool) -> some View {
        List {
            if let error {
                Section { Text(verbatim: error).foregroundStyle(.secondary); Button("Retry") { Task { await load() } } }.adminPaletteRow(split ? Color.clear : palette.card, enabled: split || isWideWorkspace)
            } else if let result {
                if result.entries.isEmpty {
                    ContentUnavailableView {
                        Label(query.isEmpty && kind.isEmpty ? "No entries yet" : "No matching entries",
                              systemImage: "curlybraces")
                    } description: {
                        Text(query.isEmpty && kind.isEmpty
                             ? "Save a reusable setting, path, or reference here."
                             : "Try another key, description, or type.")
                    } actions: {
                        if !query.isEmpty || !kind.isEmpty {
                            Button("Clear filters") { query = ""; kind = "" }
                        }
                    }
                    .adminPaletteRow(Color.clear, enabled: split || isWideWorkspace)
                } else {
                    Section {
                        ForEach(result.entries) { entry in
                            let active = split && selectedKey == entry.key
                            Button {
                                selectedKey = entry.key
                                if !split { openingKey = entry.key }
                            } label: {
                                entryRow(entry, split: split)
                                    .padding(.horizontal, split ? 9 : 0)
                                    .padding(.vertical, 4)
                                    .workspaceDirectorySelection(active)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .workspaceSplitDirectoryRow(split)
                            .adminPaletteRow(split ? Color.clear : palette.card, enabled: split || isWideWorkspace)
                        }
                    } header: {
                        if !split { entryCount(result) }
                    }
                }
            }
        }
        .workspaceSplitDirectoryStyle(split, groupedInCompact: false)
        .scrollContentBackground(split || isWideWorkspace ? .hidden : .automatic)
        .widePageRail(.directory, paneOwnsBackground: split || isWideWorkspace)
        .workspacePaneLoading(result == nil && error == nil, "Loading entries…", id: "keyvalue-initial-loading")
        .refreshable { await load() }
        .accessibilityIdentifier("keyvalue-directory")
    }

    private func entryRow(_ entry: NativeKVEntry, split: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: kvSymbol(entry.kind ?? "", isProtected: entry.protected))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(entry.protected ? Color.orange : Color.accentColor)
                .frame(width: 36, height: 36)
                .background((entry.protected ? Color.orange : Color.accentColor).opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: entry.key).font(.body.weight(.semibold)).foregroundStyle(.primary)
                if let info = entry.description, !info.isEmpty {
                    Text(verbatim: info).font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
                }
                let type = entry.protected ? "Secret · Hidden" : (entry.kind ?? "Text").uppercased()
                Text(type).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !split {
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
    }

    @MainActor private func load() async {
        let original = [query, kind]
        var parameters = [URLQueryItem(name: "limit", value: "500")]
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !search.isEmpty { parameters.append(URLQueryItem(name: "q", value: search)) }
        if !kind.isEmpty { parameters.append(URLQueryItem(name: "kind", value: kind)) }
        do {
            let response: NativeKVList = try await api.request(["api", "kv"], query: parameters)
            try Task.checkCancellation()
            guard original == [query, kind] else { return }
            result = response
            error = nil
        } catch {
            if !Task.isCancelled, original == [query, kind] { self.error = error.localizedDescription }
        }
    }
}

private struct NativeKVDetail: View {
    let api: TaskManagerAPI
    let entryKey: String?
    let embedded: Bool
    let onChange: @MainActor (String?) async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.isWideWorkspace) private var isWideWorkspace
    @State private var entry: NativeKVEntry?
    @State private var editing = false
    @State private var key = ""
    @State private var kind = ""
    @State private var description = ""
    @State private var value = ""
    @State private var error: String?
    @State private var loading = false
    @State private var mutating = false
    @State private var needsRefresh = false
    @State private var confirming: DestructiveAction?
    @State private var copiedContext: String?
    @State private var copiedValue = false
    private enum DestructiveAction: String, Identifiable {
        case delete, rename
        var id: Self { self }
    }

    private var showsEditor: Bool { entryKey == nil || editing }
    private var cleanKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var editingSecret: Bool { entry?.protected == true || kind == "secret" }
    private var validDraft: Bool {
        !cleanKey.isEmpty && ![".", ".."].contains(cleanKey) && cleanKey.unicodeScalars.count <= 256 &&
        !cleanKey.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
        description.unicodeScalars.count <= 2000 && value.utf8.count <= 512 * 1024
    }

    var body: some View {
        Group {
            if entryKey == nil || entry != nil {
                Form {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            if let entry {
                                Text(verbatim: entry.key)
                                    .font(.title2.weight(.semibold))
                                    .textSelection(.disabled)
                                    .accessibilityIdentifier("kv-detail-title")
                            }
                            Label(editingSecret ? "Protected entry" : (entry == nil ? "New entry" : "Stored entry"),
                                  systemImage: kvSymbol(kind, isProtected: editingSecret))
                                .foregroundStyle(editingSecret ? Color.orange : Color.accentColor)
                                .font(.subheadline.weight(.semibold))
                            if let changed = entry?.updatedAt {
                                Text("Updated " + Date(timeIntervalSince1970: changed).formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace)
                    if showsEditor {
                        editingFields
                    } else if let entry {
                        readOnlyFields(entry)
                    }
                    if let entry, !showsEditor {
                        Section("Reference") {
                            Button("Copy key", systemImage: "doc.on.doc") { copy(entry.key) }
                            Button("Copy reference", systemImage: "link") { copy("{{kv:\(entry.key)}}") }
                            if entry.kind == "json" {
                                Button("Copy JSON reference", systemImage: "curlybraces") { copy("{{kv-json:\(entry.key)}}") }
                            }
                            if let copiedContext { Text(copiedContext).font(.footnote).foregroundStyle(.secondary) }
                        }
                        .adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace)
                        Section("Manage entry") {
                            Button("Delete entry", systemImage: "trash", role: .destructive) { confirming = .delete }
                        }
                        .adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace)
                    }
                    if let error { Section { Text(verbatim: error).foregroundStyle(.red) }.adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace) }
                }
                .scrollContentBackground(embedded || isWideWorkspace ? .hidden : .automatic)
                .disabled(mutating || needsRefresh)
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn’t open entry", systemImage: "exclamationmark.circle")
                } description: { Text(verbatim: error) } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else {
                ProgressView("Opening entry…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if embedded, entry != nil {
                HStack(spacing: 10) {
                    Spacer()
                    if editing && !needsRefresh {
                        Button("Cancel", action: cancelEdit).disabled(mutating)
                    }
                    actionButton
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(WorkspacePaneSurface(palette.grouped))
            }
        }
        .widePageRail(.settings, paneOwnsBackground: embedded || isWideWorkspace)
        .adminPaneCanvas(palette.grouped, enabled: !embedded && isWideWorkspace)
        .modifier(KeyValueDetailNavigationTitle(title: entry?.key ?? entryKey ?? "New entry",
                                               embedded: embedded))
        .toolbar {
            if !embedded, entryKey == nil || entry != nil {
                if showsEditor && !needsRefresh {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", action: cancelEdit).disabled(mutating)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { actionButton }
            }
        }
        .confirmationDialog(confirming == .delete ? "Delete this entry?" : "Rename this entry?",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { action in
            switch action {
            case .delete: Button("Delete entry", role: .destructive) { Task { await deleteEntry() } }
            case .rename: Button("Rename and save") { Task { await save() } }
            }
        } message: { _ in
            Text("Existing references to the old key may stop working.")
        }
        .task { if entryKey != nil && entry == nil { await load() } }
    }

    @ViewBuilder private var actionButton: some View {
        if needsRefresh {
            Button("Reload") { Task { await refreshAfterUncertainWrite() } }
        } else if showsEditor {
            Button(mutating ? "Saving…" : "Save") {
                if let entry, cleanKey != entry.key { confirming = .rename }
                else { Task { await save() } }
            }
            .disabled(mutating || loading || !validDraft || (entryKey != nil && entry == nil))
        } else if entry != nil {
            Button("Edit") { editing = true }
                .accessibilityIdentifier("kv-edit")
        }
    }

    @ViewBuilder private var editingFields: some View {
        Section("Entry details") {
            TextField("Key", text: $key).autocorrectionDisabled().textInputAutocapitalization(.never)
            if entry?.protected != true {
                Picker("Kind", selection: $kind) {
                    ForEach(kvTypes, id: \.self) { Text($0.isEmpty ? "Automatic" : $0.capitalized).tag($0) }
                }
            } else {
                LabeledContent("Kind", value: "Secret")
            }
            TextField("Description", text: $description, axis: .vertical).lineLimit(2...4)
        }
        .adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace)
        Section(editingSecret ? "Replacement value" : "Value") {
            if editingSecret {
                SecureField(entry?.protected == true ? "Leave blank to keep current secret" : "Secret value", text: $value)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .privacySensitive()
                if entry?.protected == true {
                    Label("Stored value stays hidden", systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                TextEditor(text: $value).font(.system(.body, design: .monospaced))
                    .scrollContentBackground(embedded || isWideWorkspace ? .hidden : .automatic)
                    .frame(minHeight: 120).autocorrectionDisabled().textInputAutocapitalization(.never)
            }
        }
        .adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace)
    }

    @ViewBuilder private func readOnlyFields(_ entry: NativeKVEntry) -> some View {
        Section("Entry details") {
            LabeledContent("Kind", value: entry.protected ? "Secret" : (entry.kind ?? "Text").capitalized)
            if let description = entry.description, !description.isEmpty {
                Text(verbatim: description).foregroundStyle(.secondary)
            }
        }
        .adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace)
        Section("Value") {
            if entry.protected {
                Label("Stored value stays hidden", systemImage: "lock").foregroundStyle(.secondary)
                    .accessibilityIdentifier("kv-value-hidden")
            } else if let value = entry.value, !value.isEmpty {
                Text(verbatim: value).font(.system(.body, design: .monospaced))
                Button(copiedValue ? "Value copied" : "Copy Value",
                       systemImage: copiedValue ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.setItems([["public.utf8-plain-text": value]], options: [.localOnly: true])
                    copiedValue = true
                }
                .accessibilityIdentifier("kv-copy-value")
            } else {
                Text("Empty").foregroundStyle(.secondary)
            }
        }
        .adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace)
    }

    private func apply(_ entry: NativeKVEntry) {
        self.entry = entry
        copiedValue = false
        copiedContext = nil
        key = entry.key
        kind = entry.kind ?? ""
        description = entry.description ?? ""
        value = entry.protected ? "" : entry.value ?? ""
    }

    private func cancelEdit() {
        if let entry {
            apply(entry)
            editing = false
            error = nil
        } else {
            dismiss()
        }
    }

    @MainActor private func load() async {
        guard let entryKey else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let response: NativeKVEntry = try await api.request(["api", "kv", entryKey])
            try Task.checkCancellation()
            guard response.key == entryKey else { throw TaskManagerAPI.Failure.invalidResponse }
            apply(response)
        } catch {
            if !Task.isCancelled {
                entry = nil
                self.error = error.localizedDescription
            }
        }
    }

    @MainActor private func save() async {
        guard !mutating, !needsRefresh, validDraft else { return }
        mutating = true
        error = nil
        defer { mutating = false }
        var fields = ["description": description, "kind": entry?.protected == true ? "secret" : kind]
        if entry?.protected != true || !value.isEmpty { fields["value"] = value }
        do {
            var path = ["api", "kv"]
            if let entry {
                path.append(entry.key)
                if cleanKey != entry.key { fields["new_key"] = cleanKey }
            } else {
                fields["key"] = cleanKey
            }
            let response: NativeKVEntry = try await api.request(path, method: entry == nil ? "POST" : "PATCH",
                                                               body: try JSONEncoder().encode(fields))
            guard response.key == cleanKey, !editingSecret || response.protected else {
                throw TaskManagerAPI.Failure.invalidResponse
            }
            if entryKey == nil {
                value = ""
                await onChange(response.key)
                dismiss()
            } else {
                apply(response)
                editing = false
                await onChange(response.key)
            }
        } catch { showMutationFailure(error) }
    }

    @MainActor private func deleteEntry() async {
        guard !mutating, !needsRefresh, let entry else { return }
        mutating = true
        error = nil
        defer { mutating = false }
        struct Response: Decodable { let deleted: String }
        do {
            let response: Response = try await api.request(["api", "kv", entry.key], method: "DELETE")
            guard response.deleted == entry.key else { throw TaskManagerAPI.Failure.invalidResponse }
            await onChange(nil)
            if !embedded { dismiss() }
        } catch { showMutationFailure(error) }
    }

    @MainActor private func showMutationFailure(_ error: Error) {
        if TaskManagerAPI.sendResultIsUncertain(error) {
            self.error = "The server’s response could not be verified. Reload and check the key before trying again."
            needsRefresh = true
        } else {
            // A server rejection may echo user input. Never surface its
            // detail if a protected value was supplied.
            self.error = editingSecret ? "The server rejected the secret update." : error.localizedDescription
        }
    }

    @MainActor private func refreshAfterUncertainWrite() async {
        await onChange(nil)
        if !embedded { dismiss() }
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        copiedContext = "Copied"
    }
}


private struct KeyValueDetailNavigationTitle: ViewModifier {
    let title: String
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded { content }
        else { content.navigationTitle(title).navigationBarTitleDisplayMode(.inline) }
    }
}
