import Foundation

/// Maps a single temporary WebKit origin to the exact user's selected
/// artifact service. The original network target is never used by WebKit's
/// networking process. Only plugin paths remain available.
struct ScopedArtifactRoute {
    static let scheme = "tmartifact"
    let root: URL
    let host: String
    let mount: String

    init?(viewer: URL, host: String = UUID().uuidString.lowercased() + ".invalid") {
        guard let parts = URLComponents(url: viewer, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.host != nil, parts.user == nil, parts.password == nil,
              parts.percentEncodedPath.hasSuffix("/plugins/artifacts/") else { return nil }
        self.root = viewer
        self.host = host
        self.mount = parts.percentEncodedPath
    }

    var viewerURL: URL? {
        guard var parts = URLComponents(url: root, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = Self.scheme
        parts.host = host
        parts.port = nil
        return parts.url
    }

    func isViewerPage(_ local: URL) -> Bool {
        guard let actual = URLComponents(url: local, resolvingAgainstBaseURL: false),
              let viewer = viewerURL,
              let expected = URLComponents(url: viewer, resolvingAgainstBaseURL: false),
              actual.scheme == expected.scheme, actual.host == expected.host,
              actual.port == expected.port, actual.user == nil, actual.password == nil else { return false }
        return actual.percentEncodedPath == expected.percentEncodedPath && actual.queryItems == expected.queryItems
    }

    func upstream(_ local: URL) -> URL? {
        guard let from = URLComponents(url: local, resolvingAgainstBaseURL: false),
              from.scheme == Self.scheme, from.host == host, from.port == nil,
              from.user == nil, from.password == nil,
              from.percentEncodedPath.hasPrefix(mount),
              var decoded = from.percentEncodedPath.removingPercentEncoding else { return nil }
        // Reject encoded separators, dot segments and nested escapes, even
        // if an upstream reverse proxy normalizes them a second time.
        for _ in 0..<3 {
            if decoded.contains("\\") || decoded.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == "." || $0 == ".." }) { return nil }
            if let again = decoded.removingPercentEncoding, again != decoded { decoded = again }
            else { break }
        }
        guard decoded.range(of: "%[0-9a-fA-F]{2}", options: .regularExpression) == nil,
              !decoded.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let original = URLComponents(url: root, resolvingAgainstBaseURL: false),
              var to = URLComponents(url: root, resolvingAgainstBaseURL: false) else { return nil }
        to.percentEncodedPath = from.percentEncodedPath
        to.percentEncodedQuery = from.percentEncodedQuery
        to.fragment = nil
        guard to.scheme == original.scheme, to.host == original.host, to.port == original.port else { return nil }
        return to.url
    }
}
