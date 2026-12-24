import SwiftUI

/// These records deliberately ignore response headers and keep the stored URL out
/// of presentation, accessibility, and the draft. Both may contain credentials.
private struct MailWebhookRecord: Decodable, Identifiable, Equatable {
    let id: String
    let ruleID: String?
    let alias: String
    let storedURL: String
    let hasStoredHeaders: Bool
    let enabled: Bool?
    let sendRaw: Bool?
    let clearMarkdown: Bool
    let renderMarkdown: Bool
    let updatedAt: Double?

    private enum CodingKeys: String, CodingKey {
        case id, alias, url, headersJson, enabled, sendRaw, clearMarkdown, renderMarkdown, updatedAt
        case ruleID = "ruleId"
    }

    private struct HeaderKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        ruleID = try values.decodeIfPresent(String.self, forKey: .ruleID)
        alias = try values.decodeIfPresent(String.self, forKey: .alias) ?? ""
        storedURL = try values.decode(String.self, forKey: .url)
        if let keys = try? values.nestedContainer(keyedBy: HeaderKey.self, forKey: .headersJson) {
            hasStoredHeaders = !keys.allKeys.isEmpty
        } else {
            hasStoredHeaders = true // Do not replace a destination if secret headers cannot be ruled out.
        }
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled)
        sendRaw = try values.decodeIfPresent(Bool.self, forKey: .sendRaw)
        clearMarkdown = try values.decodeIfPresent(Bool.self, forKey: .clearMarkdown) ?? false
        renderMarkdown = try values.decodeIfPresent(Bool.self, forKey: .renderMarkdown) ?? false
        updatedAt = try values.decodeIfPresent(Double.self, forKey: .updatedAt)
    }

    var title: String { alias.isEmpty ? "Unnamed webhook" : alias }
}

private struct MailWebhookPatch: Encodable {
    var alias: String?
    var url: String?
    var enabled: Bool?
    var sendRaw: Bool?
    var clearMarkdown: Bool?
    var renderMarkdown: Bool?

    private enum CodingKeys: String, CodingKey {
        case alias, url, enabled
        case sendRaw = "send_raw", clearMarkdown = "clear_markdown", renderMarkdown = "render_markdown"
    }

    var isEmpty: Bool {
        alias == nil && url == nil && enabled == nil && sendRaw == nil && clearMarkdown == nil && renderMarkdown == nil
    }

    func matches(_ saved: MailWebhookRecord, original: MailWebhookRecord) -> Bool {
        saved.id == original.id && saved.ruleID == original.ruleID
            && saved.alias == (alias ?? original.alias)
            && saved.storedURL == (url ?? original.storedURL)
            && saved.enabled == (enabled ?? original.enabled)
            && saved.sendRaw == (sendRaw ?? original.sendRaw)
            && saved.clearMarkdown == (clearMarkdown ?? original.clearMarkdown)
            && saved.renderMarkdown == (renderMarkdown ?? original.renderMarkdown)
            && saved.hasStoredHeaders == original.hasStoredHeaders
    }
}

private enum MailWebhookScope {
    case rule(String)
    case endpoints

    var isRule: Bool { if case .rule = self { return true }; return false }

    var title: String {
        switch self {
        case .rule: "Rule Webhooks"
        case .endpoints: "Webhook Destinations"
        }
    }

    var listPath: [String] {
        switch self {
        case .rule(let rule): ["api", "mails", "rules", rule, "webhooks"]
        case .endpoints: ["api", "mails", "webhook-endpoints"]
        }
    }

    func editPath(_ id: String) -> [String] {
        switch self {
        case .rule: ["api", "mails", "rule-webhooks", id]
        case .endpoints: listPath + [id]
        }
    }
}

private enum MailWebhookSaveError: Error {
    case stale
}

private extension TaskManagerAPI {
    func configuredMailWebhooks(_ scope: MailWebhookScope) async throws -> [MailWebhookRecord] {
        struct RuleList: Decodable { let webhooks: [MailWebhookRecord] }
        struct EndpointList: Decodable { let endpoints: [MailWebhookRecord] }
        switch scope {
        case .rule(let rule):
            let result: RuleList = try await request(scope.listPath)
            return result.webhooks.filter { $0.ruleID == rule }
        case .endpoints:
            let result: EndpointList = try await request(scope.listPath)
            return result.endpoints
        }
    }

