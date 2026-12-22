import Foundation
import Network

enum ServerRoute: String, Codable, CaseIterable {
    case direct
    case tailscale
    case executorLock
    case httpProxy
    case socks5

    var title: String {
        switch self {
        case .direct: "Direct"
        case .tailscale: "Built-in Tailscale"
        case .executorLock: "Executor Lock"
        case .httpProxy: "HTTP CONNECT proxy"
        case .socks5: "SOCKS5 proxy"
        }
    }

    var isProxy: Bool { self == .httpProxy || self == .socks5 }
}

enum ServerRouteError: LocalizedError {
    case unavailable, notReady, invalidRouteData, proxyUnavailable, invalidProxy

    var errorDescription: String? {
        switch self {
        case .unavailable: "Built-in Tailscale is not available in this build."
        case .notReady: "Connect to Tailscale before connecting to this server."
        case .invalidRouteData: "The saved server route couldn’t be read. No connection was attempted."
        case .proxyUnavailable: "The configured connection is unavailable. No direct connection was attempted."
        case .invalidProxy: "Enter a proxy hostname or IP address, a valid port, and a username if a password is required."
        }
    }
}

/// Only an old installation with no route record is implicitly direct. An
/// invalid or unknown saved route isn't a reason to send a server credential
/// over a different network.
struct ServerRouteBook {
    static let key = "taskManagerServerRouteBook.v1"
    private var entries: [String: ServerRoute]
    private var proxies: [String: ServerProxySettings] = [:]
    private struct Stored: Codable {
        var routes: [String: ServerRoute]
        var proxies: [String: ServerProxySettings]
    }

    init(data: Data?) throws {
        if let data {
            if let stored = try? JSONDecoder().decode(Stored.self, from: data) {
                entries = stored.routes
                proxies = stored.proxies
            } else {
                do { entries = try JSONDecoder().decode([String: ServerRoute].self, from: data) }
                catch { throw ServerRouteError.invalidRouteData }
            }
        } else { entries = [:] }
    }

    func savedRoute(for server: URL) -> ServerRoute? { entries[server.absoluteString] }
    func route(for server: URL) -> ServerRoute { savedRoute(for: server) ?? .direct }

    func proxy(for server: URL) -> ServerProxySettings? { proxies[server.absoluteString] }

    mutating func save(_ route: ServerRoute, for server: URL, proxy: ServerProxySettings? = nil) {
        entries[server.absoluteString] = route
        proxies[server.absoluteString] = route.isProxy ? proxy : nil
    }
    func encoded() throws -> Data { try JSONEncoder().encode(Stored(routes: entries, proxies: proxies)) }

    static func load(defaults: UserDefaults = .standard) throws -> Self {
        let stored = defaults.object(forKey: key)
        guard stored == nil || stored is Data else { throw ServerRouteError.invalidRouteData }
        return try Self(data: stored as? Data)
    }
}

struct TailnetStatus: Decodable {
    let BackendState: String
    let AuthURL: String?

    /// Only the official user-facing login URL, not the control plane,
    /// arbitrary custom login hosts, or URLs with embedded credentials.
    var browserLoginURL: URL? {
        guard BackendState == "NeedsLogin", let AuthURL,
              let url = URL(string: AuthURL),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host?.lowercased() == "login.tailscale.com",
              parts.port == nil || parts.port == 443, parts.user == nil, parts.password == nil,
              parts.path.hasPrefix("/a/"), parts.path.count > 3 else { return nil }
        return url
    }
}

struct PinnedServerClientSelection {
    /// Choose exactly one transport. The scoped branch intentionally has no
    /// fallback even when the framework is absent or readiness fails.
    static func make<Client>(route: ServerRoute,
                             direct: () -> Client, tailscale: () async throws -> Client,
                             proxy: () throws -> Client,
                             executorLock: () async throws -> Client = { throw ServerRouteError.notReady }) async throws -> Client {
        switch route {
        case .direct: return direct()
        case .tailscale: return try await tailscale()
        case .executorLock: return try await executorLock()
        case .httpProxy, .socks5: return try proxy()
        }
    }
}


/// The password is deliberately excluded from the profile document.
struct ServerProxySettings: Codable, Equatable {
    var host: String
    var port: String
    var username: String

    func tunnel(route: ServerRoute, password: String) throws -> ServerProxyTunnel {
        let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let portText = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard route.isProxy, !address.isEmpty,
              !address.contains(where: { $0.isWhitespace || "/@?#".contains($0) }),
              let number = UInt16(portText), number != 0,
              let endpointPort = NWEndpoint.Port(rawValue: number),
              password.isEmpty || !username.isEmpty else { throw ServerRouteError.invalidProxy }
        // Accept IPv6 literals with or without brackets, but not host:port.
        let bare = address.hasPrefix("[") && address.hasSuffix("]") ? String(address.dropFirst().dropLast()) : address
        guard !bare.isEmpty, !bare.contains("[") && !bare.contains("]"),
              !bare.contains(":") || IPv6Address(bare) != nil else { throw ServerRouteError.invalidProxy }
        if route == .socks5, (username.utf8.count > 255 || password.utf8.count > 255) { throw ServerRouteError.invalidProxy }
        if route == .httpProxy, username.contains(":") { throw ServerRouteError.invalidProxy }
        return ServerProxyTunnel(kind: route, host: bare, port: endpointPort, username: username, password: password)
    }

    func configuration(route: ServerRoute, password: String) throws -> ProxyConfiguration {
        try tunnel(route: route, password: password).configuration
    }
}

/// Runtime-only transport parameters. Never encode or print credentials.
struct ServerProxyTunnel: Sendable {
    let kind: ServerRoute
    let host: String
    let port: NWEndpoint.Port
    let username: String
    let password: String

    var endpoint: NWEndpoint { .hostPort(host: NWEndpoint.Host(host), port: port) }
    var configuration: ProxyConfiguration {
        var result = kind == .httpProxy ? ProxyConfiguration(httpCONNECTProxy: endpoint) : ProxyConfiguration(socksv5Proxy: endpoint)
        if !username.isEmpty { result.applyCredential(username: username, password: password) }
        result.allowFailover = false
        return result
    }
}
