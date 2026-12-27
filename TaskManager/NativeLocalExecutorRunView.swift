import Foundation
import SwiftUI

/// The backend's synthetic local Executor is deliberately ephemeral. It has
/// no persistent run ID and closes/kills its shell when the socket is closed.
/// A disconnect is never a reason to replay a command.
private enum LocalExecutorFailure: LocalizedError {
    case unavailable, invalidTarget, protocolMismatch, serverRejected, lost
    var errorDescription: String? {
        switch self {
        case .unavailable: return "The configured normal server connection is unavailable."
        case .invalidTarget: return "The local Executor could not be verified."
        case .protocolMismatch: return "The server returned an unexpected execution response."
        case .serverRejected: return "The server refused the local command. Verify Executor authentication."
        case .lost: return "The execution connection closed before its final status was received. No command was resent."
        }
    }
}

private struct LocalExecutorFrame: Decodable {
    let type: String
    let pid: Int?
    let data: String?
    let code: Int?
    let status: String?
}

private struct LocalExecutorRequest: Encodable {
    let type = "exec"
    let cmd: String
    let timeout: Int
}

private enum LocalExecutorSocket {
    case tunnel(PlainTextTransport.LocalExecutorSocket)
    case tls(URLSessionWebSocketTask, URL)

    static func connect(api: TaskManagerAPI, token: String) async throws -> Self {
        guard !api.hasDeferredNormalRoute, api.executorProxy == nil, await api.normalRouteAvailable(),
              var parts = URLComponents(url: api.baseURL, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme ?? ""), parts.host != nil,
              parts.user == nil, parts.password == nil, parts.fragment == nil, parts.query == nil,
              token.utf8.count <= 4096, !token.contains("\r"), !token.contains("\n") else { throw LocalExecutorFailure.unavailable }
        // Verify the exact local target using the normal authenticated route.
        struct Local: Decodable { let id: String; let kind: String? }
        let headers = token.isEmpty ? [:] : ["X-Tab-Token": token]
        let response = try await api.directResourceResponse(.init(segments: ["api", "executors", "local"], query: [], method: "GET", body: nil, contentType: nil, headers: headers, rawText: false, timeout: 15, includeToken: true))
        guard response.status == 200, response.data.count < 1024 * 1024,
              let local = try? JSONDecoder().decode(Local.self, from: response.data), local.id == "local", local.kind == "local" else { throw LocalExecutorFailure.invalidTarget }
        if parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        parts.percentEncodedPath += "/api/local/exec/ws"
        parts.queryItems = token.isEmpty ? nil : [URLQueryItem(name: "token", value: token)]
        guard let url = parts.url, TaskManagerAPI.sameOrigin(url, api.baseURL) else { throw LocalExecutorFailure.invalidTarget }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        if !api.token.isEmpty {
            guard !api.token.contains("\r"), !api.token.contains("\n") else { throw LocalExecutorFailure.invalidTarget }
            request.setValue("Bearer " + api.token, forHTTPHeaderField: "Authorization")
        }
        if parts.scheme == "http" || api.scopedProxy != nil {
            return .tunnel(try await PlainTextTransport.connectLocalExecutorSocket(request, proxy: api.scopedProxy))
        }
        parts.scheme = "wss"
        guard let secureURL = parts.url else { throw LocalExecutorFailure.invalidTarget }
        request.url = secureURL
        // The app's existing system-ATS session verifies server trust and
        // refuses redirects. The socket's exact destination is also checked
        // after handshake and before any command frame is sent.
        let task = api.transport.webSocketTask(with: request)
        task.maximumMessageSize = 512 * 1024
        task.resume()
        return .tls(task, secureURL)
    }

    func receive(deadline: Date) async throws -> LocalExecutorFrame {
        let bytes: Data
        switch self {
        case .tunnel(let socket): bytes = try await socket.receiveText(deadline: deadline)
        case .tls(let task, let exact):
            let seconds = deadline.timeIntervalSinceNow
            guard seconds > 0 else { throw LocalExecutorFailure.lost }
            bytes = try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask {
                    guard case .string(let text) = try await task.receive() else { throw LocalExecutorFailure.protocolMismatch }
                    return Data(text.utf8)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(seconds))
                    task.cancel(with: .goingAway, reason: nil)
                    throw LocalExecutorFailure.lost
                }
                guard let result = try await group.next() else { throw LocalExecutorFailure.lost }
                group.cancelAll()
                return result
            }
            guard task.currentRequest?.url == exact else { throw LocalExecutorFailure.invalidTarget }
            if let response = task.response?.url, response != exact { throw LocalExecutorFailure.invalidTarget }
        }
        guard bytes.count <= 512 * 1024 else { throw LocalExecutorFailure.protocolMismatch }
        return try JSONDecoder().decode(LocalExecutorFrame.self, from: bytes)
    }

    func send(_ data: Data) async throws {
        try Task.checkCancellation()
        switch self {
        case .tunnel(let socket): try await socket.sendText(data)
        case .tls(let task, let exact):
            guard task.currentRequest?.url == exact, let text = String(data: data, encoding: .utf8) else { throw LocalExecutorFailure.invalidTarget }
            try await task.send(.string(text))
        }
    }

    func close() {
        switch self {
        case .tunnel(let socket): socket.cancel()
        case .tls(let task, _): task.cancel(with: .goingAway, reason: nil)
        }
    }
}

struct NativeLocalExecutorRunView: View {
    let api: TaskManagerAPI
    let token: String
    let executorTitle: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @State private var command = ""
    @State private var timeout = "300"
    @State private var review = false
    @State private var running = false
    @State private var submitted = false
    @State private var finished = false
    @State private var status = "Ready"
    @State private var output = ""
    @State private var truncated = false
    @State private var runTask: Task<Void, Never>?
    @State private var socket: LocalExecutorSocket?
    @State private var showStop = false
    @State private var followOutput = true
    private enum Field: Hashable { case command, timeout }
    @FocusState private var editing: Field?

