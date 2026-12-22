import Foundation
import Network

@main struct ServerRouteCheck {
    static func main() async throws {
        let server = URL(string: "https://example.test/task-manager")!
        let other = URL(string: "http://other.test:7729")!
        var book = try ServerRouteBook(data: nil)
        precondition(book.route(for: server) == .direct)
        let proxy = ServerProxySettings(host: "proxy.example.test", port: "8080", username: "test-user")
        for kind in [ServerRoute.httpProxy, .socks5] {
            let config = try proxy.configuration(route: kind, password: "test-password")
            precondition(!config.allowFailover)
            book.save(kind, for: server, proxy: proxy)
            let decoded = try ServerRouteBook(data: book.encoded())
            precondition(decoded.route(for: server) == kind)
            precondition(decoded.proxy(for: server) == proxy && decoded.proxy(for: other) == nil)
            precondition(decoded.route(for: other) == .direct)
            let encoded = try book.encoded()
            precondition(!String(data: encoded, encoding: .utf8)!.contains("test-password"))
            var directCalls = 0
            do {
                let _: Int = try await PinnedServerClientSelection.make(route: kind) {
                    directCalls += 1; return 0
                } tailscale: {
                    preconditionFailure("unexpected tailnet")
                } proxy: {
                    throw ServerRouteError.proxyUnavailable
                }
                preconditionFailure("failed route must not fall back")
            } catch ServerRouteError.proxyUnavailable {}
            precondition(directCalls == 0)
        }
        for (host, port) in [("", "80"), ("http://proxy.test", "80"), ("host:99", "80"), ("a/b", "80"), ("proxy", "0"), ("proxy", "65536")] {
            do {
                _ = try ServerProxySettings(host: host, port: port, username: "").configuration(route: .socks5, password: "")
                preconditionFailure("invalid proxy accepted")
            } catch ServerRouteError.invalidProxy {}
        }
        _ = try ServerProxySettings(host: "[::1]", port: "1080", username: "").configuration(route: .socks5, password: "")
        book.save(.executorLock, for: server)
        let executorBook = try ServerRouteBook(data: book.encoded())
        precondition(executorBook.route(for: server) == .executorLock && executorBook.proxy(for: server) == nil)
        let onlyExecutor: Int = try await PinnedServerClientSelection.make(route: .executorLock) {
            preconditionFailure("no direct fallback")
        } tailscale: {
            preconditionFailure("no Tailscale fallback")
        } proxy: {
            preconditionFailure("no forward proxy fallback")
        } executorLock: {
            return 42
        }
        precondition(onlyExecutor == 42)
        let old = try ServerRouteBook(data: Data("{\"https://example.test/task-manager\":\"tailscale\"}".utf8))
        precondition(old.route(for: server) == .tailscale)
        print("PASS route persistence, validation, credential exclusion and fail-closed selection")
    }
}
