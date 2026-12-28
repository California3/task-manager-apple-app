import Foundation
import CoreFoundation

/// Shared wire contract. A bridge receives a typed operation, never a URL,
/// arbitrary method, credentials, or caller-supplied authorization headers.
enum BridgeOperation: String, Codable, CaseIterable, Sendable {
    case health, sessions, messages, tasks, todos, sendMessage, nativeRead, nativeMutation, downloadFile, mailMessage
    var isMutation: Bool { self == .sendMessage || self == .nativeMutation }
}

enum BridgeRequestState: String, Codable, Sendable {
    case queued, claimed, succeeded, failed, expired, uncertain
    var terminal: Bool {
        switch self {
        case .succeeded, .failed, .expired, .uncertain: true
        case .queued, .claimed: false
        }
    }
}

struct BridgeRouteIdentity: Codable, Hashable, Sendable {
    let serverID: UUID
    /// Hash of the canonical saved server transport. Changing route or URL
    /// requires the Mac to explicitly re-enable this route before serving it.
    let credentialScope: String

    var valid: Bool {
        credentialScope.count == 64 && credentialScope.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }
}

/// Bounded, least-recently-scheduled host polling. Active server UUIDs are
/// never scheduled twice, even if a profile route is edited during a job.
struct BridgeHostSchedule {
    private var last: [UUID: UInt64] = [:]
    private var sequence: UInt64 = 0

    mutating func take(ready: [UUID], active: Set<UUID>, maximum: Int = 4) -> [UUID] {
        let ready = Set(ready)
        last = last.filter { ready.contains($0.key) || active.contains($0.key) }
        let slots = max(0, maximum - active.count)
        let selected = ready.subtracting(active).sorted {
            let x = last[$0] ?? 0, y = last[$1] ?? 0
            return x == y ? $0.uuidString < $1.uuidString : x < y
        }.prefix(slots)
        for id in selected { sequence += 1; last[id] = sequence }
        return Array(selected)
    }
}

struct BridgeAvailability: Codable, Equatable, Sendable {
    let route: BridgeRouteIdentity
    let bridgeID: UUID
    let enabled: Bool
    let lastSeen: Date
    let supported: Set<BridgeOperation>
    var hostName: String? = nil
    // Optional, encrypted list snapshot; older clients ignore this field.
    var sealedReadSnapshot: Data? = nil
    // Optional for compatibility with earlier Apple clients and Mac hosts.
    var interactionVersion: Int? = nil

    func available(at now: Date, for operation: BridgeOperation, maxAge: TimeInterval = 120) -> Bool {
        enabled && route.valid && supported.contains(operation) &&
            lastSeen <= now.addingTimeInterval(30) && now.timeIntervalSince(lastSeen) <= maxAge
    }
}

struct BridgePayload: Codable, Equatable, Sendable {
    var sessionID: String? = nil
    var text: String? = nil
    var before: String? = nil
    var limit: Int? = nil
    var nativeRead: BridgeNativeRead? = nil
    var nativeMutation: BridgeNativeMutation? = nil
    var download: BridgeAttachmentRequest? = nil
    var mail: BridgeMailMessageRequest? = nil

    var requiresInteractionSupport: Bool {
        nativeRead?.resource == .interactions || nativeMutation?.resource == .interactionAnswer
    }

    func valid(for operation: BridgeOperation) -> Bool {
        let validSession = sessionID.map { id in
            !id.isEmpty && id.utf8.count <= 256 &&
            id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || $0 == 45 || $0 == 95 }
        } ?? false
        if operation != .nativeRead && nativeRead != nil { return false }
        if operation != .nativeMutation && nativeMutation != nil { return false }
        if operation != .downloadFile && download != nil { return false }
        if operation != .mailMessage && mail != nil { return false }
        switch operation {
        case .mailMessage:
            return sessionID == nil && text == nil && before == nil && limit == nil && mail?.validated == true
        case .downloadFile:
            return sessionID == nil && text == nil && before == nil && limit == nil &&
                download?.validated == true
        case .nativeMutation:
            return sessionID == nil && text == nil && before == nil && limit == nil &&
                nativeMutation?.validated == true
        case .nativeRead:
            return sessionID == nil && text == nil && before == nil && limit == nil &&
                nativeRead?.validated == true
        case .health, .sessions, .tasks, .todos:
            return sessionID == nil && text == nil && before == nil && limit == nil
        case .messages:
            return validSession && text == nil && (before.map { !$0.isEmpty && $0.utf8.count <= 512 && !$0.contains(where: { $0.isNewline }) } ?? true) &&
                (limit.map { (1...100).contains($0) } ?? true)
        case .sendMessage:
            return validSession && before == nil && limit == nil &&
                (text.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                    $0.utf8.count <= 128 * 1024 } ?? false)
        }
    }
}

