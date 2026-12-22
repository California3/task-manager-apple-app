import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class SettingsUpdateInterceptor: URLProtocol {
    static var callbacks: [(URLRequest) -> (Int, String)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        precondition(!Self.callbacks.isEmpty, "Unrecognized request")
        let (code, json) = Self.callbacks.removeFirst()(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
private enum NativeSettingsUpdatesRequests {
    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SettingsUpdateInterceptor.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let root = try TaskManagerAPI.serverURL("https://example.invalid/work/")
        let api = TaskManagerAPI(baseURL: root, token: "fixture-tab", transport: transport)
        func expect(_ method: String, _ path: String, sessionToken: Bool = false, scheme: String = "https", _ json: String) {
            SettingsUpdateInterceptor.callbacks.append { req in
                precondition(req.httpMethod == method)
                precondition(req.url?.scheme == scheme)
                precondition(req.url?.path == "/work/api/" + path)
                precondition(req.value(forHTTPHeaderField: "X-Settings-Token") == (sessionToken ? "fixture-settings" : nil))
                return (200, json)
            }
        }
        expect("POST", "settings/unlock", #"{"token":"fixture-settings"}"#)
        let elevated = api.withPrivilegedCredentials(.init(adminKey: "fixture-admin-key", executorsPassword: "fixture-executor"))
        let adminToken = try await elevated.automaticSettingsToken()
        precondition(adminToken == "fixture-settings")
        let again = try await elevated.automaticSettingsToken()
        precondition(again == adminToken)
        let missing = try await api.automaticSettingsToken()
        precondition(missing == nil)
        let settingsToken = adminToken!

        expect("GET", "settings/lock", #"{"locked":true,"pid":42,"boot_time":12.5,"default_in_use":false}"#)
        let lock = try await api.nativeWorkspaceSettingsLock()
        precondition(lock.locked && lock.pid == 42 && lock.defaultInUse == false)
        let wire = #"""
        {"items":[
          {"name":"TM_WIKI_INJECT_MAX_PAGES","group":"Wiki","type":"int","default":"5","value":"8","source":"env","set":true},
          {"name":"TM_WIKI_INJECT","group":"Wiki","type":"bool","default":true,"value":"1","source":"default","set":false},
          {"name":"TM_GITHUB_TOKEN","group":"Updates","type":"str","default":"must-hide-default","value":"must-hide","source":"file","set":true},
          {"name":"TM_BASE_URL","group":"Server","type":"str","default":"","value":"https://user:pw@example.invalid","source":"file","set":true},
          {"name":"TM_PORT","group":"Server","type":"int","default":7729,"value":8877,"source":"file","set":true}
        ]}
        """#
        expect("GET", "settings", sessionToken: true, wire)
        let snapshot = try await api.nativeSettingsSnapshot(token: settingsToken)
        let schema = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.id, $0) })
        let field = schema["TM_WIKI_INJECT_MAX_PAGES"]!
        precondition(field.effectiveValue == "8" && field.source == "env")
        precondition(field.accepts("4") && field.accepts("") && !field.accepts("rubbish"))
        precondition(schema["TM_WIKI_INJECT"]?.effectiveValue == "1")
        precondition(schema["TM_PORT"]?.effectiveValue == "8877")
        for name in ["TM_GITHUB_TOKEN", "TM_BASE_URL"] {
            precondition(schema[name]?.isSensitive == true)
            precondition(schema[name]?.value == nil && schema[name]?.defaultValue == nil)
            do {
                try await api.saveNativeWorkspaceSettings([name: "blocked"], token: settingsToken, configuration: schema)
                preconditionFailure("Sensitive setting escaped")
            } catch TaskManagerAPI.Failure.invalidResponse {}
        }
        SettingsUpdateInterceptor.callbacks.append { req in
            precondition(req.httpMethod == "PUT" && req.url?.path == "/work/api/settings")
            precondition(req.value(forHTTPHeaderField: "X-Settings-Token") == settingsToken)
            precondition(req.value(forHTTPHeaderField: "Cache-Control") == "no-store")
            var bytes = req.httpBody ?? Data()
            if bytes.isEmpty, let stream = req.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count > 0 else { break }
                    bytes.append(contentsOf: buffer.prefix(count))
                }
            }
            let body = try! JSONDecoder().decode([String: [String: String]].self, from: bytes)
            precondition(body == ["settings": ["TM_WIKI_INJECT_MAX_PAGES": "4"]])
            return (200, #"{"ok":true}"#)
        }
        try await api.saveNativeWorkspaceSettings(["TM_WIKI_INJECT_MAX_PAGES": "4"], token: settingsToken, configuration: schema)
        let httpRoot = try TaskManagerAPI.serverURL("http://example.invalid:7729/work/")
        let http = TaskManagerAPI(baseURL: httpRoot, token: "fixture-tab", transport: transport)
        expect("POST", "settings/unlock", scheme: "http", #"{"token":"fixture-settings"}"#)
        let httpToken = try await http.nativeSettingsUnlock("fixture-admin-key")
        expect("GET", "settings", sessionToken: true, scheme: "http", wire)
        _ = try await http.nativeSettingsSnapshot(token: httpToken)
        expect("PUT", "settings", sessionToken: true, scheme: "http", #"{"ok":true}"#)
        try await http.saveNativeWorkspaceSettings(["TM_WIKI_INJECT_MAX_PAGES": "4"], token: httpToken, configuration: schema)
        expect("GET", "update/status", #"{"current_version":"v1","remote_version":"v2","client_enabled":true,"staged":{"version":"v2","release_info":{"items":[{"raw_subject":"Fix"}, "New"]}}}"#)
        let status = try await api.nativeUpdateStatus()
        precondition(status.currentVersion == "v1" && status.staged?.releaseInfo?.items?.map(\.text) == ["Fix", "New"])
        expect("POST", "update/check", #"{"ok":true,"triggered":true}"#)
        try await api.checkNativeUpdates()
        expect("POST", "update/check", #"{"ok":false,"triggered":false}"#)
        do {
            try await api.checkNativeUpdates()
            preconditionFailure("Negative check receipt was accepted")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        precondition(SettingsUpdateInterceptor.callbacks.isEmpty)
        print("PASS native settings allowlist, dedicated admin token, update status and explicit check receipt")
    }
}
