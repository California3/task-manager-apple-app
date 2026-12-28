import Foundation

struct NativeWorkspaceSettingsLock: Decodable {
    let locked: Bool
    let pid: Int?
    let bootTime: Double?
    let defaultInUse: Bool?
}

private struct SettingsUnlockReceipt: Decodable {
    let token: String
}

private struct SettingsSaveReceipt: Decodable {
    let ok: Bool
}

struct NativeSettingsSnapshot: Decodable {
    struct Item: Decodable, Identifiable {
        let name: String
        let group: String
        let kind: String
        let description: String
        let value: String?
        let defaultValue: String?
        let source: String
        let isSensitive: Bool
        let isSet: Bool
        var id: String { name }

        private enum Wire: String, CodingKey {
            case name, group, type, value, source, desc, set
            case defaultValue = "default"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Wire.self)
            name = try c.decode(String.self, forKey: .name)
            group = try c.decode(String.self, forKey: .group)
            kind = try c.decode(String.self, forKey: .type)
            description = (try? c.decode(String.self, forKey: .desc)) ?? ""
            let origin = try? c.decode(String.self, forKey: .source)
            source = ["default", "env", "file"].contains(origin ?? "") ? origin ?? "" : ""
            isSet = (try? c.decode(Bool.self, forKey: .set)) ?? false
            // Older servers advertise some credentials as ordinary strings.
            // Don't decode those values or defaults into the UI state.
            let credentialName = name.range(
                of: "(^|_)(KEY|KEYS|TOKEN|TOKENS|SECRET|SECRETS|PASSWORD|PASSWD|PWD|PASS|PAT|AUTH|CREDENTIALS?|COOKIE|BEARER|PRIVATE|CERT|CERTIFICATE|DSN|HEADERS?|ARGS|ENV_VARS)(_|$)",
                options: [.regularExpression, .caseInsensitive]
            ) != nil
            let credentialDescription = kind == "str" && description.range(
                of: "api[ -]?key|access token|bearer|password|credential|client secret|private key|authorization",
                options: [.regularExpression, .caseInsensitive]
            ) != nil
            let hidesValue = kind == "secret" || credentialName || credentialDescription
            let raw = hidesValue ? nil : Self.scalar(c, key: .value)
            let fallback = hidesValue ? nil : Self.scalar(c, key: .defaultValue)
            let containsCredential = [raw, fallback].compactMap { $0 }.contains { Self.looksLikeCredential($0) }
            isSensitive = hidesValue || containsCredential
            value = isSensitive ? nil : raw
            defaultValue = isSensitive ? nil : fallback
        }

        private static func scalar(_ c: KeyedDecodingContainer<Wire>, key: Wire) -> String? {
            if let s = try? c.decode(String.self, forKey: key) { return s }
            if let b = try? c.decode(Bool.self, forKey: key) { return b ? "1" : "0" }
            if let n = try? c.decode(Int.self, forKey: key) { return String(n) }
            if let n = try? c.decode(Double.self, forKey: key) { return String(n) }
            return nil
        }

        private static func looksLikeCredential(_ raw: String) -> Bool {
            let url = URLComponents(string: raw)
            if url?.user != nil || url?.password != nil { return true }
            return raw.range(
                of: #"(?i)(bearer\s+|(?:token|secret|password|api[_-]?key|signature)=|-----BEGIN .*PRIVATE KEY-----|(?:gh[pousr]_|sk-|xox[baprs]-|AIza)[A-Za-z0-9_-]{8,})"#,
                options: .regularExpression
            ) != nil
        }

