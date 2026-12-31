import SwiftUI
import UIKit

private struct MailAccount: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let email: String
    let protocolName: String?
    let updatedAt: Double?
    enum CodingKeys: String, CodingKey { case id, name, email, updatedAt; case protocolName = "protocol" }
    var title: String { name.isEmpty ? email : name }
}

private struct MailRule: Decodable, Identifiable, Equatable {
    let id: String
    let accountID: String
    let name: String
    let enabled: Bool
    let sender: String?
    let subject: String?
    let body: String?
    let timeRange: String?
    let webhookCount: Int?
    let updatedAt: Double?
    enum CodingKeys: String, CodingKey {
        case id, name, enabled, timeRange, webhookCount, updatedAt
        case accountID = "accountId", sender = "fromAddr", subject = "subjectContains", body = "bodyContains"
    }
    var title: String { name.isEmpty ? "Unnamed rule" : name }
    func withWebhookCount(_ count: Int) -> Self {
        .init(id: id, accountID: accountID, name: name, enabled: enabled, sender: sender,
              subject: subject, body: body, timeRange: timeRange, webhookCount: count, updatedAt: updatedAt)
    }

    var summary: String {
        ([sender, subject, body].compactMap { $0 }.filter { !$0.isEmpty }).joined(separator: " · ")
    }
}

private enum MailRuleWindow: String, CaseIterable, Identifiable {
    case twoDays = "2d", week = "1w", month = "1m", sixMonths = "6m"
    var id: Self { self }
    var title: String {
        switch self {
        case .twoDays: "2 days"
        case .week: "1 week"
        case .month: "1 month"
        case .sixMonths: "6 months"
        }
    }
}

private struct MailRuleDraft: Encodable {
    var name = ""
    var sender = ""
    var subject = ""
    var body = ""
    var window: MailRuleWindow = .month

    init() {}

    init(rule: MailRule) {
        name = rule.name
        sender = rule.sender ?? ""
        subject = rule.subject ?? ""
        body = rule.body ?? ""
        window = rule.timeRange.flatMap(MailRuleWindow.init(rawValue:)) ?? .month
    }

    private enum CodingKeys: String, CodingKey {
        case name, enabled
        case sender = "from_addr", subject = "subject_contains", body = "body_contains", window = "time_range"
    }

    var isValid: Bool { !trim(name).isEmpty && [name, sender, subject, body].allSatisfy { $0.count <= 500 } }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(trim(name), forKey: .name)
        try values.encode(trim(sender), forKey: .sender)
        try values.encode(trim(subject), forKey: .subject)
        try values.encode(trim(body), forKey: .body)
        try values.encode(window.rawValue, forKey: .window)
        try values.encode(false, forKey: .enabled)
    }

    func matches(_ rule: MailRule) -> Bool {
        !rule.enabled && rule.name == trim(name) && (rule.sender ?? "") == trim(sender)
            && (rule.subject ?? "") == trim(subject) && (rule.body ?? "") == trim(body)
            && rule.timeRange == window.rawValue
    }

    private func trim(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
}

private struct MailRulePatch: Encodable {
    let name: String?
    let sender: String?
    let subject: String?
    let body: String?
    let window: String?
    let enabled: Bool?

    private enum CodingKeys: String, CodingKey {
        case name, enabled
        case sender = "from_addr", subject = "subject_contains", body = "body_contains", window = "time_range"
    }

    init(draft: MailRuleDraft, enabled: Bool, original: MailRule) {
        let previous = MailRuleDraft(rule: original)
        func changed(_ new: String, _ old: String) -> String? {
            let value = new.trimmingCharacters(in: .whitespacesAndNewlines)
            return value == old.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : value
        }
        name = changed(draft.name, previous.name)
        sender = changed(draft.sender, previous.sender)
        subject = changed(draft.subject, previous.subject)
        body = changed(draft.body, previous.body)
        window = draft.window == previous.window ? nil : draft.window.rawValue
        self.enabled = enabled == original.enabled ? nil : enabled
    }

    var isValid: Bool {
        let changedText = [name, sender, subject, body].compactMap { $0 }
        return name != "" && changedText.allSatisfy { $0.count <= 500 }
            && (!changedText.isEmpty || window != nil || enabled != nil)
    }

    func matches(_ rule: MailRule, original: MailRule) -> Bool {
        rule.id == original.id && rule.accountID == original.accountID
            && rule.name == (name ?? original.name)
            && (rule.sender ?? "") == (sender ?? original.sender ?? "")
            && (rule.subject ?? "") == (subject ?? original.subject ?? "")
            && (rule.body ?? "") == (body ?? original.body ?? "")
            && rule.timeRange == (window ?? original.timeRange)
            && rule.enabled == (enabled ?? original.enabled)
    }
}

private struct MailRuleEditConflict: Error {
    let rules: [MailRule]
}

private struct MailAttachment: Decodable {
    let id: String?
    let name: String?
    let size: Int?
    let inline: Bool?
    enum CodingKeys: String, CodingKey { case id, name, size; case inline = "isInline" }
}

private struct MailItem: Decodable, Identifiable {
    let id: String
    let changekey: String?
    let subject: String?
    let sender: String?
    let senderName: String?
    let received: Double?
    let read: Bool?
    let hasAttachments: Bool?
    let to: [String]?
    let cc: [String]?
    let bodyText: String?
    let bodyPreview: String?
    let snippet: String?
    let bodyHTML: String?
    let attachments: [MailAttachment]?
    enum CodingKeys: String, CodingKey {
        case id, subject, changekey, to, cc, attachments
        case sender = "from", senderName = "fromName", received = "datetimeReceived"
        case read = "isRead", hasAttachments
        case bodyText, bodyPreview, snippet, bodyHTML = "bodyHtml"
    }
    static func linked(_ target: HomeMailTarget) -> Self {
        .init(id: target.messageID, changekey: target.changekey, subject: nil, sender: nil,
              senderName: nil, received: nil, read: nil, hasAttachments: nil, to: nil, cc: nil,
              bodyText: nil, bodyPreview: nil, snippet: nil, bodyHTML: nil, attachments: nil)
    }
    var title: String { subject.flatMap { $0.isEmpty ? nil : $0 } ?? "No subject" }
    var author: String { [senderName, sender].compactMap { $0 }.first { !$0.isEmpty } ?? "Unknown sender" }
    var date: Date? { received.flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil } }
    var preview: String? {
        for value in [bodyPreview, snippet, bodyText].compactMap({ $0 }) {
            let flat = value.prefix(240).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !flat.isEmpty { return flat }
        }
        return nil
    }
}

/// Existing, server-configured text-only mail tools. No chat, delivery, webhook,
/// attachment bytes, or AI Tool management is implicitly triggered here.
private struct MailAITool: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let model: String
    let runner: String?
    let prompt: String
    let enabled: Bool
    let budgetUsd: String
    let timeoutSecs: Int
    let updatedAt: Double

    var isRunnable: Bool {
        !id.isEmpty && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && enabled
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && updatedAt.isFinite && (1...600).contains(timeoutSecs)
            && Double(budgetUsd).map { $0.isFinite && $0 > 0 } == true
    }
    var modelLabel: String { model.isEmpty ? "Server default" : model }
}

private struct MailAITools: Decodable { let tools: [MailAITool] }

private struct MailAIInput: Encodable, Equatable, Sendable {
    let subject: String
    let from_name: String
    let from_addr: String
    let to: [String]
    let cc: [String]
    let attachments: [String]
    let body: String

