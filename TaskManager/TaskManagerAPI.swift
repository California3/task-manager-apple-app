import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif
#if canImport(Network)
import Network
#endif

/// A transient replay of currently pending server events. No transcript-only
/// tool may be treated as a live request, and this value is never persisted
/// in the ordinary Bridge presentation cache.
struct BridgeInteractionFrames: Codable, Sendable {
    let frames: [Data]
    var permissions: [ChatPermissionRequest] {
        frames.compactMap { try? JSONDecoder().decode(ChatPermissionRequest.self, from: $0) }
    }
    var questions: [RunnerQuestion] {
        frames.compactMap { try? JSONDecoder().decode(RunnerQuestion.self, from: $0) }
    }
}

struct BridgeInteractionSelection: Codable, Sendable {
    let runner: String
    let kind: String
    let id: String
    var tool: String? = nil
    var behavior: String? = nil
    var mode: String? = nil
    var content: String? = nil
    var value: String? = nil
    var confirmed: Bool? = nil
    var cancelled: Bool? = nil
}

#if canImport(Darwin)
private actor BridgeInteractionCollector {
    private var events: [String: Data] = [:]
    func accept(_ line: String) {
        guard line.hasPrefix("data:"), line.utf8.count <= 96 * 1024 else { return }
        let data = Data(line.dropFirst(5).utf8)
        guard let frame = try? JSONDecoder().decode(ChatFrame.self, from: data) else { return }
        switch frame.type {
        case "sdk_permission_request":
            if let request = try? JSONDecoder().decode(ChatPermissionRequest.self, from: data),
               !request.id.isEmpty, !request.tool.isEmpty, events.count < 16 {
                events["permission:" + request.id] = data
            }
        case "runner_ui_request":
            if let question = try? JSONDecoder().decode(RunnerQuestion.self, from: data),
               !question.id.isEmpty, events.count < 16 {
                events["runner:" + question.id] = data
            }
        case "jsonl":
            for result in (frame.events ?? []).flatMap(\.toolResults) {
                events["permission:" + result.callID] = nil
            }
        case "exit", "sdk_turn_done": events.removeAll()
        case "sdk_busy":
            if frame.busy == false { events.removeAll() }
        default: break
        }
    }
    func snapshot() -> BridgeInteractionFrames {
        var bytes = 0
        let frames = events.sorted { $0.key < $1.key }.compactMap { pair -> Data? in
            guard bytes + pair.value.count <= 128 * 1024 else { return nil }
            bytes += pair.value.count
            return pair.value
        }
        return .init(frames: frames)
    }
}
#endif

struct WorkItem: Identifiable {
    enum Kind: String, CaseIterable, Identifiable {
        case tasks, todos

        var id: Self { self }
        var title: String { self == .tasks ? "Tasks" : "Todos" }
        var icon: String { self == .tasks ? "waveform.path" : "checklist" }
    }

    struct ID: Hashable {
        let kind: Kind
        let value: String
    }

    let id: ID
    let title: String
    let status: String
    let updated: Date
    var message: String?
    var progress: Double?
    var category: String?
    var brief: String?
    var plan: String?
    var priority: Int?
    var archived: Bool? = nil
    var todoWorkspacePath: String? = nil
    var todoModelOverrides: [String: String]? = nil

    var statusLabel: String {
        status.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

struct TaskLog: Decodable, Identifiable {
    let id: Int
    let ts: Date
    let level: String
    let content: String
}

enum TaskFeedbackAction: String, Encodable, CaseIterable, Hashable {
    case pause, resume, retry, cancel, note

    var title: String {
        switch self {
        case .pause: "Pause"
        case .resume: "Resume"
        case .retry: "Retry"
        case .cancel: "Request cancellation"
        case .note: "Send note"
        }
    }

    var symbol: String {
        switch self {
        case .pause: "pause"
        case .resume: "play"
        case .retry: "arrow.clockwise"
        case .cancel: "stop.circle"
        case .note: "text.bubble"
        }
    }

    func isAvailable(for status: String) -> Bool {
        let terminal = ["success", "done", "completed", "failed", "error", "cancelled", "canceled", "skipped", "archived"]
        switch self {
        case .pause: return ["running", "working"].contains(status)
        case .resume: return status == "paused"
        case .retry: return ["failed", "error", "cancelled", "canceled"].contains(status)
        case .cancel: return !terminal.contains(status)
        case .note: return true
        }
    }
}

struct TaskFeedbackRecord: Decodable, Identifiable {
    let id: Int
    let taskId: String
    let action: String
    let note: String?
    let createdAt: Date
    let ackedAt: Date?
}

struct TodoDraft: Encodable {
    var title = ""
    var body = ""
    var priority = 0
}

struct TodoPatch: Encodable {
    let title: String?
    let body: String?
    let priority: Int?

    init(previous: TodoDraft, draft: TodoDraft) {
        title = previous.title == draft.title ? nil : draft.title
        body = previous.body == draft.body ? nil : draft.body
        priority = previous.priority == draft.priority ? nil : draft.priority
    }

    var hasChanges: Bool { title != nil || body != nil || priority != nil }
}

struct TodoQuestion: Decodable, Identifiable {
    let id: Int
    let todoId: String
    let question: String
    let answer: String?
    let status: String
    let createdAt: Date
    let answeredAt: Date?

    var pending: Bool { ["pending", "answering", "deferred"].contains(status) }

    var displayStatus: String {
        switch status {
        case "pending": "Queued"
        case "answering": "Answering"
        case "deferred": "Waiting for more information"
        case "answered": "Answered"
        case "failed": "Answer failed"
        default: "Status unavailable"
        }
    }
}

/// A Task Manager gateway URL, not an HTTP CONNECT proxy. The gateway
/// endpoint is derived solely from the user-entered, canonical URL.
struct ExecutorProxyAddress: Equatable {
    let target: URL
    let gateway: URL
    let streamBase: URL

    init?(_ url: URL) {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme ?? ""), parts.host != nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        let path = parts.percentEncodedPath
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.first == "", segments.count >= 5,
              segments[segments.count - 4] == "api", segments[segments.count - 3] == "proxy",
              UUID(uuidString: String(segments[segments.count - 2])) != nil,
              let port = UInt16(segments.last ?? ""), port > 0,
              segments.dropFirst().allSatisfy({ segment in
                  !segment.isEmpty && segment != "." && segment != ".." &&
                  segment.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.~")).contains($0) }
              }) else { return nil }
        let prefix = segments.dropLast(4).joined(separator: "/")
        parts.percentEncodedPath = prefix
        guard let gateway = parts.url else { return nil }
        parts.percentEncodedPath = prefix + "/api/sse-proxy/" + segments.suffix(2).joined(separator: "/")
        guard let streamBase = parts.url else { return nil }
        self.target = url
        self.gateway = gateway
        self.streamBase = streamBase
    }

    func contains(_ url: URL, streaming: Bool) -> Bool {
        let base = streaming ? streamBase : target
        guard TaskManagerAPI.sameOrigin(base, url),
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              let mount = URLComponents(url: base, resolvingAgainstBaseURL: false)?.percentEncodedPath else { return false }
        return path.hasPrefix(mount + "/")
    }
}

// Runtime-only receipt. Never put the gateway token in a URL, a share link,
// WebKit storage, or UserDefaults.
struct ExecutorProxyAuthorization {
    let address: ExecutorProxyAddress
    let gatewayAccessToken: String
    let tabToken: String

    func authorize(_ request: inout URLRequest, targetToken: String, streaming: Bool) -> Bool {
        guard let url = request.url, address.contains(url, streaming: streaming),
              [gatewayAccessToken, tabToken, targetToken].allSatisfy({ !$0.contains("\r") && !$0.contains("\n") })
        else { return false }
        request.setValue(gatewayAccessToken.isEmpty ? nil : "Bearer " + gatewayAccessToken, forHTTPHeaderField: "Authorization")
        request.setValue(tabToken, forHTTPHeaderField: "X-Tab-Token")
        // SSE gateway forwards only path and Accept to the target's loopback.
        // Its read endpoints do not require the target TM_TOKEN.
        request.setValue(streaming || targetToken.isEmpty ? nil : "Bearer " + targetToken, forHTTPHeaderField: "X-Proxy-Auth")
        return true
    }
}

/// Elevated authentication is distinct from Panel bearer authentication
/// and the connection's Executor Lock gateway password. Never add it to
/// ordinary API requests or URLs.
struct ServerPrivilegedCredentials: Equatable {
    var adminKey = ""
    var executorsPassword = ""
}

actor ServerPrivilegeSession {
    private var settingsToken: String?
    private var attempt: Task<String, Error>?
    private var attempted = false
    private var generation = UUID()

    func settings(using key: String, unlock: @escaping @Sendable (String) async throws -> String) async throws -> String? {
        if let settingsToken { return settingsToken }
        if let attempt {
            let current = generation
            let token = try await attempt.value
            guard current == generation else { throw CancellationError() }
            return token
        }
        guard !key.isEmpty, !attempted else { return nil }
        attempted = true
        let current = generation
        let task = Task { try await unlock(key) }
        attempt = task
        defer { if current == generation { attempt = nil } }
        let token = try await task.value
        guard current == generation else { throw CancellationError() }
        settingsToken = token
        return token
    }

    func hasSettingsToken() -> Bool { settingsToken != nil }

    func reset() {
        generation = UUID()
        attempt?.cancel()
        attempt = nil
        attempted = false
        settingsToken = nil
    }

    func installSettingsToken(_ token: String) {
        guard !token.isEmpty else { return }
        reset()
        settingsToken = token
    }

    func forgetSettingsToken(_ token: String) {
        guard token == settingsToken else { return }
        settingsToken = nil
        attempted = false // Re-authorize on the next explicit operation, never replay a write.
    }
}

extension Notification.Name {
    static let bridgeReadCacheUpdated = Notification.Name("TaskManager.bridgeReadCacheUpdated")
}

/// Read-only, session-scoped metrics. Counters and timing only, with no
/// credentials, server addresses, message bodies or session identifiers.
struct BridgeClientMetrics: Sendable {
    var memoryHits = 0
    var diskHits = 0
    var cloudHits = 0
    var queuedReads = 0
    var cacheMisses = 0
    var cloudReads = 0
    var cloudBytes = 0
    var cloudRecords = 0
    var reusedChunks = 0
    var readErrors = 0
    var lastFetchMS: Double? = nil
    var lastCacheAgeSeconds: Double? = nil
    var lastUpdated: Date? = nil
    var diskEntries = 0
    var diskBytes = 0
    let startedAt = Date()
    static let empty = BridgeClientMetrics()
}

struct TaskManagerAPI {
    struct ResourceCall {
        let segments: [String]
        let query: [URLQueryItem]
        let method: String?
        let body: Data?
        let contentType: String?
        let headers: [String: String]
        let rawText: Bool
        let timeout: TimeInterval
        let includeToken: Bool
        var bridgePresentationOnly = false

        var httpMethod: String { method ?? (body == nil ? "GET" : "POST") }
    }
    struct DownloadCall {
        let segments: [String]
        let query: [URLQueryItem]
        let headers: [String: String]
        let allowedStatuses: Set<Int>
        let method: String
        let body: Data?
        let destination: URL
    }
    typealias ResourceResult = (status: Int, data: Data, headers: [String: String])
    private var resourceRouter: ((ResourceCall) async throws -> ResourceResult)? = nil
    private var directMutationFence: ((ResourceCall) async throws -> Void)? = nil
    private var routeMode: (() async -> String)? = nil
    private var routePresentationMode: (() async -> String)? = nil
    private var bridgeMetricsProvider: (() async -> BridgeClientMetrics)? = nil
    private var bridgeCacheClearer: (() async -> Void)? = nil
    private(set) var bridgeCacheID: UUID? = nil
    private var normalRouteProbe: (() async -> Bool)? = nil
    private var normalRouteResolver: (() async -> TaskManagerAPI?)? = nil
    private(set) var hasDeferredNormalRoute = false
    private final class ConnectionLease: @unchecked Sendable {
        private let lock = NSLock()
        private var open = true
        var active: Bool { lock.lock(); defer { lock.unlock() }; return open }
        func revoke() { lock.lock(); defer { lock.unlock() }; open = false }
    }
    private var connectionLease: ConnectionLease?
    private var selectionActive: Bool { connectionLease?.active ?? true }
    private(set) var usesExplicitBridge = false
    private var revokeBridgeSelection: (@MainActor () -> Void)? = nil
    private var downloadRouter: ((DownloadCall) async throws -> Void)? = nil

    /// Attach a validated companion transport without changing existing
    /// request construction, normal authentication or direct API calls.
    func withResourceRouter(_ router: @escaping (ResourceCall) async throws -> ResourceResult,
                            mode: @escaping () async -> String,
                            presentationMode: (() async -> String)? = nil,
                            download: ((DownloadCall) async throws -> Void)? = nil,
                            probeNormalRoute: (() async -> Bool)? = nil,
                            deferred: Bool = false,
                            resolveNormalRoute: (() async -> TaskManagerAPI?)? = nil,
                            cacheID: UUID? = nil,
                            bridgeMetrics: (() async -> BridgeClientMetrics)? = nil,
                            clearBridgeCache: (() async -> Void)? = nil) -> Self {
        var copy = self
        copy.resourceRouter = router
        copy.routeMode = mode
        copy.routePresentationMode = presentationMode
        copy.bridgeCacheID = cacheID
        copy.bridgeMetricsProvider = bridgeMetrics
        copy.bridgeCacheClearer = clearBridgeCache
        copy.downloadRouter = download
        copy.normalRouteProbe = probeNormalRoute
        copy.hasDeferredNormalRoute = deferred
        copy.normalRouteResolver = resolveNormalRoute
        return copy
    }

    func asExplicitBridge(revoke: @escaping @MainActor () -> Void) -> Self {
        var copy = self
        copy.usesExplicitBridge = true
        copy.hasDeferredNormalRoute = true
        copy.connectionLease = ConnectionLease()
        copy.revokeBridgeSelection = revoke
        return copy
    }

    func withNormalSelectionLease() -> Self {
        var copy = self
        if copy.connectionLease == nil { copy.connectionLease = ConnectionLease() }
        return copy
    }

    @MainActor func revokeConnectionSelection() {
        connectionLease?.revoke()
        revokeBridgeSelection?()
    }

    func matchesBridgeCacheUpdate(_ notification: Notification, resources: Set<String>) -> Bool {
        guard let bridgeCacheID, notification.object as? UUID == bridgeCacheID,
              let resource = notification.userInfo?["resource"] as? String else { return false }
        return resources.contains(resource)
    }

    /// A direct-only client may retain a local fence for legacy pending
    /// mutations without installing any Bridge transport or cloud polling.
    func withDirectMutationFence(_ fence: @escaping (ResourceCall) async throws -> Void) -> Self {
        var copy = self
        copy.directMutationFence = fence
        return copy
    }

