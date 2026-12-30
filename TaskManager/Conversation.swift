import Foundation

struct Conversation: Decodable, Identifiable, Equatable {
    let id: String
    let title: String
    let runner: String?
    var model: String? = nil
    let locked: Bool?
    let running: Bool?
    var replying: Bool?
    var starred: Bool?
    var groupId: String? = nil
    var createdAt: Double? = nil
    var updatedAt: Double? = nil
    var scheduleArmed: Bool? = nil
    var replyingPhase: String? = nil
    var awaitingUserQuestion: Bool? = nil
    var runningSubagents: Int? = nil
    var runningTasks: Int? = nil
    var runningBgTasks: Int? = nil
    var scheduleWakeAt: Double? = nil
    var bgWatchTasks: [ComposerWatchers.Background]? = nil
    var scheduleWakeTitle: String? = nil
    var scheduleWakeReason: String? = nil
    var notes: String? = nil
    var claudeSessionId: String? = nil
    var forkedFromSid: String? = nil
    var builtin: Bool? = nil
    var subagentExecutorPref: String? = nil
    var isExternalWs: Bool? = nil
    var isTmForkSubdir: Bool? = nil
    // Missing on legacy servers: unknown, not an unlocked title.
    var titleLocked: Bool? = nil
    var keepRunning: Bool? = nil
    var freqEnabled: Bool? = nil

    var hasBackgroundWork: Bool {
        [runningSubagents, runningTasks, runningBgTasks].contains { ($0 ?? 0) > 0 }
    }

    var hasWatchers: Bool {
        (scheduleArmed == true && (scheduleWakeAt ?? 0) > 0) || (bgWatchTasks ?? []).contains(where: \.isLiveWatcher)
    }

    var rosterWatchers: ComposerWatchers? {
        // Older servers may only populate the complete snapshot on session detail.
        guard bgWatchTasks != nil else { return nil }
        return ComposerWatchers(scheduleArmed: scheduleArmed, scheduleWakeAt: scheduleWakeAt,
                                scheduleWakeTitle: scheduleWakeTitle, scheduleWakeReason: scheduleWakeReason,
                                bgWatchTasks: bgWatchTasks)
    }

    func listStatus(unreadCompletion: Bool, confirmedAwaiting: Bool = false) -> ConversationListStatus {
        if locked != true, running != false, confirmedAwaiting || awaitingUserQuestion == true { return .awaiting }
        if replying == true { return .attending }
        if hasBackgroundWork { return .working }
        if hasWatchers { return .watching }
        if running == true { return unreadCompletion ? .finished : .idle }
        return .ended
    }
    var displayTitle: String { title.isEmpty ? id : title }
}

enum ConversationListStatus: String, CaseIterable, Identifiable {
    case awaiting, attending, working, watching, finished, idle, ended
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct ConversationGroup: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let sortOrder: Int?
    let createdAt: Double?
    let updatedAt: Double?

    // Old servers/cached indexes may not carry a revision. They remain
    // readable but cannot establish a safe group-management precondition.
    var hasManagementIdentity: Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        } && sortOrder != nil && createdAt?.isFinite == true && updatedAt?.isFinite == true
    }
}

struct NewConversationOptions: Encodable {
    let runner: String
    let title: String?
    let titleLocked: Bool
    let model: String?
    let envProfile: String?
    let groupId: String?
    let workspaceDir: String?

    enum CodingKeys: String, CodingKey {
        case runner, title, model
        case titleLocked = "title_locked", envProfile = "env_profile", groupId = "group_id", workspaceDir = "workspace_dir"
    }
}

/// Only explicitly changed title metadata is sent. Clearing the Rename
/// field preserves the server title, just like the Web session settings.
struct ConversationTitlePatch: Encodable, Equatable {
    let title: String?
    let titleLocked: Bool?

    enum CodingKeys: String, CodingKey {
        case title
        case titleLocked = "title_locked"
    }

    var hasChanges: Bool { title != nil || titleLocked != nil }
}

/// Title editing is shared across native platforms and mirrors Web's
/// content-driven default while preserving an explicit subsequent toggle.
struct ConversationTitleDraft: Equatable {
    let initialTitle: String
    let initialLocked: Bool?
    let creating: Bool
    private(set) var title: String
    var keep: Bool?

    init() {
        initialTitle = ""
        initialLocked = false
        creating = true
        title = ""
        keep = false
    }

    init(conversation: Conversation) {
        initialTitle = conversation.title
        initialLocked = conversation.titleLocked
        creating = false
        title = conversation.title
        keep = conversation.titleLocked
    }

    var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    mutating func editTitle(_ value: String) {
        guard value != title else { return }
        let previousClean = cleanTitle
        title = value
        if creating {
            // Web re-syncs on every input event, including after a manual
            // toggle. Clearing the title releases the default pin.
            keep = !cleanTitle.isEmpty
        } else if keep != nil, cleanTitle != previousClean {
            // A genuinely changed manual title is kept by default. Reverting
            // or clearing it must not accidentally pin the unchanged title.
            keep = !cleanTitle.isEmpty && cleanTitle != initialTitle ? true : initialLocked
        }
    }

    var renamePatch: ConversationTitlePatch {
        let changedTitle = !cleanTitle.isEmpty && cleanTitle != initialTitle ? cleanTitle : nil
        // Send only changed fields, preserving older Bridge title-only support.
        // The backend treats even a redundant title PATCH as ai_titled=1;
        // a changed title and changed pin are still one atomic PATCH.
        let changedLock = keep != initialLocked ? keep : nil
        return .init(title: changedTitle, titleLocked: changedLock)
    }
}

enum ConversationTitleIssue: LocalizedError {
    case keepNotConfirmed

    var errorDescription: String? {
        "The server did not confirm the title keep setting. Close and reopen Rename chat to check the current title and setting before trying again."
    }
}

