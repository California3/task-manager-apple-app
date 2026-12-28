import Foundation

/// Exact, live server snapshot. The roster may be cached and cannot authorize
/// mutation, export or creation of a public snapshot.
struct SessionMenuSnapshot: Decodable, Equatable {
    let id: String
    let title: String
    let runner: String?
    let model: String?
    let locked: Bool
    let running: Bool
    let replying: Bool?
    let keepRunning: Bool?
    let titleLocked: Bool?
    let createdAt: Double?
    let updatedAt: Double?
    let claudeSessionId: String?
    let workspaceDir: String?
    let isExternalWs: Bool?
    let isTmForkSubdir: Bool?
    let builtin: Bool?
    var displayTitle: String { title.isEmpty ? id : title }

    func sameIdentity(_ other: Self) -> Bool {
        id == other.id && title == other.title && runner == other.runner &&
        createdAt == other.createdAt && workspaceDir == other.workspaceDir &&
        isExternalWs == other.isExternalWs && isTmForkSubdir == other.isTmForkSubdir
    }
}

struct FrequentSendConfiguration: Codable, Equatable {
    let sid: String
    let enabled: Bool
    let intervalSeconds: Int
    let message: String
    let skipWhileReplying: Bool
    let ignorePastConversation: Bool
    let nextFireAt: Double?
    let lastFiredAt: Double?

    func sameSettings(_ other: Self) -> Bool {
        sid == other.sid && enabled == other.enabled && intervalSeconds == other.intervalSeconds &&
        message == other.message && skipWhileReplying == other.skipWhileReplying &&
        ignorePastConversation == other.ignorePastConversation
    }
}

struct FrequentSendEdit: Encodable, Equatable {
    var enabled: Bool
    var intervalSeconds: Int
    var message: String
    var skipWhileReplying: Bool
    var ignorePastConversation: Bool

    init(_ config: FrequentSendConfiguration) {
        enabled = config.enabled
        intervalSeconds = config.intervalSeconds
        message = config.message
        skipWhileReplying = config.skipWhileReplying
        ignorePastConversation = config.ignorePastConversation
    }
    var normalized: Self {
        var result = self
        result.message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }
    var valid: Bool {
        (60...86400).contains(intervalSeconds) && normalized.message.unicodeScalars.count <= 8000 &&
        (!enabled || !normalized.message.isEmpty)
    }
}

struct SessionSnapshotShare: Equatable {
    let url: URL
    let turns: Int
    let size: Int
}

struct SessionDiagnosticTask: Decodable, Identifiable, Equatable {
    let taskId: String
    let description: String?
    let taskType: String?
    let status: String?
    var id: String { taskId }
    var label: String { description ?? taskType ?? taskId }
}

struct SessionDiagnosticMCP: Decodable, Identifiable {
    let name: String
    let status: String?
    var id: String { name }
}

enum SessionMenuIssue: LocalizedError {
    case routeRequired, changed, unavailable, uncertain, invalidSchedule, lockedTitle, noTitle
    var errorDescription: String? {
        switch self {
        case .routeRequired: "Connect to the Task Manager server normally. This action is not available over iCloud Bridge."
        case .changed: "The session or settings changed. Close and reopen this page to review the current state."
        case .unavailable: "This action is unavailable for this session or server."
        case .uncertain: "The server outcome could not be confirmed. Check the latest state before trying again. The app will not retry automatically."
        case .invalidSchedule: "Use an interval of 1–1440 minutes and a message of up to 8,000 characters. An enabled schedule needs a message."
        case .lockedTitle: "This title is locked. Turn off Keep this title in Rename chat before generating it."
        case .noTitle: "The server could not propose a title yet."
        }
    }
}

