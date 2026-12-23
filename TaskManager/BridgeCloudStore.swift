import Foundation
import CryptoKit
import CloudKit
import Compression

enum BridgeCloudError: LocalizedError {
    case invalidRecord, invalidKey, invalidTransition, payloadTooLarge
    var errorDescription: String? {
        switch self {
        case .invalidRecord: "The iCloud Bridge record is invalid."
        case .invalidKey: "The iCloud Bridge key is not available."
        case .invalidTransition: "This request has already been handled."
        case .payloadTooLarge: "This request is too large for iCloud Bridge."
        }
    }
}

/// Encryption keys are supplied by a device-scoped Keychain-backed
/// coordinator. CloudKit never receives the key or plaintext request body.
enum BridgeCipher {
    static let maxPayload = 700 * 1024
    static func seal<T: Encodable>(_ value: T, key: SymmetricKey, binding: String) throws -> Data {
        let plaintext = try JSONEncoder().encode(value)
        guard plaintext.count <= maxPayload else { throw BridgeCloudError.payloadTooLarge }
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: Data(binding.utf8))
        guard let combined = box.combined else { throw BridgeCloudError.invalidRecord }
        return combined
    }
    static func open<T: Decodable>(_ type: T.Type, data: Data,
                                   key: SymmetricKey, binding: String) throws -> T {
        guard data.count <= maxPayload + 64 else { throw BridgeCloudError.payloadTooLarge }
        let box = try AES.GCM.SealedBox(combined: data)
        return try JSONDecoder().decode(type, from: AES.GCM.open(box, using: key,
            authenticating: Data(binding.utf8)))
    }
}

/// One bounded, replace-in-place encrypted snapshot per existing heartbeat.
/// The credential proof is keyed and only inside the ciphertext. A profile
/// password rotation must never expose snapshots collected with old credentials.
struct BridgeReadSnapshot: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let key: Data
        let data: Data
        let collected: Date
        var partial: Bool? = nil
    }
    let route: BridgeRouteIdentity
    let bridgeID: UUID
    let credentialProof: Data
    let entries: [Entry]

    static let maximumBytes = 300 * 1024
    static let maximumAge: TimeInterval = 75

    static func proof(_ material: Data, key: SymmetricKey) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: material, using: key))
    }
    static func binding(_ route: BridgeRouteIdentity, _ bridgeID: UUID) -> String {
        "tmbridge.v1.snapshot." + route.serverID.uuidString + "." + route.credentialScope + "." + bridgeID.uuidString
    }
    func seal(key: SymmetricKey) throws -> Data {
        try BridgeCipher.seal(self, key: key, binding: Self.binding(route, bridgeID))
    }
    static func entry(in host: BridgeAvailability, credentialMaterial: Data,
                      operation: BridgeOperation, payload: BridgePayload,
                      key: SymmetricKey, now: Date = Date()) throws -> Entry? {
        guard BridgeReadCachePolicy.permits(operation, payload),
              host.available(at: now, for: operation), let sealed = host.sealedReadSnapshot else { return nil }
        let snapshot = try BridgeCipher.open(Self.self, data: sealed, key: key,
                                            binding: binding(host.route, host.bridgeID))
        guard snapshot.route == host.route, snapshot.bridgeID == host.bridgeID,
              snapshot.entries.count <= BridgeReadCachePolicy.warmReads.count,
              snapshot.credentialProof == proof(credentialMaterial, key: key) else { return nil }
        let cacheKey = try BridgeReadCachePolicy.key(operation, payload)
        return snapshot.entries.first {
            $0.key == cacheKey && $0.collected <= now.addingTimeInterval(10) &&
            now.timeIntervalSince($0.collected) <= maximumAge && $0.data.count <= maximumBytes
        }
    }
}

/// A single replace-in-place high-frequency feed per enabled host/route.
/// No new record type or searchable sensitive session identifier is required.
struct BridgeActiveSnapshot: Codable, Sendable {
    let route: BridgeRouteIdentity
    let bridgeID: UUID
    let credentialProof: Data
    let entries: [BridgeReadSnapshot.Entry]
    let published: Date
    static let maximumAge: TimeInterval = 25

    var binding: String {
        "tmbridge.v1.active." + route.serverID.uuidString + "." + route.credentialScope + "." + bridgeID.uuidString
    }
    func entry(operation: BridgeOperation, payload: BridgePayload, material: Data,
               key: SymmetricKey, now: Date = Date()) throws -> BridgeReadSnapshot.Entry? {
        guard BridgeReadCachePolicy.activeSession(operation, payload) != nil,
              entries.count <= 2 * BridgeActiveFeedSchedule.maximum,
              published <= now.addingTimeInterval(10), now.timeIntervalSince(published) <= Self.maximumAge,
              credentialProof == BridgeReadSnapshot.proof(material, key: key) else { return nil }
        let cacheKey = try BridgeReadCachePolicy.key(operation, payload)
        return entries.first {
            $0.key == cacheKey && $0.collected <= now.addingTimeInterval(10) &&
            now.timeIntervalSince($0.collected) <= Self.maximumAge &&
            $0.data.count <= BridgeReadSnapshot.maximumBytes
        }
    }
}

/// Independently encrypted record for one exact list / session read.
struct BridgeLayeredSnapshot: Codable, Sendable {
    static let maximumLogicalBytes = 8 * 1024 * 1024
    let route: BridgeRouteIdentity
    let bridgeID: UUID
    let credentialProof: Data
    let entry: BridgeReadSnapshot.Entry

    static func name(route: BridgeRouteIdentity, bridgeID: UUID, readKey: Data, key: SymmetricKey) -> String {
        let digest = HMAC<SHA256>.authenticationCode(for: readKey, using: key)
            .map { String(format: "%02x", $0) }.joined()
        return "cache." + bridgeID.uuidString + "." + route.serverID.uuidString + "." + route.credentialScope + "." + digest
    }
    func verified(read: BridgeNativeRead, material: Data, key: SymmetricKey, now: Date = Date()) -> BridgeReadSnapshot.Entry? {
        guard BridgeReadCachePolicy.layered(read),
              entry.key == (try? BridgeReadCachePolicy.key(.nativeRead, .init(nativeRead: read))),
              credentialProof == BridgeReadSnapshot.proof(material, key: key),
              entry.collected <= now.addingTimeInterval(10),
              now.timeIntervalSince(entry.collected) <= BridgeReadCachePolicy.snapshotAge(read),
              entry.data.count <= BridgeReadSnapshot.maximumBytes else { return nil }
        return entry
    }
}