    var hasResourceRouter: Bool { resourceRouter != nil }
    func currentRouteMode() async -> String {
        guard selectionActive else { return "offline" }; return await routeMode?() ?? "connected"
    }
    /// Passive UI hint only; never use to authorize a request or mutation.
    func presentationRouteMode() async -> String {
        guard selectionActive else { return "offline" }
        if let routePresentationMode { return await routePresentationMode() }
        return await currentRouteMode()
    }
    func bridgeMetrics() async -> BridgeClientMetrics? { await bridgeMetricsProvider?() }
    func clearLocalBridgeCache() async { await bridgeCacheClearer?() }
    /// Explicit Retry uses the same authenticated configured path as the
    /// regular recovery probe, even for a deferred Bridge-only presentation.
    /// It does not send a mutation or expose a raw transport.
    func retryNormalRoute() async {
        guard !Task.isCancelled else { return }
        if usesExplicitBridge { try? await checkConnection(); return }
        guard let normalRouteProbe else { return }
        _ = await normalRouteProbe()
    }
    func normalRouteAvailable() async -> Bool {
        // A deferred value has no authenticated raw/web transport. The root
        // replaces it with materializedNormalRoute() before opening WebViews.
        guard selectionActive, !hasDeferredNormalRoute else { return false }
        return await normalRouteProbe?() ?? true
    }
    func materializedNormalRoute() async -> TaskManagerAPI? {
        guard !usesExplicitBridge, hasDeferredNormalRoute, let resolved = await normalRouteResolver?() else { return nil }
        var result = resolved
        result.resourceRouter = resourceRouter
        result.routeMode = routeMode
        result.routePresentationMode = routePresentationMode
        result.bridgeCacheID = bridgeCacheID
        result.bridgeMetricsProvider = bridgeMetricsProvider
        result.bridgeCacheClearer = bridgeCacheClearer
        result.downloadRouter = downloadRouter
        result.normalRouteProbe = normalRouteProbe
        result.normalRouteResolver = nil
        result.hasDeferredNormalRoute = false
        return result
    }

    let baseURL: URL
    let token: String
    private(set) var privilegedCredentials = ServerPrivilegedCredentials()
    private(set) var privilegeSession = ServerPrivilegeSession()
    let transport: URLSession
    let executorProxy: ExecutorProxyAuthorization?
    /// True for real app traffic, including app-scoped proxies; URLProtocol
    /// fixtures keep the injected transport and don't open raw TCP sockets.
    private let usesNativeTransport: Bool
    #if canImport(Network)
    let scopedProxy: ServerProxyTunnel?
    #endif

    init(baseURL: URL, token: String) {
        self.init(baseURL: baseURL, token: token, transport: Self.session)
    }

    init(baseURL: URL, token: String, transport: URLSession) {
        self.baseURL = baseURL
        self.token = token
        self.transport = transport
        self.executorProxy = nil
        self.usesNativeTransport = transport === Self.session
        #if canImport(Network)
        self.scopedProxy = nil
        #endif
    }

    #if canImport(Network)
    /// Uses a proxy only for this server's client. Retains ATS, trust, and
    /// redirect handling; unavailable proxies must never fall back to direct.
    init(baseURL: URL, token: String, appScopedProxy proxy: ServerProxyTunnel) {
        self.baseURL = baseURL
        self.token = token
        self.transport = Self.makeSession { $0.proxyConfigurations = [proxy.configuration] }
        self.executorProxy = nil
        self.usesNativeTransport = true
        self.scopedProxy = proxy
    }
    #endif

    private init(executorProxy: ExecutorProxyAuthorization, token: String, transport: URLSession?) {
        self.baseURL = executorProxy.address.target
        self.token = token
        self.executorProxy = executorProxy
        self.transport = transport ?? Self.makeSession()
        self.usesNativeTransport = transport == nil
        #if canImport(Network)
        self.scopedProxy = nil
        #endif
    }

    func withPrivilegedCredentials(_ credentials: ServerPrivilegedCredentials) -> Self {
        var client = self
        client.privilegedCredentials = credentials
        client.privilegeSession = ServerPrivilegeSession()
        return client
    }

    /// Unlock only the gateway, using its own optional access token, then
    /// create a dedicated client scoped to the chosen executor/port.
    static func executorLocked(baseURL: URL, password: String, gatewayToken: String, targetToken: String,
                               transport: URLSession? = nil) async throws -> TaskManagerAPI {
        guard let address = ExecutorProxyAddress(baseURL) else { throw Failure.executorLockAddress }
        guard !password.isEmpty else { throw Failure.executorLockMissingPassword }
        guard [gatewayToken, targetToken].allSatisfy({ !$0.contains("\r") && !$0.contains("\n") }) else { throw Failure.invalidURL }
        let gateway = TaskManagerAPI(baseURL: address.gateway, token: gatewayToken, transport: transport ?? Self.session)
        struct Lock: Decodable { let locked: Bool }
        struct Receipt: Decodable { let token: String }
        let lock: Lock = try await gateway.request(["api", "executors", "lock"])
        guard lock.locked else { throw Failure.executorLockNotEnabled }
        let receipt: Receipt
        do {
            receipt = try await gateway.request(["api", "executors", "unlock"],
                                                body: JSONEncoder().encode(["password": password]))
        } catch Failure.http(401) { throw Failure.executorLockPasswordRejected }
        catch Failure.http(429) { throw Failure.executorLockRateLimited }
        catch let error as Failure { throw error }
        // The unlock request has already been sent. An uncertain reply could
        // hide credential rejection; never treat it as a verified outage.
        catch { throw Failure.executorLockHandshakeUncertain }
        guard !receipt.token.isEmpty, !receipt.token.contains("\r"), !receipt.token.contains("\n")
        else { throw Failure.invalidResponse }
        return TaskManagerAPI(executorProxy: .init(address: address, gatewayAccessToken: gatewayToken, tabToken: receipt.token),
                              token: targetToken, transport: transport)
    }

    enum Failure: LocalizedError {
        case invalidURL
        case invalidResponse
        case downloadTooLarge
        case quickConnectPortal
        case executorLockAddress, executorLockMissingPassword, executorLockNotEnabled
        case executorLockPasswordRejected, executorLockRateLimited, executorLockNestedTab, executorLockHandshakeUncertain
        case http(Int)
        case messageForkRejected(String)
        case messageForkRequiresLocalExecutor

        var errorDescription: String? {
            switch self {
            case .invalidURL:
                return "Enter an HTTP or HTTPS server address without a username, password, query, or fragment."
            case .invalidResponse:
                return "The server did not return a Task Manager response."
            case .downloadTooLarge:
                return "This download exceeds the permitted size."
            case .quickConnectPortal:
                return "This QuickConnect address opened a Synology web portal, not the Task Manager API. Use a reachable Task Manager server URL or another connection method."
            case .executorLockAddress:
                return "Enter an Executor Proxy URL ending in /api/proxy/<executor ID>/<port>."
            case .executorLockMissingPassword:
                return "Enter the gateway’s Executor Lock password."
            case .executorLockNotEnabled:
                return "Executor Lock is not enabled on this gateway. Check the server address."
            case .executorLockPasswordRejected:
                return "The Executor Lock password did not match. No connection was attempted."
            case .executorLockRateLimited:
                return "Too many unlock attempts. Wait before trying again."
            case .executorLockHandshakeUncertain:
                return "The Executor Lock unlock result is uncertain. Verify the gateway connection and authentication before trying again."
            case .executorLockNestedTab:
                return "A second Executor Lock inside the target server is not supported by this proxy protocol."
            case .messageForkRequiresLocalExecutor:
                return "This fork requires a local executor. Change the session’s default subagent executor to Local before retrying. Your question has been kept."
            case .messageForkRejected(let reason):
                return reason
            case .http(401), .http(403):
                return "Access denied. Check the server address, credentials, and access rules."
            case .http(let status) where (300..<400).contains(status):
                return "The server tried to redirect (\(status)). Redirects are not followed so your credential stays on the address you entered."
            case .http(let status):
                return "The server returned HTTP \(status)."
            }
        }
    }

    /// True when the address would open a plaintext (non-TLS) connection.
    /// Used only for a non-blocking warning — HTTP is still accepted.
    static func isPlaintextHTTP(_ address: String) -> Bool {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("http://")
    }

    /// True when both URLs share scheme, host and effective port. The
    /// Authorization header is attached only to requests that stay on the
    /// origin the user typed, so a credential can never be handed to another
    /// host or downgraded to plain HTTP by a crafted path or redirect.
    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        let schemeA = a.scheme?.lowercased() ?? ""
        let schemeB = b.scheme?.lowercased() ?? ""
        guard schemeA == schemeB else { return false }
        guard (a.host?.lowercased() ?? "") == (b.host?.lowercased() ?? "") else { return false }
        return effectivePort(a, scheme: schemeA) == effectivePort(b, scheme: schemeB)
    }

