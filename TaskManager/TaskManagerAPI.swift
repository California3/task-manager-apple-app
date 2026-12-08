import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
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

struct TodoDraft: Encodable {
    var title = ""
    var body = ""
    var priority = 0
}

struct TaskManagerAPI {
    let baseURL: URL
    let token: String
    private let transport: URLSession

    init(baseURL: URL, token: String) {
        self.init(baseURL: baseURL, token: token, transport: Self.session)
    }

    init(baseURL: URL, token: String, transport: URLSession) {
        self.baseURL = baseURL
        self.token = token
        self.transport = transport
    }

    enum Failure: LocalizedError {
        case invalidURL
        case invalidResponse
        case http(Int)

        var errorDescription: String? {
            switch self {
            case .invalidURL:
                return "Enter an HTTPS server address without a username, password, query, or fragment."
            case .invalidResponse:
                return "The server did not return a Task Manager response."
            case .http(401), .http(403):
                return "Access denied. Check the server address, credentials, and access rules."
            case .http(let status):
                return "The server returned HTTP \(status)."
            }
        }
    }

    static func serverURL(_ address: String) throws -> URL {
        guard var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else { throw Failure.invalidURL }

        parts.scheme = "https"
        parts.host = host.lowercased()
        if parts.port == 443 { parts.port = nil }
        while parts.percentEncodedPath.hasSuffix("/") {
            parts.percentEncodedPath.removeLast()
        }
        guard let url = parts.url else { throw Failure.invalidURL }
        return url
    }

    func checkConnection() async throws {
        struct Health: Decodable { let ok: Bool; let knownStatuses: [String] }
        let health: Health = try await request(["api", "health"])
        guard health.ok else { throw Failure.invalidResponse }
    }

    func items(_ kind: WorkItem.Kind, search: String = "") async throws -> [WorkItem] {
        let filters = search.isEmpty ? [] : [URLQueryItem(name: "q", value: search)]
        switch kind {
        case .tasks:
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

    func logs(_ id: WorkItem.ID) async throws -> [TaskLog] {
        struct Response: Decodable { let logs: [TaskLog] }
        let response: Response = try await request(
            ["api", "tasks", id.value, "logs"],
            query: [URLQueryItem(name: "tail", value: "100")]
        )
        return response.logs
    }

    func create(_ draft: TodoDraft) async throws -> WorkItem {
        let todo: ServerTodo = try await request(
            ["api", "todos"], body: JSONEncoder().encode(draft)
        )
        return todo.item
    }

    func markDone(_ id: WorkItem.ID) async throws -> WorkItem {
        let todo: ServerTodo = try await request(["api", "todos", id.value, "done"], body: Data())
        return todo.item
    }

    func sessionState(_ sid: String, runner: String) async throws -> SessionControlState {
        let state: SessionControlState = try await request(["api", "claudes", sid])
        guard state.id == sid, state.runner == runner else { throw SessionControlError.changed }
        return state
    }

    func controls(for runner: String) async throws -> RunnerControls {
        let descriptor: RunnerControls = try await request(["api", "claudes", "runners", runner])
        guard descriptor.id == runner else { throw Failure.invalidResponse }
        return descriptor
    }

    func modelCatalog(for state: SessionControlState) async throws -> SessionModelCatalog {
        try await request(["api", "claudes", "runner-models", state.runner], query: [.init(name: "sid", value: state.id)])
    }

    private func checkControlState(_ previous: SessionControlState) async throws {
        let current = try await sessionState(previous.id, runner: previous.runner)
        guard !current.locked else { throw SessionControlError.locked }
        guard !current.replying else { throw SessionControlError.busy }
        guard current.running == previous.running, current.model == previous.model else {
            throw SessionControlError.changed
        }
        try Task.checkCancellation()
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

    func subagents(_ sid: String) async throws -> [SessionWorker] {
        struct Result: Decodable { let subagents: [SessionWorker] }
        let result: Result = try await request(["api", "claudes", sid, "subagents"],
                                               query: [.init(name: "include_done", value: "true"), .init(name: "limit", value: "80")])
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

    func rename(_ sid: String, to title: String) async throws -> Conversation {
        try await request(["api", "claudes", sid], method: "PATCH", body: JSONEncoder().encode(["title": title]))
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

    func conversations() async throws -> [Conversation] {
        struct Page: Decodable { let sessions: [Conversation] }
        let page: Page = try await request(["api", "claudes"], query: [.init(name: "light", value: "true")])
        return page.sessions
    }

    func history(_ sid: String, before: String? = nil) async throws -> ChatPage {
        var query = [URLQueryItem(name: "limit", value: "50")]
        if let before { query.append(.init(name: "before", value: before)) }
        return try await request(["api", "claudes", sid, "messages"], query: query)
    }

    func send(_ text: String, to sid: String) async throws {
        struct Result: Decodable { let ok: Bool }
        let result: Result = try await request(["api", "claudes", sid, "sdk", "message"],
                                               body: JSONEncoder().encode(["text": text]))
        guard result.ok else { throw ChatFailure.resume }
    }

    #if canImport(Darwin)
    func live(_ sid: String) async throws -> URLSession.AsyncBytes {
        guard var req = makeRequest(["api", "claudes", sid, "jsonl-stream"], query: [], body: nil)
        else { throw Failure.invalidURL }
        req.timeoutInterval = 60
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await transport.bytes(for: req)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard http.statusCode == 200 else { throw Failure.http(http.statusCode) }
        guard response.mimeType == "text/event-stream" else { throw Failure.invalidResponse }
        return bytes
    }
    #endif

    private func request<Value: Decodable>(
        _ segments: [String], query: [URLQueryItem] = [], method: String? = nil, body: Data? = nil,
        contentType: String? = nil
    ) async throws -> Value {
        guard var request = makeRequest(segments, query: query, body: body) else {
            throw Failure.invalidURL
        }
        if let method { request.httpMethod = method }
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw Failure.http(http.statusCode) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(Value.self, from: data)
        } catch {
            throw Failure.invalidResponse
        }
    }

    private func makeRequest(_ segments: [String], query: [URLQueryItem], body: Data?) -> URLRequest? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_~"))
        var path = ""
        for segment in segments {
            guard let encoded = segment.addingPercentEncoding(withAllowedCharacters: allowed),
                  !encoded.isEmpty, segment != ".", segment != ".." else { return nil }
            path += "/" + encoded
        }
        guard var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        parts.percentEncodedPath += path
        parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body.isEmpty ? Data("{}".utf8) : body
        }
        return request
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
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

    var item: WorkItem {
        WorkItem(id: .init(kind: .tasks, value: id), title: name, status: status, updated: updatedAt,
                 message: message, progress: progress, category: type)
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

    var item: WorkItem {
        var plan = planText
        if planTruncated == true, let text = plan {
            plan = text + "\n\n[Plan truncated by server]"
        }
        return WorkItem(id: .init(kind: .todos, value: id), title: title, status: status, updated: updatedAt,
                        message: lastMessage, brief: body, plan: plan, priority: priority)
    }
}