    init?(_ message: MailItem) {
        subject = message.subject ?? ""
        from_name = message.senderName ?? ""
        from_addr = message.sender ?? ""
        to = message.to ?? []
        cc = message.cc ?? []
        attachments = (message.attachments ?? []).filter { $0.inline != true }.compactMap(\.name)
        let plain = (message.bodyText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !plain.isEmpty {
            body = plain
        } else if let html = message.bodyHTML, html.utf8.count <= 250_000 {
            var lines: [String] = []
            for block in MailBodyDocument.render(text: nil, html: html) {
                switch block {
                case .text(let text): lines.append(text)
                case .table(let table):
                    guard !table.limited else { return nil }
                    lines += table.rows.map { $0.map(\.text).joined(separator: " | ") }
                }
            }
            body = lines.joined(separator: "\n")
        } else { return nil }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              body.utf8.count <= 500_000 else { return nil }
    }
}

private struct MailAIResult: Decodable {
    struct Tool: Decodable { let id: String; let name: String }
    let tool: Tool
    let result: String
    let model: String
    let elapsedMs: Double
    let truncated: Bool
}

private enum MailAIRunIssue: LocalizedError {
    case routeRequired, changed, unavailable, uncertain
    var errorDescription: String? {
        switch self {
        case .routeRequired: "Connect normally to run AI tools. iCloud Bridge is not supported for this action."
        case .changed: "The message, account or AI tool changed. Reopen the message to review its current contents. Nothing was sent."
        case .unavailable: "Couldn’t confirm the current message or AI tool. Nothing was sent."
        case .uncertain: "The run may have started, but its result could not be verified. It was not retried."
        }
    }
}

private struct MailAccounts: Decodable { let accounts: [MailAccount] }
private struct MailRules: Decodable { let rules: [MailRule] }
private struct MailMessages: Decodable { let messages: [MailItem] }
private struct MailFetch: Encodable { let message_id: String; let changekey: String? }
private struct MailAttachmentFetch: Encodable { let message_id: String; let changekey: String?; let attachment_id: String }

private extension TaskManagerAPI {
    // All AI-tool reads and the single invocation stay on the configured normal
    // route. Generic request routing could otherwise consult a Bridge snapshot.
    private func mailAINormalRoute() async throws -> TaskManagerAPI {
        guard await currentRouteMode() == "connected" else { throw MailAIRunIssue.routeRequired }
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.normalRouteAvailable(),
              await route.currentRouteMode() == "connected" else { throw MailAIRunIssue.routeRequired }
        return route
    }

    private func mailAIDirect<Value: Decodable>(_ segments: [String], method: String = "GET",
                                                 body: Data? = nil, timeout: TimeInterval = 15) async throws -> Value {
        let response = try await directResourceResponse(.init(segments: segments, query: [], method: method,
            body: body, contentType: nil, headers: [:], rawText: false, timeout: timeout, includeToken: true))
        guard (200..<300).contains(response.status) else { throw Failure.http(response.status) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Value.self, from: response.data)
    }

    func mailAIToolCatalog() async throws -> [MailAITool] {
        let route = try await mailAINormalRoute()
        let response: MailAITools = try await route.mailAIDirect(["api", "mails", "ai-tools"])
        return response.tools.filter { tool in
            tool.isRunnable && response.tools.filter { $0.id == tool.id }.count == 1
        }
    }

    func runMailAITool(_ expectedTool: MailAITool, account: MailAccount,
                       message: MailItem, expectedInput: MailAIInput) async throws -> MailAIResult {
        let route = try await mailAINormalRoute()
        // Read the exact selected account and message, not an inbox row or a
        // cached/other-account message with the same opaque provider ID.
        do {
            let latestAccount: MailAccount = try await route.mailAIDirect(["api", "mails", "accounts", account.id])
            guard latestAccount == account, account.updatedAt != nil else { throw MailAIRunIssue.changed }
            let freshMessage: MailItem = try await route.mailAIDirect(["api", "mails", "accounts", account.id, "message"],
                method: "POST", body: JSONEncoder().encode(MailFetch(message_id: message.id, changekey: message.changekey)))
            guard freshMessage.id == message.id, freshMessage.changekey == message.changekey,
                  MailAIInput(freshMessage) == expectedInput else { throw MailAIRunIssue.changed }
            let catalog: MailAITools = try await route.mailAIDirect(["api", "mails", "ai-tools"])
            guard catalog.tools.filter({ $0.id == expectedTool.id }) == [expectedTool], expectedTool.isRunnable else {
                throw MailAIRunIssue.changed
            }
        } catch let issue as MailAIRunIssue { throw issue }
        catch { throw MailAIRunIssue.unavailable }
        // The server does not provide a compare-and-run API. Revalidate just
        // before dispatch and do not ever submit through Bridge or auto-retry.
        guard await route.currentRouteMode() == "connected", await route.normalRouteAvailable(),
              await route.currentRouteMode() == "connected", !Task.isCancelled else { throw MailAIRunIssue.routeRequired }
        let encoded = try JSONEncoder().encode(expectedInput)
        guard encoded.count <= 1_000_000 else { throw MailAIRunIssue.unavailable }
        do {
            let result: MailAIResult = try await route.mailAIDirect(["api", "mails", "ai-tools", expectedTool.id, "run"],
                method: "POST", body: encoded, timeout: TimeInterval(expectedTool.timeoutSecs + 15))
            guard result.tool.id == expectedTool.id, result.tool.name == expectedTool.name,
                  result.elapsedMs.isFinite, result.elapsedMs >= 0,
                  !result.result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  result.result.utf8.count <= 1_000_000 else { throw MailAIRunIssue.uncertain }
            return result
        } catch { throw MailAIRunIssue.uncertain }
    }

    func mailAccounts() async throws -> [MailAccount] {
        let response: MailAccounts = try await request(["api", "mails", "accounts"])
        return response.accounts
    }

    func mailRules() async throws -> [MailRule] {
        let response: MailRules = try await request(["api", "mails", "rules"])
        return response.rules
    }

    func createDisabledMailRule(account: MailAccount, draft: MailRuleDraft) async throws -> [MailRule] {
        guard draft.isValid,
              try await mailAccounts().contains(where: { $0.id == account.id && $0.email == account.email })
        else { throw Failure.invalidResponse }
        let receipt: MailRule = try await request(["api", "mails", "accounts", account.id, "rules"],
                                                   method: "POST", body: JSONEncoder().encode(draft))
        guard receipt.accountID == account.id, !receipt.id.isEmpty, draft.matches(receipt)
        else { throw Failure.invalidResponse }
        let updated = try await mailRules()
        guard updated.contains(where: { $0.id == receipt.id && $0.accountID == account.id && draft.matches($0) })
        else { throw Failure.invalidResponse }
        return updated
    }

    func updateMailRule(_ original: MailRule, patch: MailRulePatch) async throws -> [MailRule] {
        guard patch.isValid else { throw Failure.invalidResponse }
        let latest = try await mailRules()
        guard latest.first(where: { $0.id == original.id && $0.accountID == original.accountID }) == original else {
            throw MailRuleEditConflict(rules: latest)
        }
        let receipt: MailRule = try await request(["api", "mails", "rules", original.id],
                                                   method: "PATCH", body: JSONEncoder().encode(patch))
        guard patch.matches(receipt, original: original) else { throw Failure.invalidResponse }
        let updated = try await mailRules()
        guard updated.contains(where: { patch.matches($0, original: original) })
        else { throw Failure.invalidResponse }
        return updated
    }

    func deleteMailRule(_ original: MailRule, account: MailAccount) async throws -> [MailRule] {
        guard original.accountID == account.id else { throw Failure.invalidResponse }
        let path = ["api", "mails", "accounts", account.id, "rules"]
        let current: MailRules = try await request(path)
        guard current.rules.first(where: { $0.id == original.id && $0.accountID == account.id }) == original
        else { throw MailRuleEditConflict(rules: current.rules) }
        struct Receipt: Decodable { let deleted: String }
        let receipt: Receipt = try await request(["api", "mails", "rules", original.id], method: "DELETE")
        guard receipt.deleted == original.id else { throw Failure.invalidResponse }
        let refreshed: MailRules = try await request(path)
        guard refreshed.rules.allSatisfy({ $0.accountID == account.id && $0.id != original.id })
        else { throw Failure.invalidResponse }
        return refreshed.rules
    }

    func mailMessages(account: String, rule: String?, field: MailSearchField, text: String, force: Bool) async throws -> [MailItem] {
        var query = [URLQueryItem(name: "limit", value: "100")]
        if let rule { query.append(URLQueryItem(name: "rule_id", value: rule)) }
        if force { query.append(URLQueryItem(name: "force", value: "true")) }
        if !text.isEmpty { query.append(URLQueryItem(name: field.rawValue, value: text)) }
        let response: MailMessages = try await request(["api", "mails", "accounts", account, "messages"], query: query)
        return response.messages
    }