    private static func effectivePort(_ url: URL, scheme: String) -> Int? {
        if let port = url.port { return port }
        switch scheme {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    static func serverURL(_ address: String) throws -> URL {
        guard var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else { throw Failure.invalidURL }

        parts.scheme = scheme
        parts.host = host.lowercased()
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        while parts.percentEncodedPath.hasSuffix("/") {
            parts.percentEncodedPath.removeLast()
        }
        guard let url = parts.url else { throw Failure.invalidURL }
        return url
    }

    func checkConnection(timeout: TimeInterval = 15) async throws {
        struct Health: Decodable { let ok: Bool; let knownStatuses: [String] }
        if !hasDeferredNormalRoute, executorProxy == nil, Self.isSynologyQuickConnectHost(baseURL.host) {
            // This is not a QuickConnect relay implementation. Check a
            // manually entered endpoint without giving a browser portal the
            // Task Manager token. Only follow up on a JSON API response.
            let probe = try await resourceResponse(["api", "health"], query: [], method: "GET", body: nil,
                                                   contentType: nil, headers: [:], rawText: false, timeout: timeout, includeToken: false)
            if probe.headers["content-type"]?.lowercased().contains("text/html") == true || (300..<400).contains(probe.status) {
                throw Failure.quickConnectPortal
            }
            if (200..<300).contains(probe.status) {
                let health = try decode(Health.self, from: probe.data, status: probe.status)
                guard health.ok else { throw Failure.invalidResponse }
                if token.isEmpty { return }
            } else {
                guard [401, 403].contains(probe.status),
                      (try? JSONSerialization.jsonObject(with: probe.data)) is [String: Any] else {
                    throw Failure.http(probe.status)
                }
            }
        }
        let health: Health = try await request(["api", "health"], timeout: timeout)
        guard health.ok else { throw Failure.invalidResponse }
    }

    static func isSynologyQuickConnectHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) else { return false }
        return ["quickconnect.to", "quickconnect.cn"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func items(_ kind: WorkItem.Kind, search: String = "", archivedOnly: Bool = false) async throws -> [WorkItem] {
        var filters = search.isEmpty ? [] : [URLQueryItem(name: "q", value: search)]
        switch kind {
        case .tasks:
            if archivedOnly { filters.append(URLQueryItem(name: "archived", value: "only")) }
            struct Response: Decodable { let tasks: [ServerTask] }
            let response: Response = try await request(["api", "tasks"], query: filters)
            return response.tasks.map(\.item)
        case .todos:
            struct Response: Decodable { let todos: [ServerTodo] }
            let response: Response = try await request(["api", "todos"], query: filters)
            return response.todos.map(\.item)
        }
    }

    func detail(_ id: WorkItem.ID) async throws -> WorkItem {
        switch id.kind {
        case .tasks:
            let task: ServerTask = try await request(["api", "tasks", id.value])
            return task.item
        case .todos:
            let todo: ServerTodo = try await request(["api", "todos", id.value])
            return todo.item
        }
    }

    // Destructive work-record mutations require the authenticated configured
    // route. Do not enqueue through Bridge or trust a cached read as proof.
    enum WorkDeletionIssue: LocalizedError {
        case routeRequired, changed, uncertain
        var errorDescription: String? {
            switch self {
            case .routeRequired: "A normal server connection is required. No deletion was sent."
            case .changed: "The record changed on the server. Review its current details before deleting."
            case .uncertain: "Deletion could not be confirmed. Check current status before trying again."
            }
        }
    }

    func normalWorkRecord(_ id: WorkItem.ID) async throws -> WorkItem? {
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.normalRouteAvailable() else {
            throw WorkDeletionIssue.routeRequired
        }
        return try await route.readDirectWorkRecord(id)
    }

    private func readDirectWorkRecord(_ id: WorkItem.ID) async throws -> WorkItem? {
        let response = try await directResourceResponse(.init(
            segments: ["api", id.kind.rawValue, id.value], query: [],
            method: "GET", body: nil, contentType: nil, headers: [:],
            rawText: false, timeout: 15, includeToken: true))
        if response.status == 404 { return nil }
        let result: WorkItem
        switch id.kind {
        case .tasks: result = try decode(ServerTask.self, from: response.data, status: response.status).item
        case .todos: result = try decode(ServerTodo.self, from: response.data, status: response.status).item
        }
        guard result.id == id else { throw Failure.invalidResponse }
        return result
    }

    func deleteWorkRecord(_ expected: WorkItem) async throws {
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.normalRouteAvailable() else {
            throw WorkDeletionIssue.routeRequired
        }
        let id = expected.id
        guard let current = try await route.readDirectWorkRecord(id) else {
            await clearLocalBridgeCache()
            return
        }
        guard current.title == expected.title, current.status == expected.status,
              current.category == expected.category, current.archived == expected.archived else {
            throw WorkDeletionIssue.changed
        }
        try Task.checkCancellation()
        do {
            // Explicit purge=0 retains Todo workspace files; never send purge=1.
            let query = id.kind == .todos ? [URLQueryItem(name: "purge", value: "0")] : []
            let response = try await route.directResourceResponse(.init(
                segments: ["api", id.kind.rawValue, id.value], query: query,
                method: "DELETE", body: nil, contentType: nil, headers: [:],
                rawText: false, timeout: 15, includeToken: true))
            switch id.kind {
            case .tasks:
                struct Receipt: Decodable { let deleted: String }
                let receipt = try decode(Receipt.self, from: response.data, status: response.status)
                guard receipt.deleted == id.value else { throw Failure.invalidResponse }
            case .todos:
                struct Receipt: Decodable { let ok: Bool }
                let receipt = try decode(Receipt.self, from: response.data, status: response.status)
                guard receipt.ok else { throw Failure.invalidResponse }
            }
            guard try await route.readDirectWorkRecord(id) == nil else { throw Failure.invalidResponse }
            await clearLocalBridgeCache()
        } catch {
            // Never replay a request that might have succeeded, and never
            // continue presenting a stale local deletion target as current.
            await clearLocalBridgeCache()
            throw WorkDeletionIssue.uncertain
        }
    }

    // v6.6.2 has no compare-and-delete or batch mutation endpoint. Bulk
    // controls are restricted to reversible archive/restore of terminal
    // records. Version checks narrow but cannot eliminate the server race.
    struct BulkTaskArchiveResult: Identifiable {
        enum Outcome: Equatable {
            case confirmed, skipped(String), uncertain, checked(String)
        }
        let item: WorkItem
        let target: Bool
        var outcome: Outcome
        var id: WorkItem.ID { item.id }
    }

    static let bulkTaskArchiveLimit = 25

    static func mayBulkArchive(_ item: WorkItem, target: Bool) -> Bool {
        // Match the server TERMINAL_STATUSES, not UI display group aliases.
        item.id.kind == .tasks && ["success", "failed", "cancelled"].contains(item.status)
            && item.archived == !target && item.updated.timeIntervalSince1970.isFinite
            && item.updated.timeIntervalSince1970 > 0
    }

    private func bulkArchiveRoute() async -> TaskManagerAPI? {
        guard !Task.isCancelled, await currentRouteMode() == "connected" else { return nil }
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.normalRouteAvailable(),
              await route.currentRouteMode() == "connected", !Task.isCancelled else { return nil }
        return route
    }

    func bulkArchiveTasks(_ selection: [WorkItem], archived target: Bool) async -> [BulkTaskArchiveResult] {
        var seen = Set<WorkItem.ID>()
        var results: [BulkTaskArchiveResult] = []
        var connectionLost = false
        for expected in selection {
            guard seen.insert(expected.id).inserted else { continue }
            let outcome: BulkTaskArchiveResult.Outcome
            if results.count >= Self.bulkTaskArchiveLimit {
                outcome = .skipped("Selection limit reached. No action was sent.")
            } else if connectionLost || Task.isCancelled {
                outcome = .skipped("Normal connection lost or operation cancelled. No action was sent.")
            } else if !Self.mayBulkArchive(expected, target: target) {
                outcome = .skipped("Only terminal records with a known archive status can be changed.")
            } else if let route = await bulkArchiveRoute() {
                // Keep GET failures separate from writes that may have
                // executed. No resourceRouter calls in this path.
                let current: WorkItem?
                do {
                    current = try await route.readDirectWorkRecord(expected.id)
                } catch {
                    results.append(.init(item: expected, target: target,
                        outcome: .skipped("Could not verify this record. No action was sent.")))
                    if await currentRouteMode() != "connected" { connectionLost = true }
                    continue
                }
                if let current {
                    if !Self.mayBulkArchive(current, target: target)
                        || current.updated != expected.updated
                        || current.title != expected.title
                        || current.status != expected.status
                        || current.category != expected.category {
                        outcome = .skipped("Record changed since selection. Review it again.")
                    } else if await bulkRouteLost(route) {
                        connectionLost = true
                        outcome = .skipped("Normal connection lost or operation cancelled. No action was sent.")
                    } else {
                        do {
                            // Direct call never falls back to iCloud Bridge.
                            let response = try await route.directResourceResponse(.init(
                                segments: ["api", "tasks", expected.id.value, "archive"],
                                query: [URLQueryItem(name: "archived", value: target ? "true" : "false")],
                                method: "POST", body: nil, contentType: nil, headers: [:],
                                rawText: false, timeout: 15, includeToken: true))
                            let receipt = try decode(ServerTask.self, from: response.data, status: response.status).item
                            guard receipt.id == expected.id, receipt.archived == target,
                                  receipt.updated == expected.updated,
                                  receipt.title == expected.title, receipt.status == expected.status,
                                  receipt.category == expected.category,
                                  await route.currentRouteMode() == "connected",
                                  let confirmed = try await route.readDirectWorkRecord(expected.id),
                                  confirmed.archived == target, confirmed.updated == expected.updated,
                                  confirmed.title == expected.title, confirmed.status == expected.status,
                                  confirmed.category == expected.category else { throw Failure.invalidResponse }
                            outcome = .confirmed
                        } catch {
                            // POST may already have executed. Never resend,
                            // roll back automatically, or replay the batch.
                            outcome = .uncertain
                        }
                        await clearLocalBridgeCache()
                        if await currentRouteMode() != "connected" { connectionLost = true }
                    }
                } else {
                    outcome = .skipped("Record no longer exists. No action was sent.")
                }
            } else {
                connectionLost = true
                outcome = .skipped("Normal connection unavailable. No action was sent.")
            }
            results.append(.init(item: expected, target: target, outcome: outcome))
        }
        return results
    }

    private func bulkRouteLost(_ route: TaskManagerAPI) async -> Bool {
        guard await route.currentRouteMode() == "connected", await route.normalRouteAvailable(),
              await route.currentRouteMode() == "connected", !Task.isCancelled else { return true }
        return false
    }

    // Read-only check after an uncertain response. Current state alone does
    // not prove that the earlier write was the one that changed it.
    func checkBulkArchiveStatus(_ result: BulkTaskArchiveResult) async throws -> BulkTaskArchiveResult {
        guard result.outcome == .uncertain, let route = await bulkArchiveRoute() else {
            throw WorkDeletionIssue.routeRequired
        }
        var checked = result
        if let record = try await route.readDirectWorkRecord(result.id) {
            guard let archived = record.archived else { throw Failure.invalidResponse }
            checked.outcome = .checked(archived ? "Server status: archived." : "Server status: not archived.")
        } else {
            checked.outcome = .checked("Record no longer exists.")
        }
        return checked
    }

    func setTaskArchived(_ id: WorkItem.ID, archived: Bool) async throws {
        guard id.kind == .tasks else { throw Failure.invalidResponse }
        let task: ServerTask = try await request(["api", "tasks", id.value, "archive"],
                                                 query: [URLQueryItem(name: "archived", value: archived ? "true" : "false")],
                                                 method: "POST")
        guard task.id == id.value, task.archived == archived else { throw Failure.invalidResponse }
    }

    func logs(_ id: WorkItem.ID) async throws -> [TaskLog] {
        struct Response: Decodable { let logs: [TaskLog] }
        let response: Response = try await request(
            ["api", "tasks", id.value, "logs"],
            query: [URLQueryItem(name: "tail", value: "100")]
        )
        return response.logs
    }

    func taskFeedback(_ id: WorkItem.ID, unacknowledgedOnly: Bool = false) async throws -> [TaskFeedbackRecord] {
        guard id.kind == .tasks else { throw Failure.invalidURL }
        struct Response: Decodable { let feedbacks: [TaskFeedbackRecord] }
        var filter = [URLQueryItem(name: "limit", value: "500")]
        if unacknowledgedOnly { filter.append(.init(name: "unacked", value: "true")) }
        let response: Response = try await request(["api", "tasks", id.value, "feedbacks"], query: filter)
        return response.feedbacks.filter { $0.taskId == id.value }
    }

    func submitTaskFeedback(_ action: TaskFeedbackAction, note: String = "", to id: WorkItem.ID) async throws -> TaskFeedbackRecord {
        guard id.kind == .tasks else { throw Failure.invalidURL }
        struct Payload: Encodable {
            let action: TaskFeedbackAction
            let note: String
            let payload: [String: String]
        }
        let body = try JSONEncoder().encode(Payload(action: action, note: note, payload: [:]))
        let result: TaskFeedbackRecord = try await request(["api", "tasks", id.value, "feedbacks"], body: body)
        guard result.taskId == id.value, result.action == action.rawValue else { throw Failure.invalidResponse }
        return result
    }

    func create(_ draft: TodoDraft) async throws -> WorkItem {
        let todo: ServerTodo = try await request(
            ["api", "todos"], body: JSONEncoder().encode(draft)
        )
        return todo.item
    }

    func editTodo(_ id: WorkItem.ID, changes: TodoPatch) async throws -> WorkItem {
        guard id.kind == .todos, changes.hasChanges else { throw Failure.invalidResponse }
        let todo: ServerTodo = try await request(["api", "todos", id.value], method: "PATCH",
                                                 body: JSONEncoder().encode(changes))
        guard todo.id == id.value else { throw Failure.invalidResponse }
        return todo.item
    }

    static let todoConcurrencyRange = 1...20

    func todoConcurrency() async throws -> Int {
        struct Settings: Decodable { let maxConcurrent: Int }
        let current: Settings = try await request(["api", "todos", "settings"])
        guard current.maxConcurrent > 0 else { throw Failure.invalidResponse }
        return current.maxConcurrent
    }

    func saveTodoConcurrency(_ value: Int) async throws -> Int {
        guard Self.todoConcurrencyRange.contains(value) else { throw Failure.invalidResponse }
        struct Settings: Decodable { let maxConcurrent: Int }
        let settings: Settings = try await request(["api", "todos", "settings"], method: "PUT",
            body: JSONEncoder().encode(["max_concurrent": value]))
        guard settings.maxConcurrent > 0 else { throw Failure.invalidResponse }
        return settings.maxConcurrent
    }

    func todoQuestions(_ id: WorkItem.ID) async throws -> [TodoQuestion] {
        guard id.kind == .todos else { throw Failure.invalidURL }
        struct Response: Decodable { let questions: [TodoQuestion] }
        let response: Response = try await request(["api", "todos", id.value, "questions"])
        return response.questions.filter { $0.todoId == id.value }
    }

    func askTodoQuestion(_ text: String, in id: WorkItem.ID) async throws -> TodoQuestion {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.kind == .todos, (1...5000).contains(term.unicodeScalars.count) else { throw Failure.invalidResponse }
        let row: TodoQuestion = try await request(["api", "todos", id.value, "questions"],
                                                  body: JSONEncoder().encode(["question": term]))
        guard row.todoId == id.value else { throw Failure.invalidResponse }
        return row
    }

    enum TodoLifecycleAction: String, Identifiable {
        case cancel, resume
        var id: String { rawValue }

        func permits(_ status: String) -> Bool {
            switch self {
            case .cancel: ["running", "pending"].contains(status)
            case .resume: ["waiting_user", "failed", "done", "cancelled"].contains(status)
            }
        }
    }

    func changeTodoLifecycle(_ action: TodoLifecycleAction, id: WorkItem.ID) async throws {
        guard id.kind == .todos else { throw Failure.invalidURL }
        struct Receipt: Decodable { let ok: Bool }
        let receipt: Receipt = try await request(["api", "todos", id.value, action.rawValue], method: "POST")
        guard receipt.ok else { throw Failure.invalidResponse }
    }

    struct TodoDiscussionSummary: Decodable, Identifiable {
        let path: String
        let text: String
        let truncated: Bool
        var id: String { path }
    }

    private static let todoSummaryPath = "shared/discussion-tidy.md"

    func tidyTodoDiscussion(_ id: WorkItem.ID) async throws {
        guard id.kind == .todos else { throw Failure.invalidURL }
        struct Receipt: Decodable { let ok: Bool; let path: String; let size: Int }
        let result: Receipt = try await request(["api", "todos", id.value, "questions", "tidy"],
                                                method: "POST", timeout: 120)
        guard result.ok, result.path == Self.todoSummaryPath, result.size > 0 else { throw Failure.invalidResponse }
    }

    func todoDiscussionSummary(_ id: WorkItem.ID) async throws -> TodoDiscussionSummary {
        guard id.kind == .todos else { throw Failure.invalidURL }
        let document: TodoDiscussionSummary = try await request(["api", "todos", id.value, "file"],
            query: [.init(name: "path", value: Self.todoSummaryPath)])
        guard document.path == Self.todoSummaryPath else { throw Failure.invalidResponse }
        return document
    }

    func markDone(_ id: WorkItem.ID) async throws -> WorkItem {
        let todo: ServerTodo = try await request(["api", "todos", id.value, "done"], body: Data())
        return todo.item
    }

    func sessionState(_ sid: String, runner: String, bridgePresentationOnly: Bool = false,
                      timeout: TimeInterval = 15) async throws -> SessionControlState {
        let state: SessionControlState = try await request(["api", "claudes", sid], timeout: timeout, bridgePresentationOnly: bridgePresentationOnly)
        guard state.id == sid, state.runner == runner else { throw SessionControlError.changed }
        return state
    }

    func mentionRunnerCatalog() async throws -> [RunnerControls] {
        struct Catalog: Decodable { let runners: [RunnerControls] }
        let catalog: Catalog = try await request(["api", "claudes", "runners"])
        return catalog.runners
    }

    func controls(for runner: String) async throws -> RunnerControls {
        let descriptor: RunnerControls = try await request(["api", "claudes", "runners", runner])
        guard descriptor.id == runner else { throw Failure.invalidResponse }
        return descriptor
    }

    func modelCatalog(for state: SessionControlState, refresh: Bool = false) async throws -> SessionModelCatalog {
        try await runnerModelCatalog(state.runner, sessionID: state.id, refresh: refresh)
    }

    private func runnerModelCatalog(_ runner: String, sessionID: String? = nil,
                                    refresh: Bool) async throws -> SessionModelCatalog {
        var query: [URLQueryItem] = []
        if let sessionID { query.append(.init(name: "sid", value: sessionID)) }
        if refresh { query.append(.init(name: "refresh", value: "1")) }
        return try await request(["api", "claudes", "runner-models", runner], query: query)
    }

    @discardableResult
    private func checkControlState(_ previous: SessionControlState) async throws -> SessionControlState {
        let current = try await sessionState(previous.id, runner: previous.runner)
        guard !current.locked else { throw SessionControlError.locked }
        guard !current.replying else { throw SessionControlError.busy }
        guard current.running == previous.running, current.model == previous.model else {
            throw SessionControlError.changed
        }
        try Task.checkCancellation()
        return current
    }

    func setReasoningEffort(_ effort: String, from previous: SessionControlState) async throws {
        guard ["", "low", "medium", "high", "xhigh", "max"].contains(effort) else {
            throw SessionControlError.unsupported
        }
        let descriptor = try await controls(for: previous.runner)
        guard descriptor.supports("effort_set") else { throw SessionControlError.unsupported }
        let state = try await checkControlState(previous)
        guard state.running else { throw SessionControlError.stopped }
        guard state.reasoningEffort == previous.reasoningEffort else { throw SessionControlError.changed }
        let payload = try JSONEncoder().encode(["effort": effort])
        let result: ReasoningReply = try await request(["api", "claudes", previous.id, "sdk", "set-effort"], body: payload)
        try result.requireSuccess()
    }

    func setThinkingBudget(_ budget: Int?, from previous: SessionControlState) async throws {
        guard budget.map({ $0 >= 0 }) ?? true else { throw SessionControlError.invalidThinkingBudget }
        let descriptor = try await controls(for: previous.runner)
        guard descriptor.supports("thinking_set") else { throw SessionControlError.unsupported }
        let state = try await checkControlState(previous)
        guard state.running else { throw SessionControlError.stopped }
        guard state.thinkingBudget == previous.thinkingBudget else { throw SessionControlError.changed }
        // An explicit JSON null restores Adaptive; zero turns thinking off.
        let payload = try JSONSerialization.data(withJSONObject: ["max_thinking_tokens": budget.map { $0 as Any } ?? NSNull()])
        let result: ReasoningReply = try await request(["api", "claudes", previous.id, "sdk", "set-thinking"], body: payload)
        try result.requireSuccess()
    }

    private struct ReasoningReply: Decodable {
        let ok: Bool
        let needsResume: Bool?
        func requireSuccess() throws {
            if ok { return }
            if needsResume == true { throw SessionControlError.stopped }
            throw Failure.invalidResponse
        }
    }

    func workspaceFiles(_ sid: String, matching query: String) async throws -> ChatWorkspaceFilePage {
        try await request(["api", "claudes", sid, "files"],
                          query: [.init(name: "q", value: query), .init(name: "limit", value: "200")])
    }

    /// Retrieve a file listed by the session workspace API. Only the
    /// selected path is sent to the configured server; credentials never
    /// appear in a URL. The caller owns the destination directory.
    func downloadWorkspaceFile(_ sid: String, path: String, to destination: URL) async throws {
        _ = try ChatAttachment.workspaceReference(path)
        try await downloadResource(["api", "claudes", sid, "file"], query: [.init(name: "path", value: path)], to: destination)
    }

    /// Streaming download, constrained to the configured Task Manager origin.
    func downloadResource(_ segments: [String], query: [URLQueryItem] = [],
                          headers: [String: String] = [:], allowedStatuses: Set<Int> = [200],
                          method: String = "GET", body: Data? = nil, to destination: URL) async throws {
        let call = DownloadCall(segments: segments, query: query, headers: headers, allowedStatuses: allowedStatuses,
                                method: method, body: body, destination: destination)
        guard selectionActive else { throw CancellationError() }
        if let downloadRouter { return try await downloadRouter(call) }
        try await directDownloadResource(call)
    }

    func directDownloadResource(_ call: DownloadCall, maxBytes: Int? = nil) async throws {
        guard selectionActive, !usesExplicitBridge else { throw URLError(.unsupportedURL) }
        let (segments, query, headers, allowedStatuses, method, body, destination) =
            (call.segments, call.query, call.headers, call.allowedStatuses, call.method, call.body, call.destination)
        guard maxBytes.map({ $0 >= 0 }) ?? true, destination.isFileURL, (method == "GET" && body == nil) || (method == "POST" && body != nil),
              var request = makeRequest(segments, query: query, body: body)
        else { throw Failure.invalidURL }
        request.httpMethod = method

        for (name, value) in headers {
            guard name.lowercased() == "range", !value.contains("\r"), !value.contains("\n") else {
                throw Failure.invalidURL
            }
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }

        #if canImport(Network)
        if (baseURL.scheme == "http" || scopedProxy != nil), usesNativeTransport {
            let status = try await PlainTextTransport.download(request, allowedStatuses: allowedStatuses, to: staging, proxy: scopedProxy, maxBytes: maxBytes)
            guard allowedStatuses.contains(status) else { throw Failure.http(status) }
            try Task.checkCancellation()
            try fm.moveItem(at: staging, to: destination)
            return
        }
        #endif
        #if canImport(Darwin)
        if usesNativeTransport, let maxBytes {
            let (bytes, response) = try await transport.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
            guard allowedStatuses.contains(http.statusCode) else { throw Failure.http(http.statusCode) }
            if http.expectedContentLength > Int64(maxBytes) { throw PlainTextTransport.Failure.bodyTooLarge }
            guard fm.createFile(atPath: staging.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw Failure.invalidResponse }
            let handle = try FileHandle(forWritingTo: staging)
            defer { try? handle.close() }
            var buffer = Data(); buffer.reserveCapacity(64 * 1024)
            var size = 0
            for try await byte in bytes {
                try Task.checkCancellation()
                guard size < maxBytes else { throw PlainTextTransport.Failure.bodyTooLarge }
                buffer.append(byte); size += 1
                if buffer.count >= 64 * 1024 { try handle.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) }
            }
            if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
            try handle.synchronize()
            try fm.moveItem(at: staging, to: destination)
            return
        }
        if usesNativeTransport {
            let (url, response) = try await transport.download(for: request)
            defer { try? fm.removeItem(at: url) }
            guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
            guard allowedStatuses.contains(http.statusCode) else { throw Failure.http(http.statusCode) }
            try Task.checkCancellation()
            try fm.moveItem(at: url, to: staging)
            try Task.checkCancellation()
            try fm.moveItem(at: staging, to: destination)
            return
        }
        #endif
        // URLProtocol fixtures supply Data rather than launching a system download.
        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard allowedStatuses.contains(http.statusCode) else { throw Failure.http(http.statusCode) }
        if let maxBytes, data.count > maxBytes { throw Failure.downloadTooLarge }
        try Task.checkCancellation()
        try data.write(to: staging)
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: destination)
    }

