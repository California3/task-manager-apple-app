import SwiftUI

/// Editable account metadata. The server deliberately never returns a password.
private struct MailAccountSettings: Decodable, Equatable {
    let id: String
    let name: String
    let email: String
    let protocolName: String?
    let imapHost: String?
    let imapPort: Int?
    let imapUsername: String?
    let imapSecurity: String?
    let ewsUrl: String?
    let ewsUsername: String?
    let hasPassword: Bool?
    let updatedAt: Double?

    enum CodingKeys: String, CodingKey {
        case id, name, email, imapHost, imapPort, imapUsername, imapSecurity
        case ewsUrl, ewsUsername, hasPassword, updatedAt
        case protocolName = "protocol"
    }
}

private enum MailAccountProtocol: String, CaseIterable, Identifiable {
    case imap, ews
    var id: Self { self }
    var title: String { rawValue.uppercased() }
}

private enum MailIMAPSecurity: String, CaseIterable, Identifiable {
    case ssl, starttls, none
    var id: Self { self }
    var title: String {
        switch self {
        case .ssl: "SSL/TLS"
        case .starttls: "STARTTLS"
        case .none: "None"
        }
    }
}

private struct MailAccountDraft {
    var name = ""
    var email = ""
    var connection = MailAccountProtocol.imap
    var imapHost = ""
    var imapPort = "993"
    var imapUsername = ""
    var imapSecurity = MailIMAPSecurity.ssl
    var ewsURL = ""
    var ewsUsername = ""

    init() {}
    init(_ settings: MailAccountSettings) {
        name = settings.name
        email = settings.email
        connection = settings.protocolName.flatMap(MailAccountProtocol.init(rawValue:)) ?? .imap
        imapHost = settings.imapHost ?? ""
        imapPort = String(settings.imapPort ?? 993)
        imapUsername = settings.imapUsername ?? ""
        imapSecurity = settings.imapSecurity.flatMap(MailIMAPSecurity.init(rawValue:)) ?? .ssl
        ewsURL = settings.ewsUrl ?? ""
        ewsUsername = settings.ewsUsername ?? ""
    }

    fileprivate enum PatchValue: Encodable, Equatable {
        case string(String), port(Int)
        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .string(let value): try container.encode(value)
            case .port(let value): try container.encode(value)
            }
        }
    }

    fileprivate typealias Patch = [String: PatchValue]

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    fileprivate func patch(from previous: Self) -> Patch? {
        var result: Patch = [:]
        func text(_ key: String, _ value: String, _ oldValue: String) {
            guard trimmed(value) != trimmed(oldValue) else { return }
            result[key] = .string(trimmed(value))
        }

        text("name", name, previous.name)
        text("email", email, previous.email)
        let address = trimmed(email)
        if result["email"] != nil {
            let parts = address.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
                  !address.contains(where: \.isWhitespace) else { return nil }
        }

        let protocolChanged = connection != previous.connection
        if protocolChanged { result["protocol"] = .string(connection.rawValue) }
        switch connection {
        case .imap:
            text("imap_host", imapHost, previous.imapHost)
            text("imap_username", imapUsername, previous.imapUsername)
            if protocolChanged || result["imap_host"] != nil {
                guard !trimmed(imapHost).isEmpty else { return nil }
            }
            if trimmed(imapPort) != trimmed(previous.imapPort) || protocolChanged {
                guard let port = Int(trimmed(imapPort)), (1...65535).contains(port) else { return nil }
                if port != Int(trimmed(previous.imapPort)) { result["imap_port"] = .port(port) }
            }
            if imapSecurity != previous.imapSecurity {
                result["imap_security"] = .string(imapSecurity.rawValue)
            }
        case .ews:
            text("ews_url", ewsURL, previous.ewsURL)
            text("ews_username", ewsUsername, previous.ewsUsername)
            if (protocolChanged || result["ews_url"] != nil) && !trimmed(ewsURL).isEmpty {
                guard let url = URLComponents(string: trimmed(ewsURL)),
                      let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                      let host = url.host, !host.isEmpty,
                      url.user == nil, url.password == nil else { return nil }
            }
        }
        return result
    }

    func creationFields() -> Patch? {
        guard var result = patch(from: Self()), result["email"] != nil else { return nil }
        result["protocol"] = .string(connection.rawValue)
        if connection == .imap {
            guard !trimmed(imapHost).isEmpty,
                  let port = Int(trimmed(imapPort)), (1...65535).contains(port)
            else { return nil }
            result["imap_host"] = .string(trimmed(imapHost))
            result["imap_port"] = .port(port)
            result["imap_security"] = .string(imapSecurity.rawValue)
        }
        return result
    }

    static func matches(_ patch: Patch, settings: MailAccountSettings) -> Bool {
        let readable: Patch = [
            "name": .string(settings.name), "email": .string(settings.email),
            "protocol": .string(settings.protocolName ?? ""),
            "imap_host": .string(settings.imapHost ?? ""),
            "imap_port": .port(settings.imapPort ?? 0),
            "imap_username": .string(settings.imapUsername ?? ""),
            "imap_security": .string(settings.imapSecurity ?? ""),
            "ews_url": .string(settings.ewsUrl ?? ""),
            "ews_username": .string(settings.ewsUsername ?? "")
        ]
        return patch.allSatisfy { key, value in
            if key == "ews_password" || key == "imap_password" {
                // Only the active-protocol password presence can be confirmed.
                return settings.hasPassword == true
            }
            return readable[key] == value
        }
    }
}

