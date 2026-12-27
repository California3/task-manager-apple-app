import Foundation

struct TodoSessionLink: Decodable, Identifiable, Equatable {
    let sid: String
    let source: String
    let linkedAt: Date

    var id: String { sid }
}

struct TodoSessionLinks: Decodable {
    let todoId: String
    let links: [TodoSessionLink]
}

struct TodoWorkspaceFile: Decodable, Identifiable, Equatable {
    let path: String
    let size: Int64
    let mtime: Date

    var id: String { path }
    var name: String { String(path.dropFirst("shared/".count)) }
}

struct TodoWorkspaceFileIndex: Decodable {
    let files: [TodoWorkspaceFile]
}

struct TodoWorkspaceDocument: Decodable {
    let path: String
    let size: Int64
    let mtime: Date
    let text: String
    let truncated: Bool
}

enum TodoWorkspaceIssue: LocalizedError {
    case routeRequired, changed, uncertain, invalidFile, limitsChanged, limitsUncertain, invalidLimits

    var errorDescription: String? {
        switch self {
        case .routeRequired: "A normal server connection is required for linked sessions and workspace files."
        case .changed: "The session link changed. Refresh and review before unlinking."
        case .uncertain: "The server did not confirm the unlink. Refresh to check the current link before trying again."
        case .invalidFile: "The server returned an invalid workspace file."
        case .limitsChanged: "Execution limits or the todo changed. Reload and review before saving."
        case .limitsUncertain: "The server did not confirm the limits. Reload to check the current values before trying again."
        case .invalidLimits: "Enter a positive budget and iteration limit no lower than the amount already used."
        }
    }
}

extension TaskManagerAPI {
    private func todoWorkspaceDirectRoute() async throws -> Self {
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.normalRouteAvailable() else {
            throw TodoWorkspaceIssue.routeRequired
        }
        return route
    }

    private func todoWorkspaceResponse<T: Decodable>(_ path: [String], query: [URLQueryItem] = [],
                                                       method: String = "GET", body: Data? = nil, cap: Int) async throws -> T {
        let response = try await directResourceResponse(.init(
            segments: path, query: query, method: method, body: body, contentType: body == nil ? nil : "application/json",
            headers: [:], rawText: false, timeout: 15, includeToken: true))
        guard (200..<300).contains(response.status) else { throw Failure.http(response.status) }
        guard response.data.count <= cap else { throw Failure.invalidResponse }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(T.self, from: response.data)
    }