struct WorkspaceDirectory: Decodable {
    struct Entry: Decodable, Identifiable {
        let name: String
        let path: String
        var id: String { path }
    }
    let path: String
    let parent: String?
    let entries: [Entry]
}

/// The desktop runner's composer-mode protocol; keep raw text for reconciliation.
enum ComposerMode: String, CaseIterable, Identifiable {
    case agent, plan, ask, debug, multitask

    var id: String { rawValue }
    var title: String { self == .multitask ? "Multitask" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .agent: "sparkle"
        case .plan: "list.bullet.clipboard"
        case .ask: "questionmark.bubble"
        case .debug: "ladybug"
        case .multitask: "square.stack.3d.up"
        }
    }

    func encode(_ draft: String) -> String {
        guard self != .agent, Self.decode(draft).mode == .agent else { return draft }
        return "[mode:\(rawValue)] " + draft
    }

    static func decode(_ text: String) -> (mode: Self, text: String) {
        guard let closing = text.firstIndex(of: "]"), text.hasPrefix("["),
              text[..<closing].lowercased().hasPrefix("[mode:"),
              let mode = Self(rawValue: text[text.index(text.startIndex, offsetBy: 6)..<closing].lowercased()),
              mode != .agent else { return (.agent, text) }
        let separator = text.index(after: closing)
        guard separator < text.endIndex, text[separator].isWhitespace else { return (.agent, text) }
        return (mode, String(text[separator...].drop(while: { $0.isWhitespace })))
    }
}

struct ComposerWatchers: Decodable {
    struct Background: Decodable, Identifiable, Equatable {
        let id: String
        let name: String?
        let status: String?
        var stale: Bool? = nil
        var isLiveWatcher: Bool {
            let live: Set<String> = ["running", "queued", "pending", "paused", "waiting_user", "enqueued",
                                     "deploying", "active", "remote_queued", "success", "failed", "cancelled"]
            return stale != true && live.contains(status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "")
        }
    }
    let scheduleArmed: Bool?
    let scheduleWakeAt: Double?
    let scheduleWakeTitle: String?
    let scheduleWakeReason: String?
    let bgWatchTasks: [Background]?

    var wake: Date? {
        guard scheduleArmed == true, let scheduleWakeAt, scheduleWakeAt > 0 else { return nil }
        return Date(timeIntervalSince1970: scheduleWakeAt)
    }

    var tracked: [Background] {
        (bgWatchTasks ?? []).filter(\.isLiveWatcher)
    }

    var count: Int { tracked.count + (wake == nil ? 0 : 1) }
}

struct ComposerArtifact: Decodable, Identifiable {
    let id: String
    let title: String?
    let kind: String?
    var type: String? = nil
    var path: String? = nil
    var revision: String? = nil

    var mentionMetadataValid: Bool {
        guard !id.isEmpty, id != ".", id != "..", id.utf8.count <= 255,
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || [46, 95, 45].contains($0) }),
              let path, path.hasPrefix("tm_data/artifacts/"),
              path.utf8.count <= 2048, !path.contains("\\"),
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              let type, ["markdown", "html", "text", "image"].contains(type),
              let revision, !revision.isEmpty, revision.utf8.count <= 256,
              (title ?? "").utf8.count <= 1024
        else { return false }
        return true
    }
}

struct ComposerQueue: Decodable, Equatable {
    let count: Int
    let queue: [String]
}

struct QueueMutation: Decodable {
    let count: Int
    let message: String?
}

enum ChatFailure: LocalizedError {
    case resume
    var errorDescription: String? { "The agent did not accept the message. Resume the session and try again." }
}

struct ChatPage: Decodable {
    let messages: [ChatEvent]
    let hasMore: Bool
    let oldestTs: String?

    /// The server paginates raw events. Keep results for pairing, but don't
    /// stop the first load or a pull on a page with no new transcript rows.
    func throughVisibleRow(before requested: String? = nil, excluding ids: Set<String> = [],
                           pageLimit: Int = 24, budget: Duration = .seconds(4),
                           fetch: (String) async throws -> ChatPage) async throws -> ChatPage {
        let deadline = ContinuousClock.now.advanced(by: budget)
        var page = self
        var visited = Set([requested].compactMap { $0 })
        var resultPages: [[ChatEvent]] = []
        var fetched = 0
        while page.hasMore && !page.messages.contains(where: { $0.visible && !ids.contains($0.id) }) {
            // A long run of hidden events must not hold the chat behind the
            // initial spinner. Return the last page and its resumable cursor.
            guard fetched < pageLimit, ContinuousClock.now < deadline else { break }
            guard let cursor = page.oldestTs, !cursor.isEmpty, visited.insert(cursor).inserted else {
                throw TaskManagerAPI.Failure.invalidResponse
            }
            try Task.checkCancellation()
            let results = page.messages.filter { !$0.toolResults.isEmpty }
            if !results.isEmpty { resultPages.append(results) }
            page = try await fetch(cursor)
            fetched += 1
        }
        try Task.checkCancellation()
        guard !resultPages.isEmpty else { return page }
        return ChatPage(messages: page.messages + resultPages.reversed().joined(), hasMore: page.hasMore, oldestTs: page.oldestTs)
    }
}

struct ChatFrame: Decodable {
    let type: String
    let events: [ChatEvent]?
    let busy: Bool?
    let text: String?
    let phase: String?
    let retry: RunnerRetryStatus?
    let model: String?
}

/// Metadata sent by the Task Manager runner. This is presentation state,
/// never an instruction for the client to POST another copy of a message.
struct RunnerRetryStatus: Decodable, Equatable {
    let active: Bool?
    let source: String?
    let state: String?
    let httpStatus: Int?
    let attempt: Int?
    let maxAttempts: Int?
    let retryInMs: Int?

