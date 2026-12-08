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
