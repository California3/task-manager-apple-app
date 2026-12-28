import Foundation

/// An attachment manifest the desktop composer prepends to a user turn. Only
/// the display title, type and stable artifact ID belong in the native UI.
struct ChatArtifactReference {
    struct Item: Decodable, Identifiable, Equatable {
        let id: String
        let title: String?
        let type: String?
        var label: String { title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? id }
    }

    private struct Envelope: Decodable {
        let protocolVersion: Int
        let sid: String
        let artifacts: [Item]
        enum CodingKeys: String, CodingKey { case protocolVersion = "protocol", sid, artifacts }
    }

    let body: String
    let sessionID: String?
    let items: [Item]

    static func parse(_ source: String) -> Self? {
        let opening = "<tm-artifact-context>"
        let closing = "</tm-artifact-context>"
        let text = source.drop(while: \.isWhitespace)
        guard text.prefix(opening.count).lowercased() == opening else { return nil }
        let rest = text.dropFirst(opening.count)
        guard let end = rest.prefix(65_536).range(of: closing, options: .caseInsensitive) else {
            // Sidebar and pin previews can be truncated mid-envelope.
            if rest.drop(while: \.isWhitespace).first == "{" { return Self(body: "", sessionID: nil, items: []) }
            return nil
        }
        let body = String(rest[end.upperBound...].drop(while: \.isWhitespace))
        let value = try? JSONDecoder().decode(Envelope.self, from: Data(rest[..<end.lowerBound].utf8))
        guard let value, value.protocolVersion == 1, !value.sid.isEmpty else {
            // The desktop also suppresses reserved framing even if a future
            // envelope version or invalid payload can't be interpreted.
            return Self(body: body, sessionID: nil, items: [])
        }
        var seen: Set<String> = []
        let items = value.artifacts.prefix(32).filter {
            !$0.id.isEmpty && $0.id.utf8.count < 512 && !($0.id.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
                && seen.insert($0.id).inserted
        }
        return Self(body: body, sessionID: value.sid, items: items)
    }

    /// Match the desktop's explicit reference manifest. It contains only
    /// verified metadata, not file content. Escape reserved framing in JSON
    /// strings so a server-provided title cannot prematurely close the envelope.
    static func explicitContext(session: String, ids: [String], available: [ComposerArtifact]) throws -> String {
        struct Reference: Encodable {
            let id: String
            let title: String?
            let type: String
            let path: String
            let revision: String
            let source = "explicit-mention"
        }
        struct Payload: Encodable {
            let protocolVersion = 1
            let sid: String
            let artifacts: [Reference]
            enum CodingKeys: String, CodingKey { case protocolVersion = "protocol", sid, artifacts }
        }
        guard !session.isEmpty, !ids.isEmpty, ids.count <= 32 else { throw ComposerMentionError.unknownArtifact }
        var references: [Reference] = []
        for id in ids {
            let matching = available.filter { $0.id == id }
            guard matching.count == 1, let item = matching.first, item.mentionMetadataValid,
                  let type = item.type, let path = item.path, let revision = item.revision
            else { throw ComposerMentionError.unknownArtifact }
            references.append(.init(id: id, title: item.title, type: type, path: path, revision: revision))
        }
        let encoded = try JSONEncoder().encode(Payload(sid: session, artifacts: references))
        guard encoded.count <= 60_000, let json = String(data: encoded, encoding: .utf8) else {
            throw ComposerMentionError.unknownArtifact
        }
        let safe = json.replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
        return "<tm-artifact-context>\n" + safe + "\n</tm-artifact-context>\n"
    }

    /// Editing a queued or failed message should restore editable @ tokens,
    /// not the transport-only envelope. An unrecognized/foreign frame remains
    /// untouched; do not silently invent references.
    static func editableBody(_ text: String, session: String) -> String {
        guard let reference = parse(text), reference.sessionID == session, !reference.items.isEmpty,
              reference.items.allSatisfy({ item in
                  !item.id.isEmpty && item.id != "." && item.id != ".." &&
                    item.id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                        (97...122).contains($0) || [46, 95, 45].contains($0) })
              }) else { return text }
        let tokens = reference.items.map { "@[artifact:\($0.id)]" }.joined(separator: " ")
        return [reference.body, tokens].filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func plainDisplay(_ text: String) -> String {
        let body = ComposerMode.decode(text).text
        guard let reference = parse(body) else { return body }
        if !reference.body.isEmpty { return reference.body }
        return reference.items.isEmpty ? "Artifact reference" : reference.items.map(\.label).joined(separator: ", ")
    }
}
