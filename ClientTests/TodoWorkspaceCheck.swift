import Foundation

private final class TodoFixture: URLProtocol {
    static var pending: [(URLRequest) throws -> (Int, Data)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard !Self.pending.isEmpty else { throw TestError.unexpectedRequest }
            let (status, data) = try Self.pending.removeFirst()(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }

    override func stopLoading() {}
}

private enum TestError: Error { case unexpectedRequest, didNotReject }

@main struct TodoWorkspaceCheck {
    private static func expect(_ method: String, path: String, query: String? = nil,
                               status: Int = 200, json: String) {
        TodoFixture.pending.append { request in
            precondition(request.httpMethod == method)
            precondition(request.url?.path == "/scope/api/todos/fixture/" + path)
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
            precondition(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == query)
            return (status, Data(json.utf8))
        }
    }

    static func main() async throws {
        let conf = URLSessionConfiguration.ephemeral
        conf.protocolClasses = [TodoFixture.self]
        let transport = URLSession(configuration: conf)
        defer { transport.invalidateAndCancel() }
        let api = TaskManagerAPI(baseURL: URL(string: "https://example.invalid/scope")!,
                                 token: "synthetic", transport: transport)
        let id = WorkItem.ID(kind: .todos, value: "fixture")
        let links = #"{"todo_id":"fixture","links":[{"sid":"session-one","source":"owner","linked_at":1760000000}]}"#
        let changed = #"{"todo_id":"fixture","links":[{"sid":"session-one","source":"owner","linked_at":1760000001}]}"#
        let orphan = #"{"todo_id":"fixture","links":[]}"#
        expect("GET", path: "sessions", json: links)
        let initial = try await api.todoSessionLinks(id)
        precondition(initial.count == 1 && initial[0].sid == "session-one")
        expect("GET", path: "sessions", json: changed)
        do {
            _ = try await api.unlinkTodoSession(initial[0], from: id)
            throw TestError.didNotReject
        } catch TodoWorkspaceIssue.changed { }
        precondition(TodoFixture.pending.isEmpty)
        // Success must be fully read back. No automatic destructive replay.
        expect("GET", path: "sessions", json: links)
        expect("DELETE", path: "links/session-one", json: #"{"unlinked":true}"#)
        expect("GET", path: "sessions", json: orphan)
        let final = try await api.unlinkTodoSession(initial[0], from: id)
        precondition(final.isEmpty)
        expect("GET", path: "sessions", json: links)
        expect("DELETE", path: "links/session-one", status: 503, json: "{}")
        do {
            _ = try await api.unlinkTodoSession(initial[0], from: id)
            throw TestError.didNotReject
        } catch TodoWorkspaceIssue.uncertain { }
        precondition(TodoFixture.pending.isEmpty)
        // If the direct route fails between preflight and the confirmed
        // action, neither a normal write nor a Bridge fallback may run.
        var probes = 0
        let switching = api.withResourceRouter({ _ in
            throw TestError.unexpectedRequest
        }, mode: { "bridged" }, probeNormalRoute: {
            probes += 1
            return probes == 1
        })
        expect("GET", path: "sessions", json: links)
        do {
            _ = try await switching.unlinkTodoSession(initial[0], from: id)
            throw TestError.didNotReject
        } catch TodoWorkspaceIssue.routeRequired { }
        precondition(probes == 2 && TodoFixture.pending.isEmpty)
        expect("GET", path: "sessions", json: #"{"todo_id":"other","links":[]}"#)
        do {
            _ = try await api.todoSessionLinks(id)
            throw TestError.didNotReject
        } catch TaskManagerAPI.Failure.invalidResponse { }
        expect("GET", path: "files", json: #"{"files":[{"path":"shared/deliverables/report.md","size":12,"mtime":1760000000}]}"#)
        let files = try await api.todoWorkspaceFiles(id)
        precondition(files.first?.path == "shared/deliverables/report.md")
        expect("GET", path: "file", query: files[0].path, json: ##"{"path":"shared/deliverables/report.md","size":12,"mtime":1760000000,"text":"# Delivered","truncated":true}"##)
        let doc = try await api.todoWorkspaceFile(id, path: files[0].path)
        precondition(doc.text == "# Delivered" && doc.truncated)
        for unsafe in ["../secret", "shared/../secret", "/shared/report", "shared//x", "shared/./x", "shared/", "shared/folder\\x"] {
            do {
                _ = try await api.todoWorkspaceFile(id, path: unsafe)
                throw TestError.didNotReject
            } catch TodoWorkspaceIssue.invalidFile { }
        }
        expect("GET", path: "file", query: files[0].path, json: #"{"path":"shared/other.txt","size":12,"mtime":1760000000,"text":"not the selected file","truncated":false}"#)
        do {
            _ = try await api.todoWorkspaceFile(id, path: files[0].path)
            throw TestError.didNotReject
        } catch TodoWorkspaceIssue.invalidFile { }
        precondition(TodoFixture.pending.isEmpty)
        print("PASS Todo links: identity, fresh unlink, strict receipts and no automatic replay; workspace files: exact path and traversal guards")
    }
}