    func mailDownload(account: String, item: MailItem, attachmentID: String, to destination: URL) async throws {
        let body = try JSONEncoder().encode(MailAttachmentFetch(message_id: item.id, changekey: item.changekey,
                                                                  attachment_id: attachmentID))
        try await downloadResource(["api", "mails", "accounts", account, "attachment"],
                                   method: "POST", body: body, to: destination)
    }

    func mailMessage(account: String, item: MailItem) async throws -> MailItem {
        let message: MailItem = try await request(["api", "mails", "accounts", account, "message"], method: "POST",
                          body: JSONEncoder().encode(MailFetch(message_id: item.id, changekey: item.changekey)))
        guard message.id == item.id else { throw Failure.invalidResponse }
        return message
    }
}

private enum MailSearchField: String, CaseIterable {
    case subject, from, body
    var title: String {
        switch self {
        case .subject: "Subject"
        case .from: "Sender"
        case .body: "Body"
        }
    }
}

private struct MailMailbox: Identifiable {
    let accounts: [MailAccount]
    let rule: MailRule?
    let allInboxes: Bool

    init(account: MailAccount, rule: MailRule? = nil) {
        accounts = [account]
        self.rule = rule
        allInboxes = false
    }

    init(all accounts: [MailAccount]) {
        self.accounts = accounts
        rule = nil
        allInboxes = true
    }