/// Reviewed native GET endpoints. IDs occupy only predefined positions;
/// a caller cannot send an arbitrary URL, header, path or HTTP method.
enum BridgeReadResource: String, Codable, CaseIterable, Sendable {
    case sessions, session, groups, runners, runner, messages, messageSearch, interactions
    case queue, pins, timeline, reports, report, subagents, nativeTasks, costs, context, artifacts
    case tasks, task, taskLogs, taskFeedback, todos, todo, todoQuestions
    case wikiPages, wikiSearch, wikiPage, wikiInputs, wikiInput
    case files, file, archive, filePreview, skills, mailsAccounts, mailsRules, mailsMessages
    case metricsSheets, metricSheet, metricRow, systemStatus, notifications

    var template: [String] {
        switch self {
        case .sessions: ["api", "claudes"]
        case .session: ["api", "claudes", "{}"]
        case .interactions: ["api", "claudes", "{}", "bridge-interactions"]
        case .groups: ["api", "claudes", "groups"]
        case .runners: ["api", "claudes", "runners"]
        case .runner: ["api", "claudes", "runners", "{}"]
        case .messages: ["api", "claudes", "{}", "messages"]
        case .messageSearch: ["api", "claudes", "search"]
        case .queue: ["api", "claudes", "{}", "queue"]
        case .pins: ["api", "claudes", "{}", "pins"]
        case .timeline: ["api", "claudes", "{}", "timeline"]
        case .reports: ["api", "claudes", "{}", "reports"]
        case .report: ["api", "claudes", "{}", "reports", "{}"]
        case .subagents: ["api", "claudes", "{}", "subagents"]
        case .nativeTasks: ["api", "claudes", "{}", "sdk", "tasks"]
        case .costs: ["api", "claudes", "{}", "cost-tokens"]
        case .context: ["api", "claudes", "{}", "sdk", "context-usage"]
        case .artifacts: ["api", "plugins", "artifacts"]
        case .tasks: ["api", "tasks"]
        case .task: ["api", "tasks", "{}"]
        case .taskLogs: ["api", "tasks", "{}", "logs"]
        case .taskFeedback: ["api", "tasks", "{}", "feedbacks"]
        case .todos: ["api", "todos"]
        case .todo: ["api", "todos", "{}"]
        case .todoQuestions: ["api", "todos", "{}", "questions"]
        case .wikiPages: ["api", "wiki", "pages"]
        case .wikiSearch: ["api", "wiki", "search"]
        case .wikiPage: ["api", "wiki", "pages", "{}"]
        case .wikiInputs: ["api", "wiki", "inputs"]
        case .wikiInput: ["api", "wiki", "inputs", "{}"]
        case .files: ["api", "files"]
        case .file: ["api", "files", "{}"]
        case .archive: ["api", "files", "{}", "archive"]
        case .filePreview: ["api", "files", "{}", "preview"]
        case .skills: ["api", "skills"]
        case .mailsAccounts: ["api", "mails", "accounts"]
        case .mailsRules: ["api", "mails", "rules"]
        case .mailsMessages: ["api", "mails", "accounts", "{}", "messages"]
        case .metricsSheets: ["api", "metrics", "sheets"]
        case .metricSheet: ["api", "metrics", "sheets", "{}"]
        case .metricRow: ["api", "metrics", "rows", "{}"]
        case .systemStatus: ["api", "system", "status"]
        case .notifications: ["api", "claudes", "notify", "log"]
        }
    }

    var queryKeys: Set<String> {
        switch self {
        case .sessions: ["light"]
        case .interactions: ["runner"]
        case .messages: ["limit", "before", "max_field_bytes"]
        case .messageSearch: ["q", "limit"]
        case .subagents: ["include_done", "limit"]
        case .tasks: ["q", "archived", "type", "limit", "offset"]
        case .todos: ["q"]
        case .taskLogs: ["limit", "offset", "after", "tail"]
        case .taskFeedback: ["unacked", "limit"]
        case .wikiPages, .wikiSearch: ["q", "tag", "limit", "offset", "fields"]
        case .wikiInputs: ["status", "limit", "offset"]
        case .files: ["q", "source", "task_id", "limit", "offset", "from", "to", "since", "until", "sort"]
        case .archive: ["limit"]
        case .skills: ["q", "scope", "source"]
        case .mailsMessages: ["q", "rule", "rule_id", "limit", "offset", "folder", "unread", "since", "force", "subject", "from", "body"]
        case .notifications: ["limit", "hours", "since"]
        default: []
        }
    }