    func changeModel(to model: String, from previous: SessionControlState) async throws {
        try await checkControlState(previous)
        let payload = try JSONEncoder().encode(["model": model])
        if previous.running {
            struct Reply: Decodable { let ok: Bool }
            let reply: Reply = try await request(["api", "claudes", previous.id, "sdk", "set-model"], body: payload)
            guard reply.ok else { throw SessionControlError.stopped }
        } else {
            guard previous.canSaveModelForResume else { throw SessionControlError.stopped }
            let saved: SessionControlState = try await request(["api", "claudes", previous.id], method: "PATCH", body: payload)
            guard saved.id == previous.id, saved.runner == previous.runner, (saved.model ?? "") == model else {
                throw Failure.invalidResponse
            }
        }
    }

    func compact(_ snapshot: SessionControlState) async throws {
        guard snapshot.running else { throw SessionControlError.stopped }
        let descriptor = try await controls(for: snapshot.runner)
        guard descriptor.supports("compact") else { throw SessionControlError.unsupported }
        try await checkControlState(snapshot)
        try await send("/compact", to: snapshot.id)
    }

    func interrupt(_ sid: String, runner: String) async throws {
        let descriptor = try await controls(for: runner)
        guard descriptor.supports("interrupt") else { throw SessionControlError.unsupported }
        let state = try await sessionState(sid, runner: runner)
        guard !state.locked else { throw SessionControlError.locked }
        guard state.running, state.replying else { return }
        try Task.checkCancellation()
        struct Result: Decodable { let ok: Bool }
        let response: Result = try await request(["api", "claudes", sid, "interrupt"], body: Data())
        guard response.ok else { throw SessionControlError.changed }
    }

    func upload(_ bytes: Data, filename: String, in sid: String) async throws -> String {
        guard !bytes.isEmpty, bytes.count <= ChatAttachment.maxBytes else { throw ChatAttachment.Failure.size }
        let safeName = String(filename.prefix(150).map { character in
            character.isASCII && (character.isLetter || character.isNumber || "._-".contains(character)) ? character : "_"
        })
        let boundary = "apple-" + UUID().uuidString
        var body = Data("--\(boundary)\r\n".utf8)
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n".utf8))
        body.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(bytes)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        struct Receipt: Decodable { let path: String; let size: Int }
        let receipt: Receipt = try await request(["api", "claudes", sid, "upload-image"], body: body,
                                                 contentType: "multipart/form-data; boundary=" + boundary)
        guard receipt.size == bytes.count else { throw ChatAttachment.Failure.invalidReference }
        return try ChatAttachment.reference(receipt.path)
    }

    func skills(matching query: String) async throws -> [ComposerSkill] {
        struct Result: Decodable { let skills: [ComposerSkill] }
        let result: Result = try await request(["api", "skills"], query: query.isEmpty ? [] : [.init(name: "q", value: query)])
        return result.skills
    }

    func runnerCommands(in sid: String) async throws -> [RunnerCommand] {
        struct Info: Decodable { let commands: [RunnerCommand]? }
        struct Result: Decodable { let ok: Bool; let data: Info?; let needsResume: Bool? }
        let result: Result = try await request(["api", "claudes", sid, "sdk", "server-info"])
        if result.needsResume == true { return [] }
        guard result.ok else { throw Failure.invalidResponse }
        return result.data?.commands ?? []
    }

    func subagents(_ sid: String, limit: Int = 80) async throws -> [SessionWorker] {
        struct Result: Decodable { let subagents: [SessionWorker] }
        guard (1...200).contains(limit) else { throw Failure.invalidResponse }
        let result: Result = try await request(["api", "claudes", sid, "subagents"],
                                               query: [.init(name: "include_done", value: "true"), .init(name: "limit", value: String(limit))])
        return result.subagents.filter { $0.parentSid == sid }
    }

    func backgroundTasks(_ sid: String) async throws -> [WorkItem] {
        struct Result: Decodable { let tasks: [ScopedTaskRow] }
        let result: Result = try await request(["api", "tasks"], query: [
            .init(name: "type", value: "bg-runner"), .init(name: "archived", value: "hide"), .init(name: "limit", value: "500")
        ])
        return result.tasks.filter { $0.parentSid == sid && $0.task.type == "bg-runner" }.map { $0.task.item }
    }

    func backgroundDetail(_ id: WorkItem.ID, session: String) async throws -> WorkItem {
        let row: ScopedTaskRow = try await request(["api", "tasks", id.value])
        guard id.kind == .tasks, row.task.id == id.value, row.task.type == "bg-runner",
              row.parentSid == session else { throw Failure.invalidResponse }
        return row.task.item
    }

    func taskOutput(_ id: String, session: String) async throws -> NativeTaskOutput {
        let result: NativeTaskOutput = try await request(["api", "claudes", session, "sdk", "tasks", id, "output"])
        guard result.ok, result.taskId == id else { throw Failure.invalidResponse }
        return result
    }

    func nativeTasks(_ sid: String) async throws -> [AgentTask] {
        struct Result: Decodable { let ok: Bool?; let tasks: [AgentTask] }
        let result: Result = try await request(["api", "claudes", sid, "sdk", "tasks"])
        guard result.ok != false else { throw Failure.invalidResponse }
        return result.tasks
    }

    func usage(_ sid: String) async throws -> ChatUsage {
        try await request(["api", "claudes", sid, "cost-tokens"])
    }

    func context(_ sid: String) async throws -> ChatContext? {
        struct Response: Decodable { let ok: Bool?; let data: ChatContext? }
        let result: Response = try await request(["api", "claudes", sid, "sdk", "context-usage"])
        return result.ok == false ? nil : result.data
    }

    func fork(_ sid: String, through messageID: String? = nil) async throws -> Conversation {
        let payload = messageID.map { ["up_to_message_id": $0] } ?? [:]
        let branch: Conversation = try await request(["api", "claudes", sid, "fork"], body: JSONEncoder().encode(payload))
        guard !branch.id.isEmpty, branch.id != sid else { throw Failure.invalidResponse }
        return branch
    }

    /// A reference can create a distinct conversation or worker. Never
    /// dispatch these mutations via iCloud, and never replay unknown receipts.
    private func mentionRoute() async throws -> TaskManagerAPI {
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.currentRouteMode() == "connected",
              await route.normalRouteAvailable(), await route.currentRouteMode() == "connected" else {
            throw ComposerMentionError.routeRequired
        }
        return route
    }

    private func directMentionRead<Value: Decodable>(_ segments: [String]) async throws -> Value {
        let response = try await directResourceResponse(.init(segments: segments, query: [],
            method: "GET", body: nil, contentType: nil, headers: [:], rawText: false,
            timeout: 15, includeToken: true))
        return try decode(Value.self, from: response.data, status: response.status)
    }

    private func mentionSession(_ sid: String, requiresFork: Bool) async throws -> Conversation {
        let value: Conversation = try await directMentionRead(["api", "claudes", sid])
        guard value.id == sid, value.locked == false, value.builtin != true,
              value.id != "agents", !value.id.hasPrefix("agents:") else { throw ComposerMentionError.unsupportedSource }
        if requiresFork {
            guard let runner = value.runner, !(value.claudeSessionId ?? "").isEmpty else {
                throw ComposerMentionError.unsupportedSource
            }
            let controls: RunnerControls = try await directMentionRead(["api", "claudes", "runners", runner])
            guard controls.id == runner, controls.available != false,
                  (controls.features?["fork"] ?? controls.capabilities?["fork"])?.supported == true else {
                throw ComposerMentionError.unsupportedSource
            }
        }
        return value
    }

    func forkMention(_ sid: String) async throws -> Conversation {
        let route = try await mentionRoute()
        _ = try await route.mentionSession(sid, requiresFork: true)
        guard await route.currentRouteMode() == "connected", !Task.isCancelled else {
            throw ComposerMentionError.routeRequired
        }
        do {
            let response = try await route.directResourceResponse(.init(
                segments: ["api", "claudes", sid, "fork"], query: [], method: "POST",
                body: Data("{}".utf8), contentType: nil, headers: [:], rawText: false,
                timeout: 30, includeToken: true))
            let result = try route.decode(Conversation.self, from: response.data, status: response.status)
            guard !result.id.isEmpty, result.id != sid, result.forkedFromSid == sid else {
                throw ComposerMentionError.uncertain
            }
            return result
        } catch {
            if Self.sendResultIsUncertain(error) { throw ComposerMentionError.uncertain }
            throw error
        }
    }

    func spawnMention(_ sid: String, source target: String, prompt: String) async throws -> SessionWorker {
        guard UUID(uuidString: target) != nil, sid != target, !prompt.isEmpty, prompt.count <= 16_000 else {
            throw ComposerMentionError.unsupportedSource
        }
        let route = try await mentionRoute()
        _ = try await route.mentionSession(sid, requiresFork: false)
        _ = try await route.mentionSession(target, requiresFork: true)
        guard await route.currentRouteMode() == "connected", !Task.isCancelled else {
            throw ComposerMentionError.routeRequired
        }
        let body = try JSONEncoder().encode(["fork_from_sid": target, "prompt": prompt])
        do {
            let response = try await route.directResourceResponse(.init(
                segments: ["api", "claudes", sid, "spawn-subagent"], query: [], method: "POST",
                body: body, contentType: nil, headers: [:], rawText: false, timeout: 30, includeToken: true))
            if [400, 404, 409, 422].contains(response.status) {
                throw Self.messageForkRejection(status: response.status, data: response.data)
            }
            let worker = try route.decode(SessionWorker.self, from: response.data, status: response.status)
            guard worker.parentSid == sid, worker.branchedFromSid == target, worker.id > 0 else {
                throw ComposerMentionError.uncertain
            }
            return worker
        } catch {
            // A structured 4xx is a definite rejection, not an ambiguous
            // transport outcome. Preserve its bounded actionable explanation.
            if let failure = error as? Failure {
                switch failure {
                case .messageForkRejected, .messageForkRequiresLocalExecutor: throw failure
                default: break
                }
            }
            if Self.sendResultIsUncertain(error) { throw ComposerMentionError.uncertain }
            throw error
        }
    }

    func verifiedMentionArtifacts(_ sid: String, ids: [String]) async throws -> String {
        struct Plugin: Decodable { let running: Bool; let hasHttp: Bool }
        struct List: Decodable { let artifacts: [ComposerArtifact] }
        let route = try await mentionRoute()
        _ = try await route.mentionSession(sid, requiresFork: false)
        let plugin: Plugin = try await route.directMentionRead(["api", "plugins", "artifacts"])
        guard plugin.running, plugin.hasHttp else { throw ComposerMentionError.unknownArtifact }
        let result: List = try await route.directMentionRead(["plugins", "artifacts", "api", "sessions", sid, "artifacts"])
        return try ChatArtifactReference.explicitContext(session: sid, ids: ids, available: result.artifacts)
    }

    struct NoContent: Decodable {}

    func stopSession(_ sid: String) async throws {
        struct Receipt: Decodable { let killed: Bool }
        let result: Receipt = try await request(["api", "claudes", sid, "kill"],
                                                query: [.init(name: "sig", value: "TERM")], method: "POST")
        guard result.killed else { throw Failure.invalidResponse }
    }

    func deleteSession(_ sid: String) async throws {
        let _: NoContent = try await request(["api", "claudes", sid], method: "DELETE")
    }

