import Foundation

/// The server's light roster contains the full top-level session and group
/// index. Never derive management preconditions from a Bridge presentation.
struct ConversationGroupManagementRoster: Decodable {
    let groups: [ConversationGroup]
    let sessions: [Conversation]

    func group(_ id: String) -> ConversationGroup? { groups.first { $0.id == id } }
    func members(of groupID: String?) -> Set<String> {
        Set(sessions.filter { $0.groupId == groupID }.map(\.id))
    }
    var valid: Bool {
        Set(groups.map(\.id)).count == groups.count && Set(sessions.map(\.id)).count == sessions.count
            && sessions.allSatisfy { !$0.id.isEmpty }
    }
}

enum ConversationGroupManagementIssue: LocalizedError, Equatable {
    case directRequired, changed, unavailable, uncertain, missingVersion
    var errorDescription: String? {
        switch self {
        case .directRequired: "A normal server connection is required. No change was sent."
        case .changed: "This group or its selected conversations changed. Reopen management and review the current list. No change was sent."
        case .unavailable: "Couldn’t load the current groups. Reconnect and try again."
        case .uncertain: "The change may already have been applied. Reconnect and refresh Groups before taking any further action. It was not retried."
        case .missingVersion: "This server did not provide the group’s identity and revision. Group management is unavailable."
        }
    }
}

enum ConversationGroupManagementOperation {
    case delete(group: ConversationGroup, visibleMembers: Set<String>)
    case move(source: ConversationGroup?, destination: ConversationGroup?, selected: Set<String>)

    var memberIDs: Set<String> {
        switch self {
        case .delete(_, let ids), .move(_, _, let ids): ids
        }
    }

    func validate(against roster: ConversationGroupManagementRoster) throws {
        guard roster.valid else { throw ConversationGroupManagementIssue.unavailable }
        switch self {
        case .delete(let group, let members):
            guard group.hasManagementIdentity else { throw ConversationGroupManagementIssue.missingVersion }
            guard roster.group(group.id) == group, roster.members(of: group.id) == members else {
                throw ConversationGroupManagementIssue.changed
            }
        case .move(let source, let destination, let selected):
            guard (1...100).contains(selected.count), source?.id != destination?.id else {
                throw ConversationGroupManagementIssue.changed
            }
            for group in [source, destination].compactMap({ $0 }) {
                guard group.hasManagementIdentity else { throw ConversationGroupManagementIssue.missingVersion }
                guard roster.group(group.id) == group else { throw ConversationGroupManagementIssue.changed }
            }
            guard selected.isSubset(of: roster.members(of: source?.id)) else { throw ConversationGroupManagementIssue.changed }
        }
    }

    func confirmedMembers(in roster: ConversationGroupManagementRoster) -> Set<String> {
        switch self {
        case .delete: memberIDs.intersection(roster.members(of: nil))
        case .move(_, let destination, _):
            memberIDs.intersection(roster.members(of: destination?.id))
        }
    }

    func groupStateMatches(in roster: ConversationGroupManagementRoster) -> Bool {
        switch self {
        case .delete(let group, _): roster.group(group.id) == nil
        case .move(_, let destination, _): destination.map { roster.group($0.id)?.createdAt == $0.createdAt } ?? true
        }
    }
}

struct ConversationGroupManagementResult {
    let roster: ConversationGroupManagementRoster
    let receiptVerified: Bool
    let groupStateMatches: Bool
    let confirmedMembers: Set<String>
    let memberIDs: Set<String>

    var stateVerified: Bool { groupStateMatches && confirmedMembers == memberIDs }
    var verified: Bool { receiptVerified && stateVerified }
}

extension TaskManagerAPI {
    private func groupManagementRoute() async throws -> TaskManagerAPI {
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.normalRouteAvailable() else {
            throw ConversationGroupManagementIssue.directRequired
        }
        return route
    }

