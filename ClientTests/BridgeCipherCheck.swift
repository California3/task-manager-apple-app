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
        let list = BridgeReadCachePolicy.layeredLists.first { $0.resource == .wikiPages }!
        let wikiData = try JSONSerialization.data(withJSONObject: ["rows": (0..<250).map { ["id": String($0)] }])
        let prefix = BridgeReadCachePolicy.boundedList(list, data: wikiData, maximumBytes: 300 * 1024)!
        let wiki = try JSONSerialization.jsonObject(with: prefix.0) as! [String: Any]
        precondition(prefix.1 && (wiki["rows"] as! [Any]).count == 200 && wiki["bridge_partial"] as? Bool == true)
        let wikiReads = BridgeReadCachePolicy.wikiDetailReads(prefix.0)
        precondition(wikiReads.count == 12 && wikiReads.first?.ids == ["0"] && wikiReads.last?.ids == ["11"])
        precondition(wikiReads.allSatisfy { BridgeReadCachePolicy.layered($0) &&
            BridgeReadCachePolicy.snapshotAge($0) == 540 })
        let malformedWiki = Data(#"{"rows":[{"id":"config"},{"id":"a"},{"id":"a"},{"id":"b/c"},{"id":"b"}]}"#.utf8)
        precondition(BridgeReadCachePolicy.wikiDetailReads(malformedWiki).map(\.ids) == [["a"],["b"]])
        let roster = Data(#"{"sessions":[{"id":"idle","running":true,"updated_at":2},{"id":"busy","replying":true,"updated_at":1},{"id":"background","running_tasks":1},{"id":"locked","running":true,"locked":true},{"id":"ended","running":false}]}"#.utf8)
        precondition(BridgeReadCachePolicy.activeRoster(roster) == ["busy","idle","background"])
        let oneRead = BridgeReadCachePolicy.activeReads("one")[1]
        let twoRead = BridgeReadCachePolicy.activeReads("two")[1]
        let oneKey = try BridgeReadCachePolicy.key(.nativeRead, .init(nativeRead: oneRead))
        let twoKey = try BridgeReadCachePolicy.key(.nativeRead, .init(nativeRead: twoRead))
        let oneName = BridgeLayeredSnapshot.name(route: route, bridgeID: hostID, readKey: oneKey, key: key)
        let twoName = BridgeLayeredSnapshot.name(route: route, bridgeID: hostID, readKey: twoKey, key: key)
        precondition(oneName != twoName && !oneName.contains("one"))
        let independent = BridgeLayeredSnapshot(route: route, bridgeID: hostID,
            credentialProof: BridgeReadSnapshot.proof(material, key: key),
            entry: .init(key: oneKey, data: Data("transcript".utf8), collected: now))
        precondition(independent.verified(read: oneRead, material: material, key: key, now: now.addingTimeInterval(60)) != nil)
        precondition(independent.verified(read: twoRead, material: material, key: key, now: now) == nil)
        precondition(independent.verified(read: oneRead, material: Data("wrong".utf8), key: key, now: now) == nil)
        precondition(independent.verified(read: oneRead, material: material, key: key, now: now.addingTimeInterval(181)) == nil)
        precondition(BridgeReadCachePolicy.listInterval(list) > BridgeReadCachePolicy.listInterval(BridgeReadCachePolicy.warmReads[0]))
        // Deterministic non-repetitive content tests chunk bounds, delta
        // resynchronization, encryption, compression and exact integrity.
        var rng: UInt64 = 12345
        let large = Data((0..<(2 * 1024 * 1024)).map { _ -> UInt8 in
            rng = rng &* 6364136223846793005 &+ 1
            return UInt8(truncatingIfNeeded: rng >> 32)
        })
        let blocks = BridgeLayeredManifest.split(large)
        precondition(blocks.count > 1 && blocks.count <= BridgeLayeredManifest.maximumBlocks)
        precondition(blocks.allSatisfy { $0.count <= BridgeLayeredManifest.maximumBlock })
        precondition(blocks.reduce(into: Data()) { $0.append($1) } == large)
        var changed = large
        changed.insert(contentsOf: Data("inserted message".utf8), at: 1024 * 1024)
        let hashes = Set(blocks.map(BridgeLayeredManifest.digest))
        let changedHashes = Set(BridgeLayeredManifest.split(changed).map(BridgeLayeredManifest.digest))
        precondition(hashes.intersection(changedHashes).count >= blocks.count / 2)
        let refs = blocks.map { BridgeLayeredManifest.Block(hash: BridgeLayeredManifest.digest($0), bytes: $0.count) }
        let manifest = BridgeLayeredManifest(version: 2, route: route, bridgeID: hostID,
            credentialProof: BridgeReadSnapshot.proof(material, key: key), readKey: oneKey,
            collected: now, partial: true, bytes: large.count,
            hash: BridgeLayeredManifest.digest(large), blocks: refs)
        precondition(manifest.valid(read: oneRead, route: route, bridgeID: hostID, material: material, key: key, now: now))
        precondition(!manifest.valid(read: twoRead, route: route, bridgeID: hostID, material: material, key: key, now: now))
        precondition(!manifest.valid(read: oneRead, route: route, bridgeID: hostID, material: Data("wrong".utf8), key: key, now: now))
        precondition(manifest.entry(large)?.partial == true && manifest.entry(changed) == nil)
        let repetitive = Data(repeating: 65, count: BridgeLayeredManifest.maximumBlock)
        let expected = BridgeLayeredManifest.Block(hash: BridgeLayeredManifest.digest(repetitive), bytes: repetitive.count)
        let block = BridgeLayeredBlock(repetitive)
        precondition(block.compressed && block.data.count < repetitive.count / 10)
        precondition(block.decoded(expected: expected) == repetitive)
        precondition(block.decoded(expected: refs[0]) == nil)
        let binding = manifest.blockName(refs[0], key: key)
        let sealedBlock = try BridgeCipher.seal(BridgeLayeredBlock(blocks[0]), key: key, binding: binding)
        let openedBlock = try BridgeCipher.open(BridgeLayeredBlock.self, data: sealedBlock, key: key, binding: binding)
        precondition(openedBlock.decoded(expected: refs[0]) == blocks[0])
        print("PASS bounded 2 MiB incremental encrypted chunks, compression, expiry and credential integrity")
        print("PASS independent encrypted active keys, 200-page Wiki prefix, active roster and tiered TTL")
        print("Bridge active feed expiry, credential check and fair recently-viewed priority passed")
        print("Bridge snapshot encryption, credential binding, expiry and read-only policy passed")
        print("Bridge encryption checks passed")
    }
}