    func createMailWebhook(_ draft: MailWebhookPatch, scope: MailWebhookScope) async throws -> [MailWebhookRecord] {
        guard let url = draft.url, let alias = draft.alias else { throw Failure.invalidResponse }
        let receipt: MailWebhookRecord = try await request(scope.listPath, method: "POST",
                                                           body: JSONEncoder().encode(draft))
        guard !receipt.id.isEmpty else { throw Failure.invalidResponse }
        let refreshed = try await configuredMailWebhooks(scope)
        guard refreshed.contains(where: {
            $0.id == receipt.id && $0.alias == alias && $0.storedURL == url
                && !$0.hasStoredHeaders && $0.clearMarkdown == draft.clearMarkdown
                && $0.renderMarkdown == draft.renderMarkdown
                && (!scope.isRule || ($0.enabled == false && $0.sendRaw == true))
        }) else { throw Failure.invalidResponse }
        return refreshed
    }

    func deleteMailWebhook(_ original: MailWebhookRecord, scope: MailWebhookScope) async throws -> [MailWebhookRecord] {
        let current = try await configuredMailWebhooks(scope)
        guard current.first(where: { $0.id == original.id }) == original else { throw MailWebhookSaveError.stale }
        struct Reply: Decodable { let deleted: String?; let ok: Bool? }
        let reply: Reply = try await request(scope.editPath(original.id), method: "DELETE")
        if scope.isRule {
            guard reply.deleted == original.id else { throw Failure.invalidResponse }
        } else {
            guard reply.ok == true else { throw Failure.invalidResponse }
        }
        let refreshed = try await configuredMailWebhooks(scope)
        guard !refreshed.contains(where: { $0.id == original.id }) else { throw Failure.invalidResponse }
        return refreshed
    }

    func testMailWebhook(_ original: MailWebhookRecord, scope: MailWebhookScope) async throws -> (Bool, Int?, [MailWebhookRecord], MailWebhookRecord) {
        let current = try await configuredMailWebhooks(scope)
        guard current.first(where: { $0.id == original.id }) == original else { throw MailWebhookSaveError.stale }
        struct Reply: Decodable {
            let ok: Bool
            let status: Int?
            let webhook: MailWebhookRecord?
        }
        let reply: Reply = try await request(scope.editPath(original.id) + ["test"], method: "POST", timeout: 45)
        if scope.isRule {
            guard let updated = reply.webhook, MailWebhookPatch().matches(updated, original: original)
            else { throw Failure.invalidResponse }
        }
        let refreshed = try await configuredMailWebhooks(scope)
        guard let updated = refreshed.first(where: { $0.id == original.id }),
              MailWebhookPatch().matches(updated, original: original)
        else { throw Failure.invalidResponse }
        return (reply.ok, reply.status, refreshed, updated)
    }

    func saveMailWebhook(_ original: MailWebhookRecord, patch: MailWebhookPatch,
                         scope: MailWebhookScope) async throws -> [MailWebhookRecord] {
        guard !patch.isEmpty else { throw Failure.invalidResponse }
        let current = try await configuredMailWebhooks(scope)
        guard current.first(where: { $0.id == original.id }) == original else { throw MailWebhookSaveError.stale }
        let saved: MailWebhookRecord = try await request(scope.editPath(original.id), method: "PATCH",
                                                         body: JSONEncoder().encode(patch))
        guard patch.matches(saved, original: original) else { throw Failure.invalidResponse }
        let refreshed = try await configuredMailWebhooks(scope)
        guard refreshed.contains(where: { patch.matches($0, original: original) }) else { throw Failure.invalidResponse }
        return refreshed
    }
}

struct MailRuleWebhooksView: View {
    let api: TaskManagerAPI
    let ruleID: String
    var onCountChanged: ((Int) -> Void)? = nil

    var body: some View {
        MailWebhookList(api: api, scope: .rule(ruleID), onCountChanged: onCountChanged)
    }
}

struct MailNewWebhookDestinationView: View {
    let api: TaskManagerAPI

    var body: some View {
        MailWebhookForm(api: api, scope: .endpoints, original: nil) { _ in }
    }
}

