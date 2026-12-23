import Foundation
import CryptoKit
import CloudKit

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
    func publishLayered(route: BridgeRouteIdentity, bridgeID: UUID, material: Data,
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
        let existing = try await database.records(for: records.map(\.0))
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
        for id in saves.map(\.recordID) {
            guard let saved = result.saveResults[id] else { throw BridgeCloudError.invalidRecord }
            _ = try saved.get()
        }
    }

    func layeredReads(route: BridgeRouteIdentity, bridgeID: UUID, reads: [BridgeNativeRead],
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
        guard request.operation == .downloadFile,
              let reply = try await result(for: request, key: key), reply.state == .succeeded,
              reply.attachment == receipt else { throw BridgeCloudError.invalidRecord }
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