    /// Prevent a generic ID slot from matching a more sensitive route
    /// namespace such as settings, unlock or raw file endpoints.
    static let reservedIDs: Set<String> = ["settings", "unlock", "lock", "token", "config",
        "credentials", "admin", "groups", "runners", "runner-models", "search",
        "notify", "browse-dirs", "download", "preview", "exec", "terminal", "command"]
}

/// Only presentation reads may reuse cached data. Health, lifecycle state,
/// control queues, authorization, attachments and mutation preflights stay live.
enum BridgeReadCachePolicy {
    static func permits(_ operation: BridgeOperation, _ payload: BridgePayload) -> Bool {
        guard operation == .nativeRead, let read = payload.nativeRead, read.validated else { return false }
        switch read.resource {
        case .sessions, .groups, .tasks, .todos, .wikiPages, .wikiSearch, .wikiPage, .messages,
             .messageSearch, .files, .skills, .metricsSheets, .notifications, .wikiInputs:
            return true
        default: return false
        }
    }

    /// The dedicated active feed contains only latest transcript pages and
    /// display lifecycle state. Only the presentation path may read the latter.
    static func activeSession(_ operation: BridgeOperation, _ payload: BridgePayload) -> String? {
        guard operation == .nativeRead, let read = payload.nativeRead, read.validated,
              read.ids.count == 1 else { return nil }
        if read.resource == .session, read.query.isEmpty { return read.ids[0] }
        if read.resource == .messages, read.query == [.init(name: "limit", value: "50")] { return read.ids[0] }
        return nil
    }

    static func activeReads(_ sessionID: String) -> [BridgeNativeRead] {
        [
            .init(resource: .session, ids: [sessionID], query: []),
            .init(resource: .messages, ids: [sessionID], query: [.init(name: "limit", value: "50")])
        ].filter(\.validated)
    }

    static func key(_ operation: BridgeOperation, _ payload: BridgePayload) throws -> Data {
        struct Key: Encodable { let operation: BridgeOperation; let payload: BridgePayload }
        var normalized = payload
        if let read = payload.nativeRead {
            normalized.nativeRead = .init(resource: read.resource, ids: read.ids,
                query: read.query.sorted { $0.name < $1.name })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Key(operation: operation, payload: normalized))
    }

    // New records use independent exact read keys, so one large list or
    // rotating active session cannot evict any other warm result.
    static let layeredLists: [BridgeNativeRead] = warmReads + [
        .init(resource: .files, ids: [], query: [.init(name: "limit", value: "200")]),
        .init(resource: .skills, ids: [], query: []),
        .init(resource: .metricsSheets, ids: [], query: []),
        .init(resource: .notifications, ids: [], query: [.init(name: "hours", value: "12")]),
        .init(resource: .wikiInputs, ids: [], query: [.init(name: "limit", value: "20"), .init(name: "offset", value: "0")])
    ]
    static func listInterval(_ read: BridgeNativeRead) -> TimeInterval {
        switch read.resource {
        case .sessions: 8
        case .tasks, .todos, .notifications: 24
        case .groups, .files, .wikiInputs: 60
        default: 180
        }
    }
    static func snapshotAge(_ read: BridgeNativeRead) -> TimeInterval {
        if read.resource == .session { return 25 }
        if read.resource == .messages { return 180 }
        return max(75, listInterval(read) * 3)
    }
    static func wikiDetail(_ read: BridgeNativeRead) -> Bool {
        read.resource == .wikiPage && read.query.isEmpty && read.validated
    }
    static let wikiDetailLimit = 12
    static let wikiDetailMaximumBytes = 512 * 1024
    // Keep detail warming bounded and follow the directory's own ordering.
    static func wikiDetailReads(_ data: Data) -> [BridgeNativeRead] {
        struct Index: Decodable {
            struct Row: Decodable { let id: String }
            let rows: [Row]
        }
        guard let index = try? JSONDecoder().decode(Index.self, from: data) else { return [] }
        var seen = Set<String>()
        return Array(index.rows.prefix(200).compactMap { row in
            let read = BridgeNativeRead(resource: .wikiPage, ids: [row.id], query: [])
            return wikiDetail(read) && seen.insert(row.id).inserted ? read : nil
        }.prefix(wikiDetailLimit))
    }
    static func layered(_ read: BridgeNativeRead) -> Bool {
        layeredLists.contains(read) || wikiDetail(read) || activeSession(.nativeRead, .init(nativeRead: read)) != nil
    }

