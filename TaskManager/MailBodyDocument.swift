import Foundation

/// A deliberately small, inert projection of mail HTML. It does not render
/// HTML, evaluate CSS, resolve URLs, load resources, or create tappable links.
enum MailBodyDocument {
    enum Block: Sendable {
        case text(String)
        case table(Table)
    }

    struct Cell: Sendable {
        let text: String
        let heading: Bool
        let columns: Int
    }

    struct Table: Sendable {
        let rows: [[Cell]]
        let limited: Bool

        var columnCount: Int {
            rows.map { $0.reduce(0) { $0 + $1.columns } }.max() ?? 0
        }
    }

    private static let blocked = try! NSRegularExpression(
        pattern: #"(?is)<!--.*?(?:-->|$)|<(head|script|style|iframe|object|svg|template)\b[^>]*>.*?(?:</\1\s*>|$)"#
    )
    // Respect attribute quotes (including an embedded >). Only tag names
    // and numerical column spans are retained, never HTML or URL attributes.
    private static let tags = try! NSRegularExpression(
        pattern: #"<(/?)([A-Za-z][\w:-]*)(?=[\s/>])(?:"[^"]*"|'[^']*'|[^"'<>])*>"#
    )
    private static let spans = try! NSRegularExpression(
        pattern: #"(?i)\scolspan\s*=\s*(?:"(\d+)"|'(\d+)'|(\d+))(?=[\s/>])"#
    )
    private static let entities = try! NSRegularExpression(pattern: #"&(#(?:[xX][0-9A-Fa-f]{1,8}|[0-9]{1,8})|[A-Za-z][A-Za-z0-9]{1,30});"#)

    private struct Region {
        let open: NSRange
        var containsNested = false
    }

    static func render(text: String?, html: String?) -> [Block] {
        let plain = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let html, !html.isEmpty else { return plain.isEmpty ? [] : [.text(plain)] }
        let bounded = String(html.prefix(250_000))
        let safe = blocked.stringByReplacingMatches(in: bounded, range: NSRange(bounded.startIndex..., in: bounded), withTemplate: "")
        let source = safe as NSString
        let tagMatches = tags.matches(in: safe, range: NSRange(location: 0, length: source.length))
        var stack: [Region] = []
        var tables: [(full: NSRange, body: NSRange)] = []
        for match in tagMatches where source.substring(with: match.range(at: 2)).lowercased() == "table" {
            if match.range(at: 1).length == 0 {
                if !stack.isEmpty { stack[stack.count - 1].containsNested = true }
                stack.append(Region(open: match.range))
            } else if let region = stack.popLast(), !region.containsNested {
                let start = NSMaxRange(region.open)
                tables.append((NSRange(location: region.open.location, length: NSMaxRange(match.range) - region.open.location),
                               NSRange(location: start, length: match.range.location - start)))
            }
        }
        var cursor = 0
        var blocks: [Block] = []
        for (full, body) in tables {
            guard let table = table(in: source.substring(with: body)) else { continue }
            let leading = flatten(source.substring(with: NSRange(location: cursor, length: full.location - cursor)))
            if !leading.isEmpty { blocks.append(.text(leading)) }
            blocks.append(.table(table))
            cursor = NSMaxRange(full)
        }
        if blocks.isEmpty, !plain.isEmpty { return [.text(plain)] }
        let trailing = flatten(source.substring(from: cursor))
        if !trailing.isEmpty { blocks.append(.text(trailing)) }
        return blocks
    }

    private static func table(in html: String) -> Table? {
        let source = html as NSString
        let matches = tags.matches(in: html, range: NSRange(location: 0, length: source.length))
        var output: [[Cell]] = []
        var row: [Cell] = []
        var columnCount = 0
        var limited = false
        var cell: (start: Int, heading: Bool, span: Int)?
        func closeCell(at end: Int) {
            guard let current = cell else { return }
            defer { cell = nil }
            guard columnCount < 32 else { limited = true; return }
            let raw = source.substring(with: NSRange(location: current.start, length: end - current.start))
            let columns = min(current.span, 32 - columnCount)
            let text = flatten(raw)
            if text.count > 4_096 || current.span > columns { limited = true }
            row.append(Cell(text: String(text.prefix(4_096)), heading: current.heading, columns: columns))
            columnCount += columns
        }
        func closeRow(at end: Int) {
            closeCell(at: end)
            if !row.isEmpty {
                if output.count < 600 { output.append(row) }
                else { limited = true }
            }
            row = []
            columnCount = 0
        }
        for match in matches {
            if output.count >= 600 {
                limited = true
                break
            }
            let name = source.substring(with: match.range(at: 2)).lowercased()
            let closing = match.range(at: 1).length > 0
            switch name {
            case "tr":
                closeRow(at: match.range.location)
            case "td", "th":
                closeCell(at: match.range.location)
                if !closing {
                    let spanMatch = spans.firstMatch(in: html, range: match.range)
                    let span = spanMatch.flatMap { result in
                        (1...3).compactMap { index -> Int? in
                            let range = result.range(at: index)
                            return range.location == NSNotFound ? nil : Int(source.substring(with: range))
                        }.first
                    } ?? 1
                    cell = (NSMaxRange(match.range), name == "th", max(1, min(32, span)))
                }
            default: break
            }
        }
        closeRow(at: source.length)
        let table = Table(rows: output, limited: limited)
        // Decorative single-cell layout tables remain normal prose.
        return table.columnCount > 1 || output.contains(where: { $0.contains(where: { $0.heading }) }) ? table : nil
    }

    private static func flatten(_ html: String) -> String {
        let source = html as NSString
        var cursor = 0
        var output = ""
        for match in tags.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            output += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let name = source.substring(with: match.range(at: 2)).lowercased()
            switch name {
            case "br", "p", "div", "tr", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "hr":
                output += "\n"
            case "td", "th":
                if match.range(at: 1).length > 0 { output += " " }
            default: break
            }
            cursor = NSMaxRange(match.range)
        }
        output += source.substring(from: cursor)
        let trimmed = output
            .replacingOccurrences(of: #"[\t\r ]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\n[\p{Zs}\n]*\n[\p{Zs}\n]*"#, with: "\n\n", options: .regularExpression)
        // Decode in a single pass. Escaped tags are still only Swift text.
        let known = ["lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
                     "amp": "&", "mdash": "—", "ndash": "–", "middot": "·", "times": "×"]
        let quoted = trimmed as NSString
        var decoded = ""
        var entityCursor = 0
        for match in entities.matches(in: trimmed, range: NSRange(location: 0, length: quoted.length)) {
            decoded += quoted.substring(with: NSRange(location: entityCursor, length: match.range.location - entityCursor))
            let name = quoted.substring(with: match.range(at: 1))
            let scalar: Unicode.Scalar? = if name.hasPrefix("#x") || name.hasPrefix("#X") {
                UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init)
            } else if name.hasPrefix("#") {
                UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init)
            } else { nil }
            decoded += known[name] ?? scalar.map(String.init) ?? quoted.substring(with: match.range)
            entityCursor = NSMaxRange(match.range)
        }
        decoded += quoted.substring(from: entityCursor)
        return decoded.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
