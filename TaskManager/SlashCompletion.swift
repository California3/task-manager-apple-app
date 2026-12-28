import Foundation

struct SlashTrigger: Equatable {
    let range: NSRange
    let query: String

    init?(_ text: String, selection: NSRange) {
        guard selection.length == 0, let index = Range(selection, in: text)?.lowerBound else { return nil }
        let allowed = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_:-"
        var start = index
        while start > text.startIndex, allowed.contains(text[text.index(before: start)]) {
            start = text.index(before: start)
        }
        guard start > text.startIndex, text.distance(from: start, to: index) <= 60 else { return nil }
        let slash = text.index(before: start)
        guard text[slash] == "/", slash == text.startIndex || [" ", "\n"].contains(text[text.index(before: slash)]),
              index == text.endIndex || text[index].isWhitespace else { return nil }
        range = NSRange(slash..<index, in: text)
        query = String(text[start..<index])
    }

    func inserting(_ token: String, in text: String) -> (text: String, selection: NSRange)? {
        guard let fragment = Range(range, in: text), text[fragment] == "/" + query else { return nil }
        let insertion = token + " "
        return (text.replacingCharacters(in: fragment, with: insertion),
                NSRange(location: range.location + insertion.utf16.count, length: 0))
    }
}

struct RunnerCommand: Decodable {
    struct Input: Decodable { let hint: String? }
    let name: String
    let aliases: [String]?
    let description: String?
    let input: Input?
}

struct ComposerSkill: Decodable {
    let name: String
    let description: String?
}

struct SlashOption: Identifiable {
    let token: String
    let detail: String
    var id: String { token }

    // These commands have dedicated controls or confirmation flows on the desktop.
    static func requiresControl(_ token: String, runner: String?) -> Bool {
        guard token.hasPrefix("/") else { return false }
        let word = String(token.dropFirst()).lowercased()
        return ["model", "clear", "compact", "plan", "ask", "agent"].contains(word) || (word == "goal" && runner != "sdk")
    }

    static func options(_ trigger: SlashTrigger, commands: [RunnerCommand], skills: [ComposerSkill],
                        prefix: String?, runner: String?) -> [Self] {
        var options: [Self] = []
        var seen: Set<String> = []
        func add(_ token: String, _ detail: String?) {
            guard !token.isEmpty, !token.contains(where: { $0.isWhitespace || $0.asciiValue == 0 }),
                  !requiresControl(token, runner: runner), seen.insert(token).inserted else { return }
            options.append(Self(token: token, detail: detail ?? ""))
        }
        if trigger.range.location == 0 {
            for command in commands where !requiresControl("/" + command.name, runner: runner) {
                let names = [command.name] + (command.aliases ?? [])
                if let matched = names.first(where: { trigger.query.isEmpty || $0.localizedCaseInsensitiveContains(trigger.query) }) {
                    let hint = [command.description, command.input?.hint].compactMap { $0 }.joined(separator: " · ")
                    add("/" + matched, hint)
                }
                if options.count >= 30 { break }
            }
        }
        let skillPrefix = prefix.flatMap { $0.isEmpty ? nil : $0 } ?? "/"
        for skill in skills.prefix(10) {
            add(skillPrefix + skill.name, skill.description)
        }
        return options
    }
}


/// Word-start @ completion shares the native editor but does not change
/// slash grammar. The existing text and UTF-16 caret remain authoritative.
struct MentionTrigger: Equatable {
    let range: NSRange
    let query: String

    init?(_ text: String, selection: NSRange) {
        guard selection.length == 0, let index = Range(selection, in: text)?.lowerBound else { return nil }
        var start = index
        while start > text.startIndex {
            let previous = text.index(before: start)
            if text[previous].isWhitespace || text[previous] == "@" { break }
            start = previous
        }
        guard start > text.startIndex, text[start..<index].utf16.count <= 60 else { return nil }
        let at = text.index(before: start)
        guard text[at] == "@", at == text.startIndex || [" ", "\n"].contains(text[text.index(before: at)]),
              !text[start..<index].contains("["), !text[start..<index].contains("]"),
              index == text.endIndex || text[index].isWhitespace else { return nil }
        range = NSRange(at..<index, in: text)
        query = String(text[start..<index])
    }

    func replacing(_ insertion: String, in text: String) -> (text: String, selection: NSRange)? {
        guard let fragment = Range(range, in: text), text[fragment] == "@" + query else { return nil }
        return (text.replacingCharacters(in: fragment, with: insertion),
                NSRange(location: range.location + insertion.utf16.count, length: 0))
    }
}

enum ComposerCompletionTrigger: Equatable {
    case slash(SlashTrigger), mention(MentionTrigger)

    init?(_ text: String, selection: NSRange) {
        if let slash = SlashTrigger(text, selection: selection) { self = .slash(slash) }
        else if let mention = MentionTrigger(text, selection: selection) { self = .mention(mention) }
        else { return nil }
    }
}

