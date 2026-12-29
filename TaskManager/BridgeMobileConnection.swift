import Foundation
import CloudKit

@MainActor
private final class BridgeSelectionLease { var active = true }

/// Normal connections never create a CloudKit request transport.
/// Bridge connections never materialize the normal server transport.
@MainActor
enum BridgeMobileConnection {
    private static var debugFixture: Bool {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        #if targetEnvironment(macCatalyst)
        guard Bundle.main.bundleIdentifier == "com.california3.taskmanager.catalystqa" else { return false }
        #endif
        return ProcessInfo.processInfo.environment["TM_UI_BRIDGE_FIXTURE"] == "1"
        #else
        return false
        #endif
    }

    static var canDiscover: Bool { debugFixture || BridgeSharedKeychain.accessGroup != nil }

    /// Keep prior unresolved receipts fenced on either explicit choice.
    static func legacyReconciliationProfile(_ profile: CloudServerProfile?, sync: ServerProfileSync) -> CloudServerProfile? {
        guard let profile, sync.bridgeAccountIdentity != nil else { return nil }
        return sync.bridgeProfile(matching: profile) ?? profile
    }

    static func eligibleProfile(_ profile: CloudServerProfile?,
                                sync: ServerProfileSync) -> CloudServerProfile? {
        guard canDiscover, let profile else { return nil }
        if debugFixture {
            return sync.enabled ? sync.profiles.first(where: { $0.credentialScope == profile.credentialScope }) : nil
        }
        return sync.bridgeProfile(matching: profile)
    }

    private struct FenceReference: Codable, Hashable, Sendable {
        let account: String
        let serverID: UUID
    }

    // Retain only opaque local ledger references, not request contents or
    // credentials, across temporary iCloud unavailability or account changes.
    private static func fenceReferences(_ profile: CloudServerProfile) throws -> Set<FenceReference> {
        let key = "taskManager.localBridgeFences.v1." + profile.key
        guard let stored = UserDefaults.standard.object(forKey: key) else { return [] }
        guard let data = stored as? Data, let references = try? JSONDecoder().decode(Set<FenceReference>.self, from: data)
        else { throw BridgeJournalError.unavailable }
        return references
    }

    private static func rememberFence(_ reference: FenceReference, profile: CloudServerProfile) throws {
        var references = try fenceReferences(profile)
        if references.insert(reference).inserted {
            UserDefaults.standard.set(try JSONEncoder().encode(references), forKey: "taskManager.localBridgeFences.v1." + profile.key)
        }
    }

    static func wrap(_ direct: TaskManagerAPI, profile: CloudServerProfile?,
                     sync: ServerProfileSync) throws -> TaskManagerAPI {
        guard !direct.hasResourceRouter else { return direct }
        let normal = direct.withNormalSelectionLease()
        guard let profile else { return normal }
        if let selected = legacyReconciliationProfile(profile, sync: sync),
           let identity = sync.bridgeAccountIdentity {
            try rememberFence(.init(account: identity, serverID: selected.resolvedServerUUID), profile: profile)
        }
        // Validate stored references now, but read them again before every
        // mutation. Another Mac window can establish a Bridge selection.
        _ = try fenceReferences(profile)
        return normal.withDirectMutationFence { call in
            let references = try await MainActor.run {
                if let selected = legacyReconciliationProfile(profile, sync: sync),
                   let identity = sync.bridgeAccountIdentity {
                    try rememberFence(.init(account: identity, serverID: selected.resolvedServerUUID), profile: profile)
                }
                return try fenceReferences(profile)
            }
            for reference in references {
                let fence = LegacyBridgeDirectFence(journal: try BridgeJournal.local(identity: reference.account),
                                                     serverID: reference.serverID)
                try await fence.check(call)
            }
        }
    }

