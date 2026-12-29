import Foundation

@main struct CloudServerProfilesCheck {
    static func main() throws {
        let direct = CloudServerProfile(address: "https://example.test/tm", route: .direct, proxy: nil)
        let proxy = ServerProxySettings(host: "proxy.example.test", port: "1080", username: "test-user")
        let variant = CloudServerProfile(address: direct.address, route: .socks5, proxy: proxy)
        precondition(direct.credentialScope != variant.credentialScope)
        precondition(direct.key == variant.key)
        precondition(direct.resolvedServerUUID == variant.resolvedServerUUID)
        var identified = direct
        identified.serverUUID = UUID()
        precondition(identified.credentialScope == direct.credentialScope)
        precondition(identified.resolvedServerUUID == identified.serverUUID)
        let identifiedBytes = try JSONEncoder().encode(identified)
        let decodedIdentity = try JSONDecoder().decode(CloudServerProfile.self, from: identifiedBytes)
        precondition(decodedIdentity.serverUUID == identified.serverUUID)
        let testSuite = "tm.explicit.selection." + UUID().uuidString
        let defaults = UserDefaults(suiteName: testSuite)!
        defer { defaults.removePersistentDomain(forName: testSuite) }
        defaults.set(true, forKey: "taskManager.bridgeFallback.v1." + direct.resolvedServerUUID.uuidString)
        precondition(ServerConnectionSelection.saved(for: direct, defaults: defaults) == .normal)
        ServerConnectionSelection.bridge.save(for: direct, defaults: defaults)
        precondition(ServerConnectionSelection.saved(for: direct, defaults: UserDefaults(suiteName: testSuite)!) == .bridge)
        precondition(ServerConnectionSelection.saved(for: variant, defaults: defaults) == .normal)
        precondition(ServerConnectionSelection.saved(for: nil, defaults: defaults) == .normal)
        ServerConnectionSelection.normal.save(for: direct, defaults: defaults)
        precondition(ServerConnectionSelection.saved(for: direct, defaults: defaults) == .normal)
        print("PASS explicit selection persists locally, ignores legacy fallback grant and isolates transport fingerprints")
        let grants = [direct.resolvedServerUUID.uuidString: direct.credentialScope]
        precondition(CloudServerProfile.permitsHostGrant(direct, current: [direct], grants: grants,
                                                        currentAccount: "fixture", grantAccount: "fixture"))
        precondition(!CloudServerProfile.permitsHostGrant(direct, current: [variant], grants: grants,
                                                         currentAccount: "fixture", grantAccount: "fixture"))
        precondition(!CloudServerProfile.permitsHostGrant(direct, current: [identified], grants: grants,
                                                         currentAccount: "fixture", grantAccount: "fixture"))
        precondition(!CloudServerProfile.permitsHostGrant(direct, current: [], grants: grants,
                                                         currentAccount: "fixture", grantAccount: "fixture"))
        precondition(!CloudServerProfile.permitsHostGrant(direct, current: [direct], grants: grants,
                                                         currentAccount: "new-account", grantAccount: "fixture"))

        let sample = CloudServerCredentialSet(token: "token-sentinel", proxyPassword: "proxy-sentinel",
                                              executorPassword: "lock-sentinel", gatewayToken: "gateway-sentinel")
        precondition(sample.forRoute(.direct) == CloudServerCredentialSet(token: "token-sentinel"))
        precondition(sample.forRoute(.executorLock).proxyPassword.isEmpty)
        precondition(sample.forRoute(.socks5).executorPassword.isEmpty)
        let older = try JSONDecoder().decode(CloudServerCredentialSet.self,
            from: Data(#"{"token":"old-token","proxyPassword":"","executorPassword":"","gatewayToken":""}"#.utf8))
        precondition(older.adminKey == nil && older.executorsAuth == nil && older.token == "old-token")
        let newer = CloudServerCredentialSet(token:"old-token", adminKey:"admin-fixture", executorsAuth:"executors-fixture")
        precondition(newer.forRoute(.direct).adminKey == "admin-fixture")
        precondition(older.preservingUnspecifiedPrivileges(from: newer).adminKey == "admin-fixture")
        precondition(CloudServerCredentialSet(adminKey: "").preservingUnspecifiedPrivileges(from: newer).adminKey == "")
        precondition(newer.forRoute(.direct).executorsAuth == "executors-fixture")
        precondition(direct.adminCredentialKey != variant.adminCredentialKey)
        precondition(direct.adminCredentialKey != direct.executorsCredentialKey)
        let executor = CloudServerProfile(address: "http://example.test/api/proxy/12345678-1234-4321-8765-123456789abc/7729", route: .executorLock, proxy: nil)
        let tailscale = CloudServerProfile(address: "http://100.64.0.12:7729", route: .tailscale, proxy: nil)
        for item in [direct, variant, executor, tailscale] {
            precondition(item.validated == item)
            let data = try JSONEncoder().encode(item)
            let decoded = CloudServerProfile.decode([item.key: data])
            precondition(decoded == [item])
            let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            precondition(Set(json.keys).isSubset(of: ["address", "route", "proxy"]))
            if let metadata = json["proxy"] as? [String: Any] {
                precondition(Set(metadata.keys) == ["host", "port", "username"])
            }
            precondition(CloudServerProfile.decode(["saved-server.v1.bad-key": data]).isEmpty)
        }
        precondition(CloudServerProfile.visibleCloud([direct, executor], locals: [direct]) == [executor])
        precondition(CloudServerProfile.visibleCloud([variant], locals: [direct]) == [variant])
        precondition(CloudServerProfile.missingLocal([direct, tailscale], cloud: [variant]) == [tailscale])
        let invalid = [
            CloudServerProfile(address: "https://user:pass@example.test", route: .direct, proxy: nil),
            CloudServerProfile(address: "https://example.test?secret=token", route: .direct, proxy: nil),
            CloudServerProfile(address: "https://example.test", route: .socks5, proxy: nil),
            CloudServerProfile(address: "https://example.test", route: .executorLock, proxy: nil),
            CloudServerProfile(address: "https://example.test", route: .direct, proxy: proxy),
            CloudServerProfile(address: "https://example.test", route: .socks5, proxy: .init(host: "x@y", port: "0", username: ""))
        ]
        for item in invalid { precondition(item.validated == nil) }
        var book = try ServerRouteBook(data: nil)
        book.save(.socks5, for: URL(string: direct.address)!, proxy: proxy)
        precondition(CloudServerProfile.saved(address: direct.address, book: book) == variant)
        print("PASS cloud profile validation, credential-free schema, isolated routing variants and merge policy")
    }
}
