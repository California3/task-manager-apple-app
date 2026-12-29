import Foundation
import CloudKit

/// No cloud client is created by an ordinary server connection unless the
/// signed shared entitlement and explicitly synced matching profile exist.
@MainActor
enum BridgeMobileConnection {
    private static let fallbackPrefix = "taskManager.bridgeFallback.v1."
    private static var debugFixture: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["TM_UI_BRIDGE_FIXTURE"] == "1"
        #else
        return false
        #endif
    }

    static var supportsFallback: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        true
        #endif
    }
    static var canDiscover: Bool { supportsFallback && (debugFixture || BridgeSharedKeychain.accessGroup != nil) }

    /// Old local receipts remain discoverable in Settings after upgrading
    /// Catalyst. This does not opt the Mac into Bridge traffic or discovery.
    static func legacyReconciliationProfile(_ profile: CloudServerProfile?, sync: ServerProfileSync) -> CloudServerProfile? {
        guard let profile, sync.bridgeAccountIdentity != nil else { return nil }
        return sync.bridgeProfile(matching: profile) ?? profile
    }

    static func fallbackEnabled(for profile: CloudServerProfile) -> Bool {
        guard supportsFallback else { return false }
        return UserDefaults.standard.object(forKey: fallbackPrefix + profile.resolvedServerUUID.uuidString) as? Bool ?? true
    }

    static func setFallback(_ value: Bool, for profile: CloudServerProfile) {
        guard supportsFallback else { return }
        UserDefaults.standard.set(value, forKey: fallbackPrefix + profile.resolvedServerUUID.uuidString)
    }

    static func eligibleProfile(_ profile: CloudServerProfile?,
                                sync: ServerProfileSync) -> CloudServerProfile? {
        guard canDiscover, let profile else { return nil }
        if debugFixture {
            return sync.enabled ? sync.profiles.first(where: { $0.credentialScope == profile.credentialScope }) : nil
        }
        return sync.bridgeProfile(matching: profile)
    }

    static func wrap(_ direct: TaskManagerAPI, profile: CloudServerProfile?,
                     sync: ServerProfileSync) throws -> TaskManagerAPI {
        #if targetEnvironment(macCatalyst)
        // Catalyst is direct-only. Do not construct a cloud client, route
        // coordinator, cache, discovery task, or per-write health preflight.
        // Preserve the local ledger fence until earlier receipts are resolved.
        guard let selected = legacyReconciliationProfile(profile, sync: sync),
              let identity = sync.bridgeAccountIdentity else { return direct }
        let fence = LegacyBridgeDirectFence(journal: try BridgeJournal.local(identity: identity),
                                            serverID: selected.resolvedServerUUID)
        return direct.withDirectMutationFence { try await fence.check($0) }
        #else
        guard !debugFixture, !direct.hasResourceRouter,
              let selected = eligibleProfile(profile, sync: sync),
              let identity = sync.bridgeAccountIdentity,
              let credential = sync.credentials(for: selected) else { return direct }
        let journal = try BridgeJournal.local(identity: identity)
        let container = CKContainer(identifier: BridgeCloudStore.proposedContainer)
        let snapshotCredential = credential.bridgeSnapshotMaterial(for: selected.route)
        let cloud = BridgeClient(container: container, journal: journal,
            snapshotCredential: snapshotCredential)
        let coordinator = BridgeRouteCoordinator(route: selected.bridgeIdentity, direct: direct,
            cloud: cloud, journal: journal, identity: identity,
            identityCheck: { sync.bridgeAccountIdentity },
            fallbackCheck: {
                sync.bridgeProfile(matching: selected)?.bridgeIdentity == selected.bridgeIdentity &&
                sync.credentials(for: selected) == credential && fallbackEnabled(for: selected)
            }, cacheCredential: snapshotCredential)
        return direct.withResourceRouter({ call in try await coordinator.perform(call) },
                                         mode: { await coordinator.currentMode() },
                presentationMode: { await coordinator.presentationMode() },
                                         download: { call in try await coordinator.download(call) },
                                         probeNormalRoute: { await coordinator.checkNormalRoute() }, cacheID: coordinator.cacheID,
                                         bridgeMetrics: { await coordinator.diagnostics() },
                                         clearBridgeCache: { await coordinator.clearPresentationCache() })
        #endif
    }

    /// For routes with a bootstrap handshake (Executor Lock), permit an
    /// initially-unreachable gateway only for unmodified synced credentials.
    /// The fallback value cannot dispatch a raw request: the coordinator
    /// retains the original route factory and materializes it after recovery.
    static func connectConfigured(baseURL: URL, profile: CloudServerProfile?,
                                  sync: ServerProfileSync, proposed: CloudServerCredentialSet,
                                  normalProvider: @escaping @MainActor () async throws -> TaskManagerAPI) async throws -> TaskManagerAPI {
        #if targetEnvironment(macCatalyst)
        return try wrap(await normalProvider(), profile: profile, sync: sync)
        #else
        do {
            let direct = try await normalProvider()
            return profile.map { credentialsMatch($0, sync: sync, proposed: proposed) } == true
                ? try wrap(direct, profile: profile, sync: sync) : direct
        } catch {
            guard BridgeFailureClassifier.classify(error) == .networkUnavailable,
                  let profile, credentialsMatch(profile, sync: sync, proposed: proposed),
                  let selected = eligibleProfile(profile, sync: sync), fallbackEnabled(for: selected),
                  let identity = sync.bridgeAccountIdentity else { throw error }
            let journal = try BridgeJournal.local(identity: identity)
            let snapshotCredential = proposed.bridgeSnapshotMaterial(for: selected.route)
            let cloud = BridgeClient(container: CKContainer(identifier: BridgeCloudStore.proposedContainer), journal: journal,
                snapshotCredential: snapshotCredential)
            let coordinator = BridgeRouteCoordinator(route: selected.bridgeIdentity, normalProvider: {
                    guard sync.bridgeAccountIdentity == identity,
                          credentialsMatch(selected, sync: sync, proposed: proposed) else {
                        throw BridgeRoutingError.accountChanged
                    }
                    return try await normalProvider()
                },
                cloud: cloud, journal: journal, identity: identity,
                identityCheck: { sync.bridgeAccountIdentity },
                fallbackCheck: {
                    sync.bridgeProfile(matching: selected)?.bridgeIdentity == selected.bridgeIdentity &&
                    credentialsMatch(selected, sync: sync, proposed: proposed) && fallbackEnabled(for: selected)
                }, cacheCredential: snapshotCredential)
            let placeholder = TaskManagerAPI(baseURL: baseURL, token: "")
            return placeholder.withResourceRouter({ try await coordinator.perform($0) },
                mode: { await coordinator.currentMode() },
                presentationMode: { await coordinator.presentationMode() }, download: { try await coordinator.download($0) },
                probeNormalRoute: { await coordinator.checkNormalRoute() }, deferred: true,
                resolveNormalRoute: { await coordinator.resolvedNormalClient() }, cacheID: coordinator.cacheID,
                bridgeMetrics: { await coordinator.diagnostics() },
                clearBridgeCache: { await coordinator.clearPresentationCache() })
        }
        #endif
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
        guard supportsFallback else { return [] }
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

    /// Only exactly synced credentials may use Bridge while the direct route
    /// is unavailable. A modified password or proxy secret must be verified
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