    enum CodingKeys: String, CodingKey {
        case active, source, state, attempt
        case httpStatus = "http_status", maxAttempts = "max_attempts", retryInMs = "retry_in_ms"
    }

    var isActive: Bool { active == true }
    var shortTitle: String {
        if state == "auth_recovery" { return "Recovering authentication" }
        if let httpStatus { return "Retrying (\(httpStatus))" }
        return "Retrying"
    }
    var title: String {
        guard state != "auth_recovery", let attempt, attempt > 0 else { return shortTitle }
        if let maxAttempts, maxAttempts > 0 { return "\(shortTitle) · \(attempt)/\(maxAttempts)" }
        return "\(shortTitle) · attempt \(attempt)"
    }

    static func gateway(in line: Data) -> RunnerRetryStatus? {
        struct Envelope: Decodable {
            struct Event: Decodable {
                struct APIError: Decodable { let status: Int? }
                let type: String?
                let subtype: String?
                let status: Int?
                let retryAttempt: Int?
                let maxRetries: Int?
                let retryInMs: Int?
                let error: APIError?

                enum CodingKeys: String, CodingKey { case type, subtype, status, retryAttempt, maxRetries, retryInMs, error }
                init(from decoder: Decoder) throws {
                    let box = try decoder.container(keyedBy: CodingKeys.self)
                    type = try? box.decode(String.self, forKey: .type)
                    subtype = try? box.decode(String.self, forKey: .subtype)
                    status = try? box.decode(Int.self, forKey: .status)
                    retryAttempt = try? box.decode(Int.self, forKey: .retryAttempt)
                    maxRetries = try? box.decode(Int.self, forKey: .maxRetries)
                    retryInMs = try? box.decode(Int.self, forKey: .retryInMs)
                    error = try? box.decode(APIError.self, forKey: .error)
                }
            }
            let events: [Event]
        }
        guard let event = try? JSONDecoder().decode(Envelope.self, from: line).events.last(where: {
            $0.type == "system" && $0.subtype == "api_error" && ($0.error?.status ?? $0.status) != nil
        }) else { return nil }
        return .init(active: true, source: "gateway", state: "retrying",
                     httpStatus: event.error?.status ?? event.status, attempt: event.retryAttempt,
                     maxAttempts: event.maxRetries ?? 10, retryInMs: event.retryInMs)
    }
}

struct ChatRetryPresentation: Equatable {
    let status: RunnerRetryStatus
    let deadline: Date?

    init(_ status: RunnerRetryStatus, now: Date = .now) {
        self.status = status
        let wait = max(0, status.retryInMs ?? 0)
        deadline = wait > 0 ? now.addingTimeInterval(Double(wait) / 1000) : nil
    }

    func title(at date: Date) -> String {
        guard let deadline else { return status.title }
        let remaining = Int(ceil(deadline.timeIntervalSince(date)))
        return remaining > 0 ? "\(status.title) · next in \(remaining)s" : status.title
    }
}

/// Delivery state of a transcript row. Server-decoded events are `.canonical`.
/// Local echo rows are `.sending` until the matching canonical user event
/// replaces them, or `.failed` when the POST did not go through.
enum DeliveryState: Equatable {
    case canonical
    case sending
    // The server acknowledged POST; canonical history may still lag. Never retry.
    case accepted
    case failed(String?)
}

struct ChatEvent: Decodable, Identifiable, Equatable {
    let id: String
    let uuid: String?
    let timestamp: String
    let role: String
    let text: String
    let model: String?
    let messageDate: Date?
    let assistantParts: [ChatAssistantPart]
    let toolResults: [ChatToolResult]
    let photos: [ChatPhoto]
    var delivery: DeliveryState
    var clientID: String?

    private enum Keys: String, CodingKey { case uuid, timestamp, type, message, model }
    private enum MessageKeys: String, CodingKey { case content, model }
    private struct Block: Decodable {
        let type: String?
        let text: String?
        let thinking: String?
        let id: String?
        let name: String?
        let input: ChatToolValue?
        let content: ChatToolValue?
        let toolUseId: String?
        let isError: Bool?
        let photo: ChatPhoto?

        // History converts snake_case automatically; SSE and fixture decoders
        // also accept the original names without global key conversion.
        private enum Keys: String, CodingKey {
            case type, text, thinking, id, name, input, content, toolUseId, isError, source
            case wireID = "tool_use_id", wireError = "is_error"
        }

