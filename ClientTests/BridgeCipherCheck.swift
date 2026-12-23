import Foundation
import CryptoKit

@main struct BridgeCipherCheck {
    static func main() throws {
        let key = SymmetricKey(size: .bits256)
        let data = try BridgeCipher.seal("private chat message", key: key, binding: "request.1")
        precondition(String(data: data, encoding: .utf8)?.contains("private chat message") != true)
        let plaintext = try BridgeCipher.open(String.self, data: data, key: key, binding: "request.1")
        precondition(plaintext == "private chat message")
        do {
            _ = try BridgeCipher.open(String.self, data: data, key: key, binding: "request.2")
            preconditionFailure("wrong request binding accepted")
        } catch {}
        do {
            _ = try BridgeCipher.open(String.self, data: data, key: SymmetricKey(size: .bits256), binding: "request.1")
            preconditionFailure("wrong key accepted")
        } catch {}
        var corrupted = data
        corrupted[corrupted.startIndex + 15] ^= 1
        do {
            _ = try BridgeCipher.open(String.self, data: corrupted, key: key, binding: "request.1")
            preconditionFailure("tampered ciphertext accepted")
        } catch {}
        let now = Date()
        let route = BridgeRouteIdentity(serverID: UUID(), credentialScope: String(repeating: "a", count: 64))
        let hostID = UUID()
        let material = Data("synthetic credential".utf8)
        let payload = BridgePayload(nativeRead: BridgeReadCachePolicy.warmReads[0])
        let cacheKey = try BridgeReadCachePolicy.key(.nativeRead, payload)
        let entry = BridgeReadSnapshot.Entry(key: cacheKey, data: Data("private snapshot".utf8), collected: now)
        let snapshot = BridgeReadSnapshot(route: route, bridgeID: hostID,
            credentialProof: BridgeReadSnapshot.proof(material, key: key), entries: [entry])
        let sealed = try snapshot.seal(key: key)
        var host = BridgeAvailability(route: route, bridgeID: hostID, enabled: true, lastSeen: now,
            supported: [.nativeRead], sealedReadSnapshot: sealed)
        let decoded = try BridgeReadSnapshot.entry(in: host, credentialMaterial: material,
              operation: .nativeRead, payload: payload, key: key, now: now)
        precondition(decoded?.data == entry.data)
        let wrongCredential = try BridgeReadSnapshot.entry(in: host, credentialMaterial: Data("wrong".utf8),
              operation: .nativeRead, payload: payload, key: key, now: now)
        precondition(wrongCredential == nil)
        let expired = try BridgeReadSnapshot.entry(in: host, credentialMaterial: material,
              operation: .nativeRead, payload: payload, key: key, now: now.addingTimeInterval(76))
        precondition(expired == nil)
        host = BridgeAvailability(route: .init(serverID: UUID(), credentialScope: route.credentialScope),
            bridgeID: hostID, enabled: true, lastSeen: now, supported: [.nativeRead], sealedReadSnapshot: sealed)
        do { _ = try BridgeReadSnapshot.entry(in: host, credentialMaterial: material,
            operation: .nativeRead, payload: payload, key: key, now: now)
            preconditionFailure("cross-server snapshot accepted")
        } catch {}
        precondition(!BridgeReadCachePolicy.permits(.health, .init()))
        precondition(!BridgeReadCachePolicy.permits(.nativeRead, .init(nativeRead: .init(
            resource: .session, ids: ["session"], query: []))))
        let activePayload = BridgePayload(nativeRead: BridgeReadCachePolicy.activeReads("fixture")[1])
        let activeKey = try BridgeReadCachePolicy.key(.nativeRead, activePayload)
        let activeEntry = BridgeReadSnapshot.Entry(key: activeKey, data: Data("latest transcript".utf8), collected: now)
        let active = BridgeActiveSnapshot(route: route, bridgeID: hostID,
            credentialProof: BridgeReadSnapshot.proof(material, key: key), entries: [activeEntry], published: now)
        let verifiedActive = try active.entry(operation: .nativeRead, payload: activePayload, material: material, key: key, now: now)
        precondition(verifiedActive?.data == activeEntry.data)
        let activeExpired = try active.entry(operation: .nativeRead, payload: activePayload, material: material, key: key, now: now.addingTimeInterval(26))
        precondition(activeExpired == nil)
        let activeWrong = try active.entry(operation: .nativeRead, payload: activePayload, material: Data("other".utf8), key: key, now: now)
        precondition(activeWrong == nil)
        var scheduler = BridgeActiveFeedSchedule()
        let viewed = ["selected": now]
        let candidates = ["a","b","c","d","e"]
        let one = scheduler.choose(viewed: viewed, active: candidates, now: now)
        let two = scheduler.choose(viewed: viewed, active: candidates, now: now.addingTimeInterval(4))
        let three = scheduler.choose(viewed: viewed, active: candidates, now: now.addingTimeInterval(8))
        precondition(one.first == "selected" && two.first == "selected" && three.first == "selected")
        precondition(Set(one + two + three) == Set(candidates + ["selected"]))
        print("Bridge active feed expiry, credential check and fair recently-viewed priority passed")
        print("Bridge snapshot encryption, credential binding, expiry and read-only policy passed")
        print("Bridge encryption checks passed")
    }
}