    // Same server roster contract as the native client. Include sessions
    // with background work, waiting questions or watchers, not just replies.
    struct ActiveRoster {
        let ids: [String]
        let replying: Set<String>
    }
    static func activeRoster(_ data: Data) -> [String]? { activeRosterDetails(data)?.ids }
    static func activeRosterDetails(_ data: Data) -> ActiveRoster? {
        struct Roster: Decodable {
            struct Session: Decodable {
                let id: String
                let running, replying, locked, awaitingUserQuestion, scheduleArmed: Bool?
                let runningSubagents, runningTasks, runningBgTasks: Int?
                let updatedAt: Double?
                var active: Bool {
                    locked != true && (running == true || replying == true ||
                        awaitingUserQuestion == true || scheduleArmed == true ||
                        [runningSubagents, runningTasks, runningBgTasks].contains { ($0 ?? 0) > 0 })
                }
            }
            let sessions: [Session]
        }
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let roster = try? decoder.decode(Roster.self, from: data) else { return nil }
        let active = roster.sessions.filter(\.active).sorted {
            if ($0.replying == true) != ($1.replying == true) { return $0.replying == true }
            return ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0)
        }.prefix(64)
        return .init(ids: active.map(\.id), replying: Set(active.filter { $0.replying == true }.map(\.id)))
    }

    // The native directory expects its full unfiltered result. A bounded
    // prefix is explicitly marked partial so a normal read can fill the tail.
    static func boundedList(_ read: BridgeNativeRead, data: Data, maximumBytes: Int) -> (Data, Bool)? {
        if read.resource == .wikiPages,
           var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let rows = object["rows"] as? [Any], rows.count >= 200 {
            object["rows"] = Array(rows.prefix(200))
            object["bridge_partial"] = true
            guard let result = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
                  result.count <= maximumBytes else { return nil }
            return (result, true)
        }
        guard data.count <= maximumBytes else { return nil }
        return (data, false)
    }

    static let warmReads: [BridgeNativeRead] = [
        .init(resource: .sessions, ids: [], query: [.init(name: "light", value: "true")]),
        .init(resource: .groups, ids: [], query: []),
        .init(resource: .tasks, ids: [], query: []),
        .init(resource: .todos, ids: [], query: []),
        .init(resource: .wikiPages, ids: [], query: [.init(name: "fields", value: "meta")])
    ]
}

/// A bounded priority scheduler: sessions recently opened on a mobile
/// device get the first slot, other active sessions rotate by last sample.
struct BridgeActiveFeedSchedule {
    static let maximum = 3
    private var sampled: [String: Date] = [:]
    mutating func choose(viewed: [String: Date], active: [String], now: Date,
                         replying: Set<String> = [], capacity: Int = Self.maximum) -> [String] {
        let capacity = max(1, min(8, capacity))
        let recent = viewed.filter { now.timeIntervalSince($0.value) < 180 }
            .sorted { $0.value > $1.value }.map(\.key)
        let all = Set(recent + active)
        sampled = sampled.filter { all.contains($0.key) }
        var result = Array(recent.prefix(capacity > 1 ? 1 : 0))
        let priority = Dictionary(active.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        func oldest(_ ids: Set<String>) -> [String] { ids.sorted {
            let a = sampled[$0] ?? .distantPast, b = sampled[$1] ?? .distantPast
            if a != b { return a < b }
            let x = priority[$0] ?? Int.max, y = priority[$1] ?? Int.max
            return x == y ? $0 < $1 : x < y
        }
        }
        // Reserve one rotating reply slot, then preserve at least one fair
        // slot for waiting/background sessions. All of them age equally.
        if capacity - result.count > 1, let hot = oldest(replying.intersection(all).subtracting(result)).first {
            result.append(hot)
        }
        result += oldest(all.subtracting(result)).prefix(capacity - result.count)
        for id in result { sampled[id] = now }
        return result
    }
}

/// Adapt speculative fetch fan-out to route throughput and foreground pressure.
struct BridgeActiveLoadBudget {
    private(set) var capacity = 5
    mutating func observe(elapsed: TimeInterval, failed: Bool, busy: Bool) {
        if busy || failed || elapsed > 10 { capacity = max(3, capacity - 1) }
        else if elapsed < 5 { capacity = min(6, capacity + 1) }
    }
    func allowed(busy: Bool) -> Int { busy ? min(3, capacity) : capacity }
}

/// Failed reads are retried with bounded backoff, not every heartbeat.
struct BridgeRetrySchedule {
    private var failures = 0
    private(set) var next = Date.distantPast
    mutating func record(success: Bool, now: Date, interval: TimeInterval) {
        failures = success ? 0 : min(5, failures + 1)
        let delay = success ? interval : min(300, max(15, interval) * pow(2, Double(failures - 1)))
        next = now.addingTimeInterval(delay)
    }
    func due(at now: Date) -> Bool { now >= next }
}

struct BridgeQueryValue: Codable, Equatable, Sendable {
    let name: String
    let value: String
}
struct BridgeNativeRead: Codable, Equatable, Sendable {
    let resource: BridgeReadResource
    let ids: [String]
    let query: [BridgeQueryValue]