    func messageLink(in sid: String, messageID: String) -> URL? {
        guard !sid.isEmpty, !messageID.isEmpty,
              var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let componentCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let session = sid.addingPercentEncoding(withAllowedCharacters: componentCharacters),
              let event = messageID.addingPercentEncoding(withAllowedCharacters: componentCharacters) else { return nil }
        if !parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath += "/" }
        parts.percentEncodedFragment = "tab=claudes&claude=\(session)&event=\(event)"
        return parts.url
    }

    /// Matches the desktop Notebook plugin's normal /n/<id> permalink.
    /// Keep the configured reverse-proxy path, but never put credentials,
    /// server query parameters or fragments on the clipboard.
    func notebookLink(_ id: String) -> URL? {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard (6...64).contains(id.utf8.count), id.unicodeScalars.allSatisfy(allowed.contains),
              var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              parts.host != nil else { return nil }
        parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
        if !parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath += "/" }
        parts.percentEncodedPath += "plugins/notebook/n/" + id
        return parts.url
    }

    struct NotebookNote: Decodable {
        let id: String?
        let title: String?
        let content: String?
        var folder: String? = nil
        var rev: Int? = nil
        var merged: Bool? = nil
    }

    struct NotebookEntry: Decodable, Identifiable, Hashable {
        let id: String
        let title: String?
        let folder: String?
        let excerpt: String?
        let updatedAt: Double?
    }

    struct NotebookFolder: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
    }

    private var notebookRoot: [String] { ["plugins", "notebook", "api"] }

    #if canImport(Darwin)
    /// Use the established authenticated, scoped stream transport. Notebook
    /// is direct-only; never attempt to turn SSE into a Bridge operation.
    func notebookEventLines() async throws -> LiveLines {
        guard await currentRouteMode() == "connected" else { throw Failure.invalidResponse }
        if hasDeferredNormalRoute {
            guard let resolved = await materializedNormalRoute() else { throw Failure.invalidResponse }
            return try await resolved.notebookEventLines()
        }
        let cap = 32 * 1024
        guard var request = makeRequest(notebookRoot + ["events"], query: [], body: nil, streaming: true)
        else { throw Failure.invalidURL }
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.timeoutInterval = 60
        #if canImport(Network)
        if (baseURL.scheme == "http" || scopedProxy != nil), usesNativeTransport {
            let exchange = try await PlainTextTransport.eventStream(request, maxLineBytes: cap, proxy: scopedProxy)
            guard exchange.status == 200 else { throw Failure.http(exchange.status) }
            guard exchange.headers["content-type"]?.split(separator: ";").first?.lowercased() == "text/event-stream"
            else { throw Failure.invalidResponse }
            return LiveLines(wrapping: exchange.stream)
        }
        #endif
        let bytes = try await urlSessionLive(request)
        var iterator = bytes.makeAsyncIterator()
        return LiveLines(pull: {
            var line = Data()
            var received = false
            while let byte = try await iterator.next() {
                received = true
                if byte == 10 { break }
                guard line.count < cap else { throw Failure.invalidResponse }
                line.append(byte)
            }
            guard received else { return nil }
            if line.last == 13 { line.removeLast() }
            return String(decoding: line, as: UTF8.self)
        })
    }
    #endif

    func notebookEntries(query: String) async throws -> [NotebookEntry] {
        struct Reply: Decodable { let notes: [NotebookEntry] }
        let reply: Reply = try await request(notebookRoot + ["notes"], query: [.init(name: "q", value: query)])
        return reply.notes
    }

    func notebookFolders() async throws -> [NotebookFolder] {
        struct Reply: Decodable { let folders: [NotebookFolder] }
        let reply: Reply = try await request(notebookRoot + ["folders"])
        return reply.folders
    }

    func notebookNote(_ id: String) async throws -> NotebookNote {
        let note: NotebookNote = try await request(notebookRoot + ["notes", id])
        guard note.id == id, note.content != nil else { throw Failure.invalidResponse }
        return note
    }

    func ensureSessionNotebook(_ session: Conversation) async throws -> NotebookNote {
        struct Reply: Decodable { let note: NotebookNote }
        let reply: Reply = try await request(notebookRoot + ["notes", "ensure-session"], body: JSONEncoder().encode([
            "sid": session.id, "title": session.displayTitle, "fallback_content": session.notes ?? ""
        ]))
        guard reply.note.id == session.id else { throw Failure.invalidResponse }
        return try await notebookNote(session.id)
    }

    func updateNotebookNote(_ note: NotebookNote, title: String?, content: String) async throws -> NotebookNote {
        struct Edit: Encodable { let title: String?; let content: String; let rev: Int; let base_content: String }
        guard let id = note.id, let rev = note.rev, let base = note.content else { throw Failure.invalidResponse }
        let edit = Edit(title: title, content: content, rev: rev, base_content: base)
        let saved: NotebookNote = try await request(notebookRoot + ["notes", id], method: "PUT", body: JSONEncoder().encode(edit))
        guard saved.id == id, saved.content != nil, saved.rev != nil else { throw Failure.invalidResponse }
        return saved
    }

    func newNotebookNote(title: String, content: String, folder: String?) async throws -> NotebookNote {
        struct Input: Encodable {
            let title: String; let content: String; let folder: String?
            enum CodingKeys: CodingKey { case title, content, folder }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encode(title, forKey: .title); try c.encode(content, forKey: .content)
                if let folder { try c.encode(folder, forKey: .folder) } else { try c.encodeNil(forKey: .folder) }
            }
        }
        let note: NotebookNote = try await request(notebookRoot + ["notes"], body: JSONEncoder().encode(Input(title: title, content: content, folder: folder)))
        guard let id = note.id, !id.isEmpty else { throw Failure.invalidResponse }
        return note
    }

    struct NotebookAsset: Decodable {
        let name: String?
        let mime: String?
        let url: String
    }

    func uploadNotebookAsset(_ bytes: Data, filename: String, mime: String, in id: String) async throws -> NotebookAsset {
        guard !bytes.isEmpty, bytes.count <= ChatAttachment.maxBytes else { throw ChatAttachment.Failure.size }
        let safeName = String(filename.prefix(150).map { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) ? $0 : "_" })
        let type = mime.range(of: #"^[A-Za-z0-9.+_-]+/[A-Za-z0-9.+_-]+$"#, options: .regularExpression) != nil ? mime : "application/octet-stream"
        let boundary = "notebook-" + UUID().uuidString
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: \(type)\r\n\r\n".utf8)
        body.append(bytes)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let asset: NotebookAsset = try await request(notebookRoot + ["notes", id, "assets"],
                                                     method: "POST", body: body,
                                                     contentType: "multipart/form-data; boundary=" + boundary, timeout: 60)
        guard let route = NotebookAssetPath.segments(asset.url, noteID: id) else { throw Failure.invalidResponse }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let owner = route[3].addingPercentEncoding(withAllowedCharacters: allowed),
              let name = route[4].addingPercentEncoding(withAllowedCharacters: allowed) else { throw Failure.invalidResponse }
        return NotebookAsset(name: asset.name, mime: asset.mime, url: "assets/" + owner + "/" + name)
    }

    func downloadNotebookAsset(_ reference: String, noteID: String, to destination: URL) async throws {
        guard let segments = NotebookAssetPath.segments(reference, noteID: noteID) else { throw Failure.invalidURL }
        // The established router owns connectivity and auth. The typed route
        // cannot fetch an arbitrary host or another note's assets.
        try await downloadResource(segments, to: destination)
    }

    func moveNotebookNote(_ id: String, folder: String?) async throws {
        struct Input: Encodable {
            let folder: String?
            enum CodingKeys: CodingKey { case folder }
            func encode(to encoder: Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                if let folder { try c.encode(folder, forKey: .folder) } else { try c.encodeNil(forKey: .folder) }
            }
        }
        let _: NoContent = try await request(notebookRoot + ["notes", id, "folder"], method: "PUT", body: JSONEncoder().encode(Input(folder: folder)))
    }

    func deleteNotebookNote(_ id: String) async throws {
        let _: NoContent = try await request(notebookRoot + ["notes", id], method: "DELETE")
    }

    func saveNotebookFolder(id: String?, name: String) async throws {
        let _: NoContent = try await request(notebookRoot + ["folders"] + (id.map { [$0] } ?? []),
                                             method: id == nil ? "POST" : "PUT", body: JSONEncoder().encode(["name": name]))
    }

    func deleteNotebookFolder(_ id: String) async throws {
        let _: NoContent = try await request(notebookRoot + ["folders", id], method: "DELETE")
    }

    func prependMessageToSessionNotes(_ text: String, in session: Conversation) async throws {
        struct Ensure: Decodable { let note: NotebookNote }
        let root = ["plugins", "notebook", "api", "notes"]
        let ensurePayload = ["sid": session.id, "title": session.displayTitle, "fallback_content": session.notes ?? ""]
        let ensured: Ensure = try await request(root + ["ensure-session"], body: JSONEncoder().encode(ensurePayload))
        guard ensured.note.id == session.id else { throw Failure.invalidResponse }
        let note: NotebookNote = try await request(root + [session.id, "inject"], body: JSONEncoder().encode([
            "text": text, "position": "start"
        ]))
        guard note.id == session.id else { throw Failure.invalidResponse }
    }

    func createNotebookNote(from text: String) async throws -> NotebookNote {
        let line = text.split(whereSeparator: \.isNewline).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
        let stripped = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(
            of: #"^(?:#{1,6}|[-*+]|\d+[.)])\s+"#, with: "", options: .regularExpression
        )
        let title = stripped.isEmpty ? "Untitled" : (stripped.count > 80 ? String(stripped.prefix(79)) + "…" : stripped)
        let note: NotebookNote = try await request(["plugins", "notebook", "api", "notes"],
                                                   body: JSONEncoder().encode(["title": title, "content": text]))
        guard note.id?.isEmpty == false else { throw Failure.invalidResponse }
        return note
    }

    func spawnMessageFork(_ sid: String, through messageID: String, prompt: String, ask: Bool) async throws -> SessionWorker {
        struct Request: Encodable {
            let forkFromSid: String
            let forkUpToMessageId: String
            let prompt: String
            let title: String
            let injectResult: Bool
        }
        guard !sid.isEmpty, !messageID.isEmpty, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.invalidResponse
        }
        let title = (ask ? "Ask: " : "") + String((prompt.split(whereSeparator: \.isNewline).first ?? "").prefix(60))
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let body = try encoder.encode(Request(forkFromSid: sid, forkUpToMessageId: messageID,
                                              prompt: ask ? ComposerMode.ask.encode(prompt) : prompt,
                                              title: title, injectResult: !ask))
        let response = try await resourceResponse(["api", "claudes", sid, "spawn-subagent"],
                                                  query: [], method: "POST", body: body,
                                                  contentType: nil, headers: [:], rawText: false)
        if [400, 404, 409, 422].contains(response.status) {
            // FastAPI returns a detail string or a structured reason. Do not expose
            // raw HTML, internal paths, tokens or tracebacks in the conversation.
            throw Self.messageForkRejection(status: response.status, data: response.data)
        }
        let worker = try decode(SessionWorker.self, from: response.data, status: response.status)
        guard worker.parentSid == sid, worker.id > 0 else { throw Failure.invalidResponse }
        return worker
    }

    private static func messageForkRejection(status: Int, data: Data) -> Failure {
        struct Reply: Decodable {
            struct Reason: Decodable { let code: String?; let reason: String? }
            let detail: String?
            let structured: Reason?
            enum CodingKeys: String, CodingKey { case detail }
            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                detail = try? fields.decode(String.self, forKey: .detail)
                structured = try? fields.decode(Reason.self, forKey: .detail)
            }
        }
        let reply = data.count <= 16_384 ? try? JSONDecoder().decode(Reply.self, from: data) : nil
        let detail = (reply?.detail ?? reply?.structured?.reason ?? "").lowercased()
        if detail.contains("remote executor") || detail.contains("executor") && (detail.contains("offline") || detail.contains("verify")) {
            return .messageForkRequiresLocalExecutor
        }
        if detail.contains("invalid fork point") || detail.contains("fork_up_to_message_id") {
            return .messageForkRejected("The server no longer recognizes this message as a fork point. Choose a saved message in the current conversation history. Your question has been kept.")
        }
        if detail.contains("no conversation history") || detail.contains("no thread") || detail.contains("transcript not found") {
            return .messageForkRejected("The server cannot find the source conversation transcript. Wait for the current message to finish saving or choose a session with saved history.")
        }
        if detail.contains("transcript too large") {
            return .messageForkRejected("The source conversation exceeds the server’s fork size limit. Choose a shorter session.")
        }
        if detail.contains("recursive spawn") {
            return .messageForkRejected("A subagent cannot create another fork. Open the original parent conversation.")
        }
        if reply?.structured?.code == "runner_unavailable" || detail.contains("does not support fork") || detail.contains("unsupported fork strategy") {
            return .messageForkRejected("The current session runner cannot create a fork. Check its availability and fork support in the server settings.")
        }
        if status == 404 { return .messageForkRejected("The source conversation was not found on the server. Reopen the session and try again.") }
        return .messageForkRejected("The server rejected this fork (HTTP \(status)). Your question has been kept. Check the session’s runner, executor and saved history before retrying.")
    }

    /// User-confirmed recovery only, not an automatic fallback. The server
    /// inherits the session executor whenever its explicit field is empty.
    func selectLocalExecutorForMessageFork(_ sid: String) async throws {
        let current: Conversation = try await request(["api", "claudes", sid])
        guard current.id == sid, current.locked != true, let preference = current.subagentExecutorPref else {
            throw Failure.invalidResponse
        }
        guard !preference.isEmpty else { return }
        let saved: Conversation = try await request(["api", "claudes", sid], method: "PATCH",
                                                    body: JSONEncoder().encode(["subagent_executor_pref": ""]))
        guard saved.id == sid, saved.subagentExecutorPref == "" else { throw Failure.invalidResponse }
    }

    func sendToMessageFork(_ text: String, in sid: String, workerID: Int) async throws -> SessionWorker {
        let worker: SessionWorker = try await request(["api", "claudes", sid, "subagents", String(workerID), "send"],
                                                      body: JSONEncoder().encode(["text": text]))
        guard worker.parentSid == sid, worker.id == workerID else { throw Failure.invalidResponse }
        return worker
    }

    enum WorkerAction: String {
        case interrupt, release, redirect, takeControl = "take-control", returnControl = "return"
    }

    func manageWorker(_ action: WorkerAction, in sid: String, workerID: Int, text: String? = nil,
                      persistentLifecycle: Bool = false) async throws -> SessionWorker {
        // Release is never substituted with interrupt on older servers.
        guard workerID > 0, action != .release || persistentLifecycle else { throw Failure.invalidResponse }
        let payload: [String: String] = action == .release || action == .interrupt && persistentLifecycle
            ? ["reason": "user"] : (text.map { ["text": $0] } ?? [:])
        let worker: SessionWorker = try await request(["api", "claudes", sid, "subagents", String(workerID), action.rawValue],
                                                      body: JSONEncoder().encode(payload))
        guard worker.parentSid == sid, worker.id == workerID else { throw Failure.invalidResponse }
        return worker
    }

    func cancelWorkerQueuedMessage(in sid: String, workerID: Int, number: Int) async throws -> SessionWorker {
        struct Receipt: Decodable { let snapshot: SessionWorker }
        guard workerID > 0, number >= 0 else { throw Failure.invalidResponse }
        let receipt: Receipt = try await request(
            ["api", "claudes", sid, "subagents", String(workerID), "queue", String(number), "cancel"],
            body: JSONEncoder().encode([String: String]()))
        let snapshot = receipt.snapshot
        guard snapshot.parentSid == sid, snapshot.id == workerID else { throw Failure.invalidResponse }
        return snapshot
    }

    func pins(_ sid: String) async throws -> [ChatPin] {
        struct Page: Decodable { let pins: [ChatPin] }
        let page: Page = try await request(["api", "claudes", sid, "pins"])
        return page.pins
    }

    func pin(_ event: ChatEvent, in sid: String) async throws {
        struct Result: Decodable { let ok: Bool }
        guard let uuid = event.uuid else { throw Failure.invalidResponse }
        let body = ["uuid": uuid, "preview": String(event.text.prefix(400)), "text": event.text,
                    "role": event.role, "message_ts": event.timestamp]
        let result: Result = try await request(["api", "claudes", sid, "pins"], body: JSONEncoder().encode(body))
        guard result.ok else { throw Failure.invalidResponse }
    }

    func newConversation(title: String) async throws -> Conversation {
        let payload = ["title": title, "runner": "sdk"]
        return try await request(["api", "claudes"], body: JSONEncoder().encode(payload))
    }

    func groups() async throws -> [ConversationGroup] {
        struct Reply: Decodable { let groups: [ConversationGroup] }
        let reply: Reply = try await request(["api", "claudes", "groups"])
        return reply.groups
    }

    func createGroup(_ name: String) async throws -> ConversationGroup {
        try await request(["api", "claudes", "groups"], body: JSONEncoder().encode(["name": name]))
    }

    func moveConversation(_ sid: String, from old: String?, to group: String?) async throws {
        struct Reply: Decodable { let ok: Bool; let id: String; let groupId: String? }
        let payload = ["expected_group_id": old, "group_id": group]
        let reply: Reply = try await request(["api", "claudes", sid, "group"], method: "PATCH",
                                             body: JSONEncoder().encode(payload))
        guard reply.ok, reply.id == sid, reply.groupId == group else { throw Failure.invalidResponse }
    }

    func newSessionRunners() async throws -> [RunnerControls] {
        struct Reply: Decodable { let runners: [RunnerControls] }
        let reply: Reply = try await request(["api", "claudes", "runners"])
        return reply.runners
    }

    func newSessionModels(_ runner: String, refresh: Bool = false) async throws -> SessionModelCatalog {
        try await runnerModelCatalog(runner, refresh: refresh)
    }

    func environmentProfileNames() async throws -> [String] {
        struct Reply: Decodable { let names: [String] }
        let reply: Reply = try await request(["api", "settings", "env-profiles", "names"])
        return reply.names
    }

    func workspaceDirectories(_ path: String = "") async throws -> WorkspaceDirectory {
        try await request(["api", "claudes", "browse-dirs"], query: [.init(name: "path", value: path)])
    }

    func newConversation(_ options: NewConversationOptions) async throws -> Conversation {
        guard options.workspaceDir == nil || options.envProfile == nil else { throw Failure.invalidResponse }
        if let workspace = options.workspaceDir {
            _ = try await workspaceDirectories(workspace)
        }
        let route = options.workspaceDir == nil ? ["api", "claudes"] : ["api", "claudes", "import"]
        return try await request(route, body: JSONEncoder().encode(options))
    }

    func rename(_ sid: String, to title: String) async throws -> Conversation {
        try await updateConversationTitle(sid, patch: .init(title: title, titleLocked: nil))
    }

    func updateConversationTitle(_ sid: String, patch: ConversationTitlePatch) async throws -> Conversation {
        guard patch.hasChanges,
              patch.title.map({ !$0.isEmpty && $0.unicodeScalars.count <= 200 &&
                  $0.trimmingCharacters(in: .whitespacesAndNewlines) == $0 }) != false else {
            throw Failure.invalidResponse
        }
        let updated: Conversation = try await request(["api", "claudes", sid], method: "PATCH",
                                                      body: JSONEncoder().encode(patch))
        guard updated.id == sid,
              patch.title.map({ updated.title == $0 }) != false else { throw Failure.invalidResponse }
        if let keep = patch.titleLocked, updated.titleLocked != keep {
            throw ConversationTitleIssue.keepNotConfirmed
        }
        return updated
    }

    func setStarred(_ starred: Bool, for sid: String) async throws -> Bool {
        struct Response: Decodable { let ok: Bool; let id: String; let starred: Bool }
        let response: Response = try await request(["api", "claudes", sid, "star"], method: "PATCH",
                                                   body: JSONEncoder().encode(["starred": starred]))
        guard response.ok, response.id == sid else { throw Failure.invalidResponse }
        return response.starred
    }

    func unpin(_ uuid: String, in sid: String) async throws {
        struct Response: Decodable { let ok: Bool }
        let response: Response = try await request(["api", "claudes", sid, "pins", uuid], method: "DELETE")
        guard response.ok else { throw Failure.invalidResponse }
    }

    struct MessageSearchHit: Decodable, Identifiable {
        struct ID: Hashable {
            let sessionID: String
            let eventID: String
        }

        let sessionID: String
        let eventID: String?
        let snippet: String?
        let role: String?

        var id: ID { ID(sessionID: sessionID, eventID: eventID ?? "") }

        enum CodingKeys: String, CodingKey {
            case sessionID = "sid"
            case eventID = "eventUuid"
            case snippet, role
        }
    }

    func searchMessages(_ text: String) async throws -> [MessageSearchHit] {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.unicodeScalars.count >= 2 else { return [] }
        struct Response: Decodable {
            let results: [MessageSearchHit]
            let ok: Bool?
        }
        let response: Response = try await request(["api", "claudes", "search"], query: [
            .init(name: "q", value: term), .init(name: "limit", value: "50"),
        ])
        guard response.ok != false else { throw Failure.invalidResponse }
        var seen = Set<MessageSearchHit.ID>()
        return response.results.filter {
            !$0.sessionID.isEmpty && !$0.id.eventID.isEmpty && seen.insert($0.id).inserted
        }
    }

    func conversations(includeAwaitingHistory: Bool = false) async throws -> [Conversation] {
        struct Page: Decodable { let sessions: [Conversation] }
        let query = includeAwaitingHistory ? [] : [URLQueryItem(name: "light", value: "true")]
        let page: Page = try await request(["api", "claudes"], query: query)
        return page.sessions
    }

    func addGlobalFileReference(_ selected: GlobalFile, to target: Conversation) async throws -> String {
        guard target.canReceiveFileReference else { throw GlobalFileReferenceError.destinationChanged }
        let current: Conversation = try await request(["api", "claudes", target.id])
        guard current.id == target.id, current.title == target.title, current.canReceiveFileReference else {
            throw GlobalFileReferenceError.destinationChanged
        }
        let file = try await globalFile(id: selected.id)
        guard file.id == selected.id, file.filename == selected.filename, file.sha256 == selected.sha256,
              file.size == selected.size,
              let url = makeRequest(["api", "files", file.id, "download"], query: [], body: nil)?.url else {
            throw GlobalFileReferenceError.fileChanged
        }
        struct Reference: Encodable {
            let filename: String
            let fileID: String
            let size: Int64
            let downloadURL: URL
        }
        struct Seed: Encodable {
            let filename: String
            let content: String
            let unique: Bool
        }
        struct Receipt: Decodable { let filename: String }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let reference = Reference(filename: file.filename, fileID: file.id, size: file.size, downloadURL: url)
        let filename = "task-manager-file-" + UUID().uuidString.lowercased() + ".json"
        let payload = Seed(filename: filename, content: String(decoding: try encoder.encode(reference), as: UTF8.self),
                           unique: true)
        let data = try encoder.encode(payload)
        try Task.checkCancellation()
        do {
            let receipt: Receipt = try await request(["api", "claudes", target.id, "seed-file"],
                                                      method: "POST", body: data)
            guard receipt.filename == filename else { throw GlobalFileReferenceError.unknownReceipt }
            return receipt.filename
        } catch let Failure.http(status) where [400, 401, 403, 404, 409, 422].contains(status) {
            throw Failure.http(status)
        } catch {
            throw GlobalFileReferenceError.unknownReceipt
        }
    }

    func sessionMemory(_ sid: String) async throws -> SessionMemoryIndex {
        try await request(["api", "claudes", sid, "memory"])
    }

    func sessionMemoryFile(_ sid: String, filename: String) async throws -> SessionMemoryDocument {
        guard !filename.isEmpty, !filename.contains("/"), filename != ".", filename != ".." else { throw Failure.invalidURL }
        return try await request(["api", "claudes", sid, "memory", filename])
    }

    func sessionTimeline(_ sid: String) async throws -> SessionTimelineDocument {
        try await request(["api", "claudes", sid, "timeline"])
    }

    func sessionReportDates(_ sid: String) async throws -> [SessionReportDate] {
        struct CalendarResponse: Decodable { let dates: [SessionReportDate] }
        let result: CalendarResponse = try await request(["api", "claudes", sid, "reports"])
        return result.dates
    }

    func sessionReport(_ sid: String, day: String) async throws -> SessionReportDocument {
        guard day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { throw Failure.invalidURL }
        return try await request(["api", "claudes", sid, "reports", day])
    }

    func history(_ sid: String, before: String? = nil) async throws -> ChatPage {
        var query = [URLQueryItem(name: "limit", value: "50")]
        if let before { query.append(.init(name: "before", value: before)) }
        return try await request(["api", "claudes", sid, "messages"], query: query)
    }

    func conversationPreview(_ sid: String) async throws -> String? {
        let page: ChatPage = try await request(["api", "claudes", sid, "messages"], query: [
            .init(name: "limit", value: "12"), .init(name: "max_field_bytes", value: "8000"),
        ])
        for event in page.messages.reversed() where ["assistant", "user", "human"].contains(event.role) {
            let displayed = event.role == "assistant" ? event.text : ChatArtifactReference.plainDisplay(event.text)
            let trimmed = displayed.trimmingCharacters(in: .whitespacesAndNewlines)
            if event.role != "assistant",
               trimmed.range(of: #"^<(?:task-notification|bg-event|bg-task-result|task-done|bg-intervention|bg-task-progress|bg-review|subagent-result|subagent-reminder)(?=[\s>])"#, options: .regularExpression) != nil {
                continue
            }
            let normalized = String(trimmed.prefix(600))
                .split(whereSeparator: \.isNewline)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("|") }
                .map { $0.replacingOccurrences(of: #"^\s{0,3}(?:#{1,6}\s+|>\s*)"#,
                                               with: "", options: .regularExpression) }
                .joined(separator: " ")
            let markdown = try? AttributedString(markdown: normalized,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            let prose = markdown.map { String($0.characters) } ?? normalized
            let snippet = prose.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !snippet.isEmpty { return snippet }
        }
        return nil
    }

    func composerWatchers(_ sid: String) async throws -> ComposerWatchers {
        try await request(["api", "claudes", sid])
    }

    func artifactViewerURL(session sid: String, artifact id: String? = nil) -> URL? {
        guard !sid.isEmpty,
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let mount = components.percentEncodedPath
        components.percentEncodedPath = (mount.hasSuffix("/") ? String(mount.dropLast()) : mount) + "/plugins/artifacts/"
        components.queryItems = [
            .init(name: "v", value: "0.4.9"), .init(name: "embed", value: "1"),
            .init(name: "sid", value: sid), .init(name: "artifact", value: id ?? ""),
        ]
        // The plugin reads URLSearchParams, which decodes a literal + as a
        // space, unlike Foundation URLComponents.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url, Self.sameOrigin(url, baseURL) else { return nil }
        return url
    }

    func composerArtifacts(_ sid: String) async throws -> [ComposerArtifact] {
        struct Plugin: Decodable { let running: Bool; let hasHttp: Bool }
        struct List: Decodable { let artifacts: [ComposerArtifact] }
        let plugin: Plugin = try await request(["api", "plugins", "artifacts"])
        guard plugin.running, plugin.hasHttp else { return [] }
        let result: List = try await request(["plugins", "artifacts", "api", "sessions", sid, "artifacts"])
        return result.artifacts
    }

    func composerQueue(_ sid: String) async throws -> ComposerQueue {
        try await request(["api", "claudes", sid, "queue"])
    }

    func popQueuedMessage(in sid: String) async throws -> (message: String, count: Int) {
        let reply: QueueMutation = try await request(["api", "claudes", sid, "queue", "last"], method: "DELETE")
        guard let message = reply.message, !message.isEmpty else { throw Failure.invalidResponse }
        return (message, reply.count)
    }

    func clearComposerQueue(_ sid: String) async throws {
        let _: QueueMutation = try await request(["api", "claudes", sid, "queue"], method: "DELETE")
    }

    func enqueue(_ text: String, in sid: String) async throws -> ComposerQueue {
        try await request(["api", "claudes", sid, "queue"], body: JSONEncoder().encode(["message": text]))
    }

    /// The caller can distinguish a proven pre-dispatch failure from a lost
    /// acknowledgement. Never mark a new message ambiguous if it never left.
    protocol DefinitelyNotDispatched: Error {
        var definitelyNotDispatched: Bool { get }
    }

    struct BeforeDispatchFailure: LocalizedError, DefinitelyNotDispatched {
        let underlying: Error
        var definitelyNotDispatched: Bool { true }
        var errorDescription: String? { "Message not sent: " + underlying.localizedDescription }
    }

    /// POST has no idempotency key on the current server. A transport error
    /// or server-side timeout cannot tell us whether the runner received it.
    static func sendResultIsUncertain(_ error: Error) -> Bool {
        if error is ChatFailure || (error as? DefinitelyNotDispatched)?.definitelyNotDispatched == true { return false }
        switch error {
        case Failure.http(let status): return status == 408 || status >= 500
        case Failure.invalidURL: return false
        case Failure.invalidResponse: return true
        default: return true
        }
    }

    func send(_ text: String, to sid: String) async throws {
        struct Result: Decodable { let ok: Bool }
        let result: Result = try await request(["api", "claudes", sid, "sdk", "message"],
                                               body: JSONEncoder().encode(["text": text]), timeout: 60)
        guard result.ok else { throw ChatFailure.resume }
    }

    /// Live-feed lines as strings, choosing the transport by scheme:
    /// `https://` uses URLSession (system ATS + explicit trust evaluation);
    /// `http://` uses the raw-TCP engine so no ATS relaxation is needed.
    struct LiveLines: AsyncSequence {
        typealias Element = String
        let pull: () async throws -> String?

        struct AsyncIterator: AsyncIteratorProtocol {
            let pull: () async throws -> String?
            mutating func next() async throws -> String? { try await pull() }
        }

        func makeAsyncIterator() -> AsyncIterator { AsyncIterator(pull: pull) }

        init(pull: @escaping () async throws -> String?) { self.pull = pull }

        init<S: AsyncSequence>(wrapping sequence: S) where S.Element == String {
            var iterator = sequence.makeAsyncIterator()
            self.pull = { try await iterator.next() }
        }
    }

    #if canImport(Darwin)
    func liveLines(_ sid: String) async throws -> LiveLines {
        guard await currentRouteMode() == "connected" else { throw Failure.invalidResponse }
        guard var request = streamRequest(sid) else { throw Failure.invalidURL }
        request.timeoutInterval = 60
        #if canImport(Network)
        if (baseURL.scheme == "http" || scopedProxy != nil), usesNativeTransport {
            let exchange = try await PlainTextTransport.eventStream(request, proxy: scopedProxy)
            guard exchange.status == 200 else { throw Failure.http(exchange.status) }
            return LiveLines(wrapping: exchange.stream)
        }
        #endif
        return LiveLines(wrapping: try await urlSessionLive(request).lines)
    }

    func pluginLogLines(_ id: String) async throws -> LiveLines {
        guard await currentRouteMode() == "connected" else { throw Failure.invalidResponse }
        let cap = 256 * 1024
        guard var request = makeRequest(["api", "plugins", id, "logs", "stream"], query: [], body: nil, streaming: true)
        else { throw Failure.invalidURL }
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 60
        #if canImport(Network)
        if (baseURL.scheme == "http" || scopedProxy != nil), usesNativeTransport {
            let exchange = try await PlainTextTransport.eventStream(request, maxLineBytes: cap, proxy: scopedProxy)
            guard exchange.status == 200 else { throw Failure.http(exchange.status) }
            guard exchange.headers["content-type"]?.split(separator: ";").first?.lowercased() == "text/event-stream"
            else { throw Failure.invalidResponse }
            return LiveLines(wrapping: exchange.stream)
        }
        #endif
        let bytes = try await urlSessionLive(request)
        var iterator = bytes.makeAsyncIterator()
        return LiveLines(pull: {
            var line = Data()
            var received = false
            while let byte = try await iterator.next() {
                received = true
                if byte == 10 { break }
                guard line.count < cap else { throw Failure.invalidResponse }
                line.append(byte)
            }
            guard received else { return nil }
            if line.last == 13 { line.removeLast() }
            return String(decoding: line, as: UTF8.self)
        })
    }

    private func streamRequest(_ sid: String) -> URLRequest? {
        guard var request = makeRequest(["api", "claudes", sid, "jsonl-stream"], query: [], body: nil, streaming: true)
        else { return nil }
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }

    private func urlSessionLive(_ request: URLRequest) async throws -> URLSession.AsyncBytes {
        let (bytes, response) = try await transport.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard http.statusCode == 200 else { throw Failure.http(http.statusCode) }
        guard response.mimeType == "text/event-stream" else { throw Failure.invalidResponse }
        return bytes
    }
    #endif

    /// Synthetic, strictly bounded bridge-only operation. The host handles
    /// this locally via the configured authenticated connection; it is not a
    /// new service endpoint and never reads a cached transcript as authority.
    func bridgePendingInteractions(in sid: String, runner: String) async throws -> BridgeInteractionFrames {
        guard ["sdk", "codex", "pi"].contains(runner) else { throw Failure.invalidResponse }
        return try await request(["api","claudes",sid,"bridge-interactions"],
                                 query: [.init(name: "runner", value: runner)], timeout: 15)
    }

    func answerBridgeInteraction(in sid: String, selection: BridgeInteractionSelection) async throws {
        struct Reply: Decodable { let ok: Bool }
        let reply: Reply = try await request(["api","claudes",sid,"bridge-interactions"],
            method: "POST", body: try JSONEncoder().encode(selection), timeout: 20)
        guard reply.ok else { throw ChatPermissionIssue.noLongerConfirmed }
    }

