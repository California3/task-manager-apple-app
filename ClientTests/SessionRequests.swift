import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Intercepts requests inside URLSession. The checks never connect to a host.
private final class Interceptor: URLProtocol {
    static var respond: (URLRequest) throws -> (Int, Data) = { _ in throw Check.failed("unexpected request") }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.respond(request)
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
            Interceptor.respond = { request in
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
