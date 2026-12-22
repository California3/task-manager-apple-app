import Foundation
import Network

/// Pass a reachable synthetic origin plus a deliberately non-listening
/// proxy port. Direct must succeed, both pinned proxy routes must fail.
@main struct ProxyNoDirectFallbackCheck {
    static func main() async throws {
        guard CommandLine.arguments.count == 3,
              let origin = URL(string: CommandLine.arguments[1]) else {
            fatalError("Usage: ProxyNoDirectFallbackCheck http://test-origin:port/ unused-proxy-port")
        }
        let direct = try await PlainTextTransport.perform(URLRequest(url: origin))
        precondition(direct.status == 200, "The origin must be independently reachable.")
        var bypassed = [String]()
        for route in [ServerRoute.httpProxy, .socks5] {
            let proxy = try ServerProxySettings(host: "127.0.0.1", port: CommandLine.arguments[2], username: "")
                .tunnel(route: route, password: "")
            do {
                _ = try await PlainTextTransport.perform(URLRequest(url: origin), proxy: proxy)
                bypassed.append(route.title)
            } catch {
                print("PASS no direct fallback:", route.title)
            }
        }
        precondition(bypassed.isEmpty, "Direct connection bypassed configured proxy: " + bypassed.joined(separator: ", "))
    }
}
