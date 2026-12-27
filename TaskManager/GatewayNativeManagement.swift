import Foundation
import SwiftUI
import UIKit

// Native, capability-scoped New API management. Never persist credentials or
// surface untrusted error bodies. All mutations are reviewed and sent once.
enum GatewayEdit: Identifiable {
    case channel(GatewayChannel?), token(GatewayToken?), price(GatewayPrice?)
    case channelAction(GatewayChannel, String), tokenDelete(GatewayToken), priceDelete(GatewayPrice), cli(GatewayToken)
    var id: String {
        switch self {
        case .channel(let value): "channel-" + (value?.id ?? "new")
        case .token(let value): "token-" + (value?.id ?? "new")
        case .price(let value): "price-" + (value?.id ?? "new")
        case .channelAction(let value, let action): "channel-" + value.id + "-" + action
        case .tokenDelete(let value): "delete-token-" + value.id
        case .priceDelete(let value): "delete-price-" + value.id
        case .cli(let value): "cli-" + value.id
        }
    }
    var title: String {
        switch self {
        case .channel(let value): value == nil ? "New Channel" : "Edit Channel"
        case .token(let value): value == nil ? "New Token" : "Edit Token"
        case .price(let value): value == nil ? "New Price" : "Edit Price"
        case .channelAction(_, let action): action == "delete" ? "Delete Channel" : action == "test" ? "Test Connection" : "Apply Models"
        case .tokenDelete: "Delete Token"
        case .priceDelete: "Delete Price"
        case .cli: "Configure Server CLI"
        }
    }
    var targetName: String? {
        switch self {
        case .channel(let c): c?.name
        case .token(let t): t?.name
        case .price(let p): p?.modelName
        case .channelAction(let c, _): c.name
        case .tokenDelete(let t), .cli(let t): t.name
        case .priceDelete(let p): p.modelName
        }
    }
    var destructive: Bool {
        switch self {
        case .channelAction(_, let action): action == "delete"
        case .tokenDelete, .priceDelete: true
        default: false
        }
    }
    var isAction: Bool {
        switch self {
        case .channelAction, .tokenDelete, .priceDelete: true
        default: false
        }
    }
}

extension GatewayChannel {
    // Response time and accumulated usage are live metrics, not versions.
    // The API exposes no CAS; reject detected configuration changes before write.
    func sameConfiguration(as other: GatewayChannel) -> Bool {
        id == other.id && name == other.name && type == other.type && status == other.status &&
        group == other.group && models == other.models && keyCount == other.keyCount &&
        priority == other.priority && weight == other.weight && authType == other.authType &&
        baseUrl == other.baseUrl && anthropicBaseUrl == other.anthropicBaseUrl && pathStyle == other.pathStyle &&
        tag == other.tag && remark == other.remark && testModel == other.testModel &&
        autoBan == other.autoBan && allowPrivate == other.allowPrivate &&
        inputPriceUsdPerMillion == other.inputPriceUsdPerMillion && outputPriceUsdPerMillion == other.outputPriceUsdPerMillion &&
        modelMapping == other.modelMapping
    }
}

private enum GatewayEditorError: Error {
    case field(String), changed, unconfirmed
}