    private static func validTodoSessionID(_ sid: String) -> Bool {
        !sid.isEmpty && sid.utf8.count <= 64 && sid.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func validTodoWorkspacePath(_ path: String) -> Bool {
        guard path.hasPrefix("shared/"), path.utf8.count <= 4096,
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              !path.contains("\\") else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.count >= 2 && components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private func directTodoLinks(_ id: WorkItem.ID) async throws -> [TodoSessionLink] {
        guard id.kind == .todos else { throw Failure.invalidURL }
        let response: TodoSessionLinks = try await todoWorkspaceResponse(["api", "todos", id.value, "sessions"], cap: 256 * 1024)
        guard response.todoId == id.value, response.links.count <= 100,
              Set(response.links.map(\.sid)).count == response.links.count,
              response.links.allSatisfy({ Self.validTodoSessionID($0.sid) && ["owner", "viewer"].contains($0.source) })
        else { throw Failure.invalidResponse }
        return response.links
    }

    func todoSessionLinks(_ id: WorkItem.ID) async throws -> [TodoSessionLink] {
        try await todoWorkspaceDirectRoute().directTodoLinks(id)
    }

    func unlinkTodoSession(_ expected: TodoSessionLink, from id: WorkItem.ID) async throws -> [TodoSessionLink] {
        let route = try await todoWorkspaceDirectRoute()
        let links = try await route.directTodoLinks(id)
        guard links.contains(expected) else { throw TodoWorkspaceIssue.changed }
        guard await route.normalRouteAvailable() else { throw TodoWorkspaceIssue.routeRequired }
        try Task.checkCancellation()
        do {
            struct Receipt: Decodable { let unlinked: Bool }
            let receipt: Receipt = try await route.todoWorkspaceResponse(
                ["api", "todos", id.value, "links", expected.sid], method: "DELETE", cap: 16 * 1024)
            guard receipt.unlinked else { throw Failure.invalidResponse }
            let latest = try await route.directTodoLinks(id)
            guard !latest.contains(where: { $0.sid == expected.sid }) else { throw Failure.invalidResponse }
            await clearLocalBridgeCache()
            return latest
        } catch {
            await clearLocalBridgeCache()
            throw TodoWorkspaceIssue.uncertain
        }
    }

    func todoWorkspaceFiles(_ id: WorkItem.ID) async throws -> [TodoWorkspaceFile] {
        guard id.kind == .todos else { throw Failure.invalidURL }
        let route = try await todoWorkspaceDirectRoute()
        let response: TodoWorkspaceFileIndex = try await route.todoWorkspaceResponse(
            ["api", "todos", id.value, "files"], cap: 8 * 1024 * 1024)
        guard response.files.count <= 5000, Set(response.files.map(\.path)).count == response.files.count,
              response.files.allSatisfy({ Self.validTodoWorkspacePath($0.path) && $0.size >= 0 })
        else { throw TodoWorkspaceIssue.invalidFile }
        return response.files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func todoWorkspaceFile(_ id: WorkItem.ID, path: String) async throws -> TodoWorkspaceDocument {
        guard id.kind == .todos, Self.validTodoWorkspacePath(path) else { throw TodoWorkspaceIssue.invalidFile }
        let route = try await todoWorkspaceDirectRoute()
        let document: TodoWorkspaceDocument = try await route.todoWorkspaceResponse(
            ["api", "todos", id.value, "file"], query: [.init(name: "path", value: path)], cap: 4 * 1024 * 1024)
        guard document.path == path, document.size >= 0 else { throw TodoWorkspaceIssue.invalidFile }
        return document
    }
}

struct TodoExecutionLimits: Decodable, Equatable {
    let id: String
    let title: String
    let status: String
    let updatedAt: Date
    let budgetUsd: Double
    let spentUsd: Double
    let iterCap: Int
    let iterCount: Int

    var editable: Bool { ["pending", "running", "waiting_user", "failed"].contains(status) }

    var valid: Bool {
        budgetUsd.isFinite && budgetUsd > 0 && spentUsd.isFinite && spentUsd >= 0 &&
        iterCap > 0 && iterCount >= 0
    }

    func accepts(budget: Double, iterations: Int) -> Bool {
        editable && budget.isFinite && budget > 0 && budget >= spentUsd &&
        iterations > 0 && iterations >= iterCount
    }
}

extension TaskManagerAPI {
    private func directTodoExecutionLimits(_ id: WorkItem.ID) async throws -> TodoExecutionLimits {
        guard id.kind == .todos else { throw Failure.invalidURL }
        let row: TodoExecutionLimits = try await todoWorkspaceResponse(["api", "todos", id.value], cap: 4 * 1024 * 1024)
        guard row.id == id.value, row.valid else { throw Failure.invalidResponse }
        return row
    }

    func todoExecutionLimits(_ id: WorkItem.ID) async throws -> TodoExecutionLimits {
        try await todoWorkspaceDirectRoute().directTodoExecutionLimits(id)
    }

    func updateTodoExecutionLimits(_ id: WorkItem.ID, expected: TodoExecutionLimits,
                                   budget: Double, iterations: Int) async throws -> TodoExecutionLimits {
        guard expected.id == id.value, expected.accepts(budget: budget, iterations: iterations),
              budget != expected.budgetUsd || iterations != expected.iterCap else {
            throw TodoWorkspaceIssue.invalidLimits
        }
        let route = try await todoWorkspaceDirectRoute()
        let latest = try await route.directTodoExecutionLimits(id)
        // This API has no CAS. Refuse a known stale snapshot; send only changed
        // fields through the verified normal route. Do not claim atomic locking.
        guard latest == expected, latest.accepts(budget: budget, iterations: iterations) else {
            throw TodoWorkspaceIssue.limitsChanged
        }
        guard await route.normalRouteAvailable() else { throw TodoWorkspaceIssue.routeRequired }
        try Task.checkCancellation()
        struct Patch: Encodable {
            let budgetUsd: Double?
            let iterCap: Int?
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let patch = try encoder.encode(Patch(
            budgetUsd: budget == latest.budgetUsd ? nil : budget,
            iterCap: iterations == latest.iterCap ? nil : iterations))
        do {
            let receipt: TodoExecutionLimits = try await route.todoWorkspaceResponse(
                ["api", "todos", id.value], method: "PATCH", body: patch, cap: 4 * 1024 * 1024)
            guard receipt.id == id.value, receipt.valid, receipt.budgetUsd == budget,
                  receipt.iterCap == iterations else { throw Failure.invalidResponse }
            let actual = try await route.directTodoExecutionLimits(id)
            guard actual.budgetUsd == budget, actual.iterCap == iterations else { throw Failure.invalidResponse }
            await clearLocalBridgeCache()
            return actual
        } catch {
            await clearLocalBridgeCache()
            throw TodoWorkspaceIssue.limitsUncertain
        }
    }
}
