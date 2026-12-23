import Foundation
import CloudKit
import Network

enum BridgeRoutingError: LocalizedError {
    case unsupported, accountChanged, unavailable
    var errorDescription: String? {
        switch self {
        case .unsupported: "This operation requires the normal server connection."
        case .accountChanged: "iCloud account changed. Re-enable saved server synchronization."
        case .unavailable: "Neither the configured server route nor an enabled iCloud Bridge is available."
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

actor BridgeRouteCoordinator {
    private let route: BridgeRouteIdentity
    private var direct: TaskManagerAPI?
    private let normalProvider: (@MainActor () async throws -> TaskManagerAPI)?
    private var normalResolution: Task<TaskManagerAPI, Error>?
    private let cloud: any BridgeClientTransport
    private let journal: BridgeJournal
    private let identity: String
    private let identityCheck: @MainActor () -> String?
    private let fallbackCheck: @MainActor () -> Bool
    private var mode: BridgeConnectivity = .connected
    private var directProbeAfter = Date.distantPast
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
    private let staleLifetime: TimeInterval = 300
    private let refreshInterval: TimeInterval
    private var refreshBackoff: [Data: Date] = [:]
    private var warmingRoster: Task<Void, Never>?
    private var warmRosterAt = Date.distantPast

    /// A mutation (including ambiguous outcome), account/credential change or
    /// rejected normal route invalidates all presentation cache and in-flight reads.
    private func invalidateReads(rejectEarlierSnapshots: Bool = true) {
        cacheGeneration = UUID()
        warmingRoster?.cancel(); warmingRoster = nil; warmRosterAt = .distantPast
        readCache.removeAll()
        refreshBackoff.removeAll()
        for job in inFlightReads.values { job.task.cancel() }
        inFlightReads.removeAll()
        // A Mac clock can lead the phone; do not reuse a pre-write
        // snapshot merely because its timestamp is slightly in the future.
        if rejectEarlierSnapshots { snapshotAfter = Date().addingTimeInterval(30) }
    }

    private func isActivePresentation(_ call: TaskManagerAPI.ResourceCall, operation: BridgeOperation, payload: BridgePayload) -> Bool {
        guard BridgeReadCachePolicy.activeSession(operation, payload) != nil else { return false }
        return payload.nativeRead?.resource == .messages || call.bridgePresentationOnly
    }

    private func cacheable(_ call: TaskManagerAPI.ResourceCall, operation: BridgeOperation, payload: BridgePayload) -> Bool {
        BridgeReadCachePolicy.permits(operation, payload) || isActivePresentation(call, operation: operation, payload: payload)
    }

    private func readKey(_ call: TaskManagerAPI.ResourceCall, operation: BridgeOperation, payload: BridgePayload) throws -> Data {
        var key = try BridgeReadCachePolicy.key(operation, payload)
        if payload.nativeRead?.resource == .session && call.bridgePresentationOnly {
            // A control-state caller never coalesces with display-only state.
            key.append(contentsOf: ".presentation".utf8)
        }
        return key
    }

    private func allowedCacheAge(_ payload: BridgePayload) -> TimeInterval {
        guard let read = payload.nativeRead else { return staleLifetime }
        if BridgeReadCachePolicy.layeredLists.contains(read) { return max(staleLifetime, BridgeReadCachePolicy.snapshotAge(read)) }
        return read.resource == .session ? BridgeActiveSnapshot.maximumAge : staleLifetime
    }

    private func cacheResult(_ result: TaskManagerAPI.ResourceResult, key: Data, collected: Date,
                             active: Bool = false, read: BridgeNativeRead? = nil) {
        guard (200..<300).contains(result.status), result.data.count <= 500 * 1024 else { return }
        if let previous = readCache[key] {
            if previous.collected > collected { return }
            if previous.result.headers["X-TM-Bridge-Partial"] != "1", result.headers["X-TM-Bridge-Partial"] == "1" { return }
        }
        let now = Date()
        readCache = readCache.filter { now.timeIntervalSince($0.value.collected) < 540 }
        readCache[key] = .init(collected: collected,
            refreshAfter: now.addingTimeInterval(active ? min(5, refreshInterval) :
                (read.map { BridgeReadCachePolicy.layeredLists.contains($0) ? (refreshInterval == 15 ? BridgeReadCachePolicy.listInterval($0) : refreshInterval) : refreshInterval } ?? refreshInterval)), result: result)
        // Evict oldest entries rather than wiping the entire cache.
        while readCache.count > 64 || readCache.values.reduce(0, { $0 + $1.result.data.count }) > 8 * 1024 * 1024 {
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
         fallbackCheck: @escaping @MainActor () -> Bool, cacheRefreshInterval: TimeInterval = 15) {
        self.refreshInterval = cacheRefreshInterval
        self.route = route
        self.direct = direct
        self.normalProvider = nil
        self.cloud = cloud
        self.journal = journal
        self.identity = identity
        self.identityCheck = identityCheck
        self.fallbackCheck = fallbackCheck
    }

    init(route: BridgeRouteIdentity, normalProvider: @escaping @MainActor () async throws -> TaskManagerAPI,
         cloud: any BridgeClientTransport, journal: BridgeJournal, identity: String,
         identityCheck: @escaping @MainActor () -> String?, fallbackCheck: @escaping @MainActor () -> Bool,
         initialOutageCooldown: TimeInterval = 15, cacheRefreshInterval: TimeInterval = 15) {
        self.refreshInterval = cacheRefreshInterval
        self.route = route
        self.direct = nil
        self.normalProvider = normalProvider
        self.cloud = cloud
        self.journal = journal
        self.identity = identity
        self.identityCheck = identityCheck
        self.fallbackCheck = fallbackCheck
        self.mode = .offline
        self.directProbeAfter = Date().addingTimeInterval(initialOutageCooldown)
    }

    private func configuredClient() async throws -> TaskManagerAPI {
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
        guard Date() >= directProbeAfter || mode == .connected else { return nil }
        guard await checkNormalRoute() else { return nil }
        return direct
    }

    func currentMode() async -> String {
        if mode != .connected, await identityCheck() != identity {
            invalidateReads()
            directProbeAfter = .distantPast
            mode = .offline
        }
        if mode == .offline, directProbeAfter != .distantPast,
           readCache.values.contains(where: { Date().timeIntervalSince($0.collected) < staleLifetime }) {
            return "cached"
        }
        return mode.rawValue
    }

    /// A user opening a direct-only WebView can recheck the configured path
    /// without submitting a CloudKit request or bypassing auth.
    func checkNormalRoute() async -> Bool {
        do {
            try await configuredClient().checkConnection()
            mode = .connected; directProbeAfter = .distantPast; invalidateReads(rejectEarlierSnapshots: false)
            return true
        } catch {
            if BridgeFailureClassifier.classify(error) == .networkUnavailable {
                directProbeAfter = Date().addingTimeInterval(45)
            } else { mode = .offline; directProbeAfter = .distantPast; invalidateReads() }
            return false
        }
    }

    func perform(_ call: TaskManagerAPI.ResourceCall) async throws -> TaskManagerAPI.ResourceResult {
        let isRead = call.httpMethod.uppercased() == "GET" ||
            (BridgeCallMapping.operation(call).map { !$0.0.isMutation } ?? false)
        // Before dispatch, refuse a mutation for a session whose earlier
        // bridged send is still uncertain even after the direct route recovers.
        if !isRead {
            do {
                try await journal.assertNoUnresolvedMutation(serverID: route.serverID,
                                                             sessionID: BridgeCallMapping.sessionID(call))
            } catch BridgeJournalError.unresolved(let id) {
                // A retry click may belong to the old pending message.
                // Reconcile its original receipt; even if now completed, do
                // not turn this same click into a second server mutation.
                if await identityCheck() == identity,
                   let ticket = try? await journal.entries(for: route).first(where: { $0.id == id })?.ticket {
                    _ = try? await cloud.reconcile(ticket)
                }
                throw BridgeJournalError.unresolved(id)
            }
            invalidateReads()
        }
        // Prevent an in-flight or warm pre-mutation read from being reused
        // after the operation returns, including an uncertain result.
        defer { if !isRead { invalidateReads() } }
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
        if mode != .connected && Date() < directProbeAfter {
            return try await throughBridge(call)
        }
        if !isRead {
            // A preflight GET is safe to route around. Once the actual direct
            // mutation has been sent, its error is returned unchanged and
            // this method never sends a bridge copy.
            let connected: TaskManagerAPI
            do {
                connected = try await configuredClient()
                try await connected.checkConnection()
                mode = .connected
                directProbeAfter = .distantPast
            } catch {
                guard BridgeFailureClassifier.classify(error) == .networkUnavailable else {
                    mode = .offline; directProbeAfter = .distantPast; invalidateReads(); throw error
                }
                if mode == .connected { mode = .offline }
                directProbeAfter = Date().addingTimeInterval(45)
                return try await throughBridge(call)
            }
            return try await connected.directResourceResponse(call)
        }
        let beforeRead = cacheGeneration
        let readStarted = Date()
        do {
            let response = try await configuredClient().directResourceResponse(call)
            mode = (response.status == 401 || response.status == 403) ? .offline : .connected
            directProbeAfter = .distantPast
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
                mode = .offline; directProbeAfter = .distantPast; invalidateReads(); throw error
            }
            if mode == .connected { mode = .offline }
            directProbeAfter = Date().addingTimeInterval(45)
            return try await throughBridge(call)
        }
    }

    func download(_ call: TaskManagerAPI.DownloadCall) async throws {
        if mode == .connected || Date() >= directProbeAfter {
            do {
                try await configuredClient().directDownloadResource(call)
                mode = .connected; directProbeAfter = .distantPast
                return
            } catch {
                guard BridgeFailureClassifier.classify(error) == .networkUnavailable else {
                    mode = .offline; directProbeAfter = .distantPast; invalidateReads(); throw error
                }
                if mode == .connected { mode = .offline }
                directProbeAfter = Date().addingTimeInterval(45)
            }
        }
        guard await identityCheck() == identity, await fallbackCheck() else {
            mode = .offline; throw BridgeRoutingError.unavailable
        }
        guard let spec = BridgeCallMapping.attachment(call) ?? BridgeCallMapping.mailAttachment(call)
        else { throw BridgeRoutingError.unsupported }
        let handle: BridgePendingHandle
        do { handle = try await cloud.prepare(route: route, operation: .downloadFile, payload: .init(download: spec)) }
        catch { mode = .offline; throw error }
        guard await identityCheck() == identity, await fallbackCheck() else { throw BridgeRoutingError.accountChanged }
        let reply: BridgeReplyEnvelope
        do {
            try await cloud.submit(handle)
            reply = try await cloud.awaitResult(handle, wait: 120)
        } catch { mode = .offline; throw error }
        try await ensureBridgeStillAuthorized()
        guard reply.state == .succeeded, let receipt = reply.attachment else { throw BridgeClientIssue.invalidResponse }
        // Decrypt to a unique protected staging file. An account or profile
        // change during the asset fetch must not publish the downloaded file.
        let stage = call.destination.deletingLastPathComponent().appendingPathComponent(".bridge-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: stage) }
        try await cloud.downloadAsset(handle, receipt: receipt, destination: stage)
        try await ensureBridgeStillAuthorized()
        try FileManager.default.moveItem(at: stage, to: call.destination)
        mode = .bridged
        try? await cloud.acknowledge(handle)
    }

    private func ensureBridgeStillAuthorized() async throws {
        guard await identityCheck() == identity else {
            mode = .offline; invalidateReads()
            throw BridgeRoutingError.accountChanged
        }
        guard await fallbackCheck() else {
            mode = .offline; invalidateReads()
            throw BridgeRoutingError.unavailable
        }
    }

    private func throughBridge(_ call: TaskManagerAPI.ResourceCall) async throws -> TaskManagerAPI.ResourceResult {
        try await ensureBridgeStillAuthorized()
        guard let (operation, payload) = BridgeCallMapping.operation(call) else { throw BridgeRoutingError.unsupported }
        guard !operation.isMutation else {
            return try await executeBridge(operation: operation, payload: payload, timeout: call.timeout)
        }
        let key = try readKey(call, operation: operation, payload: payload)
        let cacheable = cacheable(call, operation: operation, payload: payload)
        let now = Date()
        let generation = cacheGeneration
        if cacheable, let cached = readCache[key], now.timeIntervalSince(cached.collected) < allowedCacheAge(payload) {
            let probeDue = now >= directProbeAfter
            if (now >= cached.refreshAfter || probeDue || cached.result.headers["X-TM-Bridge-Partial"] == "1"), inFlightReads[key] == nil,
               (refreshBackoff[key] ?? .distantPast) <= now {
                _ = startRead(call, operation: operation, payload: payload, key: key,
                              generation: generation, cached: cached, cacheable: true)
            }
            return cached.result
        }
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
        let reads = sessions.flatMap(BridgeReadCachePolicy.activeReads) + BridgeReadCachePolicy.layeredLists
        warmingRoster = Task {
            defer { if self.cacheGeneration == generation { self.warmingRoster = nil } }
            for offset in stride(from: 0, to: reads.count, by: 24) {
                guard !Task.isCancelled, self.cacheGeneration == generation,
                      (try? await self.ensureBridgeStillAuthorized()) != nil else { return }
                await self.cloud.prefetch(route: self.route, reads: Array(reads[offset..<min(reads.count, offset + 24)]),
                                          collectedAfter: self.snapshotAfter)
            }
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
            do {
                let (result, collected) = try await self.freshRead(call, operation: operation, payload: payload,
                    cacheable: cacheable, previousCollection: cached?.collected,
                    forceFull: cached?.result.headers["X-TM-Bridge-Partial"] == "1")
                try await self.ensureBridgeStillAuthorized()
                guard self.cacheGeneration == generation, !Task.isCancelled else { throw CancellationError() }
                self.refreshBackoff[key] = nil
                if result.status == 401 || result.status == 403 {
                    self.invalidateReads()
                    self.directProbeAfter = .distantPast
                } else if cacheable {
                    self.cacheResult(result, key: key, collected: collected,
                        active: self.isActivePresentation(call, operation: operation, payload: payload), read: payload.nativeRead)
                    if payload.nativeRead?.resource == .sessions {
                        self.prewarmRoster(result.data, generation: generation)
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
        if previousCollection != nil, Date() >= directProbeAfter {
            directProbeAfter = Date().addingTimeInterval(60)
            do {
                let started = Date()
                let result = try await configuredClient().directResourceResponse(call)
                if result.status == 401 || result.status == 403 {
                    mode = .offline; directProbeAfter = .distantPast
                } else { mode = .connected; directProbeAfter = .distantPast }
                return (result, started)
            } catch {
                guard BridgeFailureClassifier.classify(error) == .networkUnavailable else {
                    mode = .offline; directProbeAfter = .distantPast; invalidateReads(); throw error
                }
            }
        }
        if isActivePresentation(call, operation: operation, payload: payload),
           let snapshot = try? await cloud.activeRead(route: route, operation: operation, payload: payload,
                    collectedAfter: max(snapshotAfter, previousCollection ?? .distantPast)) {
            try await ensureBridgeStillAuthorized()
            mode = .bridged
            return ((200, snapshot.data, snapshot.partial == true ? ["X-TM-Bridge-Partial": "1"] : [:]), snapshot.collected)
        }
        if cacheable, !forceFull, let snapshot = try? await cloud.warmRead(route: route, operation: operation, payload: payload,
                       collectedAfter: max(snapshotAfter, previousCollection ?? .distantPast)),
           previousCollection == nil || snapshot.partial != true {
            try await ensureBridgeStillAuthorized()
            mode = .bridged
            return ((200, snapshot.data, snapshot.partial == true ? ["X-TM-Bridge-Partial": "1"] : [:]), snapshot.collected)
        }
        let started = Date()
        return (try await executeBridge(operation: operation, payload: payload, timeout: call.timeout), started)
    }

    private func executeBridge(operation: BridgeOperation, payload: BridgePayload,
                               timeout: TimeInterval) async throws -> TaskManagerAPI.ResourceResult {
        try Task.checkCancellation()
        let handle: BridgePendingHandle
        do { handle = try await cloud.prepare(route: route, operation: operation, payload: payload) }
        catch { mode = .offline; throw error }
        // Re-check both just before creating a request. An account switch or
        // changed server opt-in between discovery and send is not permission.
        guard await identityCheck() == identity, await fallbackCheck() else {
            mode = .offline; throw BridgeRoutingError.accountChanged
        }
        try Task.checkCancellation()
        let reply: BridgeReplyEnvelope
        do {
            try await cloud.submit(handle)
            reply = try await cloud.awaitResult(handle, wait: max(60, timeout))
        } catch { mode = .offline; throw error }
        try await ensureBridgeStillAuthorized()
        switch reply.state {
        case .succeeded:
            guard let response = reply.response, let status = reply.httpStatus, (200..<300).contains(status)
            else { throw BridgeClientIssue.invalidResponse }
            if operation.isMutation {
                try? await cloud.acknowledge(handle)
                try await ensureBridgeStillAuthorized()
            } else {
                Task {
                    guard (try? await self.ensureBridgeStillAuthorized()) != nil else { return }
                    try? await self.cloud.acknowledge(handle)
                }
            }
            mode = .bridged
            return (status, response, [:])
        case .failed:
            mode = .offline
            try? await cloud.acknowledge(handle)
            if let status = reply.httpStatus, !(200..<300).contains(status) {
                return (status, Data(), [:])
            }
            throw BridgeClientIssue.invalidResponse
        case .expired:
            mode = .offline
            try? await cloud.acknowledge(handle)
            throw BridgeClientIssue.expired
        case .uncertain:
            mode = .offline
            // Keep durable evidence; user reconciliation is required.
            throw BridgeClientIssue.resultUncertain(reply.requestID)
        default:
            mode = .offline
            throw BridgeClientIssue.resultPending(reply.requestID)
        }
    }
}
