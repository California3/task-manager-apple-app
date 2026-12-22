import Foundation
import Observation
#if canImport(TailscaleKit)
import TailscaleKit
import Network
#endif

@MainActor @Observable final class EmbeddedTailnetController {
    enum Phase: Equatable {
        case disconnected, starting, needsLogin(URL), approval, ready, failed
    }

    var phase: Phase = .disconnected
    private var poll: Task<Void, Never>?
    private var start: Task<Void, Never>?
    private var generation = UUID()
    private var closing = false
    #if canImport(TailscaleKit)
    private var node: TailscaleNode?
    #endif

    var isAvailable: Bool {
        #if canImport(TailscaleKit)
        if #available(iOS 18.0, *) { return true }
        #endif
        return false
    }

    func connect() {
        #if canImport(TailscaleKit)
        guard isAvailable, !closing else { return }
        if node != nil {
            resumeStatusPolling()
            return
        }
        do {
            var directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
                .appendingPathComponent("EmbeddedTailnet", isDirectory: true)
            var control = kDefaultControlURL
            var ephemeral = false
            #if DEBUG && targetEnvironment(simulator)
            if let configured = ProcessInfo.processInfo.environment["TM_TAILNET_LOCAL_TEST_CONTROL"],
               let local = URL(string: configured), local.scheme == "http", local.host == "127.0.0.1",
               local.port != nil, local.user == nil, local.password == nil, local.path.isEmpty {
                control = configured
                directory = directory.appendingPathComponent("SimulatorFixtures", isDirectory: true)
                ephemeral = true
            }
            #endif
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                       attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var resource = URLResourceValues()
            resource.isExcludedFromBackup = true
            try directory.setResourceValues(resource)
            #if os(macOS)
            let hostName = "task-manager-bridge"
            #else
            let hostName = "task-manager"
            #endif
            let created = try TailscaleNode(config: TailscaleKit.Configuration(
                hostName: hostName, path: directory.path, authKey: nil, controlURL: control, ephemeral: ephemeral
            ), logger: nil)
            node = created
            let id = UUID()
            generation = id
            phase = .starting
            start = Task { [weak self] in
                do { try await created.up() }
                catch {
                    guard let self, self.generation == id, !Task.isCancelled else { return }
                    self.poll?.cancel()
                    self.phase = .failed
                }
            }
            resumeStatusPolling()
        } catch { phase = .failed }
        #endif
    }

    func pauseStatusPolling() {
        poll?.cancel()
        poll = nil
    }

    func resumeStatusPolling() {
        #if canImport(TailscaleKit)
        guard let node, !closing else { return }
        poll?.cancel()
        let id = generation
        poll = Task { [weak self] in
            var passes = 0
            while !Task.isCancelled, passes < 90 {
                passes += 1
                do {
                    let status = try JSONDecoder().decode(TailnetStatus.self, from: await node.statusJSON())
                    guard let self, self.generation == id, !Task.isCancelled else { return }
                    switch status.BackendState {
                    case "Running": self.phase = .ready; return
                    case "NeedsMachineAuth": self.phase = .approval
                    case "NeedsLogin":
                        if let url = status.browserLoginURL { self.phase = .needsLogin(url) }
                        else { self.phase = .starting }
                    case "Stopped": self.phase = .disconnected; return
                    default: self.phase = .starting
                    }
                } catch {
                    guard let self, self.generation == id, !Task.isCancelled else { return }
                    self.phase = .failed
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, self.generation == id, !Task.isCancelled else { return }
            if case .needsLogin = self.phase { return }
            if self.phase != .approval { self.phase = .failed }
        }
        #endif
    }

    func disconnect() async {
        generation = UUID()
        pauseStatusPolling()
        start?.cancel()
        start = nil
        phase = .disconnected
        #if canImport(TailscaleKit)
        guard let old = node else { return }
        closing = true
        node = nil
        defer { closing = false }
        try? await old.close()
        #endif
    }

    func client(for url: URL, token: String) async throws -> TaskManagerAPI {
        #if canImport(TailscaleKit)
        guard isAvailable else { throw ServerRouteError.unavailable }
        guard let node, !closing else { throw ServerRouteError.notReady }
        let id = generation
        let status = try JSONDecoder().decode(TailnetStatus.self, from: await node.statusJSON())
        guard id == generation, !closing, status.BackendState == "Running" else { throw ServerRouteError.notReady }
        let endpoint = try await node.loopback()
        guard id == generation, !closing, let host = endpoint.ip, host == "127.0.0.1" || host == "::1",
              let value = endpoint.port, let raw = UInt16(exactly: value), raw > 0,
              let port = NWEndpoint.Port(rawValue: raw), !endpoint.proxyCredential.isEmpty
        else { throw ServerRouteError.proxyUnavailable }
        let tunnel = ServerProxyTunnel(kind: .socks5, host: host, port: port, username: "tsnet", password: endpoint.proxyCredential)
        return TaskManagerAPI(baseURL: url, token: token, appScopedProxy: tunnel)
        #else
        throw ServerRouteError.unavailable
        #endif
    }
}
