import Foundation

// Native client for the Sentinel Probe plugin's existing HTTP interface.
enum SentinelMetricValue: Decodable, Equatable {
    case number(Double), text(String), flag(Bool), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let flag = try? c.decode(Bool.self) { self = .flag(flag) }
        else if let value = try? c.decode(Double.self), value.isFinite { self = .number(value) }
        else if let value = try? c.decode(String.self) { self = .text(value) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported metric value") }
    }
    var numeric: Double? { if case .number(let value) = self { value } else { nil } }
    func formatted(precision: Int = 2) -> String {
        switch self {
        case .number(let value): value.formatted(.number.precision(.fractionLength(0...max(0, min(6, precision)))))
        case .text(let value): value
        case .flag(let value): value ? "True" : "False"
        case .null: "—"
        }
    }
}

struct SentinelCondition: Codable, Equatable {
    var name: String
    var expression: String
    var status: String
}

struct SentinelMetricDefinition: Codable, Equatable {
    var key: String
    var label: String
    var unit: String
    var display: String
    var lowerIsBetter: Bool
    var precision: Int
}

struct SentinelScript: Codable, Equatable {
    var type: String = "shell"
    var content: String
}

struct SentinelProbe: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let description: String
    let script: SentinelScript
    let intervalSeconds: Double
    let timeoutSeconds: Double
    let conditions: [SentinelCondition]
    let metrics: [SentinelMetricDefinition]
    let enabled: Bool
    let nextRunAt: Double?
    let updatedAt: Double?
    let running: Bool
    let latestRun: SentinelRun?

    var draft: SentinelProbeDraft {
        .init(name: name, description: description, script: script, intervalSeconds: intervalSeconds,
              timeoutSeconds: timeoutSeconds, conditions: conditions, metrics: metrics, enabled: enabled)
    }
}

struct SentinelRun: Decodable, Identifiable, Equatable {
    let id: String
    let probeId: String
    let startedAt: Double
    let durationMs: Double
    let exitCode: Int?
    let timedOut: Bool?
    let runState: String?
    let status: String
    let trend: String?
    let matchedCondition: String?
    let metrics: [String: SentinelMetricValue]
    let summary: String?
    let stdout: String?
    let stderr: String?
    let stdoutTruncated: Bool?
    let stderrTruncated: Bool?
    let manual: Bool?
    let error: String?
    var start: Date { Date(timeIntervalSince1970: startedAt) }
}

struct SentinelProbeDraft: Codable, Equatable {
    var name: String
    var description: String
    var script: SentinelScript
    var intervalSeconds: Double
    var timeoutSeconds: Double
    var conditions: [SentinelCondition]
    var metrics: [SentinelMetricDefinition]
    var enabled: Bool

    static var blank: Self {
        .init(name: "", description: "", script: .init(content: "#!/usr/bin/env bash\n"),
              intervalSeconds: 60, timeoutSeconds: 15,
              conditions: [
                .init(name: "Command failed", expression: "exit_code != 0", status: "abnormal"),
                .init(name: "Healthy", expression: "exit_code == 0", status: "normal")],
              metrics: [], enabled: false)
    }

    var validationMessage: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 120 { return "Enter a name of up to 120 characters." }
        if description.count > 1000 { return "Description must be at most 1,000 characters." }
        if script.type != "shell" || script.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            script.content.utf8.count > 1_048_576 || script.content.contains("\0") { return "Enter a shell script of up to 1 MiB without NUL characters." }
        if !intervalSeconds.isFinite || !(5...86_400).contains(intervalSeconds) ||
            !timeoutSeconds.isFinite || !(1...min(intervalSeconds, 3_600)).contains(timeoutSeconds) {
            return "Interval must be 5–86,400 seconds; timeout must be 1–3,600 seconds and not exceed interval."
        }
        guard (1...30).contains(conditions.count), conditions.allSatisfy({
            $0.name.count <= 120 && !$0.expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.expression.count <= 500 &&
            ["normal", "warning", "abnormal"].contains($0.status)
        }) else { return "Enter 1–30 valid conditions with expressions up to 500 characters." }
        var keys = Set<String>()
        guard metrics.count <= 100, metrics.allSatisfy({
            $0.key.range(of: #"^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)*$"#, options: .regularExpression) != nil &&
            !["exit_code", "duration_ms"].contains($0.key) && keys.insert($0.key).inserted &&
            $0.label.count <= 80 && $0.unit.count <= 20 && (0...6).contains($0.precision) &&
            ["primary", "chart", "summary", "hidden"].contains($0.display)
        }) else { return "Metric keys must be unique, valid identifiers excluding exit_code and duration_ms." }
        return nil
    }
}

struct SentinelProbeList: Decodable {
    let items: [SentinelProbe]
    let version: String?
    let maxConcurrent: Int?
}