        init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: Keys.self)
            type = try? c?.decode(String.self, forKey: .type)
            text = try? c?.decode(String.self, forKey: .text)
            photo = type == "image" ? (try? c?.decode(ChatPhoto.Source.self, forKey: .source))?.photo : nil
            // Desktop shows only the explicit text of public thinking blocks.
            // Never decode signatures, encrypted data or redacted content.
            thinking = type == "thinking" ? try? c?.decode(String.self, forKey: .thinking) : nil
            id = try? c?.decode(String.self, forKey: .id)
            name = try? c?.decode(String.self, forKey: .name)
            input = try? c?.decode(ChatToolValue.self, forKey: .input)
            content = try? c?.decode(ChatToolValue.self, forKey: .content)
            toolUseId = (try? c?.decode(String.self, forKey: .toolUseId)) ?? (try? c?.decode(String.self, forKey: .wireID))
            isError = (try? c?.decode(Bool.self, forKey: .isError)) ?? (try? c?.decode(Bool.self, forKey: .wireError))
        }
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        let wireRole = (try? fields.decode(String.self, forKey: .type)) ?? ""
        role = wireRole == "human" ? "user" : wireRole
        let message = try? fields.nestedContainer(keyedBy: MessageKeys.self, forKey: .message)
        let nestedModel = try? message?.decode(String.self, forKey: .model)
        let eventModel = try? fields.decode(String.self, forKey: .model)
        model = role == "assistant" ? Self.displayModelName(nestedModel) ?? Self.displayModelName(eventModel) : nil
        var parts: [ChatAssistantPart] = []
        var results: [ChatToolResult] = []
        var decodedPhotos: [ChatPhoto] = []
        if let value = try? message?.decode(String.self, forKey: .content) {
            text = value
        } else {
            let blocks = (try? message?.decode([Block?].self, forKey: .content))?.compactMap { $0 } ?? []
            text = blocks.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
            if role == "assistant" || role == "user" {
                decodedPhotos = Array(blocks.lazy.compactMap(\.photo).prefix(8))
            }
            if role == "assistant" {
                for block in blocks {
                    if block.type == "text", let value = block.text, !value.isEmpty {
                        if case .text(let previous)? = parts.last { parts[parts.count - 1] = .text(previous + "\n" + value) }
                        else { parts.append(.text(value)) }
                    } else if let thinking = block.thinking?.trimmingCharacters(in: .whitespacesAndNewlines), !thinking.isEmpty {
                        parts.append(.thinking(thinking))
                    } else if block.type == "tool_use", let id = block.id, !id.isEmpty {
                        parts.append(.tool(ChatToolCall(id: id, name: block.name ?? "Tool", input: block.input)))
                    }
                }
            } else if role == "user" || role == "tool" {
                for block in blocks where block.type == "tool_result" {
                    if let id = block.toolUseId, !id.isEmpty {
                        results.append(ChatToolResult(callID: id, text: block.content?.resultText ?? "", failed: block.isError ?? false))
                    }
                }
            }
        }
        assistantParts = parts
        toolResults = results
        photos = decodedPhotos
        timestamp = (try? fields.decode(String.self, forKey: .timestamp))
            ?? (try? fields.decode(Double.self, forKey: .timestamp)).map { String($0) } ?? ""
        messageDate = Self.date(for: timestamp)
        uuid = try? fields.decode(String.self, forKey: .uuid)
        let identifiers = parts.compactMap { part -> String? in
            if case .tool(let call) = part { return call.id }
            return nil
        }
        let thought = parts.compactMap { if case .thinking(let summary) = $0 { return summary }; return nil }
        let photoKeys = decodedPhotos.map { photo -> String in
            switch photo {
            case .workspace(let path): path
            case .external(let url): url.absoluteString
            case .inline(let payload): String(payload.suffix(28)) + ":" + String(payload.utf8.count)
            }
        }
        id = uuid ?? ([timestamp, wireRole, text] + identifiers + thought + photoKeys).joined(separator: "|")
        delivery = .canonical
        clientID = nil
    }

    init(id: String, uuid: String?, timestamp: String, role: String, text: String,
         model: String? = nil, delivery: DeliveryState = .canonical, clientID: String? = nil, photos: [ChatPhoto] = []) {
        self.id = id
        self.uuid = uuid
        self.timestamp = timestamp
        self.role = role
        self.text = text
        self.model = role == "assistant" ? Self.displayModelName(model) : nil
        self.messageDate = Self.date(for: timestamp)
        assistantParts = []
        toolResults = []
        self.photos = photos
        self.delivery = delivery
        self.clientID = clientID
    }

    var displayModel: String? { model }

    static func displayModelName(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !value.hasPrefix("<"), value.lowercased() != "default" else { return nil }
        let slug = value.split(separator: "/").last.map(String.init) ?? value
        return slug.replacingOccurrences(of: "-[0-9]{8}$", with: "", options: .regularExpression)
    }

    private static func date(for value: String) -> Date? {
        guard !value.isEmpty else { return nil }
        if let epoch = Double(value), epoch.isFinite, epoch > 0, epoch < 100_000_000_000_000 {
            return Date(timeIntervalSince1970: epoch >= 100_000_000_000 ? epoch / 1_000 : epoch)
        }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
            ?? SessionTimelineAnchor().date(value)
    }

    /// Optimistic user bubble shown before the server echoes the turn back.
    static func pendingEcho(_ text: String, clientID: String) -> ChatEvent {
        ChatEvent(id: "local-" + clientID, uuid: nil, timestamp: Date().ISO8601Format(), role: "user",
                  text: text, delivery: .sending, clientID: clientID)
    }

    var hasText: Bool { (role == "user" || role == "assistant") && !trimmedText.isEmpty }
    var hasToolCalls: Bool { assistantParts.contains { if case .tool = $0 { return true }; return false } }
    var hasThinking: Bool { assistantParts.contains { if case .thinking = $0 { return true }; return false } }
    var visible: Bool { hasText || hasToolCalls || hasThinking || !photos.isEmpty }

    /// Web-equivalent copy: visible text only, without composer/artifact
    /// envelopes or auxiliary Thinking/tool blocks.
    var messageActionText: String {
        let body = role == "user" ? ComposerMode.decode(text).text : text
        let cleaned = role == "user" ? (ChatArtifactReference.parse(body)?.body ?? body) : body
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var messageQuote: String? {
        let text = messageActionText
        guard !text.isEmpty else { return nil }
        let lines = text.components(separatedBy: .newlines)
        let beginning = lines.prefix(2).joined(separator: "\n")
        let short = String(beginning.prefix(200))
        let suffix = lines.count > 2 || short.count < beginning.count ? "…" : ""
        return (short + suffix).components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
    }

    var isLocalEcho: Bool { delivery != .canonical }

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct TokenBreakdown: Decodable {
    let inputTokens: Int?
    let outputTokens: Int?
    let cacheReadInputTokens: Int?
    let cacheCreationInputTokens: Int?
    let costUsd: Double?
    let estimatedCostUsd: Double?

    var hasData: Bool {
        inputTokens != nil || outputTokens != nil || cacheReadInputTokens != nil ||
            cacheCreationInputTokens != nil || costUsd != nil
    }
}

struct ChatUsage: Decodable {
    let totalTokens: Int?
    let cacheHitPct: Double?
    let totals: TokenBreakdown
    let byModel: [String: TokenBreakdown]

    enum CodingKeys: String, CodingKey { case totalTokens, cacheHitPct, byModel }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        totalTokens = try fields.decodeIfPresent(Int.self, forKey: .totalTokens)
        cacheHitPct = try fields.decodeIfPresent(Double.self, forKey: .cacheHitPct)
        totals = try TokenBreakdown(from: decoder)
        byModel = try fields.decodeIfPresent([String: TokenBreakdown].self, forKey: .byModel) ?? [:]
    }

    var hasData: Bool { totalTokens != nil || cacheHitPct != nil || totals.hasData || !byModel.isEmpty }
}