private struct GatewayDraft {
    var values: [String: String] = [:]
    var flags: [String: Bool] = [:]
    var oauth: [String: Any]?
    init(_ edit: GatewayEdit) {
        switch edit {
        case .channel(let c):
            values = [
                "name": c?.name ?? "", "type": c?.type ?? "openai", "auth_type": c?.authType ?? "api_key",
                "path_style": c?.pathStyle ?? "", "base_url": Self.safeVisibleURL(c?.baseUrl),
                "anthropic_base_url": Self.safeVisibleURL(c?.anthropicBaseUrl),
                "models": (c?.models ?? []).joined(separator: "\n"), "group": c?.group ?? "default",
                "tag": c?.tag ?? "", "remark": c?.remark ?? "", "test_model": c?.testModel ?? "",
                "priority": String(c?.priority ?? 100), "weight": String(c?.weight ?? 1),
                "input_price_usd_per_million": String(c?.inputPriceUsdPerMillion ?? 0),
                "output_price_usd_per_million": String(c?.outputPriceUsdPerMillion ?? 0),
                "model_mapping": Self.jsonText(c?.modelMapping ?? [:])
            ]
            flags = ["allow_private": c?.allowPrivate ?? true, "auto_ban": c?.autoBan ?? true]
        case .token(let t):
            values = [
                "name":t?.name ?? "", "remain_quota_microusd":String(t?.remainQuotaMicrousd ?? 0),
                "group":t?.group ?? "", "allow_ips":t?.allowIps ?? "", "expired_time":String(Int(exactly: (t?.expiredTime ?? -1).rounded(.towardZero)) ?? -1),
                "rpm_limit":String(t?.rpmLimit ?? 0), "tpm_limit":String(t?.tpmLimit ?? 0),
                "model_limits":(t?.modelLimits ?? []).joined(separator: "\n")
            ]
            flags = ["unlimited_quota": t?.unlimitedQuota ?? true]
        case .price(let p):
            values = [
                "model_name":p?.modelName ?? "", "quota_type":p?.quotaType ?? "tokens",
                "model_ratio":String(p?.modelRatio ?? 1), "completion_ratio":String(p?.completionRatio ?? 1),
                "cache_ratio":String(p?.cacheRatio ?? 1), "model_price":String(p?.modelPrice ?? 0),
                "description":p?.description ?? "", "tags":p?.tags ?? ""
            ]
        case .cli:
            flags = ["claude":true, "codex":true, "rotate":false]
        default: break
        }
    }
    static func safeVisibleURL(_ url: String?) -> String {
        guard let url, let c = URLComponents(string: url), c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil else { return "" }
        return url
    }
    static func jsonText(_ obj: [String: String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
    func text(_ key: String) -> String { (values[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    func flag(_ key: String) -> Bool { flags[key] ?? false }
    func lines(_ key: String) -> [String] {
        text(key).components(separatedBy: CharacterSet(charactersIn: ",\n")).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    func required(_ key: String, _ label: String) throws -> String {
        let v = text(key)
        guard !v.isEmpty, v.utf8.count <= 512 else { throw GatewayEditorError.field("Enter a valid " + label + ".") }
        return v
    }
    func int(_ key: String, minimum: Int = 0) throws -> Int {
        guard let value = Int(text(key)), value >= minimum else { throw GatewayEditorError.field("Invalid number: " + key.replacingOccurrences(of: "_", with: " ")) }
        return value
    }
    func number(_ key: String) throws -> Double {
        guard let value = Double(text(key)), value.isFinite, value >= 0 else { throw GatewayEditorError.field("Invalid number: " + key.replacingOccurrences(of: "_", with: " ")) }
        return value
    }
    func object(_ key: String) throws -> [String: Any] {
        guard text(key).utf8.count <= 128 * 1024,
              let data = text(key).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GatewayEditorError.field("Enter a JSON object for " + key.replacingOccurrences(of: "_", with: " ") + ".")
        }
        return obj
    }
    func checkedURL(_ key: String, allowEmpty: Bool, proxy: Bool = false) throws -> String {
        let value = text(key)
        if value.isEmpty && allowEmpty { return "" }
        let schemes = proxy ? ["http", "https", "socks5", "socks5h"] : ["http", "https"]
        guard let parts = URLComponents(string: value), let scheme = parts.scheme?.lowercased(),
              schemes.contains(scheme), parts.host != nil, parts.fragment == nil,
              proxy || (parts.user == nil && parts.password == nil && parts.query == nil) else {
            throw GatewayEditorError.field("Enter a valid " + key.replacingOccurrences(of: "_", with: " ") + ".")
        }
        return value
    }
    func payload(for edit: GatewayEdit) throws -> [String: Any] {
        let initial = GatewayDraft(edit)
        var result: [String: Any] = [:]
        func add(_ key: String, _ value: Any, creating: Bool) {
            if creating || text(key) != initial.text(key) || flag(key) != initial.flag(key) { result[key] = value }
        }
        switch edit {
        case .channel(let c):
            let create = c == nil
            add("name", try required("name", "channel name"), creating: create)
            for key in ["type", "auth_type", "path_style", "group", "tag", "remark", "test_model"] {
                add(key, text(key), creating: create)
            }
            if create || text("base_url") != initial.text("base_url") {
                result["base_url"] = try checkedURL("base_url", allowEmpty: false)
            }
            if create || text("anthropic_base_url") != initial.text("anthropic_base_url") {
                result["anthropic_base_url"] = try checkedURL("anthropic_base_url", allowEmpty: true)
            }
            for key in ["priority", "weight"] { add(key, try int(key), creating: create) }
            for key in ["input_price_usd_per_million", "output_price_usd_per_million"] { add(key, try number(key), creating: create) }
            for key in ["allow_private", "auto_ban"] { add(key, flag(key), creating: create) }
            add("models", lines("models"), creating: create)
            if create || text("model_mapping") != initial.text("model_mapping") {
                result["model_mapping"] = try object("model_mapping")
            }
            if flag("replace_proxy") { result["proxy_url"] = try checkedURL("proxy_url", allowEmpty: true, proxy: true) }
            for key in ["header_override", "param_override"] where flag("replace_" + key) {
                result[key] = try object(key)
            }
            let keys = lines("api_keys")
            if !keys.isEmpty { result["api_keys"] = keys }
            if !text("auth_json").isEmpty {
                _ = try object("auth_json")
                result["auth_json"] = text("auth_json")
            }
            if let oauth { result["oauth"] = oauth; result.removeValue(forKey: "auth_json") }
            let switchingAuth = c?.authType != nil && c?.authType != text("auth_type")
            if create || switchingAuth {
                if text("auth_type") == "oauth_account" {
                    guard result["auth_json"] != nil || result["oauth"] != nil else { throw GatewayEditorError.field("Supply OAuth credentials or complete provider login.") }
                } else if keys.isEmpty { throw GatewayEditorError.field("Supply an upstream API key.") }
            }
        case .token(let t):
            let create = t == nil
            add("name", try required("name", "token name"), creating: create)
            for key in ["group", "allow_ips"] { add(key, text(key), creating: create) }
            for key in ["remain_quota_microusd", "rpm_limit", "tpm_limit"] { add(key, try int(key), creating: create) }
            add("expired_time", try int("expired_time", minimum: -1), creating: create)
            add("unlimited_quota", flag("unlimited_quota"), creating: create)
            if create || text("model_limits") != initial.text("model_limits") {
                result["model_limits"] = lines("model_limits")
                result["model_limits_enabled"] = !lines("model_limits").isEmpty
            }
        case .price:
            // The server's POST is upsert. Model identity is fixed for edits.
            result["model_name"] = try required("model_name", "model name")
            result["quota_type"] = text("quota_type")
            for key in ["model_ratio", "completion_ratio", "cache_ratio", "model_price"] { result[key] = try number(key) }
            for key in ["description", "tags"] { result[key] = text(key) }
        case .cli:
            let targets = ["claude", "codex"].filter { flag($0) }
            guard !targets.isEmpty else { throw GatewayEditorError.field("Select at least one server CLI.") }
            guard flag("rotate") || !text("cli_key").isEmpty else { throw GatewayEditorError.field("Paste an existing key or select rotation.") }
            result = ["targets":targets, "key":flag("rotate") ? "" : text("cli_key"), "rotate":flag("rotate"),
                      "claude":["model":text("claude_model"), "default_opus":text("default_opus"), "default_sonnet":text("default_sonnet"), "default_haiku":text("default_haiku")],
                      "codex":["model":text("codex_model")]]
        default: break
        }
        return result
    }
}

struct GatewayManagementEditor: View {
    let api: TaskManagerAPI
    let edit: GatewayEdit
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL
    @State private var draft: GatewayDraft
    @State private var busy = false
    @State private var submitted = false
    @State private var confirmation = false
    @State private var reviewedFields: [String: String] = [:]
    @State private var status: String?
    @State private var revealedKey: String?
    @State private var reveal = false
    @State private var copied = false
    @State private var loginURL: URL?
    @State private var showCallback = false
    @State private var probeConfirm = false
    @State private var oauthConfirm = false
    @FocusState private var focus: String?

    init(api: TaskManagerAPI, edit: GatewayEdit) {
        self.api = api; self.edit = edit
        _draft = State(initialValue: GatewayDraft(edit))
    }
    var body: some View {
        NavigationStack {
            Form {
                if let name = edit.targetName {
                    Section("Selected record") { Text(name).font(.headline).textSelection(.enabled) }
                }
                if let status { Section { Label(status, systemImage: "info.circle").foregroundStyle(.secondary).accessibilityIdentifier("new-api-management-status") } }
                if let key = revealedKey {
                    Section("One-time token key") {
                        Text("Keep this key safe. It cannot be retrieved after closing.").font(.footnote).accessibilityIdentifier("new-api-one-time-key-notice")
                        if reveal { Text(key).font(.system(.body, design: .monospaced)).privacySensitive().textSelection(.enabled) }
                        else { Text("••••••••••••••••").font(.system(.body, design: .monospaced)) }
                        Button(reveal ? "Hide Key" : "Reveal Key", systemImage: reveal ? "eye.slash" : "eye") { reveal.toggle() }.accessibilityIdentifier("new-api-reveal-key")
                        Button(copied ? "Copied" : "Copy Key", systemImage: "doc.on.doc") {
                            UIPasteboard.general.setItems([["public.utf8-plain-text":key]], options: [.localOnly:true, .expirationDate:Date().addingTimeInterval(120)])
                            copied = true
                        }
                        Button("I Have Saved the Key") { revealedKey = nil; dismiss() }.accessibilityIdentifier("new-api-dismiss-key")
                    }
                }
                if submitted {
                    Section { Text("This operation was submitted once. Close to refresh the server records before making another change.").font(.footnote).foregroundStyle(.secondary) }
                } else if confirmation {
                    Section("Review on this server") {
                        LabeledContent("Server", value: api.baseURL.host.orEmpty)
                        LabeledContent("Operation", value: edit.title)
                        if let name = edit.targetName { LabeledContent("Record", value: name) }
                        if draft.flag("rotate") { Label("The previous token key will be revoked.", systemImage: "exclamationmark.shield").foregroundStyle(.orange) }
                        if edit.destructive { Label("This removal cannot be undone in the app.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                        if api.baseURL.scheme == "http" { Label("HTTP is not encrypted. Continue only on a trusted network.", systemImage: "exclamationmark.shield").foregroundStyle(.orange) }
                    }
                    if !reviewedFields.isEmpty {
                        Section("Selected changes") {
                            ForEach(reviewedFields.keys.sorted(), id: \.self) { key in
                                LabeledContent(key.replacingOccurrences(of: "_", with: " ").capitalized) {
                                    Text(reviewedFields[key] ?? "").multilineTextAlignment(.trailing).textSelection(.enabled)
                                }
                            }
                        }
                    }
                    if case .channelAction(_, let action) = edit {
                        Section { Text(action == "test" ? "Contacts the configured upstream using saved credentials. This may incur usage." : action == "delete" ? "Deletes the selected channel." : "Fetches upstream model IDs and applies the returned model list.") }
                    }
                    Section { Text("The app verifies the current record immediately before sending. The request is submitted once and will not be replayed.").font(.footnote).foregroundStyle(.secondary) }
                } else {
                    Group {
                        switch edit {
                        case .channel(let c): channelForm(c)
                        case .token: tokenForm
                        case .price(let p): priceForm(p != nil)
                        case .cli: cliForm
                        case .channelAction(_, let action):
                            Section { Text(action == "delete" ? "Deletes the selected gateway channel." : action == "test" ? "The server will contact this channel’s configured upstream. This may incur usage." : "Fetches upstream model IDs and replaces the configured model list.") }
                        case .tokenDelete: Section { Text("Revokes this gateway token. Clients using it will lose access.") }
                        case .priceDelete: Section { Text("Removes this model’s pricing entry.") }
                        }
                    }.disabled(busy)
                    Section {
                        Text("Changes require a normal server connection. They are never automatically replayed through iCloud Bridge.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if busy { Section { ProgressView("Contacting server…") } }
            }
            .scrollDismissesKeyboard(.interactively)
            .widePageRail(.settings)
            .environment(\.isWideWorkspace, sizeClass == .regular)
            .navigationTitle(confirmation && !submitted ? "Review changes" : edit.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(submitted ? "Close" : confirmation ? "Back" : "Cancel") {
                        if confirmation && !submitted { confirmation = false; reviewedFields = [:]; status = nil }
                        else { clearSecrets(); dismiss() }
                    }.disabled(busy)
                }
                if !submitted {
                    ToolbarItem(placement: .confirmationAction) {
                        if confirmation {
                            Button(edit.destructive ? "Delete" : "Confirm", role: edit.destructive ? .destructive : nil) { Task { await submit() } }
                                .disabled(busy).accessibilityIdentifier("new-api-management-confirm")
                        } else {
                            Button("Review") {
                                focus = nil; status = nil
                                do {
                                    let payload = try draft.payload(for: edit)
                                    let sensitive: Set<String> = ["api_keys", "oauth", "auth_json", "proxy_url", "header_override", "param_override", "key"]
                                    reviewedFields = Dictionary(uniqueKeysWithValues: payload.map { key, value in
                                        (key, sensitive.contains(key) ? "•••••• (updated)" : String(describing: value))
                                    })
                                    confirmation = true
                                }
                                catch let GatewayEditorError.field(message) { status = message }
                                catch { status = "Check the entered values." }
                            }.disabled(busy).accessibilityIdentifier("new-api-management-review")
                        }
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer(); Button("Done") { focus = nil }
                }
            }
            .confirmationDialog("Fetch models from upstream?", isPresented: $probeConfirm, titleVisibility: .visible) {
                Button("Fetch") { Task { await fetchModels() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("The configured server contacts the upstream using the supplied or saved channel credentials. Unsaved models are not written.") }
            .confirmationDialog("Start provider authorization?", isPresented: $oauthConfirm, titleVisibility: .visible) {
                Button("Continue") { Task { await startOAuth() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Opens the official provider login. Return with the loopback callback URL; this does not change the current app login.") }
        }.interactiveDismissDisabled(busy || revealedKey != nil)
        .onChange(of: phase) { _, next in
            if next != .active { reveal = false }
            if next == .background {
                // Do not retain a one-time token or pasted credentials in a
                // parked editor. Preserve non-secret draft fields and the
                // provider handoff state so the callback may still be supplied.
                for key in ["api_keys", "auth_json", "proxy_url", "param_override", "header_override", "callback", "cli_key"] { draft.values.removeValue(forKey: key) }
                draft.oauth = nil; revealedKey = nil; copied = false
                // A reviewed operation must never silently change when secret
                // replacements are cleared while the editor is backgrounded.
                if confirmation && !submitted && !busy {
                    confirmation = false; reviewedFields = [:]
                    status = "Sensitive inputs were cleared. Review the changes again before submitting."
                }
            }
        }
        .onDisappear { clearSecrets() }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { draft.values[key] ?? "" }, set: { draft.values[key] = $0 })
    }
    private func boolBinding(_ key: String) -> Binding<Bool> {
        Binding(get: { draft.flags[key] ?? false }, set: { draft.flags[key] = $0 })
    }
    private func field(_ title: String, _ key: String, secure: Bool = false, multiline: Bool = false) -> some View {
        Group {
            if secure {
                SecureField(title, text: binding(key)).textContentType(.password).privacySensitive()
            } else if multiline {
                TextField(title, text: binding(key), axis: .vertical).lineLimit(2...7)
            } else {
                TextField(title, text: binding(key))
            }
        }.focused($focus, equals: key)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .accessibilityIdentifier("new-api-field-" + key)
    }
    @ViewBuilder private func channelForm(_ channel: GatewayChannel?) -> some View {
        Section("Channel") {
            field("Name", "name")
            Picker("Type", selection: binding("type")) { ForEach(["openai","anthropic","responses","dual"], id: \.self) { Text($0).tag($0) } }
            Picker("Authentication", selection: binding("auth_type")) {
                Text("API key").tag("api_key"); Text("OAuth account").tag("oauth_account")
            }
            Picker("Path style", selection: binding("path_style")) { Text("Default").tag(""); Text("Codex").tag("codex") }
            field("Base URL", "base_url")
            field("Anthropic Base URL", "anthropic_base_url")
            Toggle("Allow private upstream", isOn: boolBinding("allow_private"))
            Toggle("Replace upstream proxy", isOn: boolBinding("replace_proxy"))
            if draft.flag("replace_proxy") { field("Proxy URL (empty clears)", "proxy_url", secure: true) }
        }
        Section {
            if draft.text("auth_type") == "oauth_account" {
                field("Paste OAuth auth.json", "auth_json", secure: true)
                if draft.text("path_style") == "codex" {
                    Button("Sign In with Provider", systemImage: "person.crop.circle.badge.checkmark") { focus = nil; oauthConfirm = true }
                    if let loginURL { Button("Open Authorization Page") { openURL(loginURL) } }
                    if showCallback {
                        field("Paste loopback callback URL", "callback", secure: true)
                        Button("Complete Authorization") { focus = nil; Task { await completeOAuth() } }.disabled(draft.text("callback").isEmpty)
                    }
                    if draft.oauth != nil { Label("New OAuth credentials ready to save", systemImage: "checkmark.shield").foregroundStyle(.green) }
                }
            }
            field("New API keys, comma separated", "api_keys", secure: true)
        } header: { Text("Credentials") } footer: {
            Text(channel == nil ? "Enter credentials for the new channel." : "Existing credentials stay masked and unchanged unless you enter replacements.")
        }
        Section("Models") {
            field("Model IDs, one per line", "models", multiline: true)
            Button("Fetch Models", systemImage: "arrow.down.circle") { focus = nil; probeConfirm = true }
            field("Model mapping (JSON object)", "model_mapping", multiline: true)
            field("Test model (optional)", "test_model")
        }
        Section("Routing and usage") {
            field("Group", "group"); field("Tag", "tag"); field("Remark", "remark")
            field("Priority", "priority"); field("Weight", "weight")
            field("Input USD / million tokens", "input_price_usd_per_million")
            field("Output USD / million tokens", "output_price_usd_per_million")
            Toggle("Auto-ban on unauthorized", isOn: boolBinding("auto_ban"))
        }
        Section {
            Toggle("Replace parameter overrides", isOn: boolBinding("replace_param_override"))
            if draft.flag("replace_param_override") { field("JSON object ({} clears)", "param_override", secure: true) }
            Toggle("Replace header overrides", isOn: boolBinding("replace_header_override"))
            if draft.flag("replace_header_override") { field("JSON object ({} clears)", "header_override", secure: true) }
        } header: { Text("Advanced overrides") } footer: { Text("Overrides may contain secrets; saved values are not exposed. Enter an entire replacement object only if intended.") }
    }

    private var tokenForm: some View {
        Group {
            Section("Token") { field("Name", "name"); field("Group (empty = all)", "group"); field("Allow IPs", "allow_ips") }
            Section("Quota and limits") {
                Toggle("Unlimited quota", isOn: boolBinding("unlimited_quota"))
                field("Remaining quota (micro USD)", "remain_quota_microusd")
                field("Expiry Unix time (-1 = never)", "expired_time")
                field("RPM (0 = unlimited)", "rpm_limit")
                field("TPM (0 = unlimited)", "tpm_limit")
                field("Model limits (one per line)", "model_limits", multiline: true)
            }
        }
    }
    private func priceForm(_ editing: Bool) -> some View {
        Group {
            Section("Model") {
                field("Model name", "model_name").disabled(editing)
                Picker("Quota type", selection: binding("quota_type")) { Text("Tokens").tag("tokens"); Text("Per call").tag("per_call") }
            }
            Section { field("Model ratio", "model_ratio"); field("Completion ratio", "completion_ratio"); field("Cache ratio", "cache_ratio"); field("Model price USD / call", "model_price") } header: {
                Text("Pricing")
            } footer: { Text("Model ratio 1 = USD 2 per million input tokens.") }
            Section("Metadata") { field("Description", "description", multiline: true); field("Tags", "tags") }
        }
    }
    private var cliForm: some View {
        Group {
            Section {
                Toggle("Claude Code", isOn: boolBinding("claude")); Toggle("Codex", isOn: boolBinding("codex"))
            } header: { Text("Server CLI targets") } footer: {
                Text("The gateway writes CLI configuration on its server, not on this Apple device. The existing server CLI may be affected.")
            }
            Section("Token key") {
                Toggle("Rotate key (revokes previous key)", isOn: boolBinding("rotate"))
                if !draft.flag("rotate") { field("Paste existing token key", "cli_key", secure: true) }
            }
            if draft.flag("claude") {
                Section("Claude models (optional)") {
                    field("Model", "claude_model"); field("Default Opus", "default_opus")
                    field("Default Sonnet", "default_sonnet"); field("Default Haiku", "default_haiku")
                }
            }
            if draft.flag("codex") { Section("Codex model (optional)") { field("Model", "codex_model") } }
        }
    }

    @MainActor private func clearSecrets() {
        for key in ["api_keys", "auth_json", "proxy_url", "param_override", "header_override", "callback", "cli_key"] { draft.values.removeValue(forKey: key) }
        draft.oauth = nil; loginURL = nil; revealedKey = nil; reveal = false
    }
    private func object(_ data: Data) throws -> [String: Any] {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw GatewayEditorError.unconfirmed }
        return obj
    }
    private func channels() async throws -> [GatewayChannel] {
        let result: GatewayChannelList = try await api.gatewayRead(.channels); return result.channels
    }
    private func tokens() async throws -> [GatewayToken] {
        let result: GatewayTokenList = try await api.gatewayRead(.tokens); return result.tokens
    }
    private func prices() async throws -> [GatewayPrice] {
        let result: GatewayPriceList = try await api.gatewayRead(.pricing); return result.pricing
    }
    private func preflight(_ c: GatewayChannel) async throws {
        guard try await channels().contains(where: { $0.sameConfiguration(as: c) }) else { throw GatewayEditorError.changed }
    }
    private func preflight(_ t: GatewayToken) async throws {
        guard try await tokens().contains(t) else { throw GatewayEditorError.changed }
    }
    private func preflight(_ p: GatewayPrice) async throws {
        guard try await prices().contains(p) else { throw GatewayEditorError.changed }
    }
    private func confirmed(_ data: Data) throws {
        // Older gateway builds return an object without explicit ok; readback
        // below establishes the exact result. A negative acknowledgement fails closed.
        if data.isEmpty { return }
        let result = try object(data)
        if let ok = result["ok"] as? Bool, !ok { throw GatewayEditorError.unconfirmed }
        if result["error"] != nil || result["detail"] != nil { throw GatewayEditorError.unconfirmed }
    }
    private func matchesPayload(_ payload: [String: Any], record: [String: Any], excluding: Set<String>) -> Bool {
        payload.allSatisfy { key, value in
            if excluding.contains(key) { return true }
            guard let actual = record[key] else { return false }
            return NSDictionary(dictionary: ["value":value]).isEqual(to: ["value":actual])
        }
    }
    private func verify(_ section: String, key: String, id: String, payload: [String: Any]) async throws {
        let list = try object(await api.gatewayRequest([section]))
        guard let records = list[section] as? [[String: Any]],
              let row = records.first(where: { $0[key] as? String == id }),
              matchesPayload(payload, record: row, excluding: ["api_keys", "oauth", "auth_json", "header_override", "param_override", "proxy_url"]) else {
            throw GatewayEditorError.unconfirmed
        }
        if let keys = payload["api_keys"] as? [String] {
            guard let count = row["key_count"] as? Int, count == keys.count else { throw GatewayEditorError.unconfirmed }
        }
    }

    @MainActor private func submit() async {
        guard confirmation, !busy, !submitted else { return }
        busy = true; status = nil
        defer { busy = false }
        do {
            let payload = try draft.payload(for: edit)
            switch edit {
            case .channel(let c):
                let before = try await channels()
                if let c { guard before.contains(where: { $0.sameConfiguration(as: c) }) else { throw GatewayEditorError.changed } }
                else if before.contains(where: { $0.name == payload["name"] as? String }) { throw GatewayEditorError.changed }
                guard c == nil || !payload.isEmpty else { status = "No changes."; return }
                submitted = true
                let data = try await api.gatewayRequest(c.map { ["channels",$0.id] } ?? ["channels"], method: c == nil ? "POST" : "PATCH", payload: payload)
                try confirmed(data)
                let after = try await channels()
                let candidates = after.filter { row in
                    if let c { return row.id == c.id }
                    return !before.contains(where: { $0.id == row.id }) && row.name == payload["name"] as? String
                }
                guard candidates.count == 1, let actual = candidates.first else { throw GatewayEditorError.unconfirmed }
                try await verify("channels", key:"id", id:actual.id, payload:payload)
                let masked = ["api_keys","oauth","auth_json","header_override","param_override","proxy_url"].contains { payload[$0] != nil }
                status = masked ? "Channel record verified. Masked credential/override values cannot be independently read back." : "Channel changes verified."
            case .token(let t):
                let before = try await tokens()
                if let t { guard before.contains(t) else { throw GatewayEditorError.changed } }
                else if before.contains(where: { $0.name == payload["name"] as? String }) { throw GatewayEditorError.changed }
                guard t == nil || !payload.isEmpty else { status = "No changes."; return }
                submitted = true
                let data = try await api.gatewayRequest(t.map { ["tokens",$0.id] } ?? ["tokens"], method: t == nil ? "POST" : "PATCH", payload: payload)
                try confirmed(data)
                if let t {
                    try await verify("tokens", key:"id", id:t.id, payload:payload)
                } else {
                    let receipt = try object(data)
                    guard let token = receipt["token"] as? [String: Any], let id = token["id"] as? String,
                          !before.contains(where: { $0.id == id }), let key = token["key"] as? String, !key.isEmpty else {
                        throw GatewayEditorError.unconfirmed
                    }
                    // Never reveal a key associated with an unverified receipt.
                    try await verify("tokens", key:"id", id:id, payload:payload)
                    revealedKey = key
                }
                status = "Token changes verified."
            case .price(let p):
                let before = try await prices()
                if let p { guard before.contains(p) else { throw GatewayEditorError.changed } }
                else if before.contains(where: { $0.id == payload["model_name"] as? String }) { throw GatewayEditorError.changed }
                guard let model = payload["model_name"] as? String else { throw GatewayEditorError.changed }
                submitted = true
                try confirmed(await api.gatewayRequest(["pricing"], method:"POST", payload:payload))
                try await verify("pricing", key:"model_name", id:model, payload:payload)
                status = "Model price verified."
            case .channelAction(let c, let action):
                try await preflight(c)
                submitted = true
                switch action {
                case "delete":
                    try confirmed(await api.gatewayRequest(["channels",c.id], method:"DELETE"))
                    guard try await !channels().contains(where: { $0.id == c.id }) else { throw GatewayEditorError.unconfirmed }
                    status = "Channel removal verified."
                case "test":
                    let result = try object(await api.gatewayRequest(["channels",c.id,"test"], method:"POST"))
                    guard let ok = result["ok"] as? Bool else { throw GatewayEditorError.unconfirmed }
                    let code = result["status_code"] as? Int
                    status = (ok ? "Connection test passed" : "Connection test failed") + (code.map { " · HTTP \($0)" } ?? "") + "."
                default:
                    let result = try object(await api.gatewayRequest(["channels",c.id,"models","fetch"], method:"POST", query:[.init(name:"apply",value:"1")]))
                    guard let models = result["models"] as? [String], !models.isEmpty,
                          try await channels().contains(where: { $0.id == c.id && Set($0.models) == Set(models) }) else { throw GatewayEditorError.unconfirmed }
                    status = "Verified \(models.count) model IDs."
                }
            case .tokenDelete(let t):
                try await preflight(t); submitted = true
                try confirmed(await api.gatewayRequest(["tokens",t.id], method:"DELETE"))
                guard try await !tokens().contains(where: { $0.id == t.id }) else { throw GatewayEditorError.unconfirmed }
                status = "Token removal verified."
            case .priceDelete(let p):
                try await preflight(p)
                guard !p.id.contains("/"), !p.id.contains("\\") else { throw GatewayEditorError.field("The server’s safe scoped delete route does not support slash-containing model identifiers.") }
                submitted = true
                try confirmed(await api.gatewayRequest(["pricing",p.id], method:"DELETE"))
                guard try await !prices().contains(where: { $0.id == p.id }) else { throw GatewayEditorError.unconfirmed }
                status = "Model price removal verified."
            case .cli(let t):
                try await preflight(t); submitted = true
                let result = try object(await api.gatewayRequest(["tokens",t.id,"cli-config"], method:"POST",payload:payload))
                guard let targets = payload["targets"] as? [String], let written = result["written"] as? [String: Any],
                      targets.allSatisfy({ target in
                          if let bool = written[target] as? Bool { return bool }
                          if let path = written[target] as? String { return !path.isEmpty }
                          if written[target] is [String: Any] { return true }
                          return false
                      }), result["rotated"] as? Bool == draft.flag("rotate"),
                      try await tokens().contains(where: { $0.id == t.id }) else { throw GatewayEditorError.unconfirmed }
                if draft.flag("rotate") {
                    guard let key = result["key"] as? String, !key.isEmpty else { throw GatewayEditorError.unconfirmed }
                    revealedKey = key
                }
                status = "Server reported writing the selected CLI configurations."
            }
        } catch let GatewayEditorError.field(message) { status = message }
        catch GatewayEditorError.changed { status = "The selected record changed or already exists. No action was sent; close and refresh." }
        catch {
            status = submitted ? "Outcome not confirmed. Close and refresh before any further action; this request will not be replayed." : "Couldn’t verify the server record. No changes were sent."
        }
        if submitted {
            // Preserve the one-time freshly issued key only; clear input credentials.
            let key = revealedKey
            reviewedFields = [:]
            clearSecrets()
            revealedKey = key
        }
    }

    @MainActor private func fetchModels() async {
        guard !busy, !submitted else { return }; busy = true; status = nil
        defer { busy = false }
        do {
            guard case .channel(let channel) = edit else { return }
            let data: Data
            if let channel {
                try await preflight(channel)
                data = try await api.gatewayRequest(["channels",channel.id,"models","fetch"], method:"POST",query:[.init(name:"apply",value:"0")])
            } else {
                var body: [String: Any] = ["base_url":try draft.checkedURL("base_url", allowEmpty:false), "anthropic_base_url":try draft.checkedURL("anthropic_base_url", allowEmpty:true),
                                          "api_keys":draft.lines("api_keys"), "allow_private":draft.flag("allow_private"), "proxy_url":try draft.checkedURL("proxy_url", allowEmpty:true, proxy:true)]
                if let oauth = draft.oauth { body["oauth"] = oauth }
                else if !draft.text("auth_json").isEmpty { _ = try draft.object("auth_json"); body["auth_json"] = draft.text("auth_json") }
                else if draft.lines("api_keys").isEmpty { throw GatewayEditorError.field("Enter upstream credentials first.") }
                data = try await api.gatewayRequest(["channels","models","probe"], method:"POST",payload:body)
            }
            guard let models = try object(data)["models"] as? [String], models.count <= 10_000 else { throw GatewayEditorError.unconfirmed }
            draft.values["models"] = models.joined(separator:"\n")
            status = "Fetched \(models.count) model IDs. Review and save to apply."
        } catch let GatewayEditorError.field(message) { status = message }
        catch { status = "Couldn’t confirm model discovery. No model changes were submitted." }
    }
    @MainActor private func startOAuth() async {
        guard !busy, !submitted else { return }; busy = true; status = nil
        defer { busy = false }
        do {
            let result = try object(await api.gatewayRequest(["oauth","login","start"], method:"POST",payload:[:]))
            guard let raw = result["authorize_url"] as? String, let url = URL(string: raw),
                  url.scheme == "https", ["auth.openai.com","auth0.openai.com"].contains(url.host ?? ""),
                  url.user == nil, url.password == nil, url.fragment == nil else { throw GatewayEditorError.unconfirmed }
            loginURL = url; showCallback = true
            openURL(url)
        } catch { status = "Couldn’t start verified provider authorization." }
    }
    @MainActor private func completeOAuth() async {
        guard !busy, !submitted, showCallback else { return }; busy = true; status = nil
        defer { busy = false; draft.values["callback"] = "" }
        do {
            let url = draft.text("callback")
            guard let parts = URLComponents(string:url), parts.scheme == "http",
                  parts.host == "127.0.0.1", parts.port == 1455, parts.path == "/auth/callback",
                  parts.user == nil, parts.password == nil, parts.fragment == nil,
                  Set(parts.queryItems?.map(\.name) ?? []).isSuperset(of: ["code","state"]) else {
                throw GatewayEditorError.field("Paste the official loopback callback URL.")
            }
            let result = try object(await api.gatewayRequest(["oauth","login","complete"], method:"POST",payload:["callback_url":url,"proxy_url":try draft.checkedURL("proxy_url", allowEmpty:true, proxy:true)]))
            guard let oauth = result["oauth"] as? [String: Any], !oauth.isEmpty else { throw GatewayEditorError.unconfirmed }
            draft.oauth = oauth; loginURL = nil; showCallback = false
            status = "Authorization received. Review and save to apply to this channel."
        } catch let GatewayEditorError.field(message) { status = message }
        catch { showCallback = false; loginURL = nil; status = "Authorization was not confirmed. Start a new provider login if needed." }
    }
}
private extension Optional where Wrapped == String { var orEmpty: String { self ?? "" } }
