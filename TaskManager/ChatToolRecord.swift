import Foundation

// These are read-only transcript records. Never execute an input or interpret
// tool output as HTML, Markdown, actions, or executable links.
indirect enum ChatToolValue: Codable, Equatable {
    case string(String), object([String: Self]), array([Self]), boolean(Bool), number(Double), null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode(Bool.self) { self = .boolean(v) }
        else if let v = try? value.decode(Double.self) { self = .number(v) }
        else if let v = try? value.decode([String: Self].self) { self = .object(v) }
        else if let v = try? value.decode([Self].self) { self = .array(v) }
        else { throw DecodingError.dataCorruptedError(in: value, debugDescription: "Unsupported tool value") }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .string(let v): try value.encode(v)
        case .object(let v): try value.encode(v)
        case .array(let v): try value.encode(v)
        case .boolean(let v): try value.encode(v)
        case .number(let v): try value.encode(v)
        case .null: try value.encodeNil()
        }
    }

    var string: String? {
        switch self {
        case .string(let s): s
        case .object(let fields): fields["text"]?.literal
        default: nil
        }
    }

    var literal: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    func text(for key: String) -> String? {
        if case .object(let fields) = self { return fields[key]?.literal }
        return nil
    }

    var firstText: String? {
        if case .object(let fields) = self {
            return fields.keys.sorted().compactMap { fields[$0]?.literal }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return literal
    }

    var resultText: String {
        if case .array(let values) = self { return values.compactMap(\.string).joined() }
        return string ?? ""
    }

    var formatted: String {
        if let literal { return literal }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

struct ChatToolCall: Equatable {
    let id: String
    let name: String
    let input: ChatToolValue?

    var subtitle: String {
        let keys: [String] = switch name {
        case "Bash": ["description", "command"]
        case "Read", "Edit", "Write", "NotebookEdit": ["file_path", "path"]
        case "Grep", "Glob": ["pattern"]
        case "WebFetch": ["url"]
        case "WebSearch": ["query"]
        case "Agent": ["description", "prompt"]
        case "Skill": ["skill"]
        default: ["description", "subject", "command"]
        }
        let raw = keys.compactMap { input?.text(for: $0) }.first { !$0.isEmpty } ?? input?.firstText ?? ""
        return String(raw.prefix(160).prefix(while: { !$0.isNewline }))
    }

    var isInteractive: Bool { ["AskUserQuestion", "ExitPlanMode"].contains(name) }
}

struct ChatToolResult: Equatable {
    let callID: String
    let text: String
    let characters: Int
    let failed: Bool

    init(callID: String, text: String, failed: Bool) {
        self.callID = callID
        characters = text.count
        self.text = String(text.prefix(32_768))
        self.failed = failed
    }
}

enum ChatAssistantPart: Equatable {
    case text(String)
    case thinking(String)
    case tool(ChatToolCall)
}


struct ChatPermissionRequest: Decodable, Equatable, Identifiable {
    let id: String
    let tool: String
    let input: ChatToolValue?

    enum CodingKeys: String, CodingKey {
        case id = "tool_use_id"
        case tool, input
    }

    var call: ChatToolCall { ChatToolCall(id: id, name: tool, input: input) }
}

enum ChatPermissionIssue: LocalizedError {
    case noLongerConfirmed

    var errorDescription: String? {
        "The response was not confirmed. Check whether the request is still pending before trying again."
    }
}