struct ChatContext: Decodable {
    struct Category: Decodable {
        let name: String
        let tokens: Int
    }
    let totalTokens: Int?
    let maxTokens: Int?
    let percentage: Double?
    let contextTokens: Int?
    let contextWindow: Int?
    let contextPercent: Double?
    let categories: [Category]?
    let isAutoCompactEnabled: Bool?
    let autoCompactThreshold: Int?

    var used: Int? { totalTokens ?? contextTokens }
    var capacity: Int? { maxTokens ?? contextWindow }
    var fractionUsed: Double? {
        guard let used, used >= 0, let capacity, capacity > 0 else { return nil }
        let fraction = (percentage ?? contextPercent).map { $0 / 100 } ?? Double(used) / Double(capacity)
        return min(1, max(0, fraction))
    }
}

enum PinLocationError: LocalizedError {
    case missing
    var errorDescription: String? { "This message is no longer available in the conversation history." }
}

struct ChatPin: Decodable, Identifiable {
    let uuid: String
    let preview: String
    let text: String
    var id: String { uuid }
}

struct ChatModel: Decodable, Identifiable {
    let model: String
    let label: String
    var id: String { model }
}

enum WorkerActivityOrder {
    static func normalized(_ status: String?) -> String {
        status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    }

    static func isActiveSubagent(_ status: String) -> Bool {
        ["running", "pending", "redirecting"].contains(normalized(status))
    }

    static func isActiveBackground(_ status: String) -> Bool {
        ["running", "pending"].contains(normalized(status))
    }

    static func isRunning(_ status: String?) -> Bool { normalized(status) == "running" }

    static func runningFirst<Item>(_ items: [Item], status: (Item) -> String?) -> [Item] {
        // Stable partition: don't shuffle records within either group.
        items.filter { isRunning(status($0)) } + items.filter { !isRunning(status($0)) }
    }
}

struct WorkerQueuedMessage: Decodable, Identifiable, Hashable {
    let n: Int
    let text: String?
    var id: Int { n }
}

struct SessionWorker: Decodable, Identifiable, Hashable {
    let id: Int
    let parentSid: String
    let title: String?
    let status: String
    let runner: String?
    let promptPreview: String?
    let finalSummary: String?
    let error: String?
    var workerSid: String? = nil
    var branchedFromSid: String? = nil
    var executorId: String? = nil
    var type: String? = nil
    var model: String? = nil
    var spawnAt: Double? = nil
    var durationMs: Double? = nil
    var elapsedSecs: Double? = nil
    var costUsd: Double? = nil
    // Old servers omitted both queue fields and treated interrupt as terminal.
    // Only positive wire evidence enables the new persistent lifecycle.
    var queuedCount: Int? = nil
    var queued: [WorkerQueuedMessage]? = nil
    var supportsPersistentLifecycle: Bool { queuedCount != nil || queued != nil || ["idle", "released"].contains(status) }
    var queueItems: [WorkerQueuedMessage] {
        var seen = Set<Int>()
        return (queued ?? []).filter { $0.n >= 0 && seen.insert($0.n).inserted }
    }
    var pendingQueueCount: Int { max(0, queuedCount ?? queueItems.count, queueItems.count) }
    var queuesFollowUp: Bool { supportsPersistentLifecycle && ["running", "waiting", "redirecting"].contains(status) }
    var acceptsFollowUp: Bool {
        ["idle", "done", "completed", "success", "failed", "interrupted", "controlled"].contains(status) || queuesFollowUp
    }
    var canManageRunning: Bool { ["running", "waiting"].contains(status) }
    var canRelease: Bool { supportsPersistentLifecycle && ["idle", "running", "waiting", "controlled"].contains(status) }
    var supportsLiveIntervention: Bool { (type == nil || type == "instant") && (executorId ?? "").isEmpty }
    var displayTitle: String { title.flatMap { $0.isEmpty ? nil : $0 } ?? "Subagent #\(id)" }
}

struct AgentTask: Decodable, Identifiable {
    struct Usage: Decodable { let toolUses: Int? }
    let taskId: String
    let description: String?
    let taskType: String?
    let status: String?
    let usage: Usage?
    let outputFile: String?
    var id: String { taskId }
    var displayTitle: String { [description, taskType].compactMap { $0 }.first { !$0.isEmpty } ?? id }
    var hasOutput: Bool { outputFile?.isEmpty == false }
}

struct NativeTaskOutput: Decodable {
    let ok: Bool
    let taskId: String
    let content: String
    let truncated: Bool
}

/// Only a drag or an explicit navigation/disclosure action changes reading intent.
/// Passive keyboard resizes and incoming deltas can move the visible edge.
struct TranscriptNavigation {
    enum Target: Equatable {
        case restore(String), pin(String), search(String), timeline(Date)
    }

    private(set) var followsLatest = true
    private(set) var dragging = false
    private(set) var readingDisclosure = false
    private(set) var target: Target?
    var tracksBottom: Bool { followsLatest && !dragging && target == nil }

    mutating func locate(_ destination: Target) {
        readingDisclosure = false
        dragging = false
        target = destination
    }

