import Foundation

// The web client recognizes these envelopes as server events, not user prose.
struct TaskTranscriptCard {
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
    var hasDetails: Bool { !summary.isEmpty || !events.isEmpty || !output.isEmpty }

    // Only the exact server envelope names at the start of canonical user
    // turns are eligible. Fenced examples and unrecognized tags stay prose.
    private static let opener = try! NSRegularExpression(
        pattern: #"^<(task-notification|bg-event|bg-task-result|task-done|bg-intervention|bg-task-progress|bg-review|subagent-result)((?:\s+[a-z_][a-z0-9_-]*="[^"]*")*)\s*>"#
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
            status = status.isEmpty ? "done" : status
            title = "Subagent" + value("title").withLabel(" · ", separator: "")
            icon = value("branched-from").isEmpty ? (status == "done" ? "checkmark.circle" : "person.2") : "arrow.triangle.branch"
            metadata = [value("cost_usd").withLabel("Cost USD"), value("duration_ms").withLabel("Duration ms"), value("worker-sid").withLabel("Worker")]
            output = value("error")
            expanded = status != "done"
        default: break
        }
        guard expanded != nil || ![taskID, status, summary, output].allSatisfy(\.isEmpty) || !events.isEmpty else { return nil }
        return Self(title: title, icon: icon, taskID: taskID, status: status, summary: summary,
                    events: events, output: output,
                    trailingText: trailing.trimmingCharacters(in: .whitespacesAndNewlines),
                    metadata: metadata.filter { !$0.isEmpty }, detailInitiallyExpanded: expanded)
    }
}

private extension String {
    func withLabel(_ label: String, separator: String = ": ") -> String {
        isEmpty ? "" : label + separator + self
    }
}
