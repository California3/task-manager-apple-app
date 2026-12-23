#if DEBUG
import Foundation
import CryptoKit
import CloudKit
import Security

enum BridgeCloudSelfTest {
    static func run(environment expected: String = "Development") async throws -> String {
        guard let task = SecTaskCreateFromSelf(nil),
              let environment = SecTaskCopyValueForEntitlement(task,
                  "com.apple.developer.icloud-container-environment" as CFString, nil) as? String,
              environment == expected, ["Development", "Production"].contains(expected) else {
            return "Self-test requires the explicitly selected signed CloudKit environment."
        }
        let container = CKContainer(identifier: BridgeCloudStore.proposedContainer)
        guard try await container.accountStatus() == .available else {
            return "Sign in to iCloud before testing."
        }
        let store = BridgeCloudStore(container: container)
        try await store.prepare()
        let scope = String(repeating: "a", count: 64)
        let route = BridgeRouteIdentity(serverID: UUID(), credentialScope: scope)
        let bridge = UUID()
        let key = try BridgeSharedKeychain.createHostKey(bridge) // Fresh synthetic UUID only.
        defer { try? BridgeSharedKeychain.removeSyntheticTestKey(bridge) }
        guard let readKey = try BridgeSharedKeychain.bridgeKey(bridge),
              key.withUnsafeBytes({ Data($0) }) == readKey.withUnsafeBytes({ Data($0) }) else {
            throw BridgeCloudError.invalidKey
        }
        let fixtureZone = CKRecordZone.ID(zoneName: BridgeCloudStore.zoneName, ownerName: CKCurrentUserDefaultName)
        let fixtureID = CKRecord.ID(recordName: "availability." + bridge.uuidString + "." + route.serverID.uuidString, zoneID: fixtureZone)
        var fixtureRecords = [fixtureID]
        func track(_ request: BridgeRequestEnvelope) {
            fixtureRecords.append(CKRecord.ID(recordName: "request." + request.requestID.uuidString, zoneID: fixtureZone))
        }
        do {
            var availability = BridgeAvailability(route: route, bridgeID: bridge, enabled: true,
                        lastSeen: Date(), supported: [.health, .downloadFile, .nativeRead], hostName: "Bridge schema fixture")
            let payload = BridgePayload(nativeRead: BridgeReadCachePolicy.warmReads[0])
            let snapshotMaterial = Data("synthetic snapshot credential".utf8)
            let snapshotEntry = BridgeReadSnapshot.Entry(key: try BridgeReadCachePolicy.key(.nativeRead, payload),
                data: Data(#"{"sessions":[{"id":"synthetic"}]}"#.utf8), collected: Date())
            availability.sealedReadSnapshot = try BridgeReadSnapshot(route: route, bridgeID: bridge,
                credentialProof: BridgeReadSnapshot.proof(snapshotMaterial, key: key), entries: [snapshotEntry]).seal(key: key)
            try await store.publish(availability)
            // CloudKit query indexes are eventually consistent after a new write.
            var foundExact = false
            for _ in 0..<15 {
                let exact = try await store.discover(serverID: route.serverID)
                if let host = exact.first(where: { $0.route == route && $0.bridgeID == bridge && $0.enabled }),
                   let warm = try BridgeReadSnapshot.entry(in: host, credentialMaterial: snapshotMaterial,
                            operation: .nativeRead, payload: payload, key: key),
                   warm.data == snapshotEntry.data {
                    foundExact = true
                    break
                }
                try await Task.sleep(for: .seconds(2))
            }
            print("Indexed exact synthetic discovery and encrypted warm list: \(foundExact)")
            guard foundExact else { throw BridgeCloudError.invalidRecord }
            // Diagnose the old Build 106 wildcard status query on a freshly
            // published fixture. Do not print any real availability metadata.
            do {
                let oldQuery = try await store.discoverAll()
                print("Legacy wildcard discovery found synthetic fixture: \(oldQuery.contains { $0.route == route && $0.bridgeID == bridge })")
            } catch let error as CKError {
                print("Legacy wildcard discovery CKError code: \(error.code.rawValue)")
            } catch { print("Legacy wildcard discovery failed") }
            let activePayload = BridgePayload(nativeRead: BridgeReadCachePolicy.activeReads("fixture")[1])
            let activeEntry = BridgeReadSnapshot.Entry(key: try BridgeReadCachePolicy.key(.nativeRead, activePayload),
                data: Data("synthetic active history".utf8), collected: Date())
            let active = BridgeActiveSnapshot(route: route, bridgeID: bridge,
                credentialProof: BridgeReadSnapshot.proof(snapshotMaterial, key: key), entries: [activeEntry], published: Date())
            let activeID = CKRecord.ID(recordName: "active." + bridge.uuidString + "." + route.serverID.uuidString + "." + route.credentialScope, zoneID: fixtureZone)
            fixtureRecords.append(activeID)
            try await store.publishActive(active, key: key)
            guard let downloaded = try await store.activeSnapshot(route: route, bridgeID: bridge, key: key),
                  try downloaded.entry(operation: .nativeRead, payload: activePayload, material: snapshotMaterial, key: key)?.data == activeEntry.data else {
                throw BridgeCloudError.invalidRecord
            }
            print("Encrypted active feed exact record round trip passed")
            try await store.clearActive(route: route, bridgeID: bridge)
            fixtureRecords.removeAll { $0 == activeID }
            // Independently addressed snapshots must survive an update of
            // another session. Use only freshly generated synthetic keys.
            let firstRead = BridgeReadCachePolicy.activeReads("fixture-a")[1]
            let secondRead = BridgeReadCachePolicy.activeReads("fixture-b")[1]
            let wikiRead = BridgeReadCachePolicy.layeredLists.first { $0.resource == .wikiPages }!
            let reads = [firstRead, secondRead, wikiRead]
            var layeredIDs: Set<CKRecord.ID> = []
            func trackLayer(_ entry: BridgeReadSnapshot.Entry) {
                if entry.data.count <= BridgeReadSnapshot.maximumBytes {
                    layeredIDs.insert(.init(recordName: BridgeLayeredSnapshot.name(route: route,
                        bridgeID: bridge, readKey: entry.key, key: key), zoneID: fixtureZone))
                }
                layeredIDs.insert(.init(recordName: BridgeLayeredManifest.name(route: route, bridgeID: bridge,
                    readKey: entry.key, key: key), zoneID: fixtureZone))
                let refs = BridgeLayeredManifest.split(entry.data).map {
                    BridgeLayeredManifest.Block(hash: BridgeLayeredManifest.digest($0), bytes: $0.count)
                }
                let manifest = BridgeLayeredManifest(version: 2, route: route, bridgeID: bridge,
                    credentialProof: BridgeReadSnapshot.proof(snapshotMaterial, key: key), readKey: entry.key,
                    collected: entry.collected, partial: entry.partial, bytes: entry.data.count,
                    hash: BridgeLayeredManifest.digest(entry.data), blocks: refs)
                for ref in refs {
                    layeredIDs.insert(.init(recordName: manifest.blockName(ref, key: key), zoneID: fixtureZone))
                }
                // Track before publishing, even if the write is only partially successful.
                fixtureRecords += layeredIDs.filter { !fixtureRecords.contains($0) }
            }
            let samples = try reads.enumerated().map { index, read in
                let entry = BridgeReadSnapshot.Entry(key: try BridgeReadCachePolicy.key(.nativeRead, .init(nativeRead: read)),
                    data: Data("synthetic cache \(index)".utf8), collected: Date())
                trackLayer(entry)
                return (read, entry)
            }
            try await store.publishLayered(route: route, bridgeID: bridge, material: snapshotMaterial, entries: samples, key: key)
            let revised = BridgeReadSnapshot.Entry(key: samples[0].1.key,
                data: Data(repeating: 65, count: 2 * 1024 * 1024), collected: Date())
            trackLayer(revised)
            try await store.publishLayered(route: route, bridgeID: bridge, material: snapshotMaterial, entries: [(firstRead, revised)], key: key)
            let fetched = try await store.layeredReads(route: route, bridgeID: bridge, reads: reads,
                material: snapshotMaterial, key: key)
            guard fetched.count == 3, fetched.contains(where: { $0.key == revised.key && $0.data == revised.data }),
                  fetched.contains(where: { $0.key == samples[1].1.key && $0.data == samples[1].1.data }),
                  fetched.contains(where: { $0.key == samples[2].1.key && $0.data == samples[2].1.data }) else {
                throw BridgeCloudError.invalidRecord
            }
            let wrong = try await store.layeredReads(route: route, bridgeID: bridge, reads: reads,
                material: Data("wrong".utf8), key: key)
            guard wrong.isEmpty else { throw BridgeCloudError.invalidKey }
            let statsBefore = await store.layeredTransferStats()
            let cached = Dictionary(uniqueKeysWithValues: fetched.map { ($0.key, $0) })
            let unchanged = try await store.layeredReads(route: route, bridgeID: bridge, reads: reads,
                material: snapshotMaterial, key: key, cached: cached)
            let statsAfter = await store.layeredTransferStats()
            guard unchanged.count == 3, statsAfter.chunksRead == statsBefore.chunksRead,
                  statsAfter.chunksReused > statsBefore.chunksReused else { throw BridgeCloudError.invalidRecord }
            for id in layeredIDs {
                do { _ = try await container.privateCloudDatabase.deleteRecord(withID: id) }
                catch let error as CKError where error.code == .unknownItem { }
            }
            fixtureRecords.removeAll { layeredIDs.contains($0) }
            print("Independent layered snapshots, 2 MiB encrypted chunks, manifest-only refresh, credential proof and exact cleanup passed")
            // A cold/filtered large native read uses a protected asset only
            // for the typed read, never for a mutation or arbitrary request.
            let largeRead = BridgeRequestEnvelope(route: route, bridgeID: bridge, operation: .nativeRead,
                payload: .init(nativeRead: .init(resource: .tasks, ids: [], query: [])))
            track(largeRead)
            try await store.enqueue(largeRead, key: key)
            _ = try await store.claim(largeRead.requestID, availability: availability, key: key)
            let readData = Data(repeating: 42, count: 2 * 1024 * 1024)
            let readReply = BridgeReplyEnvelope(requestID: largeRead.requestID, route: route, bridgeID: bridge,
                state: .succeeded, httpStatus: 200, response: readData, completed: Date())
            let readReceipt = try await BridgeAPIRunner.complete(readReply, request: largeRead,
                store: store, key: key, authorized: { true })
            guard readReceipt.response == nil, let receipt = readReceipt.attachment else { throw BridgeCloudError.invalidRecord }
            let readFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: readFolder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: readFolder) }
            let readDestination = readFolder.appendingPathComponent("read")
            try await store.fetchAttachment(BridgeTicket(largeRead), receipt: receipt, key: key, destination: readDestination)
            guard try Data(contentsOf: readDestination) == readData else { throw BridgeCloudError.invalidRecord }
            try await store.acknowledge(BridgeTicket(largeRead), key: key)
            let largeReadID = CKRecord.ID(recordName: "request." + largeRead.requestID.uuidString, zoneID: fixtureZone)
            _ = try await container.privateCloudDatabase.deleteRecord(withID: largeReadID)
            fixtureRecords.removeAll { $0 == largeReadID }
            print("2 MiB cold native read encrypted asset receipt and exact cleanup passed")
            let health = BridgeRequestEnvelope(route: route, bridgeID: bridge, operation: .health)
            track(health)
            try await store.enqueue(health, key: key)
            let otherRoute = BridgeRouteIdentity(serverID: route.serverID, credentialScope: String(repeating: "b", count: 64))
            let otherAvailability = BridgeAvailability(route: otherRoute, bridgeID: bridge, enabled: true,
                lastSeen: Date(), supported: [.health], hostName: "Synthetic alternate scope")
            let other = BridgeRequestEnvelope(route: otherRoute, bridgeID: bridge, operation: .health)
            track(other)
            try await store.enqueue(other, key: key)
            let firstQueue = try await store.queued(for: bridge, route: route, limit: 4)
            let otherQueue = try await store.queued(for: bridge, route: otherRoute, limit: 4)
            guard firstQueue.map(\.id) == [health.requestID], otherQueue.map(\.id) == [other.requestID] else {
                throw BridgeCloudError.invalidRecord
            }
            // Expired and stale claims are recovered without re-executing; an
            // active (simulated long-running) claim must be excluded.
            let expired = BridgeRequestEnvelope(route: route, bridgeID: bridge,
                created: Date().addingTimeInterval(-1000), operation: .health)
            track(expired)
            try await store.enqueue(expired, key: key)
            _ = try await store.claim(other.requestID, availability: otherAvailability, key: key)
            let hypotheticalLater = Date().addingTimeInterval(301)
            try await store.expireAndRecover(otherAvailability, key: key, now: hypotheticalLater, excludingClaim: other.requestID)
            guard try await store.result(for: BridgeTicket(other), key: key) == nil else { throw BridgeCloudError.invalidRecord }
            try await store.expireAndRecover(otherAvailability, key: key, now: hypotheticalLater)
            guard try await store.result(for: BridgeTicket(other), key: key)?.state == .uncertain else { throw BridgeCloudError.invalidRecord }
            try await store.acknowledge(BridgeTicket(other), key: key)
            try await store.expireAndRecover(availability, key: key)
            guard try await store.result(for: BridgeTicket(expired), key: key)?.state == .expired else { throw BridgeCloudError.invalidRecord }
            try await store.acknowledge(BridgeTicket(expired), key: key)
            availability = BridgeAvailability(route: route, bridgeID: bridge, enabled: true, lastSeen: Date(), supported: [.health,.downloadFile], hostName: "Bridge schema fixture")
            try await store.publish(availability)
            _ = try await store.claim(health.requestID, availability: availability, key: key)
            try await store.complete(.init(requestID: health.requestID, route: route, bridgeID: bridge,
                 state: .succeeded, httpStatus: 200, response: Data("fixture health".utf8), completed: Date()), key: key)
            guard let reply = try await store.result(for: BridgeTicket(health), key: key),
                  reply.response == Data("fixture health".utf8) else { throw BridgeCloudError.invalidRecord }
            try await store.acknowledge(BridgeTicket(health), key: key)
            let file = BridgeRequestEnvelope(route: route, bridgeID: bridge, operation: .downloadFile,
                                             payload: .init(download: .init(source: .global, id: "synthetic")))
            track(file)
            try await store.enqueue(file, key: key)
            _ = try await store.claim(file.requestID, availability: availability, key: key)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                   attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let source = folder.appendingPathComponent("plain")
            let encrypted = folder.appendingPathComponent("sealed")
            let destination = folder.appendingPathComponent("recovered")
            let fixture = Data("synthetic CloudKit asset".utf8)
            try fixture.write(to: source)
            var assetReply = BridgeReplyEnvelope(requestID: file.requestID, route: route, bridgeID: bridge,
                        state: .succeeded, httpStatus: 200, response: nil, completed: Date())
            let metadata = try BridgeFileCipher.encrypt(source: source, target: encrypted, key: key, binding: assetReply.binding)
            assetReply.attachment = metadata
            try await store.complete(assetReply, key: key, sealedAsset: encrypted)
            try await store.fetchAttachment(BridgeTicket(file), receipt: metadata, key: key, destination: destination)
            let recovered = try Data(contentsOf: destination)
            guard recovered == fixture else { throw BridgeCloudError.invalidRecord }
            try await store.acknowledge(BridgeTicket(file), key: key)
            let retainedReceipts = BridgeRetention(receiptDays: .thirty, snapshotDays: .thirty, attachmentDays: .one)
            let assetOnly = try await store.purge(availability, retention: retainedReceipts, now: Date().addingTimeInterval(2 * 86400))
            guard assetOnly == 1,
                  try await store.result(for: BridgeTicket(file), key: key)?.state == .succeeded else {
                throw BridgeCloudError.invalidRecord
            }
            let missing = folder.appendingPathComponent("expired-asset")
            do {
                try await store.fetchAttachment(BridgeTicket(file), receipt: metadata, key: key, destination: missing)
                throw BridgeCloudError.invalidTransition
            } catch BridgeCloudError.invalidRecord { }
            try await store.publish(.init(route: route, bridgeID: bridge, enabled: false, lastSeen: Date(), supported: []))
            let found = try await store.discover(serverID: route.serverID)
            guard found.contains(where: { $0.bridgeID == bridge && !$0.enabled }) else { throw BridgeCloudError.invalidRecord }
            let count = try await store.purge(availability, retention: .init(), clearAcknowledged: true)
            guard count == 3 else { throw BridgeCloudError.invalidRecord }
            let otherCount = try await store.purge(otherAvailability, retention: .init(), clearAcknowledged: true)
            guard otherCount == 1 else { throw BridgeCloudError.invalidRecord }
            // Remove only the disabled, freshly created synthetic availability.
            _ = try await container.privateCloudDatabase.deleteRecord(withID: fixtureID)
            return "\(expected) CloudKit scoped queue, stale claim exclusion/recovery, expiry, encrypted asset, shared Keychain and exact cleanup passed."
        } catch {
            // These UUIDs were freshly and exclusively generated by this test.
            // Never delete a production user's records on a failed fixture.
            for id in fixtureRecords { _ = try? await container.privateCloudDatabase.deleteRecord(withID: id) }
            throw error
        }
    }
}
#endif