    var validated: Bool {
        guard ids.count == resource.template.filter({ $0 == "{}" }).count,
              ids.allSatisfy({ id in
                  !id.isEmpty && id.utf8.count <= 256 && id != "." && id != ".." &&
                  !BridgeReadResource.reservedIDs.contains(id.lowercased()) &&
                  !id.contains(where: { $0.isWhitespace || $0.isNewline || "/\\%?#".contains($0) })
              }),
              query.count <= 8, Set(query.map(\.name)).count == query.count else { return false }
        if resource == .interactions {
            return query.count == 1 && query[0].name == "runner" &&
                ["sdk", "codex", "pi"].contains(query[0].value)
        }
        return query.allSatisfy { item in
            guard resource.queryKeys.contains(item.name), item.value.utf8.count <= 1024,
                  !item.value.contains(where: { $0.isNewline || $0.asciiValue == 0 }) else { return false }
            switch item.name {
            case "limit": return Int(item.value).map { (1...800).contains($0) } ?? false
            case "max_field_bytes": return Int(item.value).map { (1...16000).contains($0) } ?? false
            case "offset", "after", "tail": return Int(item.value).map { (0...1_000_000).contains($0) } ?? false
            case "light", "include_done", "unacked", "unread": return ["true", "false", "1", "0"].contains(item.value)
            default: return true
            }
        }
    }

    var segments: [String]? {
        guard validated else { return nil }
        var i = 0
        return resource.template.map { element in
            guard element == "{}" else { return element }
            defer { i += 1 }
            return ids[i]
        }
    }

    static func match(segments: [String], query: [BridgeQueryValue]) -> Self? {
        let ordered = BridgeReadResource.allCases.sorted {
            $0.template.filter({ $0 == "{}" }).count < $1.template.filter({ $0 == "{}" }).count
        }
        for resource in ordered where resource.template.count == segments.count {
            var ids: [String] = []
            var matches = true
            for (part, actual) in zip(resource.template, segments) {
                if part == "{}" { ids.append(actual) }
                else if part != actual { matches = false; break }
            }
            if matches {
                let value = Self(resource: resource, ids: ids, query: query)
                if value.validated { return value }
            }
        }
        return nil
    }
}

/// Native operations whose payloads and routes are explicitly reviewed.
//// No credential, arbitrary program, admin header or unrestricted shell
/// endpoint may be submitted through these cases.
enum BridgeMutationResource: String, Codable, CaseIterable, Sendable {
    case enqueue, popQueue, clearQueue, renameSession, starSession, createGroup, moveGroup,
         createTaskTodo, editTodo, doneTodo, todoQuestion, cancelTodo, resumeTodo,
         tidyTodo, archiveTask, feedbackTask, saveWikiPage, wikiInput, retryWikiInput, interactionAnswer

    /// Independently set session metadata; must not replay an earlier
    /// message or answer. Only the normal-route coordinator uses this class.
    var isIndependentSessionMetadata: Bool {
        self == .renameSession || self == .starSession || self == .moveGroup
    }

    var method: String {
        switch self {
        case .popQueue, .clearQueue: "DELETE"
        case .renameSession, .starSession, .moveGroup, .editTodo: "PATCH"
        default: "POST"
        }
    }

