import Foundation

@main struct BridgeMutationCatalogCheck {
    static func main() throws {
        func match(_ method: String, _ path: [String], _ body: String? = nil,
                   _ query: [BridgeQueryValue] = []) -> BridgeNativeMutation? {
            BridgeNativeMutation.match(method: method, segments: path, query: query, body: body.map { Data($0.utf8) })
        }
        precondition(match("POST", ["api","claudes","sid","queue"], #"{"message":"hello"}"#)?.resource == .enqueue)
        precondition(match("PATCH", ["api","todos","tod"], #"{"title":"new"}"#)?.fenceID == "todos:tod")
        precondition(match("POST", ["api","tasks","task","archive"], nil, [.init(name:"archived", value:"false")])?.resource == .archiveTask)
        precondition(match("POST", ["api","tasks","task","feedbacks"], #"{"action":"cancel","note":"","payload":{}}"#)?.resource == .feedbackTask)
        precondition(match("POST", ["api","tasks","task","feedbacks"], #"{"action":"exec","note":"","payload":{}}"#) == nil)
        precondition(match("PATCH", ["api","todos","settings"], #"{"title":"x"}"#) == nil)
        precondition(match("POST", ["api","claudes","sid","queue"], #"{"message":"x","token":"secret"}"#) == nil)
        precondition(match("POST", ["api","executors","id","run"], #"{"command":"x"}"#) == nil)
        precondition(match("POST", ["api","wiki","inputs"], #"{"kind":"link","title":"x","raw_content":"","source_meta":{"url":"https://u:p@example.test/"}}"#) == nil)
        precondition(match("POST", ["api","wiki","pages"], #"{"mode":"upsert","title":"x","content":"y"}"#) != nil)
        precondition(match("DELETE", ["api","claudes","sid","queue","last"])?.resource == .popQueue)
        print("Bridge native mutation catalog checks passed")
    }
}
