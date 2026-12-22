import Foundation
import Network
import Security

@main struct ServerProxyTLSCheck {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 4, let root = SecCertificateCreateWithData(nil, try Data(contentsOf: URL(fileURLWithPath: args[3])) as CFData) else { fatalError("Missing fixture root") }
        let request = URLRequest(url: URL(string:"https://test.invalid/api")!)
        var authenticated = request
        authenticated.setValue("Bearer local-test-token", forHTTPHeaderField:"Authorization")
        for (route, port) in zip([ServerRoute.httpProxy, .socks5], args.dropFirst()) {
            let proxy = try ServerProxySettings(host:"127.0.0.1",port:port,username:"proxy-user").tunnel(route:route,password:"proxy-pass")
            ProxyTLSFramer.fixtureRoot = nil
            do {
                _ = try await PlainTextTransport.perform(authenticated, proxy:proxy)
                fatalError("Untrusted certificate accepted.")
            } catch { print("PASS untrusted TLS rejected", route.title) }
            ProxyTLSFramer.fixtureRoot = root
            let response = try await PlainTextTransport.perform(authenticated, proxy:proxy)
            precondition(response.status == 200 && response.body == Data("{\"ok\":true}".utf8))
            print("PASS trusted TLS over explicit tunnel", route.title)
            var wrong = URLRequest(url: URL(string: "https://wrong.invalid/api")!)
            wrong.setValue("Bearer local-test-token", forHTTPHeaderField: "Authorization")
            do {
                _ = try await PlainTextTransport.perform(wrong, proxy: proxy)
                fatalError("Hostname mismatch accepted.")
            } catch { print("PASS TLS hostname mismatch rejected", route.title) }
            var stream = URLRequest(url: URL(string: "https://test.invalid/stream")!)
            stream.setValue("Bearer local-test-token", forHTTPHeaderField: "Authorization")
            let exchange = try await PlainTextTransport.eventStream(stream, proxy: proxy)
            var iterator = exchange.stream.makeAsyncIterator()
            let line = try await iterator.next()
            precondition(exchange.status == 200 && line == "data: hello")
            var file = URLRequest(url: URL(string: "https://test.invalid/file")!)
            file.setValue("Bearer local-test-token", forHTTPHeaderField: "Authorization")
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: destination) }
            let code = try await PlainTextTransport.download(file, allowedStatuses: [206], to: destination, proxy: proxy)
            let data = try Data(contentsOf: destination)
            precondition(code == 206 && data == Data("abc".utf8))
            print("PASS TLS SSE/range", route.title)
        }
    }
}
