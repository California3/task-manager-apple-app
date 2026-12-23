import Foundation
import CryptoKit

/// Mac-side on-demand attachment retrieval. The original server file is
/// untouched. Only a protected ephemeral plaintext copy and ciphertext are
/// created; both are removed as soon as the CloudKit save completes.
enum BridgeFileRunner {
    static func execute(_ request: BridgeRequestEnvelope, localRoute: BridgeRouteIdentity,
                        client: TaskManagerAPI, store: BridgeCloudStore, key: SymmetricKey,
                        authorized: @MainActor @Sendable () -> Bool) async throws -> BridgeRequestState {
        guard await authorized(), request.route == localRoute, request.expires > Date(),
              request.operation == .downloadFile, let spec = request.payload.download, spec.validated else {
            throw BridgeCloudError.invalidRecord
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TMBridge-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = folder.appendingPathComponent("download")
        let encrypted = folder.appendingPathComponent("ciphertext")
        var body: Data?
        var method = "GET"
        var path: [String]
        var query: [URLQueryItem] = []
        var headers: [String: String] = [:]
        var statuses: Set<Int> = [200]
        switch spec.source {
        case .workspace:
            guard let selected = spec.workspacePath else { throw BridgeCloudError.invalidRecord }
            _ = try ChatAttachment.workspaceReference(selected)
            path = ["api","claudes",spec.id,"file"]
            query = [.init(name: "path", value: selected)]
        case .global:
            path = ["api","files",spec.id,"download"]
            if spec.preview { headers = ["Range":"bytes=0-1048576"]; statuses = [200,206] }
        case .mail:
            guard let message = spec.messageID, let attachment = spec.attachmentID else { throw BridgeCloudError.invalidRecord }
            struct Payload: Encodable { let message_id: String; let changekey: String?; let attachment_id: String }
            body = try JSONEncoder().encode(Payload(message_id: message, changekey: spec.changeKey, attachment_id: attachment))
            path = ["api","mails","accounts",spec.id,"attachment"]
            method = "POST"
        }
        do {
            let call = TaskManagerAPI.DownloadCall(segments: path, query: query, headers: headers, allowedStatuses: statuses,
                                                   method: method, body: body, destination: plain)
            try await client.directDownloadResource(call, maxBytes: spec.preview ? 1_048_577 : BridgeFileCipher.maximumBytes)
            try Task.checkCancellation()
            let binding = "tmbridge.v1.reply." + request.requestID.uuidString + "." + request.bridgeID.uuidString
            let receipt = try BridgeFileCipher.encrypt(source: plain, target: encrypted, key: key, binding: binding)
            var reply = BridgeReplyEnvelope(requestID: request.requestID, route: request.route, bridgeID: request.bridgeID,
                         state: .succeeded, httpStatus: 200, response: nil, completed: Date())
            reply.attachment = receipt
            guard await authorized() else { throw BridgeCloudError.invalidTransition }
            try await store.complete(reply, key: key, sealedAsset: encrypted)
            return .succeeded
        } catch {
            guard await authorized() else { throw BridgeCloudError.invalidTransition }
            let reply = BridgeReplyEnvelope(requestID: request.requestID, route: request.route, bridgeID: request.bridgeID,
                         state: .failed, httpStatus: nil, response: nil, completed: Date())
            try await store.complete(reply, key: key)
            return .failed
        }
    }
}