    mutating func cancelLookup() { target = nil }

    mutating func readHistory() {
        readingDisclosure = false
        target = nil
        followsLatest = false
    }

    mutating func jumpToLatest() {
        readingDisclosure = false
        target = nil
        dragging = false
        followsLatest = true
    }

    // Detach from the tail before the user expands a folded block, not
    // after its new height has already pulled the reader upwards.
    @discardableResult
    mutating func beginDisclosureExpansion() -> Bool {
        guard tracksBottom else { return false }
        followsLatest = false
        readingDisclosure = true
        return true
    }

    // If the expanded block fits, or a collapse returned to the tail,
    // resume following. Ordinary historical reading remains untouched.
    @discardableResult
    mutating func settleDisclosure(nearBottom: Bool) -> Bool {
        guard readingDisclosure, nearBottom, !dragging, target == nil else { return false }
        jumpToLatest()
        return true
    }

    mutating func beginDrag() {
        readingDisclosure = false
        target = nil
        dragging = true
    }

    mutating func updateDrag(nearBottom: Bool, ended: Bool = false, settling: Bool = false) {
        guard dragging else { return }
        // Once a user reaches the rendered tail, a spring or a revised
        // lazy content estimate is not a new decision to read old messages.
        // A direct gesture still detaches immediately when it moves away.
        followsLatest = nearBottom || (settling && followsLatest)
        if ended { dragging = false }
    }
}

/// Keeps the order established by the server while local send echoes are in
/// flight. Canonical rows are integrated in server event order and deduped by
/// id first, so a replayed old turn never steals a newer local row. Local
/// pending/failed echoes stay at the end of the transcript until their own
/// canonical user event claims them (or the user abandons them).
struct ConversationHistory: Equatable {
    private(set) var turns: [ChatEvent] = []
    private var indices: [String: Int] = [:]
    private struct SendAnchor: Equatable { var previousID: String? }
    private var sendAnchors: [String: SendAnchor] = [:]
    private(set) var toolResults: [String: ChatToolResult] = [:]
    private(set) var before: String?
    private(set) var loaded = false

    @discardableResult
    mutating func append(_ events: [ChatEvent]) -> [ChatEvent] {
        var added: [ChatEvent] = []
        for result in events.flatMap(\.toolResults) { toolResults[result.callID] = result }
        for event in events where event.visible {
            guard event.delivery == .canonical else { continue }
            if let known = indices[event.id] {
                // Identity wins over text: a replayed turn updates its own row
                // and must never claim a newer local echo that shares its text.
                if turns[known] != event { turns[known] = event }
                continue
            }
            if turns.last?.isLocalEcho == true, event.role == "user", let local = firstLocal(matching: event.trimmedText) {
                let echo = turns.remove(at: local)
                if let clientID = echo.clientID { sendAnchors.removeValue(forKey: clientID) }
                for key in Array(sendAnchors.keys) where sendAnchors[key]?.previousID == echo.id {
                    sendAnchors[key]?.previousID = event.id
                }
                reindex()
            }
            let boundary = canonicalEnd
            if boundary == turns.endIndex {
                indices[event.id] = boundary
                turns.append(event)
            } else {
                turns.insert(event, at: boundary)
                reindex()
            }
            added.append(event)
        }
        // A live feed can deliver the assistant before its user event. A
        // complete history page (or batch) defines their true relative order.
        // Repair inversions, including events already known from SSE.
        var following: String?
        for event in events.reversed() where event.visible && event.delivery == .canonical {
            guard let index = indices[event.id] else { continue }
            if let following, let next = indices[following], index > next {
                let row = turns.remove(at: index)
                turns.insert(row, at: next)
                reindex()
            }
            following = event.id
        }
        return added
    }

    /// Render optimistic and acknowledged rows at their original send position,
    /// not after a reply that happened to arrive first. Failed sends stay at
    /// the end for recovery; canonical storage retains server ordering.
    var presentedTurns: [ChatEvent] {
        guard canonicalEnd < turns.count else { return turns }
        var result = Array(turns[..<canonicalEnd])
        var failures: [ChatEvent] = []
        for echo in turns[canonicalEnd...] {
            if case .failed = echo.delivery { failures.append(echo); continue }
            let anchor = echo.clientID.flatMap { sendAnchors[$0]?.previousID }
            if let anchor, let index = result.firstIndex(where: { $0.id == anchor }) {
                result.insert(echo, at: index + 1)
            } else if let sent = echo.messageDate, let index = result.lastIndex(where: {
                $0.messageDate.map { $0 <= sent } == true
            }) {
                result.insert(echo, at: index + 1)
            } else {
                result.insert(echo, at: 0)
            }
        }
        return result + failures
    }

    var hasAcceptedEcho: Bool { turns[canonicalEnd...].contains { $0.delivery == .accepted } }

    /// Optimistic echo for a send that is still in flight.
    mutating func appendPending(_ text: String, clientID: String) {
        let event = ChatEvent.pendingEcho(text, clientID: clientID)
        guard indices[event.id] == nil else { return }
        sendAnchors[clientID] = SendAnchor(previousID: presentedTurns.last(where: {
            if case .failed = $0.delivery { return false }
            return true
        })?.id)
        indices[event.id] = turns.endIndex
        turns.append(event)
    }

    /// The POST itself is a delivery acknowledgement, even if the user event
    /// was missed by SSE. Keep its row until authoritative history replaces it.
    mutating func markAccepted(_ clientID: String) {
        guard let index = turns.firstIndex(where: { $0.clientID == clientID && $0.delivery == .sending }) else { return }
        turns[index].delivery = .accepted
    }

