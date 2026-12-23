import Foundation
import CloudKit
import CryptoKit

enum BridgeClientIssue: LocalizedError {
    case noBridge, keyPending, resultPending(UUID), resultUncertain(UUID), invalidResponse, expired
    var errorDescription: String? {
        switch self {
        case .noBridge: "No enabled iCloud Bridge is currently available for this server."
        case .keyPending: "Waiting for the Mac Bridge encryption key to sync securely."
        case .resultPending: "This Bridge request is still pending. It must not be sent again."
        case .resultUncertain: "The server may have received this request. Check its outcome before retrying."
        case .invalidResponse: "The Bridge returned an invalid response."
        case .expired: "This Bridge request expired before being executed."
        }
    }
}

/// A request handle must be retained by callers until receiving and storing
/// its terminal receipt. If CloudKit save or polling times out, resume by
/// this UUID instead of issuing a second mutation.
struct BridgePendingHandle: Codable, Sendable {
    let request: BridgeRequestEnvelope
}

/// Transport protocol enables deterministic routing and recovery tests with
/// an in-memory queue; no live account or developer capability is needed.
protocol BridgeClientTransport: Sendable {
    func activeRead(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload,
                    collectedAfter: Date) async throws -> BridgeReadSnapshot.Entry?
    func warmRead(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload,
                  collectedAfter: Date) async throws -> BridgeReadSnapshot.Entry?
    func prepare(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload) async throws -> BridgePendingHandle
    func submit(_ handle: BridgePendingHandle) async throws
    func awaitResult(_ handle: BridgePendingHandle, wait: TimeInterval) async throws -> BridgeReplyEnvelope
    func acknowledge(_ handle: BridgePendingHandle) async throws
    func downloadAsset(_ handle: BridgePendingHandle, receipt: BridgeAttachmentReceipt, destination: URL) async throws
    func reconcile(_ ticket: BridgeTicket) async throws -> BridgeReplyEnvelope?
}

extension BridgeClientTransport {
    func activeRead(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload,
                    collectedAfter: Date) async throws -> BridgeReadSnapshot.Entry? { nil }
    func warmRead(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload,
                  collectedAfter: Date) async throws -> BridgeReadSnapshot.Entry? { nil }
}

