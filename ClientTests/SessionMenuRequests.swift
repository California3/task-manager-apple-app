import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private enum MenuCheck: Error { case failed(String) }
private final class RequestFixture: URLProtocol {
    static var pending: [(URLRequest) throws -> (Int, Data)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard !Self.pending.isEmpty else { throw MenuCheck.failed("Unexpected request") }
            let (status, data) = try Self.pending.removeFirst()(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type":"application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main struct SessionMenuRequests {
    static func check(_ condition: Bool, _ label: String) throws {
        guard condition else { throw MenuCheck.failed(label) }
    }
    static func body(_ request: URLRequest) throws -> [String: Any] {
        if let body = request.httpBody {
            return try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
        }
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = stream.read(&buffer, maxLength: buffer.count)
                guard n >= 0 else { throw MenuCheck.failed("Body stream") }
                if n == 0 { break }
                bytes.append(contentsOf: buffer.prefix(n))
            }
            return try JSONSerialization.jsonObject(with: bytes) as? [String: Any] ?? [:]
        }
        return [:]
    }
    static func enqueue(_ method: String, _ path: String, _ json: [String: Any] = [:], status: Int = 200,
                        query: String? = nil, verify: (([String: Any]) throws -> Void)? = nil) {
        RequestFixture.pending.append { request in
            try check(request.httpMethod == method && request.url?.path == "/base" + path, "Exact method/route: \(request.url?.path ?? "nil")")
            try check(request.value(forHTTPHeaderField: "Authorization") == "Bearer menu-fixture", "Configured auth")
            if let query { try check(request.url?.query == query, "Exact query") }
            if let verify { try verify(body(request)) }
            return (status, status == 204 ? Data() : try JSONSerialization.data(withJSONObject: json))
        }
    }
    static func state(keep: Bool = false, title: String = "Menu fixture", runner: String = "sdk", running: Bool = false) -> [String: Any] {
        ["id":"session-menu", "title":title, "runner":runner, "model":"orbit",
         "locked":false, "running":running, "replying":false, "keep_running":keep, "title_locked":false,
         "created_at":100.0, "updated_at":101.0, "workspace_dir":"/fixture/menu", "is_external_ws":false, "is_tm_fork_subdir":false]
    }
    static func freq(enabled: Bool = false) -> [String: Any] {
        ["sid":"session-menu","enabled":enabled,"interval_seconds":enabled ? 120 : 600,
         "message":enabled ? "Review the fixture" : "", "skip_while_replying":true,
         "ignore_past_conversation":false, "next_fire_at":enabled ? 221.0 as Any : NSNull(),
         "last_fired_at":NSNull()]
    }
    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestFixture.self]
        let api = TaskManagerAPI(baseURL: URL(string: "https://menu.invalid/base")!, token: "menu-fixture", transport: URLSession(configuration: config))
        let path = "/api/claudes/session-menu"
        enqueue("GET", path, state())
        let snapshot = try await api.liveSessionMenu("session-menu")
        try check(snapshot.title == "Menu fixture" && snapshot.keepRunning == false, "Live snapshot")
        enqueue("GET", path, state())
        enqueue("PATCH", path, state(keep: true)) { data in
            try check(Set(data.keys) == ["keep_running"] && data["keep_running"] as? Bool == true, "Minimal keep patch")
        }
        try check(try await api.setSessionKeepRunning(true, expected: snapshot).keepRunning == true, "Keep receipt")

        enqueue("GET", path, state())
        enqueue("GET", path + "/freq", freq())
        let previous = try await api.sessionFrequentSend(snapshot.id)
        var edit = FrequentSendEdit(previous)
        edit.enabled = true; edit.intervalSeconds = 120; edit.message = "  Review the fixture  "
        enqueue("GET", path, state())
        enqueue("GET", path + "/freq", freq())
        enqueue("PUT", path + "/freq", freq(enabled: true)) { data in
            try check(Set(data.keys) == ["enabled","interval_seconds","message","skip_while_replying","ignore_past_conversation"], "Exact schedule payload")
            try check(data["enabled"] as? Bool == true && data["interval_seconds"] as? Int == 120 && data["message"] as? String == "Review the fixture", "Schedule values")
        }
        let saved = try await api.saveSessionFrequentSend(edit, previous: previous, expected: snapshot)
        try check(saved.enabled && saved.intervalSeconds == 120, "Frequency receipt")
        enqueue("GET", path, state())
        enqueue("GET", path + "/freq", freq(enabled: true))
        do { _ = try await api.saveSessionFrequentSend(edit, previous: previous, expected: snapshot); throw MenuCheck.failed("Stale schedule mutation") }
        catch SessionMenuIssue.changed {}

        enqueue("GET", path, state())
        enqueue("POST", path + "/auto-title", ["title":"Generated title"], query:"force=1")
        enqueue("GET", path, state(title:"Generated title"))
        try check(try await api.generateSessionTitle(expected: snapshot).title == "Generated title", "Title verified")

        enqueue("GET", path, state())
        enqueue("POST", path + "/share", ["token":"0123456789abcdef","url":"/share/0123456789abcdef","turns":5,"size":100])
        let share = try await api.createSessionReadOnlyShare(expected: snapshot)
        try check(share.url.absoluteString == "https://menu.invalid/base/share/0123456789abcdef", "Share base path")
        enqueue("GET", path, state())
        enqueue("POST", path + "/share", ["token":"0123456789abcdef","url":"https://other.invalid/share/0123456789abcdef","turns":5,"size":100])
        do { _ = try await api.createSessionReadOnlyShare(expected: snapshot); throw MenuCheck.failed("Foreign share accepted") }
        catch SessionMenuIssue.uncertain {}

        enqueue("GET", path, state())
        let markdown = "# Synthetic transcript\n\n## User\nReview the fixture."
        RequestFixture.pending.append { request in
            try check(request.httpMethod == "GET" && request.url?.path == "/base" + path + "/export", "Exact Markdown route")
            try check(request.value(forHTTPHeaderField: "Authorization") == "Bearer menu-fixture", "Markdown auth")
            return (200, Data(markdown.utf8))
        }
        try check(try await api.exportSessionMarkdown(expected: snapshot) == markdown, "Exact Markdown contents")

        let descriptor: [String:Any] = ["id":"codex","label":"Codex","available":true,"transport":"headless-ndjson"]
        enqueue("GET", "/api/claudes/runners/codex", descriptor)
        enqueue("GET", path, state())
        enqueue("PATCH", path, state(runner:"codex")) { data in
            try check(Set(data.keys) == ["runner"] && data["runner"] as? String == "codex", "Runner patch")
        }
        try check(try await api.changeSessionRunner("codex", expected: snapshot).runner == "codex", "Runner receipt")

        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        let expected = try decoder.decode(Conversation.self, from: JSONSerialization.data(withJSONObject: state(running:true)))
        enqueue("GET", path, state(running:true))
        enqueue("POST", path + "/kill", ["killed":true,"signal":"SIGTERM"], query:"sig=TERM")
        enqueue("GET", path, state(running:false))
        try await api.verifiedSessionMaintenance(expected, delete:false)
        let expectedStopped = try decoder.decode(Conversation.self, from: JSONSerialization.data(withJSONObject: state()))
        enqueue("GET", path, state())
        enqueue("DELETE", path, status:204)
        enqueue("GET", path, status:404)
        try await api.verifiedSessionMaintenance(expectedStopped, delete:true)
        try check(RequestFixture.pending.isEmpty, "No unexpected or replayed request")
        print("PASS live session menu exact metadata/title/frequency/runner/Markdown/immutable share/stop/delete contracts")
    }
}