/// Versioned manifest and immutable content-addressed blocks. Compression and
/// hashes are authenticated inside ciphertext; record names are keyed and scoped.
struct BridgeLayeredManifest: Codable, Sendable {
    struct Block: Codable, Hashable, Sendable {
        let hash: Data
        let bytes: Int
    }
    let version: Int
    let route: BridgeRouteIdentity
    let bridgeID: UUID
    let credentialProof: Data
    let readKey: Data
    let collected: Date
    let partial: Bool?
    let bytes: Int
    let hash: Data
    let blocks: [Block]

    static let minimumBlock = 32 * 1024
    static let maximumBlock = 192 * 1024
    static let maximumBlocks = BridgeLayeredSnapshot.maximumLogicalBytes / minimumBlock + 1
    static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    // Gear-style rolling segmentation: an insertion does not shift every
    // subsequent block as a fixed-size split would. Bound even pathological input.
    private static let gear: [UInt64] = (0..<256).map { i in
        var x = UInt64(i) &+ 0x9e3779b97f4a7c15
        x = (x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
        x = (x ^ (x >> 27)) &* 0x94d049bb133111eb
        return x ^ (x >> 31)
    }
    static func split(_ data: Data) -> [Data] {
        guard data.count <= BridgeLayeredSnapshot.maximumLogicalBytes else { return [] }
        var result = [Data]()
        var start = 0, index = 0
        var rolling: UInt64 = 0
        for byte in data {
            rolling = (rolling << 1) &+ gear[Int(byte)]
            index += 1
            let size = index - start
            if size >= maximumBlock || (size >= minimumBlock && rolling & 0xffff == 0) {
                result.append(Data(data[data.startIndex + start..<data.startIndex + index]))
                start = index
                rolling = 0
            }
        }
        if start < index { result.append(Data(data[data.startIndex + start..<data.endIndex])) }
        return result
    }
    static func name(route: BridgeRouteIdentity, bridgeID: UUID, readKey: Data, key: SymmetricKey) -> String {
        "cache2." + String(BridgeLayeredSnapshot.name(route: route, bridgeID: bridgeID, readKey: readKey, key: key).dropFirst(6))
    }
    func blockName(_ block: Block, key: SymmetricKey) -> String {
        var input = Data("tmbridge.v2.block".utf8)
        input.append(credentialProof)
        input.append(Self.digest(readKey))
        input.append(block.hash)
        let suffix = HMAC<SHA256>.authenticationCode(for: input, using: key)
            .map { String(format: "%02x", $0) }.joined()
        return "chunk2." + bridgeID.uuidString + "." + route.serverID.uuidString + "." + route.credentialScope + "." + suffix
    }
    func valid(read: BridgeNativeRead, route: BridgeRouteIdentity, bridgeID: UUID,
               material: Data, key: SymmetricKey, now: Date = Date()) -> Bool {
        guard version == 2, self.route == route, self.bridgeID == bridgeID,
              credentialProof == BridgeReadSnapshot.proof(material, key: key),
              BridgeReadCachePolicy.layered(read),
              readKey == (try? BridgeReadCachePolicy.key(.nativeRead, .init(nativeRead: read))),
              collected <= now.addingTimeInterval(10),
              now.timeIntervalSince(collected) <= BridgeReadCachePolicy.snapshotAge(read),
              (0...BridgeLayeredSnapshot.maximumLogicalBytes).contains(bytes),
              hash.count == 32, blocks.count <= Self.maximumBlocks,
              blocks.allSatisfy({ $0.hash.count == 32 && (1...Self.maximumBlock).contains($0.bytes) }),
              blocks.reduce(0, { $0 + $1.bytes }) == bytes else { return false }
        return true
    }
    func entry(_ data: Data) -> BridgeReadSnapshot.Entry? {
        guard data.count == bytes, Self.digest(data) == hash else { return nil }
        return .init(key: readKey, data: data, collected: collected, partial: partial)
    }
}

struct BridgeLayeredBlock: Codable, Sendable {
    let bytes: Int
    let compressed: Bool
    let data: Data

