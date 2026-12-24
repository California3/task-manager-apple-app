import Foundation

@main struct BridgeCatalogCheck {
    static func main() {
        func read(_ path: [String], _ query: [BridgeQueryValue] = []) -> BridgeNativeRead? {
            BridgeNativeRead.match(segments: path, query: query)
        }
        precondition(read(["api", "claudes", "groups"])?.resource == .groups)
        precondition(read(["api", "claudes", "session-123"])?.resource == .session)
        precondition(read(["api", "claudes", "session-123", "messages"], [.init(name: "limit", value: "50")])?.resource == .messages)
        precondition(read(["api", "mails", "accounts", "user@example.com", "messages"])?.resource == .mailsMessages)
        precondition(read(["api", "claudes", "settings"]) == nil)
        precondition(read(["api", "tasks", "credentials"]) == nil)
        precondition(read(["api", "claudes", "../settings"]) == nil)
        precondition(read(["api", "claudes", "id", "jsonl-stream"]) == nil)
        precondition(read(["api", "files", "id", "download"]) == nil)
        precondition(read(["api", "settings", "env-profiles", "names"]) == nil)
        precondition(read(["api", "tasks"], [.init(name: "limit", value: "100000")]) == nil)
        precondition(read(["api", "tasks"], [.init(name: "token", value: "secret")]) == nil)
        precondition(read(["api", "tasks"], [.init(name: "q", value: "one"), .init(name: "q", value: "two")]) == nil)
        for resource in BridgeReadResource.allCases {
            let path = resource.template.map { $0 == "{}" ? "fixture" : $0 }
            let match = read(path, resource == .interactions ? [.init(name: "runner", value: "sdk")] : [])
            precondition(match?.resource == resource, "\(resource)")
            precondition(match?.segments == path)
        }
        let interaction = read(["api","claudes","session-123","bridge-interactions"], [.init(name:"runner", value:"sdk")])!
        precondition(!BridgeReadCachePolicy.permits(.nativeRead, .init(nativeRead: interaction)))
        precondition(read(["api","claudes","session-123","bridge-interactions"]) == nil)
        precondition(read(["api","claudes","session-123","bridge-interactions"], [.init(name:"runner", value:"claude")]) == nil)
        print("Bridge native read catalog checks passed")
    }
}
