import Foundation

// UTF-16 ranges are the UIKit contract. Never split a grapheme or mutate
// marked text. Formatting returns the new selection for repeated editing.
enum NotebookMarkdownAction: String, CaseIterable {
    case heading1, heading2, heading3, bold, italic, strike, inlineCode, codeBlock
    case quote, bullet, ordered, checklist, link, imageLink, table, divider, indent

    func apply(to source: String, range: NSRange) -> (String, NSRange) {
        let selected = Range(range, in: source) ?? source.endIndex..<source.endIndex
        let ns = NSRange(selected, in: source)
        let value = String(source[selected])
        func wrap(_ left: String, _ right: String, _ placeholder: String, selectURL: Bool = false) -> (String, NSRange) {
            let content = value.isEmpty ? placeholder : value
            if !value.isEmpty, value.hasPrefix(left), value.hasSuffix(right), value.utf16.count >= left.utf16.count + right.utf16.count {
                let stripped = String(value.dropFirst(left.count).dropLast(right.count))
                return (source.replacingCharacters(in: selected, with: stripped), NSRange(location: ns.location, length: stripped.utf16.count))
            }
            let replacement = left + content + right
            let start = ns.location + left.utf16.count
            let selection = selectURL ? NSRange(location: start + content.utf16.count + 2, length: 8)
                : NSRange(location: start, length: content.utf16.count)
            return (source.replacingCharacters(in: selected, with: replacement), selection)
        }
        func linePrefix(_ prefix: String, numbered: Bool = false) -> (String, NSRange) {
            let string = source as NSString
            var line = string.lineRange(for: ns)
            // Exclude a following line when the selection ends exactly on its start.
            if ns.length > 0, ns.location + ns.length < string.length,
               string.substring(with: NSRange(location: ns.location + ns.length - 1, length: 1)) == "\n" {
                line = string.lineRange(for: NSRange(location: ns.location, length: ns.length - 1))
            }
            let raw = string.substring(with: line)
            let endsInNewline = raw.hasSuffix("\n")
            let body = endsInNewline ? String(raw.dropLast()) : raw
            let lines = body.components(separatedBy: "\n")
            let mapped = lines.enumerated().map { index, text -> String in
                let p = numbered ? "\(index + 1). " : prefix
                if text.hasPrefix(p) { return text }
                if prefix.hasPrefix("#") {
                    let clean = text.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
                    return p + clean
                }
                return p + text
            }.joined(separator: "\n") + (endsInNewline ? "\n" : "")
            guard let r = Range(line, in: source) else { return (source, ns) }
            return (source.replacingCharacters(in: r, with: mapped), NSRange(location: line.location, length: mapped.utf16.count - (endsInNewline ? 1 : 0)))
        }
        func insertBlock(_ body: String, selectionOffset: Int? = nil, selectionLength: Int = 0) -> (String, NSRange) {
            let before = selected.lowerBound != source.startIndex && source[source.index(before: selected.lowerBound)] != "\n" ? "\n" : ""
            let after = selected.upperBound != source.endIndex && source[selected.upperBound] != "\n" ? "\n" : ""
            let inserted = before + body + after
            return (source.replacingCharacters(in: selected, with: inserted),
                    NSRange(location: ns.location + (selectionOffset.map { before.utf16.count + $0 } ?? inserted.utf16.count), length: selectionLength))
        }
        switch self {
        case .heading1: return linePrefix("# ")
        case .heading2: return linePrefix("## ")
        case .heading3: return linePrefix("### ")
        case .bold: return wrap("**", "**", "bold")
        case .italic: return wrap("*", "*", "italic")
        case .strike: return wrap("~~", "~~", "text")
        case .inlineCode: return wrap("`", "`", "code")
        case .codeBlock:
            let longest = value.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            let fence = String(repeating: "`", count: max(3, longest + 1))
            let body = value.isEmpty ? "code" : value
            return insertBlock(fence + "\n" + body + "\n" + fence + "\n",
                               selectionOffset: fence.utf16.count + 1, selectionLength: body.utf16.count)
        case .quote: return linePrefix("> ")
        case .bullet: return linePrefix("- ")
        case .ordered: return linePrefix("1. ", numbered: true)
        case .checklist: return linePrefix("- [ ] ")
        case .link: return wrap("[", "](https://)", "link text", selectURL: true)
        case .imageLink: return wrap("![", "](https://)", "image", selectURL: true)
        case .table: return insertBlock("| Column A | Column B |\n| --- | --- |\n|  |  |\n")
        case .divider: return insertBlock("\n---\n")
        case .indent:
            let inserted = "  "
            return (source.replacingCharacters(in: selected, with: inserted), NSRange(location: ns.location + 2, length: 0))
        }
    }
}
