import Foundation
import CloudKit
import Network
import CryptoKit
import Security
import OSLog

// A fence rejection happens before reserving or dispatching the NEW request.
// Do not report the new message as ambiguous merely because the previous one is.
extension BridgeJournalError: TaskManagerAPI.DefinitelyNotDispatched {
    var definitelyNotDispatched: Bool {
        if case .unresolved = self { return true }
        return false
    }
}

extension BridgeClientIssue: TaskManagerAPI.DefinitelyNotDispatched {
    var definitelyNotDispatched: Bool {
        // No Bridge is selected only during preparation, not receipt polling.
        if case .noBridge = self { return true }
        return false
    }
}

enum BridgeRoutingError: LocalizedError {
    case unsupported, accountChanged, unavailable, bridgeUnavailable
    var errorDescription: String? {
        switch self {
        case .unsupported: "This operation requires the normal server connection."
        case .accountChanged: "iCloud account changed. Re-enable saved server synchronization."
        case .unavailable: "Neither the configured server route nor an enabled iCloud Bridge is available."
        case .bridgeUnavailable: "The selected iCloud Bridge is unavailable. Check the Bridge or manually choose the normal connection."
        }
    }
}

/// Accept only the designated native API call forms. The bridge reconstructs
/// the request on the Mac; it never trusts arbitrary client URL/headers.
enum BridgeCallMapping {
    static func operation(_ call: TaskManagerAPI.ResourceCall) -> (BridgeOperation, BridgePayload)? {
        guard call.includeToken, call.headers.isEmpty,
              call.contentType == nil || call.contentType == "application/json" else { return nil }
        let query = call.query.compactMap { item in item.value.map { BridgeQueryValue(name: item.name, value: $0) } }
        guard query.count == call.query.count else { return nil }
        let method = call.httpMethod.uppercased()
        if method == "GET" {
            guard call.body == nil else { return nil }
            if call.segments == ["api", "health"] && call.query.isEmpty && !call.rawText { return (.health, .init()) }
            guard let mapped = BridgeNativeRead.match(segments: call.segments, query: query),
                  call.rawText == (mapped.resource == .filePreview) else { return nil }
            return (.nativeRead, .init(nativeRead: mapped))
        }
        guard !call.rawText else { return nil }
        if method == "POST", call.query.isEmpty, call.segments.count == 5,
           call.segments[0...2] == ["api","mails","accounts"], call.segments[4] == "message",
           let body = call.body,
           let values = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
           Set(values.keys).isSubset(of: ["message_id", "changekey"]),
           let message = values["message_id"] as? String {
            let mail = BridgeMailMessageRequest(account: call.segments[3], messageID: message,
                                                changeKey: values["changekey"] as? String)
            return mail.validated ? (.mailMessage, .init(mail: mail)) : nil
        }
        if method == "POST", call.query.isEmpty, call.segments.count == 5,
           call.segments[0...1] == ["api", "claudes"], call.segments[3...4] == ["sdk", "message"],
           let body = call.body,
           let fields = try? JSONDecoder().decode([String: String].self, from: body),
           fields.count == 1, let text = fields["text"] {
            let payload = BridgePayload(sessionID: call.segments[2], text: text)
            return payload.valid(for: .sendMessage) ? (.sendMessage, payload) : nil
        }
        guard let mutation = BridgeNativeMutation.match(method: method, segments: call.segments, query: query, body: call.body) else { return nil }
        return (.nativeMutation, .init(nativeMutation: mutation))
    }

    static func attachment(_ call: TaskManagerAPI.DownloadCall) -> BridgeAttachmentRequest? {
        guard call.destination.isFileURL, call.segments.count == 4, call.segments[0] == "api" else { return nil }
        let result: BridgeAttachmentRequest
        if call.segments[1] == "claudes", call.segments[3] == "file",
           call.method == "GET", call.body == nil, call.headers.isEmpty, call.allowedStatuses == [200],
           call.query.count == 1, call.query[0].name == "path", let path = call.query[0].value {
            result = .init(source: .workspace, id: call.segments[2], workspacePath: path)
        } else if call.segments[1] == "files", call.segments[3] == "download",
                  call.method == "GET", call.body == nil, call.query.isEmpty {
            if call.headers.isEmpty && call.allowedStatuses == [200] {
                result = .init(source: .global, id: call.segments[2])
            } else if call.headers.count == 1, call.headers["Range"] == "bytes=0-1048576", call.allowedStatuses == [200,206] {
                result = .init(source: .global, id: call.segments[2], preview: true)
            } else { return nil }
        } else { return nil }
        return result.validated ? result : nil
    }

    static func mailAttachment(_ call: TaskManagerAPI.DownloadCall) -> BridgeAttachmentRequest? {
        guard call.destination.isFileURL, call.segments.count == 5,
              call.segments[0...2] == ["api","mails","accounts"], call.segments[4] == "attachment",
              call.method == "POST", call.query.isEmpty, call.headers.isEmpty, call.allowedStatuses == [200],
              let data = call.body, let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(values.keys).isSubset(of: ["message_id","changekey","attachment_id"]),
              let message = values["message_id"] as? String, let attachment = values["attachment_id"] as? String
        else { return nil }
        let result = BridgeAttachmentRequest(source: .mail, id: call.segments[3],
                     messageID: message, changeKey: values["changekey"] as? String, attachmentID: attachment)
        return result.validated ? result : nil
    }

    static func sessionID(_ call: TaskManagerAPI.ResourceCall) -> String? {
        if let (_, payload) = operation(call), let mutation = payload.nativeMutation { return mutation.fenceID }
        guard call.segments.count >= 3, call.segments[0...1] == ["api", "claudes"],
              !BridgeReadResource.reservedIDs.contains(call.segments[2]) else { return nil }
        return call.segments[2]
    }
}

/// A normal-only connection never calls CloudKit to deliver new requests. Only the local,
/// pre-existing ledger can fence duplicate mutations; independent verified
/// metadata setters retain their existing narrow exception.
struct LegacyBridgeDirectFence {
    let journal: BridgeJournal
    let serverID: UUID

    /// Crossing a different account or server UUID is stricter than a
    /// verified normal metadata update: no outstanding same-session write
    /// is exempted when dispatching another Bridge mutation.
    func checkStrict(_ call: TaskManagerAPI.ResourceCall) async throws {
        guard call.httpMethod.uppercased() != "GET",
              !(BridgeCallMapping.operation(call).map { !$0.0.isMutation } ?? false) else { return }
        try await journal.assertNoUnresolvedMutation(serverID: serverID,
                                                     sessionID: BridgeCallMapping.sessionID(call))
    }