struct MailWebhookEndpointsView: View {
    let api: TaskManagerAPI

    var body: some View {
        MailWebhookList(api: api, scope: .endpoints)
    }
}

private struct MailWebhookList: View {
    let api: TaskManagerAPI
    let scope: MailWebhookScope
    var onCountChanged: ((Int) -> Void)? = nil
    @Environment(\.workspacePanePalette) private var palette
    @State private var rows: [MailWebhookRecord]?
    @State private var failed = false
    @State private var adding = false

    var body: some View {
        Group {
            if let rows, !rows.isEmpty {
                List {
                    Section {
                        ForEach(rows) { row in
                            NavigationLink {
                                MailWebhookForm(api: api, scope: scope, original: row) { setRows($0) }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Label(row.title, systemImage: "point.3.connected.trianglepath.dotted")
                                    if let enabled = row.enabled {
                                        Text(enabled ? "Enabled" : "Disabled")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .accessibilityIdentifier("mail-webhook-row-" + row.id)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .widePageRail(.settings, paneOwnsBackground: true)
                .refreshable { await load() }
            } else if failed {
                ContentUnavailableView {
                    Label("Couldn’t load webhooks", systemImage: "exclamationmark.circle")
                } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else if rows?.isEmpty == true {
                ContentUnavailableView {
                    Label("No webhooks", systemImage: "point.3.connected.trianglepath.dotted")
                } description: {
                    Text(scope.isRule ? "No webhooks are linked to this rule." : "Save a destination for use in Mail rules.")
                } actions: {
                    Button("New Webhook") { adding = true }
                        .accessibilityIdentifier("mail-webhook-empty-new")
                }
            } else {
                ProgressView("Loading webhooks…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle(scope.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("New Webhook", systemImage: "plus") { adding = true }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("mail-webhook-new")
                    .disabled(rows == nil || failed)
            }
        }
        .navigationDestination(isPresented: $adding) {
            MailWebhookForm(api: api, scope: scope, original: nil) { setRows($0) }
        }
        .task { await load() }
    }

    private func setRows(_ updated: [MailWebhookRecord]) {
        rows = updated
        onCountChanged?(updated.count)
    }

    private func load() async {
        do {
            let fetched = try await api.configuredMailWebhooks(scope)
            guard !Task.isCancelled else { return }
            setRows(fetched)
            failed = false
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

private struct MailWebhookForm: View {
    let api: TaskManagerAPI
    let scope: MailWebhookScope
    @State private var original: MailWebhookRecord?
    let onSave: ([MailWebhookRecord]) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @State private var alias: String
    @State private var replacementURL = ""
    @State private var enabled: Bool
    @State private var sendRaw: Bool
    @State private var clearMarkdown: Bool
    @State private var renderMarkdown: Bool
    @State private var confirmation = false
    @State private var confirmTest = false
    @State private var confirmDelete = false
    @State private var testResult: String?
    @State private var saving = false
    @State private var failure: String?

    init(api: TaskManagerAPI, scope: MailWebhookScope, original: MailWebhookRecord?,
         onSave: @escaping ([MailWebhookRecord]) -> Void) {
        self.api = api
        self.scope = scope
        _original = State(initialValue: original)
        self.onSave = onSave
        _alias = State(initialValue: original?.alias ?? "")
        _enabled = State(initialValue: original?.enabled ?? false)
        _sendRaw = State(initialValue: original?.sendRaw ?? false)
        _clearMarkdown = State(initialValue: original?.clearMarkdown ?? false)
        _renderMarkdown = State(initialValue: original?.renderMarkdown ?? false)
    }

    private var mayReplaceDestination: Bool {
        original?.hasStoredHeaders != true
    }

    private var trimmedDestination: String {
        replacementURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var validDestination: Bool {
        if trimmedDestination.isEmpty { return original != nil }
        guard mayReplaceDestination,
              let value = URLComponents(string: trimmedDestination),
              let scheme = value.scheme, ["http", "https"].contains(scheme),
              let host = value.host, !host.isEmpty, value.user == nil, value.password == nil,
              value.url != nil,
              trimmedDestination.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        else { return false }
        return trimmedDestination.count <= 4096
    }

    private var patch: MailWebhookPatch {
        let trimmedAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let original else {
            return MailWebhookPatch(alias: trimmedAlias, url: trimmedDestination,
                                    enabled: scope.isRule ? false : nil,
                                    sendRaw: scope.isRule ? true : nil,
                                    clearMarkdown: clearMarkdown, renderMarkdown: renderMarkdown)
        }
        return MailWebhookPatch(alias: trimmedAlias == original.alias ? nil : trimmedAlias,
                                url: trimmedDestination.isEmpty || trimmedDestination == original.storedURL ? nil : trimmedDestination,
                                enabled: original.enabled == nil || enabled == original.enabled ? nil : enabled,
                                sendRaw: original.sendRaw == nil || sendRaw == original.sendRaw ? nil : sendRaw,
                                clearMarkdown: clearMarkdown == original.clearMarkdown ? nil : clearMarkdown,
                                renderMarkdown: renderMarkdown == original.renderMarkdown ? nil : renderMarkdown)
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $alias)
                    .accessibilityIdentifier("mail-webhook-alias")
                if mayReplaceDestination {
                    SecureField(original == nil ? "Webhook URL" : "New URL (optional)", text: $replacementURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .accessibilityIdentifier("mail-webhook-replacement-url")
                }
            } header: {
                Text("Destination")
            } footer: {
                if original == nil {
                    Text(scope.isRule ? "New rule webhooks start disabled. Enable one only when you’re ready to send matching mail." : "A saved destination does not send anything until it is linked to a rule.")
                } else if original?.hasStoredHeaders == true {
                    Text("This webhook has saved request headers. Use the web app to manage credentials or replace its URL.")
                } else {
                    Text("The saved URL is hidden. Leave this field blank to keep it.")
                }
            }
            if original?.enabled != nil || original?.sendRaw != nil {
                Section("Delivery") {
                    if original?.enabled != nil {
                        Toggle("Enabled", isOn: $enabled)
                            .accessibilityIdentifier("mail-webhook-enabled")
                    }
                    if original?.sendRaw != nil {
                        Toggle("Include the original mail", isOn: $sendRaw)
                    }
                }
            }
            Section {
                Toggle("Strip Markdown", isOn: $clearMarkdown)
                Toggle("Render Markdown as rich text", isOn: $renderMarkdown)
            } header: {
                Text("Markdown")
            } footer: {
                Text("Rich-text rendering takes precedence if both options are enabled.")
            }
            Section {
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                } else if saving {
                    ProgressView("Saving…")
                } else {
                    Button(saveTitle) { confirmation = true }
                        .disabled(patch.isEmpty || !validDestination || alias.count > 200)
                        .accessibilityIdentifier("mail-webhook-save")
                }
            } footer: {
                if !validDestination { Text("Enter a complete HTTP or HTTPS URL without a username or password.") }
            }
            if original != nil {
                savedActions
            }
        }
        .widePageRail(.settings, paneOwnsBackground: true)
        .workspacePaneCanvas(palette.grouped)
        .disabled(saving)
        .navigationTitle(original == nil ? "New Webhook" : "Edit Webhook")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .alert(original == nil ? "Add webhook?" : "Save webhook changes?", isPresented: $confirmation) {
            Button("Cancel", role: .cancel) {}
            Button(saveTitle, action: submit)
        } message: {
            if original == nil {
                let transportWarning = api.baseURL.scheme?.lowercased() == "http"
                    ? " The URL is sent to Task Manager over unencrypted HTTP." : ""
                Text((scope.isRule
                    ? "This adds a disabled webhook to the selected rule. No test request will be sent."
                    : "This saves the destination without linking it to a rule or sending a test request.") + transportWarning)
            } else if patch.url != nil && api.baseURL.scheme?.lowercased() == "http" {
                if patch.url?.hasPrefix("http://") == true {
                    Text("The new URL is sent to Task Manager over unencrypted HTTP. Future webhook deliveries are also unencrypted. No test request will be sent.")
                } else {
                    Text("The new URL is sent to Task Manager over unencrypted HTTP. No test request will be sent.")
                }
            } else if patch.url?.hasPrefix("http://") == true {
                Text("This does not send a test request. Future deliveries to the new HTTP URL are not encrypted.")
            } else if scope.isRule {
                Text("This changes future deliveries for the selected rule. No test request will be sent.")
            } else {
                Text("This updates the saved destination. It does not change existing rule bindings or send a test request.")
            }
        }
    }

    private var mayActOnSavedWebhook: Bool {
        original != nil && patch.isEmpty && failure == nil && !saving && validDestination
    }

    private var savedActions: some View {
        Group {
            Section("Test delivery") {
                Button("Send test payload", systemImage: "paperplane") { confirmTest = true }
                    .disabled(!mayActOnSavedWebhook)
                    .accessibilityIdentifier("mail-webhook-test")
                    .alert("Send webhook test?", isPresented: $confirmTest) {
                        Button("Cancel", role: .cancel) {}
                        Button("Send test", action: sendTest)
                    } message: {
                        Text(scope.isRule
                             ? "Task Manager will POST a synthetic mail.test event, including the linked account’s address, to the saved destination. No real message is sent."
                             : "Task Manager will POST a synthetic mail.test event to the saved destination. No real message is sent.")
                    }
                if let testResult {
                    Text(testResult).foregroundStyle(.secondary)
                        .accessibilityIdentifier("mail-webhook-test-result")
                }
            }
            Section {
                Button("Remove webhook", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    .disabled(!mayActOnSavedWebhook)
                    .accessibilityIdentifier("mail-webhook-remove")
                    .alert("Remove webhook?", isPresented: $confirmDelete) {
                        Button("Cancel", role: .cancel) {}
                        Button("Remove webhook", role: .destructive, action: removeWebhook)
                    } message: {
                        Text(scope.isRule
                             ? "Remove \(original?.title ?? "this webhook") from this rule? Its queued deliveries will be removed."
                             : "Remove \(original?.title ?? "this destination") from the address book? Existing rule bindings are not removed.")
                    }
            }
        }
    }

    private func sendTest() {
        guard mayActOnSavedWebhook, let original else { return }
        saving = true
        testResult = nil
        Task {
            defer { saving = false }
            do {
                let (ok, status, refreshed, latest) = try await api.testMailWebhook(original, scope: scope)
                self.original = latest
                onSave(refreshed)
                let code = status.flatMap { (100...599).contains($0) ? " (HTTP \($0))" : nil } ?? ""
                testResult = (ok ? "Test delivered" : "Test failed") + code + "."
            } catch is MailWebhookSaveError {
                failure = "This webhook changed on the server. Go back and reopen it to review the current settings."
            } catch {
                failure = "Couldn’t verify the test. Go back and review the current webhook before trying again."
            }
        }
    }

    private func removeWebhook() {
        guard mayActOnSavedWebhook, let original else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                onSave(try await api.deleteMailWebhook(original, scope: scope))
                dismiss()
            } catch is MailWebhookSaveError {
                if let refreshed = try? await api.configuredMailWebhooks(scope) { onSave(refreshed) }
                failure = "This webhook changed on the server. Go back and reopen it to review the current settings."
            } catch {
                if let refreshed = try? await api.configuredMailWebhooks(scope) { onSave(refreshed) }
                failure = "Couldn’t verify removal. Go back and check the list before trying again."
            }
        }
    }

    private var saveTitle: String { original == nil ? "Add webhook" : "Save changes" }

    private func submit() {
        let changes = patch
        guard !saving, failure == nil, !changes.isEmpty, validDestination, alias.count <= 200 else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                if let original {
                    onSave(try await api.saveMailWebhook(original, patch: changes, scope: scope))
                } else {
                    onSave(try await api.createMailWebhook(changes, scope: scope))
                }
                replacementURL = ""
                dismiss()
            } catch is MailWebhookSaveError {
                if let refreshed = try? await api.configuredMailWebhooks(scope) { onSave(refreshed) }
                replacementURL = ""
                failure = "This webhook changed on the server. Go back and reopen it to review the current settings."
            } catch {
                if let refreshed = try? await api.configuredMailWebhooks(scope) { onSave(refreshed) }
                replacementURL = ""
                failure = original == nil
                    ? "Couldn’t verify creation. Go back and check the list before adding it again."
                    : "Couldn’t verify the update. Go back and check the saved settings before trying again."
            }
        }
    }
}