    init(_ raw: Data) {
        bytes = raw.count
        var target = Data(count: raw.count)
        let capacity = target.count
        let size = target.withUnsafeMutableBytes { out in
            raw.withUnsafeBytes { input in
                guard let dest = out.bindMemory(to: UInt8.self).baseAddress,
                      let source = input.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(dest, capacity, source, raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        compressed = size > 0 && size < raw.count
        data = compressed ? Data(target.prefix(size)) : raw
    }

    func decoded(expected: BridgeLayeredManifest.Block) -> Data? {
        guard bytes == expected.bytes, (1...BridgeLayeredManifest.maximumBlock).contains(bytes),
              data.count <= bytes, !data.isEmpty else { return nil }
        let raw: Data
        if compressed {
            // Fixed-size destination plus one byte detects expansion beyond the
            // declared bound, without allocating attacker-controlled output.
            var target = Data(count: bytes + 1)
            let capacity = target.count
            let size = target.withUnsafeMutableBytes { out in
                data.withUnsafeBytes { input in
                    guard let dest = out.bindMemory(to: UInt8.self).baseAddress,
                          let source = input.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(dest, capacity, source, data.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard size == bytes else { return nil }
            raw = Data(target.prefix(size))
        } else { raw = data }
        guard raw.count == bytes, BridgeLayeredManifest.digest(raw) == expected.hash else { return nil }
        return raw
    }
}

struct BridgeReplyEnvelope: Codable, Equatable, Sendable {
    let requestID: UUID
    let route: BridgeRouteIdentity
    let bridgeID: UUID
    let state: BridgeRequestState
    let httpStatus: Int?
    let response: Data?
    let completed: Date
    var attachment: BridgeAttachmentReceipt? = nil

    var binding: String { "tmbridge.v1.reply." + requestID.uuidString + "." + bridgeID.uuidString }
}

/// Cumulative encrypted data fields, excluding CloudKit headers and metadata.
struct BridgeLayeredTransferStats: Sendable {
    var bytesRead = 0
    var bytesSaved = 0
    var recordsRead = 0
    var recordsSaved = 0
    var manifestsRead = 0
    var manifestsSaved = 0
    var chunksRead = 0
    var chunksSaved = 0
    var chunksReused = 0
}

/// Private CloudKit database only. Only opaque identifiers, queue state and
/// timestamps are searchable; all API data is authenticated ciphertext.
/// The schema must be deployed to production before shipping to TestFlight.
actor BridgeCloudStore {
    static let proposedContainer = "iCloud.com.california3.taskmanager"
    static let zoneName = "TaskManagerBridgeV1"
    static let availabilityType = "BridgeAvailabilityV1"
    static let requestType = "BridgeRequestV1"
    let database: CKDatabase
    let zoneID = CKRecordZone.ID(zoneName: BridgeCloudStore.zoneName, ownerName: CKCurrentUserDefaultName)

    init(container: CKContainer) { database = container.privateCloudDatabase }

    func prepare() async throws {
        _ = try await database.save(CKRecordZone(zoneID: zoneID))
    }

    private func recordID(_ prefix: String, _ value: String) -> CKRecord.ID {
        CKRecord.ID(recordName: prefix + value, zoneID: zoneID)
    }

    private func requestID(_ id: UUID) -> CKRecord.ID { recordID("request.", id.uuidString) }

    static func requestBinding(_ request: BridgeRequestEnvelope) -> String {
        "tmbridge.v1.request." + request.requestID.uuidString + "." + request.bridgeID.uuidString
    }

    func enqueue(_ request: BridgeRequestEnvelope, key: SymmetricKey) async throws {
        let record = CKRecord(recordType: Self.requestType, recordID: requestID(request.requestID))
        record["bridgeID"] = request.bridgeID.uuidString as CKRecordValue
        record["serverID"] = request.route.serverID.uuidString as CKRecordValue
        record["scope"] = request.route.credentialScope as CKRecordValue
        record["state"] = BridgeRequestState.queued.rawValue as CKRecordValue
        record["created"] = request.created as CKRecordValue
        record["expires"] = request.expires as CKRecordValue
        record["snapshot"] = (request.operation.isMutation ? 0 : 1) as CKRecordValue
        record["sealedRequest"] = try BridgeCipher.seal(request, key: key,
                                                       binding: Self.requestBinding(request)) as CKRecordValue
        _ = try await saveExact(record)
    }

    func publish(_ available: BridgeAvailability) async throws {
        guard available.route.valid else { throw BridgeCloudError.invalidRecord }
        let name = available.bridgeID.uuidString + "." + available.route.serverID.uuidString
        let id = recordID("availability.", name)
        let record: CKRecord
        do { record = try await database.record(for: id) }
        catch let error as CKError where error.code == .unknownItem {
            record = CKRecord(recordType: Self.availabilityType, recordID: id)
        }
        record["serverID"] = available.route.serverID.uuidString as CKRecordValue
        record["bridgeID"] = available.bridgeID.uuidString as CKRecordValue
        record["lastSeen"] = available.lastSeen as CKRecordValue
        record["availability"] = try JSONEncoder().encode(available) as CKRecordValue
        _ = try await saveExact(record)
    }

    func discover(serverID: UUID) async throws -> [BridgeAvailability] {
        let query = CKQuery(recordType: Self.availabilityType,
                            predicate: NSPredicate(format: "serverID == %@", serverID.uuidString))
        let records = try await matching(query, limit: 100)
        return records.compactMap { record in
            guard let data = record["availability"] as? Data,
                  let value = try? JSONDecoder().decode(BridgeAvailability.self, from: data),
                  value.route.serverID == serverID,
                  record["bridgeID"] as? String == value.bridgeID.uuidString else { return nil }
            return value
        }
    }

    func discoverAll() async throws -> [BridgeAvailability] {
        let query = CKQuery(recordType: Self.availabilityType, predicate: NSPredicate(value: true))
        return try await matching(query, limit: 250).compactMap { record in
            guard let data = record["availability"] as? Data,
                  let value = try? JSONDecoder().decode(BridgeAvailability.self, from: data),
                  value.route.valid,
                  record["serverID"] as? String == value.route.serverID.uuidString,
                  record["bridgeID"] as? String == value.bridgeID.uuidString else { return nil }
            return value
        }
    }

    private func activeRecordID(route: BridgeRouteIdentity, bridgeID: UUID) -> CKRecord.ID {
        recordID("active.", bridgeID.uuidString + "." + route.serverID.uuidString + "." + route.credentialScope)
    }

    /// Reuse deployed request metadata and completed-read retention. This is
    /// not a claimable queue record and cannot execute a server operation.
    func publishActive(_ snapshot: BridgeActiveSnapshot, key: SymmetricKey) async throws {
        guard snapshot.route.valid, snapshot.entries.count <= 2 * BridgeActiveFeedSchedule.maximum else {
            throw BridgeCloudError.invalidRecord
        }
        let id = activeRecordID(route: snapshot.route, bridgeID: snapshot.bridgeID)
        let record: CKRecord
        do { record = try await database.record(for: id) }
        catch let error as CKError where error.code == .unknownItem {
            record = CKRecord(recordType: Self.requestType, recordID: id)
        }
        record["bridgeID"] = snapshot.bridgeID.uuidString as CKRecordValue
        record["serverID"] = snapshot.route.serverID.uuidString as CKRecordValue
        record["scope"] = snapshot.route.credentialScope as CKRecordValue
        record["state"] = BridgeRequestState.succeeded.rawValue as CKRecordValue
        record["created"] = snapshot.published as CKRecordValue
        record["completed"] = snapshot.published as CKRecordValue
        record["expires"] = snapshot.published.addingTimeInterval(BridgeActiveSnapshot.maximumAge) as CKRecordValue
        record["snapshot"] = 1 as CKRecordValue
        record["acknowledged"] = 1 as CKRecordValue
        record["sealedReply"] = try BridgeCipher.seal(snapshot, key: key, binding: snapshot.binding) as CKRecordValue
        _ = try await saveExact(record)
    }

    func activeSnapshot(route: BridgeRouteIdentity, bridgeID: UUID, key: SymmetricKey) async throws -> BridgeActiveSnapshot? {
        let id = activeRecordID(route: route, bridgeID: bridgeID)
        let records = try await database.records(for: [id], desiredKeys: ["state", "serverID", "scope", "bridgeID", "sealedReply"])
        guard let item = records[id] else { return nil }
        let record: CKRecord
        do { record = try item.get() }
        catch let error as CKError where error.code == .unknownItem { return nil }
        guard record["state"] as? String == BridgeRequestState.succeeded.rawValue,
              record["serverID"] as? String == route.serverID.uuidString,
              record["scope"] as? String == route.credentialScope,
              record["bridgeID"] as? String == bridgeID.uuidString,
              let sealed = record["sealedReply"] as? Data else { throw BridgeCloudError.invalidRecord }
        let binding = BridgeActiveSnapshot(route: route, bridgeID: bridgeID, credentialProof: Data(),
            entries: [], published: .distantPast).binding
        let snapshot = try BridgeCipher.open(BridgeActiveSnapshot.self, data: sealed, key: key, binding: binding)
        guard snapshot.route == route, snapshot.bridgeID == bridgeID else { throw BridgeCloudError.invalidRecord }
        return snapshot
    }

    /// Existing terminal snapshot schema, exact bounded keys, batched CAS.
    /// No plaintext session identifier or new production schema is needed.
    private func publishLegacyLayered(route: BridgeRouteIdentity, bridgeID: UUID, material: Data,
                        entries: [(BridgeNativeRead, BridgeReadSnapshot.Entry)], key: SymmetricKey) async throws {
        guard route.valid, entries.count <= 32 else { throw BridgeCloudError.invalidRecord }
        let records = try entries.map { read, entry -> (CKRecord.ID, BridgeLayeredSnapshot, TimeInterval) in
            let snapshot = BridgeLayeredSnapshot(route: route, bridgeID: bridgeID,
                credentialProof: BridgeReadSnapshot.proof(material, key: key), entry: entry)
            guard snapshot.verified(read: read, material: material, key: key) != nil else { throw BridgeCloudError.invalidRecord }
            let name = BridgeLayeredSnapshot.name(route: route, bridgeID: bridgeID, readKey: entry.key, key: key)
            return (CKRecord.ID(recordName: name, zoneID: zoneID), snapshot, BridgeReadCachePolicy.snapshotAge(read))
        }
        guard !records.isEmpty else { return }
        let existing = try await database.records(for: records.map(\.0), desiredKeys: ["completed"])
        let saves = try records.map { id, snapshot, age -> CKRecord in
            let record: CKRecord
            if let item = existing[id] {
                do { record = try item.get() }
                catch let error as CKError where error.code == .unknownItem {
                    record = CKRecord(recordType: Self.requestType, recordID: id)
                }
            } else { throw BridgeCloudError.invalidRecord }
            record["bridgeID"] = bridgeID.uuidString as CKRecordValue
            record["serverID"] = route.serverID.uuidString as CKRecordValue
            record["scope"] = route.credentialScope as CKRecordValue
            record["state"] = BridgeRequestState.succeeded.rawValue as CKRecordValue
            record["created"] = snapshot.entry.collected as CKRecordValue
            record["completed"] = snapshot.entry.collected as CKRecordValue
            record["expires"] = snapshot.entry.collected.addingTimeInterval(age) as CKRecordValue
            record["snapshot"] = 1 as CKRecordValue
            record["acknowledged"] = 1 as CKRecordValue
            record["sealedReply"] = try BridgeCipher.seal(snapshot, key: key, binding: id.recordName) as CKRecordValue
            return record
        }
        let result = try await database.modifyRecords(saving: saves, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false)
        for record in saves {
            guard let saved = result.saveResults[record.recordID] else { throw BridgeCloudError.invalidRecord }
            _ = try saved.get()
            countLayerRecord(record, saving: true)
        }
    }

    private var transferStats = BridgeLayeredTransferStats()
    func layeredTransferStats() -> BridgeLayeredTransferStats { transferStats }
    private func countLayerRecord(_ record: CKRecord, saving: Bool) {
        guard let bytes = (record["sealedReply"] as? Data)?.count else { return }
        let name = record.recordID.recordName
        if saving {
            transferStats.bytesSaved += bytes
            transferStats.recordsSaved += 1
            if name.hasPrefix("cache2.") { transferStats.manifestsSaved += 1 }
            if name.hasPrefix("chunk2.") { transferStats.chunksSaved += 1 }
        } else {
            transferStats.bytesRead += bytes
            transferStats.recordsRead += 1
            if name.hasPrefix("cache2.") { transferStats.manifestsRead += 1 }
            if name.hasPrefix("chunk2.") { transferStats.chunksRead += 1 }
        }
    }
    private var lastLegacyPublication: [CKRecord.ID: Date] = [:]

    private let layerFields = ["state", "serverID", "scope", "bridgeID", "completed", "expires", "sealedReply"]

    private func layerRecordValid(_ record: CKRecord, route: BridgeRouteIdentity, bridgeID: UUID) -> Bool {
        record["state"] as? String == BridgeRequestState.succeeded.rawValue &&
        record["serverID"] as? String == route.serverID.uuidString &&
        record["scope"] as? String == route.credentialScope &&
        record["bridgeID"] as? String == bridgeID.uuidString
    }

    private func layerRecord(_ id: CKRecord.ID, route: BridgeRouteIdentity, bridgeID: UUID,
                             collected: Date, age: TimeInterval, sealed: Data,
                             previous: CKRecord?) -> CKRecord {
        let record = previous ?? CKRecord(recordType: Self.requestType, recordID: id)
        record["bridgeID"] = bridgeID.uuidString as CKRecordValue
        record["serverID"] = route.serverID.uuidString as CKRecordValue
        record["scope"] = route.credentialScope as CKRecordValue
        record["state"] = BridgeRequestState.succeeded.rawValue as CKRecordValue
        record["created"] = collected as CKRecordValue
        record["completed"] = collected as CKRecordValue
        record["expires"] = collected.addingTimeInterval(age) as CKRecordValue
        record["snapshot"] = 1 as CKRecordValue
        record["acknowledged"] = 1 as CKRecordValue
        record["sealedReply"] = sealed as CKRecordValue
        return record
    }

    private func layerFetch(_ ids: [CKRecord.ID], fields: [String]) async throws -> [CKRecord.ID: CKRecord] {
        var output: [CKRecord.ID: CKRecord] = [:]
        for offset in stride(from: 0, to: ids.count, by: 32) {
            let batch = Array(ids[offset..<min(offset + 32, ids.count)])
            let results = try await database.records(for: batch, desiredKeys: fields)
            for id in batch {
                guard let item = results[id] else { throw BridgeCloudError.invalidRecord }
                do {
                    let record = try item.get()
                    output[id] = record
                    countLayerRecord(record, saving: false)
                }
                catch let error as CKError where error.code == .unknownItem { continue }
            }
        }
        return output
    }

    private func layerSave(_ records: [CKRecord]) async throws {
        for offset in stride(from: 0, to: records.count, by: 16) {
            let batch = Array(records[offset..<min(offset + 16, records.count)])
            let result = try await database.modifyRecords(saving: batch, deleting: [],
                savePolicy: .ifServerRecordUnchanged, atomically: false)
            for record in batch {
                guard let saved = result.saveResults[record.recordID] else { throw BridgeCloudError.invalidRecord }
                _ = try saved.get()
                countLayerRecord(record, saving: true)
            }
        }
    }

    func publishLayered(route: BridgeRouteIdentity, bridgeID: UUID, material: Data,
                        entries: [(BridgeNativeRead, BridgeReadSnapshot.Entry)], key: SymmetricKey) async throws {
        guard route.valid, entries.count <= 32 else { throw BridgeCloudError.invalidRecord }
        let proof = BridgeReadSnapshot.proof(material, key: key)
        var prepared: [(BridgeLayeredManifest, CKRecord.ID, TimeInterval, [CKRecord.ID: Data])] = []
        var seen: Set<CKRecord.ID> = []
        for (read, entry) in entries {
            guard entry.data.count <= BridgeLayeredSnapshot.maximumLogicalBytes else { throw BridgeCloudError.payloadTooLarge }
            let raw = BridgeLayeredManifest.split(entry.data)
            let refs = raw.map { BridgeLayeredManifest.Block(hash: BridgeLayeredManifest.digest($0), bytes: $0.count) }
            let manifest = BridgeLayeredManifest(version: 2, route: route, bridgeID: bridgeID,
                credentialProof: proof, readKey: entry.key, collected: entry.collected, partial: entry.partial,
                bytes: entry.data.count, hash: BridgeLayeredManifest.digest(entry.data), blocks: refs)
            guard manifest.valid(read: read, route: route, bridgeID: bridgeID, material: material, key: key) else {
                throw BridgeCloudError.invalidRecord
            }
            let age = BridgeReadCachePolicy.snapshotAge(read)
            let mid = CKRecord.ID(recordName: BridgeLayeredManifest.name(route: route, bridgeID: bridgeID,
                readKey: entry.key, key: key), zoneID: zoneID)
            var chunks: [CKRecord.ID: Data] = [:]
            for (ref, bytes) in zip(refs, raw) {
                chunks[CKRecord.ID(recordName: manifest.blockName(ref, key: key), zoneID: zoneID)] = bytes
            }
            guard seen.insert(mid).inserted else { throw BridgeCloudError.invalidRecord }
            prepared.append((manifest, mid, age, chunks))
        }
        let old = try await layerFetch(prepared.map { $0.1 }, fields: ["completed"])
        prepared = prepared.filter { item in
            guard let date = old[item.1]?["completed"] as? Date else { return true }
            return date <= item.0.collected
        }
        let allChunks = Set(prepared.flatMap { $0.3.keys })
        let current = try await layerFetch(Array(allChunks), fields: ["state", "serverID", "scope", "bridgeID", "completed", "expires"])
        var needed: [CKRecord.ID] = []
        for (manifest, _, _, chunks) in prepared {
            for id in chunks.keys {
                if let prior = current[id], layerRecordValid(prior, route: route, bridgeID: bridgeID),
                   let date = prior["completed"] as? Date,
                   manifest.collected.timeIntervalSince(date) < 1800 {
                    transferStats.chunksReused += 1
                    continue
                }
                needed.append(id)
            }
        }
        // Fetch full records only for renewal; the common unchanged case
        // downloads metadata, not ciphertext. Use the latest change tag.
        let renewing = try await layerFetch(needed.filter { current[$0] != nil }, fields: layerFields)
        let neededSet = Set(needed)
        var saves: [CKRecord] = []
        for (manifest, _, age, chunks) in prepared {
            for (id, bytes) in chunks where neededSet.contains(id) {
                let sealed = try BridgeCipher.seal(BridgeLayeredBlock(bytes), key: key, binding: id.recordName)
                saves.append(layerRecord(id, route: route, bridgeID: bridgeID, collected: manifest.collected,
                    age: max(age, 3600), sealed: sealed, previous: renewing[id]))
            }
        }
        try await layerSave(saves)
        // All block writes must finish before any manifest is committed.
        let manifests = try prepared.map { manifest, mid, age, _ in
            let sealed = try BridgeCipher.seal(manifest, key: key, binding: mid.recordName)
            return layerRecord(mid, route: route, bridgeID: bridgeID, collected: manifest.collected,
                age: age, sealed: sealed, previous: old[mid])
        }
        try await layerSave(manifests)
        // Compatibility for still-installed Build110. Publish old small exact
        // records only at half their freshness window and never before v2.
        // Bound the in-memory cadence index to avoid long-running growth.
        if lastLegacyPublication.count > 1024 { lastLegacyPublication.removeAll() }
        let legacy = entries.filter { read, entry in
            guard !BridgeReadCachePolicy.wikiDetail(read), entry.data.count <= BridgeReadSnapshot.maximumBytes else { return false }
            let id = CKRecord.ID(recordName: BridgeLayeredSnapshot.name(route: route, bridgeID: bridgeID,
                readKey: entry.key, key: key), zoneID: zoneID)
            return entry.collected.timeIntervalSince(lastLegacyPublication[id] ?? .distantPast) >=
                BridgeReadCachePolicy.snapshotAge(read) / 2
        }
        if !legacy.isEmpty {
            do {
                try await publishLegacyLayered(route: route, bridgeID: bridgeID, material: material, entries: legacy, key: key)
                for (_, entry) in legacy {
                    let id = CKRecord.ID(recordName: BridgeLayeredSnapshot.name(route: route, bridgeID: bridgeID,
                        readKey: entry.key, key: key), zoneID: zoneID)
                    lastLegacyPublication[id] = entry.collected
                }
            } catch { /* v2 committed successfully; Build110 retains queue fallback */ }
        }
    }

    func layeredReads(route: BridgeRouteIdentity, bridgeID: UUID, reads: [BridgeNativeRead],
                      material: Data, key: SymmetricKey,
                      cached: [Data: BridgeReadSnapshot.Entry] = [:]) async throws -> [BridgeReadSnapshot.Entry] {
        guard route.valid, reads.count <= 64 else { throw BridgeCloudError.invalidRecord }
        var exact: [CKRecord.ID: BridgeNativeRead] = [:]
        for read in reads where BridgeReadCachePolicy.layered(read) {
            let readKey = try BridgeReadCachePolicy.key(.nativeRead, .init(nativeRead: read))
            exact[CKRecord.ID(recordName: BridgeLayeredManifest.name(route: route, bridgeID: bridgeID,
                readKey: readKey, key: key), zoneID: zoneID)] = read
        }
        let records = try await layerFetch(Array(exact.keys), fields: layerFields)
        var entries: [BridgeReadSnapshot.Entry] = []
        var fallback: [BridgeNativeRead] = []
        var pending: [(BridgeNativeRead, BridgeLayeredManifest, [Data: Data])] = []
        var missing: Set<CKRecord.ID> = []
        var logicalPending = 0
        // Match and authenticate every manifest first. Batch all changed
        // blocks across all requested lists/sessions instead of one network
        // round trip per session. Limit total assembly to 32 MiB per call.
        for (id, read) in exact {
            guard let record = records[id], layerRecordValid(record, route: route, bridgeID: bridgeID),
                  let sealed = record["sealedReply"] as? Data,
                  let manifest = try? BridgeCipher.open(BridgeLayeredManifest.self, data: sealed,
                          key: key, binding: id.recordName),
                  manifest.valid(read: read, route: route, bridgeID: bridgeID, material: material, key: key) else {
                fallback.append(read)
                continue
            }
            if let old = cached[manifest.readKey], let same = manifest.entry(old.data) {
                entries.append(same)
                transferStats.chunksReused += manifest.blocks.count
                continue
            }
            // The next on-demand read can address any key skipped by this
            // speculative batch. Do not turn a large prefetch into a memory spike.
            guard logicalPending + manifest.bytes <= 32 * 1024 * 1024 else { continue }
            logicalPending += manifest.bytes
            var local: [Data: Data] = [:]
            if let old = cached[manifest.readKey] {
                for bytes in BridgeLayeredManifest.split(old.data) { local[BridgeLayeredManifest.digest(bytes)] = bytes }
            }
            for ref in manifest.blocks where local[ref.hash]?.count != ref.bytes {
                missing.insert(CKRecord.ID(recordName: manifest.blockName(ref, key: key), zoneID: zoneID))
            }
            pending.append((read, manifest, local))
        }
        let blocks = try await layerFetch(Array(missing), fields: layerFields)
        for (read, manifest, local) in pending {
            var assembled = Data()
            assembled.reserveCapacity(manifest.bytes)
            for ref in manifest.blocks {
                if let raw = local[ref.hash], raw.count == ref.bytes {
                    assembled.append(raw)
                    transferStats.chunksReused += 1
                    continue
                }
                let bid = CKRecord.ID(recordName: manifest.blockName(ref, key: key), zoneID: zoneID)
                guard let stored = blocks[bid], layerRecordValid(stored, route: route, bridgeID: bridgeID),
                      let sealed = stored["sealedReply"] as? Data,
                      let block = try? BridgeCipher.open(BridgeLayeredBlock.self, data: sealed, key: key, binding: bid.recordName),
                      let raw = block.decoded(expected: ref) else { break }
                assembled.append(raw)
            }
            if let entry = manifest.entry(assembled) { entries.append(entry) }
            else { fallback.append(read) }
        }
        if !fallback.isEmpty {
            entries += try await legacyLayeredReads(route: route, bridgeID: bridgeID, reads: fallback, material: material, key: key)
        }
        return entries
    }

    private func legacyLayeredReads(route: BridgeRouteIdentity, bridgeID: UUID, reads: [BridgeNativeRead],
                      material: Data, key: SymmetricKey) async throws -> [BridgeReadSnapshot.Entry] {
        guard reads.count <= 64 else { throw BridgeCloudError.invalidRecord }
        var exact: [CKRecord.ID: BridgeNativeRead] = [:]
        for read in reads where BridgeReadCachePolicy.layered(read) {
            let readKey = try BridgeReadCachePolicy.key(.nativeRead, .init(nativeRead: read))
            let name = BridgeLayeredSnapshot.name(route: route, bridgeID: bridgeID, readKey: readKey, key: key)
            exact[CKRecord.ID(recordName: name, zoneID: zoneID)] = read
        }
        guard !exact.isEmpty else { return [] }
        let records = try await database.records(for: Array(exact.keys), desiredKeys: ["state", "serverID", "scope", "bridgeID", "sealedReply"])
        for item in records.values {
            if let record = try? item.get() { countLayerRecord(record, saving: false) }
        }
        return records.compactMap { id, result in
            guard let read = exact[id], let record = try? result.get(),
                  record["state"] as? String == BridgeRequestState.succeeded.rawValue,
                  record["serverID"] as? String == route.serverID.uuidString,
                  record["scope"] as? String == route.credentialScope,
                  record["bridgeID"] as? String == bridgeID.uuidString,
                  let data = record["sealedReply"] as? Data,
                  let snapshot = try? BridgeCipher.open(BridgeLayeredSnapshot.self, data: data, key: key, binding: id.recordName),
                  snapshot.route == route, snapshot.bridgeID == bridgeID else { return nil }
            return snapshot.verified(read: read, material: material, key: key)
        }
    }

    func clearActive(route: BridgeRouteIdentity, bridgeID: UUID) async throws {
        do { _ = try await database.deleteRecord(withID: activeRecordID(route: route, bridgeID: bridgeID)) }
        catch let error as CKError where error.code == .unknownItem { }
    }

    struct Queued: Sendable { let id: UUID; let route: BridgeRouteIdentity }

    func queued(for bridge: UUID, route: BridgeRouteIdentity? = nil, limit: Int = 50) async throws -> [Queued] {
        guard (1...50).contains(limit), route?.valid != false else { throw BridgeCloudError.invalidRecord }
        let predicate: NSPredicate
        if let route {
            predicate = NSPredicate(format: "bridgeID == %@ AND serverID == %@ AND scope == %@ AND state == %@ AND expires > %@",
                bridge.uuidString, route.serverID.uuidString, route.credentialScope, BridgeRequestState.queued.rawValue, Date() as NSDate)
        } else {
            predicate = NSPredicate(format: "bridgeID == %@ AND state == %@ AND expires > %@", bridge.uuidString, BridgeRequestState.queued.rawValue, Date() as NSDate)
        }
        let query = CKQuery(recordType: Self.requestType, predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: "created", ascending: true)]
        return try await matching(query, limit: limit, desiredKeys: ["serverID", "scope"]).compactMap {
            guard $0.recordID.recordName.hasPrefix("request."),
                  let id = UUID(uuidString: String($0.recordID.recordName.dropFirst("request.".count))),
                  let raw = $0["serverID"] as? String, let serverID = UUID(uuidString: raw),
                  let scope = $0["scope"] as? String else { return nil }
            let candidate = BridgeRouteIdentity(serverID: serverID, credentialScope: scope)
            return candidate.valid && (route == nil || route == candidate) ? Queued(id: id, route: candidate) : nil
        }
    }

    /// Read the encrypted request and validate it before acquiring the claim.
    /// The record change tag is checked atomically on save. If another bridge
    /// worker claimed this record, no API request should leave the Mac.
    func claim(_ id: UUID, availability: BridgeAvailability, key: SymmetricKey,
               now: Date = Date()) async throws -> BridgeRequestEnvelope {
        let record = try await database.record(for: requestID(id))
        guard record["state"] as? String == BridgeRequestState.queued.rawValue,
              record["bridgeID"] as? String == availability.bridgeID.uuidString,
              record["serverID"] as? String == availability.route.serverID.uuidString,
              record["scope"] as? String == availability.route.credentialScope,
              let data = record["sealedRequest"] as? Data else { throw BridgeCloudError.invalidRecord }
        let binding = "tmbridge.v1.request." + id.uuidString + "." + availability.bridgeID.uuidString
        let request = try BridgeCipher.open(BridgeRequestEnvelope.self, data: data, key: key, binding: binding)
        guard request.requestID == id, request.valid(at: now, for: availability) else {
            throw BridgeCloudError.invalidRecord
        }
        record["state"] = BridgeRequestState.claimed.rawValue as CKRecordValue
        record["claimed"] = now as CKRecordValue
        _ = try await saveExact(record)
        return request
    }

    func complete(_ reply: BridgeReplyEnvelope, key: SymmetricKey, sealedAsset: URL? = nil) async throws {
        guard (reply.attachment != nil) == (sealedAsset != nil),
              reply.attachment == nil || reply.state == .succeeded else { throw BridgeCloudError.invalidRecord }
        let record = try await database.record(for: requestID(reply.requestID))
        guard record["state"] as? String == BridgeRequestState.claimed.rawValue,
              record["serverID"] as? String == reply.route.serverID.uuidString,
              record["scope"] as? String == reply.route.credentialScope,
              record["bridgeID"] as? String == reply.bridgeID.uuidString,
              BridgeTransition.allows(from: .claimed, to: reply.state)
        else { throw BridgeCloudError.invalidTransition }
        record["sealedReply"] = try BridgeCipher.seal(reply, key: key, binding: reply.binding) as CKRecordValue
        record["state"] = reply.state.rawValue as CKRecordValue
        record["completed"] = reply.completed as CKRecordValue
        if let sealedAsset, let attachment = reply.attachment {
            record["sealedAsset"] = CKAsset(fileURL: sealedAsset)
            record["assetBytes"] = attachment.bytes as CKRecordValue
        }
        _ = try await saveExact(record)
    }

    func result(for request: BridgeTicket, key: SymmetricKey) async throws -> BridgeReplyEnvelope? {
        // Poll metadata only; the CKAsset is fetched once the caller
        // explicitly requests the transferred file.
        let id = requestID(request.id)
        let records = try await database.records(for: [id], desiredKeys: ["state", "bridgeID", "serverID", "scope", "sealedReply"])
        guard let item = records[id] else { throw BridgeCloudError.invalidRecord }
        let record = try item.get()
        guard let raw = record["state"] as? String, let state = BridgeRequestState(rawValue: raw),
              record["bridgeID"] as? String == request.bridgeID.uuidString,
              record["serverID"] as? String == request.route.serverID.uuidString,
              record["scope"] as? String == request.route.credentialScope else { throw BridgeCloudError.invalidRecord }
        guard state.terminal else { return nil }
        guard let data = record["sealedReply"] as? Data else { throw BridgeCloudError.invalidRecord }
        let binding = "tmbridge.v1.reply." + request.id.uuidString + "." + request.bridgeID.uuidString
        let reply = try BridgeCipher.open(BridgeReplyEnvelope.self, data: data, key: key, binding: binding)
        guard reply.requestID == request.id, reply.bridgeID == request.bridgeID,
              reply.route == request.route, reply.state == state else { throw BridgeCloudError.invalidRecord }
        return reply
    }

    func fetchAttachment(_ request: BridgeTicket, receipt: BridgeAttachmentReceipt,
                         key: SymmetricKey, destination: URL) async throws {
        let nativeReadAsset = request.operation == .nativeRead &&
            receipt.bytes > 350 * 1024 && receipt.bytes <= BridgeLayeredSnapshot.maximumLogicalBytes
        guard request.operation == .downloadFile || nativeReadAsset,
              let reply = try await result(for: request, key: key), reply.state == .succeeded,
              reply.attachment == receipt, !nativeReadAsset || reply.response == nil else { throw BridgeCloudError.invalidRecord }
        let record = try await database.record(for: requestID(request.id))
        guard let source = (record["sealedAsset"] as? CKAsset)?.fileURL,
              record["bridgeID"] as? String == request.bridgeID.uuidString,
              record["scope"] as? String == request.route.credentialScope else {
            throw BridgeCloudError.invalidRecord
        }
        // CloudKit owns the staged encrypted file. Never remove its cache
        // ourselves; only our protected decrypted destination is written.
        try BridgeFileCipher.decrypt(source: source, destination: destination, receipt: receipt,
                                     key: key, binding: reply.binding)
    }

    func acknowledge(_ request: BridgeTicket, key: SymmetricKey) async throws {
        guard try await result(for: request, key: key) != nil else { throw BridgeCloudError.invalidRecord }
        let record = try await database.record(for: requestID(request.id))
        record["acknowledged"] = 1 as CKRecordValue
        _ = try await saveExact(record)
    }

    /// Close stale requests without executing them. Claimed requests cannot
    /// return to queued: an earlier host process may already have dispatched
    /// the underlying mutation. Report uncertainty instead.
    func expireAndRecover(_ availability: BridgeAvailability, key: SymmetricKey,
                          now: Date = Date(), excludingClaim: UUID? = nil) async throws {
        // Query only expired or stale records for the exact route. A large
        // healthy queue or an old credential scope cannot starve recovery.
        let queued = CKQuery(recordType: Self.requestType, predicate: NSPredicate(format:
            "bridgeID == %@ AND serverID == %@ AND scope == %@ AND state == %@ AND expires <= %@",
            availability.bridgeID.uuidString, availability.route.serverID.uuidString, availability.route.credentialScope,
            BridgeRequestState.queued.rawValue, now as NSDate))
        let claimed = CKQuery(recordType: Self.requestType, predicate: NSPredicate(format:
            "bridgeID == %@ AND serverID == %@ AND scope == %@ AND state == %@ AND claimed < %@",
            availability.bridgeID.uuidString, availability.route.serverID.uuidString, availability.route.credentialScope,
            BridgeRequestState.claimed.rawValue, now.addingTimeInterval(-300) as NSDate))
        let expired = try await matching(queued, limit: 100)
        let stale = try await matching(claimed, limit: 100)
        for record in expired + stale {
            guard record["scope"] as? String == availability.route.credentialScope,
                  record.recordID.recordName.hasPrefix("request."),
                  let id = UUID(uuidString: String(record.recordID.recordName.dropFirst("request.".count))),
                  id != excludingClaim,
                  let raw = record["state"] as? String, let state = BridgeRequestState(rawValue: raw),
                  let data = record["sealedRequest"] as? Data else { continue }
            let binding = "tmbridge.v1.request." + id.uuidString + "." + availability.bridgeID.uuidString
            guard let request = try? BridgeCipher.open(BridgeRequestEnvelope.self, data: data, key: key, binding: binding),
                  request.requestID == id, request.route == availability.route,
                  request.bridgeID == availability.bridgeID else { continue }
            let next: BridgeRequestState
            switch state {
            case .queued where request.expires <= now:
                next = .expired
            case .claimed where (record["claimed"] as? Date).map({ now.timeIntervalSince($0) > 300 }) == true:
                next = .uncertain
            default: continue
            }
            guard BridgeTransition.allows(from: state, to: next) else { continue }
            let reply = BridgeReplyEnvelope(requestID: id, route: request.route, bridgeID: request.bridgeID,
                                            state: next, httpStatus: nil, response: nil, completed: now)
            record["sealedReply"] = try BridgeCipher.seal(reply, key: key, binding: reply.binding) as CKRecordValue
            record["state"] = next.rawValue as CKRecordValue
            record["completed"] = now as CKRecordValue
            _ = try await saveExact(record)
        }
    }

    /// Purge only this locally enabled route's old, acknowledged terminal
    /// messages. Never delete a pending/claimed message or any server data.
    func purge(_ availability: BridgeAvailability, retention: BridgeRetention,
               now: Date = Date(), clearAcknowledged: Bool = false) async throws -> Int {
        let base = NSPredicate(format: "bridgeID == %@ AND serverID == %@ AND scope == %@ AND acknowledged == 1",
            availability.bridgeID.uuidString, availability.route.serverID.uuidString, availability.route.credentialScope)
        let keys = ["scope", "state", "completed", "snapshot", "assetBytes"]
        func page(_ predicate: NSPredicate) async throws -> [CKRecord] {
            let query = CKQuery(recordType: Self.requestType, predicate: predicate)
            query.sortDescriptors = [NSSortDescriptor(key: "completed", ascending: true)]
            return try await matching(query, limit: 100, desiredKeys: keys)
        }
        // Independent TTL queries prevent older retained receipts with no
        // attachments from permanently occupying the first page of an asset
        // sweep. Snapshot vs mutation receipt retention is also independent.
        // Query only metadata: never stage CKAssets solely to count/scan them.
        var candidates: [CKRecord]
        if clearAcknowledged {
            candidates = try await page(base)
        } else {
            func cutoff(_ days: BridgeRetention.Days) -> NSDate {
                now.addingTimeInterval(-Double(days.rawValue) * 86400) as NSDate
            }
            let receipts = NSCompoundPredicate(andPredicateWithSubpredicates: [base,
                NSPredicate(format: "snapshot == 0 AND completed <= %@", cutoff(retention.receiptDays))])
            let snapshots = NSCompoundPredicate(andPredicateWithSubpredicates: [base,
                NSPredicate(format: "snapshot == 1 AND completed <= %@", cutoff(retention.snapshotDays))])
            let assets = NSCompoundPredicate(andPredicateWithSubpredicates: [base,
                NSPredicate(format: "assetBytes >= 0 AND completed <= %@", cutoff(retention.attachmentDays))])
            candidates = try await page(receipts) + page(snapshots) + page(assets)
        }
        var seen: Set<CKRecord.ID> = []
        candidates = candidates.filter { seen.insert($0.recordID).inserted }
        var count = 0
        for record in candidates {
            guard record["scope"] as? String == availability.route.credentialScope,
                  let raw = record["state"] as? String, let state = BridgeRequestState(rawValue: raw)
            else { continue }
            let completed = record["completed"] as? Date
            guard state.terminal, completed != nil else { continue }
            let isSnapshot = (record["snapshot"] as? Int) == 1
            let receiptDue = clearAcknowledged || retention.canPurge(state: state, acknowledged: true,
                                            completed: completed, now: now, snapshot: isSnapshot)
            let assetDue = clearAcknowledged || retention.canPurgeAttachment(state: state, acknowledged: true,
                                            completed: completed, now: now)
            let hasAsset = record["assetBytes"] != nil
            if receiptDue, !hasAsset || assetDue {
                _ = try await database.deleteRecord(withID: record.recordID)
                count += 1
            } else if hasAsset, assetDue {
                // Fetch the full record only for an asset whose own TTL has
                // passed, then validate its current state and remove it by CAS.
                let full = try await database.record(for: record.recordID)
                guard full["scope"] as? String == availability.route.credentialScope,
                      full["state"] as? String == state.rawValue,
                      (full["acknowledged"] as? Int) == 1,
                      full["completed"] as? Date == completed else { continue }
                full["sealedAsset"] = nil
                full["assetBytes"] = nil
                _ = try await saveExact(full)
                count += 1
            }
        }
        return count
    }

    struct Usage: Sendable {
        let bytes: Int
        let records: Int
        let atLeast: Bool
    }

    /// Estimate encoded data and encrypted file bytes, not the iCloud quota.
    /// Fetch only metadata/data fields, never download assets for counting.
    func usage(_ availability: BridgeAvailability) async throws -> Usage {
        let query = CKQuery(recordType: Self.requestType, predicate: NSPredicate(format:
            "bridgeID == %@ AND serverID == %@ AND scope == %@", availability.bridgeID.uuidString,
            availability.route.serverID.uuidString, availability.route.credentialScope))
        let candidates = try await matching(query, limit: 250,
                             desiredKeys: ["scope", "sealedRequest", "sealedReply", "assetBytes"])
        let records = candidates.filter { $0["scope"] as? String == availability.route.credentialScope }
        let bytes = records.reduce(into: 0) { result, record in
            result += (record["sealedRequest"] as? Data)?.count ?? 0
            result += (record["sealedReply"] as? Data)?.count ?? 0
            if let size = record["assetBytes"] as? Int, size > 0 && size <= BridgeFileCipher.maximumBytes {
                result += size + 28 * ((size + BridgeFileCipher.chunkSize - 1) / BridgeFileCipher.chunkSize) + 5
            }
        }
        return Usage(bytes: bytes, records: records.count, atLeast: candidates.count == 250)
    }

    private func saveExact(_ record: CKRecord) async throws -> CKRecord {
        let result = try await database.modifyRecords(saving: [record], deleting: [],
                                                      savePolicy: .ifServerRecordUnchanged, atomically: true)
        guard let result = result.saveResults[record.recordID] else { throw BridgeCloudError.invalidRecord }
        return try result.get()
    }

    private func matching(_ query: CKQuery, limit: Int, desiredKeys: [String]? = nil) async throws -> [CKRecord] {
        let page = try await database.records(matching: query, inZoneWith: zoneID, desiredKeys: desiredKeys, resultsLimit: min(limit, 100))
        var records = try page.matchResults.map { try $0.1.get() }
        var cursor = page.queryCursor
        while let next = cursor, records.count < limit {
            let page = try await database.records(continuingMatchFrom: next, desiredKeys: desiredKeys, resultsLimit: min(limit - records.count, 100))
            records.append(contentsOf: try page.matchResults.map { try $0.1.get() })
            cursor = page.queryCursor
        }
        return records
    }
}