    private var seconds: Int? {
        guard let value = Int(timeout), (1...86400).contains(value) else { return nil }
        return value
    }
    private var valid: Bool {
        !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !command.contains("\0") && command.utf8.count <= 256 * 1024 && seconds != nil
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
            Form {
                Section("Executor") {
                    Label(executorTitle, systemImage: "desktopcomputer")
                    Text("Runs on the Task Manager host. The server does not retain a history for local runs. Closing the connection stops the command.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !review && !submitted && !finished {
                    Section("Command") {
                        TextEditor(text: $command).font(.body.monospaced())
                            .frame(minHeight: 132).focused($editing, equals: .command)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .accessibilityIdentifier("local-executor-command")
                        TextField("Timeout (seconds)", text: $timeout).keyboardType(.numberPad).focused($editing, equals: .timeout)
                    }
                } else if review && !submitted && !finished {
                    Section("Review command") {
                        Text(command).font(.body.monospaced()).textSelection(.enabled)
                        LabeledContent("Timeout", value: "\(timeout) s")
                        if api.baseURL.scheme == "http" {
                            Label("HTTP is not encrypted. Execute only on a trusted network.", systemImage: "exclamationmark.shield").foregroundStyle(.orange)
                        }
                    }
                } else {
                    Section("Execution") {
                        if running { ProgressView(status) } else { Label(status, systemImage: "info.circle") }
                    }
                    Section("Output") {
                        Toggle("Follow output", isOn: $followOutput)
                        if truncated { Text("Showing the latest output. Earlier output was truncated.").font(.caption).foregroundStyle(.secondary) }
                        Text(output.isEmpty ? "No output yet" : output)
                            .font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("local-executor-output")
                            .id("local-output-bottom")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: output) { _, _ in
                if followOutput { reader.scrollTo("local-output-bottom", anchor: .bottom) }
            }
            .onChange(of: followOutput) { _, value in
                if value { reader.scrollTo("local-output-bottom", anchor: .bottom) }
            }
            }
            .navigationTitle("Local execution").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(running ? "Stop" : review && !submitted && !finished ? "Back" : "Close") {
                        if running { showStop = true } else if review && !submitted && !finished { review = false } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !submitted && !finished && !running {
                        Button(review ? "Execute" : "Review") {
                            editing = nil
                            if review { launch() } else { review = true }
                        }.disabled(!valid).accessibilityIdentifier(review ? "local-executor-confirm" : "local-executor-review")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { editing = nil } }
            }
            .confirmationDialog("Stop local execution?", isPresented: $showStop, titleVisibility: .visible) {
                Button("Stop execution", role: .destructive) { stop() }
                Button("Keep running", role: .cancel) { }
            }
            .interactiveDismissDisabled(running)
        }
        .onDisappear { runTask?.cancel(); socket?.close() }
    }

    @MainActor private func launch() {
        guard valid, let seconds, !running, !submitted, !finished else { return }
        let input = command.trimmingCharacters(in: .whitespacesAndNewlines)
        running = true; submitted = true; status = "Connecting…"; output = ""
        runTask = Task {
            var sent = false
            defer { socket?.close(); socket = nil; running = false; finished = true; command = "" }
            do {
                let opened = try await LocalExecutorSocket.connect(api: api, token: token)
                socket = opened
                try Task.checkCancellation()
                let first = try await opened.receive(deadline: Date().addingTimeInterval(20))
                guard first.type == "ready" else { throw LocalExecutorFailure.serverRejected }
                let data = try JSONEncoder().encode(LocalExecutorRequest(cmd: input, timeout: seconds))
                guard data.count <= 512 * 1024 else { throw LocalExecutorFailure.protocolMismatch }
                sent = true
                try await opened.send(data)
                status = "Awaiting process…"
                let deadline = Date().addingTimeInterval(Double(seconds) + 20)
                var started = false
                while !Task.isCancelled {
                    let frame = try await opened.receive(deadline: deadline)
                    switch frame.type {
                    case "started":
                        guard !started, let pid = frame.pid, pid > 0 else { throw LocalExecutorFailure.protocolMismatch }
                        started = true; status = "Running · PID \(pid)"
                    case "stdout", "stderr":
                        guard started, let text = frame.data else { throw LocalExecutorFailure.protocolMismatch }
                        append(text)
                    case "exit":
                        guard started, let code = frame.code, let result = frame.status, ["done", "failed", "timeout"].contains(result), (result != "done" || code == 0) else { throw LocalExecutorFailure.protocolMismatch }
                        status = result == "done" ? "Completed · exit \(code)" : result == "timeout" ? "Timed out · exit \(code)" : "Failed · exit \(code)"
                        return
                    case "fatal": throw LocalExecutorFailure.serverRejected
                    default: throw LocalExecutorFailure.protocolMismatch
                    }
                }
                try Task.checkCancellation()
            } catch {
                if Task.isCancelled { status = "Connection closed; server stop requested. Final exit is unverified." }
                else if sent { status = LocalExecutorFailure.lost.localizedDescription }
                else { status = (error as? LocalExecutorFailure)?.localizedDescription ?? "Could not open execution connection. No command was sent." }
            }
        }
    }

    @MainActor private func append(_ text: String) {
        output += text
        // Keep the newest 128K characters rather than growing without bound.
        if output.count > 131_072 { output = String(output.suffix(131_072)); truncated = true }
    }

    @MainActor private func stop() {
        status = "Closing execution connection…"
        runTask?.cancel()
        socket?.close()
    }
}
