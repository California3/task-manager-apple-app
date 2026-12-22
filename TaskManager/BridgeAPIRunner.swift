import Foundation
import CryptoKit

/// Only reviewed client operations can cross the bridge. Use the existing API
/// transport, so proxy, TLS, Executor Lock and request path rules stay intact.
struct BridgeAPIInvocation {
    let segments: [String]
    let query: [URLQueryItem]
    let method: String
    let body: Data?
    let rawText: Bool

    init(_ request: BridgeRequestEnvelope) throws {
        guard request.payload.valid(for: request.operation) else { throw BridgeCloudError.invalidRecord }
        let payload = request.payload
        var path: [String]
        var query: [URLQueryItem] = []
        var body: Data? = nil
        var method = "GET"
        var raw = false
        switch request.operation {
        case .health: path = ["api", "health"]
        case .downloadFile: throw BridgeCloudError.invalidRecord
        case .mailMessage:
            guard let mail = payload.mail else { throw BridgeCloudError.invalidRecord }
            struct Payload: Encodable { let message_id: String; let changekey: String? }
            path = ["api","mails","accounts",mail.account,"message"]
            method = "POST"
            body = try JSONEncoder().encode(Payload(message_id: mail.messageID, changekey: mail.changeKey))
        case .nativeMutation:
            guard let mutation = payload.nativeMutation, let segments = mutation.segments else { throw BridgeCloudError.invalidRecord }
            path = segments
            method = mutation.resource.method
            query = mutation.query.map { URLQueryItem(name: $0.name, value: $0.value) }
            body = mutation.body
        case .nativeRead:
            guard let read = payload.nativeRead, let segments = read.segments else { throw BridgeCloudError.invalidRecord }
            path = segments
            raw = read.resource == .filePreview
            query = read.query.map { URLQueryItem(name: $0.name, value: $0.value) }
        case .sessions:
            path = ["api", "claudes"]
            query = [.init(name: "light", value: "true")]
        case .messages:
            guard let sid = payload.sessionID else { throw BridgeCloudError.invalidRecord }
            path = ["api", "claudes", sid, "messages"]
            query = [.init(name: "limit", value: String(payload.limit ?? 50)),
                     .init(name: "max_field_bytes", value: "16000")]
            if let before = payload.before { query.append(.init(name: "before", value: before)) }
        case .tasks: path = ["api", "tasks"]
        case .todos: path = ["api", "todos"]
        case .sendMessage:
            guard let sid = payload.sessionID, let text = payload.text else { throw BridgeCloudError.invalidRecord }
            path = ["api", "claudes", sid, "sdk", "message"]
            method = "POST"
            body = try JSONEncoder().encode(["text": text])
        }
        self.segments = path
        self.query = query
        self.method = method
        self.body = body
        self.rawText = raw
    }
}

/// Never automatically retry a mutation. A claimed record is the durable
/// cloud execution marker; if recording the result fails, leave it claimed
/// for recovery to surface as uncertain (not re-executable).
struct BridgeAPIRunner {
    static func execute(_ request: BridgeRequestEnvelope, localRoute: BridgeRouteIdentity,
                        client: TaskManagerAPI) async -> BridgeReplyEnvelope {
        let state: BridgeRequestState
        var code: Int?
        var response: Data?
        if request.route != localRoute || request.expires <= Date() {
            state = .failed
        } else {
            do {
                let call = try BridgeAPIInvocation(request)
                let result = try await client.resourceResponse(call.segments, query: call.query,
                    method: call.method, body: call.body, contentType: nil, headers: [:], rawText: call.rawText)
                code = result.status
                let oversized = result.data.count > 350 * 1024
                if oversized {
                    state = request.operation.isMutation ? .uncertain : .failed
                } else if (200..<300).contains(result.status) {
                    // A 2xx response is not a send receipt unless the API says ok.
                    if request.operation == .sendMessage {
                        struct Receipt: Decodable { let ok: Bool }
                        if let receipt = try? JSONDecoder().decode(Receipt.self, from: result.data) {
                            state = receipt.ok ? .succeeded : .failed
                        } else { state = .uncertain }
                    } else { state = .succeeded }
                    response = result.data
                } else {
                    state = request.operation.isMutation &&
                        (result.status == 408 || result.status >= 500) ? .uncertain : .failed
                    // Never forward server error pages or headers that could
                    // contain tokens, internal infrastructure or credentials.
                }
            } catch {
                state = request.operation.isMutation ? .uncertain : .failed
            }
        }
        return .init(requestID: request.requestID, route: request.route, bridgeID: request.bridgeID,
                     state: state, httpStatus: code, response: response, completed: Date())
    }
}