    func check(_ call: TaskManagerAPI.ResourceCall) async throws {
        guard call.httpMethod.uppercased() != "GET",
              !(BridgeCallMapping.operation(call).map { !$0.0.isMutation } ?? false) else { return }
        let sid = BridgeCallMapping.sessionID(call)
        do { try await journal.assertNoUnresolvedMutation(serverID: serverID, sessionID: sid) }
        catch BridgeJournalError.unresolved(let id) {
            guard let setter = BridgeCallMapping.operation(call)?.1.nativeMutation,
                  setter.resource.isIndependentSessionMetadata else { throw BridgeJournalError.unresolved(id) }
            if setter.resource == .moveGroup {
                guard let body = setter.body,
                      let fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      Set(fields.keys) == ["group_id", "expected_group_id"],
                      fields.values.allSatisfy({ $0 is String || $0 is NSNull }) else { throw BridgeJournalError.unresolved(id) }
            }
            try await journal.assertNoUnresolvedDirectMetadataMutation(serverID: serverID, sessionID: sid, resource: setter.resource)
        }
    }
}

enum BridgeFailureClassifier {
    /// Only transport outages are eligible. Proxy negotiation refusal,
    /// certificate/credential rejection and malformed API responses fail
    /// closed; no fallback can bypass server authorization.
    static func classify(_ error: Error) -> BridgeDirectOutcome {
        if let error = error as? TaskManagerAPI.Failure {
            switch error {
            case .http(401), .http(403), .executorLockMissingPassword, .executorLockPasswordRejected,
                 .executorLockRateLimited, .executorLockNotEnabled: return .authRejected
            default: return .unknown
            }
        }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
                 .timedOut, .dnsLookupFailed, .dataNotAllowed: return .networkUnavailable
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .clientCertificateRejected, .clientCertificateRequired: return .securityRejected
            case .userAuthenticationRequired, .userCancelledAuthentication: return .authRejected
            default: return .unknown
            }
        }
        if let error = error as? NWError {
            switch error {
            case .posix(let code) where [POSIXErrorCode.ENETDOWN, .ENETUNREACH, .EHOSTUNREACH,
                                         .ECONNREFUSED, .ETIMEDOUT, .ECONNRESET].contains(code):
                return .networkUnavailable
            case .dns: return .networkUnavailable
            case .tls: return .securityRejected
            default: return .unknown
            }
        }
        // PlainTextTransport.refused may mean proxy auth failure. Only its
        // explicit network timeout is safe for a READ or a preflight check.
        if let error = error as? PlainTextTransport.Failure {
            switch error {
            case .timedOut: return .networkUnavailable
            default: return .unknown
            }
        }
        return .unknown
    }
}

/// Device-only encrypted presentation cache. Filenames and AES-GCM AAD
/// are HMACs of account, actual credential material, route and exact read key.
/// No payload, token, account or session identifier is stored in plaintext.
struct BridgePresentationDisk {
    private struct Stored: Codable {
        let collected: Date
        let data: Data
        let partial: Bool
    }
    private let directory: URL
    private let secret: SymmetricKey
    private let namespace: String
    private let fm = FileManager.default
    private static let maxBytes = 64 * 1024 * 1024
    private static let maxEntry = 8 * 1024 * 1024
    private static let maxAge: TimeInterval = 540

    init?(identity: String, route: BridgeRouteIdentity, credential: Data?,
          root: URL? = nil, testKey: Data? = nil) {
        guard let credential, !credential.isEmpty,
              let key = testKey ?? Self.deviceKey(),
              let base = root ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        secret = SymmetricKey(data: key)
        var input = Data("TM-bridge-local-cache-v1".utf8)
        input.append(Data(identity.utf8))
        input.append(0)
        input.append(Data(route.serverID.uuidString.utf8))
        input.append(Data(route.credentialScope.utf8))
        input.append(credential)
        namespace = Self.hex(HMAC<SHA256>.authenticationCode(for: input, using: secret))
        directory = base.appendingPathComponent("TaskManagerBridgePresentation-v1", isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { return nil }
    }

    private static func deviceKey() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "TaskManager.BridgePresentation.v1",
            kSecAttrAccount as String: "device-local",
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true
        ]
        func load() -> Data? {
            var lookup = query
            lookup[kSecReturnData as String] = true
            lookup[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
                  let bytes = result as? Data, bytes.count == 32 else { return nil }
            return bytes
        }
        if let key = load() { return key }
        let bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var add = query
        add[kSecValueData as String] = bytes
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecSuccess { return bytes }
        if status == errSecDuplicateItem { return load() }
        return nil // Fail closed while locked or if Keychain is unavailable.
    }

    private static func hex<T: Sequence>(_ bytes: T) -> String where T.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private func file(_ key: Data) -> URL {
        let suffix = Self.hex(HMAC<SHA256>.authenticationCode(for: key, using: secret))
        return directory.appendingPathComponent(namespace + "-" + suffix)
    }

    private func seal<T: Encodable>(_ value: T, at url: URL) {
        guard let bytes = try? JSONEncoder().encode(value),
              let sealed = try? AES.GCM.seal(bytes, using: secret, authenticating: Data(url.lastPathComponent.utf8)),
              let encrypted = sealed.combined else { return }
        do {
            #if os(iOS)
            try encrypted.write(to: url, options: [.atomic, .completeFileProtection])
            #else
            try encrypted.write(to: url, options: .atomic)
            #endif
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch { try? fm.removeItem(at: url) }
    }

    private func open<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let bytes = try? Data(contentsOf: url), bytes.count < Self.maxEntry * 2,
              let sealed = try? AES.GCM.SealedBox(combined: bytes),
              let decoded = try? AES.GCM.open(sealed, using: secret, authenticating: Data(url.lastPathComponent.utf8))
              else { return nil }
        return try? JSONDecoder().decode(type, from: decoded)
    }

    private var marker: URL { file(Data("mutation-cutoff".utf8)) }
    var cutoff: Date { open(Date.self, at: marker) ?? .distantPast }

    func load(_ key: Data, after: Date, age: TimeInterval) -> BridgeReadSnapshot.Entry? {
        let url = file(key)
        guard let value = open(Stored.self, at: url),
              value.data.count <= Self.maxEntry, value.collected >= max(after, cutoff),
              value.collected.timeIntervalSinceNow <= 10,
              Date().timeIntervalSince(value.collected) <= min(age, Self.maxAge) else {
            try? fm.removeItem(at: url)
            return nil
        }
        return .init(key: key, data: value.data, collected: value.collected, partial: value.partial)
    }

    func save(_ entry: BridgeReadSnapshot.Entry) {
        guard entry.data.count <= Self.maxEntry, entry.collected >= cutoff,
              entry.collected.timeIntervalSinceNow <= 10,
              Date().timeIntervalSince(entry.collected) <= Self.maxAge else { return }
        if let old = load(entry.key, after: cutoff, age: Self.maxAge),
           old.collected > entry.collected || (old.partial != true && entry.partial == true) ||
           (old.collected == entry.collected && old.data == entry.data && old.partial == entry.partial) { return }
        seal(Stored(collected: entry.collected, data: entry.data, partial: entry.partial == true), at: file(entry.key))
        prune()
    }

    func clear(after: Date? = nil) {
        for f in files() where f.lastPathComponent.hasPrefix(namespace + "-") && f != marker {
            try? fm.removeItem(at: f)
        }
        if let after { seal(after, at: marker) }
    }