    /// Flip a still-sending echo to a retryable failed row.
    mutating func markFailed(_ clientID: String, reason: String?) {
        guard let index = turns.firstIndex(where: { $0.clientID == clientID && $0.delivery == .sending }),
              case .sending = turns[index].delivery else { return }
        turns[index].delivery = .failed(reason)
    }

    /// Put a failed (or stale sending) echo back into the in-flight state for a retry.
    mutating func markSending(_ clientID: String) {
        guard let index = turns.firstIndex(where: { $0.clientID == clientID }) else { return }
        guard case .failed = turns[index].delivery else { return }
        sendAnchors[clientID] = SendAnchor(previousID: turns[..<canonicalEnd].last?.id)
        turns[index].delivery = .sending
    }

    func isCanonicalTurn(_ id: String) -> Bool {
        guard let index = indices[id] else { return false }
        return !turns[index].isLocalEcho
    }

    func precedingTurn(before id: String) -> ChatEvent? {
        guard let index = indices[id], index > turns.startIndex else { return nil }
        return turns[index - 1]
    }

    func containsLocal(_ clientID: String) -> Bool {
        turns.contains(where: { $0.clientID == clientID && $0.isLocalEcho })
    }

    /// Drop a local echo (retry was abandoned and the text is back in the composer).
    mutating func removeLocal(_ clientID: String) {
        guard let index = turns.firstIndex(where: { $0.clientID == clientID && $0.isLocalEcho }) else { return }
        guard turns[index].delivery != .accepted else { return }
        let removed = turns.remove(at: index)
        let previous = sendAnchors.removeValue(forKey: clientID)?.previousID
        for key in Array(sendAnchors.keys) where sendAnchors[key]?.previousID == removed.id {
            sendAnchors[key]?.previousID = previous
        }
        indices.removeValue(forKey: removed.id)
        reindex()
    }

    /// Index just past the last canonical row — local echoes live in the tail.
    private var canonicalEnd: Int {
        var end = turns.endIndex
        while end > 0, turns[end - 1].isLocalEcho { end -= 1 }
        return end
    }

    /// Oldest still-unmatched local user echo whose text matches. FIFO so two
    /// sends of the same text resolve in order instead of stealing each other's rows.
    private func firstLocal(matching text: String) -> Int? {
        turns.indices.first {
            turns[$0].isLocalEcho && turns[$0].role == "user" && turns[$0].trimmedText == text
        }
    }

    private mutating func reindex() {
        indices = Dictionary(uniqueKeysWithValues: turns.enumerated().map { ($0.element.id, $0.offset) })
    }

    mutating func prepend(_ page: ChatPage, requested: String) {
        guard before == requested else { return }
        var fresh: Set<String> = []
        // A result may be on the newer page and its call on the older one.
        for result in page.messages.flatMap(\.toolResults).reversed() where toolResults[result.callID] == nil {
            toolResults[result.callID] = result
        }
        let older = page.messages.filter {
            $0.visible && indices[$0.id] == nil && fresh.insert($0.id).inserted
        }
        if !older.isEmpty {
            turns.insert(contentsOf: older, at: 0)
            indices = Dictionary(uniqueKeysWithValues: turns.enumerated().map { ($0.element.id, $0.offset) })
        }
        before = page.hasMore && page.oldestTs != requested ? page.oldestTs : nil
    }

    @discardableResult
    mutating func receiveLatest(_ page: ChatPage) -> [ChatEvent] {
        if !loaded {
            before = page.hasMore ? page.oldestTs : nil
            loaded = true
        }
        return append(page.messages)
    }

    func pagesToReveal(_ id: String, pageLimit: Int = .max, budget: Duration? = nil,
                       fetch: (String) async throws -> ChatPage) async throws -> [(cursor: String, page: ChatPage)] {
        if indices[id] != nil { return [] }
        let deadline = budget.map { ContinuousClock.now.advanced(by: $0) }
        var cursor = before
        var visited: Set<String> = []
        var pages: [(String, ChatPage)] = []
        while let next = cursor {
            try Task.checkCancellation()
            guard pages.count < pageLimit, deadline.map({ ContinuousClock.now < $0 }) ?? true else { break }
            guard visited.insert(next).inserted else { throw TaskManagerAPI.Failure.invalidResponse }
            let page = try await fetch(next)
            pages.append((next, page))
            if page.messages.contains(where: { $0.visible && $0.id == id }) { return pages }
            cursor = page.hasMore ? page.oldestTs : nil
        }
        throw PinLocationError.missing
    }

    /// Bridge missed events after a stream interruption. Stop at a shared turn
    /// or the beginning of the server history; a repeated cursor is invalid.
    func catchUpPages(latest: ChatPage, fetch: (String) async throws -> ChatPage) async throws -> [ChatPage] {
        guard canonicalEnd > 0 else {
            // Keep an existing older cursor moving forward only when its own
            // page is loaded, rather than restarting hidden-page scans on SSE.
            return [loaded ? latest : try await latest.throughVisibleRow(fetch: fetch)]
        }
        var pages = [latest]
        var current = latest
        var requested: Set<String> = []
        // Only canonical rows anchor the catch-up walk; a tail of local echoes
        // is not shared history the server would replay against.
        while !current.messages.contains(where: { indices[$0.id] != nil }) && current.hasMore {
            guard let cursor = current.oldestTs, requested.insert(cursor).inserted else {
                throw TaskManagerAPI.Failure.invalidResponse
            }
            try Task.checkCancellation()
            current = try await fetch(cursor)
            pages.append(current)
        }
        return pages.reversed()
    }
}

/// Accumulated `sdk_assistant_delta` text shown as a transient bubble until the
/// canonical assistant turn arrives. Deliberately kept out of
/// `ConversationHistory.turns` so a formal message and the stream preview can
/// never count as two rows — the preview is retired the moment the canonical
/// bubble lands.
struct StreamPreview {
    private(set) var text = ""
    private(set) var model: String?

