import Foundation

@main struct BridgeJournalCheck {
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("ledger.json")
        let a = BridgeJournal(file: file)
        let now = Date()
        let route = BridgeRouteIdentity(serverID: UUID(), credentialScope: String(repeating: "a", count: 64))
        let request = BridgeRequestEnvelope(route: route, bridgeID: UUID(), created: now,
            operation: .sendMessage, payload: .init(sessionID: "session1", text: "private message"))
        let ticket = BridgeTicket(request)
        try await a.reserve(ticket)
        try await a.markSubmitted(ticket.id)
        let restarted = BridgeJournal(file: file)
        let records = try await restarted.entries(for: route)
        precondition(records.first?.phase == .submitted)
        let raw = try String(contentsOf: file, encoding: .utf8)
        precondition(!raw.contains("private message"))
        do {
            try await restarted.assertNoUnresolvedMutation(serverID: route.serverID, sessionID: "session1")
            preconditionFailure("unresolved mutation allowed through direct path")
        } catch BridgeJournalError.unresolved {}
        let changed = BridgeRouteIdentity(serverID: route.serverID, credentialScope: String(repeating: "b", count: 64))
        let duplicate = BridgeRequestEnvelope(route: changed, bridgeID: UUID(), created: now,
            operation: .sendMessage, payload: .init(sessionID: "session1", text: "another"))
        do {
            try await restarted.reserve(BridgeTicket(duplicate))
            preconditionFailure("duplicate session across route change")
        } catch BridgeJournalError.unresolved {}
        do {
            try await restarted.cancelPrepared(ticket.id)
            preconditionFailure("submitted request discarded")
        } catch BridgeJournalError.invalidTransition {}
        try await restarted.recordReceipt(id: ticket.id, state: .uncertain, httpStatus: nil, completed: now)
        do {
            try await restarted.reserve(BridgeTicket(duplicate))
            preconditionFailure("uncertainty replayed")
        } catch BridgeJournalError.unresolved {}
        try await restarted.resolveUncertain(ticket.id, confirmedCompleted: true)
        try await restarted.reserve(BridgeTicket(duplicate))
        try await restarted.cancelPrepared(duplicate.requestID)
        try Data("corrupted".utf8).write(to: file)
        do {
            try await restarted.assertNoUnresolvedMutation(serverID: route.serverID, sessionID: "session1")
            preconditionFailure("corrupt ledger failed open")
        } catch BridgeJournalError.unavailable {}
        print("Bridge durable mutation journal checks passed")
    }
}
