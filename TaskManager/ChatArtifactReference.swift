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

    static func plainDisplay(_ text: String) -> String {
        let body = ComposerMode.decode(text).text
        guard let reference = parse(body) else { return body }
        if !reference.body.isEmpty { return reference.body }
        return reference.items.isEmpty ? "Artifact reference" : reference.items.map(\.label).joined(separator: ", ")
    }
}
