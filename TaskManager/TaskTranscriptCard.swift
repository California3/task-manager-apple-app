import Foundation

// The web client recognizes these envelopes as server events, not user prose.
struct TaskTranscriptCard {
    struct WorkerTurn {
        let number: Int
        let timestamp: Double?
        let query: String
        let reply: String
    }

    let title: String
    let icon: String
    let taskID: String
    let status: String
    let summary: String
    let events: [String]
    let output: String
    let trailingText: String

    let metadata: [String]
    let detailInitiallyExpanded: Bool?
    let workerID: Int?
    let workerTurns: [WorkerTurn]
    var hasDetails: Bool { !summary.isEmpty || !events.isEmpty || !output.isEmpty || !workerTurns.isEmpty }

    static func isSubagentEnvelope(_ source: String) -> Bool {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("<subagent-result>") || trimmed.hasPrefix("<subagent-reminder>")
    }

    // Only the exact server envelope names at the start of canonical user
    // turns are eligible. Fenced examples and unrecognized tags stay prose.
    private static let opener = try! NSRegularExpression(
        pattern: #"^<(task-notification|bg-event|bg-task-result|task-done|bg-intervention|bg-task-progress|bg-review|subagent-result|subagent-reminder)((?:\s+[a-z_][a-z0-9_-]*="[^"]*")*)\s*>"#
    )
    private static let attributes = try! NSRegularExpression(pattern: #"([a-z0-9_-]+)="([^"]*)""#)
    private static let entities = try! NSRegularExpression(pattern: #"&(?:amp|lt|gt|quot|apos|#(?:[0-9]{1,7}|x[0-9a-fA-F]{1,6}));"#)

    private static func decodeEntities(_ value: String) -> String {
        let ns = value as NSString
        let decoded = NSMutableString(string: value)
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"]
        for match in entities.matches(in: value, range: NSRange(location: 0, length: ns.length)).reversed() {
            let key = String(ns.substring(with: match.range).dropFirst().dropLast())
            var replacement = named[key]
            if key.hasPrefix("#") {
                let hex = key.hasPrefix("#x")
                if let code = UInt32(key.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                   code >= 32 || [9, 10, 13].contains(code), let scalar = Unicode.Scalar(code) {
                    replacement = String(scalar)
                }
            }
            if let replacement { decoded.replaceCharacters(in: match.range, with: replacement) }
        }
        return decoded as String
    }

    static func parse(_ raw: String) -> Self? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = text as NSString
        guard let match = opener.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let kind = ns.substring(with: match.range(at: 1))
        let header = ns.substring(with: match.range(at: 2))
        let attrSource = header as NSString
        var attrs: [String: String] = [:]
        for attr in attributes.matches(in: header, range: NSRange(location: 0, length: attrSource.length)) {
            attrs[attrSource.substring(with: attr.range(at: 1))] = decodeEntities(attrSource.substring(with: attr.range(at: 2)))
        }

        let tail = ns.substring(from: NSMaxRange(match.range))
        let body: String
        let trailing: String
        if let end = tail.range(of: "</" + kind + ">") {
            body = String(tail[..<end.lowerBound])
            trailing = String(tail[end.upperBound...])
        } else if kind == "bg-review", attrs["check"] != nil || attrs["task-id"] != nil {
            // This one server emitter intentionally omits the closing tag.
            body = tail
            trailing = ""
        } else {
            return nil
        }
        let bodySource = body as NSString
        func values(_ tag: String) -> [String] {
            guard let regex = try? NSRegularExpression(pattern: "<" + tag + #">([\s\S]*?)</"# + tag + ">") else { return [] }
            return regex.matches(in: body, range: NSRange(location: 0, length: bodySource.length))
                .map { decodeEntities(bodySource.substring(with: $0.range(at: 1))).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        func value(_ tag: String) -> String { values(tag).first ?? "" }
        let bodyText = decodeEntities(body).trimmingCharacters(in: .whitespacesAndNewlines)
        var taskID = values("task-id").first ?? attrs["task-id"] ?? ""
        var status = values("status").first ?? attrs["status"] ?? ""
        var title = "Task notification"
        var icon = "bell"
        var summary = value("summary")
        var events = values("event")
        var output = values("stdout-tail").first ?? value("result")
        var metadata: [String] = []
        var expanded: Bool?
        var workerID: Int?
        var workerTurns: [WorkerTurn] = []
        switch kind {
        case "bg-event":
            title = "Monitor event"
            icon = "waveform"
            if summary.isEmpty { summary = bodyText }
        case "bg-task-result":
            title = "Background task result"
            icon = "tray.full"
            metadata = [
                value("exit-code").withLabel("Exit"), value("iterations").withLabel("Iterations"),
                value("cost").withLabel("Cost"), value("events-notified").withLabel("Events"),
                value("exec-type"), value("sa-type")
            ]
        case "task-done":
            guard !attrs.isEmpty || !bodyText.isEmpty else { return nil }
            status = status.isEmpty ? "success" : status
            title = "Task done" + [attrs["name"] ?? taskID].filter { !$0.isEmpty }.map { " · " + $0 }.joined()
            icon = status == "success" ? "checkmark.circle" : status == "cancelled" ? "stop.circle" : "xmark.circle"
            summary = bodyText
            metadata = [attrs["type"] ?? ""]
            expanded = status != "success"
        case "bg-intervention":
            guard !attrs.isEmpty || !bodyText.isEmpty else { return nil }
            title = "Health intervention · " + (attrs["kind"] ?? "bg-runner")
            icon = "stethoscope"
            status = attrs["verdict"] ?? "slow"
            events = bodyText.split(whereSeparator: \.isNewline).map(String.init).filter {
                $0.hasPrefix("assessment:") || $0.hasPrefix("signals:")
            }
            output = bodyText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter {
                !$0.hasPrefix("assessment:") && !$0.hasPrefix("signals:")
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            expanded = true
        case "bg-task-progress":
            guard !attrs.isEmpty || !bodyText.isEmpty else { return nil }
            let flagged = attrs["health"] == "flagged"
            title = "Progress · " + (attrs["kind"] ?? "bg-runner")
            icon = flagged ? "exclamationmark.circle" : "megaphone"
            metadata = [attrs["updated"] ?? "", (attrs["iterations"] ?? "").withLabel("Iterations"), (attrs["cost"] ?? "").withLabel("Cost")]
            output = bodyText
            expanded = flagged
        case "bg-review":
            title = "Background review · " + (attrs["check"] ?? "audit")
            icon = "exclamationmark.triangle"
            summary = bodyText
            expanded = true
        case "subagent-result":
            guard ["id", "title", "worker-sid", "status", "summary", "error"].contains(where: { !value($0).isEmpty }) else { return nil }
            taskID = value("id")
            workerID = Int(taskID).flatMap { $0 > 0 ? $0 : nil }
            status = status.isEmpty ? "done" : status
            title = "Subagent" + value("title").withLabel(" · ", separator: "")
            icon = value("branched-from").isEmpty ? (["done", "idle"].contains(status) ? "checkmark.circle" : "person.2") : "arrow.triangle.branch"
            metadata = [value("cost_usd").withLabel("Cost USD"), value("duration_ms").withLabel("Duration ms"), value("worker-sid").withLabel("Worker")]
            output = value("error")
            // Extract the raw block before decoding XML entities so escaped
            // markup in the query/reply cannot be mistaken for a nested tag.
            if let block = body.range(of: "<turns>"), let end = body.range(of: "</turns>", range: block.upperBound..<body.endIndex) {
                let source = String(body[block.upperBound..<end.lowerBound])
                let raw = source as NSString
                let regex = try! NSRegularExpression(pattern: #"<turn\s+n="([0-9]+)"\s*>([\s\S]*?)</turn>"#)
                let matches = regex.matches(in: source, range: NSRange(location: 0, length: raw.length))
                let unmatched = NSMutableString(string: source)
                for match in matches.reversed() { unmatched.deleteCharacters(in: match.range) }
                if unmatched.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    for match in matches {
                        guard let number = Int(raw.substring(with: match.range(at: 1))) else { continue }
                        let inner = raw.substring(with: match.range(at: 2))
                        guard inner.contains("<query>"), inner.contains("</query>"), inner.contains("<reply>"), inner.contains("</reply>") else { continue }
                        let innerNS = inner as NSString
                        func pick(_ tag: String) -> String {
                            let innerRegex = try! NSRegularExpression(pattern: "<" + tag + #">([\s\S]*?)</"# + tag + ">")
                            guard let m = innerRegex.firstMatch(in: inner, range: NSRange(location: 0, length: innerNS.length)) else { return "" }
                            return decodeEntities(innerNS.substring(with: m.range(at: 1))).trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        let ts = Double(pick("ts")).flatMap { $0.isFinite && $0 > 0 && $0 < 4_102_444_800 ? $0 : nil }
                        workerTurns.append(.init(number: number, timestamp: ts, query: pick("query"), reply: pick("reply")))
                    }
                }
                if workerTurns.count != matches.count || workerTurns.isEmpty {
                    // Malformed/new turn schema: retain text rather than
                    // silently dropping an unreadable result.
                    workerTurns = []
                    if !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        output = [output, decodeEntities(source)].filter { !$0.isEmpty }.joined(separator: "\n\n")
                    }
                }
                if !workerTurns.isEmpty {
                    metadata.append("\(workerTurns.count) turns")
                    if summary == workerTurns.last?.reply { summary = "" }
                }
            } else if let opening = body.range(of: "<turns>") {
                // Preserve a partially emitted or malformed batch intact.
                output = [output, decodeEntities(String(body[opening.lowerBound...]))].filter { !$0.isEmpty }.joined(separator: "\n\n")
            }
            expanded = !["done", "idle"].contains(status)
        case "subagent-reminder":
            taskID = value("id")
            guard let id = Int(taskID), id > 0 else { return nil }
            workerID = id
            title = "Subagent idle" + value("title").withLabel(" · ", separator: "")
            icon = "hourglass"
            status = "idle"
            let seconds = value("idle_secs")
            metadata = [seconds.withLabel("Idle (s)"), value("queued_count").withLabel("Queued"), value("cost_usd").withLabel("Cost USD")]
            summary = "This worker remains available for follow-up. Release it when you no longer need it."
            output = ""
            expanded = nil
        default: break
        }
        guard expanded != nil || ![taskID, status, summary, output].allSatisfy(\.isEmpty) || !events.isEmpty || !workerTurns.isEmpty else { return nil }
        return Self(title: title, icon: icon, taskID: taskID, status: status, summary: summary,
                    events: events, output: output,
                    trailingText: trailing.trimmingCharacters(in: .whitespacesAndNewlines),
                    metadata: metadata.filter { !$0.isEmpty }, detailInitiallyExpanded: expanded,
                    workerID: workerID, workerTurns: workerTurns)
    }
}

private extension String {
    func withLabel(_ label: String, separator: String = ": ") -> String {
        isEmpty ? "" : label + separator + self
    }
}

// A bounded lexical tree for previously unknown, complete tagged envelopes.
// This is deliberately not an XML/HTML interpreter. No entities, DTDs,
// scripts, networking or markup execution are performed.
struct GenericTranscriptCard {
    struct Attribute {
        let name: String
        let value: String
    }
    struct Node {
        let name: String
        let attributes: [Attribute]
        let items: [Item]
    }
    indirect enum Item {
        case text(String)
        case node(Node)
    }

    let roots: [Node]
    let trailingText: String

    // Ordinary HTML/Markdown and the specialized task envelopes keep their
    // existing presentation. Common XML field names remain legal inside trees.
    private static let excludedRoots: Set<String> = [
        "task-notification", "bg-event", "bg-task-result", "task-done",
        "bg-intervention", "bg-task-progress", "bg-review", "subagent-result", "subagent-reminder",
        "html", "head", "body", "div", "span", "p", "pre", "code", "a",
        "b", "i", "u", "s", "em", "strong", "small", "sup", "sub", "mark",
        "br", "hr", "img", "table", "thead", "tbody", "tr", "td", "th",
        "ul", "ol", "li", "blockquote", "details", "summary", "script",
        "style", "iframe", "object", "svg", "math", "input", "button",
        "h1", "h2", "h3", "h4", "h5", "h6"
    ]

    static func parse(_ source: String) -> Self? {
        // The overwhelmingly common transcript is ordinary prose. Reject
        // before allocating/copying the entire UTF-8 buffer. Match exactly
        // Parser.skipSpace's ASCII whitespace, not Unicode trimming.
        guard source.utf8.drop(while: Parser.space).first == 60,
              source.utf8.count <= 12_000 else { return nil }
        var parser = Parser(bytes: Array(source.utf8))
        parser.skipSpace()
        var roots: [Node] = []
        while parser.isTagStart {
            guard let node = parser.node(depth: 0), !excludedRoots.contains(node.name.lowercased()) else { return nil }
            roots.append(node)
            parser.skipSpace()
        }
        guard !roots.isEmpty else { return nil }
        // A stray closing tag means the full input is not a valid envelope.
        if parser.hasPrefix([60, 47]) { return nil }
        return Self(roots: roots, trailingText: parser.string(parser.index..<parser.bytes.count))
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0
        var nodes = 0

        var current: UInt8? { index < bytes.count ? bytes[index] : nil }
        func string(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        func hasPrefix(_ prefix: [UInt8]) -> Bool {
            bytes[index...].starts(with: prefix)
        }
        static func start(_ b: UInt8) -> Bool {
            (65...90).contains(b) || (97...122).contains(b) || b == 95
        }
        static func nameByte(_ b: UInt8) -> Bool {
            start(b) || (48...57).contains(b) || b == 45 || b == 46 || b == 58
        }
        static func space(_ b: UInt8) -> Bool { [9, 10, 13, 32].contains(b) }

        mutating func skipSpace() {
            while let b = current, Self.space(b) { index += 1 }
        }
        var isTagStart: Bool {
            current == 60 && index + 1 < bytes.count && Self.start(bytes[index + 1])
        }
        mutating func name() -> String? {
            let first = index
            guard let b = current, Self.start(b) else { return nil }
            while let b = current, Self.nameByte(b) { index += 1 }
            guard index - first <= 96 else { return nil }
            return string(first..<index)
        }

        // Skip literal Markdown code spans/fences so the example inside is
        // preserved as prose. An unmatched inline tick is ordinary text.
        mutating func skipCode() {
            guard let delimiter = current else { return }
            let start = index
            while current == delimiter { index += 1 }
            let width = index - start
            guard delimiter == 96 || width >= 3 else { return }
            let afterOpen = index
            var probe = index
            while probe < bytes.count {
                if bytes[probe] != delimiter { probe += 1; continue }
                let runStart = probe
                while probe < bytes.count && bytes[probe] == delimiter { probe += 1 }
                if probe - runStart == width || (width >= 3 && probe - runStart >= width) {
                    index = probe
                    return
                }
            }
            index = width >= 3 ? bytes.count : afterOpen
        }

        mutating func node(depth: Int) -> Node? {
            guard depth < 8, nodes < 128, isTagStart else { return nil }
            nodes += 1
            index += 1
            guard let tag = name() else { return nil }
            var attrs: [Attribute] = []
            while true {
                let previous = index
                skipSpace()
                if current == 62 { index += 1; break }
                if hasPrefix([47, 62]) {
                    // Root eligibility requires a paired opening and closing tag.
                    guard depth > 0 else { return nil }
                    index += 2
                    return Node(name: tag, attributes: attrs, items: [])
                }
                guard index > previous, attrs.count < 24, let key = name(),
                      !attrs.contains(where: { $0.name == key }) else { return nil }
                skipSpace()
                guard current == 61 else { return nil }
                index += 1
                skipSpace()
                guard let quote = current, quote == 34 || quote == 39 else { return nil }
                index += 1
                let first = index
                while let b = current, b != quote { index += 1 }
                guard current == quote, index - first <= 2_048 else { return nil }
                attrs.append(Attribute(name: key, value: string(first..<index)))
                index += 1
            }
            var items: [Item] = []
            var start = index
            func appendText(_ end: Int) {
                if start < end { items.append(.text(string(start..<end))) }
            }
            while let b = current {
                if b == 92 && index + 1 < bytes.count {
                    index += 2
                } else if b == 96 || b == 126 {
                    skipCode()
                } else if hasPrefix([60, 47]) {
                    appendText(index)
                    index += 2
                    guard name() == tag else { return nil }
                    skipSpace()
                    guard current == 62 else { return nil }
                    index += 1
                    return Node(name: tag, attributes: attrs, items: items)
                } else if isTagStart {
                    appendText(index)
                    guard let child = node(depth: depth + 1) else { return nil }
                    items.append(.node(child))
                    start = index
                } else if hasPrefix([60, 33]) || hasPrefix([60, 63]) {
                    return nil
                } else {
                    index += 1
                }
            }
            return nil
        }
    }
}
