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
    case routeRequired, changed, uncertain, invalidFile

    var errorDescription: String? {
        switch self {
        case .routeRequired: "A normal server connection is required for linked sessions and workspace files."
        case .changed: "The session link changed. Refresh and review before unlinking."
        case .uncertain: "The server did not confirm the unlink. Refresh to check the current link before trying again."
        case .invalidFile: "The server returned an invalid workspace file."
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
                                                       method: String = "GET", cap: Int) async throws -> T {
        let response = try await directResourceResponse(.init(
            segments: path, query: query, method: method, body: nil, contentType: nil,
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