actor BridgeClient: BridgeClientTransport {
    private let store: BridgeCloudStore
    private let journal: BridgeJournal
    private let snapshotCredential: Data?
    private var discovered: [BridgeRouteIdentity: (at: Date, hosts: [BridgeAvailability])] = [:]
    private var discovering: [BridgeRouteIdentity: Task<[BridgeAvailability], Error>] = [:]
    private struct ActiveHostFeed: Sendable {
        let host: BridgeAvailability
        let snapshot: BridgeActiveSnapshot
    }
    private var activeFeeds: [BridgeRouteIdentity: (at: Date, feeds: [ActiveHostFeed])] = [:]
    private var fetchingActive: [BridgeRouteIdentity: Task<[ActiveHostFeed], Error>] = [:]
    private var viewedHints: [BridgeRouteIdentity: [String: Date]] = [:]


    init(container: CKContainer, journal: BridgeJournal, snapshotCredential: Data? = nil) {
        store = BridgeCloudStore(container: container)
        self.journal = journal
        self.snapshotCredential = snapshotCredential
    }

    func availability(for route: BridgeRouteIdentity) async throws -> [BridgeAvailability] {
        if let previous = discovered[route], Date().timeIntervalSince(previous.at) < 12,
           previous.hosts.contains(where: { $0.available(at: Date(), for: .health) }) { return previous.hosts }
        if let task = discovering[route] { return try await task.value }
        let task = Task { try await store.discover(serverID: route.serverID).filter { $0.route == route } }
        discovering[route] = task
        defer { discovering[route] = nil }
        let hosts = try await task.value
        discovered[route] = (Date(), hosts)
        return hosts
    }

    func warmRead(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload,
                  collectedAfter: Date) async throws -> BridgeReadSnapshot.Entry? {
        guard let material = snapshotCredential, BridgeReadCachePolicy.permits(operation, payload),
              let read = payload.nativeRead, BridgeReadCachePolicy.warmReads.contains(read) else { return nil }
        let hosts = try await availability(for: route)
        var entries: [BridgeReadSnapshot.Entry] = []
        for host in hosts where host.available(at: Date(), for: operation) {
            guard let key = try? BridgeSharedKeychain.bridgeKey(host.bridgeID),
                  let entry = try? BridgeReadSnapshot.entry(in: host, credentialMaterial: material,
                      operation: operation, payload: payload, key: key),
                  entry.collected >= collectedAfter else { continue }
            entries.append(entry)
        }
        return entries.max { $0.collected < $1.collected }
    }

    func activeRead(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload,
                    collectedAfter: Date) async throws -> BridgeReadSnapshot.Entry? {
        guard let material = snapshotCredential,
              let session = BridgeReadCachePolicy.activeSession(operation, payload) else { return nil }
        let latestHistory = payload.nativeRead?.resource == .messages
        if latestHistory, let previous = viewedHints[route]?[session],
           Date().timeIntervalSince(previous) >= 120 {
            // Renew a mobile-view priority hint through one ordinary read,
            // rather than writing a CloudKit request every polling cycle.
            return nil
        }
        let feeds = try await activeFeed(route)
        var entries: [BridgeReadSnapshot.Entry] = []
        for feed in feeds where feed.host.available(at: Date(), for: operation) {
            guard let key = try? BridgeSharedKeychain.bridgeKey(feed.host.bridgeID),
                  let entry = try? feed.snapshot.entry(operation: operation, payload: payload, material: material, key: key),
                  entry.collected >= collectedAfter else { continue }
            entries.append(entry)
        }
        let best = entries.max { $0.collected < $1.collected }
        if latestHistory, best != nil, viewedHints[route]?[session] == nil {
            viewedHints[route, default: [:]][session] = Date()
        }
        return best
    }

    private func activeFeed(_ route: BridgeRouteIdentity) async throws -> [ActiveHostFeed] {
        if let cached = activeFeeds[route], Date().timeIntervalSince(cached.at) < 3 { return cached.feeds }
        if let task = fetchingActive[route] { return try await task.value }
        let task = Task {
            let hosts = try await availability(for: route).filter { $0.available(at: Date(), for: .nativeRead) }
                .sorted { $0.lastSeen > $1.lastSeen }
            var values: [ActiveHostFeed] = []
            for host in hosts.prefix(2) {
                if let key = try? BridgeSharedKeychain.bridgeKey(host.bridgeID),
                   let snapshot = try? await store.activeSnapshot(route: route, bridgeID: host.bridgeID, key: key) {
                    values.append(.init(host: host, snapshot: snapshot))
                }
            }
            return values
        }
        fetchingActive[route] = task
        defer { fetchingActive[route] = nil }
        let result = try await task.value
        activeFeeds[route] = (Date(), result)
        return result
    }

    func prepare(route: BridgeRouteIdentity, operation: BridgeOperation,
                 payload: BridgePayload) async throws -> BridgePendingHandle {
        guard payload.valid(for: operation) else { throw BridgeCloudError.invalidRecord }
        let discovered = try await availability(for: route)
        // A host heartbeat can be published while lookup is in flight.
        let now = Date()
        let candidates = discovered.filter { $0.available(at: now, for: operation) }
            .sorted { lhs, rhs in
                if lhs.lastSeen != rhs.lastSeen { return lhs.lastSeen > rhs.lastSeen }
                return lhs.bridgeID.uuidString < rhs.bridgeID.uuidString
            }
        guard let chosen = candidates.first else { throw BridgeClientIssue.noBridge }
        guard try BridgeSharedKeychain.bridgeKey(chosen.bridgeID) != nil else { throw BridgeClientIssue.keyPending }
        return .init(request: BridgeRequestEnvelope(route: route, bridgeID: chosen.bridgeID,
                         created: now, operation: operation, payload: payload))
    }

    func submit(_ handle: BridgePendingHandle) async throws {
        let request = handle.request
        guard let key = try BridgeSharedKeychain.bridgeKey(request.bridgeID) else { throw BridgeClientIssue.keyPending }
        if request.operation.isMutation {
            let ticket = BridgeTicket(request)
            try await journal.reserve(ticket)
            try await journal.markSubmitted(ticket.id)
        }
        do {
            try await store.enqueue(request, key: key)
            if request.payload.nativeRead?.resource == .messages,
               let session = BridgeReadCachePolicy.activeSession(request.operation, request.payload) {
                viewedHints[request.route, default: [:]][session] = Date()
                viewedHints[request.route] = viewedHints[request.route]?.filter { Date().timeIntervalSince($0.value) < 600 }
            }
        }
        catch {
            // A failed save may already have reached CloudKit. Keep the
            // handle for reconciliation rather than reissuing the request.
            throw BridgeClientIssue.resultPending(request.requestID)
        }
    }

    func awaitResult(_ handle: BridgePendingHandle, wait: TimeInterval = 30) async throws -> BridgeReplyEnvelope {
        let request = handle.request
        guard let key = try BridgeSharedKeychain.bridgeKey(request.bridgeID) else { throw BridgeClientIssue.keyPending }
        let until = Date().addingTimeInterval(min(max(wait, 1), 120))
        while Date() < until {
            try Task.checkCancellation()
            do {
                if let reply = try await store.result(for: BridgeTicket(request), key: key) {
                    if request.operation.isMutation {
                        try await journal.recordReceipt(id: request.requestID, state: reply.state,
                                                        httpStatus: reply.httpStatus, completed: reply.completed)
                    }
                    return reply
                }
            } catch let error as CKError where error.code == .unknownItem {
                // It may still be arriving in CloudKit. Do not resubmit.
            }
            try await Task.sleep(for: .seconds(2))
        }
        throw BridgeClientIssue.resultPending(request.requestID)
    }

    func downloadAsset(_ handle: BridgePendingHandle, receipt: BridgeAttachmentReceipt, destination: URL) async throws {
        let ticket = BridgeTicket(handle.request)
        guard let key = try BridgeSharedKeychain.bridgeKey(ticket.bridgeID) else { throw BridgeClientIssue.keyPending }
        try await store.fetchAttachment(ticket, receipt: receipt, key: key, destination: destination)
    }

    /// Call only after the result has been durably recorded by the UI/client.
    func acknowledge(_ handle: BridgePendingHandle) async throws {
        guard let key = try BridgeSharedKeychain.bridgeKey(handle.request.bridgeID) else { throw BridgeClientIssue.keyPending }
        try await store.acknowledge(BridgeTicket(handle.request), key: key)
    }

    /// Queries the original CloudKit request by ticket after a restart.
    /// Never resubmits a previously sent payload.
    func reconcile(_ ticket: BridgeTicket) async throws -> BridgeReplyEnvelope? {
        guard let key = try BridgeSharedKeychain.bridgeKey(ticket.bridgeID) else { throw BridgeClientIssue.keyPending }
        guard let reply = try await store.result(for: ticket, key: key) else { return nil }
        if ticket.operation.isMutation {
            try await journal.recordReceipt(id: ticket.id, state: reply.state,
                                             httpStatus: reply.httpStatus, completed: reply.completed)
        }
        try? await store.acknowledge(ticket, key: key)
        return reply
    }

    func pending(for route: BridgeRouteIdentity) async throws -> [BridgeJournalEntry] {
        try await journal.entries(for: route)
    }
}
