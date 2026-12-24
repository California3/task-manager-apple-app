import Foundation

/// Notebook's change feed contains invalidation hints, never a note body.
/// A snapshot fetched through the authenticated API remains authoritative.
enum NotebookRemoteEvent: Equatable {
    case note(id: String, op: String, rev: Int?)
    case folder
}

/// A bounded incremental SSE decoder. Malformed/oversized events are ignored;
/// the next complete event can still be processed. Comments/heartbeats are
/// deliberately not treated as data changes.
struct NotebookEventDecoder {
    private var lines: [String] = []
    private var bytes = 0
    private var dropping = false
    private static let maxEventBytes = 32 * 1024

    mutating func consume(_ line: String) -> NotebookRemoteEvent? {
        if line.isEmpty {
            defer { lines.removeAll(keepingCapacity: true); bytes = 0; dropping = false }
            guard !dropping, !lines.isEmpty else { return nil }
            struct Message: Decodable {
                let type: String
                let id: String?
                let op: String?
                let rev: Int?
            }
            guard let message = try? JSONDecoder().decode(Message.self, from: Data(lines.joined(separator: "\n").utf8))
            else { return nil }
            switch message.type {
            case "folder": return .folder
            case "note":
                guard let id = message.id, !id.isEmpty, id.utf8.count <= 512,
                      let op = message.op, !op.isEmpty, op.utf8.count <= 64,
                      (message.rev ?? 0) >= 0 else { return nil }
                return .note(id: id, op: op, rev: message.rev)
            default: return nil
            }
        }
        guard !dropping, line == "data" || line.hasPrefix("data:") else { return nil }
        var value = line == "data" ? "" : String(line.dropFirst(5))
        if value.hasPrefix(" ") { value.removeFirst() }
        bytes += value.utf8.count + 1
        guard bytes <= Self.maxEventBytes, lines.count < 128 else {
            lines.removeAll(keepingCapacity: true); dropping = true
            return nil
        }
        lines.append(value)
        return nil
    }
}

/// Decide whether a server snapshot may replace an editor's existing buffer.
/// A dirty/actively composing editor keeps the exact base revision and base
/// body; a later save can let the server perform its existing three-way merge.
enum NotebookDraftPolicy {
    enum Disposition: Equatable { case stale, metadataOnly, adopt, preserveDraft }
    static func disposition(baseRevision: Int?, baseTitle: String, baseContent: String,
                            remoteRevision: Int?, remoteTitle: String, remoteContent: String,
                            dirtyOrComposing: Bool) -> Disposition {
        guard let remoteRevision, remoteRevision >= 0,
              baseRevision.map({ remoteRevision >= $0 }) ?? true else { return .stale }
        if baseRevision == remoteRevision, baseTitle == remoteTitle, baseContent == remoteContent {
            return .metadataOnly
        }
        return dirtyOrComposing ? .preserveDraft : .adopt
    }

    // The server accepts independently optional title/content fields. An
    // unchanged local title must not overwrite a title renamed on another device.
    static func titleForSave(_ title: String, baseline: String) -> String? {
        guard title != baseline else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : trimmed
    }
}