    private func files() -> [URL] {
        (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                                     options: [.skipsHiddenFiles])) ?? []
    }

    func stats() -> (Int, Int) {
        let entries = files().filter { $0.lastPathComponent.hasPrefix(namespace + "-") && $0 != marker }
        return (entries.count, entries.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) })
    }

    func prune() {
        var total = 0
        var kept: [(URL, Int, Date)] = []
        for file in files() {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize, let date = values.contentModificationDate else { continue }
            if Date().timeIntervalSince(date) > Self.maxAge {
                try? fm.removeItem(at: file)
            } else {
                total += size; kept.append((file, size, date))
            }
        }
        var count = kept.count
        for (file, size, _) in kept.sorted(by: { $0.2 < $1.2 }) {
            guard total > Self.maxBytes || count > 256 else { break }
            try? fm.removeItem(at: file); total -= size; count -= 1
        }
    }
}

actor BridgeRouteCoordinator {
    private let route: BridgeRouteIdentity
    private var direct: TaskManagerAPI?
    private let normalProvider: (@MainActor () async throws -> TaskManagerAPI)?
    private let bridgeOnly: Bool
    private var normalResolution: Task<TaskManagerAPI, Error>?
    private let cloud: any BridgeClientTransport
    private let journal: BridgeJournal
    private let identity: String
    private let identityCheck: @MainActor () -> String?
    private let fallbackCheck: @MainActor () -> Bool
    private var mode: BridgeConnectivity = .connected
    private var directProbeAfter = Date.distantPast
    private let outageCooldown: TimeInterval
    // Only the latest direct observation may establish the preferred route.
    // Work already in CloudKit is allowed to finish, but an older receipt
    // must never undo a successful direct reconnection or auth rejection.
    private var directEpoch = UUID()
    private var recoveryProbe: Task<Void, Never>?

    private func recordDirect(_ next: BridgeConnectivity) {
        directEpoch = UUID()
        mode = next
        directProbeAfter = .distantPast
    }

    // A request that started before a newer authenticated observation
    // cannot re-establish an outage or send work down the fallback route.
    @discardableResult
    private func recordNetworkUnavailable(epoch: UUID) -> Bool {
        guard directEpoch == epoch else { return false }
        if mode == .connected { mode = .offline }
        directProbeAfter = Date().addingTimeInterval(outageCooldown)
        return true
    }

    private func recordBridge(_ next: BridgeConnectivity, epoch: UUID) {
        guard directEpoch == epoch, mode != .connected else { return }
        mode = next
    }

    private func probeNormalRouteWhenDue() {
        guard !bridgeOnly, mode != .connected, directProbeAfter != .distantPast,
              Date() >= directProbeAfter, recoveryProbe == nil else { return }
        directProbeAfter = Date().addingTimeInterval(60)
        let epoch = directEpoch
        recoveryProbe = Task {
            defer { self.recoveryProbe = nil }
            do {
                try await self.configuredClient().checkConnection()
                guard await self.identityCheck() == self.identity,
                      self.directEpoch == epoch else { return }
                // Keep currently visible cached data and outstanding writes;
                // normal reads now naturally use the configured transport.
                self.recordDirect(.connected)
            } catch {
                guard self.directEpoch == epoch else { return }
                if BridgeFailureClassifier.classify(error) == .networkUnavailable || error is CancellationError {
                    self.directProbeAfter = Date().addingTimeInterval(self.outageCooldown)
                } else {
                    self.recordDirect(.offline)
                    self.invalidateReads()
                }
            }
        }
    }
    nonisolated let cacheID = UUID()
    private struct CachedRead {
        let collected: Date
        let refreshAfter: Date
        let result: TaskManagerAPI.ResourceResult
    }
    private struct ReadJob {
        let id: UUID
        let task: Task<TaskManagerAPI.ResourceResult, Error>
    }
    private var readCache: [Data: CachedRead] = [:]
    private var inFlightReads: [Data: ReadJob] = [:]
    private var cacheGeneration = UUID()
    private var snapshotAfter = Date.distantPast
    private var authorizationInvalidated = false
    private let disk: BridgePresentationDisk?
    private var metrics = BridgeClientMetrics.empty
    private let logger = Logger(subsystem: "TaskManager", category: "BridgeClient")
    private let staleLifetime: TimeInterval = 300
    private let refreshInterval: TimeInterval
    private var refreshBackoff: [Data: Date] = [:]
    private var warmingRoster: Task<Void, Never>?
    private var warmRosterAt = Date.distantPast
    private var warmingWiki: Task<Void, Never>?
    private var warmWikiAt = Date.distantPast

    /// A mutation (including ambiguous outcome), account/credential change or
    /// rejected normal route invalidates all presentation cache and in-flight reads.
    private func invalidateReads(rejectEarlierSnapshots: Bool = true) {
        cacheGeneration = UUID()
        warmingRoster?.cancel(); warmingRoster = nil; warmRosterAt = .distantPast
        warmingWiki?.cancel(); warmingWiki = nil; warmWikiAt = .distantPast
        readCache.removeAll()
        refreshBackoff.removeAll()
        for job in inFlightReads.values { job.task.cancel() }
        inFlightReads.removeAll()
        // A Mac clock can lead the phone; do not reuse a pre-write
        // snapshot merely because its timestamp is slightly in the future.
        if rejectEarlierSnapshots {
            snapshotAfter = Date().addingTimeInterval(30)
            disk?.clear(after: snapshotAfter)
        }
    }

    private func persistent(_ payload: BridgePayload) -> Bool {
        guard let read = payload.nativeRead else { return false }
        return BridgeReadCachePolicy.layeredLists.contains(read) || BridgeReadCachePolicy.wikiDetail(read) ||
            (read.resource == .messages && BridgeReadCachePolicy.activeSession(.nativeRead, payload) != nil)
    }

    func diagnostics() async -> BridgeClientMetrics {
        if let transfer = await cloud.transferStats() {
            metrics.cloudBytes = transfer.bytes
            metrics.cloudRecords = transfer.records
            metrics.reusedChunks = transfer.reused
        }
        disk?.prune()
        let stats = disk?.stats() ?? (0, 0)
        metrics.diskEntries = stats.0; metrics.diskBytes = stats.1
        return metrics
    }

    func clearPresentationCache() async {
        invalidateReads(rejectEarlierSnapshots: false)
        disk?.clear()
        await cloud.clearPresentation(route: route)
    }

    private func isActivePresentation(_ call: TaskManagerAPI.ResourceCall, operation: BridgeOperation, payload: BridgePayload) -> Bool {
        guard BridgeReadCachePolicy.activeSession(operation, payload) != nil else { return false }
        return payload.nativeRead?.resource == .messages || call.bridgePresentationOnly
    }

    private func cacheable(_ call: TaskManagerAPI.ResourceCall, operation: BridgeOperation, payload: BridgePayload) -> Bool {
        if let read = payload.nativeRead, BridgeReadCachePolicy.wikiDetail(read) {
            return call.bridgePresentationOnly // editor's preflight is always live
        }
        return BridgeReadCachePolicy.permits(operation, payload) || isActivePresentation(call, operation: operation, payload: payload)
    }

    private func readKey(_ call: TaskManagerAPI.ResourceCall, operation: BridgeOperation, payload: BridgePayload) throws -> Data {
        var key = try BridgeReadCachePolicy.key(operation, payload)
        if payload.nativeRead?.resource == .session && call.bridgePresentationOnly {
            // A control-state caller never coalesces with display-only state.
            key.append(contentsOf: ".presentation".utf8)
        }
        if payload.nativeRead?.resource == .wikiPage && !call.bridgePresentationOnly {
            key.append(contentsOf: ".live".utf8)
        }
        return key
    }

    private func allowedCacheAge(_ payload: BridgePayload) -> TimeInterval {
        guard let read = payload.nativeRead else { return staleLifetime }
        if BridgeReadCachePolicy.layeredLists.contains(read) || BridgeReadCachePolicy.wikiDetail(read) { return max(staleLifetime, BridgeReadCachePolicy.snapshotAge(read)) }
        return read.resource == .session ? BridgeActiveSnapshot.maximumAge : staleLifetime
    }

    private func cacheResult(_ result: TaskManagerAPI.ResourceResult, key: Data, collected: Date,
                             active: Bool = false, read: BridgeNativeRead? = nil) {
        guard (200..<300).contains(result.status), result.data.count <= 8 * 1024 * 1024 else { return }
        if let previous = readCache[key] {
            if previous.collected > collected { return }
            if previous.result.headers["X-TM-Bridge-Partial"] != "1", result.headers["X-TM-Bridge-Partial"] == "1" { return }
        }
        let now = Date()
        readCache = readCache.filter { now.timeIntervalSince($0.value.collected) < 540 }
        readCache[key] = .init(collected: collected,
            refreshAfter: now.addingTimeInterval(active ? min(5, refreshInterval) :
                (read.map { (BridgeReadCachePolicy.layeredLists.contains($0) || BridgeReadCachePolicy.wikiDetail($0)) ? (refreshInterval == 15 ? BridgeReadCachePolicy.listInterval($0) : refreshInterval) : refreshInterval } ?? refreshInterval)), result: result)
        // Evict oldest entries rather than wiping the entire cache.
        while readCache.count > 64 || readCache.values.reduce(0, { $0 + $1.result.data.count }) > 32 * 1024 * 1024 {
            guard let oldest = readCache.min(by: { $0.value.collected < $1.value.collected })?.key else { break }
            readCache[oldest] = nil
        }
    }

    private func notifyCacheChange(_ read: BridgeNativeRead) async {
        await MainActor.run {
            NotificationCenter.default.post(name: .bridgeReadCacheUpdated, object: cacheID,
                userInfo: ["resource": read.resource.rawValue, "ids": read.ids,
                           "isLatestHistory": read.resource == .messages &&
                           read.query.contains { $0.name == "limit" && $0.value == "50" } &&
                           !read.query.contains { $0.name == "before" }])
        }
    }

    init(route: BridgeRouteIdentity, direct: TaskManagerAPI, cloud: any BridgeClientTransport, journal: BridgeJournal,
         identity: String, identityCheck: @escaping @MainActor () -> String?,
         fallbackCheck: @escaping @MainActor () -> Bool, cacheRefreshInterval: TimeInterval = 15, cacheCredential: Data? = nil, outageCooldown: TimeInterval = 45) {
        self.refreshInterval = cacheRefreshInterval
        self.outageCooldown = outageCooldown
        self.route = route
        self.direct = direct
        self.normalProvider = nil
        self.bridgeOnly = false
        self.cloud = cloud
        self.journal = journal
        self.identity = identity
        self.identityCheck = identityCheck
        self.fallbackCheck = fallbackCheck
        let disk = BridgePresentationDisk(identity: identity, route: route, credential: cacheCredential)
        self.disk = disk
        self.snapshotAfter = disk?.cutoff ?? .distantPast
    }

    init(route: BridgeRouteIdentity, normalProvider: @escaping @MainActor () async throws -> TaskManagerAPI,
         cloud: any BridgeClientTransport, journal: BridgeJournal, identity: String,
         identityCheck: @escaping @MainActor () -> String?, fallbackCheck: @escaping @MainActor () -> Bool,
         initialOutageCooldown: TimeInterval = 15, cacheRefreshInterval: TimeInterval = 15, cacheCredential: Data? = nil, outageCooldown: TimeInterval = 45) {
        self.refreshInterval = cacheRefreshInterval
        self.outageCooldown = outageCooldown
        self.route = route
        self.direct = nil
        self.normalProvider = normalProvider
        self.bridgeOnly = false
        self.cloud = cloud
        self.journal = journal
        self.identity = identity
        self.identityCheck = identityCheck
        self.fallbackCheck = fallbackCheck
        let disk = BridgePresentationDisk(identity: identity, route: route, credential: cacheCredential)
        self.disk = disk
        self.snapshotAfter = disk?.cutoff ?? .distantPast
        self.mode = .offline
        self.directProbeAfter = Date().addingTimeInterval(initialOutageCooldown)
    }

    /// Explicit Bridge has no direct client or provider to materialize.
    init(bridgeOnly route: BridgeRouteIdentity, cloud: any BridgeClientTransport,
         journal: BridgeJournal, identity: String, identityCheck: @escaping @MainActor () -> String?,
         authorized: @escaping @MainActor () -> Bool, cacheCredential: Data? = nil,
         cacheRefreshInterval: TimeInterval = 15) {
        self.route = route
        self.bridgeOnly = true
        self.direct = nil
        self.normalProvider = nil
        self.cloud = cloud
        self.journal = journal
        self.identity = identity
        self.identityCheck = identityCheck
        self.fallbackCheck = authorized
        self.refreshInterval = cacheRefreshInterval
        self.outageCooldown = 0
        self.mode = .offline
        self.directProbeAfter = .distantFuture
        let disk = BridgePresentationDisk(identity: identity, route: route, credential: cacheCredential)
        self.disk = disk
        self.snapshotAfter = disk?.cutoff ?? .distantPast
    }

    func closeExplicitBridge() async {
        guard bridgeOnly else { return }
        directEpoch = UUID()
        mode = .offline
        invalidateReads(rejectEarlierSnapshots: false)
        await cloud.clearPresentation(route: route)
    }

    private func configuredClient() async throws -> TaskManagerAPI {
        guard !bridgeOnly else { throw BridgeRoutingError.unsupported }
        if let direct { return direct }
        guard await identityCheck() == identity, let normalProvider else { throw BridgeRoutingError.accountChanged }
        // Actor reentrancy matters here: several list/health polls can all
        // arrive during the same asynchronous gateway unlock. Share exactly
        // one in-flight bootstrap to avoid repeated unlock requests.
        if let pending = normalResolution {
            let resolved = try await pending.value
            guard await identityCheck() == identity else { throw BridgeRoutingError.accountChanged }
            return resolved
        }
        let job = Task { @MainActor in try await normalProvider() }
        normalResolution = job
        defer { normalResolution = nil }
        let resolved = try await job.value
        guard await identityCheck() == identity else { throw BridgeRoutingError.accountChanged }
        direct = resolved
        return resolved
    }

    func resolvedNormalClient() async -> TaskManagerAPI? {
        guard !bridgeOnly, Date() >= directProbeAfter || mode == .connected else { return nil }
        guard await checkNormalRoute() else { return nil }
        return direct
    }

    func currentMode() async -> String {
        let authorizedIdentity = await identityCheck() == identity
        let authorizedFallback = await fallbackCheck()
        if !authorizedIdentity || !authorizedFallback {
            if !authorizationInvalidated {
                directEpoch = UUID()
                invalidateReads(); authorizationInvalidated = true
                await cloud.clearPresentation(route: route)
            }
            if mode != .connected {
                if !authorizedIdentity { directProbeAfter = .distantPast }
                mode = .offline
            }
        } else {
            authorizationInvalidated = false
        }
        // Disabling Bridge must not disable recovery of the configured
        // route. Its independent authenticated health probe still runs.
        if authorizedIdentity && !bridgeOnly { probeNormalRouteWhenDue() }
        return presentationMode()
    }

    /// Last reconciled UI status, without triggering another authorization or normal-route check.
    /// Only for passive presentation; requests still enforce current identity and fallback authorization.
    func presentationMode() -> String {
        if mode == .offline, (bridgeOnly || directProbeAfter != .distantPast),
           readCache.values.contains(where: { Date().timeIntervalSince($0.collected) < staleLifetime }) {
            return "cached"
        }
        return mode.rawValue
    }

    /// A user opening a direct-only WebView can recheck the configured path
    /// without submitting a CloudKit request or bypassing auth.
    func checkNormalRoute() async -> Bool {
        guard !bridgeOnly else { return false }
        let epoch = directEpoch
        do {
            try await configuredClient().checkConnection()
            guard !Task.isCancelled else { return false }
            recordDirect(.connected); invalidateReads(rejectEarlierSnapshots: false)
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            if BridgeFailureClassifier.classify(error) == .networkUnavailable {
                recordNetworkUnavailable(epoch: epoch)
            } else { recordDirect(.offline); invalidateReads() }
            return false
        }
    }

    func perform(_ call: TaskManagerAPI.ResourceCall) async throws -> TaskManagerAPI.ResourceResult {
        let isRead = call.httpMethod.uppercased() == "GET" ||
            (BridgeCallMapping.operation(call).map { !$0.0.isMutation } ?? false)
        if bridgeOnly {
            do { try await ensureBridgeStillAuthorized() }
            catch {
                if BridgeCallMapping.operation(call)?.0 == .sendMessage {
                    throw TaskManagerAPI.BeforeDispatchFailure(underlying: error)
                }
                throw error
            }
        }
        // Before dispatch, refuse a mutation for a session whose earlier
        // bridged send is still uncertain even after the direct route recovers.
        if !isRead {
            do {
                try await journal.assertNoUnresolvedMutation(serverID: route.serverID,
                                                             sessionID: BridgeCallMapping.sessionID(call))
            } catch BridgeJournalError.unresolved(let id) {
                // Look up the original authenticated ticket even if the
                // selected connection/credential scope has since changed.
                // This reads its receipt, never resubmits the old payload.
                guard await identityCheck() == identity else { throw BridgeRoutingError.accountChanged }
                if let entry = try await journal.entries(serverID: route.serverID).first(where: { $0.id == id }),
                   entry.phase != .prepared {
                    _ = try? await cloud.reconcile(entry.ticket)
                }
                guard await identityCheck() == identity else { throw BridgeRoutingError.accountChanged }
                // A repeat send/permission/queue click must NEVER become a
                // second mutation, even when the receipt just became final.
                // A title/star change or guarded group move is an independent setter, not
                // a replay of a pending message. Permit only a verified
                // normal route and only when no conflicting metadata write
                // (including unknown older native tickets) is outstanding.
                guard !bridgeOnly, let setter = BridgeCallMapping.operation(call)?.1.nativeMutation,
                      setter.resource.isIndependentSessionMetadata else {
                    throw BridgeJournalError.unresolved(id)
                }
                let metadata = setter.resource
                if metadata == .moveGroup {
                    // The native client always uses the source-membership
                    // guard; do not extend the exception to unguarded moves.
                    guard let body = setter.body,
                          let fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                          Set(fields.keys) == ["group_id", "expected_group_id"],
                          fields.values.allSatisfy({ $0 is String || $0 is NSNull }) else {
                        throw BridgeJournalError.unresolved(id)
                    }
                }
                let session = BridgeCallMapping.sessionID(call)
                try await journal.assertNoUnresolvedDirectMetadataMutation(serverID: route.serverID,
                                                                             sessionID: session, resource: metadata)
                let connected = try await configuredClient()
                try await connected.checkConnection()
                guard await identityCheck() == identity else { throw BridgeRoutingError.accountChanged }
                try await journal.assertNoUnresolvedDirectMetadataMutation(serverID: route.serverID,
                                                                             sessionID: session, resource: metadata)
                recordDirect(.connected)
                invalidateReads()
                defer { invalidateReads() }
                // No fallback/automatic retry after this write.
                return try await connected.directResourceResponse(call)
            }
            invalidateReads()
        }
        // Prevent an in-flight or warm pre-mutation read from being reused
        // after the operation returns, including an uncertain result.
        defer { if !isRead { invalidateReads() } }
        if bridgeOnly { return try await throughBridge(call) }
        // A verified network outage is cached briefly to avoid waiting for a
        // 15-second failed direct timeout for every native list poll. On the
        // next poll after the deadline, probe the normal route again.
        if mode != .connected, let (op, payload) = BridgeCallMapping.operation(call),
           cacheable(call, operation: op, payload: payload),
           let key = try? readKey(call, operation: op, payload: payload),
           let cached = readCache[key], Date().timeIntervalSince(cached.collected) < allowedCacheAge(payload),
           directProbeAfter != .distantPast {
            // A previously verified outage may be re-probed in the background.
            // An auth/TLS rejection resets the deadline and clears the cache.
            return try await throughBridge(call)
        }
        if isRead, mode != .connected && Date() < directProbeAfter {
            return try await throughBridge(call)
        }
        if !isRead {
            // A preflight GET is safe to route around. Once the actual direct
            // mutation has been sent, its error is returned unchanged and
            // this method never sends a bridge copy.
            let connected: TaskManagerAPI
            let epoch = directEpoch
            do {
                connected = try await configuredClient()
                // A passive list/stream failure may have set a 45-second
                // cooldown even though the direct path has already recovered.
                // User-initiated writes always recheck the authenticated route;
                // only passive reads use the outage cooldown. Use a short
                // safe GET probe during a known outage, never retry a POST.
                try await connected.checkConnection(timeout: mode == .connected ? 15 : 5)
                guard await identityCheck() == identity else { throw BridgeRoutingError.accountChanged }
                recordDirect(.connected)
            } catch {
                guard BridgeFailureClassifier.classify(error) == .networkUnavailable else {
                    recordDirect(.offline); invalidateReads()
                    if BridgeCallMapping.operation(call)?.0 == .sendMessage {
                        throw TaskManagerAPI.BeforeDispatchFailure(underlying: error)
                    }
                    throw error
                }
                guard recordNetworkUnavailable(epoch: epoch) else {
                    if BridgeCallMapping.operation(call)?.0 == .sendMessage {
                        throw TaskManagerAPI.BeforeDispatchFailure(underlying: error)
                    }
                    throw error
                }
                return try await throughBridge(call)
            }
            return try await connected.directResourceResponse(call)
        }
        let beforeRead = cacheGeneration
        let epoch = directEpoch
        let readStarted = Date()
        do {
            let response = try await configuredClient().directResourceResponse(call)
            recordDirect((response.status == 401 || response.status == 403) ? .offline : .connected)
            if response.status == 401 || response.status == 403 {
                invalidateReads()
            } else if beforeRead == cacheGeneration, let (operation, payload) = BridgeCallMapping.operation(call),
                      cacheable(call, operation: operation, payload: payload),
                      let key = try? readKey(call, operation: operation, payload: payload) {
                cacheResult(response, key: key, collected: readStarted,
                    active: isActivePresentation(call, operation: operation, payload: payload), read: payload.nativeRead)
            }
            return response
        } catch {
            guard BridgeFailureClassifier.classify(error) == .networkUnavailable else {
                recordDirect(.offline); invalidateReads(); throw error
            }
            guard recordNetworkUnavailable(epoch: epoch) else { throw error }
            return try await throughBridge(call)
        }
    }

    func download(_ call: TaskManagerAPI.DownloadCall) async throws {
        if !bridgeOnly && (mode == .connected || Date() >= directProbeAfter) {
            let epoch = directEpoch
            do {
                try await configuredClient().directDownloadResource(call)
                recordDirect(.connected)
                return
            } catch {
                guard BridgeFailureClassifier.classify(error) == .networkUnavailable else {
                    recordDirect(.offline); invalidateReads(); throw error
                }
                guard recordNetworkUnavailable(epoch: epoch) else { throw error }
            }
        }
        let bridgeEpoch = directEpoch
        guard await identityCheck() == identity, await fallbackCheck() else {
            recordBridge(.offline, epoch: bridgeEpoch); throw bridgeOnly ? BridgeRoutingError.bridgeUnavailable : BridgeRoutingError.unavailable
        }
        guard let spec = BridgeCallMapping.attachment(call) ?? BridgeCallMapping.mailAttachment(call)
        else { throw BridgeRoutingError.unsupported }
        let handle: BridgePendingHandle
        do { handle = try await cloud.prepare(route: route, operation: .downloadFile, payload: .init(download: spec)) }
        catch { recordBridge(.offline, epoch: bridgeEpoch); throw error }
        guard await identityCheck() == identity, await fallbackCheck() else { throw BridgeRoutingError.accountChanged }
        let reply: BridgeReplyEnvelope
        do {
            try await cloud.submit(handle)
            reply = try await cloud.awaitResult(handle, wait: 120)
        } catch { recordBridge(.offline, epoch: bridgeEpoch); throw error }
        try await ensureBridgeStillAuthorized()
        guard reply.state == .succeeded, let receipt = reply.attachment else { throw BridgeClientIssue.invalidResponse }
        // Decrypt to a unique protected staging file. An account or profile
        // change during the asset fetch must not publish the downloaded file.
        let stage = call.destination.deletingLastPathComponent().appendingPathComponent(".bridge-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: stage) }
        try await cloud.downloadAsset(handle, receipt: receipt, destination: stage)
        try await ensureBridgeStillAuthorized()
        try FileManager.default.moveItem(at: stage, to: call.destination)
        recordBridge(.bridged, epoch: bridgeEpoch)
        try? await cloud.acknowledge(handle)
    }

    private func ensureBridgeStillAuthorized() async throws {
        guard await identityCheck() == identity else {
            recordDirect(.offline); invalidateReads()
            await cloud.clearPresentation(route: route)
            throw BridgeRoutingError.accountChanged
        }
        guard await fallbackCheck() else {
            // Revoke the Bridge cache and stale receipts, but preserve the
            // known transport-outage deadline for normal-route recovery.
            if !authorizationInvalidated {
                directEpoch = UUID()
                invalidateReads()
                authorizationInvalidated = true
                await cloud.clearPresentation(route: route)
            }
            if mode != .connected { mode = .offline }
            throw bridgeOnly ? BridgeRoutingError.bridgeUnavailable : BridgeRoutingError.unavailable
        }
    }

    private func throughBridge(_ call: TaskManagerAPI.ResourceCall) async throws -> TaskManagerAPI.ResourceResult {
        do { try await ensureBridgeStillAuthorized() }
        catch {
            if BridgeCallMapping.operation(call)?.0 == .sendMessage {
                throw TaskManagerAPI.BeforeDispatchFailure(underlying: error)
            }
            throw error
        }
        guard let (operation, payload) = BridgeCallMapping.operation(call) else { throw BridgeRoutingError.unsupported }
        guard !operation.isMutation else {
            return try await executeBridge(operation: operation, payload: payload, timeout: call.timeout)
        }
        let key = try readKey(call, operation: operation, payload: payload)
        let cacheable = cacheable(call, operation: operation, payload: payload)
        let now = Date()
        let generation = cacheGeneration
        var loadedDisk = false
        if cacheable, persistent(payload), readCache[key] == nil,
           let diskEntry = disk?.load(key, after: snapshotAfter, age: allowedCacheAge(payload)) {
            cacheResult((200, diskEntry.data, diskEntry.partial == true ? ["X-TM-Bridge-Partial":"1"] : [:]),
                        key: key, collected: diskEntry.collected, read: payload.nativeRead)
            await cloud.seedCachedEntry(route: route, entry: diskEntry)
            try await ensureBridgeStillAuthorized()
            guard generation == cacheGeneration else { throw CancellationError() }
            loadedDisk = true
            metrics.diskHits += 1
            logger.debug("Bridge presentation disk hit")
            // A restart cache hit still asks CloudKit to validate its version.
            if let read = payload.nativeRead {
                _ = startRead(call, operation: operation, payload: payload, key: key,
                              generation: generation, cached: readCache[key], cacheable: true)
                if read.resource == .sessions { prewarmRoster(diskEntry.data, generation: generation) }
                if read.resource == .wikiPages && BridgeReadCachePolicy.layeredLists.contains(read) { prewarmWiki(diskEntry.data, generation: generation) }
            }
        }
        if cacheable, let cached = readCache[key], now.timeIntervalSince(cached.collected) < allowedCacheAge(payload) {
            let probeDue = !bridgeOnly && now >= directProbeAfter
            if (now >= cached.refreshAfter || probeDue || cached.result.headers["X-TM-Bridge-Partial"] == "1"), inFlightReads[key] == nil,
               (refreshBackoff[key] ?? .distantPast) <= now {
                _ = startRead(call, operation: operation, payload: payload, key: key,
                              generation: generation, cached: cached, cacheable: true)
            }
            if !loadedDisk { metrics.memoryHits += 1 }
            metrics.lastCacheAgeSeconds = max(0, now.timeIntervalSince(cached.collected))
            metrics.lastUpdated = cached.collected
            return cached.result
        }
        metrics.cacheMisses += 1
        let job = inFlightReads[key] ?? startRead(call, operation: operation, payload: payload, key: key,
                                                   generation: generation, cached: nil, cacheable: cacheable)
        let result = try await job.task.value
        try await ensureBridgeStillAuthorized()
        guard generation == cacheGeneration || result.status == 401 || result.status == 403 else { throw CancellationError() }
        return result
    }

    private func prewarmRoster(_ data: Data, generation: UUID) {
        guard warmingRoster == nil, Date().timeIntervalSince(warmRosterAt) >= 8,
              let sessions = BridgeReadCachePolicy.activeRoster(data) else { return }
        warmRosterAt = Date()
        // Load all exact list keys and the active session tail before opening
        // the detail page. Keep the first batch small for cold-start latency.
        let reads = BridgeReadCachePolicy.layeredLists + sessions.flatMap(BridgeReadCachePolicy.activeReads)
        warmingRoster = Task {
            defer { if self.cacheGeneration == generation { self.warmingRoster = nil } }
            for offset in stride(from: 0, to: reads.count, by: 24) {
                guard !Task.isCancelled, self.cacheGeneration == generation,
                      (try? await self.ensureBridgeStillAuthorized()) != nil else { return }
                let batch = Array(reads[offset..<min(reads.count, offset + 24)])
                for read in batch where self.persistent(.init(nativeRead: read)) {
                    let payload = BridgePayload(nativeRead: read)
                    if let key = try? BridgeReadCachePolicy.key(.nativeRead, payload),
                       let baseline = self.disk?.load(key, after: self.snapshotAfter, age: self.allowedCacheAge(payload)) {
                        await self.cloud.seedCachedEntry(route: self.route, entry: baseline)
                    }
                }
                guard !Task.isCancelled, self.cacheGeneration == generation else { return }
                await self.cloud.prefetch(route: self.route, reads: batch, collectedAfter: self.snapshotAfter)
                let entries = await self.cloud.prefetchedEntries(route: self.route, reads: batch)
                guard !Task.isCancelled, self.cacheGeneration == generation,
                      (try? await self.ensureBridgeStillAuthorized()) != nil else { return }
                let permitted = Set(batch.filter { self.persistent(.init(nativeRead: $0)) }
                    .compactMap { try? BridgeReadCachePolicy.key(.nativeRead, .init(nativeRead: $0)) })
                let wikiKey = BridgeReadCachePolicy.layeredLists.first { $0.resource == .wikiPages }
                    .flatMap { try? BridgeReadCachePolicy.key(.nativeRead, .init(nativeRead: $0)) }
                for entry in entries where permitted.contains(entry.key) && entry.collected >= self.snapshotAfter {
                    self.disk?.save(entry)
                    if entry.key == wikiKey { self.prewarmWiki(entry.data, generation: generation) }
                }
            }
        }
    }

    private func prewarmWiki(_ data: Data, generation: UUID) {
        guard warmingWiki == nil, Date().timeIntervalSince(warmWikiAt) >= 120 else { return }
        let reads = BridgeReadCachePolicy.wikiDetailReads(data)
        guard !reads.isEmpty else { return }
        warmWikiAt = Date()
        warmingWiki = Task {
            defer { if self.cacheGeneration == generation { self.warmingWiki = nil } }
            guard !Task.isCancelled, self.cacheGeneration == generation,
                  (try? await self.ensureBridgeStillAuthorized()) != nil else { return }
            for read in reads {
                if let key = try? BridgeReadCachePolicy.key(.nativeRead, .init(nativeRead: read)),
                   let baseline = self.disk?.load(key, after: self.snapshotAfter, age: BridgeReadCachePolicy.snapshotAge(read)) {
                    await self.cloud.seedCachedEntry(route: self.route, entry: baseline)
                }
            }
            guard !Task.isCancelled, self.cacheGeneration == generation else { return }
            await self.cloud.prefetch(route: self.route, reads: reads, collectedAfter: self.snapshotAfter)
            let entries = await self.cloud.prefetchedEntries(route: self.route, reads: reads)
            guard !Task.isCancelled, self.cacheGeneration == generation,
                  (try? await self.ensureBridgeStillAuthorized()) != nil else { return }
            for entry in entries where entry.collected >= self.snapshotAfter { self.disk?.save(entry) }
        }
    }

    private func refreshPartial(_ call: TaskManagerAPI.ResourceCall, operation: BridgeOperation, payload: BridgePayload,
                                key: Data, generation: UUID) {
        Task {
            // Wait for the first read job to unwind before starting a full
            // refresh. The prefix is returned to the caller immediately.
            while self.inFlightReads[key] != nil {
                guard !Task.isCancelled, self.cacheGeneration == generation else { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard self.cacheGeneration == generation, let cached = self.readCache[key],
                  cached.result.headers["X-TM-Bridge-Partial"] == "1" else { return }
            _ = self.startRead(call, operation: operation, payload: payload, key: key,
                               generation: generation, cached: cached, cacheable: true)
        }
    }

    private func startRead(_ call: TaskManagerAPI.ResourceCall, operation: BridgeOperation, payload: BridgePayload,
                           key: Data, generation: UUID, cached: CachedRead?, cacheable: Bool) -> ReadJob {
        let id = UUID()
        let task = Task {
            defer { if self.inFlightReads[key]?.id == id { self.inFlightReads[key] = nil } }
            let started = Date()
            do {
                let (result, collected) = try await self.freshRead(call, operation: operation, payload: payload,
                    cacheable: cacheable, previousCollection: cached?.collected,
                    forceFull: cached?.result.headers["X-TM-Bridge-Partial"] == "1")
                try await self.ensureBridgeStillAuthorized()
                guard self.cacheGeneration == generation, !Task.isCancelled else { throw CancellationError() }
                self.refreshBackoff[key] = nil
                let elapsedMS = Date().timeIntervalSince(started) * 1000
                self.metrics.lastFetchMS = elapsedMS
                self.logger.debug("Bridge presentation fetch completed in \(elapsedMS, privacy: .public) ms")
                self.metrics.lastUpdated = collected
                if result.status == 401 || result.status == 403 {
                    if self.mode != .connected {
                        self.recordDirect(.offline)
                        self.invalidateReads()
                    }
                } else if cacheable {
                    self.cacheResult(result, key: key, collected: collected,
                        active: self.isActivePresentation(call, operation: operation, payload: payload), read: payload.nativeRead)
                    if self.mode == .bridged, self.persistent(payload), (200..<300).contains(result.status) {
                        self.disk?.save(.init(key: key, data: result.data, collected: collected,
                            partial: result.headers["X-TM-Bridge-Partial"] == "1"))
                    }
                    if payload.nativeRead?.resource == .sessions {
                        self.prewarmRoster(result.data, generation: generation)
                    }
                    if let wikiRead = payload.nativeRead, wikiRead.resource == .wikiPages,
                       BridgeReadCachePolicy.layeredLists.contains(wikiRead) {
                        self.prewarmWiki(result.data, generation: generation)
                    }
                }
                if result.headers["X-TM-Bridge-Partial"] == "1", cached == nil {
                    self.refreshPartial(call, operation: operation, payload: payload, key: key, generation: generation)
                }
                if let read = payload.nativeRead, let cached,
                   self.readCache[key]?.result.data == result.data,
                   result.status != cached.result.status || result.data != cached.result.data {
                    await self.notifyCacheChange(read)
                }
                return result
            } catch {
                self.metrics.readErrors += 1
                if self.cacheGeneration == generation {
                    self.refreshBackoff[key] = Date().addingTimeInterval(20)
                }
                if let read = payload.nativeRead, cached != nil,
                   BridgeFailureClassifier.classify(error) == .authRejected ||
                   BridgeFailureClassifier.classify(error) == .securityRejected {
                    await self.notifyCacheChange(read)
                }
                throw error
            }
        }
        let job = ReadJob(id: id, task: task)
        inFlightReads[key] = job
        return job
    }

    private func freshRead(_ call: TaskManagerAPI.ResourceCall, operation: BridgeOperation, payload: BridgePayload,
                           cacheable: Bool, previousCollection: Date?, forceFull: Bool = false) async throws -> (TaskManagerAPI.ResourceResult, Date) {
        try await ensureBridgeStillAuthorized()
        // Recheck the original route asynchronously after a known outage.
        // Do not run another direct probe for every concurrent warm read.
        if !bridgeOnly, previousCollection != nil, Date() >= directProbeAfter {
            directProbeAfter = Date().addingTimeInterval(60)
            do {
                let started = Date()
                let result = try await configuredClient().directResourceResponse(call)
                if result.status == 401 || result.status == 403 {
                    recordDirect(.offline)
                } else { recordDirect(.connected) }
                return (result, started)
            } catch {
                guard BridgeFailureClassifier.classify(error) == .networkUnavailable else {
                    recordDirect(.offline); invalidateReads(); throw error
                }
            }
        }
        let bridgeEpoch = directEpoch
        if cacheable { metrics.cloudReads += 1 }
        if isActivePresentation(call, operation: operation, payload: payload),
           let snapshot = try? await cloud.activeRead(route: route, operation: operation, payload: payload,
                    collectedAfter: max(snapshotAfter, previousCollection ?? .distantPast)) {
            try await ensureBridgeStillAuthorized()
            recordBridge(.bridged, epoch: bridgeEpoch)
            metrics.cloudHits += 1
            return ((200, snapshot.data, snapshot.partial == true ? ["X-TM-Bridge-Partial": "1"] : [:]), snapshot.collected)
        }
        if cacheable, !forceFull, let snapshot = try? await cloud.warmRead(route: route, operation: operation, payload: payload,
                       collectedAfter: max(snapshotAfter, previousCollection ?? .distantPast)),
           previousCollection == nil || snapshot.partial != true {
            try await ensureBridgeStillAuthorized()
            recordBridge(.bridged, epoch: bridgeEpoch)
            metrics.cloudHits += 1
            return ((200, snapshot.data, snapshot.partial == true ? ["X-TM-Bridge-Partial": "1"] : [:]), snapshot.collected)
        }
        metrics.queuedReads += 1
        let started = Date()
        return (try await executeBridge(operation: operation, payload: payload, timeout: call.timeout, bridgeEpoch: bridgeEpoch), started)
    }

    private func executeBridge(operation: BridgeOperation, payload: BridgePayload,
                               timeout: TimeInterval, bridgeEpoch expectedEpoch: UUID? = nil) async throws -> TaskManagerAPI.ResourceResult {
        let bridgeEpoch = expectedEpoch ?? directEpoch
        try Task.checkCancellation()
        let handle: BridgePendingHandle
        do { handle = try await cloud.prepare(route: route, operation: operation, payload: payload) }
        catch BridgeClientIssue.interactionUpgradeRequired { throw BridgeClientIssue.interactionUpgradeRequired }
        catch { recordBridge(.offline, epoch: bridgeEpoch); throw error }
        // Re-check both just before creating a request. An account switch or
        // changed server opt-in between discovery and send is not permission.
        guard await identityCheck() == identity, await fallbackCheck() else {
            recordBridge(.offline, epoch: bridgeEpoch); throw BridgeRoutingError.accountChanged
        }
        try Task.checkCancellation()
        let reply: BridgeReplyEnvelope
        do {
            try await cloud.submit(handle)
            reply = try await cloud.awaitResult(handle, wait: max(60, timeout))
        } catch { recordBridge(.offline, epoch: bridgeEpoch); throw error }
        try await ensureBridgeStillAuthorized()
        switch reply.state {
        case .succeeded:
            guard let status = reply.httpStatus, (200..<300).contains(status)
            else { throw BridgeClientIssue.invalidResponse }
            let response: Data
            if let inline = reply.response {
                response = inline
            } else if operation == .nativeRead, let receipt = reply.attachment,
                      receipt.bytes >= 0, receipt.bytes <= 8 * 1024 * 1024 {
                // Large read-only responses are separately authenticated
                // assets. Never use this path for a mutation or file export.
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-read-" + UUID().uuidString)
                var attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
                #if os(iOS)
                attrs[.protectionKey] = FileProtectionType.complete
                #endif
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: attrs)
                defer { try? FileManager.default.removeItem(at: folder) }
                let target = folder.appendingPathComponent("response")
                try await cloud.downloadAsset(handle, receipt: receipt, destination: target)
                try await ensureBridgeStillAuthorized()
                guard let size = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size == receipt.bytes, size <= 8 * 1024 * 1024 else { throw BridgeClientIssue.invalidResponse }
                response = try Data(contentsOf: target)
                guard response.count == size else { throw BridgeClientIssue.invalidResponse }
            } else { throw BridgeClientIssue.invalidResponse }
            if operation.isMutation {
                try? await cloud.acknowledge(handle)
                try await ensureBridgeStillAuthorized()
            } else {
                Task {
                    guard (try? await self.ensureBridgeStillAuthorized()) != nil else { return }
                    try? await self.cloud.acknowledge(handle)
                }
            }
            recordBridge(.bridged, epoch: bridgeEpoch)
            return (status, response, [:])
        case .failed:
            if payload.requiresInteractionSupport && reply.httpStatus == 409 {
                recordBridge(.bridged, epoch: bridgeEpoch)
            } else {
                recordBridge(.offline, epoch: bridgeEpoch)
            }
            try? await cloud.acknowledge(handle)
            if let status = reply.httpStatus, !(200..<300).contains(status) {
                return (status, Data(), [:])
            }
            throw BridgeClientIssue.invalidResponse
        case .expired:
            recordBridge(.offline, epoch: bridgeEpoch)
            try? await cloud.acknowledge(handle)
            throw BridgeClientIssue.expired
        case .uncertain:
            recordBridge(.offline, epoch: bridgeEpoch)
            // Keep durable evidence; user reconciliation is required.
            throw BridgeClientIssue.resultUncertain(reply.requestID)
        default:
            recordBridge(.offline, epoch: bridgeEpoch)
            throw BridgeClientIssue.resultPending(reply.requestID)
        }
    }
}