extension TaskManagerAPI {
    private func menuNormalRoute() async throws -> Self {
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.normalRouteAvailable(),
              await route.currentRouteMode() == "connected" else { throw SessionMenuIssue.routeRequired }
        return route
    }
    private func menuCall(_ segments: [String], query: [URLQueryItem] = [], method: String = "GET",
                          body: Data? = nil, timeout: TimeInterval = 15) async throws -> ResourceResult {
        try Task.checkCancellation()
        return try await directResourceResponse(.init(segments: segments, query: query, method: method,
             body: body, contentType: body == nil ? nil : "application/json", headers: [:],
             rawText: false, timeout: timeout, includeToken: true))
    }
    private func menuDecode<T: Decodable>(_ type: T.Type, _ response: ResourceResult) throws -> T {
        guard (200..<300).contains(response.status) else { throw Failure.http(response.status) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(type, from: response.data) }
        catch { throw Failure.invalidResponse }
    }
    private func menuBody<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try encoder.encode(value)
    }
    private func menuRead(_ sid: String) async throws -> SessionMenuSnapshot {
        guard !sid.isEmpty, sid != "agents", !sid.hasPrefix("agents:") else { throw SessionMenuIssue.unavailable }
        let result = try menuDecode(SessionMenuSnapshot.self, await menuCall(["api", "claudes", sid]))
        guard result.id == sid, result.builtin != true, !result.locked else { throw SessionMenuIssue.unavailable }
        return result
    }
    func liveSessionMenu(_ sid: String) async throws -> SessionMenuSnapshot {
        try await menuNormalRoute().menuRead(sid)
    }
    private func menuCheck(_ expected: SessionMenuSnapshot) async throws -> SessionMenuSnapshot {
        let current = try await menuRead(expected.id)
        guard current.sameIdentity(expected), await currentRouteMode() == "connected" else { throw SessionMenuIssue.changed }
        return current
    }
    private func menuWrite<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() }
        catch {
            if error is SessionMenuIssue { throw error }
            if Self.sendResultIsUncertain(error) { throw SessionMenuIssue.uncertain }
            throw error
        }
    }
    func setSessionKeepRunning(_ enabled: Bool, expected: SessionMenuSnapshot) async throws -> SessionMenuSnapshot {
        let route = try await menuNormalRoute()
        let current = try await route.menuCheck(expected)
        guard current.keepRunning != nil, current.keepRunning == expected.keepRunning else { throw SessionMenuIssue.changed }
        if current.keepRunning == enabled { return current }
        return try await route.menuWrite {
            let receipt = try route.menuDecode(SessionMenuSnapshot.self, await route.menuCall(
                ["api", "claudes", expected.id], method: "PATCH",
                body: route.menuBody(["keep_running": enabled])))
            guard receipt.sameIdentity(current), !receipt.locked, receipt.keepRunning == enabled else { throw Failure.invalidResponse }
            await clearLocalBridgeCache()
            return receipt
        }
    }
    func sessionMenuRunners(_ sid: String) async throws -> [RunnerControls] {
        let route = try await menuNormalRoute()
        _ = try await route.menuRead(sid)
        struct Catalog: Decodable { let runners: [RunnerControls] }
        let catalog = try route.menuDecode(Catalog.self, await route.menuCall(["api", "claudes", "runners"]))
        // Native composer currently supports SDK and Codex. Do not move the
        // user into an unsupported transport that cannot be used here.
        return catalog.runners.filter { ["sdk", "codex"].contains($0.id) &&
            $0.available == true && $0.transport == "headless-ndjson" }
    }
    func changeSessionRunner(_ runner: String, expected: SessionMenuSnapshot) async throws -> SessionMenuSnapshot {
        let route = try await menuNormalRoute()
        guard ["sdk", "codex"].contains(runner), runner != expected.runner else { throw SessionMenuIssue.unavailable }
        let descriptor = try route.menuDecode(RunnerControls.self, await route.menuCall(["api", "claudes", "runners", runner]))
        guard descriptor.id == runner, descriptor.available == true, descriptor.transport == "headless-ndjson" else { throw SessionMenuIssue.unavailable }
        let current = try await route.menuCheck(expected)
        // PATCH tears down the runner immediately; only a confirmed idle,
        // stopped session may migrate natively.
        guard !current.running, !expected.running, current.replying == false, current.keepRunning == false,
              current.model == expected.model else { throw SessionMenuIssue.changed }
        return try await route.menuWrite {
            let receipt = try route.menuDecode(SessionMenuSnapshot.self, await route.menuCall(
                ["api", "claudes", expected.id], method: "PATCH", body: route.menuBody(["runner": runner])))
            guard receipt.id == current.id, receipt.createdAt == current.createdAt, receipt.title == current.title,
                  receipt.runner == runner, !receipt.running, !receipt.locked else { throw Failure.invalidResponse }
            await clearLocalBridgeCache()
            return receipt
        }
    }
    private func menuFreqRead(_ sid: String) async throws -> FrequentSendConfiguration {
        let config = try menuDecode(FrequentSendConfiguration.self, await menuCall(["api", "claudes", sid, "freq"]))
        guard config.sid == sid, FrequentSendEdit(config).valid else { throw Failure.invalidResponse }
        return config
    }
    func sessionFrequentSend(_ sid: String) async throws -> FrequentSendConfiguration {
        let route = try await menuNormalRoute()
        _ = try await route.menuRead(sid)
        return try await route.menuFreqRead(sid)
    }
    func saveSessionFrequentSend(_ edit: FrequentSendEdit, previous: FrequentSendConfiguration,
                                 expected: SessionMenuSnapshot) async throws -> FrequentSendConfiguration {
        guard edit.valid, previous.sid == expected.id else { throw SessionMenuIssue.invalidSchedule }
        let route = try await menuNormalRoute()
        _ = try await route.menuCheck(expected)
        let current = try await route.menuFreqRead(expected.id)
        guard current.sameSettings(previous) else { throw SessionMenuIssue.changed }
        let clean = edit.normalized
        if clean == FrequentSendEdit(current) { return current }
        return try await route.menuWrite {
            let saved = try route.menuDecode(FrequentSendConfiguration.self, await route.menuCall(
                ["api", "claudes", expected.id, "freq"], method: "PUT", body: route.menuBody(clean)))
            guard saved.sid == expected.id, FrequentSendEdit(saved) == clean,
                  saved.enabled == (saved.nextFireAt != nil) else { throw Failure.invalidResponse }
            await clearLocalBridgeCache()
            return saved
        }
    }
    func generateSessionTitle(expected: SessionMenuSnapshot) async throws -> SessionMenuSnapshot {
        let route = try await menuNormalRoute()
        let current = try await route.menuCheck(expected)
        guard current.titleLocked == false else { throw SessionMenuIssue.lockedTitle }
        struct Receipt: Decodable { let title: String? }
        return try await route.menuWrite {
            let reply = try route.menuDecode(Receipt.self, await route.menuCall(
                ["api", "claudes", expected.id, "auto-title"], query: [.init(name: "force", value: "1")],
                method: "POST", timeout: 60))
            guard let title = reply.title, !title.isEmpty, title.unicodeScalars.count <= 200 else { throw SessionMenuIssue.noTitle }
            let updated = try await route.menuRead(expected.id)
            guard updated.id == current.id, updated.createdAt == current.createdAt, updated.title == title else { throw Failure.invalidResponse }
            await clearLocalBridgeCache()
            return updated
        }
    }
    func exportSessionMarkdown(expected: SessionMenuSnapshot) async throws -> String {
        let route = try await menuNormalRoute()
        _ = try await route.menuCheck(expected)
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let file = directory.appendingPathComponent("transcript.md")
        let cap = 16 * 1024 * 1024
        try await route.directDownloadResource(.init(segments: ["api", "claudes", expected.id, "export"],
            query: [], headers: [:], allowedStatuses: [200], method: "GET", body: nil, destination: file), maxBytes: cap)
        let bytes = try Data(contentsOf: file)
        guard !bytes.isEmpty, bytes.count <= cap, let text = String(data: bytes, encoding: .utf8) else { throw Failure.invalidResponse }
        return text
    }
    func createSessionReadOnlyShare(expected: SessionMenuSnapshot) async throws -> SessionSnapshotShare {
        let route = try await menuNormalRoute()
        // A target behind an authenticated executor proxy cannot safely
        // expose the browser URL through the configured origin.
        guard route.executorProxy == nil else { throw SessionMenuIssue.unavailable }
        let current = try await route.menuCheck(expected)
        // A frozen share bypasses session auth, and the server offers no revoke
        // API. Do not share a busy or changed transcript after review.
        guard current.replying == false, current.updatedAt == expected.updatedAt else { throw SessionMenuIssue.changed }
        struct Receipt: Decodable { let token: String; let url: String; let turns: Int; let size: Int }
        return try await route.menuWrite {
            let reply = try route.menuDecode(Receipt.self, await route.menuCall(
                ["api", "claudes", expected.id, "share"], method: "POST", timeout: 60))
            guard reply.token.utf8.count == 16,
                  reply.token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  reply.url == "/share/" + reply.token, reply.turns >= 0, reply.size > 0,
                  var parts = URLComponents(url: route.baseURL, resolvingAgainstBaseURL: false),
                  parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { throw Failure.invalidResponse }
            if !parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath += "/" }
            parts.percentEncodedPath += "share/" + reply.token
            guard let url = parts.url else { throw Failure.invalidResponse }
            return .init(url: url, turns: reply.turns, size: reply.size)
        }
    }

    func sessionDiagnostics(_ sid: String) async throws -> ([SessionDiagnosticTask]?, [SessionDiagnosticMCP]?) {
        let route = try await menuNormalRoute()
        let snapshot = try await route.menuRead(sid)
        guard snapshot.running, let runner = snapshot.runner else { return (nil, nil) }
        let descriptor = try route.menuDecode(RunnerControls.self, await route.menuCall(["api", "claudes", "runners", runner]))
        guard descriptor.id == runner else { throw Failure.invalidResponse }
        struct Tasks: Decodable { let ok: Bool; let tasks: [SessionDiagnosticTask]? }
        struct MCP: Decodable {
            struct Payload: Decodable { let mcpServers: [SessionDiagnosticMCP]? }
            let ok: Bool; let data: Payload?
        }
        var tasks: [SessionDiagnosticTask]?
        var servers: [SessionDiagnosticMCP]?
        if descriptor.supports("tasks"), let reply = try? route.menuDecode(Tasks.self, await route.menuCall(["api", "claudes", sid, "sdk", "tasks"])), reply.ok {
            tasks = reply.tasks
        }
        if descriptor.supports("mcp_status"), let reply = try? route.menuDecode(MCP.self, await route.menuCall(["api", "claudes", sid, "sdk", "mcp-status"])), reply.ok {
            servers = reply.data?.mcpServers
        }
        // Never expose server config, tokens, tool payloads or detailed errors.
        return (tasks, servers)
    }

    func stopSessionDiagnosticTask(_ expected: SessionDiagnosticTask, in sid: String) async throws {
        guard expected.status == "running", expected.taskType != "codex-collab",
              !expected.taskId.isEmpty, expected.taskId.utf8.count <= 256 else { throw SessionMenuIssue.unavailable }
        let route = try await menuNormalRoute()
        let session = try await route.menuRead(sid)
        guard session.running, let runner = session.runner else { throw SessionMenuIssue.changed }
        let descriptor = try route.menuDecode(RunnerControls.self, await route.menuCall(["api", "claudes", "runners", runner]))
        guard descriptor.id == runner, descriptor.supports("tasks"), descriptor.supports("stop_task") else { throw SessionMenuIssue.unavailable }
        struct Tasks: Decodable { let ok: Bool; let tasks: [SessionDiagnosticTask]? }
        let fresh = try route.menuDecode(Tasks.self, await route.menuCall(["api", "claudes", sid, "sdk", "tasks"]))
        guard fresh.ok, let latest = fresh.tasks?.first(where: { $0.id == expected.id }), latest == expected else { throw SessionMenuIssue.changed }
        struct Receipt: Decodable { let ok: Bool }
        try await route.menuWrite {
            let receipt = try route.menuDecode(Receipt.self, await route.menuCall(
                ["api", "claudes", sid, "sdk", "stop-task"], method: "POST",
                body: route.menuBody(["task_id": expected.taskId])))
            guard receipt.ok else { throw Failure.invalidResponse }
        }
    }

    func verifiedSessionMaintenance(_ expected: Conversation, delete: Bool) async throws {
        let route = try await menuNormalRoute()
        let sid = expected.id
        let current = try await route.menuRead(sid)
        guard current.id == sid, current.title == expected.title, current.runner == expected.runner,
              current.createdAt == expected.createdAt, current.isExternalWs == expected.isExternalWs,
              current.isTmForkSubdir == expected.isTmForkSubdir, expected.locked == false,
              current.running == expected.running else { throw SessionMenuIssue.changed }
        try await route.menuWrite {
            if delete {
                let response = try await route.menuCall(["api", "claudes", sid], method: "DELETE")
                guard response.status == 204 else {
                    if !(200..<300).contains(response.status) { throw Failure.http(response.status) }
                    throw Failure.invalidResponse
                }
                let read = try await route.menuCall(["api", "claudes", sid])
                guard read.status == 404 else { throw Failure.invalidResponse }
            } else {
                guard current.running else { throw SessionMenuIssue.changed }
                struct Receipt: Decodable { let killed: Bool; let signal: String }
                let receipt = try route.menuDecode(Receipt.self, await route.menuCall(
                    ["api", "claudes", sid, "kill"], query: [.init(name: "sig", value: "TERM")], method: "POST"))
                guard receipt.killed, receipt.signal == "SIGTERM" else { throw Failure.invalidResponse }
                var stopped = false
                for _ in 0..<5 {
                    let updated = try await route.menuRead(sid)
                    if updated.id == sid, !updated.running && updated.keepRunning == false { stopped = true; break }
                    try await Task.sleep(for: .milliseconds(450))
                }
                guard stopped else { throw Failure.invalidResponse }
            }
            await clearLocalBridgeCache()
        }
    }
}