        var editable: Bool {
            !isSensitive && ["str", "bool", "int", "float"].contains(kind) &&
            name.range(of: #"^[A-Z_][A-Z0-9_]*$"#, options: .regularExpression) != nil
        }
        var effectiveValue: String? { source == "default" ? defaultValue : value }
        func display(_ raw: String?) -> String {
            guard let raw else { return "—" }
            if kind == "bool" { return enabled(raw) ? "On" : "Off" }
            return raw.isEmpty ? "Empty" : raw
        }
        func enabled(_ raw: String) -> Bool {
            ["1", "true", "yes", "on"].contains(raw.lowercased())
        }
        func accepts(_ raw: String) -> Bool {
            guard editable, raw.utf8.count <= 32_768 else { return false }
            if raw.isEmpty { return true } // Legacy API: remove file override.
            switch kind {
            case "int": return Int(raw) != nil
            case "float": return Double(raw)?.isFinite == true
            case "bool": return raw == "0" || raw == "1"
            default: return true
            }
        }
    }

    let items: [Item]
}

extension TaskManagerAPI {
    func nativeSettingsSnapshot(token: String) async throws -> NativeSettingsSnapshot {
        guard !token.isEmpty else { throw Failure.invalidResponse }
        return try await request(["api", "settings"], headers: ["X-Settings-Token": token])
    }

    func nativeSettingsUnlock(_ password: String) async throws -> String {
        let result: SettingsUnlockReceipt = try await request(["api", "settings", "unlock"], method: "POST",
                                                              body: JSONEncoder().encode(["password": password]))
        guard !result.token.isEmpty, !result.token.contains("\r"), !result.token.contains("\n") else { throw Failure.invalidResponse }
        return result.token
    }

    func automaticSettingsToken() async throws -> String? {
        try await privilegeSession.settings(using: privilegedCredentials.adminKey) { key in
            try await self.nativeSettingsUnlock(key)
        }
    }

    func nativeWorkspaceSettingsLock() async throws -> NativeWorkspaceSettingsLock {
        try await request(["api", "settings", "lock"])
    }

    func saveNativeWorkspaceSettings(_ fields: [String: String], token: String, configuration: [String: NativeSettingsSnapshot.Item]) async throws {
        guard !token.isEmpty, !fields.isEmpty,
              fields.allSatisfy({ name, input in
                  configuration[name]?.accepts(input) == true
              }) else { throw Failure.invalidResponse }
        let result: SettingsSaveReceipt = try await request(["api", "settings"], method: "PUT",
                                                            body: JSONEncoder().encode(["settings": fields]),
                                                            headers: ["X-Settings-Token": token])
        guard result.ok else { throw Failure.invalidResponse }
    }
}

#if os(iOS)
import SwiftUI

