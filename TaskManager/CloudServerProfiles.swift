import Foundation
import CryptoKit
import Observation
import Security

/// Device-local transport choice, separate from the synced server route.
enum ServerConnectionSelection: String, CaseIterable, Identifiable {
    case normal, bridge
    var id: String { rawValue }
    var title: String { self == .bridge ? "iCloud Bridge" : "Normal connection" }
    private static let prefix = "taskManager.connectionSelection.v1."
    static func saved(for profile: CloudServerProfile?, defaults: UserDefaults = .standard) -> Self {
        guard let profile else { return .normal }
        return Self(rawValue: defaults.string(forKey: prefix + profile.credentialScope) ?? "") ?? .normal
    }
    func save(for profile: CloudServerProfile, defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.prefix + profile.credentialScope)
    }
}

/// Only connection metadata. Credentials and current device selection are
/// deliberately not representable in the cloud document.
struct CloudServerProfile: Codable, Equatable, Identifiable {
    let address: String
    let route: ServerRoute
    let proxy: ServerProxySettings?
    /// Optional to decode all Build 99–105 profiles. A legacy profile gets
    /// the same deterministic UUID on every device; subsequent explicit
    /// profile moves can preserve the UUID independently of the route scope.
    var serverUUID: UUID? = nil

    var resolvedServerUUID: UUID {
        if let serverUUID { return serverUUID }
        var bytes = Array(SHA256.hash(data: Data(("tm.server.v1." + address).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Persisted UUID is deliberately not part of authentication identity.
    /// Keep this exact legacy shape so no synced or local secrets are orphaned.
    private struct CredentialIdentity: Encodable {
        let address: String
        let route: ServerRoute
        let proxy: ServerProxySettings?
    }

    var id: String { address }
    static let keyPrefix = "saved-server.v1."
    var key: String {
        Self.keyPrefix + SHA256.hash(data: Data(address.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // Credentials are bound to the entire transport identity, not merely
    // a hostname. A changed proxy does not inherit another profile's secret.
    var credentialScope: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = (try? encoder.encode(CredentialIdentity(address: address, route: route, proxy: proxy))) ?? Data()
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.address == rhs.address && lhs.route == rhs.route && lhs.proxy == rhs.proxy
    }

    var adminCredentialKey: String { "admin-auth:" + credentialScope }
    var executorsCredentialKey: String { "executors-auth:" + credentialScope }

    var validated: Self? {
        guard address.utf8.count <= 4096,
              var parts = URLComponents(string: address),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else { return nil }
        parts.scheme = scheme
        parts.host = host.lowercased()
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        guard parts.url?.absoluteString == address else { return nil }
        if route.isProxy {
            guard let proxy, proxy.username.utf8.count <= 1024,
                  (try? proxy.tunnel(route: route, password: "")) != nil else { return nil }
        } else if proxy != nil { return nil }
        if route == .executorLock {
            let path = parts.path.split(separator: "/")
            guard path.count >= 4, path[path.count - 4] == "api", path[path.count - 3] == "proxy",
                  UUID(uuidString: String(path[path.count - 2])) != nil,
                  let port = UInt16(path.last ?? ""), port > 0 else { return nil }
        }
        return self
    }

    static func saved(address: String, book: ServerRouteBook) -> Self? {
        guard let url = URL(string: address) else { return nil }
        let route = book.route(for: url)
        return Self(address: address, route: route, proxy: route.isProxy ? book.proxy(for: url) : nil).validated
    }

    static func decode(_ dictionary: [String: Any]) -> [Self] {
        dictionary.compactMap { key, value in
            guard key.hasPrefix(keyPrefix), let data = value as? Data, data.count <= 16_384,
                  let entry = try? JSONDecoder().decode(Self.self, from: data),
                  let validated = entry.validated, key == validated.key else { return nil }
            return validated
        }.sorted { $0.address.localizedStandardCompare($1.address) == .orderedAscending }
    }

    /// Different routing for an existing URL is a separate explicit choice.
    /// Never silently replace a local transport or attach its saved token to
    /// a remotely supplied proxy.
    static func visibleCloud(_ cloud: [Self], locals: [Self]) -> [Self] {
        cloud.filter { !locals.contains($0) }
    }

    static func missingLocal(_ locals: [Self], cloud: [Self]) -> [Self] {
        locals.filter { local in !cloud.contains(where: { $0.address == local.address }) }
    }

    /// A stale snapshot of the profile may outlive a cloud edit or removal
    /// while the host awaits a route probe or a claimed request. The grant
    /// remains valid only for the exact currently visible UUID and scope.
    static func permitsHostGrant(_ profile: Self, current: [Self], grants: [String: String],
                                 currentAccount: String?, grantAccount: String?) -> Bool {
        guard let currentAccount, currentAccount == grantAccount,
              grants[profile.resolvedServerUUID.uuidString] == profile.credentialScope else { return false }
        return current.contains { $0.resolvedServerUUID == profile.resolvedServerUUID &&
                                  $0.credentialScope == profile.credentialScope }
    }
}

/// This structure is encoded only inside an iCloud Keychain item, never in KVS,
/// standard defaults, logs, or URL parameters.
struct CloudServerCredentialSet: Codable, Equatable {
    var token = ""
    var proxyPassword = ""
    var executorPassword = ""
    var gatewayToken = ""
    // Optional fields preserve the Build 99 wire format: a missing value
    // is not a deletion, while an explicitly empty field is.
    var adminKey: String? = nil
    var executorsAuth: String? = nil

    var hasSecrets: Bool {
        !token.isEmpty || !proxyPassword.isEmpty || !executorPassword.isEmpty || !gatewayToken.isEmpty ||
            !(adminKey ?? "").isEmpty || !(executorsAuth ?? "").isEmpty
    }

    func preservingUnspecifiedPrivileges(from previous: Self?) -> Self {
        var merged = self
        if merged.adminKey == nil { merged.adminKey = previous?.adminKey }
        if merged.executorsAuth == nil { merged.executorsAuth = previous?.executorsAuth }
        return merged
    }

    /// Stable material for a keyed proof inside the encrypted read snapshot.
    /// No credential or unkeyed password digest is published.
    func bridgeSnapshotMaterial(for route: ServerRoute) -> Data? {
        let value = forRoute(route)
        return try? JSONEncoder().encode([value.token, value.proxyPassword,
                                         value.executorPassword, value.gatewayToken])
    }

    func forRoute(_ route: ServerRoute) -> Self {
        Self(token: token, proxyPassword: route.isProxy ? proxyPassword : "",
             executorPassword: route == .executorLock ? executorPassword : "",
             gatewayToken: route == .executorLock ? gatewayToken : "",
             adminKey: adminKey, executorsAuth: executorsAuth)
    }
}

enum SyncedServerCredential {
    private static let service = (Bundle.main.bundleIdentifier ?? "com.taskmanager.ios") + ".icloud-server-credentials.v1"
    private static let sharedService = "com.california3.taskmanager.icloud-server-credentials.v1"

    private static func query(_ profile: CloudServerProfile) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: service,
         kSecAttrAccount: profile.credentialScope,
         kSecAttrSynchronizable: true]
    }

    static func read(_ profile: CloudServerProfile) throws -> CloudServerCredentialSet? {
        if BridgeSharedKeychain.accessGroup != nil {
            if let data = try BridgeSharedKeychain.read(service: sharedService, account: profile.credentialScope) {
                return try JSONDecoder().decode(CloudServerCredentialSet.self, from: data).forRoute(profile.route)
            }
            #if os(macOS)
            // The independent macOS host never searches another app's legacy
            // keychain. Wait for migration on an upgraded Task Manager app.
            return nil
            #endif
        }
        var attributes = query(profile)
        attributes[kSecReturnData] = true
        attributes[kSecMatchLimit] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data,
              let credentials = try? JSONDecoder().decode(CloudServerCredentialSet.self, from: data) else {
            throw Failure.unavailable
        }
        let scoped = credentials.forRoute(profile.route)
        #if !os(macOS)
        if BridgeSharedKeychain.accessGroup != nil {
            // Copy the old synced item into the explicitly shared group after
            // successful retrieval. The legacy item remains intact.
            try BridgeSharedKeychain.write(service: sharedService, account: profile.credentialScope,
                                            data: JSONEncoder().encode(scoped))
        }
        #endif
        return scoped
    }

    static func save(_ credentials: CloudServerCredentialSet, for profile: CloudServerProfile) throws {
        let data = try JSONEncoder().encode(credentials.forRoute(profile.route))
        if BridgeSharedKeychain.accessGroup != nil {
            try BridgeSharedKeychain.write(service: sharedService, account: profile.credentialScope, data: data)
            #if os(macOS)
            return
            #endif
        }
        let attributes = query(profile)
        let status = SecItemUpdate(attributes as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = attributes
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
            let added = SecItemAdd(item as CFDictionary, nil)
            if added == errSecDuplicateItem {
                guard SecItemUpdate(attributes as CFDictionary, [kSecValueData: data] as CFDictionary) == errSecSuccess else {
                    throw Failure.unavailable
                }
            } else if added != errSecSuccess {
                throw Failure.unavailable
            }
        } else if status != errSecSuccess { throw Failure.unavailable }
    }

    enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? { "iCloud Keychain could not access the saved authentication." }
    }
}

@MainActor
@Observable
final class ServerProfileSync {
    private static let enabledKey = "taskManagerCloudServerSync.v1"
    private static let identityKey = "taskManagerCloudServerIdentity.v1"
    private let defaults: UserDefaults
    private let cloud: NSUbiquitousKeyValueStore
    private(set) var enabled: Bool
    private(set) var profiles: [CloudServerProfile] = []
    private(set) var message: String?
    private(set) var credentialMessage: String?
    private var active = false
    private var selectedIdentity: String?

    // A deterministic, non-networked store for simulator-only UI acceptance.
    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    private var mock: [String: Any]? = {
        #if targetEnvironment(macCatalyst)
        guard Bundle.main.bundleIdentifier == "com.california3.taskmanager.catalystqa" else { return nil }
        #endif
        return ProcessInfo.processInfo.environment["TM_UI_CLOUD_PROFILES"] == "1" ? [:] : nil
    }()
    private var mockCredentials: [String: CloudServerCredentialSet] = [:]
    #endif

    init(defaults: UserDefaults = .standard, cloud: NSUbiquitousKeyValueStore = .default) {
        self.defaults = defaults
        self.cloud = cloud
        enabled = defaults.bool(forKey: Self.enabledKey)
        selectedIdentity = defaults.string(forKey: Self.identityKey)
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if mock != nil {
            let autoEnable = ProcessInfo.processInfo.environment["TM_UI_BRIDGE_EXPLICIT_CONNECT_FIXTURE"] == "1"
            enabled = autoEnable
            if autoEnable { selectedIdentity = "fixture-account" }
            let sample = CloudServerProfile(address: autoEnable ? "http://bridge-connect-fixture.invalid:7729" : "http://cloud-fixture.invalid:7729", route: .socks5,
                proxy: ServerProxySettings(host: "proxy-fixture.invalid", port: "1080", username: "fixture-user"))
            mock?[sample.key] = try? JSONEncoder().encode(sample)
            mockCredentials[sample.credentialScope] = .init(token: "fixture-cloud-token", proxyPassword: "fixture-proxy-password")
        }
        #endif
    }

    private var dictionary: [String: Any] {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let mock { return mock }
        #endif
        return cloud.dictionaryRepresentation
    }

    private func write(_ data: Data, key: String) {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if mock != nil { mock?[key] = data; return }
        #endif
        cloud.set(data, forKey: key)
    }

    private func synchronize() -> Bool {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if mock != nil { return true }
        #endif
        return cloud.synchronize()
    }

    /// Keep the opt-in tied to the account present when the user enabled it.
    /// The opaque identity fingerprint stays on this device and is never uploaded.
    private func identity() -> String? {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if mock != nil { return "fixture-account" }
        #endif
        guard let token = FileManager.default.ubiquityIdentityToken,
              let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
        else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Bridge access must be checked on every asynchronous dispatch; it is
    /// never inferred from a previously signed-in account.
    var bridgeAccountIdentity: String? {
        guard enabled, active, let current = identity(), current == selectedIdentity,
              current.count == 64 else { return nil }
        return current
    }

    func bridgeProfile(matching profile: CloudServerProfile) -> CloudServerProfile? {
        guard bridgeAccountIdentity != nil else { return nil }
        return profiles.first { $0.credentialScope == profile.credentialScope &&
            $0.address == profile.address }
    }

    private func checkIdentity() -> Bool {
        guard let actual = identity(), actual == selectedIdentity else {
            setEnabled(false)
            message = "iCloud account changed or is unavailable. Enable sync again after signing in."
            return false
        }
        return true
    }

    func setEnabled(_ value: Bool) {
        if value {
            guard let identity = identity() else {
                message = "Sign in to iCloud and enable iCloud Drive to sync saved servers."
                return
            }
            selectedIdentity = identity
        } else {
            selectedIdentity = nil
        }
        enabled = value
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if mock == nil {
            defaults.set(value, forKey: Self.enabledKey)
            defaults.set(selectedIdentity, forKey: Self.identityKey)
        }
        #else
        defaults.set(value, forKey: Self.enabledKey)
        defaults.set(selectedIdentity, forKey: Self.identityKey)
        #endif
        if value {
            refresh()
        } else {
            profiles = []
            message = nil
            credentialMessage = nil
            active = false
        }
    }

    func refresh() {
        guard enabled, checkIdentity() else { return }
        guard synchronize() else {
            message = "iCloud is unavailable. Your local connections still work."
            profiles = []
            active = false
            return
        }
        active = true
        reconcile()
    }

    func observed(_ notification: Notification) {
        guard enabled else { return }
        let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
        if reason == NSUbiquitousKeyValueStoreAccountChange {
            setEnabled(false)
            message = "iCloud account changed. Enable sync again to use the new account."
            return
        }
        if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
            message = "iCloud storage is full. Local connections are unchanged."
            return
        }
        guard active else { return }
        reconcile()
    }

    private func reconcile() {
        guard active, enabled, checkIdentity() else { return }
        message = nil
        let remote = CloudServerProfile.decode(dictionary)
        profiles = remote
        #if !os(macOS)
        if BridgeSharedKeychain.accessGroup != nil {
            for entry in remote {
                // Read the old item (if needed) and migrate into the approved
                // companion access group; no credential goes into KVS.
                do { _ = try readCredentials(entry) }
                catch { credentialMessage = "Some saved credentials are still waiting for secure iCloud synchronization." }
            }
        }
        #endif
        var saved = (try? JSONDecoder().decode([String].self,
                     from: defaults.data(forKey: "taskManagerProfiles") ?? Data())) ?? []
        if let current = defaults.string(forKey: "taskManagerServer"), !current.isEmpty, !saved.contains(current) {
            saved.append(current)
        }
        guard let book = try? ServerRouteBook.load(defaults: defaults) else {
            message = "Saved routes could not be read. No configuration was uploaded."
            return
        }
        let locals = saved.compactMap { CloudServerProfile.saved(address: $0, book: book) }
        for entry in locals {
            if remote.contains(entry) { migrateNewPrivilegeFields(entry) }
        }
        for entry in CloudServerProfile.missingLocal(locals, cloud: remote) {
            // A known cloud profile can still be awaiting its Keychain item.
            // Do not race a delayed download by uploading local old passwords.
            // Seed only genuinely new cloud profiles; a successful connection
            // later publishes refreshed authentication for a known profile.
            migrateLocalCredentials(entry)
            put(entry)
        }
        profiles = CloudServerProfile.decode(dictionary)
        if message == nil && profiles.isEmpty { message = "Waiting for saved servers." }
    }

    /// Only a successful user-initiated connection updates an existing
    /// cloud value. Import itself never connects or modifies local routes.
    func publish(_ profile: CloudServerProfile, credentials: CloudServerCredentialSet) {
        guard enabled, active, checkIdentity(), var checked = profile.validated else { return }
        if let existing = CloudServerProfile.decode(dictionary).first(where: { $0.address == checked.address }) {
            checked.serverUUID = existing.resolvedServerUUID
        } else {
            checked.serverUUID = checked.resolvedServerUUID
        }
        // Store credentials first; metadata may arrive before Keychain on
        // another device, but no secrets are ever written to the cloud document.
        do {
            let previous = try readCredentials(checked)
            try writeCredentials(credentials.preservingUnspecifiedPrivileges(from: previous).forRoute(checked.route), profile: checked)
            credentialMessage = nil
        } catch { credentialMessage = error.localizedDescription }
        put(checked)
        profiles = CloudServerProfile.decode(dictionary)
        if !synchronize() { message = "iCloud is unavailable. The connection was saved locally." }
    }

    func credentials(for profile: CloudServerProfile) -> CloudServerCredentialSet? {
        guard enabled, active, checkIdentity(), let checked = profile.validated else { return nil }
        do { return try readCredentials(checked) }
        catch { credentialMessage = error.localizedDescription; return nil }
    }

    private func readCredentials(_ profile: CloudServerProfile) throws -> CloudServerCredentialSet? {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if mock != nil { return mockCredentials[profile.credentialScope] }
        #endif
        return try SyncedServerCredential.read(profile)
    }

    private func writeCredentials(_ credentials: CloudServerCredentialSet, profile: CloudServerProfile) throws {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if mock != nil { mockCredentials[profile.credentialScope] = credentials; return }
        #endif
        try SyncedServerCredential.save(credentials, for: profile)
    }

    private func migrateNewPrivilegeFields(_ profile: CloudServerProfile) {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if mock != nil { return }
        #endif
        do {
            guard var old = try readCredentials(profile) else { return }
            let previous = old
            if old.adminKey == nil {
                let key = try ServerCredential.read(profile.adminCredentialKey)
                if !key.isEmpty { old.adminKey = key }
            }
            if old.executorsAuth == nil {
                let password = try ServerCredential.read(profile.executorsCredentialKey)
                if !password.isEmpty { old.executorsAuth = password }
            }
            if old != previous { try writeCredentials(old, profile: profile) }
        } catch { credentialMessage = "Some locally saved credentials couldn’t be synced through iCloud Keychain." }
    }

    private func migrateLocalCredentials(_ profile: CloudServerProfile) {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if mock != nil { return }
        #endif
        do {
            guard try readCredentials(profile) == nil else { return }
            let address = profile.address
            let bundle = try CloudServerCredentialSet(
                token: ServerCredential.read(address),
                proxyPassword: profile.route.isProxy ? ServerCredential.read("proxy:" + address) : "",
                executorPassword: profile.route == .executorLock ? ServerCredential.read("executor-lock:" + address) : "",
                gatewayToken: profile.route == .executorLock ? ServerCredential.read("executor-gateway:" + address) : "",
                adminKey: ServerCredential.read(profile.adminCredentialKey),
                executorsAuth: ServerCredential.read(profile.executorsCredentialKey))
            if bundle.hasSecrets { try writeCredentials(bundle, profile: profile) }
        } catch { credentialMessage = "Some locally saved credentials couldn’t be synced through iCloud Keychain." }
    }

    private func put(_ input: CloudServerProfile) {
        var entry = input
        if entry.serverUUID == nil { entry.serverUUID = entry.resolvedServerUUID }
        // Bound keys and data well below the platform quota. Never evict
        // existing profiles or truncate their route data.
        let values = dictionary
        let otherBytes = values.filter { $0.key.hasPrefix(CloudServerProfile.keyPrefix) && $0.key != entry.key }
            .values.reduce(0) { $0 + (($1 as? Data)?.count ?? 0) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entry), data.count <= 16_384,
              otherBytes + data.count < 768 * 1024,
              values[entry.key] != nil || values.keys.filter({ $0.hasPrefix(CloudServerProfile.keyPrefix) }).count < 100 else {
            message = "iCloud saved-server limit reached. Local connections are unchanged."
            return
        }
        if values[entry.key] as? Data != data {
            write(data, key: entry.key)
        }
    }
}
