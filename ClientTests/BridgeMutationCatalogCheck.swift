import Foundation

@main struct BridgeMutationCatalogCheck {
    static func main() throws {
        func match(_ method: String, _ path: [String], _ body: String? = nil,
                   _ query: [BridgeQueryValue] = []) -> BridgeNativeMutation? {
            BridgeNativeMutation.match(method: method, segments: path, query: query, body: body.map { Data($0.utf8) })
        }
        precondition(match("POST", ["api","claudes","sid","queue"], #"{"message":"hello"}"#)?.resource == .enqueue)
        precondition(match("PATCH", ["api","todos","tod"], #"{"title":"new"}"#)?.fenceID == "todos:tod")
        let titlePath = ["api","claudes","sid"]
        precondition(match("PATCH", titlePath, #"{"title":"new","title_locked":true}"#)?.resource == .renameSession)
        precondition(match("PATCH", titlePath, #"{"title_locked":false}"#)?.resource == .renameSession)
        precondition(match("PATCH", titlePath, #"{"title":"new"}"#)?.resource == .renameSession)
        precondition(match("PATCH", titlePath, #"{"title_locked":0}"#) == nil)
        precondition(match("PATCH", titlePath, #"{"title_locked":null}"#) == nil)
        precondition(match("PATCH", titlePath, #"{"title":"new","keep_running":true}"#) == nil)
        precondition(match("PATCH", titlePath, #"{"title":" "}"#) == nil)
        precondition(match("POST", ["api","tasks","task","archive"], nil, [.init(name:"archived", value:"false")])?.resource == .archiveTask)
        precondition(match("POST", ["api","tasks","task","feedbacks"], #"{"action":"cancel","note":"","payload":{}}"#)?.resource == .feedbackTask)
        precondition(match("POST", ["api","tasks","task","feedbacks"], #"{"action":"exec","note":"","payload":{}}"#) == nil)
        precondition(match("PATCH", ["api","todos","settings"], #"{"title":"x"}"#) == nil)
        precondition(match("POST", ["api","claudes","sid","queue"], #"{"message":"x","token":"secret"}"#) == nil)
        precondition(match("POST", ["api","executors","id","run"], #"{"command":"x"}"#) == nil)
        precondition(match("POST", ["api","wiki","inputs"], #"{"kind":"link","title":"x","raw_content":"","source_meta":{"url":"https://u:p@example.test/"}}"#) == nil)
        precondition(match("POST", ["api","wiki","pages"], #"{"mode":"upsert","title":"x","content":"y"}"#) != nil)
        precondition(match("DELETE", ["api","claudes","sid","queue","last"])?.resource == .popQueue)
        let path = ["api","claudes","sid","bridge-interactions"]
        precondition(match("POST", path, #"{"runner":"sdk","kind":"permission","id":"q1","tool":"AskUserQuestion","behavior":"deny","content":"Choice A"}"#)?.resource == .interactionAnswer)
        precondition(match("POST", path, #"{"runner":"sdk","kind":"permission","id":"q1","tool":"AskUserQuestion","behavior":"allow"}"#) == nil)
        precondition(match("POST", path, #"{"runner":"sdk","kind":"permission","id":"q1","tool":"ExitPlanMode","behavior":"allow","mode":"bypassPermissions"}"#) == nil)
        precondition(match("POST", path, #"{"runner":"pi","kind":"runner","id":"q1","confirmed":false}"#)?.resource == .interactionAnswer)
        precondition(match("POST", path, #"{"runner":"pi","kind":"runner","id":"q1","confirmed":0}"#) == nil)
        precondition(match("POST", path, #"{"runner":"pi","kind":"runner","id":"q1","value":"x","confirmed":true}"#) == nil)
        print("Bridge native mutation catalog checks passed")
    }
}