struct NativeWorkspaceSettingsView: View {
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.isWideWorkspace) private var isWideWorkspace
    let api: TaskManagerAPI
    @State private var adminKey = ""
    @State private var attemptedAutomaticUnlock = false
    @State private var token: String?
    @State private var metadata: NativeWorkspaceSettingsLock?
    @State private var configuration: [String: NativeSettingsSnapshot.Item] = [:]
    @State private var configurationNotice: String?
    @State private var loadingConfiguration = false
    @State private var edits: [String: String] = [:]
    @State private var busy = false
    @State private var error: String?
    @State private var notice: String?
    @State private var operation = UUID()

    private struct Page: Hashable {
        let id: String
        var rawValue: String {
            switch id {
            case "Claudes": "Agents & Workers"
            case "Wiki": "Wiki Runtime"
            default: id
            }
        }
        static let server = Page(id: "Server")
        static let initial = [server, Page(id: "Claudes"), Page(id: "Executors"),
                              Page(id: "Wiki"), Page(id: "CloudML")]
        var icon: String {
            switch id {
            case "Server": "server.rack"
            case "Claudes": "person.2"
            case "Executors": "terminal"
            case "Wiki": "book"
            case "CloudML": "cloud"
            case "Files": "folder"
            case "Todos": "checklist"
            case "Mails": "envelope"
            case "Updates", "Release": "arrow.down.circle"
            default: "slider.horizontal.3"
            }
        }
        var section: String {
            if id.hasPrefix("Claudes/") || ["Wiki", "Subagent Router"].contains(id) { return "Agents" }
            if ["CloudML", "Claude Code", "Codex CLI"].contains(id) { return "Providers" }
            return "Runtime"
        }
        var summary: String? {
            id == "Server" ? "Connection, process status, and server configuration" : nil
        }
    }

    private var pages: [Page] {
        guard !settingOrder.isEmpty else { return Page.initial }
        var used: Set<String> = ["Server"]
        return [Page.server] + settingOrder.compactMap {
            guard let group = configuration[$0]?.group, !group.isEmpty, used.insert(group).inserted else { return nil }
            return Page(id: group)
        }
    }
    @State private var settingOrder: [String] = []
    @State private var confirmingSave = false
    @State private var pendingSave: [String: String] = [:]
    @Environment(\.scenePhase) private var scenePhase

    @State private var selected: Page = .server
    @State private var destination: Page?
    @FocusState private var focusedKey: String?

    var body: some View {
        ModuleSplitViewport { layout in
            Group {
                if layout.split {
                    layout.columns {
                        directory(split: true)
                    } detail: {
                        detail(selected, split: true)
                    }
                } else {
                    directory(split: false)
                }
            }

        }
        .navigationTitle("Server Settings")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $destination) { page in
            ModuleSplitViewport { layout in
                if layout.split {
                    layout.columns {
                        directory(split: true)
                    } detail: {
                        detail(selected, split: true)
                    }
                } else {
                    detail(page, split: false)
                }
            }
            .onAppear { selected = page }
            .navigationTitle(page.rawValue)
            .navigationBarTitleDisplayMode(.inline)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { clearSession() }
        }
        .task {
            do {
                metadata = try await api.nativeWorkspaceSettingsLock()
                if metadata?.locked == true, !attemptedAutomaticUnlock, !api.privilegedCredentials.adminKey.isEmpty {
                    attemptedAutomaticUnlock = true
                    await unlockAutomatically()
                }
            } catch {
                if !Task.isCancelled { serverError = "Couldn’t load server status." }
            }
        }
    }

    @State private var serverError: String?

    private func directory(split: Bool) -> some View {
        List {
            ForEach(["Runtime", "Agents", "Providers"], id: \.self) { group in
                if pages.contains(where: { $0.section == group }) {
                WorkspaceDirectorySection(plainOnCatalyst: split) {
                    ForEach(pages.filter { $0.section == group }, id: \.self) { page in
                    if split {
                        Button {
                            focusedKey = nil
                            selected = page
                        } label: {
                            directoryLabel(page)
                                .padding(.horizontal, 8)
                                .workspaceDirectorySelection(selected == page)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected == page ? .isSelected : [])
                        .workspaceSplitDirectoryRow()
                        .accessibilityIdentifier("workspace-settings-page-" + page.id)
                    } else {
                        Button {
                            selected = page
                            destination = page
                        } label: {
                            HStack {
                                directoryLabel(page)
                                Spacer()
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("workspace-settings-page-" + page.id)
                        .adminPaletteRow(palette.card, enabled: split || isWideWorkspace)
                    }
                    }
                } header: { Text(group) }
                }
            }
        }
        .workspaceSplitDirectoryStyle(split)
        .scrollContentBackground(split || isWideWorkspace ? .hidden : .automatic)
        .adminPaneCanvas(palette.grouped, enabled: !split && isWideWorkspace)
        .accessibilityIdentifier("server-settings-categories")
    }

    private func directoryLabel(_ page: Page) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(page.rawValue).font(.body.weight(.semibold)).foregroundStyle(.primary)
                if let summary = page.summary { Text(summary).font(.caption).foregroundStyle(.secondary) }
            }
        } icon: {
            Image(systemName: page.icon)
                .symbolVariant(.none)
                .foregroundStyle(Color.accentColor)
        }
        .padding(.vertical, 6)
    }

    private var plaintextWarning: some View {
        Label("HTTP is unencrypted. The server admin key and settings requests can be read on the network. Use only on a trusted network.", systemImage: "exclamationmark.shield")
            .font(.footnote).foregroundStyle(.orange)
            .accessibilityIdentifier("workspace-settings-http-warning")
    }

    private func detail(_ page: Page, split: Bool) -> some View {
        let pageItems = settingOrder.compactMap { configuration[$0] }.filter { $0.group == page.id }
        let pageEdits = edits.filter { key, _ in pageItems.contains { $0.id == key } }
        return Form {
            if split {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(page.rawValue, systemImage: page.icon)
                            .font(.title2.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        if let summary = page.summary {
                            Text(summary).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .adminPaletteRow(palette.card, enabled: split || isWideWorkspace)
            }
            if api.baseURL.scheme == "http" { Section { plaintextWarning }.adminPaletteRow(palette.card, enabled: split || isWideWorkspace) }
            if page == .server {
                Section("Connection and process status") {
                    LabeledContent("Transport", value: api.baseURL.scheme?.uppercased() ?? "—")
                    if let metadata {
                        if let pid = metadata.pid { LabeledContent("Process ID", value: String(pid)) }
                        if let boot = metadata.bootTime {
                            LabeledContent("Started") { Text(Date(timeIntervalSince1970: boot), format: .dateTime) }
                        }
                        if metadata.defaultInUse == true {
                            Label("The server reports that its default admin key is in use.",
                                  systemImage: "exclamationmark.shield").font(.footnote).foregroundStyle(.orange)
                        }
                    } else if let serverError {
                        Text(serverError).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ProgressView("Loading server status…")
                    }
                }
                .adminPaletteRow(palette.card, enabled: split || isWideWorkspace)
            }
            if token == nil && busy {
                Section { ProgressView("Unlocking server settings…").accessibilityIdentifier("server-admin-unlocking") }.adminPaletteRow(palette.card, enabled: split || isWideWorkspace)
            } else if token == nil {
                Section {
                    SecureField("Server admin key", text: $adminKey)
                        .focused($focusedKey, equals: "unlock")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await unlock() } }
                    Button("Unlock", systemImage: "lock.open") { Task { await unlock() } }
                        .disabled(adminKey.isEmpty)
                } header: {
                    Text("Unlock server settings")
                } footer: {
                    Text("This unlocks the Task Manager server only. It does not change this device’s accounts or Codex subscription.")
                }
                .adminPaletteRow(palette.card, enabled: split || isWideWorkspace)
            } else {
                if loadingConfiguration {
                    Section { ProgressView("Reading server configuration…") }.adminPaletteRow(palette.card, enabled: split || isWideWorkspace)
                } else if let configurationNotice {
                    Section {
                        Label(configurationNotice, systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Retry", systemImage: "arrow.clockwise") {
                            if let token { Task { await loadConfiguration(token, operation: operation) } }
                        }
                    }
                    .adminPaletteRow(palette.card, enabled: split || isWideWorkspace)
                }
                if !pageItems.isEmpty {
                    Section("Configuration") {
                        ForEach(pageItems) { item in settingRow(item) }
                    }
                    .adminPaletteRow(palette.card, enabled: split || isWideWorkspace)
                }
                if !pageEdits.isEmpty {
                    Section {
                        Button("Save changes", systemImage: "checkmark") {
                            pendingSave = pageEdits
                            confirmingSave = true
                        }
                        .disabled(!pageEdits.allSatisfy { key, value in configuration[key]?.accepts(value) == true })
                        Button("Discard changes", role: .destructive) {
                            for key in pageEdits.keys { edits.removeValue(forKey: key) }
                        }
                    } footer: {
                        Text("Some server changes take effect only after a restart. The app won’t restart the server.")
                    }
                    .adminPaletteRow(palette.card, enabled: split || isWideWorkspace)
                }
                Button("Lock settings", systemImage: "lock") { clearSession() }
                    .adminPaletteRow(palette.card, enabled: split || isWideWorkspace)
            }
            if busy { ProgressView().adminPaletteRow(palette.card, enabled: split || isWideWorkspace) }
            if let error { Text(error).font(.footnote).foregroundStyle(.red).adminPaletteRow(palette.card, enabled: split || isWideWorkspace) }
            if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary).adminPaletteRow(palette.card, enabled: split || isWideWorkspace) }
        }
        .disabled(busy)
        .alert("Save server configuration?", isPresented: $confirmingSave) {
            Button("Cancel", role: .cancel) { pendingSave = [:] }
            Button("Save") {
                let changes = pendingSave
                pendingSave = [:]
                Task { await save(changes) }
            }
        } message: {
            Text("Only the (pendingSave.count) changed fields will be sent. The server will not be restarted.")
        }
        // The split pane paints one grouped surface through its safe-area edges.
        // Margins belong to the scroll content so the cards never touch those edges.
        .modifier(ServerSettingsFormMargins(split: split))
        .widePageRail(.settings, paneOwnsBackground: split || isWideWorkspace)
        .adminPaneCanvas(palette.grouped, enabled: !split && isWideWorkspace)
        .accessibilityIdentifier("workspace-settings-detail-" + page.id)
    }

    private func settingRow(_ item: NativeSettingsSnapshot.Item) -> some View {
        let draft = Binding<String>(
            get: { edits[item.id] ?? item.effectiveValue ?? "" },
            set: {
                // Empty on this endpoint means remove the override; that
                // is a separate explicit action, never implicit while typing.
                edits[item.id] = $0 == item.effectiveValue ? nil : $0
            }
        )
        return VStack(alignment: .leading, spacing: 7) {
            Text(item.name).font(.subheadline.weight(.semibold).monospaced())
                .textSelection(.enabled)
            if !item.description.isEmpty {
                Text(item.description).font(.caption).foregroundStyle(.secondary)
            }
            if item.isSensitive {
                LabeledContent("Credential", value: item.isSet ? "Set · hidden" : "Not set")
                    .font(.footnote)
            } else {
                let source = switch item.source {
                case "file": "Settings file"
                case "env": "Environment"
                case "default": "Default"
                default: "Unknown"
                }
                LabeledContent("Current value", value: item.display(item.effectiveValue))
                    .font(.footnote)
                    .accessibilityIdentifier("server-setting-current-" + item.id)
                LabeledContent("Source", value: source)
                    .font(.caption).foregroundStyle(.secondary)
                if let defaultValue = item.defaultValue {
                    LabeledContent("Schema default", value: item.display(defaultValue))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if item.editable {
                    if item.kind == "bool" {
                        Toggle("Override", isOn: Binding(
                            get: { item.enabled(draft.wrappedValue) },
                            set: { draft.wrappedValue = $0 ? "1" : "0" }
                        ))
                        .accessibilityIdentifier("workspace-setting-" + item.id)
                    } else {
                        TextField("Override", text: draft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(item.kind == "int" || item.kind == "float" ? .numbersAndPunctuation : .default)
                            .focused($focusedKey, equals: item.id)
                            .accessibilityIdentifier("workspace-setting-" + item.id)
                    }
                    if edits[item.id] == "" {
                        Label("Clearing will remove the file override when saved.", systemImage: "arrow.uturn.backward")
                            .font(.caption).foregroundStyle(.orange)
                    } else if let draftValue = edits[item.id], !item.accepts(draftValue) {
                        Text("Enter a value in the supported format.").font(.caption).foregroundStyle(.red)
                    }
                    if item.source != "default", edits[item.id] != "" {
                        Button("Revert file override") { edits[item.id] = "" }
                            .font(.footnote).buttonStyle(.borderless)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @MainActor private func loadConfiguration(_ access: String, operation expected: UUID) async {
        guard expected == operation, !loadingConfiguration else { return }
        loadingConfiguration = true
        configurationNotice = nil
        defer { if expected == operation { loadingConfiguration = false } }
        do {
            let response = try await api.nativeSettingsSnapshot(token: access)
            guard expected == operation else { return }
            configuration = response.items.reduce(into: [:]) { $0[$1.id] = $1 }
            var used: Set<String> = []
            settingOrder = response.items.map(\.id).filter { used.insert($0).inserted }
            if settingOrder.isEmpty { configurationNotice = "The server returned no settings." }
        } catch TaskManagerAPI.Failure.http(401) {
            await api.privilegeSession.forgetSettingsToken(access)
            if expected == operation {
                clearSession()
                error = "The unlock expired. Unlock again to continue."
            }
        } catch {
            if expected == operation {
                configurationNotice = "Couldn’t read the current settings. Try again."
            }
        }
    }

    private func clearSession() {
        Task { await api.privilegeSession.reset() }
        operation = UUID()
        busy = false
        notice = nil
        error = nil
        adminKey = ""
        token = nil
        configuration = [:]
        configurationNotice = nil
        loadingConfiguration = false
        settingOrder = []
        pendingSave = [:]
        confirmingSave = false
        edits = [:]
    }

    @MainActor private func unlockAutomatically() async {
        guard !busy else { return }
        busy = true
        let current = operation
        defer { if operation == current { busy = false } }
        do {
            guard let access = try await api.automaticSettingsToken(), operation == current else { return }
            token = access
            await loadConfiguration(access, operation: current)
        } catch TaskManagerAPI.Failure.http(401) {
            if operation == current { error = "Saved Admin key was rejected. Unlock manually or update Servers." }
        } catch TaskManagerAPI.Failure.http(429) {
            if operation == current { error = "Too many attempts. Try again later." }
        } catch {
            if operation == current { self.error = "Automatic admin authentication failed. Unlock manually." }
        }
    }

    @MainActor private func unlock() async {
        guard !busy, !adminKey.isEmpty else { return }
        focusedKey = nil
        busy = true
        error = nil
        notice = nil
        let suppliedKey = adminKey
        adminKey = ""
        let current = operation
        defer { if operation == current { busy = false } }
        do {
            let access = try await api.nativeSettingsUnlock(suppliedKey)
            guard operation == current else { return }
            await api.privilegeSession.installSettingsToken(access)
            token = access
            await loadConfiguration(access, operation: current)
        } catch TaskManagerAPI.Failure.http(401) {
            if operation == current { error = "Unlock failed. Check the server admin key." }
        } catch TaskManagerAPI.Failure.http(429) {
            if operation == current { error = "Too many attempts. Try again later." }
        } catch {
            if operation == current { self.error = "Couldn’t load the server settings." }
        }
    }

    @MainActor private func save(_ changes: [String: String]) async {
        guard !busy, let token, !changes.isEmpty else { return }
        busy = true
        error = nil
        notice = nil
        let current = operation
        defer { if operation == current { busy = false } }
        do {
            try await api.saveNativeWorkspaceSettings(changes, token: token, configuration: configuration)
            guard operation == current else { return }
            for key in changes.keys { edits.removeValue(forKey: key) }
            notice = "Saved. Some changes may require a server restart."
            await loadConfiguration(token, operation: current)
        } catch TaskManagerAPI.Failure.http(401) {
            guard operation == current else { return }
            clearSession()
            error = "The unlock expired. Unlock again to continue."
        } catch {
            if operation == current {
                self.error = "Save was not confirmed. Reopen Settings to verify the values before retrying."
            }
        }
    }
}
private struct ServerSettingsFormMargins: ViewModifier {
    let split: Bool

    func body(content: Content) -> some View {
        if split {
            content.contentMargins(.vertical, 14, for: .scrollContent)
        } else {
            content
        }
    }
}
#endif