    var isEmpty: Bool { text.isEmpty }

    mutating func append(delta: String, model: String? = nil) {
        guard !delta.isEmpty else { return }
        if let label = ChatEvent.displayModelName(model) { self.model = label }
        text += delta
    }

    mutating func clear() { text = ""; model = nil }

    /// Strip the prefix already covered by newly canonicalized assistant turns.
    /// Mirrors the web client's `settleLive`: partial coverage keeps the tail,
    /// any mismatch retires the whole preview (it is stale).
    mutating func settle(with added: [ChatEvent]) {
        guard !text.isEmpty else { return }
        let texts = added.filter { $0.delivery == .canonical && $0.role == "assistant" && !$0.trimmedText.isEmpty }
        guard !texts.isEmpty else { return }
        var current = text
        for event in texts {
            let canonical = event.trimmedText
            let remainder = current.trimmingCharacters(in: .whitespaces)
            if remainder.hasPrefix(canonical) {
                current = String(remainder.dropFirst(canonical.count))
            } else {
                current = ""
                break
            }
        }
        if current.trimmingCharacters(in: .whitespaces).isEmpty { clear() } else { text = current }
    }

    /// After `sdk_turn_done` (or a catch-up), decide whether this preview is
    /// orphaned and should be retired. `snapshot` is the text captured when the
    /// turn ended; if the live text has since moved on, a new turn is streaming
    /// and the preview must stay.
    func isOrphaned(snapshot: String, among turns: [ChatEvent]) -> Bool {
        guard text == snapshot, !snapshot.isEmpty else { return false }
        let tail = String(snapshot.trimmingCharacters(in: .whitespaces).suffix(40))
        if tail.isEmpty { return true }
        return turns.suffix(6).contains {
            $0.delivery == .canonical && $0.role == "assistant" && $0.text.contains(tail)
        }
    }
}

struct SessionControlState: Decodable {
    let id: String
    let runner: String
    let model: String?
    let running: Bool
    let replying: Bool
    let locked: Bool
    let sdkEffort: String?
    let sdkMaxThinking: String?

    var reasoningEffort: String { sdkEffort ?? "" }
    var thinkingBudget: Int? { sdkMaxThinking.flatMap(Int.init) }
    var canSaveModelForResume: Bool { runner == "sdk" || runner == "codex" }
}

enum SessionControlError: LocalizedError {
    case busy, changed, locked, stopped, unsupported, invalidThinkingBudget

    var errorDescription: String? {
        switch self {
        case .busy: return "Wait for the current reply to finish."
        case .changed: return "Session settings changed. Refresh before trying again."
        case .locked: return "This conversation is locked."
        case .unsupported: return "This runner does not support this action."
        case .stopped: return "Resume this session before using this control."
        case .invalidThinkingBudget: return "Enter a positive token budget."
        }
    }
}

struct RunnerControls: Decodable, Identifiable {
    struct Feature: Decodable {
        let status: String?
        let mode: String?
        var supported: Bool {
            guard let status else { return false }
            return ["native", "tm_emulated", "adapter_emulated"].contains(status) && mode != "unsupported"
        }
    }

    struct Metadata: Decodable { let skillCommandPrefix: String? }
    let metadata: Metadata?
    let id: String
    let label: String?
    let transport: String
    let available: Bool?
    let features: [String: Feature]?
    let capabilities: [String: Feature]?

    func supports(_ name: String) -> Bool {
        transport == "headless-ndjson" && available != false &&
            (features?[name] ?? capabilities?[name])?.supported == true
    }
}

struct SessionModelChoice: Equatable {
    var base: String
    var extended: Bool

    init(_ model: String) {
        extended = model.lowercased().hasSuffix("[1m]")
        base = extended ? String(model.dropLast(4)) : model
    }

    var value: String { base.isEmpty || !extended ? base : base + "[1m]" }
}

struct SessionModelCatalog: Decodable {
    struct Provider: Decodable {
        let id: String?
        let name: String?
        let models: [ChatModel]
    }

    struct Group: Identifiable {
        let id: String
        let name: String
        let models: [ChatModel]
    }

    let providers: [Provider]
    let supports1M: Bool?
    let configuredDefault: String?
    let defaultSource: String?
    let defaultGroup: String?
    let catalogSource: String?

    var groups: [Group] {
        // Prefer the server's default provider without overriding its model order.
        let ordered = providers.enumerated().sorted { lhs, rhs in
            let a = defaultGroup != nil && lhs.element.id == defaultGroup
            let b = defaultGroup != nil && rhs.element.id == defaultGroup
            return a == b ? lhs.offset < rhs.offset : a
        }
        var seen = Set<String>()
        return ordered.compactMap { index, provider in
            let rows = provider.models.compactMap { item -> ChatModel? in
                let base = SessionModelChoice(item.model).base
                // Match the Web picker: Claude-only aliases are not selectable from the Codex catalog.
                if defaultGroup == "azure_openai" && ["opusplan", "best"].contains(base) { return nil }
                let label = SessionModelChoice(item.label).base.trimmingCharacters(in: .whitespaces)
                guard !base.isEmpty, seen.insert(base).inserted else { return nil }
                return ChatModel(model: base, label: label.isEmpty ? base : label)
            }
            guard !rows.isEmpty else { return nil }
            let label = provider.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return Group(id: "provider-\(index)", name: label.isEmpty ? "Available Models" : label, models: rows)
        }
    }

    var choices: [ChatModel] { groups.flatMap(\.models) }

    func displayName(for choice: SessionModelChoice) -> String {
        guard !choice.base.isEmpty else {
            return configuredDefault.flatMap { $0.isEmpty ? nil : "Default · " + $0 } ?? "Runner default"
        }
        let name = choices.first { $0.id == choice.base }?.label ?? choice.base
        return choice.extended ? name + " · 1M" : name
    }
}