    static func explicitBridge(baseURL: URL, profile: CloudServerProfile?,
                               sync: ServerProfileSync, proposed: CloudServerCredentialSet) throws -> TaskManagerAPI {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if debugFixture, ProcessInfo.processInfo.environment["TM_UI_BRIDGE_EXPLICIT_CONNECT_FIXTURE"] == "1" {
            guard let profile, let selected = eligibleProfile(profile, sync: sync),
                  credentialsMatch(profile, sync: sync, proposed: proposed) else { throw BridgeRoutingError.bridgeUnavailable }
            let identity = String(repeating: "c", count: 64)
            let journal = BridgeJournal(file: FileManager.default.temporaryDirectory
                .appendingPathComponent("explicit-bridge-ui-" + UUID().uuidString))
            return makeExplicitAPI(baseURL: baseURL, selected: selected, cloud: ExplicitBridgeUIFixture(),
                journal: journal, identity: identity, identityCheck: { sync.enabled ? identity : nil },
                authorized: { eligibleProfile(selected, sync: sync)?.bridgeIdentity == selected.bridgeIdentity },
                cacheCredential: nil, priorFences: { [] })
        }
        #endif
        guard !debugFixture, let profile, let selected = eligibleProfile(profile, sync: sync),
              let identity = sync.bridgeAccountIdentity,
              credentialsMatch(profile, sync: sync, proposed: proposed),
              let credential = sync.credentials(for: selected) else { throw BridgeRoutingError.bridgeUnavailable }
        let journal = try BridgeJournal.local(identity: identity)
        try rememberFence(.init(account: identity, serverID: selected.resolvedServerUUID), profile: profile)
        let snapshotCredential = credential.bridgeSnapshotMaterial(for: selected.route)
        let cloud = BridgeClient(container: CKContainer(identifier: BridgeCloudStore.proposedContainer),
                                  journal: journal, snapshotCredential: snapshotCredential)
        // Another window can switch profiles during this client's lifetime.
        // Check live references before each mutation, not cached reads.
        _ = try fenceReferences(profile)
        return makeExplicitAPI(baseURL: baseURL, selected: selected, cloud: cloud, journal: journal,
            identity: identity, identityCheck: { sync.bridgeAccountIdentity },
            authorized: {
                sync.bridgeProfile(matching: selected)?.bridgeIdentity == selected.bridgeIdentity &&
                sync.credentials(for: selected) == credential
            }, cacheCredential: snapshotCredential, priorFences: {
                try fenceReferences(profile)
                    .filter { $0.account != identity || $0.serverID != selected.resolvedServerUUID }
                    .map { LegacyBridgeDirectFence(journal: try BridgeJournal.local(identity: $0.account), serverID: $0.serverID) }
            })
    }

    private static func makeExplicitAPI(baseURL: URL, selected: CloudServerProfile,
        cloud: any BridgeClientTransport, journal: BridgeJournal, identity: String,
        identityCheck: @escaping @MainActor () -> String?, authorized: @escaping @MainActor () -> Bool,
        cacheCredential: Data?, priorFences: @escaping @MainActor () throws -> [LegacyBridgeDirectFence]) -> TaskManagerAPI {
        let lease = BridgeSelectionLease()
        let coordinator = BridgeRouteCoordinator(bridgeOnly: selected.bridgeIdentity,
            cloud: cloud, journal: journal, identity: identity,
            identityCheck: identityCheck, authorized: { lease.active && authorized() },
            cacheCredential: cacheCredential)
        // No credentials, normal provider, proxy or raw request factory on this value.
        return TaskManagerAPI(baseURL: baseURL, token: "")
            .withResourceRouter({ call in
                if call.httpMethod.uppercased() != "GET",
                   !(BridgeCallMapping.operation(call).map { !$0.0.isMutation } ?? false) {
                    for fence in try await priorFences() { try await fence.checkStrict(call) }
                }
                return try await coordinator.perform(call)
            },
                mode: { await coordinator.currentMode() },
                presentationMode: { await coordinator.presentationMode() },
                download: { try await coordinator.download($0) },
                deferred: true, cacheID: coordinator.cacheID,
                bridgeMetrics: { await coordinator.diagnostics() },
                clearBridgeCache: { await coordinator.clearPresentationCache() })
            .asExplicitBridge {
                lease.active = false
                Task { await coordinator.closeExplicitBridge() }
            }
    }

    static func connectConfigured(baseURL: URL, profile: CloudServerProfile?,
                                  sync: ServerProfileSync, proposed: CloudServerCredentialSet,
                                  selection: ServerConnectionSelection = .normal,
                                  normalProvider: @escaping @MainActor () async throws -> TaskManagerAPI) async throws -> TaskManagerAPI {
        switch selection {
        case .normal:
            return try wrap(await normalProvider(), profile: profile, sync: sync)
        case .bridge:
            return try explicitBridge(baseURL: baseURL, profile: profile, sync: sync, proposed: proposed)
        }
    }

    static func discover(_ profile: CloudServerProfile, sync: ServerProfileSync) async throws -> [BridgeAvailability] {
        guard let selected = eligibleProfile(profile, sync: sync) else { return [] }
        if debugFixture {
            return try await discoverAll(sync: sync).filter { $0.route == selected.bridgeIdentity }
        }
        guard let identity = sync.bridgeAccountIdentity else { return [] }
        let cloud = BridgeCloudStore(container: CKContainer(identifier: BridgeCloudStore.proposedContainer))
        let values = try await cloud.discover(serverID: selected.resolvedServerUUID)
        guard sync.bridgeAccountIdentity == identity else { return [] }
        return values.filter { $0.route == selected.bridgeIdentity }
    }