struct SentinelHistory: Decodable {
    let items: [SentinelRun]
    let probe: SentinelProbe
}

enum SentinelProbeIssue: LocalizedError {
    case changed, running, invalidDraft(String), rejected(String)
    var errorDescription: String? {
        switch self {
        case .changed: "The probe changed on the server. Reload before editing again."
        case .running: "Wait for the active probe run to finish."
        case .invalidDraft(let message), .rejected(let message): message
        }
    }
}

private struct SentinelErrorBody: Decodable { let detail: String? }

extension TaskManagerAPI {
    private var sentinelRoot: [String] { ["plugins", "sentinel-probe", "api", "probes"] }

    private func sentinelProbePath(_ id: String) throws -> [String] {
        guard id.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$"#, options: .regularExpression) != nil else {
            throw Failure.invalidURL
        }
        return sentinelRoot + [id]
    }

    func sentinelProbes() async throws -> SentinelProbeList {
        try await request(sentinelRoot)
    }
    func sentinelHistory(probeID: String, seconds: Int, limit: Int = 100) async throws -> SentinelHistory {
        guard (300...2_592_000).contains(seconds), (1...500).contains(limit) else { throw Failure.invalidURL }
        let reply: SentinelHistory = try await request(try sentinelProbePath(probeID) + ["runs"],
            query: [.init(name: "range_seconds", value: String(seconds)), .init(name: "limit", value: String(limit))])
        guard reply.probe.id == probeID, reply.items.allSatisfy({ $0.probeId == probeID }) else { throw Failure.invalidResponse }
        return reply
    }
    func sentinelRunDetail(probeID: String, runID: String) async throws -> SentinelRun {
        guard runID.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$"#, options: .regularExpression) != nil else { throw Failure.invalidURL }
        let result: SentinelRun = try await request(try sentinelProbePath(probeID) + ["runs", runID])
        guard result.id == runID, result.probeId == probeID else { throw Failure.invalidResponse }
        return result
    }
    private func sentinelMutation<Value: Decodable>(_ path: [String], method: String, body: Data? = nil) async throws -> Value {
        let response = try await resourceResponse(path, query: [], method: method, body: body, contentType: nil, headers: [:], rawText: false)
        guard (200..<300).contains(response.status) else {
            if [400, 409].contains(response.status), response.data.count <= 16_384,
               let reply = try? JSONDecoder().decode(SentinelErrorBody.self, from: response.data), let detail = reply.detail {
                throw SentinelProbeIssue.rejected(String(detail.prefix(600)))
            }
            throw Failure.http(response.status)
        }
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let reply = try? decoder.decode(Value.self, from: response.data) else { throw Failure.invalidResponse }
        return reply
    }
    func sentinelSave(_ draft: SentinelProbeDraft, replacing existing: SentinelProbe?) async throws -> SentinelProbe {
        if let message = draft.validationMessage { throw SentinelProbeIssue.invalidDraft(message) }
        if let existing {
            let list = try await sentinelProbes()
            guard let current = list.items.first(where: { $0.id == existing.id }), current.updatedAt == existing.updatedAt else { throw SentinelProbeIssue.changed }
            guard !current.running else { throw SentinelProbeIssue.running }
        }
        let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(draft)
        let path = try existing.map { try sentinelProbePath($0.id) } ?? sentinelRoot
        let saved: SentinelProbe = try await sentinelMutation(path, method: existing == nil ? "POST" : "PUT", body: data)
        guard !saved.id.isEmpty, existing == nil || existing?.id == saved.id else { throw Failure.invalidResponse }
        return saved
    }
    func sentinelRun(_ id: String) async throws {
        struct Receipt: Decodable { let ok: Bool; let probeId: String }
        let result: Receipt = try await sentinelMutation(try sentinelProbePath(id) + ["run"], method: "POST")
        guard result.ok, result.probeId == id else { throw Failure.invalidResponse }
    }
    func sentinelToggle(_ existing: SentinelProbe) async throws -> SentinelProbe {
        let list = try await sentinelProbes()
        guard let current = list.items.first(where: { $0.id == existing.id }), current.enabled == existing.enabled,
              current.updatedAt == existing.updatedAt else { throw SentinelProbeIssue.changed }
        guard !current.running else { throw SentinelProbeIssue.running }
        let result: SentinelProbe = try await sentinelMutation(try sentinelProbePath(existing.id) + ["toggle"], method: "POST")
        guard result.id == existing.id, result.enabled != existing.enabled else { throw Failure.invalidResponse }
        return result
    }
    func sentinelDelete(_ id: String) async throws {
        struct Receipt: Decodable { let ok: Bool }
        let reply: Receipt = try await sentinelMutation(try sentinelProbePath(id), method: "DELETE")
        guard reply.ok else { throw Failure.invalidResponse }
    }
}