    private func groupManagementDirectRoster() async throws -> ConversationGroupManagementRoster {
        let response = try await directResourceResponse(.init(
            segments: ["api", "claudes"], query: [.init(name: "light", value: "true")],
            method: "GET", body: nil, contentType: nil, headers: [:], rawText: false,
            timeout: 15, includeToken: true))
        guard (200..<300).contains(response.status) else { throw Failure.http(response.status) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let roster = try decoder.decode(ConversationGroupManagementRoster.self, from: response.data)
        guard roster.valid else { throw Failure.invalidResponse }
        return roster
    }

    func groupManagementRoster() async throws -> ConversationGroupManagementRoster {
        let route = try await groupManagementRoute()
        do { return try await route.groupManagementDirectRoster() }
        catch { throw ConversationGroupManagementIssue.unavailable }
    }

    func performGroupManagement(_ operation: ConversationGroupManagementOperation) async throws -> ConversationGroupManagementResult {
        let route = try await groupManagementRoute()
        let current: ConversationGroupManagementRoster
        do { current = try await route.groupManagementDirectRoster() }
        catch { throw ConversationGroupManagementIssue.unavailable }
        try operation.validate(against: current)
        // Do not route a stale preflight or destructive request through the
        // iCloud fallback, even if the configured connection changes here.
        guard await route.normalRouteAvailable() else { throw ConversationGroupManagementIssue.directRequired }
        try Task.checkCancellation()
        var receiptVerified = false
        do {
            switch operation {
            case .delete(let group, let members):
                // v6.6.2 provides only unconditional DELETE of the exact
                // group ID. It moves all group members to Ungrouped without
                // deleting sessions. Confirmation explicitly includes them.
                struct Receipt: Decodable { let ok: Bool; let movedToUnclassified: Int }
                let result = try await route.directResourceResponse(.init(
                    segments: ["api", "claudes", "groups", group.id], query: [], method: "DELETE",
                    body: nil, contentType: nil, headers: [:], rawText: false, timeout: 15, includeToken: true))
                if (200..<300).contains(result.status) {
                    let decoder = JSONDecoder()
                    decoder.keyDecodingStrategy = .convertFromSnakeCase
                    let receipt = try decoder.decode(Receipt.self, from: result.data)
                    // The real server also moves any non-roster members.
                    receiptVerified = receipt.ok && receipt.movedToUnclassified >= members.count
                }
            case .move(let source, let destination, let ids):
                struct Receipt: Decodable { let ok: Bool; let moved: Int; let groupId: String? }
                // The server checks every selected session is still in the
                // same source group (or unclassified) before atomic update.
                var body: [String: Any] = ["sids": ids.sorted(), "group_id": destination.map { $0.id as Any } ?? NSNull()]
                if let source { body["expected_group_id"] = source.id }
                else { body["unclassified_only"] = true }
                let bytes = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
                let result = try await route.directResourceResponse(.init(
                    segments: ["api", "claudes", "group-move"], query: [], method: "POST",
                    body: bytes, contentType: "application/json", headers: [:], rawText: false,
                    timeout: 15, includeToken: true))
                if (200..<300).contains(result.status) {
                    let decoder = JSONDecoder()
                    decoder.keyDecodingStrategy = .convertFromSnakeCase
                    let receipt = try decoder.decode(Receipt.self, from: result.data)
                    receiptVerified = receipt.ok && receipt.moved == ids.count && receipt.groupId == destination?.id
                }
            }
        } catch {
            // Lost/malformed response may mean the mutation already happened.
            // Only a direct read is allowed now, never another write.
        }
        await clearLocalBridgeCache()
        guard await route.normalRouteAvailable() else { throw ConversationGroupManagementIssue.uncertain }
        do {
            let refreshed = try await route.groupManagementDirectRoster()
            return .init(roster: refreshed, receiptVerified: receiptVerified,
                         groupStateMatches: operation.groupStateMatches(in: refreshed),
                         confirmedMembers: operation.confirmedMembers(in: refreshed), memberIDs: operation.memberIDs)
        } catch {
            throw ConversationGroupManagementIssue.uncertain
        }
    }
}
