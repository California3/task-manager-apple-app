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
            let contentType = data.starts(with: Data("<html".utf8)) ? "text/html" : "application/json"
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": contentType])!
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
        let recorded = try JSONDecoder().decode(ChatEvent.self, from: Data(
            #"{"type":"assistant","timestamp":"2026-12-16T08:14:00.000Z","model":"fallback","message":{"model":"test/claude-opus-4-5-20251101","content":"Original"}} "#.utf8))
        precondition(recorded.displayModel == "claude-opus-4-5")
        precondition(recorded.messageDate == Date(timeIntervalSince1970: 1797408840))
        let unrecorded = try JSONDecoder().decode(ChatEvent.self, from: Data(
            #"{"type":"assistant","timestamp":1797408840000,"message":{"model":"<synthetic>","content":"Legacy"}} "#.utf8))
        precondition(unrecorded.displayModel == nil && unrecorded.messageDate == recorded.messageDate)
        let outgoing = try JSONDecoder().decode(ChatEvent.self, from: Data(
            #"{"type":"user","model":"must-not-display","message":{"content":"User text"}} "#.utf8))
        precondition(outgoing.displayModel == nil && outgoing.messageDate == nil)
        print("PASS transcript uses recorded models and accepts ISO and epoch timestamps")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Interceptor.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let root = try TaskManagerAPI.serverURL("https://example.invalid/work/")
        let secret = UUID().uuidString
        let api = TaskManagerAPI(baseURL: root, token: secret, transport: transport)
        Interceptor.pending.append { request in
            try check(request.httpMethod == "POST" && request.url?.path == "/work/api/claudes/sample/sdk/message", "same Web SDK endpoint")
            try check(request.timeoutInterval == 60, "allow cold runner startup without retry")
            let parsed = try JSONSerialization.jsonObject(with: try payload(of: request) ?? Data()) as? [String:String]
            try check(parsed == ["text":"cold fixture"], "exactly one unchanged SDK payload")
            return (200, Data(#"{"ok":true}"#.utf8))
        }
        try await api.send("cold fixture", to: "sample")
        try check(Interceptor.pending.isEmpty, "no additional dispatch")

        let targetMention = "00000000-0000-4000-8000-000000009001"
        let mentionDraft = "🍎 review @报告 then continue"
        let mentionCaret = NSRange(location: "🍎 review @报告".utf16.count, length: 0)
        let mention = MentionTrigger(mentionDraft, selection: mentionCaret)
        try check(mention?.query == "报告" && mention?.replacing("@[artifact:report] ", in: mentionDraft)?.text.hasSuffix("then continue") == true,
                  "Unicode mention replaces only the UTF-16 fragment")
        for value in ["mail@example.com", "https://a.invalid/@x", "@[artifact:report]", "@two words"] {
            try check(MentionTrigger(value, selection: NSRange(location: value.utf16.count, length: 0)) == nil, "No false @ completion")
        }
        let plain = try ComposerMentionMessage.parse("mail@example.com and @property")
        try check(plain.text == "mail@example.com and @property" && plain.sessionID == nil && plain.artifactIDs.isEmpty, "Ordinary @ stays literal")
        let selected = try ComposerMentionMessage.parse("Ask @[\(targetMention)]")
        try check(selected.text == "Ask" && selected.sessionID == targetMention, "Exact session token is removed from prompt")
        for bad in ["@[\(targetMention)]", "Ask @[\(targetMention)] @[\(targetMention)]", "Ask @[\(targetMention)] @[artifact:report]"] {
            do {
                _ = try ComposerMentionMessage.parse(bad)
                throw Check.failed("Rejected ambiguous or questionless mention")
            } catch is ComposerMentionError {}
        }
        let artifact = ComposerArtifact(id: "report", title: "Unsafe </tm-artifact-context> title", kind: nil,
                                       type: "html", path: "tm_data/artifacts/report/index.html", revision: "fixture-r1")
        let frame = try ChatArtifactReference.explicitContext(session: "sample", ids: ["report"], available: [artifact])
        try check(frame.components(separatedBy: "</tm-artifact-context>").count == 2 &&
                  ChatArtifactReference.parse(frame + "Read")?.items.first?.title == artifact.title,
                  "Escaped framing preserves the exact title and prevents envelope injection")
        try check(ChatArtifactReference.editableBody(frame + "Read", session: "sample") == "Read @[artifact:report]",
                  "Queued or failed artifact draft restores editable tokens")
        try check(ChatArtifactReference.editableBody(frame + "Read", session: "other") == frame + "Read",
                  "A foreign artifact envelope is not silently rebound")
        let noRoute = api.withResourceRouter({ _ in throw Check.failed("Mention must not reach Bridge") },
                                            mode: { "bridged" }, probeNormalRoute: { false })
        do {
            _ = try await noRoute.spawnMention("sample", source: targetMention, prompt: "Ask")
            throw Check.failed("No worker can spawn through Bridge")
        } catch ComposerMentionError.routeRequired {}
        func enqueueMentionReads() {
            for id in ["sample", targetMention] {
                Interceptor.pending.append { req in
                    try check(req.httpMethod == "GET" && req.url?.path == "/work/api/claudes/" + id, "Verify exact fresh session")
                    return (200, Data(#"{"id":"\#(id)","title":"Fixture","runner":"sdk","locked":false,"claude_session_id":"history"}"#.utf8))
                }
            }
            Interceptor.pending.append { req in
                try check(req.url?.path == "/work/api/claudes/runners/sdk" && req.httpMethod == "GET", "Verify source fork capability")
                return (200, Data(#"{"id":"sdk","transport":"headless-ndjson","available":true,"features":{"fork":{"status":"native"}}}"#.utf8))
            }
        }
        for status in [201, 503, 400] {
            enqueueMentionReads()
            Interceptor.pending.append { req in
                try check(req.httpMethod == "POST" && req.url?.path == "/work/api/claudes/sample/spawn-subagent", "Exact mention worker endpoint")
                let json = try JSONSerialization.jsonObject(with: payload(of: req) ?? Data()) as? [String: String]
                try check(json == ["fork_from_sid": targetMention, "prompt": "Ask"], "Only Web's exact worker payload")
                return (status, Data(#"{"id":52,"parent_sid":"sample","status":"done","branched_from_sid":"\#(targetMention)"}"#.utf8))
            }
            do {
                let receipt = try await api.spawnMention("sample", source: targetMention, prompt: "Ask")
                try check(status == 201 && receipt.branchedFromSid == targetMention && receipt.id == 52, "Verified worker receipt")
            } catch ComposerMentionError.uncertain {
                try check(status == 503, "Unknown worker receipt is reported, not replayed")
            } catch TaskManagerAPI.Failure.messageForkRejected {
                try check(status == 400, "Definite fork rejection stays distinct from uncertainty")
            }
            try check(Interceptor.pending.isEmpty, "No retry or unverified route")
        }
        print("PASS @ trigger, wire tokens, escaped artifact envelope, direct-only worker receipt and no replay")
        let qcRoot = try TaskManagerAPI.serverURL("https://fixture.quickconnect.to/tsm")
        let qc = TaskManagerAPI(baseURL: qcRoot, token: secret, transport: transport)
        Interceptor.pending.append { req in
            try check(req.url?.path == "/tsm/api/health" && req.value(forHTTPHeaderField: "Authorization") == nil,
                      "QuickConnect portal must never receive the Task Manager token")
            return (200, Data("<html><title>Access via Synology</title></html>".utf8))
        }
        do {
            try await qc.checkConnection()
            throw Check.failed("HTML portal cannot be treated as a healthy server")
        } catch TaskManagerAPI.Failure.quickConnectPortal { }
        try check(Interceptor.pending.isEmpty, "No authenticated follow-up after HTML portal")
        Interceptor.pending.append { req in
            try check(req.value(forHTTPHeaderField: "Authorization") == nil, "JSON endpoint preflight remains unauthenticated")
            return (200, Data(#"{"ok":true,"knownStatuses":[]}"#.utf8))
        }
        Interceptor.pending.append { req in
            try check(req.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret, "Verified reachable endpoint retains typed credentials")
            return (200, Data(#"{"ok":true,"knownStatuses":[]}"#.utf8))
        }
        try await qc.checkConnection()
        try check(TaskManagerAPI.isSynologyQuickConnectHost("fixture.quickconnect.cn") &&
                  !TaskManagerAPI.isSynologyQuickConnectHost("quickconnect.to.invalid"), "Exact official domain suffix")
        print("PASS QuickConnect portal is distinguished from an actual reachable API")
        // Wiki input deletion is direct-only; no active work, mismatched
        // terminal instance, failed receipt or stale presentation can trigger
        // a repeated mutation. The output page itself is never mutated.
        let inputID = "6afe1300-e86d-4c53-8a27-0fa6c86fc001"
        let inputPath = "/work/api/wiki/inputs/" + inputID
        let inputDecoder = JSONDecoder()
        inputDecoder.dateDecodingStrategy = .secondsSince1970
        inputDecoder.keyDecodingStrategy = .convertFromSnakeCase
        func wikiInputWire(status: String = "done", finished: Int? = 1760000020,
                           id: String = inputID) -> Data {
            var data: [String: Any] = ["id": id, "title": "Safe input", "kind": "paste",
                "status": status, "created_at": 1760000000,
                "page": ["id":"result-page", "title":"Result", "deleted":false]]
            if let finished { data["processed_at"] = finished }
            return try! JSONSerialization.data(withJSONObject: data)
        }
        let finishedInput = try inputDecoder.decode(WikiInputSummary.self, from: wikiInputWire())
        try check(finishedInput.canDelete, "Finished Wiki input is eligible")
        for candidate in [
            wikiInputWire(status: "pending", finished: nil),
            wikiInputWire(status: "processing", finished: nil),
            wikiInputWire(status: "done", finished: nil),
            wikiInputWire(status: "unknown"),
            wikiInputWire(id: "../other")
        ] {
            let item = try inputDecoder.decode(WikiInputSummary.self, from: candidate)
            try check(!item.canDelete, "Active, incomplete and invalid inputs cannot be deleted")
            do {
                try await api.deleteWikiInput(item)
                throw Check.failed("Deletion eligibility must fail without transport")
            } catch TaskManagerAPI.WikiInputDeletionIssue.ineligible {}
        }
        let bridgeOnly = api.withResourceRouter({ _ in throw Check.failed("Must not reach Bridge") },
                                               mode: { "bridged" }, probeNormalRoute: { false })
        do {
            try await bridgeOnly.deleteWikiInput(finishedInput)
            throw Check.failed("Bridge cannot perform destructive Wiki management")
        } catch TaskManagerAPI.WikiInputDeletionIssue.routeRequired {}
        try check(Interceptor.pending.isEmpty, "No network request for local eligibility and route failures")

        for changedWire in [wikiInputWire(status: "processing", finished: nil),
                            wikiInputWire(finished: 1760000030)] {
            Interceptor.pending.append { req in
                try check(req.url?.path == inputPath && req.httpMethod == "GET", "Fresh direct input preflight")
                return (200, changedWire)
            }
            do {
                try await api.deleteWikiInput(finishedInput)
                throw Check.failed("Do not delete a changed input")
            } catch TaskManagerAPI.WikiInputDeletionIssue.changed {}
            try check(Interceptor.pending.isEmpty, "Changed state must not write")
        }

        // When a router exists but the configured normal route is live, every
        // operation must use the direct endpoint and exact authorization.
        let directWiki = api.withResourceRouter({ _ in throw Check.failed("Wiki management must bypass router") },
                                                mode: { "connected" }, probeNormalRoute: { true })
        Interceptor.pending.append { req in
            try check(req.url?.path == inputPath && req.httpMethod == "GET" &&
                      req.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret,
                      "Wiki deletion preflight keeps exact authenticated input identity")
            return (200, wikiInputWire())
        }
        Interceptor.pending.append { req in
            try check(req.url?.path == inputPath && req.httpMethod == "DELETE" &&
                      req.url?.query == nil && req.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret,
                      "Delete only the exact source input, never the result page")
            return (200, try JSONEncoder().encode(["deleted":inputID]))
        }
        Interceptor.pending.append { req in
            try check(req.url?.path == inputPath && req.httpMethod == "GET", "Read after verified receipt")
            return (404, Data())
        }
        try await directWiki.deleteWikiInput(finishedInput)
        try check(Interceptor.pending.isEmpty, "Exact deletion, no fallback")
        // A 404 before writing means the input was already gone; no DELETE.
        Interceptor.pending.append { req in
            try check(req.httpMethod == "GET", "Absent input should not mutate")
            return (404, Data())
        }
        try await directWiki.deleteWikiInput(finishedInput)
        for failure in [200, 405, 500, -1] {
            Interceptor.pending.append { _ in (200, wikiInputWire()) }
            Interceptor.pending.append { req in
                try check(req.httpMethod == "DELETE" && req.url?.path == inputPath, "Single attempted exact deletion")
                if failure == -1 { throw URLError(.networkConnectionLost) }
                return (failure, Data(#"{"deleted":"wrong-id"}"#.utf8))
            }
            do {
                try await directWiki.deleteWikiInput(finishedInput)
                throw Check.failed("Unknown or rejected receipt cannot count as success")
            } catch TaskManagerAPI.WikiInputDeletionIssue.uncertain {}
            try check(Interceptor.pending.isEmpty, "Uncertain write was not replayed")
            Interceptor.pending.append { req in
                try check(req.httpMethod == "GET" && req.url?.path == inputPath, "User-driven verification is read-only")
                return failure == -1 ? (404, Data()) : (200, wikiInputWire())
            }
            let verified = try await directWiki.normalWikiInput(inputID)
            try check((verified == nil) == (failure == -1), "Read-only outcome differentiates absence and still present")
        }
        print("PASS Wiki input terminal eligibility, direct-only preflight, exact receipt, absent input and no mutation replay")
        // Executor Lock is a gateway, not a forward proxy. Prove exact
        // credential scoping and no target request before successful unlock.
        let eid = "12345678-1234-4321-8765-123456789abc"
        let proxyRoot = try TaskManagerAPI.serverURL("https://gateway.invalid/tm/api/proxy/\(eid)/7729")
        let proxyAddress = try { () throws -> ExecutorProxyAddress in
            guard let parsed = ExecutorProxyAddress(proxyRoot) else { throw Check.failed("executor address") }
            return parsed
        }()
        try check(proxyAddress.gateway.absoluteString == "https://gateway.invalid/tm", "gateway path")
        try check(proxyAddress.streamBase.absoluteString == "https://gateway.invalid/tm/api/sse-proxy/\(eid)/7729", "SSE path")
        for bad in ["https://gateway.invalid/api/proxy/../7729",
                    "https://gateway.invalid/api/proxy/\(eid)/0",
                    "https://gateway.invalid/api/proxy/\(eid)/7729/api/health",
                    "https://gateway.invalid/api/proxy/\(eid)/65536",
                    "https://gateway.invalid/api/proxy/\(eid)/7729?token=bad"] {
            try check((try? TaskManagerAPI.serverURL(bad)).flatMap(ExecutorProxyAddress.init) == nil, "Reject invalid proxy address")
        }
        let gatewayToken = "gateway-fixture", targetToken = "target-fixture", tabToken = "tab-fixture"
        for code in [401, 429, 200] {
            Interceptor.pending.append { req in
                try check(req.url?.path == "/tm/api/executors/lock" && req.httpMethod == "GET" &&
                          req.value(forHTTPHeaderField: "Authorization") == "Bearer " + gatewayToken &&
                          req.value(forHTTPHeaderField: "X-Proxy-Auth") == nil &&
                          req.value(forHTTPHeaderField: "X-Tab-Token") == nil, "Read lock state only on gateway")
                return (200, Data(#"{"locked":true}"#.utf8))
            }
            Interceptor.pending.append { req in
                try check(req.url?.path == "/tm/api/executors/unlock" && req.httpMethod == "POST" &&
                          req.value(forHTTPHeaderField: "Authorization") == "Bearer " + gatewayToken &&
                          req.url?.query == nil, "Unlock gateway only")
                let body = try payload(of: req).flatMap { try JSONSerialization.jsonObject(with: $0) as? [String:String] }
                try check(body == ["password": "synthetic-password"], "password JSON")
                return (code, Data(#"{"token":"tab-fixture"}"#.utf8))
            }
            do {
                let locked = try await TaskManagerAPI.executorLocked(baseURL: proxyRoot, password: "synthetic-password",
                    gatewayToken: gatewayToken, targetToken: targetToken, transport: transport)
                try check(code == 200, "Failure must not produce a client")
                Interceptor.pending.append { req in
                    try check(req.url?.path == "/tm/api/proxy/\(eid)/7729/api/health" &&
                              req.value(forHTTPHeaderField: "X-Tab-Token") == tabToken &&
                              req.value(forHTTPHeaderField: "Authorization") == "Bearer " + gatewayToken &&
                              req.value(forHTTPHeaderField: "X-Proxy-Auth") == "Bearer " + targetToken &&
                              req.url?.query == nil, "Target request uses distinct scoped tokens")
                    return (200, Data(#"{"ok":true,"knownStatuses":[]}"#.utf8))
                }
                try await locked.checkConnection()
                var sse = URLRequest(url: proxyAddress.streamBase.appendingPathComponent("api/claudes/sample/jsonl-stream"))
                try check(locked.executorProxy?.authorize(&sse, targetToken: targetToken, streaming: true) == true &&
                          sse.value(forHTTPHeaderField: "X-Tab-Token") == tabToken &&
                          sse.value(forHTTPHeaderField: "X-Proxy-Auth") == nil && sse.url?.query == nil, "SSE token is header-only")
                var outside = URLRequest(url: URL(string: "https://gateway.invalid/tm/api/health")!)
                try check(locked.executorProxy?.authorize(&outside, targetToken: targetToken, streaming: false) == false &&
                          outside.allHTTPHeaderFields?.isEmpty != false, "Never authorize gateway or another executor with tab token")
                do {
                    let _: TaskManagerAPI.NoContent = try await locked.request(["api", "executors"], headers: ["X-Tab-Token":"other-lock"])
                    throw Check.failed("nested lock should not overwrite gateway token")
                } catch TaskManagerAPI.Failure.executorLockNestedTab {}
            } catch TaskManagerAPI.Failure.executorLockPasswordRejected {
                try check(code == 401, "Specific invalid password")
            } catch TaskManagerAPI.Failure.executorLockRateLimited {
                try check(code == 429, "Respect lockout without retry")
            }
            try check(Interceptor.pending.isEmpty, "No extra or fallback request")
        }
        print("PASS Executor Lock gateway, scoped target credentials, SSE route and fail-closed unlock")

        Interceptor.pending.append { req in
            let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            try check(req.url?.path == "/work/api/claudes/search" && req.httpMethod == "GET" &&
                      query.contains(URLQueryItem(name: "q", value: "检查 & notes")) &&
                      query.contains(URLQueryItem(name: "limit", value: "50")) &&
                      req.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret,
                      "Native search reuses the authenticated read-only Web endpoint")
            return (200, Data(#"{"results":[{"sid":"paused","event_uuid":"history-1","snippet":"检查 & notes","role":"assistant"},{"sid":"paused","event_uuid":"history-1"},{"sid":"paused","event_uuid":null}],"session_results":[]}"#.utf8))
        }
        let searchHits = try await api.searchMessages("  检查 & notes  ")
        try check(searchHits.count == 1 && searchHits.first?.id.eventID == "history-1" &&
                  searchHits.first?.sessionID == "paused" && searchHits.first?.snippet == "检查 & notes",
                  "Search preserves stable message identity and discards duplicate/non-navigable hits")
        let tooShort = try await api.searchMessages("a ")
        try check(tooShort.isEmpty && Interceptor.pending.isEmpty, "Short queries stay local")
        Interceptor.pending.append { req in
            try check(req.httpMethod == "GET" && req.url?.path == "/work/api/todos/settings", "Read Todo concurrency")
            return (200, Data(#"{"max_concurrent":2,"timer_enabled":true}"#.utf8))
        }
        let limitBefore = try await api.todoConcurrency()
        let inlinePhoto = Data(#"{"type":"assistant","message":{"content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AA=="}}]}}"#.utf8)
        let photoEvent = try JSONDecoder().decode(ChatEvent.self, from: inlinePhoto)
        try check(photoEvent.visible && !photoEvent.hasText && photoEvent.photos == [.inline("AA==")],
                  "Image-only transcript events remain visible")
        let referenceLines = ["caption", "`./uploads/picture.png`", "`./uploads/file.txt`",
                              "```", "`./uploads/example.png`", "```"]
        let photoRefs = ChatPhoto.attachments(in: referenceLines.joined(separator: "\n"))
        try check(photoRefs.photos == [.workspace("./uploads/picture.png")] &&
                  photoRefs.text.contains("file.txt") && photoRefs.text.contains("example.png"),
                  "Only standalone upload image references outside code blocks become photo tiles")

        try check(limitBefore == 2, "Read effective server limit")
        Interceptor.pending.append { req in
            let body = try JSONSerialization.jsonObject(with: payload(of: req) ?? Data()) as? [String: Int]
            try check(req.httpMethod == "PUT" && req.url?.path == "/work/api/todos/settings" &&
                      body == ["max_concurrent": 3], "Save only concurrency, leaving all other defaults untouched")
            return (200, Data(#"{"max_concurrent":3,"default_budget_usd":5}"#.utf8))
        }
        let limitSaved = try await api.saveTodoConcurrency(3)
        try check(limitSaved == 3 && !TaskManagerAPI.todoConcurrencyRange.contains(21), "Read back applied concurrency")
        let fixtureTodo = WorkItem.ID(kind: .todos, value: "todo-waiting")
        Interceptor.pending.append { req in
            let body = try JSONSerialization.jsonObject(with: payload(of: req) ?? Data()) as? [String: String]
            try check(req.httpMethod == "PATCH" && req.url?.path == "/work/api/todos/todo-waiting" &&
                      body == ["title": "Revised todo"], "Todo edit is sparse and does not resume the worker")
            return (200, Data(#"{"id":"todo-waiting","title":"Revised todo","status":"waiting_user","updated_at":1797408000}"#.utf8))
        }
        let edited = try await api.editTodo(fixtureTodo,
            changes: TodoPatch(previous: TodoDraft(title: "Waiting"), draft: TodoDraft(title: "Revised todo")))
        try check(edited.title == "Revised todo" && edited.status == "waiting_user", "Todo keeps server status after edit")
        Interceptor.pending.append { req in
            let body = try JSONSerialization.jsonObject(with: payload(of: req) ?? Data()) as? [String: String]
            try check(req.httpMethod == "POST" && req.url?.path == "/work/api/todos/todo-waiting/questions" &&
                      body == ["question": "Next step?"], "Todo question writes the explicit text to its own discussion")
            return (200, Data(#"{"id":11,"todo_id":"todo-waiting","question":"Next step?","status":"pending","created_at":1797408000}"#.utf8))
        }
        let queuedQuestion = try await api.askTodoQuestion(" Next step? ", in: fixtureTodo)
        try check(queuedQuestion.id == 11 && queuedQuestion.pending, "Asking queues without inventing an answer")
        Interceptor.pending.append { req in
            try check(req.httpMethod == "GET" && req.url?.path == "/work/api/todos/todo-waiting/questions", "Discussion polls read-only")
            return (200, Data(#"{"questions":[{"id":11,"todo_id":"todo-waiting","question":"Next step?","answer":"Confirmed","status":"answered","created_at":1797408000},{"id":12,"todo_id":"other","question":"Not authorized for this detail","status":"pending","created_at":1797408000}]}"#.utf8))
        }
        let discussion = try await api.todoQuestions(fixtureTodo)
        try check(discussion.count == 1 && discussion.first?.answer == "Confirmed", "Render only responses for the selected todo")
        // Deletion must reread the exact record, retain Todo workspace files,
        // validate the receipt and confirm absence. A stale status sends no mutation.
        Interceptor.pending.append { req in
            try check(req.httpMethod == "GET" && req.url?.path == "/work/api/todos/todo-waiting", "Fresh Todo preflight")
            return (200, Data(#"{"id":"todo-waiting","title":"Revised todo","status":"done","updated_at":1797408000}"#.utf8))
        }
        do {
            try await api.deleteWorkRecord(edited)
            try check(false, "Stale status should block deletion")
        } catch TaskManagerAPI.WorkDeletionIssue.changed {}
        Interceptor.pending.append { req in
            try check(req.httpMethod == "GET", "Confirm current Todo")
            return (200, Data(#"{"id":"todo-waiting","title":"Revised todo","status":"waiting_user","updated_at":1797408000}"#.utf8))
        }
        Interceptor.pending.append { req in
            try check(req.httpMethod == "DELETE" && req.url?.path == "/work/api/todos/todo-waiting" &&
                      URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "purge", value: "0")],
                      "Todo deletion preserves workspace")
            return (200, Data(#"{"ok":true}"#.utf8))
        }
        Interceptor.pending.append { req in
            try check(req.httpMethod == "GET", "Verify record absence")
            return (404, Data())
        }
        try await api.deleteWorkRecord(edited)
        let uncertainJob = WorkItem(id: .init(kind: .tasks, value: "job-unknown"),
                                    title: "Other job", status: "done",
                                    updated: Date(timeIntervalSince1970: 1797408000), category: "fixture")
        Interceptor.pending.append { req in
            try check(req.httpMethod == "GET", "Task deletion preflight is read-only")
            return (200, Data(#"{"id":"job-unknown","name":"Other job","type":"fixture","status":"done","updated_at":1797408000}"#.utf8))
        }
        Interceptor.pending.append { req in
            try check(req.httpMethod == "DELETE" && req.url?.path == "/work/api/tasks/job-unknown",
                      "Exact task deletion")
            return (200, Data(#"{"deleted":"other-id"}"#.utf8))
        }
        do {
            try await api.deleteWorkRecord(uncertainJob)
            try check(false, "Wrong receipt must not count as success")
        } catch TaskManagerAPI.WorkDeletionIssue.uncertain {}
        Interceptor.pending.append { req in
            try check(req.httpMethod == "GET" && req.url?.path == "/work/api/tasks/job-unknown",
                      "Uncertain outcome uses a read-only status check")
            return (404, Data())
        }
        let confirmedRemoved = try await api.normalWorkRecord(uncertainJob.id)
        try check(confirmedRemoved == nil, "Read-only verification of confirmed absence")
        // Bulk archive uses current direct per-ID preflights and a version
        // from selection, never permanent DELETE or bridge fallback.
        func bulkRow(_ id: String, status: String = "success", version: Double = 1797408000,
                     archived: Bool = false) -> WorkItem {
            .init(id: .init(kind: .tasks, value: id), title: "Fixture " + id, status: status,
                  updated: Date(timeIntervalSince1970: version), category: "fixture", archived: archived)
        }
        func bulkJSON(_ id: String, status: String = "success", version: Double = 1797408000,
                      archived: Bool = false) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["id": id, "name": "Fixture " + id,
                "type": "fixture", "status": status, "updated_at": version, "archived": archived])
        }
        var bulkMode = "connected"
        var bridgeCalls = 0
        let bulkAPI = api.withResourceRouter({ _ in
            bridgeCalls += 1
            throw Check.failed("Bulk action must never use Bridge")
        }, mode: { bulkMode }, probeNormalRoute: { bulkMode == "connected" })
        func expectBulkRead(_ id: String, _ data: Data, after: (() -> Void)? = nil) {
            Interceptor.pending.append { req in
                try check(req.httpMethod == "GET" && req.url?.path == "/work/api/tasks/" + id,
                          "Exact direct fresh bulk record")
                after?()
                return (200, data)
            }
        }
        func expectBulkWrite(_ id: String, _ target: Bool, receipt: Data?) {
            Interceptor.pending.append { req in
                try check(req.httpMethod == "POST" && req.url?.path == "/work/api/tasks/" + id + "/archive"
                    && URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems
                    == [URLQueryItem(name: "archived", value: target ? "true" : "false")]
                    && req.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret,
                          "Exact authenticated archive only, never DELETE")
                guard let receipt else { throw URLError(.networkConnectionLost) }
                return (200, receipt)
            }
        }
        try expectBulkRead("bulk-safe", bulkJSON("bulk-safe"))
        try expectBulkWrite("bulk-safe", true, receipt: bulkJSON("bulk-safe", archived: true))
        try expectBulkRead("bulk-safe", bulkJSON("bulk-safe", archived: true))
        // Same title/status/type, only the exact fractional version changed.
        try expectBulkRead("bulk-changed", bulkJSON("bulk-changed", version: 1797408000.125))
        try expectBulkRead("bulk-active", bulkJSON("bulk-active", status: "running"))
        try expectBulkRead("bulk-lost", bulkJSON("bulk-lost"))
        expectBulkWrite("bulk-lost", true, receipt: nil)
        // A new terminal record appears during preflight, then Bridge takes
        // over. No POST on this row or any remaining row.
        try expectBulkRead("bulk-route", bulkJSON("bulk-route")) { bulkMode = "bridged" }
        let bulkSelection = ["bulk-safe", "bulk-changed", "bulk-active", "bulk-lost",
                             "bulk-route", "bulk-unattempted"].map { bulkRow($0) }
        let archiveResults = await bulkAPI.bulkArchiveTasks(bulkSelection, archived: true)
        try check(archiveResults.map(\.id.value) == bulkSelection.map(\.id.value)
                    && archiveResults[0].outcome == .confirmed
                    && archiveResults[1].outcome == .skipped("Record changed since selection. Review it again.")
                    && archiveResults[2].outcome == .skipped("Record changed since selection. Review it again.")
                    && archiveResults[3].outcome == .uncertain
                    && archiveResults[4].outcome == .skipped("Normal connection lost or operation cancelled. No action was sent.")
                    && archiveResults[5].outcome == .skipped("Normal connection lost or operation cancelled. No action was sent.")
                    && Interceptor.pending.isEmpty && bridgeCalls == 0,
                  "Mixed outcomes retain exact ID; never replay lost writes or send on restored Bridge")
        do {
            _ = try await bulkAPI.checkBulkArchiveStatus(archiveResults[3])
            try check(false, "Unconfirmed status cannot use Bridge")
        } catch TaskManagerAPI.WorkDeletionIssue.routeRequired {}
        bulkMode = "connected"
        try expectBulkRead("bulk-lost", bulkJSON("bulk-lost", archived: true))
        let checkedBulk = try await bulkAPI.checkBulkArchiveStatus(archiveResults[3])
        try check(checkedBulk.outcome == .checked("Server status: archived."),
                  "A read-only check reports current server status, not replayed or claimed success")
        try expectBulkRead("bulk-safe", bulkJSON("bulk-safe", archived: true))
        try expectBulkWrite("bulk-safe", false, receipt: bulkJSON("bulk-safe"))
        try expectBulkRead("bulk-safe", bulkJSON("bulk-safe"))
        let restoreResults = await bulkAPI.bulkArchiveTasks([bulkRow("bulk-safe", archived: true),
                                                              bulkRow("bulk-safe", archived: true),
                                                              bulkRow("active-now", status: "running", archived: true)],
                                                             archived: false)
        try check(restoreResults.count == 2 && restoreResults[0].outcome == .confirmed
                    && restoreResults[1].outcome == .skipped("Only terminal records with a known archive status can be changed.")
                    && Interceptor.pending.isEmpty && bridgeCalls == 0,
                  "Restore uses exact IDs once; active archived records are skipped")
        print("PASS terminal bulk archive and restore, version and route checks, mixed outcomes and no replay")

        let fixtureJob = WorkItem.ID(kind: .tasks, value: "job-working")
        Interceptor.pending.append { req in
            let body = try JSONSerialization.jsonObject(with: payload(of: req) ?? Data()) as? [String: Any]
            try check(req.httpMethod == "POST" && req.url?.path == "/work/api/tasks/job-working/feedbacks" &&
                      body?["action"] as? String == "note" && body?["note"] as? String == "Check the latest run" &&
                      (body?["payload"] as? [String: Any])?.isEmpty == true, "Task feedback writes only a request")
            return (200, Data(#"{"id":7,"task_id":"job-working","action":"note","note":"Check the latest run","created_at":1797408000,"acked_at":null}"#.utf8))
        }
        let queuedFeedback = try await api.submitTaskFeedback(.note, note: "Check the latest run", to: fixtureJob)
        try check(queuedFeedback.id == 7 && queuedFeedback.ackedAt == nil, "Server acceptance is not acknowledgment")
        Interceptor.pending.append { req in
            let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            try check(req.httpMethod == "GET" && req.url?.path == "/work/api/tasks/job-working/feedbacks" &&
                      query.contains(URLQueryItem(name: "unacked", value: "true")), "Task feedback read supports pending filter")
            return (200, Data(#"{"feedbacks":[{"id":8,"task_id":"other","action":"cancel","created_at":1797408000}]}"#.utf8))
        }
        let mismatchedFeedback = try await api.taskFeedback(fixtureJob, unacknowledgedOnly: true)
        try check(mismatchedFeedback.isEmpty, "Other jobs' feedback is not shown")
        Interceptor.pending.append { req in
            try check(req.httpMethod == "GET", "ACK appears via GET; user app does not acknowledge commands")
            return (200, Data(#"{"feedbacks":[{"id":7,"task_id":"job-working","action":"note","created_at":1797408000,"acked_at":1797408005}]}"#.utf8))
        }
        let acknowledged = try await api.taskFeedback(fixtureJob)
        try check(acknowledged.first?.ackedAt != nil && TaskFeedbackAction.pause.isAvailable(for: "running") &&
                  !TaskFeedbackAction.cancel.isAvailable(for: "completed"), "Task ACK decode and status guards")

        Interceptor.pending.append { req in
            let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            try check(req.url?.path == "/work/api/wiki/search" && req.httpMethod == "GET" &&
                      query.contains(URLQueryItem(name: "q", value: "native")) &&
                      query.contains(URLQueryItem(name: "tag", value: "swift")), "wiki FTS wire")
            return (200, Data(#"{"rows":[{"page":{"id":"ios","title":"Native iOS"}}]}"#.utf8))
        }
        let wikiMatches = try await api.wikiPages(query: " native ", tag: "swift")
        try check(wikiMatches.rows.first?.id == "ios", "wiki nested FTS result")
        let originalWiki = WikiPage(id: "ios", title: "Native iOS", content: "First", summary: nil, tags: nil, updatedAt: 1)
        Interceptor.pending.append { req in
            try check(req.httpMethod == "GET" && req.url?.path == "/work/api/wiki/pages/ios", "edit preflight")
            return (200, Data(#"{"page":{"id":"ios","title":"Native iOS","content":"Other edit","updated_at":2}}"#.utf8))
        }
        do {
            _ = try await api.saveWikiPage(title: "Native iOS", content: "Draft", initial: originalWiki)
            throw Check.failed("stale wiki edit should not POST")
        } catch WikiIssue.changed {}
        Interceptor.pending.append { req in
            let body = try JSONDecoder().decode([String: String].self, from: try payload(of: req).unwrap())
            try check(req.httpMethod == "POST" && req.url?.path == "/work/api/wiki/pages" &&
                      body == ["title": "Native iOS", "content": "Draft", "mode": "create_only"], "safe create payload")
            return (409, Data("{}".utf8))
        }
        do {
            _ = try await api.saveWikiPage(title: "Native iOS", content: "Draft", initial: nil)
            throw Check.failed("wiki collision should remain a conflict")
        } catch WikiIssue.titleCollision {}
        let originalConfig = WikiConfiguration(config: ["dream_enabled": "0", "search_strategy": "multi"])
        Interceptor.pending.append { _ in
            (200, Data(#"{"config":{"dream_enabled":"0","search_strategy":"phrase"}}"#.utf8))
        }
        Interceptor.pending.append { req in
            let body = try JSONDecoder().decode([String: String].self, from: try payload(of: req).unwrap())
            try check(req.httpMethod == "PATCH" && req.url?.path == "/work/api/wiki/config" &&
                      body == ["dream_enabled": "1"], "only edited Wiki setting is submitted")
            return (200, Data(#"{"config":{"dream_enabled":"1","search_strategy":"phrase"}}"#.utf8))
        }
        let savedConfig = try await api.saveWikiConfiguration(["dream_enabled": "1"], initial: originalConfig)
        try check(savedConfig.config["search_strategy"] == "phrase", "preserve another author's config change")
        print("PASS Wiki full-text search, stale edit protection, create collision and sparse configuration patch")
        let sid = "session-1"
        let row = #"{"id":"session-1","title":"Example","runner":"sdk","starred":false}"#
        func expect(_ verb: String, _ path: String, body: [String: AnyHashable]? = nil,
                    query: [String: String] = [:], status: Int = 200,
                    basePath: String = "/work/api/claudes", reply: String) {
            Interceptor.pending.append { request in
                let url = try URLComponents(url: request.url!, resolvingAgainstBaseURL: false).unwrap()
                try check(url.host == "example.invalid" && url.percentEncodedPath == basePath + path, "URL scope")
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
        let pendingPlan = try JSONDecoder().decode(ChatPermissionRequest.self, from: Data(
            #"{"type":"sdk_permission_request","tool_use_id":"plan-1","tool":"ExitPlanMode","input":{"plan":"Review plan"}}"#.utf8))
        try check(pendingPlan.call.input?.text(for: "plan") == "Review plan", "pending plan input")
        expect("POST", "/session-1/sdk/answer", body: ["tool_use_id":pendingPlan.id, "behavior":"allow", "mode":"default"], reply: #"{"ok":true}"#)
        try await api.answerChatPermission(in: sid, toolUseID: pendingPlan.id, allow: true, mode: "default")
        expect("POST", "/session-1/sdk/answer", body: ["tool_use_id":"changed-plan", "behavior":"deny", "content":"Revise phase two"], reply: #"{"ok":true}"#)
        try await api.answerChatPermission(in: sid, toolUseID: "changed-plan", allow: false, content: "Revise phase two")
        expect("POST", "/session-1/sdk/answer", body: ["tool_use_id":"permission-1", "behavior":"allow"], reply: #"{"ok":false,"needs_resume":true}"#)
        do {
            try await api.answerChatPermission(in: sid, toolUseID: "permission-1", allow: true)
            throw Check.failed("a negative reply must not be reported as an approval")
        } catch ChatPermissionIssue.noLongerConfirmed {}
        print("PASS explicit plan and permission decisions use a scoped SDK answer")
        expect("POST", "/session-1/sdk/answer", body: ["tool_use_id":"aq-1", "behavior":"deny", "content":"Format: JSON, TSV"], reply: #"{"ok":true}"#)
        try await api.answerChatPermission(in: sid, toolUseID: "aq-1", allow: false, content: "Format: JSON, TSV")
        let runnerQuestion = try JSONDecoder().decode(RunnerQuestion.self, from: Data(
            #"{"type":"runner_ui_request","id":"pi-confirm","method":"confirm","title":"Confirm the choice"}"#.utf8))
        expect("POST", "/session-1/runner/ui-answer", body: ["id":"pi-confirm", "confirmed":false], reply: #"{"ok":true}"#)
        try await api.answerRunnerQuestion(in: sid, request: runnerQuestion, choice: .confirmed(false))
        do {
            try await api.answerRunnerQuestion(in: sid, request: runnerQuestion, choice: .value("invalid for confirm"))
            throw Check.failed("invalid Pi choice was posted")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        print("PASS AskUserQuestion and Pi confirm use the corresponding authenticated answer endpoint")
        expect("POST", "", body: ["title":"Example", "runner":"sdk"], status: 201, reply: row)
        try check(try await api.newConversation(title: "Example").id == sid, "create")
        expect("PATCH", "/session-1", body: ["title":"Edited"], reply: row.replacingOccurrences(of: "Example", with: "Edited"))
        try check(try await api.rename(sid, to: "Edited").title == "Edited", "rename")
        var creation = ConversationTitleDraft()
        try check(creation.keep == false, "new blank title stays unlocked")
        creation.editTitle("First")
        try check(creation.keep == true, "nonblank input automatically keeps title")
        creation.keep = false
        try check(creation.keep == false, "explicit new title unlock")
        creation.editTitle("First title")
        try check(creation.keep == true, "next input restores Web default")
        creation.editTitle("   ")
        try check(creation.keep == false, "clearing title releases auto pin")
        let current = try JSONDecoder().decode(Conversation.self, from: Data(row.utf8))
        var known = current
        known.titleLocked = false
        var titleDraft = ConversationTitleDraft(conversation: known)
        try check(!titleDraft.renamePatch.hasChanges && titleDraft.keep == false, "rename initially uses current pin")
        titleDraft.editTitle("Renamed")
        try check(titleDraft.renamePatch == .init(title: "Renamed", titleLocked: true), "renaming automatically keeps changed title")
        titleDraft.keep = false
        try check(titleDraft.renamePatch == .init(title: "Renamed", titleLocked: nil), "manual override preserves unlocked state with title-only patch for older Bridge")
        titleDraft.editTitle(known.title)
        try check(!titleDraft.renamePatch.hasChanges, "reverting title doesn't pin unchanged title")
        titleDraft.keep = true
        try check(titleDraft.renamePatch == .init(title: nil, titleLocked: true), "keep-only change doesn't reset title or ai_titled")
        titleDraft.editTitle("")
        try check(!titleDraft.renamePatch.hasChanges, "clearing a rename retains the original title")
        titleDraft.keep = true
        try check(titleDraft.renamePatch == .init(title: nil, titleLocked: true), "explicit pin with blank rename still keeps original title")
        var older = ConversationTitleDraft(conversation: current)
        older.editTitle("Legacy")
        try check(older.renamePatch == .init(title: "Legacy", titleLocked: nil), "old servers still allow rename without claiming pin")
        let locked = #"{"id":"session-1","title":"Edited","title_locked":true}"#
        let unlocked = #"{"id":"session-1","title":"Edited","title_locked":false}"#
        expect("POST", "", body: ["runner":"sdk", "title":"Edited", "title_locked":true], status: 201, reply: locked)
        let createdPinned = try await api.newConversation(.init(runner: "sdk", title: "Edited", titleLocked: true,
            model: nil, envProfile: nil, groupId: nil, workspaceDir: nil))
        try check(createdPinned.titleLocked == true, "new pin payload and receipt")
        expect("POST", "", body: ["runner":"sdk", "title":"Edited", "title_locked":false], status: 201, reply: unlocked)
        let createdUnlocked = try await api.newConversation(.init(runner: "sdk", title: "Edited", titleLocked: false,
            model: nil, envProfile: nil, groupId: nil, workspaceDir: nil))
        try check(createdUnlocked.titleLocked == false, "manual new-title override payload and receipt")
        expect("PATCH", "/session-1", body: ["title_locked": true], reply: locked)
        try check(try await api.updateConversationTitle(sid, patch: .init(title: nil, titleLocked: true)).titleLocked == true, "pin-only receipt")
        expect("PATCH", "/session-1", body: ["title_locked": false], reply: unlocked)
        try check(try await api.updateConversationTitle(sid, patch: .init(title: nil, titleLocked: false)).titleLocked == false, "unpin-only receipt")
        expect("PATCH", "/session-1", body: ["title":"Edited", "title_locked":false], reply: unlocked)
        try check(try await api.updateConversationTitle(sid, patch: .init(title: "Edited", titleLocked: false)).titleLocked == false, "atomic renamed and unpinned receipt")
        expect("PATCH", "/session-1", body: ["title_locked":true], reply: row)
        do {
            _ = try await api.updateConversationTitle(sid, patch: .init(title: nil, titleLocked: true))
            throw Check.failed("missing keep acknowledgment accepted")
        } catch ConversationTitleIssue.keepNotConfirmed {}
        expect("PATCH", "/session-1", body: ["title_locked":true], reply: unlocked)
        do {
            _ = try await api.updateConversationTitle(sid, patch: .init(title: nil, titleLocked: true))
            throw Check.failed("wrong keep acknowledgement accepted")
        } catch ConversationTitleIssue.keepNotConfirmed {}
        expect("PATCH", "/session-1", body: ["title_locked":true], reply: #"{"id":"other","title":"Edited","title_locked":true}"#)
        do {
            _ = try await api.updateConversationTitle(sid, patch: .init(title: nil, titleLocked: true))
            throw Check.failed("wrong target acknowledged")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        print("PASS title draft automatic keep, manual override, lock-only updates, legacy server and exact receipts")
        expect("PATCH", "/session-1/star", body: ["starred": true], reply: #"{"ok":true,"id":"session-1","starred":true}"#)
        try check(try await api.setStarred(true, for: sid), "star")
        expect("DELETE", "/session-1/pins/turn%2F1", reply: #"{"ok":true}"#)
        try await api.unpin("turn/1", in: sid)
        expect("POST", "/session-1/queue", body: ["message": "next"], reply: #"{"count":1,"queue":["next"]}"#)
        let queued = try await api.enqueue("next", in: sid)
        try check(queued.count == 1 && queued.queue == ["next"], "queue append")
        expect("DELETE", "/session-1/queue/last", reply: #"{"ok":true,"count":0,"message":"next"}"#)
        let recovered = try await api.popQueuedMessage(in: sid)
        try check(recovered.count == 0 && recovered.message == "next", "queue edit returns server message")
        expect("DELETE", "/session-1/queue", reply: #"{"ok":true,"count":0}"#)
        try await api.clearComposerQueue(sid)
        expect("DELETE", "/session-1/queue/last", status: 404, reply: #"{"detail":"queue is empty"}"#)
        do {
            _ = try await api.popQueuedMessage(in: sid)
            throw Check.failed("emptied queue should not fabricate a recovered draft")
        } catch TaskManagerAPI.Failure.http(404) {}

        let reasoningState = #"{"id":"session-1","runner":"sdk","model":"orbit","running":true,"replying":false,"locked":false,"sdk_effort":"low","sdk_max_thinking":"16000"}"#
        let reasoningFeatures = #"{"id":"sdk","transport":"headless-ndjson","features":{"effort_set":{"status":"native"},"thinking_set":{"status":"native"}}}"#
        expect("GET", "/session-1", reply: reasoningState)
        let reasoningSnapshot = try await api.sessionState(sid, runner: "sdk")
        try check(reasoningSnapshot.reasoningEffort == "low" && reasoningSnapshot.thinkingBudget == 16000, "read reasoning overrides")
        expect("GET", "/runners/sdk", reply: reasoningFeatures)
        expect("GET", "/session-1", reply: reasoningState)
        expect("POST", "/session-1/sdk/set-effort", body: ["effort": "high"], reply: #"{"ok":true,"effort":"high"}"#)
        try await api.setReasoningEffort("high", from: reasoningSnapshot)
        expect("GET", "/runners/sdk", reply: reasoningFeatures)
        expect("GET", "/session-1", reply: reasoningState)
        expect("POST", "/session-1/sdk/set-thinking", body: ["max_thinking_tokens": 0], reply: #"{"ok":true,"max_thinking_tokens":0}"#)
        try await api.setThinkingBudget(0, from: reasoningSnapshot)
        expect("GET", "/runners/sdk", reply: reasoningFeatures)
        expect("GET", "/session-1", reply: reasoningState)
        expect("POST", "/session-1/sdk/set-thinking", body: ["max_thinking_tokens": AnyHashable(NSNull())], reply: #"{"ok":true,"max_thinking_tokens":null}"#)
        try await api.setThinkingBudget(nil, from: reasoningSnapshot)
        expect("GET", "/runners/sdk", reply: reasoningFeatures)
        expect("GET", "/session-1", reply: reasoningState.replacingOccurrences(of: #""replying":false"#, with: #""replying":true"#))
        do { try await api.setReasoningEffort("high", from: reasoningSnapshot); throw Check.failed("reasoning changed during reply") }
        catch SessionControlError.busy {}
        expect("GET", "/session-1/files", query: ["q": "review", "limit": "200"],
               reply: #"{"files":[{"path":"./docs/review notes.md","name":"review notes.md","size":42}],"truncated":false}"#)
        let pickedFiles = try await api.workspaceFiles(sid, matching: "review")
        let path = try pickedFiles.files.first.unwrap().path
        let downloadRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: downloadRoot, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: downloadRoot) }
        let savedFile = downloadRoot.appendingPathComponent("review notes.md")
        expect("GET", "/session-1/file", query: ["path": path], reply: "File snapshot 中文")
        try await api.downloadWorkspaceFile(sid, path: path, to: savedFile)
        try check(try Data(contentsOf: savedFile) == Data("File snapshot 中文".utf8), "save raw bytes")
        let deniedFile = downloadRoot.appendingPathComponent("denied.md")
        expect("GET", "/session-1/file", query: ["path": path], status: 403, reply: "not file bytes")
        do {
            try await api.downloadWorkspaceFile(sid, path: path, to: deniedFile)
            throw Check.failed("downloaded denied response")
        } catch TaskManagerAPI.Failure.http(403) {}
        do {
            try await api.downloadWorkspaceFile(sid, path: "./docs/../private", to: deniedFile)
            throw Check.failed("sent unsafe path")
        } catch ChatAttachment.Failure.invalidReference {}
        try check(try FileManager.default.contentsOfDirectory(atPath: downloadRoot.path) == ["review notes.md"],
                  "failed and unsafe downloads leave no partial files")
        print("PASS workspace download path, raw bytes, denial and local cleanup")
        try check(try ChatAttachment.workspaceReference(path) == "`./docs/review notes.md`", "quote existing Workspace path without uploading")
        try check(try ChatAttachment.workspaceReference("./docs/a`b.md") == "`` ./docs/a`b.md ``", "quote literal backticks in Workspace path")
        for unsafe in ["../private", "./docs/../private", "./docs//oops", "./docs/a\nb"] {
            do { _ = try ChatAttachment.workspaceReference(unsafe); throw Check.failed("malformed Workspace path") }
            catch ChatAttachment.Failure.invalidReference {}
        }

        let retryWire = #"{"type":"sdk_retry","retry":{"active":true,"source":"codex","state":"retrying","http_status":429,"attempt":2,"max_attempts":10,"retry_in_ms":5000}}"#
        let retryFrame = try JSONDecoder().decode(ChatFrame.self, from: Data(retryWire.utf8))
        let retry = try retryFrame.retry.unwrap()
        let start = Date(timeIntervalSince1970: 1000)
        let retryUI = ChatRetryPresentation(retry, now: start)
        try check(retry.isActive && retryUI.title(at: start.addingTimeInterval(2)) == "Retrying (429) · 2/10 · next in 3s", "runner retry countdown")
        let apiError = #"{"type":"jsonl","events":[{"type":"system","subtype":"api_error","error":{"status":503},"retryAttempt":3,"maxRetries":4,"retryInMs":2000}]}"#
        try check(RunnerRetryStatus.gateway(in: Data(apiError.utf8))?.title == "Retrying (503) · 3/4", "native API error retry event")
        try check(TaskManagerAPI.sendResultIsUncertain(URLError(.timedOut)), "timeout is not a definite rejection")
        try check(TaskManagerAPI.sendResultIsUncertain(TaskManagerAPI.Failure.http(503)), "gateway failure is not a definite rejection")
        try check(!TaskManagerAPI.sendResultIsUncertain(ChatFailure.resume), "explicit runner rejection is definite")
        try check(!TaskManagerAPI.sendResultIsUncertain(TaskManagerAPI.BeforeDispatchFailure(underlying: URLError(.timedOut))), "timeout before POST is not uncertain")

        let thinking = #"{"type":"assistant","uuid":"public-think","message":{"content":[{"type":"thinking","thinking":"A public fixture summary."},{"type":"redacted_thinking","thinking":"Must not render","data":"opaque"},{"type":"text","text":"Final answer"}]}}"#
        let thought = try JSONDecoder().decode(ChatEvent.self, from: Data(thinking.utf8))
        try check(thought.assistantParts == [.thinking("A public fixture summary."), .text("Final answer")],
                  "render only ordinary visible thinking blocks, in order")
        try check(thought.text == "Final answer", "thinking does not leak into copied or previewed reply text")
        let onlyThinking = #"{"type":"assistant","uuid":"only-think","message":{"content":[{"type":"thinking","thinking":"A pending public summary."}]}}"#
        let visibleThought = try JSONDecoder().decode(ChatEvent.self, from: Data(onlyThinking.utf8))
        try check(visibleThought.visible && !visibleThought.hasText, "thinking-only transcript event has its own row")

        let message = ChatEvent(id: "turn-1", uuid: "turn-1", timestamp: "", role: "user", text: "[mode:plan] First line\nSecond line\nThird line")
        try check(message.messageActionText == "First line\nSecond line\nThird line", "message copy strips internal mode")
        try check(message.messageQuote == "> First line\n> Second line…", "quote captures two lines")
        let link = try api.messageLink(in: "session&private", messageID: "turn#1").unwrap()
        try check(link.absoluteString == "https://example.invalid/work/#tab=claudes&claude=session%26private&event=turn%231", "Web message deep link encodes isolated fragment values")
        let notebookLink = try api.notebookLink("session-1").unwrap()
        try check(notebookLink.absoluteString == "https://example.invalid/work/plugins/notebook/n/session-1",
                  "Notebook permalink matches the desktop plugin and preserves the proxy path")
        try check(api.notebookLink("../private") == nil && api.notebookLink("abc") == nil,
                  "Notebook permalink rejects invalid note identifiers")
        let unsafeLinkServer = TaskManagerAPI(baseURL: URL(string: "https://username:password@example.invalid/connect/relay?token=secret#fragment")!, token: "test")
        let cleanLink = try unsafeLinkServer.notebookLink("session-1").unwrap()
        try check(cleanLink.absoluteString == "https://example.invalid/connect/relay/plugins/notebook/n/session-1",
                  "Notebook permalink excludes credentials, query and fragment")
        let source = try JSONDecoder().decode(Conversation.self, from: Data(#"{"id":"session-1","title":"Example","notes":"Earlier notes"}"#.utf8))
        let notesPath = "/work/plugins/notebook/api/notes"
        expect("POST", "/ensure-session", body: ["sid":"session-1","title":"Example","fallback_content":"Earlier notes"],
               basePath: notesPath, reply: #"{"note":{"id":"session-1","title":"Example"}}"#)
        expect("POST", "/session-1/inject", body: ["text":"Quoted note","position":"start"],
               basePath: notesPath, reply: #"{"id":"session-1","content":"Quoted note"}"#)
        try await api.prependMessageToSessionNotes("Quoted note", in: source)
        expect("POST", "", body: ["title":"Note heading","content":"## Note heading\nBody"],
               basePath: notesPath, reply: #"{"id":"new-note","title":"Note heading"}"#)
        try check(try await api.createNotebookNote(from: "## Note heading\nBody").id == "new-note", "create distinct notebook note")
        expect("GET", "", query: ["q":"search"], basePath: notesPath, reply: #"{"notes":[{"id":"session-1","title":"Example","folder":"folder-1","excerpt":"Summary","updated_at":1760000000}]}"#)
        try check(try await api.notebookEntries(query: "search").first?.folder == "folder-1", "Notebook search returns a folder-scoped note")
        expect("GET", "", basePath: "/work/plugins/notebook/api/folders", reply: #"{"folders":[{"id":"folder-1","name":"Work"}]}"#)
        try check(try await api.notebookFolders().first?.name == "Work", "Notebook folder index")
        expect("GET", "/session-1", basePath: notesPath, reply: #"{"id":"session-1","title":"Example","content":"Original","rev":4}"#)
        let originalNote = try await api.notebookNote("session-1")
        expect("PUT", "/session-1", body: ["title":"Updated","content":"Edited","rev":4,"base_content":"Original"],
               basePath: notesPath, reply: #"{"id":"session-1","title":"Updated","content":"Edited plus remote changes","rev":5,"merged":true}"#)
        let editedNote = try await api.updateNotebookNote(originalNote, title: "Updated", content: "Edited")
        try check(editedNote.rev == 5 && editedNote.content == "Edited plus remote changes" && editedNote.merged == true,
                  "revision-aware Notebook edits retain server-merged content")
        expect("POST", "/ensure-session", body: ["sid":"session-1","title":"Example","fallback_content":"Earlier notes"],
               basePath: notesPath, reply: #"{"note":{"id":"session-1"}}"#)
        expect("GET", "/session-1", basePath: notesPath, reply: #"{"id":"session-1","title":"Example","content":"Earlier notes","rev":1}"#)
        try check(try await api.ensureSessionNotebook(source).content == "Earlier notes", "existing session fallback only sent to established ensure API")
        let formatted = NotebookMarkdownAction.bold.apply(to: "你好 world", range: NSRange(location: 0, length: 2))
        try check(formatted.0 == "**你好** world" && formatted.1 == NSRange(location: 2, length: 2), "Markdown formatting preserves CJK UTF-16 selection")
        let linkEdit = NotebookMarkdownAction.link.apply(to: "link", range: NSRange(location: 0, length: 4))
        try check(linkEdit.0 == "[link](https://)" && (linkEdit.0 as NSString).substring(with: linkEdit.1) == "https://", "link action selects the editable URL")
        try check(NotebookMarkdownAction.heading2.apply(to: "# Existing", range: NSRange(location: 2, length: 0)).0 == "## Existing", "heading conversion replaces rather than stacks markers")
        try check(NotebookMarkdownAction.checklist.apply(to: "one\ntwo", range: NSRange(location: 0, length: 7)).0 == "- [ ] one\n- [ ] two", "multiline checklist")
        try check(NotebookMarkdownAction.table.apply(to: "", range: NSRange(location: 0, length: 0)).0.contains("| --- | --- |"), "Markdown table scaffold")
        try check(NotebookAssetPath.segments("assets/session-1/a%20b.png", noteID: "session-1") == ["plugins","notebook","assets","session-1","a b.png"], "Notebook attachment scope")
        for invalid in ["assets/other/a.png","assets/session-1/%2fsecret","assets/session-1/..","https://example.invalid/assets/session-1/a.png","assets/session-1/a.png?x=1"] {
            try check(NotebookAssetPath.segments(invalid, noteID:"session-1") == nil, "reject unscoped attachment URL")
        }
        Interceptor.pending.append { request in
            try check(request.httpMethod == "POST" && request.url?.path == notesPath + "/session-1/assets", "Notebook asset upload route")
            try check(request.value(forHTTPHeaderField:"Authorization") == "Bearer " + secret, "Notebook upload uses configured profile")
            try check(request.value(forHTTPHeaderField:"Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true, "Notebook multipart")
            let bytes = try payload(of: request).unwrap()
            let wire = String(decoding: bytes, as: UTF8.self)
            try check(wire.contains("name=\"file\"; filename=\"sample.png\"") && wire.contains("Content-Type: image/png"), "Notebook file part")
            return (200, Data(#"{"name":"sample.png","mime":"image/png","url":"assets/session-1/sample.png"}"#.utf8))
        }
        let uploaded = try await api.uploadNotebookAsset(Data([1,2,3]), filename: "sample.png", mime: "image/png", in: "session-1")
        try check(uploaded.url == "assets/session-1/sample.png", "valid Notebook asset reference returned")
        print("PASS Notebook editor format operations, Unicode selection, revision safety, and scoped multipart assets")
        let worker = #"{"id":31,"parent_sid":"session-1","worker_sid":"worker-31","status":"running"}"#
        expect("POST", "/session-1/spawn-subagent", body: [
            "fork_from_sid":"session-1", "fork_up_to_message_id":"turn-1", "prompt":"[mode:ask] Why?", "title":"Ask: Why?", "inject_result":false
        ], status: 202, reply: worker)
        try check(try await api.spawnMessageFork(sid, through: "turn-1", prompt: "Why?", ask: true).workerSid == "worker-31", "private Ask while preserving exact fork point")
        expect("POST", "/session-1/spawn-subagent", body: [
            "fork_from_sid":"session-1", "fork_up_to_message_id":"turn-1", "prompt":"Summarize", "title":"Summarize", "inject_result":true
        ], status: 202, reply: worker)
        _ = try await api.spawnMessageFork(sid, through: "turn-1", prompt: "Summarize", ask: false)
        for (status, detail, phrase) in [
            (400, #"{"detail":"fork-seeded subagent cannot run on a remote executor"}"#, "local executor"),
            (400, #"{"detail":"invalid fork point: uuid absent"}"#, "no longer recognizes"),
            (409, #"{"detail":{"code":"runner_unavailable","reason":"Runner plugin is not installed or running"}}"#, "runner cannot"),
            (422, #"{"detail":[{"msg":"invalid input"}]}"#, "HTTP 422")
        ] {
            expect("POST", "/session-1/spawn-subagent", body: [
                "fork_from_sid":"session-1", "fork_up_to_message_id":"turn-1", "prompt":"[mode:ask] Why?", "title":"Ask: Why?", "inject_result":false
            ], status: status, reply: detail)
            do {
                _ = try await api.spawnMessageFork(sid, through: "turn-1", prompt: "Why?", ask: true)
                try check(false, "rejected fork unexpectedly succeeded")
            } catch TaskManagerAPI.Failure.messageForkRequiresLocalExecutor {
                try check(phrase == "local executor", "typed local executor recovery")
            } catch TaskManagerAPI.Failure.messageForkRejected(let reason) {
                try check(reason.contains(phrase), "actionable fork rejection without a second POST")
            }
        }
        expect("GET", "/session-1", reply: #"{"id":"session-1","title":"Example","runner":"sdk","subagent_executor_pref":"fixture-remote"}"#)
        expect("PATCH", "/session-1", body: ["subagent_executor_pref":""], reply:
               #"{"id":"session-1","title":"Example","runner":"sdk","subagent_executor_pref":""}"#)
        try await api.selectLocalExecutorForMessageFork(sid)
        expect("POST", "/session-1/subagents/31/send", body: ["text":"Follow up"], reply: worker)
        _ = try await api.sendToMessageFork("Follow up", in: sid, workerID: 31)
        expect("POST", "/session-1/subagents/31/redirect", body: ["text":"Revise the scope"], status: 202, reply: worker)
        _ = try await api.manageWorker(.redirect, in: sid, workerID: 31, text: "Revise the scope")
        expect("POST", "/session-1/subagents/31/take-control", body: [:], reply:
               #"{"id":31,"parent_sid":"session-1","worker_sid":"worker-31","status":"controlled","type":"instant"}"#)
        let controlledWorker = try await api.manageWorker(.takeControl, in: sid, workerID: 31)
        try check(controlledWorker.acceptsFollowUp && controlledWorker.supportsLiveIntervention, "controlled local worker")
        expect("POST", "/session-1/subagents/31/return", body: [:], reply: worker)
        _ = try await api.manageWorker(.returnControl, in: sid, workerID: 31)
        expect("POST", "/session-1/subagents/31/interrupt", body: [:], reply: worker)
        _ = try await api.manageWorker(.interrupt, in: sid, workerID: 31)
        let workerDecoder = JSONDecoder(); workerDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let legacyWorker = try workerDecoder.decode(SessionWorker.self, from: Data(worker.utf8))
        try check(!legacyWorker.supportsPersistentLifecycle && !legacyWorker.acceptsFollowUp && !legacyWorker.canRelease, "legacy running worker does not advertise queue/release")
        let modernRunning = #"{"id":31,"parent_sid":"session-1","worker_sid":"worker-31","status":"running","queued_count":2,"queued":[{"n":7,"text":"First request"},{"n":9,"text":"Second request"}]}"#
        let oneQueued = #"{"id":31,"parent_sid":"session-1","worker_sid":"worker-31","status":"running","queued_count":1,"queued":[{"n":9,"text":"Second request"}]}"#
        let idleWorker = #"{"id":31,"parent_sid":"session-1","worker_sid":"worker-31","status":"idle","queued_count":0,"queued":[]}"#
        let releasedWorker = #"{"id":31,"parent_sid":"session-1","worker_sid":"worker-31","status":"released","queued_count":0,"queued":[]}"#
        expect("POST", "/session-1/subagents/31/send", body: ["text":"First request"], reply: modernRunning)
        let queuedWorker = try await api.sendToMessageFork("First request", in: sid, workerID: 31)
        try check(queuedWorker.queuesFollowUp && queuedWorker.acceptsFollowUp && queuedWorker.canRelease && queuedWorker.pendingQueueCount == 2, "modern running accepts queued messages")
        try check(queuedWorker.queueItems.map(\.n) == [7, 9], "server queue order and original stable IDs")
        expect("POST", "/session-1/subagents/31/queue/7/cancel", body: [:], reply: #"{"snapshot":\#(oneQueued)}"#)
        let remaining = try await api.cancelWorkerQueuedMessage(in: sid, workerID: 31, number: 7)
        try check(remaining.queueItems.map(\.n) == [9], "only named queue entry is cancelled")
        expect("POST", "/session-1/subagents/31/interrupt", body: ["reason":"user"], reply: idleWorker)
        let idle = try await api.manageWorker(.interrupt, in: sid, workerID: 31, persistentLifecycle: true)
        try check(idle.acceptsFollowUp && idle.canRelease && !idle.canManageRunning, "soft interrupt retains idle conversation")
        expect("POST", "/session-1/subagents/31/send", body: ["text":"Continue"], reply: oneQueued)
        _ = try await api.sendToMessageFork("Continue", in: sid, workerID: 31)
        expect("POST", "/session-1/subagents/31/release", body: ["reason":"user"], reply: releasedWorker)
        let released = try await api.manageWorker(.release, in: sid, workerID: 31, persistentLifecycle: true)
        try check(!released.acceptsFollowUp && !released.canRelease && released.workerSid == "worker-31", "released worker is history-only")
        do {
            _ = try await api.manageWorker(.release, in: sid, workerID: 31)
            try check(false, "legacy release request unexpectedly sent")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        expect("POST", "/session-1/subagents/31/queue/7/cancel", body: [:], reply: #"{"snapshot":{"id":31,"parent_sid":"other","status":"idle"}}"#)
        do {
            _ = try await api.cancelWorkerQueuedMessage(in: sid, workerID: 31, number: 7)
            try check(false, "foreign queue response unexpectedly accepted")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        expect("POST", "/session-1/kill", query: ["sig":"TERM"], reply: #"{"killed":true,"signal":"SIGTERM"}"#)
        try await api.stopSession(sid)
        expect("DELETE", "/session-1", status: 204, reply: "")
        try await api.deleteSession(sid)

        expect("GET", "/session-1/memory", reply: #"{"exists":true,"shared":true,"files":[{"filename":"one.md","index_label":"Reference","referenced":true}]}"#)
        let noteIndex = try await api.sessionMemory(sid)
        try check(noteIndex.shared == true && noteIndex.files.first?.label == "Reference", "memory index labels and project share")
        expect("GET", "/session-1/memory/one%2Emd", reply: ###"{"exists":true,"content":"# Readable"}"###)
        let noteBody = try await api.sessionMemoryFile(sid, filename: "one.md")
        try check(noteBody.content == "# Readable", "memory detail request")
        expect("GET", "/session-1/timeline", reply: ###"{"exists":true,"markdown":"## 2026-12-15 16:20 — Review\n\n- Keep **this**"}"###)
        let timeline = try await api.sessionTimeline(sid)
        let timelineEntries = SessionTimelineEntry.parse(timeline.markdown)
        try check(timelineEntries.first?.title == "Review" && timelineEntries.first?.markdown == "- Keep **this**", "timeline entry retains Markdown")
        let utc = try TimeZone(secondsFromGMT: 0).unwrap()
        let target = try timelineEntries.first.unwrap().jumpDate(timezone: utc).unwrap()
        let early = ChatEvent(id: "round-prompt", uuid: "round-prompt", timestamp: "2026-12-15T16:20:20.100Z", role: "user", text: "Prior prompt")
        let next = ChatEvent(id: "next-prompt", uuid: "next-prompt", timestamp: "2026-12-15T16:21:00Z", role: "user", text: "Later prompt")
        let resolver = SessionTimelineAnchor(timezone: utc)
        try check(resolver.choose([early, next], near: target) == early.id, "timeline does not overshoot into the next minute")

        expect("GET", "/session-1/reports", reply: #"{"dates":[{"date":"2026-12-15","exists":true,"entry_count":2}]}"#)
        let reportDates = try await api.sessionReportDates(sid)
        try check(reportDates.first?.entryCount == 2, "report date list")
        expect("GET", "/session-1/reports/2026-12-15", reply: #"{"exists":false,"is_today":true,"markdown":""}"#)
        let report = try await api.sessionReport(sid, day: "2026-12-15")
        try check(!report.exists && report.isToday == true, "missing report is not a network failure")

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
        expect("GET", "/runner-models/sdk", query: ["sid": sid, "refresh": "1"], reply:
            #"{"providers":[{"id":"small","name":"Small","models":[{"model":"same","label":"Same"}]},{"id":"main","name":"Main","models":[{"model":"same[1m]","label":"Same [1m]"},{"model":"extra","label":"Extra"}]}],"supports_1m":true,"configured_default":"same","default_source":"Fixture config","default_group":"main"}"#)
        let refreshed = try await api.modelCatalog(for: original, refresh: true)
        try check(refreshed.groups.map(\.name) == ["Main"] && refreshed.choices.map(\.id) == ["same", "extra"], "grouped, prioritized, de-duplicated catalog")
        try check(refreshed.defaultSource == "Fixture config" && refreshed.displayName(for: .init("same[1m]")) == "Same · 1M", "model catalog presentation")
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
        expect("PATCH", "/session-1", body: ["title":"Edited"], status: 302, reply: "{}")
        do {
            _ = try await api.rename(sid, to: "Edited")
            throw Check.failed("redirect rename accepted")
        } catch TaskManagerAPI.Failure.http(302) {}
        try check(TaskManagerAPI.Failure.http(302).errorDescription?.contains("Redirects are not followed") == true,
                  "redirect surface explains no-follow")
        print("PASS compact request, locked, busy, stopped, unsupported, denied and redirect cases")
        try check(Interceptor.pending.isEmpty, "all expected requests consumed")
        try verifyDelivery()
        try verifyNavigation()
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
    private static func verifyNavigation() throws {
        var state = TranscriptNavigation()
        state.updateDrag(nearBottom: false)
        try check(state.tracksBottom, "keyboard resize or delta alone cannot detach the tail")
        state.beginDrag()
        try check(!state.tracksBottom, "no automatic scroll during a drag")
        state.updateDrag(nearBottom: false, ended: true)
        state.updateDrag(nearBottom: true)
        try check(!state.tracksBottom, "expanding the window does not discard the reading anchor")
        state.locate(.pin("old"))
        state.cancelLookup()
        try check(!state.followsLatest, "cancel preserves prior reading intent")
        state.beginDrag()
        state.updateDrag(nearBottom: true, ended: true)
        try check(state.tracksBottom, "scrolling back to the tail resumes following")
        state.beginDrag()
        state.updateDrag(nearBottom: false)
        state.updateDrag(nearBottom: true, settling: true)
        state.updateDrag(nearBottom: false, ended: true, settling: true)
        try check(state.tracksBottom, "bottom recoil or estimated extent cannot detach a settled manual return")
        state.beginDrag()
        state.updateDrag(nearBottom: false)
        state.updateDrag(nearBottom: false, ended: true, settling: true)
        try check(!state.tracksBottom, "a new deliberate gesture into history still detaches")
        state.jumpToLatest()
        state.locate(.timeline(Date(timeIntervalSince1970: 100)))
        state.cancelLookup()
        try check(state.tracksBottom, "failed timeline lookup cannot detach a following reader")
        state.locate(.restore("old"))
        state.jumpToLatest()
        state.updateDrag(nearBottom: false, ended: true)
        try check(state.tracksBottom && state.target == nil, "send supersedes a slow restore and stale idle event")
        state.locate(.pin("archived"))
        state.beginDrag()
        try check(state.target == nil, "a real drag takes precedence over a pending pin")
        state.jumpToLatest()
        state.updateDrag(nearBottom: false, ended: true)
        try check(state.tracksBottom, "deceleration ending after a send cannot steal the viewport")
        try check(state.beginDisclosureExpansion() && !state.tracksBottom && state.readingDisclosure,
                  "manual disclosure detaches the tail before the height changes")
        try check(!state.settleDisclosure(nearBottom: false) && !state.followsLatest,
                  "expanded long block must not auto-follow the new bottom")
        try check(state.settleDisclosure(nearBottom: true) && state.tracksBottom,
                  "collapse returning to the bottom resumes follow")
        _ = state.beginDisclosureExpansion()
        state.beginDrag()
        state.updateDrag(nearBottom: false, ended: true)
        try check(!state.settleDisclosure(nearBottom: true) && !state.followsLatest,
                  "a later deliberate drag defeats a stale disclosure settle")
        try check(!state.beginDisclosureExpansion(), "off-bottom expansion preserves reading intent")
        state.jumpToLatest()
        _ = state.beginDisclosureExpansion()
        state.jumpToLatest()
        try check(!state.readingDisclosure && state.tracksBottom,
                  "explicit jump clears disclosure mode and resumes follow")
        print("PASS transcript navigation, resize, drag, cancelled lookup, disclosure expansion and send precedence")
    }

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
        var unchanged = ConversationHistory()
        unchanged.receiveLatest(try page(5...54))
        let snapshot = unchanged
        unchanged.receiveLatest(try page(5...54))
        try check(unchanged == snapshot, "identical polling snapshot needs no UI assignment")
        unchanged.append([try event(54, "new text")])
        try check(unchanged != snapshot, "edited message must invalidate history snapshot")
        unchanged = snapshot
        unchanged.appendPending("queued draft", clientID: "snapshot-test")
        try check(unchanged != snapshot, "local echo must invalidate history snapshot")
        unchanged = snapshot
        unchanged.prepend(ChatPage(messages: [], hasMore: true, oldestTs: "4"), requested: "5")
        try check(unchanged != snapshot, "changed pagination cursor must invalidate history snapshot")
        unchanged = snapshot
        let hiddenResult = try JSONDecoder().decode(ChatEvent.self, from: Data(
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"snapshot-tool","content":"result"}]}}"#.utf8))
        unchanged.append([hiddenResult])
        try check(unchanged != snapshot, "new hidden tool result must invalidate history snapshot")
        print("PASS unchanged history suppresses UI assignment without hiding message, cursor, echo or tool changes")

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

        let legacy = try JSONDecoder().decode(ChatEvent.self, from: Data(
            #"{"type":"assistant","timestamp":12,"message":{"content":"legacy"}}"#.utf8))
        let result = try JSONDecoder().decode(ChatEvent.self, from: Data(
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t","content":"output"}]}}"#.utf8))
        let hidden = ChatPage(messages: [result], hasMore: true, oldestTs: "1")
        var fresh = ConversationHistory()
        fresh.appendPending("sent during load", clientID: "local")
        var requests = 0
        let initial = try await fresh.catchUpPages(latest: hidden) { cursor in
            requests += 1
            try check(cursor == String(requests) && requests <= 20, "stop at first readable page")
            if requests == 20 { return try page(5...6) }
            return ChatPage(messages: [], hasMore: true, oldestTs: String(requests + 1))
        }
        for batch in initial { fresh.receiveLatest(batch) }
        try check(requests == 20 && fresh.before == "5" && fresh.turns.map(\.id) == ["5", "6", "local-local"]
                  && fresh.toolResults["t"]?.text == "output", "skip hidden pages under a pending echo")
        var boundedRequests = 0
        let bounded = try await hidden.throughVisibleRow(pageLimit: 2) { _ in
            boundedRequests += 1
            return ChatPage(messages: [], hasMore: true, oldestTs: String(boundedRequests + 1))
        }
        try check(boundedRequests == 2 && bounded.hasMore && bounded.oldestTs == "3",
                  "initial history work stays bounded and preserves its continuation cursor")
        var incomplete = ConversationHistory()
        incomplete.receiveLatest(bounded)
        let retry = try await incomplete.catchUpPages(latest: hidden) { _ in
            throw Check.failed("refresh restarted the initial scan")
        }
        for batch in retry { incomplete.receiveLatest(batch) }
        try check(incomplete.loaded && incomplete.before == "3", "SSE refresh keeps the continuation")
        let mixed = try JSONDecoder().decode(ChatEvent.self, from: Data(
            #"{"type":"assistant","message":{"content":[42,{"type":"unknown"},{"type":"text","text":"still readable"},null]}}"#.utf8))
        try check(mixed.visible && mixed.text == "still readable", "unknown blocks do not swallow known content")
        let archived = ChatPage(messages: [legacy], hasMore: false, oldestTs: nil)
        let reveal = try await fresh.pagesToReveal(legacy.id) { _ in archived }
        try check(reveal.map(\.cursor) == ["5"], "restore using the same fallback ID as the transcript")
        var restorationRequests = 0
        do {
            _ = try await fresh.pagesToReveal("obsolete-reading-anchor", pageLimit: 2) { cursor in
                restorationRequests += 1
                return ChatPage(messages: [], hasMore: true, oldestTs: cursor + "x")
            }
            throw Check.failed("missing anchor")
        } catch PinLocationError.missing {}
        try check(restorationRequests == 2, "automatic restore stops without discarding loaded latest history")
        let overlap = try await page(5...5).throughVisibleRow(before: "6", excluding: ["5"]) { _ in archived }
        try check(overlap.messages == [legacy] && !overlap.hasMore, "pull crosses an overlap-only page")
        do {
            _ = try await hidden.throughVisibleRow { _ in hidden }
            throw Check.failed("cyclic hidden page cursor")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        let empty = try await hidden.throughVisibleRow { _ in ChatPage(messages: [], hasMore: false, oldestTs: nil) }
        try check(!empty.hasMore && !empty.messages.contains(where: \.visible), "real empty history terminates")
        print("PASS hidden pages, optimistic send during load, fallback IDs, overlap-only pull and empty history")
    }

    /// Gate 1 (URL acceptance) and Gate 2 (optimistic delivery + stream preview)
    /// pure-logic checks. No transport involved — `check-client.sh` runs these
    /// alongside the intercepted request cases.
    private static func verifyDelivery() throws {
        func event(_ uuid: String, _ role: String, _ text: String) throws -> ChatEvent {
            let payload: [String: Any] = ["uuid": uuid, "type": role,
                "message": ["content": [["type": "text", "text": text]]]]
            return try JSONDecoder().decode(ChatEvent.self, from: JSONSerialization.data(withJSONObject: payload))
        }

        // Gate 1 — http and https are both accepted; only junk forms are rejected.
        try check(TaskManagerAPI.serverURL("https://Example.INVALID:443/work/").absoluteString
                  == "https://example.invalid/work", "https normalization")
        try check(TaskManagerAPI.serverURL("http://192.168.1.10:7729").absoluteString
                  == "http://192.168.1.10:7729", "http with explicit port preserved")
        try check(TaskManagerAPI.serverURL("http://HOST.invalid:80").absoluteString
                  == "http://host.invalid", "default http port dropped")
        try check(TaskManagerAPI.serverURL("https://host.invalid:80").absoluteString
                  == "https://host.invalid:80", "non-default https port kept")
        try check(TaskManagerAPI.isPlaintextHTTP("http://host.invalid"), "http flagged as plaintext")
        try check(!TaskManagerAPI.isPlaintextHTTP("https://host.invalid"), "https not flagged")
        for bad in ["example.invalid", "ftp://host.invalid", "http://user@host.invalid",
                    "http://host.invalid?q=1", "http://host.invalid#frag", ""] {
            do {
                _ = try TaskManagerAPI.serverURL(bad)
                throw Check.failed("accepted invalid URL " + bad)
            } catch TaskManagerAPI.Failure.invalidURL {}
        }

        // Credential scoping: the Authorization header may only go to the
        // exact origin the user typed (scheme + host + effective port).
        func origin(_ s: String) -> URL { URL(string: s)! }
        try check(TaskManagerAPI.sameOrigin(origin("https://a.invalid/x"),
                                            origin("https://A.invalid:443")),
                  "sameOrigin ignores case and default port")
        try check(TaskManagerAPI.sameOrigin(origin("http://192.168.1.10:7729/api"),
                                            origin("http://192.168.1.10:7729")),
                  "sameOrigin keeps explicit non-default port")
        try check(!TaskManagerAPI.sameOrigin(origin("https://a.invalid"),
                                             origin("http://a.invalid")),
                  "sameOrigin rejects scheme downgrade")
        try check(!TaskManagerAPI.sameOrigin(origin("https://a.invalid"),
                                             origin("https://b.invalid")),
                  "sameOrigin rejects host change")
        try check(!TaskManagerAPI.sameOrigin(origin("https://a.invalid:8443"),
                                             origin("https://a.invalid")),
                  "sameOrigin rejects port change")

        // Gate 2 — the canonical user event claims the optimistic echo; one row remains.
        var history = ConversationHistory()
        history.appendPending("hello", clientID: "c1")
        try check(history.turns.count == 1 && history.turns[0].id == "local-c1"
                  && history.turns[0].delivery == .sending, "pending echo row")
        history.append([try event("u1", "user", "hello")])
        try check(history.turns.map(\.id) == ["u1"] && history.turns[0].delivery == .canonical,
                  "canonical claims echo, one row remains")

        // Two in-flight echoes resolve against their own canonical turns.
        history = ConversationHistory()
        history.appendPending("first", clientID: "cA")
        history.appendPending("second", clientID: "cB")
        history.append([try event("uA", "user", "first"), try event("aA", "assistant", "reply 1"),
                        try event("uB", "user", "second"), try event("aB", "assistant", "reply 2")])
        try check(history.turns.map(\.id) == ["uA", "aA", "uB", "aB"], "interleaved echoes resolve in order")

        // Two identical sends resolve oldest-first instead of stealing rows.
        history = ConversationHistory()
        history.appendPending("same", clientID: "c1")
        history.appendPending("same", clientID: "c2")
        history.append([try event("u1", "user", "same")])
        try check(history.turns.map(\.id) == ["u1", "local-c2"], "FIFO first match")
        history.append([try event("u2", "user", "same")])
        try check(history.turns.map(\.id) == ["u1", "u2"], "FIFO second match")

        // Replay: a re-delivered old user event (known uuid, same text) updates
        // its own row and must not eat a newer pending echo.
        history = ConversationHistory()
        history.append([try event("uOld", "user", "hello")])
        history.appendPending("hello", clientID: "cNew")
        history.append([try event("uOld", "user", "hello")])
        try check(history.turns.map(\.id) == ["uOld", "local-cNew"],
                  "replayed old user keeps new pending")
        history.append([try event("uNew", "user", "hello")])
        try check(history.turns.map(\.id) == ["uOld", "uNew"],
                  "new user claims pending after replay")

        // Replay via a history page (receiveLatest) is the same id-first path.
        history = ConversationHistory()
        history.append([try event("uOld", "user", "hello")])
        history.appendPending("hello", clientID: "cNew")
        history.receiveLatest(ChatPage(messages: [try event("uOld", "user", "hello")],
                                       hasMore: false, oldestTs: nil))
        try check(history.turns.map(\.id) == ["uOld", "local-cNew"],
                  "page replay keeps new pending")

        // Catch-up: formal rows integrate in server event order at the canonical
        // boundary; unconfirmed local echoes stay at the end of the transcript.
        history = ConversationHistory()
        history.append([try event("base", "user", "start")])
        history.appendPending("m1", clientID: "c1")
        history.appendPending("extra", clientID: "c2")
        history.append([try event("uM1", "user", "m1"), try event("aM1", "assistant", "reply 1"),
                        try event("uM2", "user", "m2"), try event("aM2", "assistant", "reply 2")])
        try check(history.turns.map(\.id) == ["base", "uM1", "aM1", "uM2", "aM2", "local-c2"],
                  "catch-up keeps server order, unclaimed local at end")

        // A catch-up that claims every pending leaves pure server order.
        history = ConversationHistory()
        history.append([try event("base", "user", "start")])
        history.appendPending("m1", clientID: "c1")
        history.appendPending("m2", clientID: "c2")
        history.append([try event("uM1", "user", "m1"), try event("aM1", "assistant", "reply 1"),
                        try event("uM2", "user", "m2"), try event("aM2", "assistant", "reply 2")])
        try check(history.turns.map(\.id) == ["base", "uM1", "aM1", "uM2", "aM2"],
                  "catch-up claims every pending in server order")

        // Missing SSE user receipt: the acknowledged first user message stays
        // at its send position while the assistant and later turns arrive.
        history = ConversationHistory()
        history.receiveLatest(ChatPage(messages: [], hasMore: false, oldestTs: nil))
        history.appendPending("你好", clientID: "first")
        history.append([try event("answer1", "assistant", "你好！")])
        history.markAccepted("first")
        try check(history.hasAcceptedEcho && history.presentedTurns.map(\.id) == ["local-first", "answer1"],
                  "accepted echo stays before its reply, without Sending")
        try check(history.presentedTurns[0].delivery == .accepted, "confirmed POST retires spinner")
        history.appendPending("没有啦", clientID: "second")
        history.append([try event("user2", "user", "没有啦"), try event("answer2", "assistant", "好的")])
        try check(history.presentedTurns.map(\.id) == ["local-first", "answer1", "user2", "answer2"],
                  "second turn does not push first echo to transcript tail")
        history.receiveLatest(ChatPage(messages: [try event("user1", "user", "你好"),
            try event("answer1", "assistant", "你好！"), try event("user2", "user", "没有啦"),
            try event("answer2", "assistant", "好的")], hasMore: false, oldestTs: nil))
        try check(!history.hasAcceptedEcho && history.turns.map(\.id) == ["user1", "answer1", "user2", "answer2"],
                  "late canonical first turn is merged before its already-rendered reply")
        history.receiveLatest(ChatPage(messages: [try event("user1", "user", "你好"), try event("answer1", "assistant", "你好！")],
                                       hasMore: false, oldestTs: nil))
        try check(history.turns.map(\.id) == ["user1", "answer1", "user2", "answer2"], "stale page cannot duplicate or move later turns")

        // Also repair an already known, independently delayed SSE user event.
        history = ConversationHistory()
        history.append([try event("answer", "assistant", "reply"), try event("user", "user", "prompt")])
        history.receiveLatest(ChatPage(messages: [try event("user", "user", "prompt"), try event("answer", "assistant", "reply")],
                                       hasMore: false, oldestTs: nil))
        try check(history.turns.map(\.id) == ["user", "answer"], "known rows repaired by authoritative page order")

        // Failure -> Retry -> canonical collapse to exactly one row.
        history = ConversationHistory()
        history.appendPending("hello", clientID: "c1")
        history.markFailed("c1", reason: "The network is down.")
        try check(history.turns[0].delivery == .failed("The network is down."), "failed echo carries reason")
        history.markSending("c1")
        try check(history.turns[0].delivery == .sending, "retry flips back to sending")
        history.append([try event("u1", "user", "hello")])
        try check(history.turns.map(\.id) == ["u1"], "retry resolves to one row")

        // A late canonical (history catch-up) reconciles an echo already marked failed.
        history = ConversationHistory()
        history.appendPending("hello", clientID: "c1")
        history.markFailed("c1", reason: "timeout")
        history.receiveLatest(ChatPage(messages: [try event("u1", "user", "hello")], hasMore: false, oldestTs: nil))
        try check(history.turns.map(\.id) == ["u1"], "late canonical reconciles failed echo")

        // Edit-abandon drops the local row entirely.
        history = ConversationHistory()
        history.appendPending("hello", clientID: "c1")
        history.removeLocal("c1")
        try check(history.turns.isEmpty, "removeLocal empties")

        let callJSON = #"{"uuid":"call","type":"assistant","message":{"content":[{"type":"text","text":"before"},{"type":"tool_use","id":"tool-a","name":"Bash","input":{"command":"printf fixture"}},{"type":"text","text":"after"}]}}"#
        let resultJSON = #"{"uuid":"result","type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tool-a","is_error":true,"content":[{"type":"text","text":"failed fixture"}]}]}}"#
        let streamedCall = try JSONDecoder().decode(ChatEvent.self, from: Data(callJSON.utf8))
        let streamedResult = try JSONDecoder().decode(ChatEvent.self, from: Data(resultJSON.utf8))
        let apiDecoder = JSONDecoder()
        apiDecoder.keyDecodingStrategy = .convertFromSnakeCase
        let historyResult = try apiDecoder.decode(ChatEvent.self, from: Data(resultJSON.utf8))
        try check(historyResult == streamedResult, "snake-case tool fields agree in stream and history")
        var toolsHistory = ConversationHistory()
        toolsHistory.receiveLatest(ChatPage(messages: [streamedResult], hasMore: true, oldestTs: "older"))
        toolsHistory.prepend(ChatPage(messages: [streamedCall], hasMore: false, oldestTs: nil), requested: "older")
        try check(toolsHistory.turns.map(\.id) == ["call"], "result doesn't become a user message")
        try check(toolsHistory.toolResults["tool-a"]?.text == "failed fixture" && toolsHistory.toolResults["tool-a"]?.failed == true,
                  "result pairs across pages")
        try check(streamedCall.assistantParts == [.text("before"), .tool(ChatToolCall(id: "tool-a", name: "Bash",
            input: .object(["command": .string("printf fixture")]))), .text("after")], "tool placement preserves order")

        let bucketDecoder = JSONDecoder()
        bucketDecoder.keyDecodingStrategy = .convertFromSnakeCase
        func bucket(_ fields: String, unread: Bool = false) throws -> ConversationListStatus {
            let data = Data((#"{"id":"bucket","title":"Fixture","# + fields + "}").utf8)
            return try bucketDecoder.decode(Conversation.self, from: data).listStatus(unreadCompletion: unread)
        }
        try check(try bucket(#""running":true,"awaiting_user_question":true,"running_tasks":1"#) == .awaiting, "awaiting input outranks worker")
        try check(ConversationListStatus.allCases.prefix(2).elementsEqual([.awaiting, .attending]),
                  "Awaiting appears before Attending")
        try check(try bucket(#""running":true,"running_bg_tasks":1,"schedule_armed":true,"schedule_wake_at":20000"#) == .working, "work outranks watchers")
        let activityRows = ["completed", "running", "pending", "RUNNING", "failed"]
        try check(WorkerActivityOrder.runningFirst(activityRows, status: { $0 })
                  == ["running", "RUNNING", "completed", "pending", "failed"], "stable running-first activity")
        try check(["running", "pending", "redirecting", "queued", "completed"]
            .filter(WorkerActivityOrder.isActiveSubagent) == ["running", "pending", "redirecting"], "web subagent statuses")
        try check(["running", "pending", "queued", "completed"]
            .filter(WorkerActivityOrder.isActiveBackground) == ["running", "pending"], "web background statuses")
        let rosterPayload = #"{"id":"test","title":"Watchers","schedule_armed":true,"schedule_wake_at":20000,"schedule_wake_title":"Timer","bg_watch_tasks":[{"id":"queued","status":"remote_queued"},{"id":"notify","status":"success"},{"id":"stale","status":"running","stale":true},{"id":"ended","status":"unknown"}]}"#
        let watched = try bucketDecoder.decode(Conversation.self, from: Data(rosterPayload.utf8))
        try check(watched.rosterWatchers?.count == 3 && watched.rosterWatchers?.scheduleWakeTitle == "Timer"
                  && watched.rosterWatchers?.tracked.map(\.id) == ["queued", "notify"], "web watcher parity")
        try check(try bucket(#""running":true,"bg_watch_tasks":[{"id":"w","status":"waiting_user"}]"#, unread: true) == .watching, "live watcher outranks finished")
        try check(try bucket(#""running":true"#, unread: true) == .finished, "unread live completion")
        try check(try bucket(#""running":true,"bg_watch_tasks":[{"id":"w","status":"running","stale":true}]"#) == .idle, "stale watch does not count")
        try check(try bucket(#""running":false"#, unread: true) == .ended, "stopped sessions outrank stale completion")

        let referenceWire = "<tm-artifact-context>\n"
            + #"{"protocol":1,"sid":"session-1","artifacts":[{"id":"daily.html","title":"Daily report","type":"html","path":"hidden","revision":"1"},{"id":"daily.html","title":"duplicate"}]}"#
            + "\n</tm-artifact-context>\nKeep the question"
        let reference = try ChatArtifactReference.parse(referenceWire).unwrap()
        try check(reference.sessionID == "session-1" && reference.items.count == 1 && reference.items.first?.label == "Daily report",
                  "desktop artifact context keeps the unique reference")
        try check(reference.body == "Keep the question" && ChatArtifactReference.plainDisplay("[mode:ask] " + referenceWire) == reference.body,
                  "artifact wire context stripped without removing the user's question")
        try check(ChatArtifactReference.parse("```\n" + referenceWire + "\n```") == nil, "fenced examples stay intact")
        let unknown = try ChatArtifactReference.parse("<tm-artifact-context>{\"protocol\":2}</tm-artifact-context>Retain prose").unwrap()
        try check(unknown.items.isEmpty && unknown.body == "Retain prose", "unknown protocol hides only the reserved envelope")

        // A reconnected stream replay must not consume the current preview.
        let previous = try event("canonical-previous", "assistant", "short answer")
        let firstAppend = history.append([previous])
        try check(firstAppend.map(\.id) == [previous.id], "first live event was newly inserted")
        let replayed = history.append([previous])
        try check(replayed.isEmpty, "duplicate live event cannot retire current preview")

        // Stream preview: deltas accumulate, a matching settle retires the preview.
        var preview = StreamPreview()
        preview.append(delta: "Hello")
        preview.append(delta: " world")
        try check(preview.text == "Hello world", "delta accumulation")
        preview.settle(with: [try event("a1", "assistant", "Hello world")])
        try check(preview.isEmpty, "matching settle retires preview")

        preview.append(delta: "Hello")
        preview.settle(with: [try event("a2", "assistant", "Hello world")])
        try check(preview.isEmpty, "mismatch settle retires preview")

        preview.append(delta: "Hello world and more")
        preview.settle(with: [try event("a3", "assistant", "Hello world")])
        try check(preview.text == " and more", "partial settle keeps tail")

        // Orphan reconcile after sdk_turn_done.
        preview = StreamPreview()
        preview.append(delta: "Partial answer")
        try check(preview.isOrphaned(snapshot: "Partial answer",
                                      among: [try event("a4", "assistant", "Partial answer complete")]),
                  "covered snapshot is orphaned")
        try check(!preview.isOrphaned(snapshot: "other", among: []), "different snapshot stays")
        preview.append(delta: " more")
        try check(!preview.isOrphaned(snapshot: "Partial answer", among: []), "newer deltas stay")
        try check(!preview.isOrphaned(snapshot: "Totally unrelated",
                                      among: [try event("a5", "assistant", "Partial answer complete")]),
                  "uncovered snapshot stays")

        try check(ComposerMode.agent.encode("hello") == "hello", "Agent keeps the wire prompt unchanged")
        for mode in ComposerMode.allCases where mode != .agent {
            let wire = mode.encode("你好")
            let rendered = ComposerMode.decode(wire)
            try check(rendered.mode == mode && rendered.text == "你好", "Mode badge preserves exact message body")
            try check(mode.encode(wire) == wire, "A previously tagged draft is not double prefixed")
        }
        try check(ComposerMode.decode("[mode:plan]literal").mode == .agent, "Literal text is not treated as a tag")
        try check(ComposerMode.decode("[mode:] nope").mode == .agent, "Invalid mode is not rendered as a tag")
        print("PASS desktop composer mode wire format and visible message decoding")


        print("PASS URL acceptance, plaintext flag, optimistic echo, FIFO, replay, catch-up order, retry, late reconcile, preview settle and orphan rules")
    }
}
