import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class GroupIntercept: URLProtocol {
    static var expected: [(URLRequest) throws -> (Int, Data)] = []
    static var unexpected = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard !Self.expected.isEmpty else {
            Self.unexpected += 1
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, data) = try Self.expected.removeFirst()(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main private struct GroupManagementCheck {
    static let alpha = #"{"id":"alpha","name":"Design","sort_order":1,"created_at":100,"updated_at":100}"#
    static let beta = #"{"id":"beta","name":"Research","sort_order":2,"created_at":101,"updated_at":101}"#
    static func rows(_ source: String?, _ other: String?, _ free: String?) -> String {
        func session(_ id: String, _ title: String, _ group: String?) -> String {
            #"{"id":"\#(id)","title":"\#(title)","running":true,"group_id":\#(group.map { "\"\($0)\"" } ?? "null")}"#
        }
        return [session("sample", "Sample", source), session("worker", "Worker", other), session("free", "Free", free), session("bystander", "Bystander", "beta")].joined(separator: ",")
    }
    static func roster(_ groups: String, _ sessions: String) -> String { "{\"groups\":[\(groups)],\"sessions\":[\(sessions)]}" }
    static let initial = roster(alpha + "," + beta, rows("alpha", "alpha", nil))
    static func request(_ method: String, _ path: String, status: Int = 200, response: String,
                        check: ((URLRequest) -> Void)? = nil) {
        GroupIntercept.expected.append { request in
            precondition(request.httpMethod == method && request.url?.path == "/test/api/claudes" + path)
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
            check?(request)
            return (status, Data(response.utf8))
        }
    }
    static func read(_ response: String) { request("GET", "", response: response) { request in
        precondition(request.url?.query == "light=true")
    } }
    static func assertDone() {
        precondition(GroupIntercept.expected.isEmpty && GroupIntercept.unexpected == 0, "unexpected/missing requests")
    }
    static func jsonBody(_ request: URLRequest) -> [String: Any] {
        let bytes: Data
        if let body = request.httpBody { bytes = body }
        else {
            let stream = request.httpBodyStream!
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                precondition(count >= 0)
                if count == 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            bytes = data
        }
        return try! JSONSerialization.jsonObject(with: bytes) as! [String: Any]
    }
    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GroupIntercept.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let api = TaskManagerAPI(baseURL: URL(string: "https://group.invalid/test")!, token: "fixture", transport: transport)
        read(initial)
        let current = try await api.groupManagementRoster()
        let source = current.group("alpha")!, target = current.group("beta")!
        let members: Set<String> = ["sample", "worker"]
        let delete = ConversationGroupManagementOperation.delete(group: source, visibleMembers: members)
        let afterDelete = roster(beta, rows(nil, nil, nil))
        read(initial)
        request("DELETE", "/groups/alpha", response: #"{"ok":true,"moved_to_unclassified":2}"#)
        read(afterDelete)
        let deleted = try await api.performGroupManagement(delete)
        precondition(deleted.verified && deleted.roster.group("alpha") == nil && deleted.confirmedMembers == members)
        precondition(deleted.roster.members(of: "beta") == ["bystander"] && deleted.roster.sessions.count == current.sessions.count)
        assertDone()
        // Same name but a new revision must reject before issuing DELETE.
        read(initial.replacingOccurrences(of: #""updated_at":100"#, with: #""updated_at":102"#))
        do { _ = try await api.performGroupManagement(delete); preconditionFailure("stale group") }
        catch ConversationGroupManagementIssue.changed {}
        assertDone()
        // Membership changed while reviewing: fail before mutation.
        read(roster(alpha + "," + beta, rows("alpha", nil, nil)))
        do { _ = try await api.performGroupManagement(delete); preconditionFailure("changed members") }
        catch ConversationGroupManagementIssue.changed {}
        assertDone()
        read(initial)
        request("DELETE", "/groups/alpha", status: 503, response: "{}")
        read(afterDelete)
        let reconciled = try await api.performGroupManagement(delete)
        precondition(!reconciled.verified && reconciled.stateVerified && !reconciled.receiptVerified)
        assertDone()
        read(initial)
        request("DELETE", "/groups/alpha", response: #"{"ok":true,"moved_to_unclassified":2}"#)
        read(roster(beta, rows(nil, "beta", nil)))
        let partial = try await api.performGroupManagement(delete)
        precondition(!partial.verified && partial.confirmedMembers == ["sample"])
        assertDone()
        // Bulk same-source move uses a server-enforced membership guard; each
        // session is verified on a fresh read, not inferred from moved count.
        let move = ConversationGroupManagementOperation.move(source: source, destination: target, selected: members)
        read(initial)
        request("POST", "/group-move", response: #"{"ok":true,"group_id":"beta","moved":2}"#) { request in
            let body = jsonBody(request)
            precondition(body["expected_group_id"] as? String == "alpha" && body["unclassified_only"] == nil)
            precondition(body["group_id"] as? String == "beta" && body["sids"] as? [String] == ["sample", "worker"])
        }
        read(roster(alpha + "," + beta, rows("beta", "beta", nil)))
        let moved = try await api.performGroupManagement(move)
        precondition(moved.verified && moved.confirmedMembers == members)
        assertDone()
        // Concurrent server-side source conflict must not replay the batch.
        read(initial)
        request("POST", "/group-move", status: 409, response: "{}")
        read(roster(alpha + "," + beta, rows("alpha", nil, nil)))
        let conflict = try await api.performGroupManagement(move)
        precondition(!conflict.verified && conflict.confirmedMembers.isEmpty)
        assertDone()
        let join = ConversationGroupManagementOperation.move(source: nil, destination: target, selected: ["free"])
        read(initial)
        request("POST", "/group-move", response: #"{"ok":true,"group_id":"beta","moved":1}"#) { request in
            let body = jsonBody(request)
            precondition(body["expected_group_id"] == nil && body["unclassified_only"] as? Bool == true)
            precondition(body["sids"] as? [String] == ["free"])
        }
        read(roster(alpha + "," + beta, rows("alpha", "alpha", "beta")))
        let joined = try await api.performGroupManagement(join)
        precondition(joined.verified)
        assertDone()
        let leave = ConversationGroupManagementOperation.move(source: source, destination: nil, selected: ["sample"])
        read(initial)
        request("POST", "/group-move", response: #"{"ok":true,"group_id":null,"moved":1}"#) { request in
            let body = jsonBody(request)
            precondition(body["group_id"] is NSNull && body["expected_group_id"] as? String == "alpha")
        }
        read(roster(alpha + "," + beta, rows(nil, "alpha", nil)))
        let left = try await api.performGroupManagement(leave)
        precondition(left.verified)
        assertDone()
        var checks = 0
        let routeDrops = api.withResourceRouter({ _ in preconditionFailure("must not use Bridge") }, mode: { "bridged" }, probeNormalRoute: {
            checks += 1; return checks == 1
        })
        read(initial)
        do { _ = try await routeDrops.performGroupManagement(delete); preconditionFailure("route dropped before write") }
        catch ConversationGroupManagementIssue.directRequired {}
        assertDone()
        let oldGroups = roster(#"{"id":"alpha","name":"Design"}"# + "," + beta, rows("alpha", "alpha", nil))
        read(oldGroups)
        let old = try await api.groupManagementRoster()
        read(oldGroups)
        do {
            _ = try await api.performGroupManagement(.delete(group: old.group("alpha")!, visibleMembers: members))
            preconditionFailure("legacy group has no identity")
        } catch ConversationGroupManagementIssue.missingVersion {}
        assertDone()
        print("PASS group deletion preserves sessions; stale/group-members, uncertain receipt, partial readback, source-guarded moves, Bridge transition, old API verified")
    }
}
