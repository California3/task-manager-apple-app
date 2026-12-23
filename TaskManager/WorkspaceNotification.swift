import Foundation

struct WorkspaceNotification: Decodable, Identifiable, Hashable {
    let id: Int
    let ts: Double
    let event: String
    let heading: String
    let body: String?
    let bark: Int?
    let webhook: Int?
    var link: String? = nil

    var date: Date { Date(timeIntervalSince1970: ts) }
    var title: String { heading.isEmpty ? "Untitled notification" : heading }
    var kind: String { event.replacingOccurrences(of: "_", with: " ").capitalized }

    /// The history contains the same link as the outbound Webhook payload.
    func destination(base: URL) -> WorkspaceNotificationDestination? {
        guard let link else { return nil }
        return WorkspaceServerLink.destination(link, base: base,
            allowSessionAlias: ["session_done", "claude-awaiting-user", "claude-session-exit"].contains(event))
    }
}

/// Only the Task Manager service's own loopback port is a server alias.
/// Never rewrite arbitrary local ports or external hosts. Keep the saved
/// scheme, port and reverse-proxy mount, and never attach credentials to URLs.
enum WorkspaceServerLink {
    static func resolve(_ raw: String, base: URL) -> URL? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 8_192,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !value.hasPrefix("//"), !value.contains("\\") else { return nil }
        // Some notification producers omit the scheme.
        if value.range(of: #"^(?i:127\.0\.0\.1|localhost|\[::1\]):7729(?:[/?#]|$)"#, options: .regularExpression) != nil {
            value = "http://" + value
        }
        guard var directory = URLComponents(url: base, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(directory.scheme?.lowercased() ?? ""),
              directory.host != nil, directory.user == nil, directory.password == nil,
              directory.query == nil, directory.fragment == nil else { return nil }
        if !directory.percentEncodedPath.hasSuffix("/") { directory.percentEncodedPath += "/" }
        guard let directoryURL = directory.url,
              let url = URL(string: value, relativeTo: directoryURL)?.absoluteURL,
              let source = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(source.scheme?.lowercased() ?? ""),
              source.host != nil, source.user == nil, source.password == nil else { return nil }
        guard isLoopbackAlias(url) else { return url }
        let path = source.percentEncodedPath
        let lower = path.lowercased()
        guard !lower.contains("%2f"), !lower.contains("%5c"), !lower.contains("%25"),
              let decoded = path.removingPercentEncoding,
              !decoded.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !decoded.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        // The service link is root relative. Append its path exactly once to
        // this device's saved proxy mount (including Executor Lock).
        let mount = String(directory.percentEncodedPath.dropLast())
        let sameOrigin = source.scheme?.lowercased() == directory.scheme?.lowercased()
            && source.host?.lowercased() == directory.host?.lowercased() && source.port == directory.port
        let alreadyMounted = sameOrigin && !mount.isEmpty && (path == mount || path.hasPrefix(mount + "/"))
        directory.percentEncodedPath = alreadyMounted ? path : mount + (path.isEmpty ? "/" : path)
        directory.percentEncodedQuery = source.percentEncodedQuery
        directory.percentEncodedFragment = source.percentEncodedFragment
        return directory.url
    }

    static func isLoopbackAlias(_ url: URL) -> Bool {
        guard let u = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
              u.port == 7729, u.user == nil, u.password == nil,
              let host = u.host?.lowercased() else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    static func destination(_ raw: String, base: URL, allowSessionAlias: Bool = false) -> WorkspaceNotificationDestination? {
        guard let url = resolve(raw, base: base),
              let u = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let b = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let sameOrigin = u.scheme?.lowercased() == b.scheme?.lowercased()
            && u.host?.lowercased() == b.host?.lowercased()
            && (u.port ?? (u.scheme == "https" ? 443 : 80)) == (b.port ?? (b.scheme == "https" ? 443 : 80))
        let root = u.path.isEmpty || u.path == "/"
        let mount = u.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            == b.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        // The backend emits absolute root links from its last observed Web
        // origin, which may be different from this device's saved address.
        // Only its known session events may resolve that alias locally.
        let sessionAlias = root && allowSessionAlias
        if u.query == nil, ((sameOrigin && (root || mount)) || sessionAlias),
           let fragment = u.percentEncodedFragment,
           let parser = URLComponents(string: "?" + fragment), parser.fragment == nil {
            let pairs = parser.queryItems ?? []
            let names = pairs.map(\.name)
            if Set(names).count == names.count {
                func value(_ key: String) -> String? {
                    guard let id = pairs.first(where: { $0.name == key })?.value,
                          !id.isEmpty, id.utf8.count <= 512,
                          !id.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                          !id.contains("/"), !id.contains("\\"), id != ".", id != ".." else { return nil }
                    return id
                }
                if value("tab") == "claudes",
                   Set(names).isSubset(of: ["tab", "claude", "sid", "event"]),
                   !(names.contains("claude") && names.contains("sid")),
                   let sid = value("claude") ?? value("sid"),
                   !names.contains("event") || value("event") != nil {
                    return .session(sid, event: value("event"))
                }
                if sameOrigin, value("tab") == "tasks", Set(names) == ["tab", "task"],
                   let id = value("task") { return .task(id) }
                if sameOrigin, value("tab") == "wiki", Set(names) == ["tab", "page"],
                   let id = value("page") { return .wiki(id) }
            }
        }
        return .web(url)
    }
}

enum WorkspaceNotificationDestination: Hashable {
    case session(String, event: String?)
    case task(String)
    case wiki(String)
    case web(URL)
}

struct WorkspaceNotificationNavigation: Equatable {
    let id = UUID()
    let destination: WorkspaceNotificationDestination
}

/// Tracks only notifications arriving during a foreground observation period.
/// The first successful snapshot is a silent baseline, even if it contains
/// unread historical rows. ID dedup also handles cache replays and reorderings.
struct WorkspaceNotificationArrivals {
    private var observed = false
    private var seen: [Int: Double] = [:]
    private var newest: Double?
    private let startedAt: Double

    init(startedAt: Date = Date()) {
        self.startedAt = startedAt.timeIntervalSince1970
    }

    mutating func receive(_ snapshot: [WorkspaceNotification], now: Date = Date()) -> [WorkspaceNotification] {
        let rows = snapshot.filter { $0.ts.isFinite && $0.ts > 0 }
            .sorted { ($0.ts, $0.id) < ($1.ts, $1.id) }
        // A delayed Bridge snapshot, dropped response, or out-of-order poll
        // must not resurrect stale rows. A short grace also tolerates small
        // clock differences and ordinary asynchronous Bridge publication.
        let cutoff = max(startedAt - 30, now.timeIntervalSince1970 - 180, (newest ?? 0) - 10)
        var fresh: [WorkspaceNotification] = []
        for item in rows {
            if observed, seen[item.id] == nil, item.ts >= cutoff {
                fresh.append(item)
            }
            if seen[item.id] == nil { seen[item.id] = item.ts }
            newest = max(newest ?? item.ts, item.ts)
        }
        observed = true
        // Keep a bounded, recent receipt ledger. Older removed entries are
        // also excluded by the freshness boundary.
        if seen.count > 8_192 {
            seen = Dictionary(uniqueKeysWithValues: seen.sorted { $0.value > $1.value }
                .prefix(8_192).map { ($0.key, $0.value) })
        }
        return fresh
    }
}