    var id: String {
        if allInboxes { return "all-inboxes" }
        return (accounts.first?.id ?? "") + ":" + (rule?.id ?? "inbox")
    }
    var title: String { allInboxes ? "All Inboxes" : rule?.title ?? "Inbox" }
    var context: String? { allInboxes ? nil : accounts.first?.title }
    var icon: String { allInboxes ? "tray.2" : rule == nil ? "tray" : "line.3.horizontal.decrease" }
}

private struct MailMessageReference: Identifiable {
    struct ID: Hashable { let account: String; let message: String }
    let account: MailAccount
    let item: MailItem
    var id: ID { ID(account: account.id, message: item.id) }
}

struct NativeMailView: View {
    let api: TaskManagerAPI
    @Environment(\.workspacePanePalette) private var palette
    @State private var accounts: [MailAccount] = []
    @State private var rules: [MailRule] = []
    @State private var phase = MailPhase.loading
    @State private var mailbox: MailMailbox?
    @State private var selected: MailMessageReference?
    @Binding var showsMailSettings: Bool
    var homeMessage: HomeMailTarget? = nil
    @State private var resolvedHomeMessage = false
    @State private var opensNewAccountFromEmpty = false
    @State private var showsMailboxes = false
    @State private var wide = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            switch phase {
            case .loading:
                ProgressView("Loading mail accounts").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed:
                MailLoadFailure(message: homeMessage == nil ? "Couldn’t load mail accounts." : "Couldn’t open the linked mailbox.", retry: load)
            case .loaded:
                if accounts.isEmpty {
                    ContentUnavailableView {
                        Label("No mail accounts", systemImage: "envelope")
                    } description: {
                        Text("Add an IMAP or Exchange account to start receiving mail here.")
                    } actions: {
                        emptyMailSettingsEntry
                    }
                } else if isWide(geometry.size) {
                    wideBrowser(width: geometry.size.width)
                } else if homeMessage != nil, let selected {
                    MailMessageDetail(api: api, account: selected.account, item: selected.item, showAccountContext: true)
                        .id(selected.id)
                } else if homeMessage != nil, let mailbox {
                    MailMessageList(api: api, mailbox: mailbox)
                        .id(mailbox.id)
                } else {
                    mailboxCatalog(inDrawer: false).widePageRail(.directory)
                }
            }
        }
        .background { palette.detail.ignoresSafeArea(.container) }
        .onGeometryChange(for: Bool.self) { isWide($0.size) } action: { wide = $0 }
        .navigationTitle(wide ? "" : (homeMessage != nil ? "Message" : "Mailboxes"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .toolbar {
            if phase == .loaded, !accounts.isEmpty {
                if wide {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(showsMailboxes ? "Hide mailboxes" : "Show mailboxes", systemImage: "sidebar.left") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            openDrawer(!showsMailboxes)
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier(showsMailboxes ? "mail-hide-mailboxes" : "mail-show-mailboxes")
                    }
                } else if homeMessage != nil, let mailbox {
                    ToolbarItem(placement: .primaryAction) {
                        NavigationLink {
                            MailMessageList(api: api, mailbox: mailbox)
                        } label: {
                            Label("Open Inbox", systemImage: "tray")
                        }
                        .accessibilityIdentifier("mail-home-open-inbox")
                    }
                } else {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Mail Settings", systemImage: "gearshape") { showsMailSettings = true }
                            .accessibilityIdentifier("mail-settings-entry")
                    }
                }
            }
        }
        .navigationDestination(isPresented: $showsMailSettings) {
            if opensNewAccountFromEmpty {
                MailAccountEditor(api: api, onSaved: refreshAccounts)
            } else {
                MailSettingsOverview(api: api, accounts: accounts, rules: $rules, reloadAccounts: refreshAccounts, removeAccount: removeAccount)
            }
        }
        .onChange(of: showsMailSettings) { _, shown in
            if !shown { opensNewAccountFromEmpty = false }
        }
        .onChange(of: rules) { _, replacement in
            guard let mailbox, let rule = mailbox.rule, let account = mailbox.accounts.first else { return }
            if let updated = replacement.first(where: { $0.id == rule.id && $0.accountID == account.id && $0.enabled }) {
                self.mailbox = MailMailbox(account: account, rule: updated)
            } else {
                self.mailbox = accounts.count > 1 ? MailMailbox(all: accounts) : MailMailbox(account: account)
                selected = nil
            }
        }
    }

    private func isWide(_ size: CGSize) -> Bool {
        size.width >= 710 && size.width > size.height && !typeSize.isAccessibilitySize
    }

    private func openDrawer(_ open: Bool) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.20)) { showsMailboxes = open }
    }

    private func wideBrowser(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                Group {
                    if let mailbox {
                        MailMessageList(api: api, mailbox: mailbox,
                                        selectedID: selected?.id, onSelect: { selected = $0 })
                            .id(mailbox.id)
                    }
                }
                .frame(width: min(480, max(280, (width * 0.43).rounded())))
                .frame(maxHeight: .infinity)
                Divider()
                Group {
                    if let selected {
                        MailMessageDetail(api: api, account: selected.account, item: selected.item, embedded: true)
                            .id(selected.id)
                    } else {
                        ContentUnavailableView("No message selected", systemImage: "envelope.open",
                                               description: Text("Choose a message to read it here."))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .accessibilityHidden(showsMailboxes)
            .allowsHitTesting(!showsMailboxes)

            if showsMailboxes {
                Button {
                    openDrawer(false)
                } label: {
                    Rectangle().fill(.black.opacity(0.27))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close mailboxes")
                .ignoresSafeArea(edges: .bottom)

                VStack(spacing: 0) {
                    HStack {
                        Text("Mailboxes").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        Button {
                            openDrawer(false)
                            showsMailSettings = true
                        } label: {
                            Image(systemName: "gearshape").font(.body.weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44)
                                .modifier(MailGlassCapsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Mail Settings")
                        .accessibilityIdentifier("mail-settings-entry")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    mailboxCatalog(inDrawer: true)
                }
                .frame(width: min(335, max(238, (width * 0.33).rounded())))
                .frame(maxHeight: .infinity)
                .background(.regularMaterial)
                .overlay(alignment: .trailing) { Divider() }
                .shadow(color: .black.opacity(0.22), radius: 15, x: 4)
                .transition(.move(edge: .leading).combined(with: .opacity))
                .accessibilityAction(.escape) { openDrawer(false) }
            }
        }
        .background(palette.detail)
    }

    private func mailboxCatalog(inDrawer: Bool) -> some View {
        List {
            if accounts.count > 1 {
                Section {
                    mailboxRow(MailMailbox(all: accounts), inDrawer: inDrawer)
                }
            }
            ForEach(accounts) { account in
                WorkspaceDirectorySection {
                    mailboxRow(MailMailbox(account: account), inDrawer: inDrawer)
                    ForEach(rules.filter { $0.accountID == account.id && $0.enabled }) { rule in
                        mailboxRow(MailMailbox(account: account, rule: rule), inDrawer: inDrawer)
                    }
                } header: {
                    Text(account.title).textCase(nil).font(.subheadline.weight(.semibold))
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(inDrawer ? .hidden : .automatic)
        .accessibilityIdentifier("mail-mailboxes")
        .refreshable { await load() }
    }

    private var emptyMailSettingsEntry: some View {
        Button("New Account", systemImage: "plus") {
            opensNewAccountFromEmpty = true
            showsMailSettings = true
        }
        .accessibilityIdentifier("mail-empty-new-account")
    }

    @ViewBuilder private func mailboxRow(_ value: MailMailbox, inDrawer: Bool) -> some View {
        if inDrawer {
            let active = mailbox?.id == value.id
            Button {
                if !active {
                    selected = nil
                    mailbox = value
                }
                openDrawer(false)
            } label: {
                mailboxLabel(value, selected: active)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(active ? Color.primary.opacity(0.10) : .clear, in: Capsule())
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("mail-mailbox-" + value.id)
        } else {
            NavigationLink {
                MailMessageList(api: api, mailbox: value)
            } label: { mailboxLabel(value, selected: false) }
            .accessibilityIdentifier("mail-mailbox-" + value.id)
        }
    }

    private func mailboxLabel(_ value: MailMailbox, selected: Bool) -> some View {
        HStack(spacing: 13) {
            Image(systemName: value.icon)
                .font(.title3.weight(.medium)).frame(width: 26)
                .foregroundStyle(Color.accentColor).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(value.title).fontWeight(selected ? .semibold : .regular)
                if let summary = value.rule?.summary, !summary.isEmpty {
                    Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 33, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func removeAccount(_ id: String) {
        accounts.removeAll { $0.id == id }
        rules.removeAll { $0.accountID == id }
        if selected?.account.id == id { selected = nil }
        if mailbox?.accounts.contains(where: { $0.id == id }) == true {
            mailbox = accounts.count > 1 ? MailMailbox(all: accounts) : accounts.first.map { MailMailbox(account: $0) }
            selected = nil
        }
    }

    private func refreshAccounts() async {
        guard let latest = try? await api.mailAccounts(), !Task.isCancelled else { return }
        accounts = latest
        let active = Set(latest.map(\.id))
        rules.removeAll { !active.contains($0.accountID) }
        if let selected, !active.contains(selected.account.id) { self.selected = nil }
        if latest.isEmpty {
            mailbox = nil
            selected = nil
        } else if mailbox == nil {
            mailbox = latest.count > 1 ? MailMailbox(all: latest) : latest.first.map { MailMailbox(account: $0) }
        } else if let current = mailbox, !current.allInboxes,
           let account = latest.first(where: { $0.id == current.accounts.first?.id }) {
            if account.email != current.accounts.first?.email || account.protocolName != current.accounts.first?.protocolName {
                selected = nil
            }
            mailbox = MailMailbox(account: account, rule: current.rule)
        } else {
            mailbox = latest.count > 1 ? MailMailbox(all: latest) : latest.first.map { MailMailbox(account: $0) }
            selected = nil
        }
    }

    private func load() async {
        do {
            async let nextAccounts = api.mailAccounts()
            async let nextRules = api.mailRules()
            let (loadedAccounts, loadedRules) = try await (nextAccounts, nextRules)
            guard !Task.isCancelled else { return }
            let old = mailbox
            accounts = loadedAccounts
            rules = loadedRules

            if let target = homeMessage, !resolvedHomeMessage {
                guard let account = loadedAccounts.first(where: { $0.id == target.accountID }),
                      !target.messageID.isEmpty else {
                    mailbox = nil
                    selected = nil
                    phase = .failed
                    return
                }
                mailbox = MailMailbox(account: account)
                selected = MailMessageReference(account: account, item: .linked(target))
                showsMailboxes = false
                resolvedHomeMessage = true
                phase = .loaded
                return
            }

            if let old, !old.allInboxes,
               let account = loadedAccounts.first(where: { $0.id == old.accounts.first?.id }),
               old.rule == nil || loadedRules.contains(where: { $0.id == old.rule?.id && $0.enabled }) {
                mailbox = MailMailbox(account: account, rule: loadedRules.first { $0.id == old.rule?.id })
            } else if loadedAccounts.count > 1 {
                mailbox = MailMailbox(all: loadedAccounts)
            } else {
                mailbox = loadedAccounts.first.map { MailMailbox(account: $0) }
            }
            if old?.id != mailbox?.id || !(mailbox?.accounts.contains { $0.id == selected?.account.id } ?? false) {
                selected = nil
            }
            phase = .loaded
        } catch {
            if !Task.isCancelled { phase = .failed }
        }
    }
}

private struct MailSettingsOverview: View {
    let api: TaskManagerAPI
    let accounts: [MailAccount]
    @Binding var rules: [MailRule]
    let reloadAccounts: () async -> Void
    let removeAccount: (String) -> Void
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var accountID: String?
    @State private var selectedRuleID: String?
    @State private var creation: Creation?

    private enum Creation: Hashable {
        case account, rule(String), webhook
    }

    private var currentAccount: MailAccount? {
        accounts.first(where: { $0.id == accountID }) ?? accounts.first
    }

    var body: some View {
        ModuleSplitViewport { layout in
            if let account = currentAccount {
                let accountRules = rules.filter { $0.accountID == account.id }
                if layout.split && !typeSize.isAccessibilitySize {
                    layout.columns {
                        directory(account: account, rules: accountRules, split: true)
                    } detail: {
                        if let rule = accountRules.first(where: { $0.id == selectedRuleID }) {
                            MailRuleSettingsDetail(api: api, initialRule: rule, account: account, rules: $rules, embedded: true)
                                .id(rule.id)
                        } else {
                            accountOverview(account, rules: accountRules)
                                .id(account.id)
                        }
                    }
                } else {
                    directory(account: account, rules: accountRules, split: false)
                        .workspacePaneCanvas(palette.grouped)
                }
            } else {
                ContentUnavailableView {
                    Label("No mail accounts", systemImage: "envelope")
                } description: {
                    Text("Add an IMAP or Exchange account to start receiving mail here.")
                } actions: {
                    NavigationLink {
                        MailWebhookEndpointsView(api: api)
                    } label: {
                        Label("Webhook destinations", systemImage: "link")
                    }
                }
                .workspacePaneCanvas(palette.grouped)
            }
        }
        .navigationTitle("Mail Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("New Account", systemImage: "envelope.badge") { creation = .account }
                        .accessibilityIdentifier("mail-settings-new-account")
                    Button("New Rule", systemImage: "line.3.horizontal.decrease") {
                        if let account = currentAccount { creation = .rule(account.id) }
                    }
                    .disabled(currentAccount == nil)
                    .accessibilityIdentifier("mail-settings-new-rule")
                    Button("New Webhook", systemImage: "link") { creation = .webhook }
                        .accessibilityIdentifier("mail-settings-new-webhook")
                } label: {
                    Label("Add to Mail", systemImage: "plus").labelStyle(.iconOnly)
                }
                .accessibilityIdentifier("mail-settings-add")
            }
        }
        .navigationDestination(item: $creation) { destination in
            switch destination {
            case .account:
                MailAccountEditor(api: api, onSaved: reloadAccounts)
            case .rule(let accountID):
                if let account = accounts.first(where: { $0.id == accountID }) {
                    MailRuleEditor(api: api, account: account) { self.rules = $0 }
                } else {
                    ContentUnavailableView("Mailbox unavailable", systemImage: "envelope",
                                           description: Text("Go back and choose an available mailbox."))
                        .workspacePaneCanvas(palette.grouped)
                }
            case .webhook:
                MailNewWebhookDestinationView(api: api)
            }
        }
    }

    private func directory(account: MailAccount, rules: [MailRule], split: Bool) -> some View {
        List {
            WorkspaceDirectorySection("Account", plainOnCatalyst: split) {
                if accounts.count > 1 {
                    Picker(selection: Binding(get: { account.id }, set: { id in
                        accountID = id
                        selectedRuleID = nil
                    })) {
                        ForEach(accounts) { Text($0.title).tag($0.id) }
                    } label: {
                        Label("Mailbox", systemImage: "envelope")
                    }
                    .pickerStyle(.menu)
                    .workspaceFormPickerChrome()
                    .accessibilityIdentifier("mail-settings-account-picker")
                    .workspaceSplitDirectoryRow(split)
                } else if split {
                    Label(account.title, systemImage: "envelope")
                        .workspaceSplitDirectoryRow()
                }
                if split {
                    let active = selectedRuleID == nil
                    Button {
                        selectedRuleID = nil
                    } label: {
                        Label("Account overview", systemImage: "info.circle")
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .workspaceDirectorySelection(active)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .workspaceSplitDirectoryRow()
                } else {
                    accountMetadata(account)
                    editAccount(account)
                }
            }
            Section {
                NavigationLink {
                    MailWebhookEndpointsView(api: api)
                } label: {
                    Label("Webhook destinations", systemImage: "link")
                }
                .accessibilityIdentifier("mail-settings-webhook-endpoints")
                .workspaceSplitDirectoryRow(split)
            }
            WorkspaceDirectorySection(plainOnCatalyst: split) {
                if rules.isEmpty {
                    Text("No rules yet").foregroundStyle(.secondary)
                        .workspaceSplitDirectoryRow(split)
                }
                ForEach(rules) { rule in
                    if split {
                        let active = selectedRuleID == rule.id
                        Button {
                            selectedRuleID = rule.id
                        } label: {
                            ruleLabel(rule)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .workspaceDirectorySelection(active)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("mail-settings-rule-" + rule.id)
                        .workspaceSplitDirectoryRow()
                    } else {
                        NavigationLink {
                            MailRuleSettingsDetail(api: api, initialRule: rule, account: account, rules: $rules, embedded: false)
                        } label: {
                            ruleLabel(rule)
                        }
                        .accessibilityIdentifier("mail-settings-rule-" + rule.id)
                    }
                }
            } header: {
                Text("Rules (\(rules.count))")
            } footer: {
                if !split { Text("New rules start disabled. Select a rule to change its filters or linked webhooks.") }
            }
        }
        .workspaceSplitDirectoryStyle(split)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("mail-settings-directory")
    }

    private func accountOverview(_ account: MailAccount, rules: [MailRule]) -> some View {
        List {
            Section {
                Label {
                    Text(account.title).font(.title2.bold())
                } icon: {
                    Image(systemName: "envelope.fill").foregroundStyle(Color.accentColor)
                }
                .accessibilityAddTraits(.isHeader)
                accountMetadata(account)
                editAccount(account)
            }
            Section("Rules") {
                LabeledContent("Enabled", value: String(rules.filter(\.enabled).count))
                LabeledContent("Disabled", value: String(rules.filter { !$0.enabled }.count))
            }
        }
        .listStyle(.insetGrouped)
        .widePageRail(.settings, paneOwnsBackground: true)
        .accessibilityIdentifier("mail-settings-account-overview")
    }

    private func editAccount(_ account: MailAccount) -> some View {
        NavigationLink {
            MailAccountEditor(api: api, accountID: account.id, onSaved: reloadAccounts, onDeleted: { id in
                if accountID == id { accountID = nil }
                selectedRuleID = nil
                removeAccount(id)
            })
        } label: {
            Label("Edit account", systemImage: "pencil")
        }
        .accessibilityIdentifier("mail-settings-edit-account-" + account.id)
    }

    @ViewBuilder private func accountMetadata(_ account: MailAccount) -> some View {
        MailSettingsField(title: "Email", value: account.email)
            .accessibilityIdentifier("mail-settings-email-" + account.id)
        if let transport = account.protocolName, !transport.isEmpty {
            LabeledContent("Protocol", value: transport.uppercased())
                .accessibilityIdentifier("mail-settings-protocol-" + account.id)
        }
    }

    private func ruleLabel(_ rule: MailRule) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease")
                .foregroundStyle(Color.accentColor)
                .alignmentGuide(.top) { $0[.top] - 2 }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(rule.title).font(.subheadline.weight(.semibold))
                MailRuleState(enabled: rule.enabled)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct MailRuleState: View {
    let enabled: Bool

    var body: some View {
        Label(enabled ? "Enabled" : "Disabled",
              systemImage: enabled ? "checkmark.circle.fill" : "pause.circle")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .symbolRenderingMode(.hierarchical)
            .labelStyle(.titleAndIcon)
    }
}

private struct MailSettingsField: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct MailRuleSettingsDetail: View {
    let api: TaskManagerAPI
    let initialRule: MailRule
    let account: MailAccount
    @Binding var rules: [MailRule]
    let embedded: Bool
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false
    @State private var deleteOriginal: MailRule?
    @State private var deleting = false
    @State private var deleteIssue: String?

    private var currentRule: MailRule? {
        rules.first { $0.id == initialRule.id && $0.accountID == account.id }
    }

    private var rule: MailRule { currentRule ?? initialRule }

    var body: some View {
        if embedded {
            fields
        } else {
            fields
                .workspacePaneCanvas(palette.grouped)
                .navigationTitle("Rule Details")
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var fields: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(rule.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(account.title).font(.subheadline).foregroundStyle(.secondary)
                    MailRuleState(enabled: rule.enabled)
                }
                .padding(.vertical, 5)
                if let currentRule {
                    NavigationLink {
                        MailRuleEditor(api: api, account: account, original: currentRule) { rules = $0 }
                    } label: {
                        Label("Edit rule", systemImage: "pencil")
                    }
                    .accessibilityIdentifier("mail-settings-edit-rule")
                } else {
                    Text("This rule is no longer available.").foregroundStyle(.secondary)
                }
            }
            Section("Match conditions") {
                if rule.summary.isEmpty {
                    Text("No match conditions set").foregroundStyle(.secondary)
                }
                condition("Sender", value: rule.sender)
                condition("Subject contains", value: rule.subject)
                condition("Body contains", value: rule.body)
            }
            if let range = rule.timeRange, !range.isEmpty {
                Section("Processing") {
                    LabeledContent("Look back", value: MailRuleWindow(rawValue: range)?.title ?? range)
                        .accessibilityIdentifier("mail-settings-look-back")
                }
            }
            if currentRule != nil {
                Section("Delivery") {
                    NavigationLink {
                        MailRuleWebhooksView(api: api, ruleID: rule.id, onCountChanged: { count in
                            if let index = rules.firstIndex(where: { $0.id == rule.id && $0.accountID == account.id }) {
                                rules[index] = rules[index].withWebhookCount(count)
                            }
                        })
                    } label: {
                        if let count = rule.webhookCount {
                            LabeledContent("Linked webhooks", value: String(count))
                        } else {
                            Text("Linked webhooks")
                        }
                    }
                    .accessibilityIdentifier("mail-settings-rule-webhooks")
                }
                Section {
                    Button("Remove rule", systemImage: "trash", role: .destructive) {
                        deleteOriginal = currentRule
                        confirmingDelete = true
                    }
                        .disabled(deleting || deleteIssue != nil)
                        .accessibilityIdentifier("mail-rule-remove")
                        .alert("Remove mail rule?", isPresented: $confirmingDelete) {
                            Button("Cancel", role: .cancel) {}
                            Button("Remove rule", role: .destructive, action: deleteRule)
                        } message: {
                            Text("Remove \(deleteOriginal?.title ?? rule.title) and its linked webhook deliveries for \(account.email)? This does not delete your email messages.")
                        }
                    if deleting { ProgressView("Removing rule…") }
                    if let deleteIssue { Text(deleteIssue).foregroundStyle(.secondary) }
                }
            }
        }
        .disabled(deleting)
        .listStyle(.insetGrouped)
        .widePageRail(.settings, paneOwnsBackground: true)
        .accessibilityIdentifier("mail-settings-rule-detail")
    }

    private func deleteRule() {
        guard !deleting, deleteIssue == nil, let deleteOriginal,
              currentRule == deleteOriginal else { return }
        deleting = true
        Task {
            defer { deleting = false }
            do {
                let refreshed = try await api.deleteMailRule(deleteOriginal, account: account)
                rules = rules.filter { $0.accountID != account.id } + refreshed
                if !embedded { dismiss() }
            } catch let conflict as MailRuleEditConflict {
                let scoped = conflict.rules.filter { $0.accountID == account.id }
                rules = rules.filter { $0.accountID != account.id } + scoped
                deleteIssue = "The rule changed on the server. Go back and open it again before removing it."
            } catch {
                deleteIssue = "Couldn’t verify rule removal. Go back and reload Mail before trying again."
            }
        }
    }

    @ViewBuilder private func condition(_ title: LocalizedStringKey, value: String?) -> some View {
        if let value, !value.isEmpty {
            MailSettingsField(title: title, value: value)
        }
    }
}

private struct MailRuleEditor: View {
    let api: TaskManagerAPI
    let account: MailAccount
    let original: MailRule?
    let onSave: ([MailRule]) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @State private var draft: MailRuleDraft
    @State private var enabled: Bool
    @State private var confirmation = false
    @State private var saving = false
    @State private var conflict = false
    @State private var needsVerification = false

    init(api: TaskManagerAPI, account: MailAccount, original: MailRule? = nil,
         onSave: @escaping ([MailRule]) -> Void) {
        self.api = api
        self.account = account
        self.original = original
        self.onSave = onSave
        _draft = State(initialValue: original.map(MailRuleDraft.init(rule:)) ?? MailRuleDraft())
        _enabled = State(initialValue: original?.enabled ?? false)
    }

    private var change: MailRulePatch? { original.map { MailRulePatch(draft: draft, enabled: enabled, original: $0) } }
    private var canSave: Bool { change?.isValid ?? draft.isValid }

    var body: some View {
        Form {
            Section("Account") { Text(account.title) }
            Section("Rule") {
                TextField("Name", text: $draft.name)
                    .accessibilityIdentifier(original == nil ? "mail-new-rule-name" : "mail-edit-rule-name")
                if original != nil {
                    Toggle("Enabled", isOn: $enabled).accessibilityIdentifier("mail-edit-rule-enabled")
                }
            }
            Section("Match conditions") {
                TextField("Sender", text: $draft.sender).textInputAutocapitalization(.never)
                    .accessibilityIdentifier("mail-edit-rule-sender")
                TextField("Subject contains", text: $draft.subject, axis: .vertical)
                    .accessibilityIdentifier("mail-edit-rule-subject")
                TextField("Body contains", text: $draft.body, axis: .vertical)
                    .accessibilityIdentifier("mail-edit-rule-body")
            }
            Section("Processing") {
                Picker("Look back", selection: $draft.window) {
                    ForEach(MailRuleWindow.allCases) { Text($0.title).tag($0) }
                }
                if let count = original?.webhookCount {
                    LabeledContent("Linked webhooks", value: String(count))
                }
            }
            Section {
                if saving {
                    ProgressView("Saving rule…")
                } else if conflict {
                    Text("This rule changed on the server. Go back and reopen the editor to review the latest values.")
                        .foregroundStyle(.secondary)
                } else if needsVerification {
                    Text("Couldn’t verify the result. Check the rules list before trying again.")
                        .foregroundStyle(.secondary)
                } else {
                    Button(original == nil ? "Save as disabled" : "Save changes") { confirmation = true }
                        .disabled(!canSave)
                        .accessibilityIdentifier(original == nil ? "mail-new-rule-save" : "mail-edit-rule-save")
                }
            } footer: {
                if original == nil {
                    Text("A disabled rule does not process mail or trigger webhooks.")
                }
            }
        }
        .disabled(saving)
        .widePageRail(.settings, paneOwnsBackground: true)
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle(original == nil ? "New Mail Rule" : "Edit Mail Rule")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .alert(original == nil ? "Save disabled rule?" : "Save rule changes?", isPresented: $confirmation) {
            Button("Cancel", role: .cancel) {}
            Button(original == nil ? "Save disabled rule" : "Save changes", action: submit)
        } message: {
            if original == nil {
                Text("This saves the filters for \(account.title) without enabling the rule.")
            } else if enabled {
                Text("This enabled rule can process matching mail and trigger any linked webhooks.")
            } else {
                Text("The rule won’t process mail after saving. Linked webhooks are not changed.")
            }
        }
    }

    private func submit() {
        guard !saving, !conflict, !needsVerification, canSave else { return }
        let submission = draft
        let patch = change
        saving = true
        Task {
            defer { saving = false }
            do {
                if let original, let patch {
                    onSave(try await api.updateMailRule(original, patch: patch))
                } else {
                    onSave(try await api.createDisabledMailRule(account: account, draft: submission))
                }
                dismiss()
            } catch let change as MailRuleEditConflict {
                onSave(change.rules)
                conflict = true
            } catch {
                if let refreshed = try? await api.mailRules() { onSave(refreshed) }
                needsVerification = true
            }
        }
    }
}

private enum MailPhase { case loading, loaded, failed }

private struct MailGlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.glassEffect(.regular.interactive(), in: Capsule()) }
        else { content.background(.regularMaterial, in: Capsule()) }
    }
}

private struct MailAvatar: View {
    let author: String
    let size: CGFloat

    private var stamp: String {
        let words = author.split(whereSeparator: \.isWhitespace)
        if words.count >= 2 { return String(words.prefix(2).compactMap(\.first)).uppercased() }
        return String(author.prefix(2)).uppercased()
    }

    private var color: Color {
        let colors: [Color] = [.indigo, .blue, .teal, .purple, .brown]
        let index = author.unicodeScalars.reduce(0) { ($0 + Int($1.value) % colors.count) % colors.count }
        return colors[index]
    }

    var body: some View {
        Text(stamp)
            .font(.system(size: size * 0.34, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: Circle())
            .accessibilityHidden(true)
    }
}

private struct MailMessageList: View {
    let api: TaskManagerAPI
    let mailbox: MailMailbox
    var selectedID: MailMessageReference.ID? = nil
    var onSelect: ((MailMessageReference) -> Void)? = nil
    @State private var items: [MailMessageReference] = []
    @State private var phase = MailPhase.loading
    @State private var unloadedAccounts = 0
    @State private var unreadOnly = false
    @State private var search = ""
    @State private var searchField = MailSearchField.subject
    @State private var submitted = ""
    @State private var submittedField = MailSearchField.subject
    @State private var revision = 0
    @State private var requestID = UUID()

    private var wideRowInset: CGFloat { 12 }

    private var visible: [MailMessageReference] {
        unreadOnly ? items.filter { $0.item.read == false } : items
    }

    var body: some View {
        Group {
            if onSelect != nil {
                VStack(spacing: 0) {
                    wideHeader
                    messageList
                }
            } else {
                messageList
                    .widePageRail(.directory)
                    .navigationTitle(mailbox.title)
                    .toolbar {
                        ToolbarItem(placement: .primaryAction) { filterMenu() }
                    }
            }
        }
        .task(id: revision) { await load(force: false) }
        .onChange(of: mailbox.accounts.map(\.id)) { _, _ in revision += 1 }
        .onChange(of: mailbox.rule) { previous, updated in
            guard previous?.sender != updated?.sender || previous?.subject != updated?.subject
                    || previous?.body != updated?.body || previous?.timeRange != updated?.timeRange
            else { return }
            revision += 1
        }
    }

    private var wideHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(mailbox.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if phase == .loading {
                    Text("Checking for mail…").font(.footnote).foregroundStyle(.secondary)
                } else if let context = mailbox.context {
                    Text(context).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            filterMenu(inline: true)
                .frame(width: 44, height: 44)
                .modifier(MailGlassCapsule())
        }
        .padding(.horizontal, 16)
        .padding(.top, 9)
        .padding(.bottom, 8)
        .background(Color(uiColor: .systemBackground))
    }

    private func filterMenu(inline: Bool = false) -> some View {
        Menu {
            Toggle("Unread messages only", isOn: $unreadOnly)
            Button("Check for mail", systemImage: "arrow.clockwise") { Task { await load(force: true) } }
        } label: {
            Image(systemName: unreadOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                .font(.body.weight(.medium))
                .foregroundStyle(unreadOnly ? Color.accentColor : Color.primary)
                .accessibilityLabel("Filter messages")
        }
        .workspaceInlineMenuChrome(inline)
        .accessibilityIdentifier("mail-filter-menu")
    }

    private var fieldPicker: some View {
        Picker("Search in", selection: $searchField) {
            ForEach(MailSearchField.allCases, id: \.self) { field in Text(field.title).tag(field) }
        }
    }

    private var bottomSearch: some View {
        HStack(spacing: 4) {
            WorkspaceDockableSearch(text: $search, prompt: "Search mail", identifier: "mail-bottom-search",
                                    onSubmit: submitSearch, dockEnabled: onSelect != nil)
                .frame(height: 46)
                .onChange(of: search) { _, new in
                    if new.isEmpty, !submitted.isEmpty { submitSearch() }
                }
            Menu { fieldPicker } label: {
                Label("Search field", systemImage: "line.3.horizontal.decrease.circle")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
            }
            .workspaceInlineMenuChrome(size: 44)
            .modifier(MailGlassCapsule())
            .accessibilityIdentifier("mail-search-field-menu")
        }
        .padding(.horizontal, onSelect == nil ? 10 : wideRowInset)
        .padding(.vertical, 6)
    }

    private var messageList: some View {
        List {
            if phase == .failed {
                MailLoadFailure(message: "Couldn’t load messages.") { await load(force: true) }
            } else if phase != .loading {
                if unloadedAccounts > 0 {
                    Label("Some inboxes couldn’t be loaded.", systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if visible.isEmpty {
                    ContentUnavailableView(unreadOnly ? "No unread mail" : submitted.isEmpty ? "No messages" : "No matching messages",
                                           systemImage: unreadOnly ? "envelope.open" : submitted.isEmpty ? "tray" : "magnifyingglass")
                }
                ForEach(visible) { reference in
                    let item = reference.item
                    if let onSelect {
                        Button {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                            onSelect(reference)
                        } label: { row(reference, selected: selectedID == reference.id) }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selectedID == reference.id ? .isSelected : [])
                            .accessibilityIdentifier("mail-message-" + (mailbox.allInboxes ? reference.account.id + ":" : "") + item.id)
                            .listRowInsets(EdgeInsets(top: 2, leading: wideRowInset, bottom: 2, trailing: wideRowInset))
                            .listRowBackground(Color.clear)
                            .alignmentGuide(.listRowSeparatorLeading) { _ in
                                // Follow the first line of message text, not the unread dot.
                                68
                            }
                    } else {
                        NavigationLink {
                            MailMessageDetail(api: api, account: reference.account, item: item)
                        } label: { row(reference, selected: false) }
                        .accessibilityIdentifier("mail-message-" + (mailbox.allInboxes ? reference.account.id + ":" : "") + item.id)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("mail-message-list")
        .workspacePaneLoading(phase == .loading, "Loading messages…", id: "mail-messages-initial-loading")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if mailbox.rule == nil { bottomSearch }
        }
        .refreshable { await load(force: true) }
    }

    private func row(_ reference: MailMessageReference, selected: Bool) -> some View {
        let item = reference.item
        return HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(item.read == false ? Color.accentColor : .clear)
                .frame(width: 6, height: 6)
                .padding(.top, onSelect == nil ? 13 : 15)
                .accessibilityHidden(true)
            MailAvatar(author: item.author, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(item.author).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if let date = item.date {
                        Text(date, format: Calendar.current.isDateInToday(date) ? .dateTime.hour().minute() : .dateTime.month().day())
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            .fixedSize(horizontal: onSelect != nil, vertical: false)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.title).font(.subheadline).lineLimit(1)
                    Spacer(minLength: 0)
                    if item.hasAttachments == true {
                        Image(systemName: "paperclip").font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel("Has attachments")
                    }
                }
                if let preview = item.preview {
                    Text(preview).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                if mailbox.allInboxes {
                    Text(reference.account.title).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, onSelect == nil ? 8 : 9)
        .padding(.horizontal, onSelect == nil ? 3 : 10)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
            }
        }
        .contentShape(Rectangle())
        .accessibilityHint(item.read == false ? "Unread message" : "")
    }

    private func submitSearch() {
        submitted = search.trimmingCharacters(in: .whitespacesAndNewlines)
        submittedField = searchField
        phase = .loading
        revision += 1
    }

    private func load(force: Bool) async {
        let id = UUID()
        requestID = id
        let inputs = mailbox.accounts
        let field = submittedField
        let term = submitted
        let ruleID = mailbox.rule?.id
        let api = api
        // Bound parallel inbox reads and keep successful accounts visible if a
        // second account is temporarily unavailable.
        var next: [MailMessageReference] = []
        var failed = 0
        for start in stride(from: 0, to: inputs.count, by: 4) {
            guard !Task.isCancelled, id == requestID else { return }
            let batch = inputs[start..<min(inputs.count, start + 4)]
            let answers = await withTaskGroup(of: [MailMessageReference]?.self) { group in
                for account in batch {
                    group.addTask {
                        guard let messages = try? await api.mailMessages(account: account.id, rule: ruleID, field: field, text: term, force: force) else {
                            return nil
                        }
                        return messages.filter { !$0.id.isEmpty }.map { MailMessageReference(account: account, item: $0) }
                    }
                }
                var results: [[MailMessageReference]?] = []
                for await result in group { results.append(result) }
                return results
            }
            for result in answers {
                if let result { next.append(contentsOf: result) } else { failed += 1 }
            }
        }
        guard !Task.isCancelled, id == requestID else { return }
        var seen = Set<MailMessageReference.ID>()
        items = next.filter { seen.insert($0.id).inserted }.sorted {
            let left = $0.item.date ?? .distantPast, right = $1.item.date ?? .distantPast
            if left != right { return left > right }
            if $0.account.id != $1.account.id { return $0.account.id < $1.account.id }
            return $0.item.id < $1.item.id
        }
        unloadedAccounts = failed
        phase = failed == inputs.count && failed > 0 ? .failed : .loaded
    }
}

private struct MailMessageDetail: View {
    let api: TaskManagerAPI
    let account: MailAccount
    let item: MailItem
    var embedded = false
    var showAccountContext = false
    @State private var detail: MailItem?
    @State private var bodyBlocks: [MailBodyDocument.Block] = []
    @State private var isDownloading = false
    @State private var downloadTask: Task<Void, Never>?
    @State private var export: MailExport?
    @State private var exportFolder: URL?
    @State private var showExportError = false
    @State private var phase = MailPhase.loading
    @State private var aiTools: [MailAITool] = []
    @State private var aiInput: MailAIInput?
    @State private var selectedAITool: MailAITool?
    @State private var aiConfirming = false
    @State private var aiRunning = false
    @State private var aiResult: MailAIResult?
    @State private var aiIssue: MailAIRunIssue?
    @State private var aiRunTask: Task<Void, Never>?

    var body: some View {
        Group {
            if let detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        messageHeader(detail)
                        aiToolSection
                        if bodyBlocks.isEmpty {
                            Text("No readable text in this message.").foregroundStyle(.secondary)
                        } else {
                            ForEach(bodyBlocks.indices, id: \.self) { index in
                                switch bodyBlocks[index] {
                                case .text(let text):
                                    Text(verbatim: text).font(.body).lineSpacing(4).textSelection(.enabled)
                                        .accessibilityIdentifier("mail-message-body")
                                case .table(let table):
                                    MailBodyTable(table: table)
                                    if table.limited {
                                        Text("This table is too large to show in full.")
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        if let attachments = detail.attachments?.filter({ $0.inline != true }), !attachments.isEmpty {
                            Divider()
                            Text("Attachments").font(.headline)
                            ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
                                if let id = attachment.id, !id.isEmpty {
                                    Button {
                                        guard !isDownloading else { return }
                                        isDownloading = true
                                        downloadTask = Task { await download(detail, attachment: attachment, id: id) }
                                    } label: {
                                        HStack {
                                            attachmentLabel(attachment)
                                            Spacer()
                                            Image(systemName: "arrow.down.circle")
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .disabled(isDownloading)
                                    .accessibilityHint("Download a copy")
                                } else {
                                    attachmentLabel(attachment)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, embedded ? 26 : 18)
                    .padding(.vertical, embedded ? 26 : 18)
                    .frame(maxWidth: 750, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            } else if phase == .failed {
                MailLoadFailure(message: "Couldn’t open this message.", retry: load)
            } else {
                ProgressView("Loading message")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .modifier(MailDetailNavigation(embedded: embedded))
        .task { await load() }
        .sheet(item: $export, onDismiss: clearExport) { file in
            MailExportPicker(url: file.url) { export = nil }
        }
        .onDisappear {
            downloadTask?.cancel()
            aiRunTask?.cancel()
        }
        .alert("Run AI tool?", isPresented: $aiConfirming, presenting: selectedAITool) { tool in
            Button("Cancel", role: .cancel) {}
            Button("Run AI tool") { startAITool(tool) }
        } message: { tool in
            Text("Use \(tool.name) on “\(detail?.title ?? item.title)” in \(account.email)? The configured server AI provider receives the message text, sender, recipients and attachment names (not attachment files). Model: \(tool.modelLabel). Budget: USD \(tool.budgetUsd). Leaving this page may not cancel the server run.")
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isDownloading {
                ProgressView("Downloading attachment")
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                    .padding()
            }
        }
        .alert("Couldn’t download attachment", isPresented: $showExportError) {
            Button("OK", role: .cancel) {}
        }
    }

    @ViewBuilder private var aiToolSection: some View {
        if !aiTools.isEmpty, aiInput != nil {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("AI Tools", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Menu {
                        ForEach(aiTools) { tool in
                            Button {
                                selectedAITool = tool
                                aiConfirming = true
                            } label: {
                                Label(tool.name, systemImage: "sparkles")
                            }
                            .accessibilityIdentifier("mail-ai-tool-" + tool.id)
                        }
                    } label: {
                        Label("Choose tool", systemImage: "chevron.up.chevron.down")
                            .font(.subheadline.weight(.medium))
                    }
                    .workspaceInlineMenuChrome()
                    .disabled(aiRunning || aiConfirming || aiIssue != nil)
                    .accessibilityIdentifier("mail-ai-tools-menu")
                }
                if aiRunning {
                    ProgressView("Running AI tool…")
                        .accessibilityIdentifier("mail-ai-running")
                        .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
                }
                if let aiIssue {
                    Label(aiIssue.localizedDescription, systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("mail-ai-issue")
                }
                if let result = aiResult {
                    Divider()
                    Text(result.tool.name).font(.headline)
                    HStack(spacing: 6) {
                        Text(verbatim: result.model)
                        Text("·")
                        Text((result.elapsedMs / 1000).formatted(.number.precision(.fractionLength(1))) + "s")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if result.truncated {
                        Label("The server truncated the input body.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    // The same native Markdown layout as chat, but Mail model
                    // output is untrusted: no remote assets, HTML or tappable URLs.
                    ChatMarkdown(source: result.result, allowsLinks: false)
                        .equatable()
                        .environment(\.openURL, OpenURLAction { _ in .discarded })
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("mail-ai-result")
                }
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 12))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("mail-ai-card")
        }
    }

    private func startAITool(_ tool: MailAITool) {
        guard !aiRunning, aiIssue == nil, let detail, let input = aiInput,
              aiTools.contains(tool), tool.isRunnable else { return }
        aiRunning = true
        aiResult = nil
        aiRunTask = Task {
            defer { aiRunning = false }
            do {
                let result = try await api.runMailAITool(tool, account: account, message: detail, expectedInput: input)
                guard !Task.isCancelled else { return }
                aiResult = result
            } catch let issue as MailAIRunIssue {
                guard !Task.isCancelled else { return }
                aiIssue = issue
            } catch {
                guard !Task.isCancelled else { return }
                aiIssue = .unavailable
            }
        }
    }

    private func messageHeader(_ message: MailItem) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            if showAccountContext {
                Label(account.title + " · Inbox", systemImage: "tray")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("mail-home-account-context")
            }
            HStack(alignment: .top, spacing: 11) {
                MailAvatar(author: message.author, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(message.author).font(.headline)
                        .accessibilityIdentifier("mail-reader-sender")
                    if let sender = message.sender, !sender.isEmpty, sender != message.author {
                        Text(verbatim: sender).font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    if let recipients = message.to, !recipients.isEmpty { recipientLine("To", recipients) }
                    if let recipients = message.cc, !recipients.isEmpty { recipientLine("Cc", recipients) }
                }
                Spacer(minLength: 4)
                if let date = message.date {
                    Text(date, format: .dateTime.month().day().hour().minute())
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
            }
            Divider()
            Text(message.title).font(.title2.bold()).textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("mail-message-subject")
        }
    }

    private func recipientLine(_ label: String, _ recipients: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).fontWeight(.semibold)
            Text(verbatim: recipients.joined(separator: ", ")).textSelection(.enabled)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func attachmentLabel(_ attachment: MailAttachment) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: attachment.name ?? "Unnamed attachment")
                if let size = attachment.size {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } icon: { Image(systemName: "paperclip") }
    }

    private func clearExport() {
        if let exportFolder { try? FileManager.default.removeItem(at: exportFolder) }
        exportFolder = nil
    }

    private func download(_ message: MailItem, attachment: MailAttachment, id: String) async {
        defer { isDownloading = false }
        clearExport()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let name = MailBodyText.fileName(attachment.name)
        let target = folder.appendingPathComponent(name, isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            exportFolder = folder
            try await api.mailDownload(account: account.id, item: message, attachmentID: id, to: target)
            try Task.checkCancellation()
            export = MailExport(url: target)
        } catch {
            clearExport()
            if !Task.isCancelled { showExportError = true }
        }
    }

    private func load() async {
        phase = .loading
        do {
            let next = try await api.mailMessage(account: account.id, item: item)
            let (blocks, input) = await Task.detached(priority: .userInitiated) {
                (MailBodyDocument.render(text: next.bodyText, html: next.bodyHTML), MailAIInput(next))
            }.value
            guard !Task.isCancelled else { return }
            bodyBlocks = blocks
            aiInput = input
            detail = next
            phase = .loaded
            // Old servers and Bridge-only access keep the reader available.
            // The AI catalog is supplemental and cannot delay the message.
            if let catalog = try? await api.mailAIToolCatalog(), !Task.isCancelled {
                aiTools = catalog
            }
        } catch {
            if !Task.isCancelled { phase = .failed }
        }
    }
}

private struct MailDetailNavigation: ViewModifier {
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content.widePageRail(.reading).navigationTitle("Message").navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct MailExport: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct MailExportPicker: UIViewControllerRepresentable {
    let url: URL
    let onFinish: () -> Void
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onFinish) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onFinish: () -> Void
        init(_ onFinish: @escaping () -> Void) { self.onFinish = onFinish }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onFinish() }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onFinish() }
    }
}

private struct MailLoadFailure: View {
    let message: String
    let retry: @MainActor () async -> Void
    var body: some View {
        ContentUnavailableView {
            Label(message, systemImage: "exclamationmark.triangle")
        } actions: {
            Button("Try Again") { Task { await retry() } }
                .buttonStyle(.bordered)
        }
    }
}

enum MailBodyText {
    nonisolated static func fileName(_ proposed: String?) -> String {
        let normalized = (proposed ?? "").replacingOccurrences(of: "\\", with: "/")
        let last = normalized.split(separator: "/").last.map(String.init) ?? ""
        let safe = last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let file = String(String.UnicodeScalarView(safe)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !file.isEmpty, file != ".", file != "..", file.utf8.count <= 240 else { return "attachment" }
        return file
    }

}

private struct MailBodyTable: View {
    let table: MailBodyDocument.Table
    @ScaledMetric(relativeTo: .subheadline) private var columnWidth = 136.0

    var body: some View {
        let width = columnWidth * Double(table.columnCount)
        ScrollView(.horizontal) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(table.rows.indices, id: \.self) { index in
                    let row = table.rows[index]
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(row.indices, id: \.self) { column in
                            let cell = row[column]
                            Text(verbatim: cell.text)
                                .font(.subheadline.weight(cell.heading ? .semibold : .regular))
                                .monospacedDigit()
                                .textSelection(.enabled)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 9)
                                .frame(width: columnWidth * Double(cell.columns), alignment: .leading)
                                .accessibilityAddTraits(cell.heading ? .isHeader : [])
                        }
                    }
                    .frame(minWidth: width, alignment: .leading)
                    .background(row.contains(where: { $0.heading }) ? Color(uiColor: .secondarySystemFill) : .clear)
                    if index < table.rows.count - 1 { Divider() }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator, lineWidth: 0.5))
        }
        .accessibilityIdentifier("mail-html-table")
    }
}
