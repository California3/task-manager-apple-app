import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private enum NotebookCheckFailure: Error { case failed(String) }

@main
struct NotebookLiveSyncCheck {
    static func check(_ value: Bool, _ message: String) throws {
        guard value else { throw NotebookCheckFailure.failed(message) }
    }

    @MainActor
    static func main() async throws {
        var parser = NotebookEventDecoder()
        try check(parser.consume(": heartbeat") == nil && parser.consume("") == nil, "SSE comments are inert")
        try check(parser.consume(#"data: {"type":"heartbeat"}"#) == nil && parser.consume("") == nil,
                  "heartbeat never invalidates notes")
        try check(parser.consume("event: message") == nil, "SSE event header")
        try check(parser.consume(#"data: {"type":"note","id":"sample","#) == nil, "first data field is pending")
        try check(parser.consume(#"data: "op":"update","rev":7}"#) == nil, "multiline data field is pending")
        try check(parser.consume("") == .note(id: "sample", op: "update", rev: 7), "complete multiline JSON change")
        for op in ["move", "asset", "delete"] {
            _ = parser.consume("data: {\"type\":\"note\",\"id\":\"sample\",\"op\":\"\(op)\"}")
            try check(parser.consume("") == .note(id: "sample", op: op, rev: nil), "metadata/delete without revision")
        }
        _ = parser.consume("data: {\"type\":\"folder\",\"op\":\"rename\"}")
        try check(parser.consume("") == .folder, "folder changes invalidate index")
        _ = parser.consume("data: " + String(repeating: "x", count: 40_000))
        _ = parser.consume(#"data: {"type":"folder"}"#)
        try check(parser.consume("") == nil, "discard oversized event until delimiter")
        _ = parser.consume(#"data: {"type":"folder"}"#)
        try check(parser.consume("") == .folder, "parser recovers after oversized invalidation")
        _ = parser.consume(#"data: {"type":"note","id":"","op":"delete"}"#)
        try check(parser.consume("") == nil, "missing note identity is inert")
        print("PASS Notebook bounded SSE wire parser: note/folder/heartbeat/move/asset/delete and malformed recovery")

        let disposition = NotebookDraftPolicy.disposition
        try check(disposition(4, "Old", "Base", 5, "New", "Remote", false) == .adopt, "clean remote adoption")
        try check(disposition(4, "Old", "Base", 5, "New", "Remote", true) == .preserveDraft, "dirty or composing buffer protected")
        try check(disposition(4, "Old", "Base", 3, "Old", "Stale", false) == .stale, "delayed old revision cannot replace buffer")
        try check(disposition(4, "Old", "Base", 4, "Old", "Base", true) == .metadataOnly, "asset/move without revision never replace body")
        try check(NotebookDraftPolicy.titleForSave("Old", baseline: "Old") == nil, "unchanged local title omitted")
        try check(NotebookDraftPolicy.titleForSave("New", baseline: "Old") == "New", "explicit title edit preserved")
        print("PASS Notebook draft policy: clean adoption, dirty/IME preservation, metadata-only, stale revision, title omission")

        let root = try TaskManagerAPI.serverURL("https://example.invalid/scoped")
        let original = try JSONDecoder().decode(TaskManagerAPI.NotebookNote.self, from: Data(
            #"{"id":"sample","title":"Old","content":"Base","folder":"work","rev":4}"#.utf8))
        let base = TaskManagerAPI(baseURL: root, token: "synthetic-only")
        let api = base.withResourceRouter({ call in
            try check(call.httpMethod == "PUT" && call.segments == ["plugins","notebook","api","notes","sample"], "only scoped note update")
            guard let data = call.body,
                  let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NotebookCheckFailure.failed("missing update body")
            }
            try check(body["rev"] as? Int == 4 && body["base_content"] as? String == "Base" &&
                      body["content"] as? String == "Local" && body["title"] == nil,
                      "old revision/base travel unchanged; remote title not overwritten")
            return (200, Data(#"{"id":"sample","title":"Renamed remotely","content":"Local and remote","rev":6,"merged":true}"#.utf8), [:])
        }, mode: { "connected" })
        let saved = try await api.updateNotebookNote(original, title: nil, content: "Local")
        try check(saved.merged == true && saved.rev == 6 && saved.title == "Renamed remotely" &&
                  saved.content == "Local and remote", "server merge receipt authoritative")
        print("PASS Notebook mutation contract: stale base/revision retained, server merged result authoritative")

        #if canImport(Darwin)
        let bridge = base.withResourceRouter({ _ in throw NotebookCheckFailure.failed("Notebook SSE must not route a Bridge command") },
                                             mode: { "bridged" })
        do {
            _ = try await bridge.notebookEventLines()
            throw NotebookCheckFailure.failed("bridge must not open live stream")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        let sync = NotebookLiveSync()
        let lease = Task { await sync.observe(api: bridge) }
        defer { lease.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        try check(sync.status == .directRequired, "direct-only sync notices bridge and waits")
        lease.cancel()
        await lease.value
        try check(sync.status == .connecting, "last observer stops feed")
        print("PASS Notebook live sync direct-only boundary and cancellation")
        #endif
    }
}