#if canImport(Darwin)
    private func directPendingInteractions(in sid: String, runner: String) async throws -> BridgeInteractionFrames {
        let state = try await sessionState(sid, runner: runner, timeout: 4)
        // The service's stream can implicitly start a runner. Never attach
        // to a known stopped or locked session merely to inspect a card.
        guard state.running, !state.locked else { throw ChatPermissionIssue.noLongerConfirmed }
        let collector = BridgeInteractionCollector()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                let lines = try await liveLines(sid)
                for try await line in lines {
                    try Task.checkCancellation()
                    await collector.accept(line)
                }
            }
            group.addTask { try await Task.sleep(for: .seconds(3)) }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
        let current = try await sessionState(sid, runner: runner, timeout: 4)
        guard current.running, !current.locked else { throw ChatPermissionIssue.noLongerConfirmed }
        return await collector.snapshot()
    }

    private func verifiedInteractiveAnswer(in sid: String, selection: BridgeInteractionSelection) async throws {
        guard ["sdk", "codex", "pi"].contains(selection.runner), !selection.id.isEmpty,
              selection.id.utf8.count <= 256 else { throw ChatPermissionIssue.noLongerConfirmed }
        // Re-verify the exact live request at execution time, not at the
        // moment a phone read its last CloudKit snapshot. It may have already
        // been answered on another device. Never automatically retry.
        let live = try await directPendingInteractions(in: sid, runner: selection.runner)
        if selection.kind == "permission", selection.runner != "pi",
           let request = live.permissions.first(where: { $0.id == selection.id && $0.tool == selection.tool }),
           let behavior = selection.behavior, ["allow","deny"].contains(behavior),
           selection.value == nil, selection.confirmed == nil, selection.cancelled == nil {
            guard request.tool != "AskUserQuestion" || behavior == "deny",
                  selection.mode == nil || (request.tool == "ExitPlanMode" && behavior == "allow" && selection.mode == "default"),
                  behavior == "deny" ? selection.content != nil : selection.content == nil
            else { throw ChatPermissionIssue.noLongerConfirmed }
            try await answerChatPermission(in: sid, toolUseID: request.id, allow: behavior == "allow",
                                           mode: selection.mode, content: selection.content)
        } else if selection.kind == "runner", selection.runner == "pi",
                  selection.tool == nil, selection.behavior == nil, selection.mode == nil, selection.content == nil,
                  let question = live.questions.first(where: { $0.id == selection.id }) {
            let choice: RunnerQuestion.Choice
            if let value = selection.value, selection.confirmed == nil, selection.cancelled == nil { choice = .value(value) }
            else if let confirmed = selection.confirmed, selection.value == nil, selection.cancelled == nil { choice = .confirmed(confirmed) }
            else if selection.cancelled == true, selection.value == nil, selection.confirmed == nil { choice = .cancelled }
            else { throw ChatPermissionIssue.noLongerConfirmed }
            guard question.accepts(choice) else { throw ChatPermissionIssue.noLongerConfirmed }
            try await answerRunnerQuestion(in: sid, request: question, choice: choice)
        } else { throw ChatPermissionIssue.noLongerConfirmed }
    }