struct MailAccountEditor: View {
    let api: TaskManagerAPI
    var accountID: String? = nil
    let onSaved: () async -> Void
    var onDeleted: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @State private var original: MailAccountSettings?
    @State private var draft = MailAccountDraft()
    @State private var newPassword = ""
    @State private var loading = true
    @State private var saving = false
    @State private var confirmSave = false
    @State private var confirmAccountTest = false
    @State private var confirmDeleteAccount = false
    @State private var testResult: String?
    @State private var issue: Issue?

    private enum Issue: Equatable {
        case load, conflict, unverified, unverifiedDelete, unverifiedTest
        var message: String {
            switch self {
            case .load: "Couldn’t load this mail account."
            case .conflict: "This account changed on the server. Reload to review the latest settings before editing."
            case .unverified: "Couldn’t verify the save. Reload and review the server settings before trying again."
            case .unverifiedDelete: "Couldn’t verify account removal. Reload to review the server before taking another action."
            case .unverifiedTest: "Couldn’t verify the connection test. Reload before trying again."
            }
        }
    }

    private var transportIsHTTPS: Bool { api.baseURL.scheme?.lowercased() == "https" }
    private var accountsPath: [String] { ["api", "mails", "accounts"] }
    private var creating: Bool { accountID == nil }

    private var patch: MailAccountDraft.Patch? {
        let fields = if let original { draft.patch(from: MailAccountDraft(original)) }
        else if creating { draft.creationFields() }
        else { nil as MailAccountDraft.Patch? }
        guard var result = fields else { return nil }
        if !newPassword.isEmpty {
            let key = draft.connection == .imap ? "imap_password" : "ews_password"
            result[key] = .string(newPassword)
        }
        return result
    }

    private var movesConnection: Bool {
        guard let keys = patch?.keys else { return false }
        return keys.contains { ["protocol", "imap_host", "imap_port", "imap_security", "ews_url", "email"].contains($0) }
    }

