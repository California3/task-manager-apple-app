import Foundation

/// Metadata-only durable ticket. It deliberately cannot carry a chat
/// message, file payload, API response, or authorization secret.
struct BridgeTicket: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let route: BridgeRouteIdentity
    let bridgeID: UUID
    let operation: BridgeOperation
    // Optional for ledgers written by older builds; unknown native mutation
    // kinds remain conservatively fenced. Never store the mutation payload.
    let nativeResource: BridgeMutationResource?
    let sessionID: String?
    let created: Date
    let expires: Date

    init(_ request: BridgeRequestEnvelope) {
        id = request.requestID
        route = request.route
        bridgeID = request.bridgeID
        operation = request.operation
        nativeResource = request.payload.nativeMutation?.resource
        sessionID = request.payload.sessionID ?? request.payload.nativeMutation?.fenceID
        created = request.created
        expires = request.expires
    }

    var isValid: Bool {
        route.valid && expires > created && expires.timeIntervalSince(created) <= 3600 &&
            (nativeResource == nil || operation == .nativeMutation) &&
            (sessionID?.utf8.count ?? 0) <= 512
    }
}

struct BridgeJournalEntry: Codable, Equatable, Identifiable, Sendable {
    enum Phase: String, Codable, Sendable {
        case prepared, submitted, succeeded, failed, expired, uncertain
        var unresolved: Bool { self == .prepared || self == .submitted || self == .uncertain }
    }
    let ticket: BridgeTicket
    var phase: Phase
    var completed: Date?
    var httpStatus: Int?
    var id: UUID { ticket.id }
}

enum BridgeJournalError: LocalizedError {
    case unresolved(UUID), invalidTransition, unavailable
    var errorDescription: String? {
        switch self {
        case .unresolved: "A previous Bridge operation in this session needs reconciliation. Check its outcome in Server Settings > iCloud Bridge before trying again."
        case .invalidTransition: "The Bridge operation has already been submitted."
        case .unavailable: "The local Bridge request ledger is unavailable. No request was sent."
        }
    }
}