#endif

    func answerChatPermission(in sid: String, toolUseID: String, allow: Bool,
                              mode: String? = nil, content: String? = nil) async throws {
        struct Reply: Decodable { let ok: Bool }
        var fields = ["tool_use_id": toolUseID, "behavior": allow ? "allow" : "deny"]
        if let mode { fields["mode"] = mode }
        if let content { fields["content"] = content }
        let response: Reply = try await request(["api", "claudes", sid, "sdk", "answer"],
                                                method: "POST", body: try JSONEncoder().encode(fields))
        guard response.ok else { throw ChatPermissionIssue.noLongerConfirmed }
    }

    func answerRunnerQuestion(in sid: String, request question: RunnerQuestion,
                              choice: RunnerQuestion.Choice) async throws {
        struct Reply: Decodable { let ok: Bool }
        guard let answer = question.answer(choice) else { throw Failure.invalidResponse }
        let result: Reply = try await request(["api", "claudes", sid, "runner", "ui-answer"],
                                              method: "POST", body: try JSONEncoder().encode(answer))
        guard result.ok else { throw ChatPermissionIssue.noLongerConfirmed }
    }

    func request<Value: Decodable>(
        _ segments: [String], query: [URLQueryItem] = [], method: String? = nil, body: Data? = nil,
        contentType: String? = nil, headers: [String: String] = [:], rawText: Bool = false, timeout: TimeInterval = 15,
        bridgePresentationOnly: Bool = false
    ) async throws -> Value {
        let result = try await resourceResponse(segments, query: query, method: method, body: body,
                                                contentType: contentType, headers: headers, rawText: rawText, timeout: timeout,
                                                bridgePresentationOnly: bridgePresentationOnly)
        if rawText {
            guard (200..<300).contains(result.status) else { throw Failure.http(result.status) }
            guard let decoded = String(bytes: result.data, encoding: .utf8), let text = decoded as? Value else { throw Failure.invalidResponse }
            return text
        }
        return try decode(Value.self, from: result.data, status: result.status)
    }

    struct ExecutorLogPage {
        let data: Data
        let nextOffset: Int?
        let startOffset: Int?
        let endOfLog: Bool
        let status: String?
    }

    func executorRunLogPage(id: String, tabToken: String, offset: Int?) async throws -> ExecutorLogPage {
        let limit = 64 * 1024
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        query.append(offset.map { URLQueryItem(name: "offset", value: String($0)) }
                     ?? URLQueryItem(name: "tail", value: String(limit)))
        let r = try await resourceResponse(["api", "exec_runs", id, "log"], query: query,
                                           method: "GET", body: nil, contentType: nil,
                                           headers: tabToken.isEmpty ? [:] : ["X-Tab-Token": tabToken], rawText: true)
        guard r.status == 200 else { throw Failure.http(r.status) }
        guard r.data.count <= limit else { throw Failure.invalidResponse }
        let fields = r.headers
        guard let start = fields["x-exec-run-offset"].flatMap(Int.init),
              let next = fields["x-exec-run-next-offset"].flatMap(Int.init),
              let eof = fields["x-exec-run-eof"], eof == "0" || eof == "1" else {
            // Older server/fixture: allow one snapshot, never invent byte offsets.
            guard offset == nil else { throw Failure.invalidResponse }
            return ExecutorLogPage(data: r.data, nextOffset: nil, startOffset: nil, endOfLog: true, status: nil)
        }
        guard start >= 0, next >= start, next - start == r.data.count,
              offset == nil || offset == start else { throw Failure.invalidResponse }
        let rawStatus = fields["x-exec-run-status"]
        let known = ["queued", "running", "done", "failed", "killed", "offline", "timeout",
                     "timed_out", "cancelled", "canceled", "error"]
        return ExecutorLogPage(data: r.data, nextOffset: next, startOffset: start, endOfLog: eof == "1",
                               status: rawStatus.flatMap { known.contains($0) ? $0 : nil })
    }

    func resourceResponse(
        _ segments: [String], query: [URLQueryItem], method: String?, body: Data?,
        contentType: String?, headers: [String: String], rawText: Bool, timeout: TimeInterval = 15, includeToken: Bool = true,
        bridgePresentationOnly: Bool = false
    ) async throws -> ResourceResult {
        let call = ResourceCall(segments: segments, query: query, method: method, body: body,
                                contentType: contentType, headers: headers, rawText: rawText,
                                timeout: timeout, includeToken: includeToken, bridgePresentationOnly: bridgePresentationOnly)
        guard selectionActive else { throw CancellationError() }
        if let resourceRouter { return try await resourceRouter(call) }
        return try await directResourceResponse(call)
    }

    func directResourceResponse(_ call: ResourceCall) async throws -> ResourceResult {
        guard selectionActive, !usesExplicitBridge else { throw URLError(.unsupportedURL) }
        if call.httpMethod.uppercased() != "GET", let directMutationFence { try await directMutationFence(call) }
        let (segments, query, method, body, contentType, headers, rawText, timeout, includeToken) =
            (call.segments, call.query, call.method, call.body, call.contentType, call.headers,
             call.rawText, call.timeout, call.includeToken)
        #if canImport(Darwin)
        if segments.count == 4, segments[0...1] == ["api", "claudes"], segments[3] == "bridge-interactions" {
            guard includeToken, headers.isEmpty, !rawText,
                  contentType == nil || contentType == "application/json" else { throw Failure.invalidURL }
            let sid = segments[2]
            if (method ?? "GET") == "GET", body == nil, query.count == 1,
               query[0].name == "runner", let runner = query[0].value,
               ["sdk", "codex", "pi"].contains(runner) {
                do {
                    let value = try await directPendingInteractions(in: sid, runner: runner)
                    return (200, try JSONEncoder().encode(value), [:])
                } catch ChatPermissionIssue.noLongerConfirmed {
                    return (409, Data(), [:])
                }
            }
            if method == "POST", query.isEmpty, let body, body.count <= 128 * 1024 {
                let selection = try JSONDecoder().decode(BridgeInteractionSelection.self, from: body)
                do {
                    try await verifiedInteractiveAnswer(in: sid, selection: selection)
                    return (200, Data(#"{"ok":true}"#.utf8), [:])
                } catch ChatPermissionIssue.noLongerConfirmed {
                    return (409, Data(), [:])
                }
            }
            throw Failure.invalidURL
        }
        #endif
        guard var request = makeRequest(segments, query: query, body: body) else { throw Failure.invalidURL }
        if !includeToken { request.setValue(nil, forHTTPHeaderField: "Authorization") }
        request.timeoutInterval = timeout
        let allowed = Set(["x-tab-token", "x-settings-token", "content-range"])
        for (name, value) in headers {
            guard allowed.contains(name.lowercased()), !value.contains("\r"), !value.contains("\n") else {
                throw Failure.invalidURL
            }
            // The gateway itself owns X-Tab-Token. A target executor lock
            // cannot be expressed separately by the current proxy API.
            if executorProxy != nil, name.lowercased() == "x-tab-token" { throw Failure.executorLockNestedTab }
            request.setValue(value, forHTTPHeaderField: name)
        }
        if segments.starts(with: ["api", "settings"]) {
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        }
        if let method { request.httpMethod = method }
        if rawText { request.setValue("text/plain, */*;q=0.8", forHTTPHeaderField: "Accept") }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        else if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        #if canImport(Network)
        // Plaintext `http://` never touches URLSession: ATS therefore never
        // applies and does not need relaxing. The URL (and its typed path
        // prefix, query and same-origin credential rule) comes straight from
        // `makeRequest`, so the wire target always matches what the
        // URLSession path would have produced.
        if (baseURL.scheme == "http" || scopedProxy != nil), usesNativeTransport {
            let response = try await PlainTextTransport.perform(request, timeout: timeout, proxy: scopedProxy)
            return (response.status, response.body, response.headers)
        }
        #endif
        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        let responseHeaders = http.allHeaderFields.reduce(into: [String: String]()) { result, field in
            if let name = field.key as? String, let value = field.value as? String {
                result[name.lowercased()] = value
            }
        }
        return (http.statusCode, data, responseHeaders)
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from data: Data, status: Int) throws -> Value {
        guard (200..<300).contains(status) else { throw Failure.http(status) }
        if status == 204, type == NoContent.self, let receipt = NoContent() as? Value { return receipt }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(Value.self, from: data)
        } catch {
            throw Failure.invalidResponse
        }
    }

    private func makeRequest(_ segments: [String], query: [URLQueryItem], body: Data?, streaming: Bool = false) -> URLRequest? {
        guard selectionActive, !hasDeferredNormalRoute else { return nil } // never send via the placeholder or revoked route
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_~"))
        var path = ""
        for segment in segments {
            guard let encoded = segment.addingPercentEncoding(withAllowedCharacters: allowed),
                  !encoded.isEmpty, segment != ".", segment != ".." else { return nil }
            path += "/" + encoded
        }
        let routeBase = streaming ? (executorProxy?.address.streamBase ?? baseURL) : baseURL
        guard var parts = URLComponents(url: routeBase, resolvingAgainstBaseURL: false) else { return nil }
        parts.percentEncodedPath += path
        parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url, Self.sameOrigin(url, baseURL) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let executorProxy {
            guard executorProxy.authorize(&request, targetToken: token, streaming: streaming) else { return nil }
        } else if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body.isEmpty ? Data("{}".utf8) : body
        }
        return request
    }

    #if canImport(Network) && canImport(Darwin)
    func executorArtifactResponse(_ incoming: URLRequest) async throws -> PlainTextTransport.Response {
        var request = incoming
        guard let executorProxy, executorProxy.authorize(&request, targetToken: token, streaming: false),
              ["GET", "HEAD"].contains(request.httpMethod ?? "") else { throw Failure.invalidURL }
        let cap = 32 * 1024 * 1024
        if baseURL.scheme == "http" {
            return try await PlainTextTransport.perform(request, timeout: 20, maxBodyBytes: cap)
        }
        request.timeoutInterval = 20
        let (bytes, response) = try await transport.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        var body = Data()
        for try await byte in bytes {
            guard body.count < cap else { throw Failure.invalidResponse }
            body.append(byte)
        }
        let headers = http.allHeaderFields.reduce(into: [String: String]()) { result, item in
            if let key = item.key as? String, let value = item.value as? String { result[key.lowercased()] = value }
        }
        return .init(status: http.statusCode, headers: headers, body: body)
    }
    #endif

    private static let session = makeSession()

    private static func makeSession(configure: (URLSessionConfiguration) -> Void = { _ in }) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configure(configuration)
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// Transport guard for the URLSession (HTTPS) path.
    ///
    /// HTTPS runs under the full system ATS policy — the app ships no ATS
    /// relaxation (`AppInfo.plist` only sets `NSAllowsLocalNetworking` for
    /// loopback fixtures). On top of system ATS this delegate adds:
    ///
    /// - Redirects are refused, so an endpoint can never bounce the
    ///   Authorization header to a third host or downgrade to plain HTTP.
    /// - Server trust (certificate chain + hostname) is evaluated explicitly
    ///   with `SecTrustEvaluateWithError`; anything untrusted is cancelled.
    /// - Non-server-trust challenges are cancelled rather than answered.
    /// - `makeRequest` refuses to build a request that would leave the origin
    ///   the user typed, so the credential never crosses scheme/host/port.
    ///
    /// Plaintext `http://` never uses this session at all — it goes through
    /// `PlainTextTransport` (raw TCP, Network.framework), which is why no
    /// `NSAllowsArbitraryLoads` is needed to accept runtime-typed hosts.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }

        func urlSession(
            _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            #if canImport(Security)
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            var error: CFError?
            if SecTrustEvaluateWithError(trust, &error) {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
            #else
            completionHandler(.performDefaultHandling, nil)
            #endif
        }
    }
}

