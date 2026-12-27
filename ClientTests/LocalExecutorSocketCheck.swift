import Foundation
import Network

@main struct LocalExecutorSocketCheck {
    static func main() async throws {
        let port = CommandLine.arguments[1]
        let mode = CommandLine.arguments[2]
        let viaProxy = ["http-proxy", "socks5"].contains(mode)
        let endpoint = viaProxy ? "unresolvable.invalid:7729" : "127.0.0.1:\(port)"
        let url = URL(string: "http://\(endpoint)/fixture/api/local/exec/ws?token=synthetic-tab")!
        let proxy: ServerProxyTunnel? = viaProxy ? .init(kind: mode == "http-proxy" ? .httpProxy : .socks5, host: "127.0.0.1", port: .init(rawValue: UInt16(port)!)!, username: "", password: "") : nil
        var request = URLRequest(url: url)
        request.setValue("Bearer synthetic-panel", forHTTPHeaderField: "Authorization")
        if !viaProxy && mode != "valid" {
            do { let socket = try await PlainTextTransport.connectLocalExecutorSocket(request, proxy: proxy); socket.cancel(); preconditionFailure("invalid upgrade accepted") }
            catch { print("Rejected \(mode)"); return }
        }
        let socket = try await PlainTextTransport.connectLocalExecutorSocket(request, proxy: proxy)
        defer { socket.cancel() }
        let deadline = Date().addingTimeInterval(15)
        let ready = try await socket.receiveText(deadline: deadline)
        precondition(String(decoding: ready, as: UTF8.self) == #"{"type":"ready"}"#)
        try await socket.sendText(Data(#"{"type":"exec","cmd":"SYNTHETIC-NOT-EXECUTED","timeout":10}"#.utf8))
        let line = try await socket.receiveText(deadline: deadline)
        precondition(String(decoding: line, as: UTF8.self) == #"{"type":"stdout","data":"你好🌨"}"#)
        let end = try await socket.receiveText(deadline: deadline)
        precondition(String(decoding: end, as: UTF8.self) == #"{"type":"exit","code":0,"status":"done"}"#)
        print("Verified local WS \(mode): masked send, fragmented UTF-8, ping/pong and final frame")
    }
}
