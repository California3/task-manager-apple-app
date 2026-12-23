import Foundation

@main struct BridgeProtocolCheck {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let route = BridgeRouteIdentity(serverID: UUID(), credentialScope: String(repeating: "a", count: 64))
        let bridge = UUID()
        let availability = BridgeAvailability(route: route, bridgeID: bridge, enabled: true,
                                              lastSeen: now, supported: Set(BridgeOperation.allCases))
        // Different device clocks and a heartbeat arriving during discovery
        // must not reject a healthy exact-route host, but stale/far-future records still fail.
        let nearFuture = BridgeAvailability(route: route, bridgeID: bridge, enabled: true,
            lastSeen: now.addingTimeInterval(20), supported: [.health])
        let farFuture = BridgeAvailability(route: route, bridgeID: bridge, enabled: true,
            lastSeen: now.addingTimeInterval(31), supported: [.health])
        precondition(nearFuture.available(at: now, for: .health))
        precondition(!farFuture.available(at: now, for: .health))
        precondition(!availability.available(at: now.addingTimeInterval(121), for: .health))
        let payload = BridgePayload(sessionID: "sid_1", text: "hello")
        let request = BridgeRequestEnvelope(route: route, bridgeID: bridge, created: now,
                                            operation: .sendMessage, payload: payload)
        precondition(request.valid(at: now, for: availability))
        let roundTrip = try JSONDecoder().decode(BridgeRequestEnvelope.self, from: JSONEncoder().encode(request))
        precondition(roundTrip == request)
        precondition(!request.valid(at: now.addingTimeInterval(901), for: availability))
        precondition(!BridgePayload(sessionID: "../settings", text: "hello").valid(for: .sendMessage))
        precondition(!BridgePayload(sessionID: "sid", text: " ").valid(for: .sendMessage))
        let changed = BridgeRouteIdentity(serverID: route.serverID, credentialScope: String(repeating: "b", count: 64))
        precondition(!request.valid(at: now, for: .init(route: changed, bridgeID: bridge, enabled: true,
                                                       lastSeen: now, supported: [.sendMessage])))
        for outcome in [BridgeDirectOutcome.authRejected, .securityRejected, .unknown] {
            precondition(BridgeRouteSelection.choose(outcome, route: route, candidates: [availability],
                                                     operation: .sendMessage, now: now, fallbackEnabled: true,
                                                     alreadyDispatched: false) == .offline)
        }
        precondition(BridgeRouteSelection.choose(.networkUnavailable, route: route, candidates: [availability],
                                                 operation: .sendMessage, now: now, fallbackEnabled: true,
                                                 alreadyDispatched: false) == .bridged)
        precondition(BridgeRouteSelection.choose(.networkUnavailable, route: route, candidates: [availability],
                                                 operation: .sendMessage, now: now, fallbackEnabled: true,
                                                 alreadyDispatched: true) == .offline)
        precondition(BridgeRouteSelection.choose(.reachable, route: route, candidates: [],
                                                 operation: .sendMessage, now: now, fallbackEnabled: true,
                                                 alreadyDispatched: false) == .connected)
        precondition(!BridgeTransition.allows(from: .claimed, to: .queued))
        precondition(!BridgeTransition.allows(from: .succeeded, to: .claimed))
        let retention = BridgeRetention()
        let old = now.addingTimeInterval(-8 * 86400)
        precondition(retention.canPurge(state: .succeeded, acknowledged: true, completed: old, now: now))
        for state in [BridgeRequestState.queued, .claimed] {
            precondition(!retention.canPurge(state: state, acknowledged: true, completed: old, now: now))
        }
        precondition(!retention.canPurge(state: .succeeded, acknowledged: false, completed: old, now: now))
        let validDownload = BridgeAttachmentRequest(source: .workspace, id: "session-1", workspacePath: "./example/file.txt")
        precondition(validDownload.validated)
        precondition(!BridgeAttachmentRequest(source: .workspace, id: "session-1", workspacePath: "./../secrets").validated)
        precondition(!BridgeAttachmentRequest(source: .global, id: "../file").validated)
        precondition(BridgeAttachmentRequest(source: .mail, id: "account", messageID: "EWS+id=", attachmentID: "a+/=").validated)
        let retention2 = BridgeRetention(receiptDays: .thirty, snapshotDays: .one, attachmentDays: .one)
        let twoDays = now.addingTimeInterval(-2 * 86400)
        precondition(!retention2.canPurge(state: .succeeded, acknowledged: true, completed: twoDays, now: now))
        precondition(retention2.canPurge(state: .succeeded, acknowledged: true, completed: twoDays, now: now, snapshot: true))
        precondition(retention2.canPurgeAttachment(state: .succeeded, acknowledged: true, completed: twoDays, now: now))
        precondition(!retention2.canPurgeAttachment(state: .claimed, acknowledged: true, completed: twoDays, now: now))
        precondition(!retention2.canPurgeAttachment(state: .succeeded, acknowledged: false, completed: twoDays, now: now))
        let servers = (1...9).map { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", $0))! }
        var scheduler = BridgeHostSchedule()
        let first = scheduler.take(ready: servers, active: [])
        precondition(first.count == 4 && Set(first).count == 4)
        let slow = first[0]
        let second = scheduler.take(ready: servers, active: [slow])
        precondition(second.count == 3 && !second.contains(slow) && Set(second).isDisjoint(with: first))
        let third = scheduler.take(ready: servers, active: [slow])
        precondition(third.count == 3 && !third.contains(slow))
        precondition(Set(first + second + third).count == servers.count)
        precondition(scheduler.take(ready: servers, active: Set(first)).isEmpty)
        let changedSelection = scheduler.take(ready: [servers[8]], active: [slow])
        precondition(changedSelection == [servers[8]])
        print("PASS bounded multi-server scheduling without starvation or overlapping route jobs")
        print("Bridge protocol checks passed")
    }
}