private struct ScopedTaskRow: Decodable {
    struct Metadata: Decodable { let parentSid: String? }
    enum CodingKeys: String, CodingKey { case metadata }
    let task: ServerTask
    let parentSid: String?
    init(from decoder: Decoder) throws {
        task = try ServerTask(from: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        parentSid = (try? fields.decode(Metadata.self, forKey: .metadata))?.parentSid
    }
}

private struct ServerTask: Decodable {
    let id: String
    let name: String
    let type: String
    let status: String
    let updatedAt: Date
    let message: String?
    let progress: Double?
    let archived: Bool?

    var item: WorkItem {
        WorkItem(id: .init(kind: .tasks, value: id), title: name, status: status, updated: updatedAt,
                 message: message, progress: progress, category: type, archived: archived)
    }
}

private struct ServerTodo: Decodable {
    let id: String
    let title: String
    let body: String?
    let status: String
    let updatedAt: Date
    let priority: Int?
    let lastMessage: String?
    let planText: String?
    let planTruncated: Bool?
    let workspaceDir: String?
    let modelOverrides: [String: String]?

    var item: WorkItem {
        var plan = planText
        if planTruncated == true, let text = plan {
            plan = text + "\n\n[Plan truncated by server]"
        }
        return WorkItem(id: .init(kind: .todos, value: id), title: title, status: status, updated: updatedAt,
                        message: lastMessage, brief: body, plan: plan, priority: priority,
                        todoWorkspacePath: workspaceDir, todoModelOverrides: modelOverrides)
    }
}

struct WikiPage: Decodable, Identifiable, Equatable {
    let id: String
    let title: String
    let content: String?
    let summary: String?
    let tags: [String]?
    let updatedAt: Double?
    var editable: Bool { !id.contains(":") && content != nil }
}

struct WikiPageIndex: Decodable {
    struct Tag: Decodable { let tag: String }
    let rows: [WikiPage]
    let allTags: [Tag]?
    var bridgePartial: Bool? = nil
}

struct WikiQueryResult: Decodable {
    struct Source: Decodable, Identifiable, Hashable {
        let sourceId: String
        let pageId: String
        let pageTitle: String
        let heading: String
        let snippet: String?
        var id: String { sourceId }
    }

    let answer: String
    let model: String?
    let costUsd: Double?
    let sources: [Source]

    var citedSources: [Source] {
        let pattern = /\[S([0-9]+)\]/
        let citations = answer.matches(of: pattern).map { "S" + $0.1 }
        let byID = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        return citations.compactMap { id in
            guard seen.insert(id).inserted, let source = byID[id], !source.pageId.isEmpty,
                  source.pageId != ".", source.pageId != "..",
                  !source.pageId.contains("/"), !source.pageId.contains("\\") else { return nil }
            return source
        }
    }
}

struct WikiQueryTurn: Encodable, Identifiable {
    let id = UUID()
    let question: String
    let result: WikiQueryResult

    enum CodingKeys: String, CodingKey { case question, answer }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(String(question.unicodeScalars.prefix(1500)), forKey: .question)
        try container.encode(String(result.answer.unicodeScalars.prefix(3000)), forKey: .answer)
    }
}

struct WikiInputSummary: Decodable, Identifiable {
    struct OutputPage: Decodable {
        let id: String
        let title: String
        let deleted: Bool
    }

    enum Status: String, CaseIterable, Identifiable {
        case pending, processing, done, skipped, failed
        var id: Self { self }
        var title: String {
            switch self {
            case .pending: "Queued"
            case .processing: "Processing"
            case .done: "Completed"
            case .skipped: "Skipped"
            case .failed: "Failed"
            }
        }
        var icon: String {
            switch self {
            case .pending: "clock"
            case .processing: "arrow.trianglehead.clockwise.rotate.90"
            case .done: "checkmark.circle"
            case .skipped: "forward.end"
            case .failed: "exclamationmark.circle"
            }
        }
    }

    let id: String
    let title: String?
    let kind: String
    let status: String
    let createdAt: Date
    let processedAt: Date?
    let page: OutputPage?
    // Do not retain source payloads, sender addresses, worker reasoning or server stack traces.
    var knownStatus: Status? { Status(rawValue: status) }

    // The server DELETE is unconditional and does not stop a worker. Only
    // finished, canonically identified processing instances are eligible.
    var canDelete: Bool {
        guard UUID(uuidString: id) != nil, let finished = processedAt,
              finished >= createdAt else { return false }
        return knownStatus == .done || knownStatus == .skipped || knownStatus == .failed
    }

    func matchesDeletionSnapshot(_ other: Self) -> Bool {
        id == other.id && status == other.status && kind == other.kind &&
            title == other.title && createdAt == other.createdAt &&
            processedAt == other.processedAt && page?.id == other.page?.id &&
            page?.deleted == other.page?.deleted
    }

    var displayTitle: String {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return "Untitled input"
        }
        return String(title.unicodeScalars.prefix(180))
    }
    var kindLabel: String {
        switch kind {
        case "paste": "Pasted text"
        case "link": "Link"
        case "md_file": "Markdown file"
        case "skill": "Skill"
        case "memory": "Memory"
        default: "Input"
        }
    }
}

struct WikiInputIndex: Decodable {
    let rows: [WikiInputSummary]
    let counts: [String: Int]
}

struct WikiConfiguration: Decodable {
    let config: [String: String]
    static let editableKeys: Set<String> = [
        "search_strategy", "search_alias_enabled", "search_related_enabled",
        "claude_model", "claude_budget", "claude_timeout", "dream_enabled",
        "dream_interval_hours", "dream_max_actions", "query_budget", "query_timeout", "query_topn"
    ]
}

enum WikiIssue: LocalizedError {
    case changed, invalidSetting, titleCollision
    var errorDescription: String? {
        switch self {
        case .changed: "This changed on the server. Copy your draft and reopen it before saving."
        case .invalidSetting: "Check the numeric settings and try again."
        case .titleCollision: "A page with that title already exists. Choose another title or open the existing page."
        }
    }
}

extension TaskManagerAPI {
    func askWiki(_ question: String, history: [WikiQueryTurn]) async throws -> WikiQueryResult {
        struct Entry: Encodable {
            let question: String
            let history: [WikiQueryTurn]
        }
        let input = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.unicodeScalars.count <= 2000 else { throw Failure.invalidResponse }
        let body = Entry(question: input, history: Array(history.suffix(8)))
        let result: WikiQueryResult = try await request(
            ["api", "wiki", "query"], method: "POST", body: JSONEncoder().encode(body), timeout: 625)
        guard !result.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              result.answer.unicodeScalars.count <= 100_000 else { throw Failure.invalidResponse }
        return result
    }

    func wikiInputs(status: WikiInputSummary.Status?, offset: Int) async throws -> WikiInputIndex {
        var query: [URLQueryItem] = [.init(name: "limit", value: "20"), .init(name: "offset", value: String(offset))]
        if let status { query.append(.init(name: "status", value: status.rawValue)) }
        return try await request(["api", "wiki", "inputs"], query: query)
    }

    func wikiInput(_ id: String) async throws -> WikiInputSummary {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\\") else {
            throw Failure.invalidResponse
        }
        let result: WikiInputSummary = try await request(["api", "wiki", "inputs", id])
        guard result.id == id else { throw Failure.invalidResponse }
        return result
    }

    enum WikiInputDeletionIssue: LocalizedError {
        case routeRequired, ineligible, changed, uncertain
        var errorDescription: String? {
            switch self {
            case .routeRequired: "Connect to the server normally to delete inputs. iCloud Bridge does not support deletion."
            case .ineligible: "Only finished inputs with a confirmed processing time can be deleted."
            case .changed: "The input changed on the server. Check its latest status before deleting."
            case .uncertain: "Couldn’t verify deletion. Check the server status before trying again."
            }
        }
    }

    private func wikiInputNormalRoute() async throws -> TaskManagerAPI {
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.normalRouteAvailable() else {
            throw WikiInputDeletionIssue.routeRequired
        }
        return route
    }

    private func readDirectWikiInput(_ id: String) async throws -> WikiInputSummary? {
        guard UUID(uuidString: id) != nil else { throw Failure.invalidResponse }
        let response = try await directResourceResponse(.init(
            segments: ["api", "wiki", "inputs", id], query: [],
            method: "GET", body: nil, contentType: nil, headers: [:],
            rawText: false, timeout: 15, includeToken: true))
        if response.status == 404 { return nil }
        let current = try decode(WikiInputSummary.self, from: response.data, status: response.status)
        guard current.id == id else { throw Failure.invalidResponse }
        return current
    }

    // Explicit verification after a possibly submitted mutation never routes
    // through Bridge snapshots or resends DELETE.
    func normalWikiInput(_ id: String) async throws -> WikiInputSummary? {
        try await wikiInputNormalRoute().readDirectWikiInput(id)
    }

    func deleteWikiInput(_ expected: WikiInputSummary) async throws {
        guard expected.canDelete else { throw WikiInputDeletionIssue.ineligible }
        let route = try await wikiInputNormalRoute()
        guard let current = try await route.readDirectWikiInput(expected.id) else {
            await clearLocalBridgeCache()
            return
        }
        guard current.canDelete, current.matchesDeletionSnapshot(expected) else {
            throw WikiInputDeletionIssue.changed
        }
        try Task.checkCancellation()
        do {
            struct Receipt: Decodable { let deleted: String }
            // Do not use request() here: its router could enqueue a stale
            // Bridge mutation or fall back after losing the response.
            let response = try await route.directResourceResponse(.init(
                segments: ["api", "wiki", "inputs", expected.id], query: [],
                method: "DELETE", body: nil, contentType: nil, headers: [:],
                rawText: false, timeout: 15, includeToken: true))
            let receipt = try decode(Receipt.self, from: response.data, status: response.status)
            guard receipt.deleted == expected.id,
                  try await route.readDirectWikiInput(expected.id) == nil else {
                throw Failure.invalidResponse
            }
            await clearLocalBridgeCache()
        } catch {
            await clearLocalBridgeCache()
            throw WikiInputDeletionIssue.uncertain
        }
    }

    func wikiPages(query text: String, tag: String?) async throws -> WikiPageIndex {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var query = [URLQueryItem(name: cleaned.isEmpty ? "fields" : "q", value: cleaned.isEmpty ? "meta" : cleaned)]
        if let tag { query.append(.init(name: "tag", value: tag)) }
        if cleaned.isEmpty { return try await request(["api", "wiki", "pages"], query: query) }
        struct Search: Decodable {
            struct Hit: Decodable { let page: WikiPage }
            let rows: [Hit]
        }
        let result: Search = try await request(["api", "wiki", "search"], query: query)
        var seen: Set<String> = []
        return WikiPageIndex(rows: result.rows.map(\.page).filter { seen.insert($0.id).inserted }, allTags: nil)
    }

    func wikiPage(_ id: String, bridgePresentationOnly: Bool = false) async throws -> WikiPage {
        struct Result: Decodable { let page: WikiPage }
        let result: Result = try await request(["api", "wiki", "pages", id], bridgePresentationOnly: bridgePresentationOnly)
        guard result.page.id == id else { throw Failure.invalidResponse }
        return result.page
    }

    func saveWikiPage(title: String, content: String, initial: WikiPage?) async throws -> WikiPage {
        struct Entry: Encodable {
            let id: String?
            let title: String
            let content: String
            let mode: String
        }
        struct Result: Decodable { let page: WikiPage }
        if let initial {
            guard initial.editable else { throw Failure.invalidResponse }
            // API has no atomic revision precondition; reject stale reads before any POST.
            guard try await wikiPage(initial.id) == initial else { throw WikiIssue.changed }
        }
        try Task.checkCancellation()
        let body = Entry(id: initial?.id, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                         content: content, mode: initial == nil ? "create_only" : "upsert")
        do {
            let result: Result = try await request(["api", "wiki", "pages"], method: "POST", body: JSONEncoder().encode(body))
            if let initial, initial.id != result.page.id { throw Failure.invalidResponse }
            return result.page
        } catch Failure.http(409) where initial == nil { throw WikiIssue.titleCollision }
    }

    func wikiConfiguration() async throws -> WikiConfiguration {
        try await request(["api", "wiki", "config"])
    }

    func saveWikiConfiguration(_ changes: [String: String], initial: WikiConfiguration) async throws -> WikiConfiguration {
        guard !changes.isEmpty, Set(changes.keys).isSubset(of: WikiConfiguration.editableKeys) else { throw WikiIssue.invalidSetting }
        for (key, value) in changes {
            if key == "claude_model" || key == "search_strategy" || key.hasSuffix("_enabled") { continue }
            if !value.isEmpty, !(Double(value).map { $0.isFinite && $0 >= 0 } ?? false) {
                throw WikiIssue.invalidSetting
            }
        }
        let current = try await wikiConfiguration()
        guard changes.keys.allSatisfy({ current.config[$0] == initial.config[$0] }) else { throw WikiIssue.changed }
        try Task.checkCancellation()
        return try await request(["api", "wiki", "config"], method: "PATCH", body: JSONEncoder().encode(changes))
    }
}

enum NotebookAssetPath {
    // Only exact relative, same-note asset references are accepted. No
    // arbitrary paths, credentials, hosts, query strings or encoded slashes.
    static func segments(_ raw: String, noteID: String) -> [String]? {
        var input = raw
        for prefix in ["./", "/plugins/notebook/", "plugins/notebook/", "/"] where input.hasPrefix(prefix) {
            input.removeFirst(prefix.count)
            break
        }
        let bits = input.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard bits.count == 3, bits[0] == "assets",
              let owner = bits[1].removingPercentEncoding, owner == noteID,
              let filename = bits[2].removingPercentEncoding,
              !filename.isEmpty, filename != ".", filename != "..",
              !filename.contains(where: { "/\\?#%".contains($0) }),
              !filename.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !noteID.isEmpty, !noteID.contains(where: { "/\\?#%".contains($0) }) else { return nil }
        return ["plugins", "notebook", "assets", owner, filename]
    }

    static func markdownLabel(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]").replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}
