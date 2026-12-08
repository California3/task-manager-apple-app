import Foundation

struct Conversation: Decodable, Identifiable {
    let id: String
    let title: String
    let runner: String?
    let locked: Bool?
    let running: Bool?
    let replying: Bool?
    var starred: Bool?
    var displayTitle: String { title.isEmpty ? id : title }
}

enum ChatFailure: LocalizedError {
    case resume
    var errorDescription: String? { "The agent did not accept the message. Resume the session and try again." }
}

struct ChatPage: Decodable {
    let messages: [ChatEvent]
    let hasMore: Bool
    let oldestTs: String?
}

struct ChatFrame: Decodable {
    let type: String
    let events: [ChatEvent]?
    let busy: Bool?
}

struct ChatEvent: Decodable, Identifiable, Equatable {
    let id: String
    let uuid: String?
    let timestamp: String
    let role: String
    let text: String

    private enum Keys: String, CodingKey { case uuid, timestamp, type, message }
    private enum MessageKeys: String, CodingKey { case content }
    private struct Block: Decodable {
        let type: String?
        let text: String?
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        role = (try? fields.decode(String.self, forKey: .type)) ?? ""
        let message = try? fields.nestedContainer(keyedBy: MessageKeys.self, forKey: .message)
        if let value = try? message?.decode(String.self, forKey: .content) {
            text = value
        } else {
            let blocks = (try? message?.decode([Block].self, forKey: .content)) ?? []
            text = blocks.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
        }
        timestamp = (try? fields.decode(String.self, forKey: .timestamp)) ?? ""
        uuid = try? fields.decode(String.self, forKey: .uuid)
        id = uuid ?? [timestamp, role, text].joined(separator: "|")
    }

    var visible: Bool { (role == "user" || role == "assistant") && !text.isEmpty }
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

struct SessionWorker: Decodable, Identifiable {
    let id: Int
    let parentSid: String
    let title: String?
    let status: String
    let runner: String?
    let promptPreview: String?
    let finalSummary: String?
    let error: String?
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

/// Keeps the order established by the history endpoint while accepting replayed live events.
struct ConversationHistory {
    private(set) var turns: [ChatEvent] = []
    private var indices: [String: Int] = [:]
    private(set) var before: String?
    private(set) var loaded = false

    mutating func append(_ events: [ChatEvent]) {
        for event in events where event.visible {
            if let index = indices[event.id] {
                if turns[index] != event { turns[index] = event }
            } else {
                indices[event.id] = turns.endIndex
                turns.append(event)
            }
        }
    }

    mutating func prepend(_ page: ChatPage, requested: String) {
        guard before == requested else { return }
        var fresh: Set<String> = []
        let older = page.messages.filter {
            $0.visible && indices[$0.id] == nil && fresh.insert($0.id).inserted
        }
        if !older.isEmpty {
            turns.insert(contentsOf: older, at: 0)
            indices = Dictionary(uniqueKeysWithValues: turns.enumerated().map { ($0.element.id, $0.offset) })
        }
        before = page.hasMore && page.oldestTs != requested ? page.oldestTs : nil
    }

    mutating func receiveLatest(_ page: ChatPage) {
        if !loaded {
            before = page.hasMore ? page.oldestTs : nil
            loaded = true
        }
        append(page.messages)
    }

    func pagesToReveal(_ id: String, fetch: (String) async throws -> ChatPage) async throws -> [(cursor: String, page: ChatPage)] {
        if indices[id] != nil { return [] }
        var cursor = before
        var visited: Set<String> = []
        var pages: [(String, ChatPage)] = []
        while let next = cursor {
            try Task.checkCancellation()
            guard visited.insert(next).inserted else { throw TaskManagerAPI.Failure.invalidResponse }
            let page = try await fetch(next)
            pages.append((next, page))
            if page.messages.contains(where: { $0.visible && $0.uuid == id }) { return pages }
            cursor = page.hasMore ? page.oldestTs : nil
        }
        throw PinLocationError.missing
    }

    /// Bridge missed events after a stream interruption. Stop at a shared turn
    /// or the beginning of the server history; a repeated cursor is invalid.
    func catchUpPages(latest: ChatPage, fetch: (String) async throws -> ChatPage) async throws -> [ChatPage] {
        var pages = [latest]
        var current = latest
        var requested: Set<String> = []
        while !turns.isEmpty && !current.messages.contains(where: { indices[$0.id] != nil }) && current.hasMore {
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

struct SessionControlState: Decodable {
    let id: String
    let runner: String
    let model: String?
    let running: Bool
    let replying: Bool
    let locked: Bool

    var canSaveModelForResume: Bool { runner == "sdk" || runner == "codex" }
}

enum SessionControlError: LocalizedError {
    case busy, changed, locked, stopped, unsupported

    var errorDescription: String? {
        switch self {
        case .busy: return "Wait for the current reply to finish."
        case .changed: return "Session settings changed. Refresh before trying again."
        case .locked: return "This conversation is locked."
        case .unsupported: return "This runner does not support this action."
        case .stopped: return "Resume this session before using this control."
        }
    }
}

struct RunnerControls: Decodable {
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
        let models: [ChatModel]
    }
    let providers: [Provider]
    let supports1M: Bool?
    let configuredDefault: String?

    var choices: [ChatModel] {
        var seen: Set<String> = []
        return providers.flatMap(\.models).compactMap { item in
            let base = SessionModelChoice(item.model).base
            guard !base.isEmpty, seen.insert(base).inserted else { return nil }
            let label = SessionModelChoice(item.label).base.trimmingCharacters(in: .whitespaces)
            return ChatModel(model: base, label: label.isEmpty ? base : label)
        }
    }
}
