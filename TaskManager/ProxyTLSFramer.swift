import Foundation
#if canImport(Network) && canImport(Security)
import Network
import Security

/// A TLS connection over a proxy-owned tunnel. The outer TCP endpoint is
/// the proxy, never the Task Manager origin. After CONNECT succeeds, TLS
/// runs above the framer with the original server identity and system trust.
final class ProxyTLSFramer: NWProtocolFramerImplementation {
    static let label = "TaskManager proxy tunnel"
    static let definition = NWProtocolFramer.Definition(implementation: ProxyTLSFramer.self)
    #if TM_PROXY_TLS_FIXTURE
    // Only compiled into the standalone test executable, never the app.
    static var fixtureRoot: SecCertificate?
    #endif
    private final class Config: NSObject {
        let proxy: ServerProxyTunnel
        let host: String
        let port: UInt16
        init(_ proxy: ServerProxyTunnel, _ host: String, _ port: UInt16) {
            self.proxy = proxy; self.host = host; self.port = port
        }
    }
    private enum State {
        case connectResponse, method, authentication, socksHeader, socksLength, socksAddress(Int), ready, failed
    }
    private let config: Config?
    private var state = State.failed
    private var response = Data()

    static func parameters(proxy: ServerProxyTunnel, host: String, port: UInt16) -> NWParameters {
        let parameters = NWParameters.tcp
        let options = NWProtocolFramer.Options(definition: definition)
        options["configuration"] = Config(proxy, host, port)
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        return parameters
    }

    required init(framer: NWProtocolFramer.Instance) {
        config = framer.options["configuration"] as? Config
    }

    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
        guard let config else { fail(framer); return .willMarkReady }
        if config.proxy.kind == .httpProxy {
            state = .connectResponse
            let authority = (config.host.contains(":") ? "[" + config.host + "]" : config.host) + ":" + String(config.port)
            var head = "CONNECT " + authority + " HTTP/1.1\r\nHost: " + authority + "\r\n"
            if !config.proxy.username.isEmpty {
                let value = Data((config.proxy.username + ":" + config.proxy.password).utf8).base64EncodedString()
                head += "Proxy-Authorization: Basic " + value + "\r\n"
            }
            framer.writeOutput(data: Data((head + "\r\n").utf8))
        } else if config.proxy.kind == .socks5 {
            state = .method
            framer.writeOutput(data: Data([5, 1, config.proxy.username.isEmpty ? 0 : 2]))
        } else { fail(framer) }
        return .willMarkReady
    }

    private func fail(_ framer: NWProtocolFramer.Instance) {
        state = .failed
        framer.markFailed(error: .posix(.ECONNREFUSED))
    }

    private func read(_ count: Int, _ framer: NWProtocolFramer.Instance) -> Data? {
        var result: Data?
        _ = framer.parseInput(minimumIncompleteLength: count, maximumLength: count) { buffer, _ in
            guard let buffer, buffer.count >= count else { return 0 }
            result = Data(buffer.prefix(count))
            return count
        }
        return result
    }

    private func socksConnect(_ framer: NWProtocolFramer.Instance, _ config: Config) {
        var message = Data([5, 1, 0])
        if let ipv4 = IPv4Address(config.host) { message.append(1); message.append(ipv4.rawValue) }
        else if let ipv6 = IPv6Address(config.host) { message.append(4); message.append(ipv6.rawValue) }
        else {
            let domain = Data(config.host.utf8)
            guard !domain.isEmpty, domain.count <= 255 else { fail(framer); return }
            message.append(3); message.append(UInt8(domain.count)); message.append(domain)
        }
        message.append(UInt8(config.port >> 8))
        message.append(UInt8(config.port & 255))
        state = .socksHeader
        framer.writeOutput(data: message)
    }

    private func establishTLS(_ framer: NWProtocolFramer.Instance, _ config: Config) {
        let options = NWProtocolTLS.Options()
        let host = config.host
        sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_tls_server_name(options.securityProtocolOptions, host)
        sec_protocol_options_add_tls_application_protocol(options.securityProtocolOptions, "http/1.1")
        sec_protocol_options_set_verify_block(options.securityProtocolOptions, { _, trust, complete in
            let ref = sec_trust_copy_ref(trust).takeRetainedValue()
            // The proxy address is not the identity of the TLS peer.
            let policy = SecPolicyCreateSSL(true, host as CFString)
            guard SecTrustSetPolicies(ref, policy) == errSecSuccess else { complete(false); return }
            #if TM_PROXY_TLS_FIXTURE
            if let root = ProxyTLSFramer.fixtureRoot {
                guard SecTrustSetAnchorCertificates(ref, [root] as CFArray) == errSecSuccess,
                      SecTrustSetAnchorCertificatesOnly(ref, true) == errSecSuccess else { complete(false); return }
            }
            #endif
            complete(SecTrustEvaluateWithError(ref, nil))
        }, .global(qos: .userInitiated))
        do { try framer.prependApplicationProtocol(options: options) }
        catch { fail(framer); return }
        state = .ready
        framer.passThroughInput()
        framer.passThroughOutput()
        framer.markReady()
    }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int {
        guard let config else { fail(framer); return 0 }
        while true {
            switch state {
            case .connectResponse:
                guard let byte = read(1, framer) else { return 1 }
                response.append(byte)
                guard response.count <= 16_384 else { fail(framer); return 0 }
                if response.suffix(4) != Data([13, 10, 13, 10]) { continue }
                guard let first = String(data: response, encoding: .isoLatin1)?.components(separatedBy: "\r\n").first,
                      first.hasPrefix("HTTP/1."),
                      let code = first.split(separator: " ").dropFirst().first.flatMap({ Int($0) }),
                      (200..<300).contains(code) else { fail(framer); return 0 }
                establishTLS(framer, config)
                return 0
            case .method:
                guard let selected = read(2, framer) else { return 2 }
                let method: UInt8 = config.proxy.username.isEmpty ? 0 : 2
                guard selected == Data([5, method]) else { fail(framer); return 0 }
                if method == 2 {
                    let user = Data(config.proxy.username.utf8), password = Data(config.proxy.password.utf8)
                    guard !user.isEmpty, user.count <= 255, password.count <= 255 else { fail(framer); return 0 }
                    state = .authentication
                    framer.writeOutput(data: Data([1, UInt8(user.count)]) + user + Data([UInt8(password.count)]) + password)
                } else { socksConnect(framer, config) }
            case .authentication:
                guard let status = read(2, framer) else { return 2 }
                guard status == Data([1, 0]) else { fail(framer); return 0 }
                socksConnect(framer, config)
            case .socksHeader:
                guard let header = read(4, framer) else { return 4 }
                guard header[0] == 5, header[1] == 0, header[2] == 0 else { fail(framer); return 0 }
                switch header[3] {
                case 1: state = .socksAddress(6)
                case 4: state = .socksAddress(18)
                case 3: state = .socksLength
                default: fail(framer); return 0
                }
            case .socksLength:
                guard let length = read(1, framer) else { return 1 }
                state = .socksAddress(Int(length[0]) + 2)
            case .socksAddress(let count):
                guard read(count, framer) != nil else { return count }
                establishTLS(framer, config)
                return 0
            case .ready, .failed: return 0
            }
        }
    }

    func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message,
                      messageLength: Int, isComplete: Bool) {
        guard case .ready = state else { fail(framer); return }
        do { try framer.writeOutputNoCopy(length: messageLength) }
        catch { fail(framer) }
    }
    func wakeup(framer: NWProtocolFramer.Instance) {}
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}
}
#endif