/// The device's journal is independent of cloud caching and belongs to the
/// current iCloud identity. A mutation is recorded before any remote save.
/// Never issue a new mutation when the previous outcome is ambiguous.
actor BridgeJournal {
    private let file: URL
    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var journals: [URL: BridgeJournal] = [:]
        func journal(for file: URL) -> BridgeJournal {
            lock.lock(); defer { lock.unlock() }
            if let existing = journals[file] { return existing }
            let journal = BridgeJournal(file: file)
            journals[file] = journal
            return journal
        }
    }
    private static let registry = Registry()

    init(file: URL) { self.file = file }

    static func local(identity: String) throws -> BridgeJournal {
        guard identity.count == 64, identity.utf8.allSatisfy({
            (48...57).contains($0) || (97...102).contains($0)
        }) else { throw BridgeJournalError.unavailable }
        let base = try FileManager.default.url(for: .applicationSupportDirectory,
                                              in: .userDomainMask, appropriateFor: nil, create: true)
        return registry.journal(for: base.appendingPathComponent("TaskManagerBridgeLedger",
             isDirectory: true).appendingPathComponent(identity + ".json"))
    }

    func entries(for route: BridgeRouteIdentity) throws -> [BridgeJournalEntry] {
        try load().filter { $0.ticket.route == route }
    }

    func entries(serverID: UUID) throws -> [BridgeJournalEntry] {
        try load().filter { $0.ticket.route.serverID == serverID }
    }

    func markExpiredOutcomeUncertain(_ id: UUID, now: Date = Date()) throws {
        try mutate(id) { item in
            guard item.phase == .submitted, now >= item.ticket.expires.addingTimeInterval(300)
            else { throw BridgeJournalError.invalidTransition }
            item.phase = .uncertain
            item.completed = now
        }
    }

    func reserve(_ ticket: BridgeTicket) throws {
        guard ticket.isValid, ticket.operation.isMutation else { throw BridgeJournalError.invalidTransition }
        var all = try load()
        guard !all.contains(where: { $0.id == ticket.id }) else { throw BridgeJournalError.invalidTransition }
        // A pending or uncertain send blocks another send in the same
        // session even if the selected Mac changes or direct comes back.
        if let existing = all.first(where: {
            $0.ticket.route.serverID == ticket.route.serverID &&
            $0.ticket.sessionID == ticket.sessionID && $0.phase.unresolved
        }) { throw BridgeJournalError.unresolved(existing.id) }
        all.append(.init(ticket: ticket, phase: .prepared, completed: nil, httpStatus: nil))
        try save(all)
    }

    func assertNoUnresolvedMutation(serverID: UUID, sessionID: String?) throws {
        let all = try load()
        if let item = all.first(where: {
            $0.ticket.route.serverID == serverID && $0.ticket.sessionID == sessionID && $0.phase.unresolved
        }) { throw BridgeJournalError.unresolved(item.id) }
    }

    /// Absolute title/star and source-guarded group setters on a verified normal connection do not
    /// repeat an earlier message/queue/permission mutation. Keep same-field
    /// and legacy unknown native writes fenced, and never loosen reserve().
    func assertNoUnresolvedDirectMetadataMutation(serverID: UUID, sessionID: String?,
                                                   resource: BridgeMutationResource) throws {
        guard sessionID != nil, resource.isIndependentSessionMetadata
        else { throw BridgeJournalError.invalidTransition }
        let all = try load()
        if let item = all.first(where: {
            guard $0.ticket.route.serverID == serverID, $0.ticket.sessionID == sessionID,
                  $0.phase.unresolved else { return false }
            if $0.ticket.operation == .sendMessage { return false }
            guard $0.ticket.operation == .nativeMutation,
                  let previous = $0.ticket.nativeResource else { return true }
            switch previous {
            case .enqueue, .popQueue, .clearQueue, .interactionAnswer:
                return false
            case .renameSession, .starSession, .moveGroup:
                return previous == resource
            default:
                return true
            }
        }) { throw BridgeJournalError.unresolved(item.id) }
    }

    /// A crash immediately before a network save leaves a submitted ticket
    /// because it is impossible to prove the save did not leave the process.
    func markSubmitted(_ id: UUID) throws {
        try mutate(id) { item in
            guard item.phase == .prepared else { throw BridgeJournalError.invalidTransition }
            item.phase = .submitted
        }
    }

    func recordReceipt(id: UUID, state: BridgeRequestState,
                       httpStatus: Int?, completed: Date) throws {
        try mutate(id) { item in
            guard item.phase == .submitted || item.phase == .uncertain || item.phase.rawValue == state.rawValue,
                  state.terminal, let phase = BridgeJournalEntry.Phase(rawValue: state.rawValue),
                  completed >= item.ticket.created.addingTimeInterval(-30)
            else { throw BridgeJournalError.invalidTransition }
            item.phase = phase
            item.completed = completed
            item.httpStatus = httpStatus
        }
    }

    /// Only an explicit UI reconciliation after the user checks the real
    /// session can release an ambiguous send. No automatic timeout releases it.
    func resolveUncertain(_ id: UUID, confirmedCompleted: Bool, now: Date = Date()) throws {
        try mutate(id) { item in
            guard item.phase == .uncertain else { throw BridgeJournalError.invalidTransition }
            item.phase = confirmedCompleted ? .succeeded : .failed
            item.completed = now
        }
    }

    /// A prepared ticket never left the device. Cancellation cannot discard
    /// a submitted ticket, even if iCloud cannot currently find it.
    func cancelPrepared(_ id: UUID) throws {
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == id }), all[index].phase == .prepared else {
            throw BridgeJournalError.invalidTransition
        }
        all.remove(at: index)
        try save(all)
    }

    private func mutate(_ id: UUID, _ update: (inout BridgeJournalEntry) throws -> Void) throws {
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == id }) else { throw BridgeJournalError.invalidTransition }
        try update(&all[index])
        try save(all)
    }

    private func load() throws -> [BridgeJournalEntry] {
        do {
            let data = try Data(contentsOf: file)
            guard data.count <= 16 * 1024 * 1024 else { throw BridgeJournalError.unavailable }
            let records = try JSONDecoder().decode([BridgeJournalEntry].self, from: data)
            guard records.allSatisfy({ $0.ticket.isValid }) else { throw BridgeJournalError.unavailable }
            return records
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            // Corrupt persistence must fail closed, not look like an empty
            // ledger and allow a duplicate server mutation.
            throw BridgeJournalError.unavailable
        }
    }

    private func save(_ all: [BridgeJournalEntry]) throws {
        do {
            let folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(all)
            guard data.count <= 16 * 1024 * 1024 else { throw BridgeJournalError.unavailable }
            #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: file, options: [.atomic])
            #endif
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch { throw BridgeJournalError.unavailable }
    }
}
