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
    func prepare(route: BridgeRouteIdentity, operation: BridgeOperation, payload: BridgePayload) async throws -> BridgePendingHandle
    func submit(_ handle: BridgePendingHandle) async throws
    func awaitResult(_ handle: BridgePendingHandle, wait: TimeInterval) async throws -> BridgeReplyEnvelope
    func acknowledge(_ handle: BridgePendingHandle) async throws
    func downloadAsset(_ handle: BridgePendingHandle, receipt: BridgeAttachmentReceipt, destination: URL) async throws
    func reconcile(_ ticket: BridgeTicket) async throws -> BridgeReplyEnvelope?
}

actor BridgeClient: BridgeClientTransport {
    private let store: BridgeCloudStore
    private let journal: BridgeJournal

    init(container: CKContainer, journal: BridgeJournal) {
        store = BridgeCloudStore(container: container)
        self.journal = journal
    }

    func availability(for route: BridgeRouteIdentity) async throws -> [BridgeAvailability] {
        try await store.discover(serverID: route.serverID).filter { $0.route == route }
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
        do { try await store.enqueue(request, key: key) }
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