    var template: [String] {
        switch self {
        case .enqueue, .clearQueue: ["api", "claudes", "{}", "queue"]
        case .interactionAnswer: ["api", "claudes", "{}", "bridge-interactions"]
        case .popQueue: ["api", "claudes", "{}", "queue", "last"]
        case .renameSession: ["api", "claudes", "{}"]
        case .starSession: ["api", "claudes", "{}", "star"]
        case .createGroup: ["api", "claudes", "groups"]
        case .moveGroup: ["api", "claudes", "{}", "group"]
        case .createTaskTodo: ["api", "todos"]
        case .editTodo: ["api", "todos", "{}"]
        case .doneTodo: ["api", "todos", "{}", "done"]
        case .todoQuestion: ["api", "todos", "{}", "questions"]
        case .cancelTodo: ["api", "todos", "{}", "cancel"]
        case .resumeTodo: ["api", "todos", "{}", "resume"]
        case .tidyTodo: ["api", "todos", "{}", "questions", "tidy"]
        case .archiveTask: ["api", "tasks", "{}", "archive"]
        case .feedbackTask: ["api", "tasks", "{}", "feedbacks"]
        case .saveWikiPage: ["api", "wiki", "pages"]
        case .wikiInput: ["api", "wiki", "inputs"]
        case .retryWikiInput: ["api", "wiki", "inputs", "{}", "retry"]
        }
    }

    var bodyKeys: Set<String> {
        switch self {
        case .enqueue: ["message"]
        case .interactionAnswer: ["runner", "kind", "id", "tool", "behavior", "mode", "content", "value", "confirmed", "cancelled"]
        case .renameSession: ["title", "title_locked"]
        case .starSession: ["starred"]
        case .createGroup: ["name"]
        case .moveGroup: ["group_id", "expected_group_id"]
        case .createTaskTodo, .editTodo: ["title", "body", "priority"]
        case .todoQuestion: ["question"]
        case .feedbackTask: ["action", "note", "payload"]
        case .saveWikiPage: ["id", "title", "content", "mode"]
        case .wikiInput: ["kind", "title", "raw_content", "source_meta"]
        default: []
        }
    }
}

struct BridgeNativeMutation: Codable, Equatable, Sendable {
    let resource: BridgeMutationResource
    let ids: [String]
    let query: [BridgeQueryValue]
    let body: Data?

    var validated: Bool {
        guard ids.count == resource.template.filter({ $0 == "{}" }).count,
              ids.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 && $0 != "." && $0 != ".." &&
                  !BridgeReadResource.reservedIDs.contains($0.lowercased()) &&
                  !$0.contains(where: { $0.isWhitespace || $0.isNewline || "/\\%?#".contains($0) }) }),
              query.count <= 1 else { return false }
        if resource == .archiveTask {
            guard query.count == 1, query[0].name == "archived",
                  ["true", "false"].contains(query[0].value) else { return false }
        } else if !query.isEmpty { return false }
        if resource.bodyKeys.isEmpty { return body == nil || body?.isEmpty == true || body == Data("{}".utf8) }
        guard let body, body.count <= 128 * 1024,
              let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              !fields.isEmpty, Set(fields.keys).isSubset(of: resource.bodyKeys) else { return false }
        // For structured metadata never pass arbitrary dictionaries or arrays.
        // Each accepted nested object below has an explicit field vocabulary.
        for (key, value) in fields {
            if value is String || value is NSNumber || value is NSNull { continue }
            if key == "payload", resource == .feedbackTask,
               let payload = value as? [String: String], payload.isEmpty { continue }
            if key == "source_meta", resource == .wikiInput,
               let source = value as? [String: String], Set(source.keys) == ["url"],
               let urlText = source["url"], let url = URLComponents(string: urlText),
               ["http","https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
               url.user == nil, url.password == nil { continue }
            return false
        }
        switch resource {
        case .interactionAnswer:
            guard let runner = fields["runner"] as? String, ["sdk","codex","pi"].contains(runner),
                  let kind = fields["kind"] as? String, let id = fields["id"] as? String,
                  !id.isEmpty, id.utf8.count <= 256, !id.contains(where: { $0.isNewline || $0.asciiValue == 0 }) else { return false }
            if kind == "permission" {
                guard runner != "pi", let tool = fields["tool"] as? String, !tool.isEmpty, tool.utf8.count <= 256,
                      let behavior = fields["behavior"] as? String, ["allow","deny"].contains(behavior),
                      Set(fields.keys).isSubset(of: ["runner","kind","id","tool","behavior","mode","content"]) else { return false }
                if tool == "AskUserQuestion" && behavior != "deny" { return false }
                if let mode = fields["mode"] { guard tool == "ExitPlanMode", behavior == "allow", mode as? String == "default" else { return false } }
                return behavior == "deny" ? fields["content"] is String : fields["content"] == nil
            }
            guard kind == "runner", runner == "pi",
                  Set(fields.keys).isSubset(of: ["runner","kind","id","value","confirmed","cancelled"]) else { return false }
            let choices = ["value","confirmed","cancelled"].filter { fields[$0] != nil }
            guard choices.count == 1 else { return false }
            if fields["value"] is String { return true }
            if let confirmed = fields["confirmed"] as? NSNumber, CFGetTypeID(confirmed) == CFBooleanGetTypeID() { return true }
            if let cancelled = fields["cancelled"] as? NSNumber, CFGetTypeID(cancelled) == CFBooleanGetTypeID(), cancelled.boolValue { return true }
            return false
        case .feedbackTask: return ["pause","resume","retry","cancel","note"].contains(fields["action"] as? String ?? "")
        case .saveWikiPage: return ["create_only","upsert"].contains(fields["mode"] as? String ?? "") &&
            fields["title"] is String && fields["content"] is String
        case .wikiInput: return ["paste","link"].contains(fields["kind"] as? String ?? "") && fields["raw_content"] is String
        case .enqueue: return fields["message"] is String
        case .renameSession:
            // Title and its pin are one metadata fence. A lock-only change
            // must be a JSON Boolean, never an integer or arbitrary field.
            if let title = fields["title"] {
                guard let title = title as? String, !title.isEmpty, title.unicodeScalars.count <= 200,
                      title.trimmingCharacters(in: .whitespacesAndNewlines) == title else { return false }
            }
            if let lock = fields["title_locked"] {
                guard let lock = lock as? NSNumber, CFGetTypeID(lock) == CFBooleanGetTypeID() else { return false }
            }
            return fields["title"] != nil || fields["title_locked"] != nil
        case .createGroup: return fields["name"] is String
        case .todoQuestion: return fields["question"] is String
        default: return true
        }
    }