    var body: some View {
        Group {
            if !creating && loading {
                ProgressView("Loading account…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    if let issue {
                        Section {
                            Text(creating ? "Couldn’t verify account creation. Check the accounts list before trying again." : issue.message)
                                .foregroundStyle(.secondary)
                            if !creating {
                                Button("Reload account", action: reload)
                                    .accessibilityIdentifier("mail-account-reload")
                            }
                        }
                    }
                    if creating || original != nil {
                        accountSection
                        connectionSection
                        credentialSection(original)
                        if creating {
                            if saving {
                                Section { ProgressView("Creating account…") }
                            }
                        } else {
                            Section {
                                Button("Save changes") { confirmSave = true }
                                    .disabled(saving || issue != nil || patch?.isEmpty != false)
                                    .accessibilityIdentifier("mail-account-save")
                                if saving { ProgressView("Saving account…") }
                            } footer: {
                                if patch == nil && !saving {
                                    Text("Check the email address, server address, and port, then try again.")
                                }
                            }
                            accountActions
                        }
                    }
                }
                .disabled(saving)
                .widePageRail(.settings, paneOwnsBackground: true)
            }
        }
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle(creating ? "New Mail Account" : "Edit Mail Account")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .toolbar {
            if creating {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { confirmSave = true }
                        .disabled(saving || issue != nil || patch?.isEmpty != false)
                        .accessibilityIdentifier("mail-account-add")
                }
            }
        }
        .task { await load() }
        .onChange(of: draft.connection) { _, _ in newPassword = "" }
        .alert(creating ? "Add mail account?" : "Save account changes?", isPresented: $confirmSave) {
            Button("Cancel", role: .cancel) {}
            Button(creating ? "Add account" : "Save changes", action: submit)
        } message: {
            if creating {
                if !transportIsHTTPS && !newPassword.isEmpty {
                    Text("The password travels unencrypted to Task Manager over HTTP. Continue only on a trusted network. No test message will be sent.")
                } else {
                    Text("Task Manager will use this configuration to retrieve mail. No test message will be sent.")
                }
            } else if !transportIsHTTPS && !newPassword.isEmpty && movesConnection {
                Text("The password travels unencrypted to Task Manager over HTTP. Task Manager may use it to sign in to the new mail server. Continue only if you trust both.")
            } else if !transportIsHTTPS && !newPassword.isEmpty {
                Text("Task Manager is connected over HTTP. The new password will travel unencrypted. Only continue if you trust this network.")
            } else if movesConnection {
                Text("Task Manager may use the saved credentials with the new mail connection. Check the server address before saving. No test message will be sent.")
            } else {
                Text("Saving does not send a test message.")
            }
        }
    }

    private var mayActOnSavedAccount: Bool {
        original != nil && issue == nil && !saving && patch?.isEmpty == true
    }

    private var accountActions: some View {
        Group {
            Section("Connection test") {
                Button("Test saved connection", systemImage: "network") { confirmAccountTest = true }
                    .disabled(!mayActOnSavedAccount)
                    .accessibilityIdentifier("mail-account-test")
                    .alert("Test saved connection?", isPresented: $confirmAccountTest) {
                        Button("Cancel", role: .cancel) {}
                        Button("Test connection", action: testAccount)
                    } message: {
                        Text("Task Manager will sign in to this mail server using the saved account credentials. No email will be sent.")
                    }
                if let testResult {
                    Text(testResult).foregroundStyle(.secondary)
                        .accessibilityIdentifier("mail-account-test-result")
                }
            }
            if onDeleted != nil {
                Section {
                    Button("Remove account", systemImage: "trash", role: .destructive) { confirmDeleteAccount = true }
                        .disabled(!mayActOnSavedAccount)
                        .accessibilityIdentifier("mail-account-remove")
                        .alert("Remove mail account?", isPresented: $confirmDeleteAccount) {
                            Button("Cancel", role: .cancel) {}
                            Button("Remove account", role: .destructive, action: deleteAccount)
                        } message: {
                            Text("Remove \(original?.email ?? "this account") from Task Manager? Its saved credentials, rules and linked webhook deliveries will be removed. Messages at your mail provider are not deleted.")
                        }
                }
            }
        }
    }

    private func testAccount() {
        guard mayActOnSavedAccount, let accountID, let original else { return }
        saving = true
        testResult = nil
        Task {
            defer { saving = false }
            let endpoint = accountsPath + [accountID]
            do {
                let latest: MailAccountSettings = try await api.request(endpoint)
                guard latest.id == accountID, latest == original else {
                    issue = .conflict
                    return
                }
                struct Receipt: Decodable {
                    let ok: Bool
                    let protocolName: String
                    let checkedAt: Double
                    enum CodingKeys: String, CodingKey {
                        case ok, checkedAt
                        case protocolName = "protocol"
                    }
                }
                let receipt: Receipt = try await api.request(endpoint + ["test"], method: "POST", timeout: 45)
                guard receipt.protocolName == (original.protocolName ?? "imap"), receipt.checkedAt.isFinite,
                      receipt.checkedAt > 0 else { throw TaskManagerAPI.Failure.invalidResponse }
                let confirmed: MailAccountSettings = try await api.request(endpoint)
                guard confirmed.id == accountID, MailAccountDraft(confirmed).patch(from: MailAccountDraft(original))?.isEmpty == true,
                      confirmed.hasPassword == original.hasPassword else {
                    issue = .conflict
                    return
                }
                self.original = confirmed
                testResult = receipt.ok ? "Connection succeeded." : "Connection failed. Check the saved account settings."
            } catch {
                issue = .unverifiedTest
            }
        }
    }

    private func deleteAccount() {
        guard mayActOnSavedAccount, let accountID, let original, let onDeleted else { return }
        saving = true
        Task {
            defer { saving = false }
            let endpoint = accountsPath + [accountID]
            do {
                let latest: MailAccountSettings = try await api.request(endpoint)
                guard latest.id == accountID, latest == original else {
                    issue = .conflict
                    return
                }
                struct Receipt: Decodable { let deleted: String }
                let reply: Receipt = try await api.request(endpoint, method: "DELETE")
                guard reply.deleted == accountID else { throw TaskManagerAPI.Failure.invalidResponse }
                // The account-specific endpoint must authoritatively report 404,
                // not merely be absent from a potentially cached account index.
                do {
                    let _: MailAccountSettings = try await api.request(endpoint)
                    throw TaskManagerAPI.Failure.invalidResponse
                } catch TaskManagerAPI.Failure.http(404) {
                    onDeleted(accountID)
                    dismiss()
                }
            } catch {
                // Never repeat DELETE automatically after an uncertain response.
                issue = .unverifiedDelete
                await onSaved()
            }
        }
    }

    private var accountSection: some View {
        Section("Account") {
            TextField("Name", text: $draft.name).accessibilityIdentifier("mail-account-name")
            TextField("Email", text: $draft.email)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("mail-account-email")
            Picker("Protocol", selection: $draft.connection) {
                ForEach(MailAccountProtocol.allCases) { Text($0.title).tag($0) }
            }
            .workspaceFormPickerChrome()
            .accessibilityIdentifier("mail-account-protocol")
        }
    }

    private var connectionSection: some View {
        Section {
            if draft.connection == .imap {
                TextField("IMAP host", text: $draft.imapHost)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("mail-account-imap-host")
                TextField("Port", text: $draft.imapPort)
                    .keyboardType(.numberPad).accessibilityIdentifier("mail-account-imap-port")
                TextField("Username", text: $draft.imapUsername)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("mail-account-imap-username")
                Picker("Security", selection: $draft.imapSecurity) {
                    ForEach(MailIMAPSecurity.allCases) { Text($0.title).tag($0) }
                }
                .workspaceFormPickerChrome()
                .accessibilityIdentifier("mail-account-security")
            } else {
                TextField("EWS URL (optional)", text: $draft.ewsURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("mail-account-ews-url")
                TextField("Username", text: $draft.ewsUsername)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("mail-account-ews-username")
            }
        } header: {
            Text("Connection")
        } footer: {
            if draft.connection == .ews {
                Text("Leave the EWS URL empty to use Autodiscover.")
            }
        }
    }

    private func credentialSection(_ original: MailAccountSettings?) -> some View {
        Section {
            SecureField("New password (optional)", text: $newPassword)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("mail-account-password")
            if !transportIsHTTPS {
                Label("HTTP does not encrypt passwords in transit.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Password")
        } footer: {
            if creating {
                Text("You can enter a password later. Mail retrieval may fail until credentials are configured.")
            } else if draft.connection.rawValue == original?.protocolName, original?.hasPassword == true {
                Text("A password is already stored. Leave this blank to keep it.")
            } else {
                Text("Leave this blank to keep the selected protocol’s stored password unchanged.")
            }
        }
    }

    private func reload() {
        guard !saving else { return }
        loading = true
        Task { await load() }
    }

    private func load() async {
        defer { loading = false }
        guard let accountID else { return }
        do {
            let settings: MailAccountSettings = try await api.request(accountsPath + [accountID])
            guard settings.id == accountID else { throw TaskManagerAPI.Failure.invalidResponse }
            original = settings
            draft = MailAccountDraft(settings)
            newPassword = ""
            issue = nil
        } catch {
            issue = .load
        }
    }

    private func submit() {
        guard !saving, issue == nil, let patch, !patch.isEmpty else { return }
        saving = true
        newPassword = ""
        Task {
            defer { saving = false }
            do {
                let receipt: MailAccountSettings
                if let accountID, let original {
                    let endpoint = accountsPath + [accountID]
                    let current: MailAccountSettings = try await api.request(endpoint)
                    guard current.id == accountID, current == original else {
                        issue = .conflict
                        return
                    }
                    receipt = try await api.request(endpoint, method: "PATCH", body: JSONEncoder().encode(patch))
                } else if creating {
                    receipt = try await api.request(accountsPath, method: "POST", body: JSONEncoder().encode(patch))
                } else {
                    return
                }
                guard !receipt.id.isEmpty, accountID == nil || receipt.id == accountID,
                      MailAccountDraft.matches(patch, settings: receipt)
                else { throw TaskManagerAPI.Failure.invalidResponse }
                let confirmed: MailAccountSettings = try await api.request(accountsPath + [receipt.id])
                guard confirmed.id == receipt.id, MailAccountDraft.matches(patch, settings: confirmed)
                else { throw TaskManagerAPI.Failure.invalidResponse }
                await onSaved()
                dismiss()
            } catch {
                // Account creation is not idempotent. Re-read, but never retry a POST automatically.
                if creating { await onSaved() }
                issue = .unverified
            }
        }
    }
}
