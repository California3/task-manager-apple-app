import Foundation

/// App-native plugin destinations. Register exact plugin identifiers, not
/// display names or untrusted URL substrings. The registry is shared by
/// the Plugins launcher, notifications, Markdown and linked web pages.
enum NativePluginDestination: Equatable {
    case notebook(noteID: String?)
    case sentinelProbe(probeID: String?)
    case newAPI
}

/// A browser capability bound to one plugin or one known built-in UI.
/// Browser URLs contain no native server credentials or host information.
struct ScopedPluginRoute: Identifiable {
    let id = UUID()
    let title: String
    let base: URL
    let scope: String
    let builtin: Bool
    private let prefix: String
    private let host: String
    private var initialPath: String?
    private var initialQuery: String?
    private var initialFragment: String?
    static let scheme = "tmplugin"
    private static let builtinAPIs: [String: [String]] = [
        "easy-setup": ["/api/easy-setup", "/api/settings"],
        "doctor": ["/api/doctor"], "spends": ["/api/spends"],
        "reports": ["/api/reports"], "crontab": ["/api/crontab"],
        "release": ["/api/release", "/api/update/download"]
    ]

    init?(base: URL, title: String, pluginID: String? = nil, builtinURL: String? = nil) {
        guard let b = URLComponents(url: base, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(b.scheme?.lowercased() ?? ""), b.host != nil,
              b.user == nil, b.password == nil, b.query == nil, b.fragment == nil,
              Self.safePath(b.percentEncodedPath) else { return nil }
        let key = builtinURL.map { String($0.dropFirst(2)) }
        if let key, builtinURL?.hasPrefix("./") == true, Self.builtinAPIs[key] != nil {
            scope = "/" + key; builtin = true
        } else if let pluginID, pluginID.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil {
            scope = "/plugins/" + pluginID; builtin = false
        } else { return nil }
        self.base = base; self.title = title
        prefix = b.percentEncodedPath == "/" ? "" : String(b.percentEncodedPath.dropLast(b.percentEncodedPath.hasSuffix("/") ? 1 : 0))
        host = "plugin-" + UUID().uuidString.lowercased() + ".invalid"
    }

    var configurationPluginID: String? {
        guard !builtin, scope.hasPrefix("/plugins/") else { return nil }
        return String(scope.dropFirst("/plugins/".count))
    }

    /// Only UI entry URLs are promoted to native destinations. Plugin API
    /// and asset/download URLs still belong to their scoped resource route.
    var nativeDestination: NativePluginDestination? {
        guard let pluginID = configurationPluginID,
              let parts = URLComponents(url: entry, resolvingAgainstBaseURL: false),
              parts.percentEncodedPath == prefix + scope || parts.percentEncodedPath == prefix + scope + "/" else { return nil }
        func opaqueID(_ value: String?) -> String? {
            guard let value, !value.isEmpty, value.utf8.count <= 512,
                  !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !value.contains("/"), !value.contains("\\"), value != ".", value != ".." else { return nil }
            return value
        }
        func fragmentID(_ key: String) -> String? {
            guard let fragment = parts.percentEncodedFragment,
                  let query = URLComponents(string: "?" + fragment), query.fragment == nil,
                  let items = query.queryItems, items.count == 1, items[0].name == key else { return nil }
            return opaqueID(items[0].value)
        }
        switch pluginID {
        case "notebook":
            return .notebook(noteID: fragmentID("note"))
        case "sentinel-probe":
            return .sentinelProbe(probeID: fragmentID("probe"))
        case "new-api":
            return .newAPI
        default: return nil
        }
    }

    var entry: URL {
        var c = URLComponents(); c.scheme = Self.scheme; c.host = host
        let directory = !builtin || ["/spends", "/reports", "/crontab"].contains(scope)
        c.percentEncodedPath = initialPath ?? (prefix + scope + (directory ? "/" : ""))
        c.percentEncodedQuery = initialQuery
        c.percentEncodedFragment = initialFragment
        return c.url!
    }

    /// Recognize only explicitly configured same-server web links (not arbitrary APIs or hosts).
    static func recognize(_ url: URL, base: URL) -> Self? {
        guard let resolved = WorkspaceServerLink.resolve(url.absoluteString, base: base),
              let u = URLComponents(url: resolved, resolvingAgainstBaseURL: false),
              let b = URLComponents(url: base, resolvingAgainstBaseURL: false),
              u.scheme?.lowercased() == b.scheme?.lowercased(), u.host?.lowercased() == b.host?.lowercased(),
              (u.port ?? (u.scheme == "https" ? 443 : 80)) == (b.port ?? (b.scheme == "https" ? 443 : 80)),
              u.user == nil, u.password == nil, safePath(u.percentEncodedPath) else { return nil }
        let basePath = b.percentEncodedPath == "/" ? "" : String(b.percentEncodedPath.dropLast(b.percentEncodedPath.hasSuffix("/") ? 1 : 0))
        guard u.percentEncodedPath.hasPrefix(basePath + "/") else { return nil }
        let relative = String(u.percentEncodedPath.dropFirst(basePath.count))
        let components = relative.split(separator: "/")
        var route: Self?
        if components.count >= 2, components[0] == "plugins" {
            let id = String(components[1])
            route = .init(base: base, title: id, pluginID: id)
        } else if let first = components.first, builtinAPIs[String(first)] != nil {
            route = .init(base: base, title: String(first).capitalized, builtinURL: "./" + first)
        }
        guard var result = route else { return nil }
        let path = relative == result.scope && (!result.builtin || ["/spends", "/reports", "/crontab"].contains(result.scope))
            ? u.percentEncodedPath + "/" : u.percentEncodedPath
        result.initialPath = path; result.initialQuery = u.percentEncodedQuery
        result.initialFragment = u.percentEncodedFragment
        guard result.upstream(result.entry, method: "GET") != nil else { return nil }
        return result
    }

    func upstream(_ local: URL, method: String) -> URL? {
        guard let c = URLComponents(url: local, resolvingAgainstBaseURL: true),
              c.scheme?.lowercased() == Self.scheme, c.host == host,
              c.user == nil, c.password == nil, c.port == nil, Self.safePath(c.percentEncodedPath) else { return nil }
        let path = c.percentEncodedPath
        let relative = !prefix.isEmpty && path.hasPrefix(prefix + "/") ? String(path.dropFirst(prefix.count)) : path
        let read = ["GET", "HEAD"].contains(method)
        guard read || ["POST", "PUT", "PATCH", "DELETE"].contains(method) else { return nil }
        let scoped = Self.beneath(relative, scope)
        let staticResource = read && (Self.beneath(relative, "/static") || relative == "/favicon.ico")
        let builtInAPI = builtin && (Self.builtinAPIs[String(scope.dropFirst())] ?? []).contains { Self.beneath(relative, $0) }
        guard scoped || staticResource || builtInAPI else { return nil }
        guard var result = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        result.percentEncodedPath = prefix + relative; result.percentEncodedQuery = c.percentEncodedQuery; result.fragment = nil
        return result.url
    }

    /// The Web desktop uses the same short-lived settings token only for
    /// these verified plugin admin surfaces. Unknown plugins cannot ask the
    /// native bridge to authenticate their requests.
    var supportsAdminAuthentication: Bool {
        ["/easy-setup", "/plugins/ai-gateway", "/plugins/new-api", "/plugins/community",
         "/plugins/codex-cli-runner", "/plugins/cursor-runner", "/plugins/omp-runner",
         "/plugins/pi-runner"].contains(scope)
    }

    static let managedAdminMarker = "taskmanager-native-admin-session"

    func allowsSettingsToken(_ local: URL, method: String) -> Bool {
        guard supportsAdminAuthentication, let upstream = upstream(local, method: method),
              let parts = URLComponents(url: upstream, resolvingAgainstBaseURL: false) else { return false }
        let path = String(parts.percentEncodedPath.dropFirst(prefix.count))
        let read = ["GET", "HEAD"].contains(method)
        if scope == "/easy-setup" {
            if path == "/api/easy-setup/probe-model" { return method == "POST" }
            return ["/api/settings", "/api/settings/claude", "/api/settings/codex",
                    "/api/settings/lock"].contains(path) && (read || method == "PUT")
        }
        let relative = String(path.dropFirst(scope.count))
        switch scope {
        case "/plugins/ai-gateway":
            return relative != "/api/admin/bootstrap" && Self.beneath(relative, "/api/admin")
        case "/plugins/new-api":
            // Unlike AI Gateway, New API protects even bootstrap.
            return Self.beneath(relative, "/api/admin")
        case "/plugins/community":
            return relative == "/api/self" && read ||
                Self.beneath(relative, "/api/peers") || Self.beneath(relative, "/api/conversations")
        case "/plugins/codex-cli-runner":
            return relative == "/api/config" && (read || method == "PUT")
        case "/plugins/cursor-runner", "/plugins/omp-runner":
            return relative == "/api/config" && (read || method == "PUT") ||
                relative == "/api/models" && read
        case "/plugins/pi-runner":
            return relative == "/api/config" && (read || method == "PUT") ||
                relative == "/api/models" && read ||
                relative == "/api/providers" && method == "PUT" ||
                relative == "/api/providers/fetch-models" && method == "POST"
        default: return false
        }
    }

    /// Codex CLI's legacy GET helper cannot carry an admin header.
    func needsNativeTokenWithoutMarker(_ local: URL, method: String) -> Bool {
        scope == "/plugins/codex-cli-runner" && method == "GET" &&
            allowsSettingsToken(local, method: method)
    }

    /// An explicitly tapped link can lead from one isolated plugin origin
    /// to another *native* plugin page. This grants no HTTP access to that
    /// other plugin from the original WebView.
    func nativeLinkedURL(_ url: URL) -> URL? {
        let candidate: URL
        if let local = URLComponents(url: url, resolvingAgainstBaseURL: false),
           local.scheme == Self.scheme, local.host == host {
            guard local.user == nil, local.password == nil, local.port == nil,
                  Self.safePath(local.percentEncodedPath),
                  var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
            let path = local.percentEncodedPath
            let relative = !prefix.isEmpty && path.hasPrefix(prefix + "/") ? String(path.dropFirst(prefix.count)) : path
            guard relative.hasPrefix("/plugins/") else { return nil }
            parts.percentEncodedPath = prefix + relative
            parts.percentEncodedQuery = local.percentEncodedQuery
            parts.percentEncodedFragment = local.percentEncodedFragment
            guard let resolved = parts.url else { return nil }
            candidate = resolved
        } else { candidate = url }
        guard let target = Self.recognize(candidate, base: base), target.nativeDestination != nil else { return nil }
        return candidate
    }

    /// Translate an explicitly tapped absolute service link to this view's
    /// isolated origin. Reject links outside the already granted plugin scope.
    func localLoopbackLink(_ url: URL) -> URL? {
        guard WorkspaceServerLink.isLoopbackAlias(url),
              let resolved = WorkspaceServerLink.resolve(url.absoluteString, base: base),
              let target = Self.recognize(resolved, base: base), target.scope == scope,
              var local = URLComponents(url: target.entry, resolvingAgainstBaseURL: false) else { return nil }
        local.host = host
        guard let result = local.url, upstream(result, method: "GET") != nil else { return nil }
        return result
    }

    func isExternal(_ url: URL) -> Bool {
        guard !WorkspaceServerLink.isLoopbackAlias(url) else { return false }
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false), let b = URLComponents(url: base, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(c.scheme?.lowercased() ?? ""), let host = c.host,
              c.user == nil, c.password == nil else { return false }
        // Same server HTTP links must not bypass the configured route.
        return host.lowercased() != b.host?.lowercased()
    }
    private static func beneath(_ path: String, _ root: String) -> Bool { path == root || path.hasPrefix(root + "/") }
    private static func safePath(_ path: String) -> Bool {
        let lower = path.lowercased()
        guard !lower.contains("%2f"), !lower.contains("%5c"), !lower.contains("%25"), !path.contains("\\"),
              let decoded = path.removingPercentEncoding, !decoded.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return false }
        return !decoded.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == "." || $0 == ".." }
    }
}