    var segments: [String]? {
        guard validated else { return nil }
        var index = 0
        return resource.template.map { part in
            guard part == "{}" else { return part }
            defer { index += 1 }
            return ids[index]
        }
    }

    /// A session fence is shared by its direct and bridge mutations.
    /// Non-chat mutations use their resource namespace and object ID.
    var fenceID: String? {
        guard let id = ids.first else { return nil }
        if resource.template.starts(with: ["api", "claudes"]) { return id }
        return resource.template[1] + ":" + id
    }

    static func match(method: String, segments: [String], query: [BridgeQueryValue], body: Data?) -> Self? {
        let ordered = BridgeMutationResource.allCases.sorted {
            $0.template.filter({ $0 == "{}" }).count < $1.template.filter({ $0 == "{}" }).count
        }
        for resource in ordered where resource.method == method && resource.template.count == segments.count {
            var ids: [String] = []
            var matches = true
            for (part, actual) in zip(resource.template, segments) {
                if part == "{}" { ids.append(actual) }
                else if part != actual { matches = false; break }
            }
            if matches {
                let result = Self(resource: resource, ids: ids, query: query, body: body)
                if result.validated { return result }
            }
        }
        return nil
    }
}

/// Only existing native attachment downloads, not arbitrary web URLs.
struct BridgeAttachmentRequest: Codable, Equatable, Sendable {
    enum Source: String, Codable, Sendable { case workspace, global, mail }
    let source: Source
    let id: String
    var workspacePath: String? = nil
    var preview: Bool = false
    var messageID: String? = nil
    var changeKey: String? = nil
    var attachmentID: String? = nil

    private static func validIdentifier(_ value: String, maximum: Int = 512) -> Bool {
        !value.isEmpty && value.utf8.count <= maximum && value != "." && value != ".." &&
            !value.contains(where: { $0.isNewline || $0.asciiValue == 0 })
    }

    var validated: Bool {
        guard Self.validIdentifier(id, maximum: 256),
              !BridgeReadResource.reservedIDs.contains(id.lowercased()),
              !id.contains(where: { $0.isWhitespace || "/\\%?#".contains($0) }) else { return false }
        switch source {
        case .workspace:
            guard let path = workspacePath, path.hasPrefix("./"), path.utf8.count <= 4096,
                  !path.contains("\\"), !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !preview, messageID == nil, changeKey == nil, attachmentID == nil else { return false }
            return path.dropFirst(2).split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
        case .global:
            return workspacePath == nil && messageID == nil && changeKey == nil && attachmentID == nil
        case .mail:
            return workspacePath == nil && !preview &&
                messageID.map { Self.validIdentifier($0, maximum: 4096) } == true &&
                attachmentID.map { Self.validIdentifier($0, maximum: 4096) } == true &&
                (changeKey.map { Self.validIdentifier($0, maximum: 4096) } ?? true)
        }
    }
}

