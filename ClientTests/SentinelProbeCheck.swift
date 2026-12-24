import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class SentinelInterceptor: URLProtocol {
    static var callbacks: [(URLRequest) -> (Int, String)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        precondition(!Self.callbacks.isEmpty, "Unexpected Sentinel request")
        let (status, json) = Self.callbacks.removeFirst()(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main private enum SentinelProbeCheck {
    static func body(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            precondition(count >= 0)
            if count == 0 { return result }
            result.append(contentsOf: buffer.prefix(count))
        }
    }
    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SentinelInterceptor.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let api = TaskManagerAPI(baseURL: try TaskManagerAPI.serverURL("https://fixture.invalid/work/"),
                                 token: "sentinel-fixture-token", transport: transport)
        let run = #"{"id":"run1","probe_id":"probe1","started_at":100,"duration_ms":8.5,"exit_code":0,"status":"normal","trend":"initial","metrics":{"latency_ms":8.5,"is_online":true,"status_text":"ok","no_data":null},"summary":"Fixture","stdout":"OK","stderr":"","manual":false}"#
        let probe = #"{"id":"probe1","name":"Fixture","description":"","script":{"type":"shell","content":"printf 'ok'"},"interval_seconds":60,"timeout_seconds":15,"conditions":[{"name":"Success","expression":"exit_code == 0","status":"normal"}],"metrics":[{"key":"latency_ms","label":"Latency","unit":"ms","display":"primary","lower_is_better":true,"precision":1}],"enabled":false,"updated_at":10,"running":false,"latest_run":\#(run)}"#
        let list = #"{"items":[\#(probe)],"version":"0.3.15","max_concurrent":2}"#
        func expect(_ method: String, _ path: String = "", status: Int = 200, _ wire: String, inspect: ((URLRequest) -> Void)? = nil) {
            SentinelInterceptor.callbacks.append { request in
                precondition(request.httpMethod == method)
                precondition(request.url?.path == "/work/plugins/sentinel-probe/api/probes" + path)
                precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer sentinel-fixture-token")
                precondition(request.value(forHTTPHeaderField: "X-Settings-Token") == nil)
                precondition(request.value(forHTTPHeaderField: "X-Tab-Token") == nil)
                inspect?(request)
                return (status, wire)
            }
        }
        expect("GET", "", list)
        let result = try await api.sentinelProbes()
        let original = result.items[0]
        precondition(original.latestRun?.metrics["latency_ms"] == .number(8.5))
        precondition(original.latestRun?.metrics["is_online"] == .flag(true))
        precondition(original.latestRun?.metrics["status_text"] == .text("ok"))
        precondition(original.metrics[0].precision == 1)
        expect("GET", "/probe1/runs", #"{"items":[\#(run)],"probe":\#(probe)}"#) { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            precondition(query.contains(.init(name: "range_seconds", value: "86400")))
            precondition(query.contains(.init(name: "limit", value: "100")))
        }
        let history = try await api.sentinelHistory(probeID: "probe1", seconds: 86400)
        precondition(history.items[0].stdout == "OK")
        expect("GET", "/probe1/runs/run1", run)
        let detail = try await api.sentinelRunDetail(probeID: "probe1", runID: "run1")
        precondition(detail.id == "run1")
        expect("GET", "", list)
        expect("PUT", "/probe1", probe) { request in
            let value = try! JSONSerialization.jsonObject(with: body(request)) as! [String: Any]
            precondition(value["interval_seconds"] as? Double == 60 && value["timeout_seconds"] as? Double == 15)
            precondition(value["enabled"] as? Bool == false)
            let script = value["script"] as? [String: String]
            precondition(script?["type"] == "shell" && script?["content"] == "printf 'ok'")
            let condition = (value["conditions"] as? [[String: Any]])?.first
            precondition(condition?["expression"] as? String == "exit_code == 0")
            let metric = (value["metrics"] as? [[String: Any]])?.first
            precondition(metric?["lower_is_better"] as? Bool == true && metric?["precision"] as? Int == 1)
        }
        _ = try await api.sentinelSave(original.draft, replacing: original)
        expect("POST", "", status: 201, probe)
        _ = try await api.sentinelSave(original.draft, replacing: nil)
        expect("POST", "/probe1/run", status: 202, #"{"ok":true,"probe_id":"probe1"}"#)
        try await api.sentinelRun("probe1")
        expect("GET", "", list)
        expect("POST", "/probe1/toggle", probe.replacingOccurrences(of: #""enabled":false"#, with: #""enabled":true"#))
        let updated = try await api.sentinelToggle(original)
        precondition(updated.enabled)
        expect("DELETE", "/probe1", #"{"ok":true}"#)
        try await api.sentinelDelete("probe1")
        var invalid = original.draft
        invalid.timeoutSeconds = 61
        do {
            _ = try await api.sentinelSave(invalid, replacing: nil)
            preconditionFailure("Invalid timeout should not send a request")
        } catch SentinelProbeIssue.invalidDraft {}
        do {
            try await api.sentinelRun("../other")
            preconditionFailure("Invalid probe path should not send a request")
        } catch TaskManagerAPI.Failure.invalidURL {}
        expect("GET", "", #"{"items":[\#(probe.replacingOccurrences(of: #""updated_at":10"#, with: #""updated_at":11"#))]}"#)
        do {
            _ = try await api.sentinelSave(original.draft, replacing: original)
            preconditionFailure("Conflicting edit should not be sent")
        } catch SentinelProbeIssue.changed {}
        expect("POST", "/probe1/run", status: 409, #"{"detail":"Probe is already running"}"#)
        do {
            try await api.sentinelRun("probe1")
            preconditionFailure("Server conflict should be surfaced")
        } catch SentinelProbeIssue.rejected(let detail) { precondition(detail == "Probe is already running") }
        precondition(SentinelInterceptor.callbacks.isEmpty)
        print("PASS Sentinel native plugin paths, wire models, validation, credential scopes and mutation conflicts")
    }
}
