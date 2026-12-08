import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Intercepts requests inside URLSession. The checks never connect to a host.
private final class Interceptor: URLProtocol {
    static var pending: [(URLRequest) throws -> (Int, Data)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard !Self.pending.isEmpty else { throw Check.failed("unexpected request") }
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

private enum Check: Error { case failed(String) }

@main
struct SessionRequests {
    private static func check(_ condition: Bool, _ label: String) throws {
        guard condition else { throw Check.failed(label) }
    }

    private static func payload(of request: URLRequest) throws -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw Check.failed("request body stream") }
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Interceptor.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let root = try TaskManagerAPI.serverURL("https://example.invalid/work/")
        let secret = UUID().uuidString
        let api = TaskManagerAPI(baseURL: root, token: secret, transport: transport)
        let sid = "session-1"
        let row = #"{"id":"session-1","title":"Example","runner":"sdk","starred":false}"#
        func expect(_ verb: String, _ path: String, body: [String: AnyHashable]? = nil,
                    query: [String: String] = [:], status: Int = 200, reply: String) {
            Interceptor.pending.append { request in
                let url = try URLComponents(url: request.url!, resolvingAgainstBaseURL: false).unwrap()
                try check(url.host == "example.invalid" && url.percentEncodedPath == "/work/api/claudes" + path, "URL scope")
                try check(url.queryItems?.count ?? 0 == query.count, "query count")
                for item in url.queryItems ?? [] { try check(query[item.name] == item.value, "query value") }
                try check(request.httpMethod == verb, "HTTP verb")
                try check(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret, "profile credential")
                if let body {
                    let bytes = try payload(of: request).unwrap()
                    let expected = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
                    let actual = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: bytes), options: [.sortedKeys])
                    try check(actual == expected, "body for " + verb + " " + path)
                } else { try check(try payload(of: request) == nil, "unexpected body") }
                return (status, Data(reply.utf8))
            }
        }
        expect("POST", "", body: ["title":"Example", "runner":"sdk"], status: 201, reply: row)
        try check(try await api.newConversation(title: "Example").id == sid, "create")
        expect("PATCH", "/session-1", body: ["title":"Edited"], reply: row.replacingOccurrences(of: "Example", with: "Edited"))
        try check(try await api.rename(sid, to: "Edited").title == "Edited", "rename")
        expect("PATCH", "/session-1/star", body: ["starred": true], reply: #"{"ok":true,"id":"session-1","starred":true}"#)
        try check(try await api.setStarred(true, for: sid), "star")
        expect("DELETE", "/session-1/pins/turn%2F1", reply: #"{"ok":true}"#)
        try await api.unpin("turn/1", in: sid)
        expect("GET", "", query: ["light":"true"], reply: #"{"sessions":[{"id":"old","title":""}]}"#)
        let legacy = try await api.conversations()
        try check(legacy.first?.displayTitle == "old" && legacy.first?.starred == nil, "legacy row")
        expect("GET", "/session-1/messages", query: ["limit":"50", "before":"older:1"], reply: #"{"messages":[],"has_more":false,"oldest_ts":null}"#)
        try check(try await api.history(sid, before: "older:1").hasMore == false, "history cursor")
        expect("PATCH", "/session-1/star", body: ["starred":false], reply: #"{"ok":true,"id":"other","starred":false}"#)
        do {
            _ = try await api.setStarred(false, for: sid)
            throw Check.failed("wrong session accepted")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        expect("PATCH", "/session-1", body: ["title":"Edited"], status: 403, reply: "{}")
        do {
            _ = try await api.rename(sid, to: "Edited")
            throw Check.failed("denied rename accepted")
        } catch TaskManagerAPI.Failure.http(403) {}
        let branch = #"{"id":"fork-1","title":"Branch"}"#
        expect("POST", "/session-1/fork", body: [:], reply: branch)
        try check(try await api.fork(sid).id == "fork-1", "full fork")
        expect("POST", "/session-1/fork", body: ["up_to_message_id":"turn-1"], reply: branch)
        try check(try await api.fork(sid, through: "turn-1").id == "fork-1", "message-bound fork")
        expect("POST", "/session-1/fork", body: [:], reply: row)
        do {
            _ = try await api.fork(sid)
            throw Check.failed("source returned as fork")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        func stateRow(model: String = "orbit", running: Bool = true, replying: Bool = false,
                      id: String = "session-1", locked: Bool = false) -> String {
            #"{"id":"\#(id)","model":"\#(model)","runner":"sdk","running":\#(running),"replying":\#(replying),"locked":\#(locked)}"#
        }
        func expectState(_ row: String) { expect("GET", "/session-1", reply: row) }
        expectState(stateRow())
        let original = try await api.sessionState(sid, runner: "sdk")
        expect("GET", "/runners/sdk", reply: #"{"id":"sdk","transport":"headless-ndjson","features":{"model_set":{"status":"native"},"compact":{"status":"unsupported"}}}"#)
        let controls = try await api.controls(for: "sdk")
        try check(controls.supports("model_set") && !controls.supports("compact") && !controls.supports("absent"), "feature gates")
        expect("GET", "/runner-models/sdk", query: ["sid":sid], reply: #"{"providers":[{"models":[{"model":"orbit","label":"Orbit"},{"model":"orbit[1m]","label":"Orbit [1m]"}]}],"supports_1m":true}"#)
        let catalog = try await api.modelCatalog(for: original)
        try check(catalog.supports1M == true && catalog.choices.map(\.id) == ["orbit"], "session catalog")
        var choice = SessionModelChoice("orbit[1M]")
        try check(choice.base == "orbit" && choice.value == "orbit[1m]", "extended selection")
        choice.base = ""
        try check(choice.value == "", "runner default has no context suffix")
        expectState(stateRow())
        expect("POST", "/session-1/sdk/set-model", body: ["model":"orbit[1m]"], reply: #"{"ok":true}"#)
        try await api.changeModel(to: "orbit[1m]", from: original)
        expectState(stateRow(replying: true))
        do { try await api.changeModel(to: "", from: original); throw Check.failed("busy model write") }
        catch SessionControlError.busy {}
        expectState(stateRow(id: "elsewhere"))
        do { try await api.changeModel(to: "", from: original); throw Check.failed("cross-session model write") }
        catch SessionControlError.changed {}
        expectState(stateRow())
        expect("POST", "/session-1/sdk/set-model", body: ["model":""], reply: #"{"ok":false,"needs_resume":true}"#)
        do { try await api.changeModel(to: "", from: original); throw Check.failed("unconfirmed live change") }
        catch SessionControlError.stopped {}
        expectState(stateRow(running: false))
        let stopped = try await api.sessionState(sid, runner: "sdk")
        expectState(stateRow(running: false))
        expect("PATCH", "/session-1", body: ["model":""], reply: stateRow(model: "", running: false))
        try await api.changeModel(to: "", from: stopped)
        print("PASS session model catalog, 1M, reset, active and stopped sessions, busy and identity guards")
        let detail = #"{"total_tokens":100,"input_tokens":60,"output_tokens":20,"cache_read_input_tokens":18,"cache_creation_input_tokens":2,"cost_usd":0.12,"estimated_cost_usd":0.01,"cache_hit_pct":22.5,"by_model":{"orbit_v2":{"input_tokens":60,"cost_usd":0.12}}}"#
        expect("GET", "/session-1/cost-tokens", reply: detail)
        let usage = try await api.usage(sid)
        try check(usage.totalTokens == 100 && usage.cacheHitPct == 22.5 && usage.totals.cacheReadInputTokens == 18 &&
                  usage.totals.estimatedCostUsd == 0.01 && usage.byModel["orbit_v2"]?.costUsd == 0.12, "usage breakdown")
        expect("GET", "/session-1/cost-tokens", reply: #"{"total_tokens":null,"cost_usd":null,"by_model":{}}"#)
        try check(try await !api.usage(sid).hasData, "missing usage")
        expect("GET", "/session-1/cost-tokens", reply: #"{"cost_usd":0,"output_tokens":0}"#)
        try check(try await api.usage(sid).hasData, "zero usage")
        for (payload, fraction): (String, Double?) in [
            (#"{"ok":true,"data":{"totalTokens":125,"maxTokens":1000,"percentage":12.5}}"#, 0.125),
            (#"{"ok":true,"data":{"context_tokens":250,"context_window":1000}}"#, 0.25),
            (#"{"ok":true,"data":{"totalTokens":0,"maxTokens":0}}"#, nil),
            (#"{"ok":false,"data":{"totalTokens":400,"maxTokens":800}}"#, nil)
        ] {
            expect("GET", "/session-1/sdk/context-usage", reply: payload)
            try check(try await api.context(sid)?.fractionUsed == fraction, "context window")
        }
        print("PASS token and cost breakdowns, zero versus unavailable usage, native and plugin context windows")
        func compactSupport(_ status: String) {
            expect("GET", "/runners/sdk", reply: #"{"id":"sdk","transport":"headless-ndjson","features":{"compact":{"status":"\#(status)"}}}"#)
        }
        compactSupport("native")
        expectState(stateRow())
        expect("POST", "/session-1/sdk/message", body: ["text":"/compact"], reply: #"{"ok":true}"#)
        try await api.compact(original)
        compactSupport("native")
        expectState(stateRow(replying: true))
        do { try await api.compact(original); throw Check.failed("busy compact") }
        catch SessionControlError.busy {}
        compactSupport("native")
        expectState(stateRow(locked: true))
        do { try await api.compact(original); throw Check.failed("locked compact") }
        catch SessionControlError.locked {}
        compactSupport("unsupported")
        do { try await api.compact(original); throw Check.failed("unsupported compact") }
        catch SessionControlError.unsupported {}
        do { try await api.compact(stopped); throw Check.failed("started a stopped session") }
        catch SessionControlError.stopped {}
        compactSupport("native")
        expectState(stateRow())
        expect("POST", "/session-1/sdk/message", body: ["text":"/compact"], status: 403, reply: "{}")
        do { try await api.compact(original); throw Check.failed("unauthorized compact") }
        catch TaskManagerAPI.Failure.http(403) {}
        print("PASS compact request, locked, busy, stopped, unsupported and denied cases")
        try check(Interceptor.pending.isEmpty, "all expected requests consumed")
        try await verifyTranscript()
        print("PASS create, rename, star, unpin, legacy list, pagination, full and message-bound forks, response identity and denied writes")
    }
}

private extension Optional {
    func unwrap() throws -> Wrapped {
        guard let value = self else { throw Check.failed("missing required value") }
        return value
    }
}

extension SessionRequests {
    private static func verifyTranscript() async throws {
        func event(_ id: Int, _ content: String? = nil) throws -> ChatEvent {
            let payload: [String: Any] = ["uuid": String(id), "type": "assistant",
                "message": ["content": [["type":"text", "text": content ?? String(id)]]]]
            return try JSONDecoder().decode(ChatEvent.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        func page(_ ids: ClosedRange<Int>) throws -> ChatPage {
            ChatPage(messages: try ids.map { try event($0) }, hasMore: ids.lowerBound > 0,
                     oldestTs: String(ids.lowerBound))
        }
        var history = ConversationHistory()
        history.receiveLatest(try page(5...54))
        history.prepend(try page(0...5), requested: "5")
        try check(history.turns.count == 55 && history.before == nil, "older overlap")
        let finished = try event(54, "updated text")
        history.append([finished, finished])
        try check(history.turns.last?.text == finished.text && history.turns.count == 55, "replayed turn update")
        var cursors: [String] = []
        let pages = try await history.catchUpPages(latest: page(140...189)) { before in
            cursors.append(before)
            switch before {
            case "140": return try page(90...139)
            case "90": return try page(40...89)
            default: throw Check.failed("unnecessary fetch")
            }
        }
        for page in pages { history.receiveLatest(page) }
        try check(cursors == ["140", "90"] && history.turns.map(\.id) == (0...189).map(String.init),
                  "reconnect across two missing pages")
        do {
            _ = try await history.catchUpPages(latest: page(250...299)) { _ in try page(250...299) }
            throw Check.failed("repeated cursor accepted")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        print("PASS history overlap, replay, updated turns, reconnect gap and repeated cursor")
    }
}
