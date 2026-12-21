import Foundation

enum SessionPage: String, CaseIterable, Identifiable {
    case chat, memory, timeline, report, files
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var detailsTitle: String {
        switch self {
        case .chat: "Details"
        case .memory: "Memory"
        case .timeline: "Timelines"
        case .report: "Report"
        case .files: "Files"
        }
    }

    var symbol: String {
        switch self {
        case .chat: "bubble.left"
        case .memory: "brain"
        case .timeline: "clock.arrow.circlepath"
        case .report: "chart.bar.doc.horizontal"
        case .files: "folder"
        }
    }
}

struct SessionMemoryIndex: Decodable {
    struct File: Decodable, Identifiable {
        struct WikiLink: Decodable { let id: String; let stale: Bool? }
        let filename: String
        let title: String?
        let indexLabel: String?
        let indexDesc: String?
        let orphanLabel: String?
        let orphanDesc: String?
        let referenced: Bool?
        let wikiSource: WikiLink?
        var id: String { filename }
        var label: String { [indexLabel, orphanLabel, title].compactMap { $0 }.first { !$0.isEmpty } ?? filename }
        var note: String? { indexDesc ?? orphanDesc }
    }

    let exists: Bool?
    let files: [File]
    let shared: Bool?
    let indexMarkdown: String?
    let indexTruncated: Bool?
}

struct SessionMemoryDocument: Decodable {
    let exists: Bool
    let content: String
}

struct SessionTimelineDocument: Decodable {
    struct Rebuild: Decodable { let phase: String? }
    let exists: Bool
    let markdown: String
    let mtime: Double?
    let rebuild: Rebuild?
}

struct SessionReportDate: Decodable, Identifiable {
    let date: String
    let exists: Bool
    let entryCount: Int?
    var id: String { date }
}

struct SessionReportDocument: Decodable {
    let markdown: String
    let exists: Bool
    let isToday: Bool?
    let entryCount: Int?
    let mtime: Double?
}

struct SessionTimelineEntry: Identifiable, Equatable {
    let id: Int
    let clock: String?
    let title: String
    var markdown: String
    var dateKey: String { clock.map { String($0.prefix(10)) } ?? "" }
    var timeLabel: String? { clock.map { String($0.dropFirst(11)) } }

    private static let heading = try! NSRegularExpression(pattern: #"^(\d{4}-\d{2}-\d{2})\s+(\d{2}:\d{2}(?::\d{2})?)\s*(?:[—–-]\s*)?(.*)$"#)

    static func parse(_ markdown: String) -> [Self] {
        var entries: [Self] = []
        var fence: Character?
        var body: [String] = []
        func finish() {
            if !entries.isEmpty {
                entries[entries.count - 1].markdown = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            body.removeAll(keepingCapacity: true)
        }
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.last == "\r" ? raw.dropLast() : raw
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let first = trimmed.first, first == "`" || first == "~",
               trimmed.prefix(while: { $0 == first }).count >= 3 {
                if fence == nil { fence = first }
                else if fence == first && trimmed.allSatisfy({ $0 == first }) { fence = nil }
                body.append(String(line))
                continue
            }
            if fence == nil, line.hasPrefix("## "), !line.dropFirst(3).trimmingCharacters(in: .whitespaces).isEmpty {
                finish()
                let header = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                let ns = header as NSString
                let match = heading.firstMatch(in: header, range: NSRange(location: 0, length: ns.length))
                let clock = match.map { ns.substring(with: $0.range(at: 1)) + " " + ns.substring(with: $0.range(at: 2)) }
                let title = match.map { ns.substring(with: $0.range(at: 3)) } ?? header
                entries.append(Self(id: entries.count, clock: clock, title: title.isEmpty ? "Timeline entry" : title, markdown: ""))
            } else {
                body.append(String(line))
            }
        }
        finish()
        return entries.reversed()
    }

    /// Timeline headings have no zone; use device local time as the web
    /// client does. Chat's timestamps retain any offset they were recorded with.
    func jumpDate(timezone: TimeZone = .current) -> Date? {
        guard let clock else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timezone
        formatter.dateFormat = clock.count == 19 ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm"
        formatter.isLenient = false
        return formatter.date(from: clock)
    }
}

struct SessionTimelineAnchor {
    private let fractional = ISO8601DateFormatter()
    private let standard = ISO8601DateFormatter()
    private let local = DateFormatter()

    init(timezone: TimeZone = .current) {
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        local.locale = Locale(identifier: "en_US_POSIX")
        local.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        local.timeZone = timezone
    }

    func date(_ value: String) -> Date? {
        if let seconds = Double(value), seconds.isFinite {
            return Date(timeIntervalSince1970: seconds >= 100_000_000_000 ? seconds / 1_000 : seconds)
        }
        return fractional.date(from: value) ?? standard.date(from: value)
            ?? local.date(from: value.replacingOccurrences(of: " ", with: "T"))
    }

    func choose(_ turns: [ChatEvent], near target: Date) -> String? {
        let rows = turns.compactMap { turn -> (event: ChatEvent, date: Date)? in
            guard turn.delivery == .canonical, turn.visible, let stamp = date(turn.timestamp) else { return nil }
            return (turn, stamp)
        }.sorted { $0.date < $1.date }
        let prompts = rows.filter { $0.event.role == "user" && $0.event.hasText && $0.event.toolResults.isEmpty
            && TaskTranscriptCard.parse($0.event.text) == nil }
        let endOfHeadingMinute = Date(timeIntervalSince1970: floor(target.timeIntervalSince1970 / 60) * 60 + 60)
        if let anchor = prompts.last(where: { $0.date < endOfHeadingMinute }) ?? prompts.first {
            return anchor.event.id
        }
        return (rows.first(where: { $0.date >= target }) ?? rows.last)?.event.id
    }
}
