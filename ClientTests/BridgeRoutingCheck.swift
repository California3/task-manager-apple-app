import Foundation

private final class RouteFixture: URLProtocol, @unchecked Sendable {
    enum Behavior { case connected, offline, unauthorized, untrusted, writeTimeout, delayedReadFailure }
    static let lock = NSLock()
    nonisolated(unsafe) static var behavior: Behavior = .connected
    nonisolated(unsafe) static var writes = 0
    nonisolated(unsafe) static var allRequests = 0
    nonisolated(unsafe) static var healthDelay: TimeInterval = 0
    nonisolated(unsafe) static var delayedReadStarted = false
    nonisolated(unsafe) static var pendingDelayedRead: RouteFixture?
    static func hasDelayedRead() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return delayedReadStarted
    }
    static func releaseDelayedRead() {
        lock.lock()
        let request = pendingDelayedRead
        pendingDelayedRead = nil
        lock.unlock()
        if let request { request.client?.urlProtocol(request, didFailWithError: URLError(.notConnectedToInternet)) }
    }

    static func reset(_ value: Behavior, healthDelay delay: TimeInterval = 0) {
        lock.lock(); defer { lock.unlock() }
        behavior = value; writes = 0; allRequests = 0; healthDelay = delay
        delayedReadStarted = false
    }
    static func countRequests() -> Int {
        lock.lock(); defer { lock.unlock() }; return allRequests
    }
    static func countWrites() -> Int {
        lock.lock(); defer { lock.unlock() }
        return writes
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.allRequests += 1
        let value = Self.behavior
        let delay = Self.healthDelay
        let method = request.httpMethod ?? "GET"
        if method != "GET" { Self.writes += 1 }
        if value == .delayedReadFailure && method == "GET" && request.url?.path != "/api/health" {
            Self.delayedReadStarted = true
            Self.pendingDelayedRead = self
            Self.lock.unlock()
            return
        }
        Self.lock.unlock()
        if request.url?.path == "/api/health", delay > 0 { Thread.sleep(forTimeInterval: delay) }
        let response: Int
        switch value {
        case .offline:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        case .untrusted:
            client?.urlProtocol(self, didFailWithError: URLError(.serverCertificateUntrusted)); return
        case .writeTimeout where method != "GET":
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return
        case .unauthorized: response = 401
        default: response = 200
        }
        let json = request.url?.path == "/api/health" ? #"{"ok":true,"known_statuses":[]}"# :
            method == "GET" ? #"{"sessions":[]}"# : #"{"ok":true}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: response,
                                      httpVersion: nil, headerFields: ["Content-Type":"application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private actor FakeBridge: BridgeClientTransport {
    private let bridgeID = UUID()
    private let journal: BridgeJournal
    private(set) var submissions = 0
    private(set) var reads = 0
    private(set) var writes = 0
    private var pending = false
    private var receiptOnReconciliation = false
    func releaseReceiptOnReconciliation() { receiptOnReconciliation = true }
    private var readBody = Data(#"{"sessions":[]}"#.utf8)
    private var readDelay: TimeInterval = 0
    private var readAsset = false
    func enableReadAsset() { readAsset = true }
    private var warmed: BridgeReadSnapshot.Entry?
    private var active: BridgeReadSnapshot.Entry?
    private(set) var warmHits = 0
    private(set) var prefetched: [BridgeNativeRead] = []
    func prefetch(route: BridgeRouteIdentity, reads: [BridgeNativeRead], collectedAfter: Date) async { prefetched += reads }

    func setRead(_ value: String, delay: TimeInterval = 0) {
        readBody = Data(value.utf8); readDelay = delay
    }
    func setWarm(_ entry: BridgeReadSnapshot.Entry) { warmed = entry }
    func setActive(_ entry: BridgeReadSnapshot.Entry) { active = entry }
    func activeRead(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload,
                    collectedAfter: Date) async throws -> BridgeReadSnapshot.Entry? {
        guard let active, active.collected >= collectedAfter,
              active.key == (try? BridgeReadCachePolicy.key(operation, payload)) else { return nil }
        return active
    }
    func warmRead(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload,
                  collectedAfter: Date) async throws -> BridgeReadSnapshot.Entry? {
        guard let warmed, warmed.collected >= collectedAfter,
              warmed.key == (try? BridgeReadCachePolicy.key(operation, payload)) else { return nil }
        warmHits += 1
        return warmed
    }
    private var onResult: (@MainActor @Sendable () -> Void)?
    private var onDownload: (@MainActor @Sendable () -> Void)?

    init(journal: BridgeJournal) { self.journal = journal }
    func holdPending() { pending = true }
    func count() -> Int { submissions }
    func beforeResult(_ action: @escaping @MainActor @Sendable () -> Void) { onResult = action }
    func beforeDownload(_ action: @escaping @MainActor @Sendable () -> Void) { onDownload = action }

    func prepare(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload) async throws -> BridgePendingHandle {
        return .init(request: .init(route: route, bridgeID: bridgeID, operation: operation, payload: payload))
    }
    func submit(_ handle: BridgePendingHandle) async throws {
        let ticket = BridgeTicket(handle.request)
        if ticket.operation.isMutation {
            try await journal.reserve(ticket)
            try await journal.markSubmitted(ticket.id)
            writes += 1
        } else { reads += 1 }
        submissions += 1
    }
    func awaitResult(_ handle: BridgePendingHandle, wait: TimeInterval) async throws -> BridgeReplyEnvelope {
        let req = handle.request
        if pending { throw BridgeClientIssue.resultPending(req.requestID) }
        if !req.operation.isMutation, readDelay > 0 {
            try await Task.sleep(for: .seconds(readDelay))
        }
        var reply = BridgeReplyEnvelope(requestID: req.requestID, route: req.route, bridgeID: req.bridgeID,
                        state: .succeeded, httpStatus: 200,
                        response: req.operation == .nativeRead && readAsset ? nil : (req.operation.isMutation ? Data(#"{"ok":true}"#.utf8) : readBody), completed: Date())
        if req.operation == .nativeRead && readAsset {
            reply.attachment = BridgeAttachmentReceipt(bytes: 7, chunks: 1, sha256: String(repeating: "a", count: 64))
        }
        if req.operation == .downloadFile {
            reply.attachment = BridgeAttachmentReceipt(bytes: 7, chunks: 1, sha256: String(repeating: "a", count: 64))
        }
        if req.operation.isMutation {
            try await journal.recordReceipt(id: req.requestID, state: reply.state,
                                            httpStatus: reply.httpStatus, completed: reply.completed)
        }
        if let onResult { await onResult() }
        return reply
    }
    func reconcile(_ ticket: BridgeTicket) async throws -> BridgeReplyEnvelope? {
        guard receiptOnReconciliation else { return nil }
        let reply = BridgeReplyEnvelope(requestID: ticket.id, route: ticket.route, bridgeID: ticket.bridgeID,
                                        state: .succeeded, httpStatus: 200,
                                        response: Data(#"{"ok":true}"#.utf8), completed: Date())
        try await journal.recordReceipt(id: ticket.id, state: reply.state,
                                        httpStatus: reply.httpStatus, completed: reply.completed)
        return reply
    }
    func acknowledge(_ handle: BridgePendingHandle) async throws {}
    func downloadAsset(_ handle: BridgePendingHandle, receipt: BridgeAttachmentReceipt, destination: URL) async throws {
        guard handle.request.operation == .downloadFile || (handle.request.operation == .nativeRead && readAsset), receipt.bytes == 7 else { throw BridgeClientIssue.invalidResponse }
        try Data("fixture".utf8).write(to: destination)
        if let onDownload { await onDownload() }
    }
}

@main struct BridgeRoutingCheck {
    @MainActor static func main() async throws {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let url = URL(string: "https://synthetic.invalid")!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteFixture.self]
        let client = TaskManagerAPI(baseURL: url, token: "fixture", transport: URLSession(configuration: configuration))
        // Public request construction must preserve the display-only bit.
        // Default calls remain live, and a status hint never calls the auth mode provider.
        let presentationClient = client.withResourceRouter({ call in
            (200, Data([call.bridgePresentationOnly ? 1 : 0]), [:])
        }, mode: { "connected" }, presentationMode: { "cached" })
        let presentation = try await presentationClient.resourceResponse(["api", "claudes", "fixture"],
            query: [], method: "GET", body: nil, contentType: nil, headers: [:],
            rawText: false, bridgePresentationOnly: true)
        let control = try await presentationClient.resourceResponse(["api", "claudes", "fixture"],
            query: [], method: "GET", body: nil, contentType: nil, headers: [:], rawText: false)
        let hint = await presentationClient.presentationRouteMode()
        let live = await presentationClient.currentRouteMode()
        precondition(presentation.data == Data([1]) && control.data == Data([0]))
        precondition(hint == "cached" && live == "connected")
        print("PASS resource construction distinguishes presentation and live authorization")
        let identity = String(repeating: "a", count: 64)
        let route = BridgeRouteIdentity(serverID: UUID(), credentialScope: identity)
        // Repeated passive status updates must not touch identity/Keychain
        // providers, but the authoritative poll must still revalidate both.
        var identityChecks = 0
        var fallbackChecks = 0
        let hintJournal = BridgeJournal(file: temporary.appendingPathComponent("passive-hint"))
        let hintCoordinator = BridgeRouteCoordinator(route: route, direct: client,
            cloud: FakeBridge(journal: hintJournal), journal: hintJournal,
            identity: identity, identityCheck: { identityChecks += 1; return identity },
            fallbackCheck: { fallbackChecks += 1; return true })
        _ = await hintCoordinator.currentMode()
        let initialIdentityChecks = identityChecks
        let initialFallbackChecks = fallbackChecks
        precondition(initialIdentityChecks > 0 && initialFallbackChecks > 0)
        for _ in 0..<200 { _ = await hintCoordinator.presentationMode() }
        precondition(identityChecks == initialIdentityChecks && fallbackChecks == initialFallbackChecks,
            "Passive presentation must not revalidate credentials.")
        _ = await hintCoordinator.currentMode()
        precondition(identityChecks > initialIdentityChecks && fallbackChecks > initialFallbackChecks)
        print("PASS 200 passive route status reads invoke zero identity or fallback providers")
        let read = TaskManagerAPI.ResourceCall(segments: ["api","claudes"], query: [], method: "GET",
                   body: nil, contentType: nil, headers: [:], rawText: false, timeout: 1, includeToken: true)
        let send = TaskManagerAPI.ResourceCall(segments: ["api","claudes","sid","sdk","message"], query: [], method: nil,
                   body: Data(#"{"text":"fixture"}"#.utf8), contentType: nil, headers: [:], rawText: false, timeout: 1, includeToken: true)
        // Explicit selection is independent of direct transport health.
        RouteFixture.reset(.connected)
        let explicitJournal = BridgeJournal(file: temporary.appendingPathComponent("explicit-bridge"))
        let explicitCloud = FakeBridge(journal: explicitJournal)
        var selected = true
        let explicit = BridgeRouteCoordinator(bridgeOnly: route, cloud: explicitCloud, journal: explicitJournal,
            identity: identity, identityCheck: { identity }, authorized: { selected }, cacheRefreshInterval: 0)
        let explicitAPI = client.withResourceRouter({ try await explicit.perform($0) },
            mode: { await explicit.currentMode() }, deferred: true)
            .asExplicitBridge { selected = false }
        let directAvailable = await explicit.checkNormalRoute()
        let directResolved = await explicit.resolvedNormalClient()
        let materialized = await explicitAPI.materializedNormalRoute()
        let rawAvailable = await explicitAPI.normalRouteAvailable()
        precondition(!directAvailable && directResolved == nil && materialized == nil && !rawAvailable)
        do { _ = try await explicitAPI.directResourceResponse(read); fatalError("explicit client exposed direct transport") }
        catch {}
        _ = try await explicit.perform(read)
        _ = await explicit.currentMode()
        _ = try await explicit.perform(read)
        let explicitMode = await explicit.currentMode()
        precondition(explicitMode == "bridged")
        precondition(RouteFixture.countRequests() == 0)
        _ = try await explicit.perform(send)
        precondition(RouteFixture.countRequests() == 0)
        let explicitWrites = await explicitCloud.writes
        precondition(explicitWrites == 1)
        selected = false
        do { _ = try await explicit.perform(send); fatalError("revoked selection dispatched") } catch {}
        let revokedWrites = await explicitCloud.writes
        precondition(revokedWrites == 1 && RouteFixture.countRequests() == 0)
        print("PASS explicit Bridge never resolves, probes, or sends on normal transport; revoked selection cannot send")
        // A submitted-but-unconfirmed Bridge write never replays through
        // either transport, even when the normal endpoint is healthy.
        RouteFixture.reset(.connected)
        let pendingJournal = BridgeJournal(file: temporary.appendingPathComponent("explicit-pending"))
        let pendingCloud = FakeBridge(journal: pendingJournal)
        let pendingExplicit = BridgeRouteCoordinator(bridgeOnly: route, cloud: pendingCloud, journal: pendingJournal,
            identity: identity, identityCheck: { identity }, authorized: { true })
        await pendingCloud.holdPending()
        do { _ = try await pendingExplicit.perform(send); fatalError("pending write succeeded") } catch {}
        let submittedWrites = await pendingCloud.writes
        precondition(submittedWrites == 1)
        do { _ = try await pendingExplicit.perform(send); fatalError("uncertain write replayed") } catch {}
        let repeatWrites = await pendingCloud.writes
        precondition(repeatWrites == 1)
        let pendingFence = LegacyBridgeDirectFence(journal: pendingJournal, serverID: route.serverID)
        let normalAfterBridge = client.withDirectMutationFence { try await pendingFence.check($0) }
        do { _ = try await normalAfterBridge.directResourceResponse(send); fatalError("switch bypassed pending write fence") } catch {}
        precondition(RouteFixture.countRequests() == 0)
        print("PASS uncertain Bridge write stays fenced after manual switch to a healthy Normal route")
        let otherAccountRename = TaskManagerAPI.ResourceCall(segments: ["api","claudes","sid"], query: [], method: "PATCH",
            body: Data(#"{"title":"next"}"#.utf8), contentType: nil, headers: [:], rawText: false, timeout: 1, includeToken: true)
        try await pendingFence.check(otherAccountRename) // narrow verified normal metadata exception
        do { try await pendingFence.checkStrict(otherAccountRename); fatalError("prior Bridge receipt bypassed by other-account metadata write") }
        catch {}
        try await pendingFence.checkStrict(read)
        print("PASS another Bridge identity cannot bypass an unresolved prior ledger with metadata setters")


        // An ordinary client does not invoke any Bridge operation, even on outage.
        RouteFixture.reset(.offline)
        do { _ = try await client.directResourceResponse(read); fatalError("offline normal route read succeeded") } catch {}
        precondition(RouteFixture.countRequests() == 1)
        let bridgeWritesAfterNormalFailure = await explicitCloud.writes
        precondition(bridgeWritesAfterNormalFailure == 1)
        print("PASS normal connection does not dispatch through Bridge on outage")
        let revokedNormal = client.withNormalSelectionLease()
        revokedNormal.revokeConnectionSelection()
        RouteFixture.reset(.connected)
        do { _ = try await revokedNormal.directResourceResponse(read); fatalError("revoked normal sent") } catch {}
        precondition(RouteFixture.countRequests() == 0)
        print("PASS route switching revokes the previous normal client's request lease")

        func fixture(_ name: String) -> (BridgeRouteCoordinator, FakeBridge, BridgeJournal) {
            let journal = BridgeJournal(file: temporary.appendingPathComponent(name))
            let bridge = FakeBridge(journal: journal)
            let coordinator = BridgeRouteCoordinator(route: route, direct: client, cloud: bridge, journal: journal,
                identity: identity, identityCheck: { identity }, fallbackCheck: { true })
            return (coordinator, bridge, journal)
        }
        // Real AES-GCM persistence under deterministic test key, sandboxed
        // directory only: no Keychain account or live CloudKit required.
        let diskRoot = temporary.appendingPathComponent("disk")
        let credential = Data("synthetic credential".utf8)
        let testKey = Data(repeating: 7, count: 32)
        let disk = BridgePresentationDisk(identity: identity, route: route, credential: credential,
                                          root: diskRoot, testKey: testKey)!
        let key = Data("private test session id".utf8)
        let body = Data("confidential transcript marker".utf8)
        let now = Date()
        disk.save(.init(key: key, data: body, collected: now))
        precondition(disk.load(key, after: .distantPast, age: 60)?.data == body)
        let reopened = BridgePresentationDisk(identity: identity, route: route, credential: credential,
                                              root: diskRoot, testKey: testKey)!
        precondition(reopened.load(key, after: .distantPast, age: 60)?.data == body)
        let other = BridgePresentationDisk(identity: "another", route: route, credential: credential,
                                          root: diskRoot, testKey: testKey)!
        let rotated = BridgePresentationDisk(identity: identity, route: route, credential: Data("new".utf8),
                                            root: diskRoot, testKey: testKey)!
        let differentRoute = BridgePresentationDisk(identity: identity,
            route: .init(serverID: UUID(), credentialScope: identity), credential: credential,
            root: diskRoot, testKey: testKey)!
        precondition(differentRoute.load(key, after: .distantPast, age: 60) == nil)
        precondition(other.load(key, after: .distantPast, age: 60) == nil)
        precondition(rotated.load(key, after: .distantPast, age: 60) == nil)
        let directory = diskRoot.appendingPathComponent("TaskManagerBridgePresentation-v1")
        let file = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first!
        let ciphertext = try Data(contentsOf: file)
        precondition(ciphertext.range(of: body) == nil && !file.lastPathComponent.contains("private test"))
        var corrupt = ciphertext; corrupt[corrupt.startIndex] ^= 0xff
        try corrupt.write(to: file)
        precondition(disk.load(key, after: .distantPast, age: 60) == nil)
        disk.save(.init(key: key, data: body, collected: now.addingTimeInterval(-120)))
        precondition(disk.load(key, after: .distantPast, age: 60) == nil)
        let cutoff = now.addingTimeInterval(30)
        disk.clear(after: cutoff)
        reopened.save(.init(key: key, data: body, collected: now))
        precondition(reopened.load(key, after: .distantPast, age: 60) == nil)
        precondition(abs(reopened.cutoff.timeIntervalSince(cutoff)) < 0.1)
        let futureKey = Data("future".utf8)
        other.save(.init(key: futureKey, data: body, collected: now.addingTimeInterval(120)))
        precondition(other.load(futureKey, after: .distantPast, age: 300) == nil)
        other.save(.init(key: key, data: body, collected: now))
        other.clear()
        precondition(other.load(key, after: .distantPast, age: 300) == nil)
        print("PASS device-local encrypted disk cache, account and credential scoping, tamper/TTL/mutation cutoffs")
        var f = fixture("connected")
        RouteFixture.reset(.connected)
        let connected = try await f.0.perform(read)
        precondition(connected.status == 200)
        let directCount = await f.1.count()
        precondition(directCount == 0)
        f = fixture("offline")
        RouteFixture.reset(.offline)
        let response = try await f.0.perform(read)
        precondition(response.status == 200)
        _ = try await f.0.perform(read)
        let bridgedCount = await f.1.count()
        let mode = await f.0.currentMode()
        precondition(bridgedCount == 1 && mode == "bridged")
        let assetFixture = fixture("read-asset")
        await assetFixture.1.enableReadAsset()
        let large = try await assetFixture.0.perform(read)
        precondition(large.data == Data("fixture".utf8))
        print("PASS bounded read-only queued asset retrieval")
        // A warm list is returned without creating a request; stale reads
        // return immediately, then a delayed refresh updates the cache.
        let cacheJournal = BridgeJournal(file: temporary.appendingPathComponent("cache"))
        let cachedBridge = FakeBridge(journal: cacheJournal)
        let cached = BridgeRouteCoordinator(route: route, direct: client, cloud: cachedBridge,
            journal: cacheJournal, identity: identity, identityCheck: { identity },
            fallbackCheck: { true }, cacheRefreshInterval: 0.1)
        let mapping = BridgeCallMapping.operation(read)!
        let warmKey = try BridgeReadCachePolicy.key(mapping.0, mapping.1)
        await cachedBridge.setWarm(.init(key: warmKey, data: Data("warm".utf8), collected: Date()))
        let warm = try await cached.perform(read)
        let initialSubmissions = await cachedBridge.count()
        precondition(warm.data == Data("warm".utf8) && initialSubmissions == 0)
        // Mutation invalidates all previous warm/cache entries.
        _ = try await cached.perform(send)
        await cachedBridge.setRead("first")
        let first = try await cached.perform(read)
        precondition(first.data == Data("first".utf8))
        await cachedBridge.setRead("second", delay: 0.4)
        try await Task.sleep(for: .milliseconds(120))
        let clock = ContinuousClock()
        let start = clock.now
        let stale = try await cached.perform(read)
        precondition(stale.data == Data("first".utf8) && start.duration(to: clock.now) < .milliseconds(200))
        _ = try await cached.perform(read)
        try await Task.sleep(for: .milliseconds(430))
        let refreshed = try await cached.perform(read)
        precondition(refreshed.data == Data("second".utf8))
        let cachedSubmissions = await cachedBridge.count()
        precondition(cachedSubmissions == 3, "one mutation + two reads; no duplicate refresh")
        print("PASS warm snapshot, mutation invalidation, cache-first refresh and deduplication")

        // A status-only foreground monitor recovers an idle ordinary route;
        // a slow health check cannot block the status getter, and a late
        // CloudKit receipt cannot roll the new direct mode back.
        let recoveryJournal = BridgeJournal(file: temporary.appendingPathComponent("automatic-recovery"))
        let recoveryCloud = FakeBridge(journal: recoveryJournal)
        let recovering = BridgeRouteCoordinator(route: route, direct: client, cloud: recoveryCloud,
            journal: recoveryJournal, identity: identity, identityCheck: { identity },
            fallbackCheck: { true }, outageCooldown: 0.3)
        await recoveryCloud.setWarm(.init(key: warmKey, data: Data("warm".utf8), collected: Date()))
        RouteFixture.reset(.offline)
        let initial = try await recovering.perform(read)
        precondition(initial.data == Data("warm".utf8))
        await recoveryCloud.setRead("late bridge", delay: 1.2)
        let slowRead = TaskManagerAPI.ResourceCall(segments: ["api","tasks"], query: [],
            method: "GET", body: nil, contentType: nil, headers: [:], rawText: false, timeout: 1,
            includeToken: true)
        let older = Task { try await recovering.perform(slowRead) }
        try await Task.sleep(for: .milliseconds(80))
        let initiated = await recoveryCloud.count()
        precondition(initiated == 1, "read should already be waiting on Bridge")
        RouteFixture.reset(.connected, healthDelay: 0.25)
        try await Task.sleep(for: .milliseconds(260))
        let recoveryClock = ContinuousClock(), probeStarted = recoveryClock.now
        let beforeProbe = await recovering.currentMode()
        precondition(beforeProbe == "bridged" && probeStarted.duration(to: recoveryClock.now) < .milliseconds(150))
        try await Task.sleep(for: .milliseconds(400))
        let recoveredMode = await recovering.currentMode()
        precondition(recoveredMode == "connected")
        let late = try await older.value
        precondition(late.data == Data("late bridge".utf8))
        let afterLate = await recovering.currentMode()
        precondition(afterLate == "connected", "late Bridge result must not overwrite direct recovery")
        let directAfterRecovery = try await recovering.perform(read)
        let submissionsAfterRecovery = await recoveryCloud.count()
        precondition(directAfterRecovery.data == Data(#"{"sessions":[]}"#.utf8) && submissionsAfterRecovery == 1)
        RouteFixture.reset(.offline)

        // A disabled Bridge must not permanently suppress direct recovery.
        let disabledJournal = BridgeJournal(file: temporary.appendingPathComponent("disabled-fallback-recovery"))
        let disabledCloud = FakeBridge(journal: disabledJournal)
        let disabled = BridgeRouteCoordinator(route: route, direct: client, cloud: disabledCloud,
            journal: disabledJournal, identity: identity, identityCheck: { identity },
            fallbackCheck: { false }, outageCooldown: 0.05)
        do { _ = try await disabled.perform(read); preconditionFailure("disabled fallback accepted") }
        catch BridgeRoutingError.unavailable { }
        RouteFixture.reset(.connected)
        try await Task.sleep(for: .milliseconds(80))
        _ = await disabled.currentMode()
        try await Task.sleep(for: .milliseconds(150))
        let disabledRecovered = await disabled.currentMode()
        let disabledSubmissions = await disabledCloud.count()
        precondition(disabledRecovered == "connected" && disabledSubmissions == 0,
                     "configured path must recover without enabling Bridge")
        RouteFixture.reset(.offline)
        print("PASS direct recovery with disabled Bridge and no CloudKit submission")

        // A passive failure can set a 45-second outage cooldown. A new
        // deliberate send immediately after network restoration must not
        // wait for that polling timer or be forced down the Bridge route.
        let immediateJournal = BridgeJournal(file: temporary.appendingPathComponent("immediate-send"))
        let immediateCloud = FakeBridge(journal: immediateJournal)
        let immediate = BridgeRouteCoordinator(route: route, direct: client, cloud: immediateCloud,
            journal: immediateJournal, identity: identity, identityCheck: { identity },
            fallbackCheck: { false }, outageCooldown: 45)
        RouteFixture.reset(.offline)
        do { _ = try await immediate.perform(read); preconditionFailure("disabled fallback accepted") }
        catch BridgeRoutingError.unavailable { }
        RouteFixture.reset(.connected)
        let immediateSent = try await immediate.perform(send)
        let immediateCloudCount = await immediateCloud.count()
        precondition(immediateSent.status == 200 && RouteFixture.countWrites() == 1 && immediateCloudCount == 0,
                     "explicit send rechecks recovered direct route during passive cooldown")
        RouteFixture.reset(.offline)
        print("PASS immediate explicit send recovers direct path during passive cooldown")

        // A stale direct failure must not erase the newer direct success
        // or send another operation through CloudKit.
        let staleJournal = BridgeJournal(file: temporary.appendingPathComponent("stale-direct-failure"))
        let staleCloud = FakeBridge(journal: staleJournal)
        let staleDirect = BridgeRouteCoordinator(route: route, direct: client, cloud: staleCloud,
            journal: staleJournal, identity: identity, identityCheck: { identity },
            fallbackCheck: { true }, outageCooldown: 45)
        RouteFixture.reset(.delayedReadFailure)
        let oldRead = Task { try await staleDirect.perform(read) }
        for _ in 0..<100 {
            if RouteFixture.hasDelayedRead() { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(RouteFixture.hasDelayedRead(), "old read was not dispatched")
        RouteFixture.reset(.connected)
        let freshSend = try await staleDirect.perform(send)
        precondition(freshSend.status == 200 && RouteFixture.countWrites() == 1)
        RouteFixture.releaseDelayedRead()
        do { _ = try await oldRead.value } catch { }
        let freshMode = await staleDirect.presentationMode()
        let staleSubmissions = await staleCloud.count()
        precondition(freshMode == "connected" && staleSubmissions == 0,
                     "late direct read failure must not override fresh success or route through fallback")
        let freshRead = try await staleDirect.perform(read)
        precondition(freshRead.status == 200)
        RouteFixture.reset(.offline)
        print("PASS delayed direct failure cannot undo a newer authenticated direct send")

        // An automatic status probe with a failing direct credential must
        // clear cached presentation and must not submit a CloudKit retry.
        let denialJournal = BridgeJournal(file: temporary.appendingPathComponent("automatic-recovery-denial"))
        let denialCloud = FakeBridge(journal: denialJournal)
        let deniedRecovery = BridgeRouteCoordinator(route: route, direct: client, cloud: denialCloud,
            journal: denialJournal, identity: identity, identityCheck: { identity },
            fallbackCheck: { true }, outageCooldown: 0.05)
        await denialCloud.setWarm(.init(key: warmKey, data: Data("warm".utf8), collected: Date()))
        _ = try await deniedRecovery.perform(read)
        RouteFixture.reset(.unauthorized)
        try await Task.sleep(for: .milliseconds(80))
        _ = await deniedRecovery.currentMode()
        try await Task.sleep(for: .milliseconds(150))
        let rejectedMode = await deniedRecovery.currentMode()
        precondition(rejectedMode == "offline")
        let rejectedRead = try await deniedRecovery.perform(read)
        let rejectedCount = await denialCloud.count()
        precondition(rejectedRead.status == 401 && rejectedCount == 0)
        RouteFixture.reset(.offline)
        print("PASS idle nonblocking recovery, late Bridge receipt arbitration and automatic auth rejection")
        // A display-only state can be served from the active feed, but a
        // control/preflight read of the same endpoint MUST create a live job.
        let feedFixture = fixture("active-feed")
        let stateCall = TaskManagerAPI.ResourceCall(segments: ["api","claudes","fixture"], query: [],
            method: "GET", body: nil, contentType: nil, headers: [:], rawText: false, timeout: 1,
            includeToken: true, bridgePresentationOnly: true)
        let stateMapping = BridgeCallMapping.operation(stateCall)!
        await feedFixture.1.setActive(.init(key: try BridgeReadCachePolicy.key(stateMapping.0, stateMapping.1),
            data: Data("active state".utf8), collected: Date()))
        let displayed = try await feedFixture.0.perform(stateCall)
        let feedCount = await feedFixture.1.count()
        precondition(displayed.data == Data("active state".utf8) && feedCount == 0)
        var liveStateCall = stateCall
        liveStateCall.bridgePresentationOnly = false
        _ = try await feedFixture.0.perform(liveStateCall)
        let liveCount = await feedFixture.1.count()
        precondition(liveCount == 1, "control state must never reuse the presentation feed")
        print("PASS active session display feed never serves live control state")
        // The roster triggers proactive read-only prefetch, independent of
        // opening a conversation. Locked/ended sessions are excluded.
        let prefetchFixture = fixture("prefetch")
        await prefetchFixture.1.setRead(#"{"sessions":[{"id":"active","replying":true},{"id":"locked","running":true,"locked":true},{"id":"ended","running":false}]}"#)
        _ = try await prefetchFixture.0.perform(read)
        try await Task.sleep(for: .milliseconds(120))
        let prefetched = await prefetchFixture.1.prefetched
        precondition(prefetched.contains(BridgeReadCachePolicy.activeReads("active")[1]))
        precondition(!prefetched.contains(BridgeReadCachePolicy.activeReads("locked")[1]))
        precondition(prefetched.contains { $0.resource == .wikiPages })
        let prefetchCount = await prefetchFixture.1.count()
        precondition(prefetchCount == 1, "prefetch must not submit queued requests")
        print("PASS initial roster prefetches active history and lists without queue traffic")
        let wikiFixture = fixture("wiki-detail")
        let wikiCall = TaskManagerAPI.ResourceCall(segments: ["api","wiki","pages","page-a"], query: [],
            method: "GET", body: nil, contentType: nil, headers: [:], rawText: false, timeout: 1,
            includeToken: true, bridgePresentationOnly: true)
        let wikiMapping = BridgeCallMapping.operation(wikiCall)!
        let wikiKey = try BridgeReadCachePolicy.key(wikiMapping.0, wikiMapping.1)
        let wikiBody = #"{"page":{"id":"page-a","title":"Fixture","content":"warm"}} "#
        await wikiFixture.1.setWarm(.init(key: wikiKey, data: Data(wikiBody.utf8), collected: Date()))
        let wikiDisplay = try await wikiFixture.0.perform(wikiCall)
        let wikiWarmCount = await wikiFixture.1.count()
        precondition(wikiDisplay.data == Data(wikiBody.utf8) && wikiWarmCount == 0)
        await wikiFixture.1.setRead(#"{"page":{"id":"page-a","title":"Fixture","content":"live"}}"#)
        var wikiLiveCall = wikiCall
        wikiLiveCall.bridgePresentationOnly = false
        let wikiLive = try await wikiFixture.0.perform(wikiLiveCall)
        let wikiLiveCount = await wikiFixture.1.count()
        precondition(wikiLive.data != wikiDisplay.data && wikiLiveCount == 1,
            "Wiki write preflight never consumes cached detail")
        print("PASS Wiki cached display and live edit preflight isolation")
        f = fixture("auth")
        RouteFixture.reset(.unauthorized)
        let forbidden = try await f.0.perform(read)
        let authCount = await f.1.count()
        precondition(forbidden.status == 401 && authCount == 0)
        f = fixture("tls")
        RouteFixture.reset(.untrusted)
        do { _ = try await f.0.perform(read); preconditionFailure("TLS failure fell through") }
        catch { }
        let tlsCount = await f.1.count()
        precondition(tlsCount == 0)
        f = fixture("tlsSend")
        RouteFixture.reset(.untrusted)
        do { _ = try await f.0.perform(send); preconditionFailure("TLS rejection accepted") }
        catch { precondition(!TaskManagerAPI.sendResultIsUncertain(error)) }
        precondition(RouteFixture.countWrites() == 0)
        precondition(!TaskManagerAPI.sendResultIsUncertain(BridgeClientIssue.noBridge))
        precondition(TaskManagerAPI.sendResultIsUncertain(BridgeClientIssue.resultPending(UUID())))
        f = fixture("writeDirect")
        RouteFixture.reset(.writeTimeout)
        do { _ = try await f.0.perform(send); preconditionFailure("timeout accepted as success") }
        catch { precondition(TaskManagerAPI.sendResultIsUncertain(error)) }
        let writeCount = await f.1.count()
        precondition(writeCount == 0 && RouteFixture.countWrites() == 1)
        f = fixture("writeBridged")
        RouteFixture.reset(.offline)
        let reply = try await f.0.perform(send)
        let bridgeCount = await f.1.count()
        precondition(reply.status == 200 && bridgeCount == 1 && RouteFixture.countWrites() == 0)
        f = fixture("pending")
        RouteFixture.reset(.offline)
        await f.1.holdPending()
        do { _ = try await f.0.perform(send); preconditionFailure("pending accepted as success") }
        catch BridgeClientIssue.resultPending { }
        let pendingMode = await f.0.currentMode()
        precondition(pendingMode == "offline", "A pending request cannot be reported as Bridged")
        RouteFixture.reset(.connected)
        do { _ = try await f.0.perform(send); preconditionFailure("replayed pending mutation") }
        catch BridgeJournalError.unresolved(let id) {
            precondition(!TaskManagerAPI.sendResultIsUncertain(BridgeJournalError.unresolved(id)))
        }
        let pendingCount = await f.1.count()
        precondition(pendingCount == 1 && RouteFixture.countWrites() == 0)
        // Catalyst direct-only path: no coordinator, no CloudKit sends,
        // no health preflight. A pre-existing unresolved session stays fenced.
        let directFence = LegacyBridgeDirectFence(journal: f.2, serverID: route.serverID)
        let directOnly = client.withDirectMutationFence { try await directFence.check($0) }
        precondition(!directOnly.hasResourceRouter)
        do { try await directOnly.send("new attempt", to: "sid"); preconditionFailure("old ticket bypassed") }
        catch { precondition(!TaskManagerAPI.sendResultIsUncertain(error)) }
        precondition(RouteFixture.countWrites() == 0)
        try await directOnly.send("other session", to: "other-sid")
        precondition(RouteFixture.countWrites() == 1)
        let stillPending = await f.1.count()
        precondition(stillPending == pendingCount)
        RouteFixture.reset(.connected)
        print("PASS direct-only Catalyst path has no Bridge preflight or new CloudKit writes; legacy fence is session-scoped")

        let renameCall = TaskManagerAPI.ResourceCall(segments: ["api","claudes","sid"], query: [], method: "PATCH",
                   body: Data(#"{"title":"updated"}"#.utf8), contentType: nil, headers: [:], rawText: false, timeout: 1, includeToken: true)
        let starCall = TaskManagerAPI.ResourceCall(segments: ["api","claudes","sid","star"], query: [], method: "PATCH",
                   body: Data(#"{"starred":true}"#.utf8), contentType: nil, headers: [:], rawText: false, timeout: 1, includeToken: true)
        // The same Mac ledger still has a pending send. No fallback
        // submission is allowed while offline; a healthy direct route can
        // rename/star independently and must leave that send fenced.
        RouteFixture.reset(.offline)
        do { _ = try await f.0.perform(renameCall); preconditionFailure("metadata write fell back while send pending") }
        catch { }
        let noFallback = await f.1.count()
        precondition(noFallback == 1 && RouteFixture.countWrites() == 0)
        RouteFixture.reset(.connected)
        let renameResponse = try await f.0.perform(renameCall)
        let starResponse = try await f.0.perform(starCall)
        let moveCall = TaskManagerAPI.ResourceCall(segments: ["api","claudes","sid","group"], query: [], method: "PATCH",
                   body: Data(#"{"group_id":"group2","expected_group_id":null}"#.utf8), contentType: nil, headers: [:], rawText: false, timeout: 1, includeToken: true)
        let moveResponse = try await f.0.perform(moveCall)
        precondition(renameResponse.status == 200 && starResponse.status == 200 && moveResponse.status == 200 &&
                     RouteFixture.countWrites() == 3)
        let unguardedMove = TaskManagerAPI.ResourceCall(segments: ["api","claudes","sid","group"], query: [], method: "PATCH",
                   body: Data(#"{"group_id":"group2"}"#.utf8), contentType: nil, headers: [:], rawText: false, timeout: 1, includeToken: true)
        do { _ = try await f.0.perform(unguardedMove); preconditionFailure("unguarded move bypassed the fence") }
        catch BridgeJournalError.unresolved { }
        do { _ = try await f.0.perform(send); preconditionFailure("metadata change released pending send") }
        catch BridgeJournalError.unresolved { }
        let afterMetadata = await f.1.count()
        precondition(afterMetadata == 1 && RouteFixture.countWrites() == 3)
        // A previous title operation can still arrive later; block a second
        // rename, including across credential/bridge route changes.
        f = fixture("pendingTitle")
        RouteFixture.reset(.offline)
        await f.1.holdPending()
        do { _ = try await f.0.perform(renameCall); preconditionFailure("pending title accepted") }
        catch BridgeClientIssue.resultPending { }
        RouteFixture.reset(.connected)
        do { _ = try await f.0.perform(renameCall); preconditionFailure("duplicate metadata setter bypassed fence") }
        catch BridgeJournalError.unresolved { }
        precondition(RouteFixture.countWrites() == 0)
        let titleStar = try await f.0.perform(starCall)
        precondition(titleStar.status == 200 && RouteFixture.countWrites() == 1)

        // A new normal route must query the original ticket's authenticated
        // receipt rather than ignore it because the credential scope changed.
        f = fixture("previousRoute")
        let oldRoute = BridgeRouteIdentity(serverID: route.serverID, credentialScope: String(repeating: "b", count: 64))
        let renamePayload = BridgeCallMapping.operation(renameCall)!.1
        let previousTitle = BridgeRequestEnvelope(route: oldRoute, bridgeID: UUID(), operation: .nativeMutation, payload: renamePayload)
        try await f.2.reserve(BridgeTicket(previousTitle))
        try await f.2.markSubmitted(previousTitle.requestID)
        await f.1.releaseReceiptOnReconciliation()
        RouteFixture.reset(.connected)
        let renamedAfterReceipt = try await f.0.perform(renameCall)
        let previousEntries = try await f.2.entries(for: oldRoute)
        let previousSubmissions = await f.1.count()
        precondition(renamedAfterReceipt.status == 200 && previousEntries.first?.phase == .succeeded &&
                     previousSubmissions == 0 && RouteFixture.countWrites() == 1)
        // Even a recovered send receipt must not cause the same button click
        // to send a second copy.
        f = fixture("previousSend")
        let previousSend = BridgeRequestEnvelope(route: oldRoute, bridgeID: UUID(), operation: .sendMessage,
                                                 payload: .init(sessionID: "sid", text: "fixture"))
        try await f.2.reserve(BridgeTicket(previousSend))
        try await f.2.markSubmitted(previousSend.requestID)
        await f.1.releaseReceiptOnReconciliation()
        RouteFixture.reset(.connected)
        do { _ = try await f.0.perform(send); preconditionFailure("reconciled same-click send replayed") }
        catch BridgeJournalError.unresolved { }
        let previousSendEntries = try await f.2.entries(for: oldRoute)
        precondition(previousSendEntries.first?.phase == .succeeded && RouteFixture.countWrites() == 0)
        f = fixture("file")
        RouteFixture.reset(.offline)
        let destination = temporary.appendingPathComponent("file-received")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let download = TaskManagerAPI.DownloadCall(segments: ["api","files","known-id","download"], query: [],
            headers: [:], allowedStatuses: [200], method: "GET", body: nil, destination: destination)
        try await f.0.download(download)
        let downloaded = try Data(contentsOf: destination)
        precondition(downloaded == Data("fixture".utf8))
        let fileCount = await f.1.count()
        precondition(fileCount == 1)
        let malicious = TaskManagerAPI.DownloadCall(segments: ["api","files","../private","download"], query: [],
            headers: [:], allowedStatuses: [200], method: "GET", body: nil, destination: temporary.appendingPathComponent("bad"))
        precondition(BridgeCallMapping.attachment(malicious) == nil)
        let confused = TaskManagerAPI.DownloadCall(segments: ["api","files","known-id","download"], query: [],
            headers: ["Authorization":"secret"], allowedStatuses: [200], method: "GET", body: nil, destination: destination)
        precondition(BridgeCallMapping.attachment(confused) == nil)
        let deferredJournal = BridgeJournal(file: temporary.appendingPathComponent("deferred"))
        let deferredCloud = FakeBridge(journal: deferredJournal)
        let deferred = BridgeRouteCoordinator(route: route, normalProvider: {
            try await client.checkConnection()
            return client
        }, cloud: deferredCloud, journal: deferredJournal, identity: identity,
           identityCheck: { identity }, fallbackCheck: { true }, initialOutageCooldown: 0)
        RouteFixture.reset(.offline)
        let deferredResult = try await deferred.perform(read)
        precondition(deferredResult.status == 200)
        let deferredCount = await deferredCloud.count()
        precondition(deferredCount == 1)
        let placeholder = TaskManagerAPI(baseURL: url, token: "")
            .withResourceRouter({ try await deferred.perform($0) }, mode: { await deferred.currentMode() },
                deferred: true, resolveNormalRoute: { await deferred.resolvedNormalClient() })
        precondition(placeholder.hasDeferredNormalRoute)
        do { _ = try await placeholder.directResourceResponse(read); preconditionFailure("placeholder sent raw request") }
        catch TaskManagerAPI.Failure.invalidURL { }
        RouteFixture.reset(.connected)
        let normal = await deferred.checkNormalRoute()
        precondition(normal)
        guard let recovered = await placeholder.materializedNormalRoute() else { preconditionFailure("route not materialized") }
        precondition(!recovered.hasDeferredNormalRoute && recovered.token == "fixture")
        let recoveredResult = try await recovered.directResourceResponse(read)
        precondition(recoveredResult.status == 200)
        let rejectJournal = BridgeJournal(file: temporary.appendingPathComponent("deferred-reject"))
        let rejectCloud = FakeBridge(journal: rejectJournal)
        let reject = BridgeRouteCoordinator(route: route, normalProvider: {
            throw TaskManagerAPI.Failure.executorLockPasswordRejected
        }, cloud: rejectCloud, journal: rejectJournal, identity: identity,
            identityCheck: { identity }, fallbackCheck: { true }, initialOutageCooldown: 0)
        do { _ = try await reject.perform(read); preconditionFailure("bootstrap auth bypass") }
        catch TaskManagerAPI.Failure.executorLockPasswordRejected { }
        let rejectCount = await rejectCloud.count()
        precondition(rejectCount == 0)
        // Multiple recovered-route callers should share one gateway bootstrap.
        let concurrentJournal = BridgeJournal(file: temporary.appendingPathComponent("concurrent-recovery"))
        let concurrentCloud = FakeBridge(journal: concurrentJournal)
        var bootstrapCount = 0
        let concurrent = BridgeRouteCoordinator(route: route, normalProvider: {
            bootstrapCount += 1
            try await Task.sleep(for: .milliseconds(100))
            return client
        }, cloud: concurrentCloud, journal: concurrentJournal, identity: identity,
           identityCheck: { identity }, fallbackCheck: { true }, initialOutageCooldown: 0)
        RouteFixture.reset(.connected)
        try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<8 { group.addTask { try await concurrent.perform(read).status } }
            for try await status in group { precondition(status == 200) }
        }
        let concurrentBridgeCount = await concurrentCloud.count()
        precondition(bootstrapCount == 1 && concurrentBridgeCount == 0)
        // An account switch during an in-flight bootstrap must not deliver a
        // newly resolved client or create a CloudKit fallback request.
        var activeIdentity: String? = identity
        var changedCount = 0
        let changedJournal = BridgeJournal(file: temporary.appendingPathComponent("account-change-recovery"))
        let changedCloud = FakeBridge(journal: changedJournal)
        let changed = BridgeRouteCoordinator(route: route, normalProvider: {
            changedCount += 1
            try await Task.sleep(for: .milliseconds(60))
            activeIdentity = nil
            return client
        }, cloud: changedCloud, journal: changedJournal, identity: identity,
           identityCheck: { activeIdentity }, fallbackCheck: { true }, initialOutageCooldown: 0)
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    do { _ = try await changed.perform(read); return false }
                    catch BridgeRoutingError.accountChanged { return true }
                    catch { return false }
                }
            }
            for try await rejected in group { precondition(rejected) }
        }
        let changedBridgeCount = await changedCloud.count()
        precondition(changedCount == 1 && changedBridgeCount == 0)
        var allowedIdentity: String? = identity
        let receiptJournal = BridgeJournal(file: temporary.appendingPathComponent("receipt-switch"))
        let receiptCloud = FakeBridge(journal: receiptJournal)
        let receiptCoordinator = BridgeRouteCoordinator(route: route, direct: client, cloud: receiptCloud,
            journal: receiptJournal, identity: identity, identityCheck: { allowedIdentity }, fallbackCheck: { true })
        await receiptCloud.beforeResult { allowedIdentity = nil }
        RouteFixture.reset(.offline)
        do { _ = try await receiptCoordinator.perform(read); preconditionFailure("revoked receipt delivered") }
        catch BridgeRoutingError.accountChanged { }
        allowedIdentity = identity
        let assetJournal = BridgeJournal(file: temporary.appendingPathComponent("asset-switch"))
        let assetCloud = FakeBridge(journal: assetJournal)
        let assetCoordinator = BridgeRouteCoordinator(route: route, direct: client, cloud: assetCloud,
            journal: assetJournal, identity: identity, identityCheck: { allowedIdentity }, fallbackCheck: { true })
        await assetCloud.beforeDownload { allowedIdentity = nil }
        let revokedDestination = temporary.appendingPathComponent("revoked-download")
        let revokedDownload = TaskManagerAPI.DownloadCall(segments: ["api","files","known-id","download"], query: [],
            headers: [:], allowedStatuses: [200], method: "GET", body: nil, destination: revokedDestination)
        do { try await assetCoordinator.download(revokedDownload); preconditionFailure("revoked asset delivered") }
        catch BridgeRoutingError.accountChanged { }
        precondition(!FileManager.default.fileExists(atPath: revokedDestination.path))
        let filesAfterRevocation = try FileManager.default.contentsOfDirectory(atPath: temporary.path)
        precondition(!filesAfterRevocation.contains(where: { $0.hasPrefix(".bridge-") }))
        print("PASS revoked receipt and asset are not delivered after account change")
        print("PASS concurrent deferred recovery shares one bootstrap and rejects account switches")
        print("PASS deferred route recovery, placeholder raw transport denied, bootstrap authentication failure never bridged")
        print("PASS normal route precedence, outage fallback, read coalescing, no auth/TLS bypass, ambiguous write never replayed")
    }
}
