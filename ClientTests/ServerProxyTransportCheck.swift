import Foundation
import Network

@main struct ServerProxyTransportCheck {
    static func request(_ path: String) -> URLRequest {
        var req = URLRequest(url: URL(string: "http://test.invalid" + path)!)
        req.setValue("Bearer local-test-token", forHTTPHeaderField: "Authorization")
        return req
    }
    static func main() async throws {
        let args = CommandLine.arguments
        let auth = args.contains("--auth")
        for (route, port) in zip([ServerRoute.httpProxy, .socks5], args.dropFirst()) {
            let proxy = try ServerProxySettings(host:"127.0.0.1", port: port, username: auth ? "proxy-user" : "").tunnel(route: route, password: auth ? "proxy-pass" : "")
            let response = try await PlainTextTransport.perform(request("/api"), proxy: proxy)
            precondition(response.status == 200 && String(data: response.body, encoding: .utf8) == "{\"ok\":true}")
            let exchange = try await PlainTextTransport.eventStream(request("/stream"), proxy: proxy)
            var iterator = exchange.stream.makeAsyncIterator()
            let line = try await iterator.next()
            precondition(exchange.status == 200 && line == "data: hello")
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            let code = try await PlainTextTransport.download(request("/file"), allowedStatuses: [206], to: file, proxy: proxy)
            let data = try Data(contentsOf: file)
            precondition(code == 206 && data == Data("abc".utf8))
            print("PASS", route.title, "HTTP API, SSE, ranged download")
        }
    }
}
