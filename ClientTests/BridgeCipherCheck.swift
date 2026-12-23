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
        print("Bridge snapshot encryption, credential binding, expiry and read-only policy passed")
        print("Bridge encryption checks passed")
    }
}