enum ComposerMentionError: LocalizedError {
    case multipleSessions, mixed, emptyPrompt, unknownArtifact, unsupportedSource, attachments, routeRequired, uncertain
    var errorDescription: String? {
        switch self {
        case .multipleSessions: "Mention only one conversation at a time."
        case .mixed: "Mention conversations or artifacts, not both in the same message."
        case .emptyPrompt: "Write a question or message along with the mention."
        case .unknownArtifact: "An artifact reference is no longer available. Choose it again."
        case .unsupportedSource: "This conversation is locked, missing saved history, or does not support forks."
        case .attachments: "Conversation forks use a different workspace. Remove the attached workspace files before branching; your draft is still here."
        case .routeRequired: "A normal server connection is required for this mention. Nothing was sent."
        case .uncertain: "This branch operation could not be confirmed. Check Chats or Workers before trying again; your draft is still here."
        }
    }
}

/// Only the exact structured web tokens have control semantics. A plain @,
/// an email, or an unrelated bracketed expression stays ordinary text.
struct ComposerMentionMessage {
    let text: String
    let sessionID: String?
    let artifactIDs: [String]

    static func parse(_ source: String) throws -> Self {
        let sessionPattern = #"@\[([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})\]"#
        let artifactPattern = #"(?i)@\[artifact:([A-Za-z0-9._-]+)\]"#
        let search = NSRange(source.startIndex..<source.endIndex, in: source)
        let sessions = try NSRegularExpression(pattern: sessionPattern).matches(in: source, range: search)
        let artifacts = try NSRegularExpression(pattern: artifactPattern).matches(in: source, range: search)
        guard sessions.count <= 1 else { throw ComposerMentionError.multipleSessions }
        guard sessions.isEmpty || artifacts.isEmpty else { throw ComposerMentionError.mixed }
        guard !sessions.isEmpty || !artifacts.isEmpty else { return Self(text: source, sessionID: nil, artifactIDs: []) }
        func captured(_ match: NSTextCheckingResult) -> String? {
            Range(match.range(at: 1), in: source).map { String(source[$0]) }
        }
        let session = sessions.first.flatMap(captured)
        var seen = Set<String>()
        let ids = artifacts.compactMap(captured).filter { seen.insert($0).inserted }
        guard ids.count <= 32 else { throw ComposerMentionError.unknownArtifact }
        let body = source.replacingOccurrences(of: session == nil ? artifactPattern : sessionPattern,
                                               with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { throw ComposerMentionError.emptyPrompt }
        return Self(text: body, sessionID: session, artifactIDs: ids)
    }
}


struct ComposerCompletionChoice: Identifiable {
    let token: String
    let title: String
    let detail: String
    var disabled = false
    var selfBranch = false
    var icon: String? = nil
    var id: String { token }

    init(_ slash: SlashOption) {
        token = slash.token
        title = slash.token
        detail = slash.detail
    }

    init(token: String, title: String, detail: String, disabled: Bool = false,
         selfBranch: Bool = false, icon: String? = nil) {
        self.token = token
        self.title = title
        self.detail = detail
        self.disabled = disabled
        self.selfBranch = selfBranch
        self.icon = icon
    }

    static func mentionOptions(_ query: String, current: String, sessions: [Conversation], artifacts: [ComposerArtifact],
                               forkableRunners: Set<String>) -> [Self] {
        func matches(_ values: [String]) -> Bool {
            query.isEmpty || values.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        let sources = Set(sessions.compactMap(\.forkedFromSid).filter { !$0.isEmpty })
        let known = sessions.filter { $0.builtin != true && $0.locked != true && $0.id != "agents" && !$0.id.hasPrefix("agents:") }
        let ranked = known.enumerated().sorted { lhs, rhs in
            let a = lhs.element, b = rhs.element
            if (a.id == current) != (b.id == current) { return a.id == current }
            if sources.contains(a.id) != sources.contains(b.id) { return sources.contains(a.id) }
            if (a.updatedAt ?? 0) != (b.updatedAt ?? 0) { return (a.updatedAt ?? 0) > (b.updatedAt ?? 0) }
            return lhs.offset < rhs.offset
        }
        var choices: [Self] = artifacts.filter { $0.mentionMetadataValid && matches([$0.title ?? "", $0.id, $0.path ?? ""]) }.map {
            .init(token: "@[artifact:\($0.id)]", title: $0.title ?? $0.id,
                  detail: "Artifact · \($0.type ?? "") · \($0.path ?? "")", icon: "doc")
        }
        for entry in ranked {
            let row = entry.element
            guard matches([row.displayTitle, row.id]) else { continue }
            let own = row.id == current
            let runner = row.runner ?? "claude"
            let history = !(row.claudeSessionId ?? "").isEmpty
            let eligible = forkableRunners.contains(runner) && history && (own || UUID(uuidString: row.id) != nil)
            choices.append(.init(token: "@[\(row.id)]",
                                 title: own ? "Branch this conversation" : row.displayTitle,
                                 detail: eligible ? (own ? "Continue in a separate conversation" :
                                     runner + (sources.contains(row.id) ? " · Frequently used source" : "")) :
                                     "Cannot fork · " + runner + (history ? "" : " · No saved history"),
                                 disabled: !eligible, selfBranch: own, icon: own ? "arrow.triangle.branch" : "at"))
        }
        var seen = Set<String>()
        return Array(choices.filter { seen.insert($0.id).inserted }.prefix(12))
    }
}