struct BridgeMailMessageRequest: Codable, Equatable, Sendable {
    let account: String
    let messageID: String
    let changeKey: String?

    var validated: Bool {
        !account.isEmpty && account.utf8.count <= 256 && account != "." && account != ".." &&
            !account.contains(where: { $0.isWhitespace || "/\\%?#".contains($0) }) &&
            !messageID.isEmpty && messageID.utf8.count <= 4096 &&
            !messageID.contains(where: { $0.isNewline || $0.asciiValue == 0 }) &&
            (changeKey.map { $0.utf8.count <= 4096 && !$0.contains(where: { $0.isNewline || $0.asciiValue == 0 }) } ?? true)
    }
}

struct BridgeRequestEnvelope: Codable, Equatable, Sendable {
    static let version = 1
    let version: Int
    let requestID: UUID
    let route: BridgeRouteIdentity
    let bridgeID: UUID
    let created: Date
    let expires: Date
    let operation: BridgeOperation
    let payload: BridgePayload

    init(requestID: UUID = UUID(), route: BridgeRouteIdentity, bridgeID: UUID,
         created: Date = Date(), lifetime: TimeInterval = 900,
         operation: BridgeOperation, payload: BridgePayload = .init()) {
        version = Self.version
        self.requestID = requestID
        self.route = route
        self.bridgeID = bridgeID
        self.created = created
        expires = created.addingTimeInterval(lifetime)
        self.operation = operation
        self.payload = payload
    }

    /// Never accept stale, future-dated, unbound or invalid cloud messages.
    func valid(at now: Date, for availability: BridgeAvailability) -> Bool {
        version == Self.version && route.valid && availability.route == route &&
            availability.bridgeID == bridgeID && availability.available(at: now, for: operation) &&
            created <= now.addingTimeInterval(30) && expires > created && now < expires &&
            expires.timeIntervalSince(created) <= 3600 && payload.valid(for: operation)
    }
}

struct BridgeRetention: Codable, Equatable, Sendable {
    enum Days: Int, CaseIterable, Codable, Sendable { case one = 1, seven = 7, thirty = 30 }
    var receiptDays: Days = .seven
    var snapshotDays: Days = .seven
    var attachmentDays: Days = .one

    /// Unacknowledged terminal records need an explicit user decision. A
    /// pending or claimed record is never a cache entry.
    func canPurge(state: BridgeRequestState, acknowledged: Bool,
                  completed: Date?, now: Date, snapshot: Bool = false) -> Bool {
        guard state.terminal, acknowledged, let completed, completed <= now else { return false }
        let days = snapshot ? snapshotDays : receiptDays
        return now.timeIntervalSince(completed) >= Double(days.rawValue) * 86400
    }

    func canPurgeAttachment(state: BridgeRequestState, acknowledged: Bool,
                            completed: Date?, now: Date) -> Bool {
        guard state == .succeeded, acknowledged, let completed, completed <= now else { return false }
        return now.timeIntervalSince(completed) >= Double(attachmentDays.rawValue) * 86400
    }
}

enum BridgeConnectivity: String, Codable, Sendable { case connected, bridged, offline }

enum BridgeDirectOutcome: Equatable, Sendable {
    case reachable, networkUnavailable, authRejected, securityRejected, unknown
}

/// A mutation whose direct result is ambiguous must never be submitted to
/// another transport. Selection is only for a new, not-yet-dispatched request.
enum BridgeRouteSelection {
    static func choose(_ direct: BridgeDirectOutcome, route: BridgeRouteIdentity,
                       candidates: [BridgeAvailability], operation: BridgeOperation,
                       now: Date, fallbackEnabled: Bool, alreadyDispatched: Bool) -> BridgeConnectivity {
        switch direct {
        case .reachable: return .connected
        case .networkUnavailable:
            guard fallbackEnabled, !alreadyDispatched,
                  candidates.contains(where: { $0.route == route && $0.available(at: now, for: operation) })
            else { return .offline }
            return .bridged
        case .authRejected, .securityRejected, .unknown:
            return .offline
        }
    }
}

/// A crash-safe local ledger and CloudKit compare-and-swap must both succeed
/// before a mutation is sent. Once claimed, recovery may only report uncertain
/// rather than replaying without a server-side idempotency guarantee.
enum BridgeTransition {
    static func allows(from: BridgeRequestState, to: BridgeRequestState) -> Bool {
        switch (from, to) {
        case (.queued, .claimed), (.queued, .expired), (.queued, .failed),
             (.claimed, .succeeded), (.claimed, .failed), (.claimed, .uncertain):
            true
        default: false
        }
    }
}