    static func discoverAll(sync: ServerProfileSync, excluding: BridgeRouteIdentity? = nil) async throws -> [BridgeAvailability] {
        if debugFixture {
            guard sync.enabled else { return [] }
            let id = UUID(uuidString: "C0000000-0000-4000-8000-000000000001")!
            return sync.profiles.filter { $0.bridgeIdentity != excluding }.map {
                BridgeAvailability(route: $0.bridgeIdentity, bridgeID: id, enabled: true,
                                   lastSeen: Date(), supported: [.health, .nativeRead, .sendMessage],
                                   hostName: "Mac Bridge QA Fixture")
            }
        }
        guard BridgeSharedKeychain.accessGroup != nil,
              let identity = sync.bridgeAccountIdentity else { return [] }
        let current = Set(sync.profiles.map(\.bridgeIdentity).filter { $0 != excluding })
        let store = BridgeCloudStore(container: CKContainer(identifier: BridgeCloudStore.proposedContainer))
        // A wildcard query may require an additional production CloudKit index.
        // Use the same indexed, exact serverID lookup as the request transport.
        var results: [BridgeAvailability] = []
        for serverID in Set(current.map(\.serverID)) {
            try Task.checkCancellation()
            // A disconnected unrelated profile must not hide another host.
            if let values = try? await store.discover(serverID: serverID) { results += values }
        }
        guard sync.bridgeAccountIdentity == identity else { return [] }
        return results.filter { current.contains($0.route) }
    }

    static func pending(for profile: CloudServerProfile, sync: ServerProfileSync) async -> [BridgeJournalEntry] {
        guard !debugFixture, let identity = sync.bridgeAccountIdentity,
              let journal = try? BridgeJournal.local(identity: identity) else { return [] }
        return (try? await journal.entries(serverID: profile.resolvedServerUUID))?.filter { $0.phase.unresolved } ?? []
    }

    static func reconcile(_ entry: BridgeJournalEntry, sync: ServerProfileSync) async throws {
        guard !debugFixture, let identity = sync.bridgeAccountIdentity else { throw BridgeRoutingError.accountChanged }
        let journal = try BridgeJournal.local(identity: identity)
        if entry.phase == .prepared { try await journal.cancelPrepared(entry.id); return }
        let cloud = BridgeClient(container: CKContainer(identifier: BridgeCloudStore.proposedContainer), journal: journal)
        do {
            if try await cloud.reconcile(entry.ticket) == nil, Date() >= entry.ticket.expires.addingTimeInterval(300) {
                try await journal.markExpiredOutcomeUncertain(entry.id)
            }
        } catch let error as CKError where error.code == .unknownItem && Date() >= entry.ticket.expires.addingTimeInterval(300) {
            try await journal.markExpiredOutcomeUncertain(entry.id)
        }
    }

    static func resolve(_ entry: BridgeJournalEntry, completed: Bool, sync: ServerProfileSync) async throws {
        guard !debugFixture, let identity = sync.bridgeAccountIdentity else { throw BridgeRoutingError.accountChanged }
        let journal = try BridgeJournal.local(identity: identity)
        try await journal.resolveUncertain(entry.id, confirmedCompleted: completed)
    }

    /// Only exactly synced credentials may use the selected Bridge. A modified password or proxy secret must be verified
    /// on its original path, never bypassed by old Mac credentials.
    static func credentialsMatch(_ profile: CloudServerProfile, sync: ServerProfileSync,
                                 proposed: CloudServerCredentialSet) -> Bool {
        guard let selected = eligibleProfile(profile, sync: sync),
              let existing = sync.credentials(for: selected) else { return false }
        let a = proposed.forRoute(profile.route)
        let b = existing.forRoute(profile.route)
        return a.token == b.token && a.proxyPassword == b.proxyPassword &&
            a.executorPassword == b.executorPassword && a.gatewayToken == b.gatewayToken &&
            (a.adminKey ?? "") == (b.adminKey ?? "") &&
            (a.executorsAuth ?? "") == (b.executorsAuth ?? "")
    }
}

#if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
/// Synthetic UI connection without a real account, network or write permission.
/// The real explicit coordinator still constructs, authorizes and checks health.
private struct ExplicitBridgeUIFixture: BridgeClientTransport {
    func prepare(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload) async throws -> BridgePendingHandle {
        guard !operation.isMutation else { throw BridgeRoutingError.unsupported }
        return .init(request: .init(route: route, bridgeID: UUID(), operation: operation, payload: payload))
    }
    func submit(_ handle: BridgePendingHandle) async throws {}
    func awaitResult(_ handle: BridgePendingHandle, wait: TimeInterval) async throws -> BridgeReplyEnvelope {
        let req = handle.request
        let data = req.operation == .health ? Data(#"{"ok":true,"known_statuses":[]}"#.utf8) : Data("[]".utf8)
        return .init(requestID: req.requestID, route: req.route, bridgeID: req.bridgeID,
                     state: .succeeded, httpStatus: 200, response: data, completed: Date())
    }
    func acknowledge(_ handle: BridgePendingHandle) async throws {}
    func downloadAsset(_ handle: BridgePendingHandle, receipt: BridgeAttachmentReceipt, destination: URL) async throws { throw BridgeRoutingError.unsupported }
    func reconcile(_ ticket: BridgeTicket) async throws -> BridgeReplyEnvelope? { nil }
}
#endif
