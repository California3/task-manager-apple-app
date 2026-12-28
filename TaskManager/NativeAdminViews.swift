import SwiftUI

private struct AdminReceipt: Decodable {
    let ok: Bool?
    let status: String?
}

private struct ExecutorLock: Decodable { let locked: Bool }
private struct ExecutorToken: Decodable { let token: String }
private struct ExecutorList: Decodable { let executors: [NativeExecutor] }

private struct NativeExecutor: Decodable, Identifiable {
    let id: String
    let name: String?
    let hostname: String?
    let kind: String?
    let online: Bool?
    let clientVersion: String?
    let lastSeenAt: Double?
    let createdAt: Double?
    var isLocal: Bool { kind == "local" || id == "local" }
    var isRegisteredRemote: Bool { kind == "remote" && !isLocal && createdAt.map { $0.isFinite && $0 > 0 } == true }
    func sameRegistration(as other: Self) -> Bool {
        isRegisteredRemote && other.isRegisteredRemote && id == other.id &&
        createdAt == other.createdAt && name == other.name && hostname == other.hostname
    }
    var title: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? hostname ?? id }
    var status: String { isLocal ? "This host" : online == true ? "Online" : "Offline" }
}

private struct ExecutorRun: Decodable {
    let id: String
    let cmd: String?
    let status: String?
    let createdAt: Double?
    let startedAt: Double?
    let exitCode: Int?
    let executorId: String?
    let stdout: String?
    let stderr: String?
    let mode: String?
    let timeout: Int?
    let totalBytes: Int?
    let finishedAt: Double?
    let remotePid: Int?
    let error: String?
    var active: Bool { ["queued", "running"].contains(status ?? "") }
    var date: Double { startedAt ?? createdAt ?? 0 }
}

private struct ExecutorRuns: Decodable { let runs: [ExecutorRun] }
private struct ExecutorCommands: Decodable { let commands: [ExecutorRun] }
private struct ExecutorRecord: Identifiable {
    let run: ExecutorRun
    let managed: Bool
    var id: String { (managed ? "managed-" : "legacy-") + run.id }
}

private struct ExecutorRegistration: Decodable, Identifiable {
    let id: String
    let name: String
    let token: String
    let createdAt: Double
}

private struct ExecutorRunReceipt: Decodable {
    let id: String
    let status: String
    let executorId: String?
}
private struct ExecutorStopReceipt: Decodable {
    let ok: Bool
    let id: String
    let status: String
}

private enum ExecutorRunMode: String, CaseIterable, Identifiable {
    case background = "bg", foreground = "fg", legacy = "legacy"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .background: return "Managed background"
        case .foreground: return "Managed foreground"
        case .legacy: return "Legacy command"
        }
    }
    var managed: Bool { self != .legacy }
}
private struct ExecutorRunOptions {
    let mode: ExecutorRunMode
    let timeout: Int
    let environment: [String: String]
    var valid: Bool {
        (mode.managed ? (0...604_800).contains(timeout) : (1...86_400).contains(timeout)) &&
        (mode.managed || environment.isEmpty) && environment.count <= 100 &&
        environment.allSatisfy { key, value in
            key.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil &&
            key.utf8.count <= 128 && value.utf8.count <= 16_384 && !value.contains("\0")
        }
    }
    func accepts(_ command: String) -> Bool {
        valid && !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !command.contains("\0") && command.utf8.count <= (mode.managed ? 1_048_576 : 120_000)
    }
}

private enum ExecutorManagementIssue: LocalizedError {
    case routeRequired, changed, history, uncertain, invalid, offline
    var errorDescription: String? {
        switch self {
        case .routeRequired: return "A working normal server connection is required. No action was sent."
        case .changed: return "The executor changed. Refresh and review its current state. No action was sent."
        case .history: return "The executor has recorded runs or its history could not be verified. Removal was not sent."
        case .uncertain: return "The request may have reached the server. Check the inventory or run history; do not repeat it automatically."
        case .invalid: return "The server returned an invalid or unsupported response."
        case .offline: return "The executor is not online. No action was sent."
        }
    }
}

private struct ExecutorRemoteEntry: Decodable, Identifiable {
    let name: String
    let isDir: Bool
    let isLink: Bool
    let size: Int
    let mtime: Double
    let mode: Int
    var id: String { name }
    var valid: Bool { !name.isEmpty && name != "." && name != ".." &&
        !name.contains("/") && !name.contains("\0") && size >= 0 && mtime.isFinite }
    var regular: Bool { !isLink && !isDir && mode & 0o170000 == 0o100000 }
    var canOpen: Bool { !isLink && (isDir && mode & 0o170000 == 0o040000 || regular) }
}
private struct ExecutorRemoteListing: Decodable {
    let ok: Bool
    let path: String
    let parent: String
    let entries: [ExecutorRemoteEntry]
    let truncated: Bool
}
private struct ExecutorRemoteRead: Decodable {
    let ok: Bool
    let path: String
    let size: Int
    let mtime: Double
    let offset: Int
    let bytes: Int
    let eof: Bool
    let encoding: String
    let content: String
}
private struct ExecutorRemoteStat: Decodable {
    let ok: Bool
    let exists: Bool
    let path: String
    let size: Int?
    let mtime: Double?
    let isLink: Bool?
    let isFile: Bool?
    let mode: Int?
}
private struct ExecutorRemotePreview: Identifiable {
    let path: String
    let text: String?
    let truncated: Bool
    var id: String { path }
}

private extension TaskManagerAPI {
    func executorNormalRoute() async throws -> TaskManagerAPI {
        guard !Task.isCancelled, await currentRouteMode() == "connected" else { throw ExecutorManagementIssue.routeRequired }
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.normalRouteAvailable(),
              await route.currentRouteMode() == "connected", !Task.isCancelled else { throw ExecutorManagementIssue.routeRequired }
        return route
    }

    func executorDirect<Value: Decodable>(_ segments: [String], token: String,
        method: String = "GET", body: Data? = nil, query: [URLQueryItem] = [], status: Int = 200,
        timeout: TimeInterval = 15) async throws -> Value {
        let receipt = try await directResourceResponse(.init(segments: segments, query: query, method: method,
            body: body, contentType: body == nil ? nil : "application/json", headers: executorHeaders(token),
            rawText: false, timeout: timeout, includeToken: true))
        guard receipt.status == status else { throw Failure.http(receipt.status) }
        if receipt.status == 204, receipt.data.isEmpty, let value = NoContent() as? Value { return value }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(Value.self, from: receipt.data) }
        catch { throw Failure.invalidResponse }
    }

    func registerNativeExecutor(_ name: String, token: String) async throws -> ExecutorRegistration {
        guard !name.isEmpty, name.count <= 100, name.lowercased() != "local" else { throw ExecutorManagementIssue.invalid }
        let route = try await executorNormalRoute()
        try Task.checkCancellation()
        do {
            let receipt: ExecutorRegistration = try await route.executorDirect(["api", "executors"], token: token,
                method: "POST", body: JSONEncoder().encode(["name": name]), status: 201)
            guard UUID(uuidString: receipt.id) != nil, receipt.name == name, receipt.createdAt.isFinite,
                  receipt.createdAt > 0, !receipt.token.isEmpty, receipt.token.utf8.count <= 256,
                  receipt.token.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                    (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { throw Failure.invalidResponse }
            return receipt
        } catch { throw ExecutorManagementIssue.uncertain }
    }

    func removeNativeExecutor(_ expected: NativeExecutor, token: String) async throws {
        let route = try await executorNormalRoute()
        let segments = ["api", "executors", expected.id]
        let current: NativeExecutor = try await route.executorDirect(segments, token: token)
        guard current.sameRegistration(as: expected), current.online == false, expected.online == false else {
            throw ExecutorManagementIssue.changed
        }
        // Backend DELETE can cascade command and run rows. Never remove an
        // executor with history, or one whose history API is unavailable.
        let runs: ExecutorRuns = try await route.executorDirect(segments + ["runs"], token: token,
            query: [.init(name: "limit", value: "1")])
        let commands: ExecutorCommands = try await route.executorDirect(segments + ["commands"], token: token,
            query: [.init(name: "limit", value: "1")])
        guard runs.runs.isEmpty, commands.commands.isEmpty else { throw ExecutorManagementIssue.history }
        let final: NativeExecutor = try await route.executorDirect(segments, token: token)
        guard final.sameRegistration(as: expected), final.online == false else { throw ExecutorManagementIssue.changed }
        _ = try await route.executorNormalRoute()
        try Task.checkCancellation()
        do {
            let _: NoContent = try await route.executorDirect(segments, token: token, method: "DELETE", status: 204)
            let inventory: ExecutorList = try await route.executorDirect(["api", "executors"], token: token)
            guard !inventory.executors.contains(where: { $0.id == expected.id }) else { throw Failure.invalidResponse }
        } catch { throw ExecutorManagementIssue.uncertain }
    }

    func startNativeExecutorRun(_ expected: NativeExecutor, command: String, options: ExecutorRunOptions, token: String) async throws -> ExecutorRecord {
        guard options.accepts(command) else { throw ExecutorManagementIssue.invalid }
        let route = try await executorNormalRoute()
        let segments = ["api", "executors", expected.id]
        let current: NativeExecutor = try await route.executorDirect(segments, token: token)
        guard current.sameRegistration(as: expected) else { throw ExecutorManagementIssue.changed }
        guard current.online == true else { throw ExecutorManagementIssue.offline }
        _ = try await route.executorNormalRoute()
        try Task.checkCancellation()
        struct Body: Encodable { let cmd: String; let mode: String?; let timeout: Int; let env: [String: String]? }
        do {
            let receipt: ExecutorRunReceipt = try await route.executorDirect(segments + [options.mode.managed ? "run" : "exec"], token: token,
                method: "POST", body: JSONEncoder().encode(Body(cmd: command, mode: options.mode.managed ? options.mode.rawValue : nil,
                    timeout: options.timeout, env: options.environment.isEmpty ? nil : options.environment)), status: 202, timeout: 60)
            let validID = options.mode.managed ? receipt.id.hasPrefix("exec_") && receipt.id.utf8.count == 37 &&
                receipt.id.dropFirst(5).allSatisfy({ $0.isHexDigit }) : UUID(uuidString: receipt.id) != nil
            guard validID, receipt.executorId == nil || receipt.executorId == expected.id else { throw Failure.invalidResponse }
            let run: ExecutorRun = try await route.executorDirect(["api", options.mode.managed ? "exec_runs" : "executor_commands", receipt.id], token: token)
            guard run.id == receipt.id, run.executorId == expected.id, run.cmd == command, run.status != nil,
                  !options.mode.managed || run.mode == options.mode.rawValue else { throw Failure.invalidResponse }
            return ExecutorRecord(run: run, managed: options.mode.managed)
        } catch { throw ExecutorManagementIssue.uncertain }
    }

    func executorRemoteList(_ executor: NativeExecutor, path: String, token: String) async throws -> ExecutorRemoteListing {
        let route = try await executorNormalRoute()
        let current: NativeExecutor = try await route.executorDirect(["api", "executors", executor.id], token: token)
        guard current.sameRegistration(as: executor) else { throw ExecutorManagementIssue.changed }
        guard current.online == true else { throw ExecutorManagementIssue.offline }
        struct Body: Encodable { let path: String; let limit = 500 }
        let listing: ExecutorRemoteListing = try await route.executorDirect(["api", "executors", executor.id, "fs", "list"],
            token: token, method: "POST", body: JSONEncoder().encode(Body(path: path)))
        guard listing.ok, listing.path.hasPrefix("/"), !listing.path.contains("\0"), path.isEmpty || listing.path == path,
              listing.parent.isEmpty || (listing.parent.hasPrefix("/") && listing.parent != listing.path &&
                !listing.parent.contains("\0")), listing.entries.count <= 500, listing.entries.allSatisfy(\.valid),
              Set(listing.entries.map(\.id)).count == listing.entries.count else { throw Failure.invalidResponse }
        let expectedParent = listing.path == "/" ? "" : (listing.path as NSString).deletingLastPathComponent
        guard listing.parent == expectedParent else { throw Failure.invalidResponse }
        return listing
    }

    func executorRemotePreview(_ executor: NativeExecutor, path: String, entry: ExecutorRemoteEntry, token: String) async throws -> ExecutorRemotePreview {
        let route = try await executorNormalRoute()
        let current: NativeExecutor = try await route.executorDirect(["api", "executors", executor.id], token: token)
        guard current.sameRegistration(as: executor) else { throw ExecutorManagementIssue.changed }
        guard current.online == true else { throw ExecutorManagementIssue.offline }
        let base = ["api", "executors", executor.id, "fs"]
        let stat: ExecutorRemoteStat = try await route.executorDirect(base + ["stat"], token: token,
            method: "POST", body: JSONEncoder().encode(["path": path]))
        guard stat.ok, stat.exists, stat.path == path, stat.isLink == false, stat.isFile == true,
              stat.size == entry.size, stat.mtime == entry.mtime, stat.mode == entry.mode else { throw ExecutorManagementIssue.changed }
        struct Body: Encodable { let path: String; let offset = 0; let limit = 65_536; let encoding = "base64" }
        let read: ExecutorRemoteRead = try await route.executorDirect(base + ["read"], token: token,
            method: "POST", body: JSONEncoder().encode(Body(path: path)))
        guard read.ok, read.path == path, read.offset == 0, read.encoding == "base64",
              read.size == entry.size, read.mtime == entry.mtime, read.bytes >= 0, read.bytes <= 65_536,
              read.content.utf8.count <= 87_384, let data = Data(base64Encoded: read.content),
              data.count == read.bytes, data.count <= read.size, read.eof == (read.bytes == read.size) else { throw Failure.invalidResponse }
        var preview: String?
        if !data.contains(0) {
            preview = String(data: data, encoding: .utf8)
            // A byte boundary may bisect the final codepoint; do not replace arbitrary binary.
            if preview == nil && !read.eof && !data.isEmpty {
                for count in 1...min(3, data.count) {
                    if let text = String(data: data.dropLast(count), encoding: .utf8) { preview = text; break }
                }
            }
        }
        return ExecutorRemotePreview(path: path, text: preview, truncated: !read.eof)
    }

    func adminExecutorLock() async throws -> ExecutorLock { try await request(["api", "executors", "lock"]) }
    func unlockNativeExecutors(_ password: String) async throws -> ExecutorToken {
        try await request(["api", "executors", "unlock"], body: JSONEncoder().encode(["password": password]))
    }
    func nativeExecutors(tabToken: String) async throws -> ExecutorList {
        try await request(["api", "executors"], headers: executorHeaders(tabToken))
    }
    func nativeExecutor(_ id: String, token: String, rename: String? = nil) async throws -> NativeExecutor {
        try await request(["api", "executors", id], method: rename == nil ? nil : "PATCH",
                          body: try rename.map { try JSONEncoder().encode(["name": $0]) },
                          headers: executorHeaders(token))
    }
    func nativeManagedRuns(_ id: String, token: String, limit: Int = 50) async throws -> ExecutorRuns {
        try await request(["api", "executors", id, "runs"], query: [.init(name: "limit", value: String(limit))], headers: executorHeaders(token))
    }
    func nativeLegacyRuns(_ id: String, token: String, limit: Int = 50) async throws -> ExecutorCommands {
        try await request(["api", "executors", id, "commands"], query: [.init(name: "limit", value: String(limit))], headers: executorHeaders(token))
    }
    func nativeRun(_ record: ExecutorRecord, token: String) async throws -> ExecutorRun {
        let resource = record.managed ? "exec_runs" : "executor_commands"
        return try await request(["api", resource, record.run.id], headers: executorHeaders(token))
    }
    func stopNativeManagedRun(_ expected: ExecutorRecord, token: String) async throws -> ExecutorRun {
        guard expected.managed, let eid = expected.run.executorId, !eid.isEmpty else { throw ExecutorManagementIssue.invalid }
        let route = try await executorNormalRoute()
        let path = ["api", "exec_runs", expected.run.id]
        let current: ExecutorRun = try await route.executorDirect(path, token: token)
        guard current.id == expected.run.id, current.executorId == eid, current.cmd == expected.run.cmd else {
            throw ExecutorManagementIssue.changed
        }
        guard current.active else { return current }
        _ = try await route.executorNormalRoute()
        try Task.checkCancellation()
        do {
            let receipt: ExecutorStopReceipt = try await route.executorDirect(path + ["kill"], token: token, method: "POST", timeout: 60)
            guard receipt.ok, receipt.id == current.id else { throw Failure.invalidResponse }
            let result: ExecutorRun = try await route.executorDirect(path, token: token)
            guard result.id == current.id, result.executorId == eid, result.cmd == current.cmd,
                  !result.active, result.status == receipt.status else { throw Failure.invalidResponse }
            return result
        } catch { throw ExecutorManagementIssue.uncertain }
    }
    func executorHeaders(_ token: String) -> [String: String] {
        token.isEmpty ? [:] : ["X-Tab-Token": token]
    }
}

extension View {
    @ViewBuilder func adminPaletteRow(_ color: Color, enabled: Bool) -> some View {
        if enabled { listRowBackground(color) } else { self }
    }

    @ViewBuilder func adminPaneCanvas(_ color: Color, enabled: Bool) -> some View {
        if enabled { workspacePaneCanvas(color) } else { self }
    }
}

struct NativeExecutorsView: View {
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.isWideWorkspace) private var isWideWorkspace
    let api: TaskManagerAPI
    @State private var executors: [NativeExecutor] = []
    @State private var password = ""
    @FocusState private var passwordFocused: Bool
    @State private var token = ""
    @State private var locked = false
    @State private var loading = true
    @State private var unlocking = false
    @State private var attemptedAutomaticUnlock = false
    @State private var error: String?
    @State private var search = ""
    @State private var onlineOnly = false
    @State private var registerPrompt = false
    @State private var registrationName = ""
    @State private var registrationReview = false
    @FocusState private var registrationNameFocused: Bool
    @State private var registration: ExecutorRegistration?
    @State private var registering = false
    @State private var registrationUncertain = false

    @State private var selection: String?

    var body: some View {
        ModuleSplitViewport { layout in
            if layout.split && !locked {
                layout.columns {
                    directory(split: true)
                        .workspaceBottomSearch(query: $search, prompt: "Search executors", id: "executors-bottom-search")
                        .background(WorkspacePaneSurface(palette.directory))
                } detail: {
                    if let executor = executors.first(where: { $0.id == selection }) {
                        detail(executor, embedded: true)
                            .accessibilityIdentifier(layout.book ? "executors-book-detail" : "executors-split-detail")
                    } else {
                        ContentUnavailableView("Select an executor", systemImage: "server.rack",
                                               description: Text("View its status and recent runs."))
                    }
                }
            } else {
                directory(split: false)
                    .modifier(WorkspaceNativeSearch(query: $search, enabled: !locked, prompt: Text("Search executors")))
                    .navigationDestination(item: $selection) { id in
                        if let executor = executors.first(where: { $0.id == id }) {
                            detail(executor, embedded: false)
                        }
                    }
            }
        }
        .navigationTitle("Executors")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if locked {
                    Spacer()
                    Button("Done") { passwordFocused = false }
                        .accessibilityIdentifier("executors-password-keyboard-done")
                }
            }
        }
        .task { await load() }
        .fullScreenCover(isPresented: $registerPrompt, onDismiss: {
            registration = nil
            registrationName = ""
            registrationReview = false
        }) { registrationScreen }
    }

    private var registrationNameValid: Bool {
        let name = registrationName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name.count <= 100 && name.lowercased() != "local"
    }

    private var registrationScreen: some View {
        NavigationStack {
            Form {
                if let receipt = registration {
                    Section("Executor") {
                        LabeledContent("Name", value: receipt.name)
                        Text(receipt.id).font(.footnote.monospaced()).textSelection(.enabled)
                    }
                    Section {
                        Text(receipt.token).font(.footnote.monospaced()).textSelection(.enabled)
                            .accessibilityIdentifier("executor-registration-token")
                    } header: { Text("One-time token") } footer: {
                        Text("Save the token securely before closing. It is not retained by this app.")
                    }
                } else if registrationReview {
                    Section("Executor") {
                        Text(registrationName.trimmingCharacters(in: .whitespacesAndNewlines))
                            .accessibilityIdentifier("executor-registration-review-name")
                    }
                    Section {
                        Text("Creates a new remote executor credential on this server. The token is shown only once. It does not start an executor.")
                        if api.baseURL.scheme == "http" {
                            Label("HTTP is not encrypted. Continue only on a trusted network.", systemImage: "exclamationmark.shield")
                                .foregroundStyle(.orange)
                        }
                        if registering { ProgressView("Registering…") }
                        if registrationUncertain {
                            Text(ExecutorManagementIssue.uncertain.localizedDescription).foregroundStyle(.secondary)
                        } else if let error { Text(error).foregroundStyle(.secondary) }
                    }
                } else {
                    Section("Executor name") {
                        TextField("Name", text: $registrationName)
                            .focused($registrationNameFocused)
                            .submitLabel(.done)
                            .onSubmit { registrationNameFocused = false }
                            .accessibilityIdentifier("executor-registration-name")
                    }
                }
            }
            .privacySensitive(registration != nil)
            .navigationTitle(registration != nil ? "Executor registered" : registrationReview ? "Review registration" : "Register executor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if registration != nil || registrationUncertain {
                        Button("Done") {
                            registration = nil
                            registerPrompt = false
                            Task { await load() }
                        }
                            .accessibilityIdentifier("executor-registration-done")
                    } else {
                        Button("Cancel") {
                            registrationNameFocused = false
                            if registrationReview { registrationReview = false } else { registerPrompt = false }
                        }.disabled(registering)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if registration == nil && !registrationUncertain {
                        if registrationReview {
                            Button("Register") { Task { await registerExecutor() } }
                                .disabled(registering || !registrationNameValid)
                                .accessibilityIdentifier("executor-registration-confirm")
                        } else {
                            Button("Review") {
                                registrationNameFocused = false
                                registrationReview = true
                            }.disabled(!registrationNameValid)
                                .accessibilityIdentifier("executor-registration-review")
                        }
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { registrationNameFocused = false }
                        .accessibilityIdentifier("executor-registration-keyboard-done")
                }
            }
            .interactiveDismissDisabled(registering)
        }
    }

    @MainActor private func registerExecutor() async {
        guard !registering, !registrationUncertain, !locked else { return }
        let name = registrationName.trimmingCharacters(in: .whitespacesAndNewlines)
        registering = true
        defer { registering = false }
        do {
            registration = try await api.registerNativeExecutor(name, token: token)
            registrationName = ""
        } catch ExecutorManagementIssue.uncertain {
            registrationUncertain = true
            error = ExecutorManagementIssue.uncertain.localizedDescription
        } catch { self.error = error.localizedDescription }
    }

    private func detail(_ executor: NativeExecutor, embedded: Bool) -> some View {
        NativeExecutorDetail(api: api, executor: executor, token: token, embedded: embedded, onUnauthorized: relock,
            onRemoved: {
                selection = nil
                executors.removeAll { $0.id == executor.id }
                Task { await load() }
            })
            .id(executor.id)
    }

    private var showsExecutorInventory: Bool {
        !executors.isEmpty || (!loading && error == nil)
    }

    @ViewBuilder private func directory(split: Bool) -> some View {
        if split {
            VStack(spacing: 0) {
                if !locked && showsExecutorInventory {
                    Toggle("Online only", isOn: $onlineOnly)
                        .accessibilityIdentifier("executors-wide-online-only")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(WorkspacePaneSurface(palette.directory))
                        .zIndex(1)
                    Divider()
                }
                directoryList(split: true)
                    .clipped()
            }
            .widePageRail(.directory, paneOwnsBackground: true)
        } else {
            directoryList(split: false)
                .widePageRail(.directory, paneOwnsBackground: isWideWorkspace)
                .adminPaneCanvas(palette.grouped, enabled: isWideWorkspace)
        }
    }

    private func directoryList(split: Bool) -> some View {
        List {
            if locked {
                WorkspaceDirectorySection("Executor access", plainOnCatalyst: split) {
                    if api.baseURL.scheme == "http" {
                        Label("HTTP is not encrypted. The tab password and access token can be read on the network.",
                              systemImage: "exclamationmark.shield")
                            .font(.footnote).foregroundStyle(.orange)
                            .accessibilityIdentifier("executors-http-warning")
                    }
                    SecureField("Tab password", text: $password)
                        .textContentType(.password)
                        .focused($passwordFocused)
                        .submitLabel(.go)
                        .accessibilityIdentifier("executors-password")
                        .onSubmit { Task { await unlock() } }
                    Button("Unlock", systemImage: "lock.open") { Task { await unlock() } }
                        .disabled(password.isEmpty || unlocking)
                }
                .adminPaletteRow(palette.card, enabled: isWideWorkspace)
            } else if showsExecutorInventory {
                Section {
                    Button("Register executor", systemImage: "plus") {
                        registrationName = ""
                        registrationReview = false
                        error = nil
                        registerPrompt = true
                    }
                    .accessibilityIdentifier("executor-register")
                    .disabled(registering || registrationUncertain)
                    .adminPaletteRow(split ? Color.clear : palette.card, enabled: split || isWideWorkspace)
                    if registrationUncertain {
                        Text("Registration result not confirmed. Refresh to inspect the current inventory; reopen Executors only after reconciling before attempting another registration.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !split {
                    Toggle("Online only", isOn: $onlineOnly)
                        .workspaceSplitDirectoryRow(split)
                        .adminPaletteRow(split ? Color.clear : palette.card, enabled: split || isWideWorkspace)
                }
                Section {
                    let visible = executors.filter {
                        (!onlineOnly || $0.online == true || $0.isLocal) &&
                        (search.isEmpty || [$0.title, $0.hostname ?? "", $0.id].contains { $0.localizedCaseInsensitiveContains(search) })
                    }
                    if visible.isEmpty { Text("No matching executors").foregroundStyle(.secondary).adminPaletteRow(split ? Color.clear : palette.card, enabled: split || isWideWorkspace) }
                    ForEach(visible) { executor in
                        Button { selection = executor.id } label: {
                            HStack {
                                Image(systemName: "server.rack")
                                    .foregroundStyle(executor.online == true || executor.isLocal ? Color.green : Color.secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(executor.title).foregroundStyle(.primary)
                                    Text([executor.status, executor.hostname].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if !split {
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, split ? 8 : 0)
                            .workspaceDirectorySelection(split && selection == executor.id)
                        }
                        .buttonStyle(.plain)
                        .workspaceSplitDirectoryRow(split)
                        .adminPaletteRow(split ? Color.clear : palette.card, enabled: split || isWideWorkspace)
                        .accessibilityAddTraits(split && selection == executor.id ? .isSelected : [])
                    }
                } header: {
                    if !split { Text("Executors") }
                }
            }
            if let error { Section { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }.adminPaletteRow(split ? Color.clear : palette.card, enabled: split || isWideWorkspace) }
        }
        .workspaceSplitDirectoryStyle(split, groupedInCompact: false)
        .scrollContentBackground(split || isWideWorkspace ? .hidden : .automatic)
        .workspacePaneLoading(!locked && loading && executors.isEmpty && error == nil,
                              "Loading executors…", id: "executors-initial-loading")
        .refreshable { await load() }
    }

    private func relock() {
        passwordFocused = false
        selection = nil
        token = ""
        password = ""
        locked = true
        registration = nil
        executors = []
    }

    @MainActor private func load() async {
        defer { loading = false }
        do {
            if token.isEmpty, try await api.adminExecutorLock().locked {
                relock()
                if !attemptedAutomaticUnlock, !api.privilegedCredentials.executorsPassword.isEmpty {
                    attemptedAutomaticUnlock = true
                    if api.executorProxy != nil {
                        error = "This connection uses an Executor Lock gateway. A second nested Executors lock is not supported by the gateway."
                    } else {
                        await unlock(using: api.privilegedCredentials.executorsPassword)
                    }
                }
                return
            }
            let inventory = try await api.nativeExecutors(tabToken: token).executors
            // The locked list becomes a split directory as a single layout
            // transition. End the editor first instead of removing a focused
            // SecureField and its accessory during the split resize.
            if locked {
                passwordFocused = false
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    executors = inventory
                    locked = false
                    error = nil
                }
            } else {
                executors = inventory
                error = nil
            }
        } catch TaskManagerAPI.Failure.http(401) {
            relock()
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    @MainActor private func unlock() async {
        guard !unlocking, !password.isEmpty else { return }
        let input = password
        passwordFocused = false
        password = ""
        await unlock(using: input)
    }

    @MainActor private func unlock(using input: String) async {
        guard !unlocking, !input.isEmpty else { return }
        guard api.executorProxy == nil else {
            error = "This gateway cannot pass a second Executors access token."
            return
        }
        unlocking = true
        defer { unlocking = false }
        do {
            let access = try await api.unlockNativeExecutors(input).token
            guard !access.isEmpty, !access.contains("\n"), !access.contains("\r") else {
                throw TaskManagerAPI.Failure.invalidResponse
            }
            token = access
            await load()
        } catch TaskManagerAPI.Failure.http(401) {
            error = "The Executors password did not match."
        } catch { self.error = error.localizedDescription }
    }
}

private struct NativeExecutorDetail: View {
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.isWideWorkspace) private var isWideWorkspace
    let api: TaskManagerAPI
    let token: String
    let embedded: Bool
    let onUnauthorized: () -> Void
    let onRemoved: () -> Void
    @State private var removing = false
    @State private var removePrompt = false
    @State private var removeUncertain = false
    @State private var runPrompt = false
    @State private var runConfirmation = false
    @State private var command = ""
    @State private var commandMode: ExecutorRunMode = .background
    @State private var timeoutSeconds = "300"
    @State private var timeoutPreset = "300"
    @State private var environmentText = ""
    @State private var revealEnvironment = false
    @State private var historyLimit = 50
    @State private var isRefreshingHistory = false
    @State private var runToPresent: ExecutorRecord?
    @Environment(\.scenePhase) private var scenePhase
    private enum CommandField: Hashable { case command, timeout, environment }
    @FocusState private var commandFocus: CommandField?
    @State private var runningCommand = false
    @State private var runUncertain = false
    @State private var browsingFiles = false
    @State private var runningLocal = false
    @State private var historyVerified = false
    @State private var managedSupported: Bool?
    @State private var showRun: ExecutorRecord?
    @State private var executor: NativeExecutor
    @State private var records: [ExecutorRecord] = []
    @State private var error: String?
    @State private var renaming = false
    @State private var proposedName = ""
    @State private var loading = true

    init(api: TaskManagerAPI, executor: NativeExecutor, token: String, embedded: Bool, onUnauthorized: @escaping () -> Void, onRemoved: @escaping () -> Void) {
        self.api = api
        self.token = token
        self.embedded = embedded
        self.onUnauthorized = onUnauthorized
        self.onRemoved = onRemoved
        _executor = State(initialValue: executor)
    }

    var body: some View {
        List {
            if embedded {
                Text(executor.title).font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .listRowBackground(Color.clear)
            }
            Section("Executor") {
                LabeledContent("Status", value: executor.status)
                if let hostname = executor.hostname {
                    LabeledContent("Host") { Text(hostname).multilineTextAlignment(.trailing).textSelection(.enabled) }
                }
                if let version = executor.clientVersion { LabeledContent("Client", value: version) }
                if let lastSeen = executor.lastSeenAt {
                    LabeledContent("Last seen") { Text(Date(timeIntervalSince1970: lastSeen), style: .relative) }
                }
                if !executor.isLocal {
                    Button("Rename", systemImage: "pencil") { proposedName = executor.title; renaming = true }
                }
            }
            .adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace)
            if executor.isLocal {
                Section("Local actions") {
                    Button("Run command", systemImage: "terminal") { runningLocal = true }
                        .disabled(api.hasDeferredNormalRoute || api.executorProxy != nil)
                        .accessibilityIdentifier("executor-local-run-command")
                    Text("Runs are live on the server host; disconnecting ends the local run. No execution history is saved on the server.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace)
            }
            if executor.isRegisteredRemote {
                Section("Remote actions") {
                    if executor.online == true {
                        Button("Browse remote files", systemImage: "folder") { browsingFiles = true }
                            .accessibilityIdentifier("executor-browse-files")
                        Button("Run command", systemImage: "terminal") {
                            command = ""; commandMode = managedSupported == true ? .background : .legacy
                            timeoutSeconds = "300"; environmentText = ""; revealEnvironment = false; runConfirmation = false; runPrompt = true
                        }
                            .disabled(runningCommand || runUncertain || managedSupported == nil || isRefreshingHistory)
                            .accessibilityIdentifier("executor-run-command")
                        if runUncertain {
                            Text("Run outcome uncertain. Refresh the history; do not resend the command.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if executor.online == false {
                        Button("Remove executor", systemImage: "trash", role: .destructive) { removePrompt = true }
                            .disabled(removing || removeUncertain || !historyVerified || !records.isEmpty)
                            .accessibilityIdentifier("executor-remove")
                        Text("Only offline executors without recorded runs can be removed. Its credential is revoked.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace)
            }
            Section("Run history") {
                if executor.isLocal { Text("Local runs are not recorded by the server.").foregroundStyle(.secondary) }
                else if loading && records.isEmpty { ProgressView() }
                else if records.isEmpty { Text("No recorded runs").foregroundStyle(.secondary) }
                ForEach(records) { record in
                    Button { showRun = record } label: {
                        VStack(alignment: .leading) {
                            Text(record.run.cmd ?? "Run").lineLimit(2)
                            HStack {
                                Text(record.run.status?.capitalized ?? "Unknown")
                                    .foregroundStyle(record.run.active ? Color.accentColor : Color.secondary)
                                if let mode = record.run.mode { Text(mode == "fg" ? "Foreground" : "Background") }
                                if !record.managed { Text("Legacy") }
                                if record.run.date > 0 { Text(Date(timeIntervalSince1970: record.run.date), style: .relative) }
                            }.font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                if records.count >= historyLimit && historyLimit < 500 {
                    Button("Load more runs", systemImage: "arrow.down.circle") {
                        historyLimit = min(500, historyLimit + 50)
                        Task { await load() }
                    }.disabled(isRefreshingHistory)
                }
            }
            .adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace)
            if let error { Section { Text(error).foregroundStyle(.secondary) }.adminPaletteRow(palette.card, enabled: embedded || isWideWorkspace) }
        }
        .widePageRail(.settings, paneOwnsBackground: embedded || isWideWorkspace)
        .adminPaneCanvas(palette.grouped, enabled: !embedded && isWideWorkspace)
        .navigationTitle(embedded ? "Executors" : executor.title)
        .sheet(item: $showRun) { record in
            NavigationStack {
                NativeExecutorRunDetail(api: api, record: record, token: token, onUnauthorized: {
                    showRun = nil
                    onUnauthorized()
                })
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { showRun = nil }
                    }
                }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, !runPrompt, !removing, !renaming, records.contains(where: { $0.run.active }) else { continue }
                await load()
            }
        }
        .sheet(isPresented: $browsingFiles) {
            NavigationStack {
                NativeExecutorFiles(api: api, executor: executor, token: token, onUnauthorized: {
                    browsingFiles = false
                    onUnauthorized()
                })
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { browsingFiles = false } } }
            }
        }
        .fullScreenCover(isPresented: $runningLocal) {
            NativeLocalExecutorRunView(api: api, token: token, executorTitle: executor.title)
        }
        .fullScreenCover(isPresented: $runPrompt, onDismiss: {
            environmentText = ""; revealEnvironment = false
            if let runToPresent { showRun = runToPresent; self.runToPresent = nil }
        }) { runCommandSheet }
        .alert("Remove " + executor.title + "?", isPresented: $removePrompt) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { Task { await remove() } }
        } message: {
            Text("Revokes this offline executor’s credential. The server may delete associated audit records. This cannot be undone.")
        }
        .alert("Rename executor", isPresented: $renaming) {
            TextField("Name", text: $proposedName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { await rename() } }
        }
    }

    private var runOptions: ExecutorRunOptions? {
        guard let timeout = Int(timeoutSeconds.trimmingCharacters(in: .whitespaces)), !timeoutSeconds.isEmpty else { return nil }
        var env: [String: String] = [:]
        if commandMode.managed {
            for line in environmentText.split(separator: "\n", omittingEmptySubsequences: true) {
                guard let equal = line.firstIndex(of: "=") else { return nil }
                let key = String(line[..<equal])
                guard env[key] == nil else { return nil }
                env[key] = String(line[line.index(after: equal)...])
            }
        }
        let options = ExecutorRunOptions(mode: commandMode, timeout: timeout, environment: env)
        return options.valid ? options : nil
    }

    private var runCommandSheet: some View {
        NavigationStack {
            Form {
                Section("Remote executor") {
                    LabeledContent("Name", value: executor.title)
                    Text(executor.id).font(.footnote)
                }
                Section("Execution") {
                    if runConfirmation {
                        LabeledContent("Mode", value: commandMode.title)
                        LabeledContent("Timeout", value: timeoutSeconds == "0" ? "No timeout" : timeoutSeconds + " seconds")
                        if let values = runOptions?.environment, !values.isEmpty {
                            DisclosureGroup("Environment values", isExpanded: $revealEnvironment) {
                                ForEach(values.keys.sorted(), id: \.self) { key in
                                    LabeledContent(key) {
                                        Text(verbatim: values[key] ?? "").textSelection(.enabled).privacySensitive()
                                    }
                                }
                            }
                        }
                    } else {
                        Picker("Mode", selection: $commandMode) {
                            ForEach(ExecutorRunMode.allCases.filter { managedSupported == true || !$0.managed }) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }.accessibilityIdentifier("executor-run-mode")
                        .onChange(of: commandMode) { if !commandMode.managed { environmentText = ""; timeoutSeconds = "300"; timeoutPreset = "300" } }
                        Picker("Timeout", selection: $timeoutPreset) {
                            Text("1 minute").tag("60")
                            Text("2 minutes").tag("120")
                            Text("5 minutes").tag("300")
                            Text("10 minutes").tag("600")
                            Text("1 hour").tag("3600")
                            if commandMode.managed { Text("No timeout").tag("0") }
                            Text("Custom").tag("custom")
                        }
                        .accessibilityIdentifier("executor-run-timeout-preset")
                        .onChange(of: timeoutPreset) { _, value in
                            if value != "custom" { timeoutSeconds = value; commandFocus = nil }
                        }
                        if timeoutPreset == "custom" {
                            TextField("Timeout (seconds)", text: $timeoutSeconds).keyboardType(.numberPad)
                                .focused($commandFocus, equals: .timeout)
                                .accessibilityIdentifier("executor-run-timeout")
                        }
                        if runOptions == nil {
                            Text("Enter a valid timeout and unique environment keys.").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if !runConfirmation && commandMode.managed {
                    Section("Environment (optional)") {
                        TextEditor(text: $environmentText).font(.footnote.monospaced()).frame(minHeight: 80)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .focused($commandFocus, equals: .environment)
                            .privacySensitive().accessibilityIdentifier("executor-run-environment")
                        Text("KEY=value, one per line").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    if runConfirmation {
                        Text(verbatim: command).font(.body.monospaced()).textSelection(.enabled)
                            .accessibilityIdentifier("executor-command-review-text")
                        if runningCommand { ProgressView("Submitting…") }
                    } else {
                        TextEditor(text: $command).font(.body.monospaced()).frame(minHeight: 120)
                            .focused($commandFocus, equals: .command).autocorrectionDisabled().textInputAutocapitalization(.never)
                            .accessibilityIdentifier("executor-command-text")
                    }
                } header: { Text("Command") } footer: {
                    Text(commandMode.managed ? "Managed runs continue on the remote host and support incremental output and Stop. A timeout of 0 means no timeout. Review the exact command, executor, and environment before running." : "Legacy commands have bounded recorded output and cannot be stopped from this app. Review the exact command, executor, and timeout before running.")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .widePageRail(.settings)
            .navigationTitle(runConfirmation ? "Review remote run" : "Run command")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        commandFocus = nil
                        if runConfirmation { runConfirmation = false } else { runPrompt = false; command = "" }
                    }.disabled(runningCommand)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if runConfirmation {
                        Button("Run", role: .destructive) {
                            let exact = command
                            guard let options = runOptions else { return }
                            Task { await submitRun(exact, options: options) }
                        }.disabled(runningCommand)
                            .accessibilityIdentifier("executor-command-confirm")
                    } else {
                        Button("Review") {
                            commandFocus = nil
                            runConfirmation = true
                        }
                        .disabled(runOptions?.accepts(command) != true)
                        .accessibilityIdentifier("executor-command-review")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { commandFocus = nil }
                        .accessibilityIdentifier("executor-command-keyboard-done")
                }
            }
            .interactiveDismissDisabled(runningCommand)
        }
    }

    @MainActor private func remove() async {
        guard !removing, !removeUncertain, historyVerified, records.isEmpty else { return }
        removing = true
        defer { removing = false }
        do {
            try await api.removeNativeExecutor(executor, token: token)
            onRemoved()
        } catch ExecutorManagementIssue.uncertain {
            removeUncertain = true
            error = ExecutorManagementIssue.uncertain.localizedDescription
        } catch { display(error) }
    }

    @MainActor private func submitRun(_ exact: String, options: ExecutorRunOptions) async {
        guard !runningCommand, !runUncertain else { return }
        runningCommand = true
        defer { runningCommand = false; command = ""; environmentText = ""; runPrompt = false }
        do {
            let record = try await api.startNativeExecutorRun(executor, command: exact, options: options, token: token)
            records.removeAll { $0.id == record.id }
            records.insert(record, at: 0)
            if options.mode == .foreground { runToPresent = record }
            error = nil
        } catch ExecutorManagementIssue.uncertain {
            runUncertain = true
            error = ExecutorManagementIssue.uncertain.localizedDescription
        } catch { display(error) }
    }

    @MainActor private func load() async {
        guard !isRefreshingHistory else { return }
        isRefreshingHistory = true
        defer { loading = false; isRefreshingHistory = false }
        historyVerified = false
        do {
            let id = executor.id
            let current = try await api.nativeExecutor(id, token: token)
            guard current.id == id else { throw TaskManagerAPI.Failure.invalidResponse }
            executor = current
            if current.isLocal { records = []; error = nil; return }
            async let managed = api.nativeManagedRuns(id, token: token, limit: historyLimit)
            async let legacy = api.nativeLegacyRuns(id, token: token, limit: historyLimit)
            var merged: [ExecutorRecord] = []
            var hasManagedAPI = true
            do { merged += try await managed.runs.map { ExecutorRecord(run: $0, managed: true) } }
            catch TaskManagerAPI.Failure.http(404) { hasManagedAPI = false /* Older servers only expose legacy commands. */ }
            merged += try await legacy.commands.map { ExecutorRecord(run: $0, managed: false) }
            historyVerified = hasManagedAPI
            managedSupported = hasManagedAPI
            records = merged.sorted { $0.run.date > $1.run.date }
            error = nil
        } catch { display(error) }
    }

    @MainActor private func rename() async {
        let newName = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, !executor.isLocal, newName.count <= 100 else { return }
        do { executor = try await api.nativeExecutor(executor.id, token: token, rename: newName) }
        catch { display(error) }
    }

    private func display(_ error: Error) {
        guard !Task.isCancelled else { return }
        if case TaskManagerAPI.Failure.http(401) = error {
            onUnauthorized()
            self.error = "Executors access expired. Go back to unlock."
        } else { self.error = error.localizedDescription }
    }
}

private struct NativeExecutorFiles: View {
    let api: TaskManagerAPI
    let executor: NativeExecutor
    let token: String
    let onUnauthorized: () -> Void
    @State private var listing: ExecutorRemoteListing?
    @State private var preview: ExecutorRemotePreview?
    @State private var loading = false
    @State private var error: String?
    var body: some View {
        List {
            Section {
                LabeledContent("Executor", value: executor.title)
                if let listing {
                    Text(listing.path).font(.footnote.monospaced()).textSelection(.enabled)
                    if !listing.parent.isEmpty {
                        Button("Parent folder", systemImage: "arrow.up.left") { Task { await load(listing.parent) } }
                            .disabled(loading).accessibilityIdentifier("executor-files-parent")
                    }
                }
            } footer: { Text("Read-only remote file browser. Symbolic links and special files cannot be opened.") }
            if let listing {
                Section("Files") {
                    if listing.entries.isEmpty { Text("Empty folder").foregroundStyle(.secondary) }
                    ForEach(listing.entries) { entry in
                        Button {
                            let path = (listing.path as NSString).appendingPathComponent(entry.name)
                            Task {
                                if entry.isDir { await load(path) }
                                else { await read(path, entry: entry) }
                            }
                        } label: {
                            HStack {
                                Image(systemName: entry.isLink ? "link" : entry.isDir ? "folder" : "doc")
                                VStack(alignment: .leading) {
                                    Text(entry.name).foregroundStyle(.primary)
                                    if entry.regular {
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if entry.canOpen { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                            }
                        }
                        .disabled(loading || !entry.canOpen)
                        .accessibilityIdentifier("executor-file-" + entry.name)
                    }
                    if listing.truncated { Text("First 500 entries shown.").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            if loading { ProgressView() }
            if let error { Text(error).foregroundStyle(.secondary) }
        }
        .navigationTitle("Remote files")
        .task { await load("") }
        .refreshable { await load(listing?.path ?? "") }
        .sheet(item: $preview) { value in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(value.path).font(.footnote.monospaced()).foregroundStyle(.secondary)
                        if let text = value.text {
                            if value.truncated { Text("First 64 KiB shown").font(.caption).foregroundStyle(.secondary) }
                            Text(verbatim: text.isEmpty ? "Empty file" : text).font(.body.monospaced())
                                .textSelection(.enabled).accessibilityIdentifier("executor-file-preview")
                        } else { Text("This file is not supported for text preview.").foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .navigationTitle("File preview")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { preview = nil } } }
            }
        }
    }

    @MainActor private func load(_ path: String) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            listing = try await api.executorRemoteList(executor, path: path, token: token)
            error = nil
        } catch { display(error) }
    }

    @MainActor private func read(_ path: String, entry: ExecutorRemoteEntry) async {
        guard !loading, entry.regular else { return }
        loading = true
        defer { loading = false }
        do { preview = try await api.executorRemotePreview(executor, path: path, entry: entry, token: token); error = nil }
        catch { display(error) }
    }

    private func display(_ error: Error) {
        guard !Task.isCancelled else { return }
        if case TaskManagerAPI.Failure.http(401) = error { onUnauthorized() }
        else { self.error = error.localizedDescription }
    }
}

private struct NativeExecutorRunDetail: View {
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.isWideWorkspace) private var isWideWorkspace
    let api: TaskManagerAPI
    let record: ExecutorRecord
    let token: String
    let onUnauthorized: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var content: String?
    @State private var logBytes = Data()
    @State private var nextOffset: Int?
    @State private var startOffset: Int?
    @State private var olderOffset: Int?
    @State private var olderContent: String?
    @State private var olderEnd: Int?
    @State private var showingOlder = false
    @State private var olderLoading = false
    @State private var olderError: String?
    @State private var endOfLog = false
    @State private var live = false
    @State private var loading = false
    @State private var error: String?
    @State private var current: ExecutorRun?
    @State private var statusOverride: String?
    @State private var confirmsStop = false
    @State private var stopping = false
    @State private var stopUncertain = false
    var status: String { statusOverride ?? current?.status ?? record.run.status ?? "unknown" }
    private var canFollow: Bool { record.managed && nextOffset != nil && !endOfLog }

    var body: some View {
        List {
            Section("Run") {
                LabeledContent("Status", value: status.capitalized)
                if let code = current?.exitCode ?? record.run.exitCode { LabeledContent("Exit code", value: String(code)) }
                if let mode = current?.mode ?? record.run.mode { LabeledContent("Mode", value: mode == "fg" ? "Foreground" : "Background") }
                if let pid = current?.remotePid { LabeledContent("Remote PID", value: String(pid)) }
                if let bytes = current?.totalBytes { LabeledContent("Log size", value: ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) }
                if let message = current?.error, !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if let cmd = record.run.cmd {
                    Text(verbatim: cmd).font(.footnote.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if record.managed && (current?.executorId ?? record.run.executorId) != nil && ["queued", "running"].contains(status) {
                    Button("Stop this run", systemImage: "stop.circle", role: .destructive) { confirmsStop = true }
                        .disabled(stopping || stopUncertain)
                        .accessibilityIdentifier("executor-stop-run")
                }
                if stopUncertain {
                    Text("Stop outcome uncertain. Refresh the run; do not automatically repeat the stop request.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .adminPaletteRow(palette.card, enabled: isWideWorkspace)
            if live || canFollow {
                Section {
                    Button(live ? "Stop live log" : "Follow live log", systemImage: live ? "stop.circle" : "play.circle") {
                        error = nil
                        live.toggle()
                    }
                    .accessibilityIdentifier("executor-live-log-toggle")
                    .disabled(loading || stopping)
                } footer: {
                    Text("Only new output is fetched. It stops when the run finishes and all output is read, or when you leave.")
                }
                .adminPaletteRow(palette.card, enabled: isWideWorkspace)
            }
            Section(record.managed ? "Recent log" : "Recorded output") {
                if let startOffset, startOffset > 0 {
                    Button("Read earlier output", systemImage: "clock.arrow.circlepath") {
                        olderContent = nil; olderOffset = nil; olderEnd = startOffset; olderError = nil
                        showingOlder = true
                    }.accessibilityIdentifier("executor-log-earlier")
                }
                if let content {
                    Text(verbatim: content.isEmpty ? "No output yet" : content)
                        .font(.footnote.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("executor-log-output")
                } else if error == nil { ProgressView() }
                if let error { Text(error).foregroundStyle(.secondary) }
            }
            .adminPaletteRow(palette.card, enabled: isWideWorkspace)
        }
        .widePageRail(.reading, paneOwnsBackground: isWideWorkspace)
        .adminPaneCanvas(palette.grouped, enabled: isWideWorkspace)
        .navigationTitle("Run details")
        .refreshable { if !live { await load() } }
        .task {
            await load()
            if record.managed, record.run.mode == "fg", canFollow { live = true }
            if !record.managed {
                while !Task.isCancelled, ["queued", "running"].contains(status) {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, scenePhase == .active else { continue }
                    await load()
                }
            }
        }
        .task(id: live) { if live { await follow() } }
        .onChange(of: scenePhase) { if scenePhase != .active { live = false } }
        .onDisappear { live = false }
        .sheet(isPresented: $showingOlder) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let olderOffset, let olderEnd {
                            Text("Bytes \(olderOffset)–\(olderEnd)").font(.caption).foregroundStyle(.secondary)
                        }
                        if let olderContent {
                            Text(verbatim: olderContent).font(.footnote.monospaced()).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if olderLoading { ProgressView("Loading output…") }
                        if let olderError { Text(olderError).foregroundStyle(.secondary) }
                        if let olderOffset, olderOffset > 0 {
                            Button("Previous 64 KiB") { Task { await readEarlier(before: olderOffset) } }.disabled(olderLoading)
                        }
                    }.padding().frame(maxWidth: .infinity, alignment: .leading)
                }
                .widePageRail(.reading)
                .navigationTitle("Earlier output")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingOlder = false } } }
                .task { if let olderEnd { await readEarlier(before: olderEnd) } }
            }
        }
        .confirmationDialog("Stop this executor run?", isPresented: $confirmsStop, titleVisibility: .visible) {
            Button("Stop run", role: .destructive) { Task { await stop() } }
        }
    }

    @MainActor private func load() async {
        guard !loading, !live else { return }
        loading = true
        defer { loading = false }
        do {
            let run = try await api.nativeRun(record, token: token)
            guard run.id == record.run.id else { throw TaskManagerAPI.Failure.invalidResponse }
            try Task.checkCancellation()
            current = run
            statusOverride = run.status
            if record.managed {
                let page = try await api.executorRunLogPage(id: record.run.id, tabToken: token, offset: nil)
                try Task.checkCancellation()
                apply(page, replace: true)
            } else { content = [run.stdout, run.stderr].compactMap { $0 }.joined(separator: "\n") }
            error = nil
        } catch { display(error) }
    }

    @MainActor private func follow() async {
        do {
            while live, let offset = nextOffset, !endOfLog {
                let page = try await api.executorRunLogPage(id: record.run.id, tabToken: token, offset: offset)
                try Task.checkCancellation()
                guard live else { return }
                apply(page, replace: false)
                if endOfLog {
                    let run = try await api.nativeRun(record, token: token)
                    try Task.checkCancellation()
                    guard run.id == record.run.id else { throw TaskManagerAPI.Failure.invalidResponse }
                    current = run
                    statusOverride = run.status
                    break
                }
                try await Task.sleep(for: .seconds(2))
            }
            if !Task.isCancelled { live = false }
        } catch {
            guard !Task.isCancelled, live else { return }
            live = false
            display(error)
        }
    }

    private func apply(_ page: TaskManagerAPI.ExecutorLogPage, replace: Bool) {
        if replace { logBytes = Data(); startOffset = page.startOffset }
        logBytes.append(page.data)
        if logBytes.count > 64 * 1024 {
            let dropped = logBytes.count - 64 * 1024
            logBytes = Data(logBytes.suffix(64 * 1024))
            if let offset = startOffset { startOffset = offset + dropped }
        }
        content = String(decoding: logBytes.drop(while: { $0 & 0xC0 == 0x80 }), as: UTF8.self)
        nextOffset = page.nextOffset
        endOfLog = page.endOfLog
        if let status = page.status { statusOverride = status }
    }

    @MainActor private func readEarlier(before end: Int) async {
        guard !olderLoading, end > 0 else { return }
        olderLoading = true
        defer { olderLoading = false }
        let start = max(0, end - 64 * 1024)
        do {
            let page = try await api.executorRunLogPage(id: record.run.id, tabToken: token, offset: start)
            guard page.startOffset == start, page.data.count >= end - start else { throw TaskManagerAPI.Failure.invalidResponse }
            olderContent = String(decoding: page.data.prefix(end - start).drop(while: { $0 & 0xC0 == 0x80 }), as: UTF8.self)
            olderOffset = start; olderEnd = end; olderError = nil
        } catch { guard !Task.isCancelled else { return }; olderError = error.localizedDescription }
    }

    @MainActor private func stop() async {
        guard !stopping, !stopUncertain else { return }
        live = false
        stopping = true
        defer { stopping = false }
        do {
            let exact = ExecutorRecord(run: current ?? record.run, managed: record.managed)
            current = try await api.stopNativeManagedRun(exact, token: token)
            statusOverride = current?.status
            await load()
        } catch ExecutorManagementIssue.uncertain {
            stopUncertain = true
            error = ExecutorManagementIssue.uncertain.localizedDescription
        } catch { display(error) }
    }

    private func display(_ error: Error) {
        guard !Task.isCancelled else { return }
        if case TaskManagerAPI.Failure.http(401) = error {
            onUnauthorized()
            self.error = "Executors access expired. Go back to unlock."
        } else { self.error = error.localizedDescription }
    }
}

private struct NativePlugin: Decodable, Identifiable {
    let id: String
    let label: String?
    let blurb: String?
    let running: Bool?
    let builtin: Bool?
    let hasHttp: Bool?
    let uiUrl: String?
    let configured: Bool?
    let lastExit: Int?
    let uptimeSec: Int?
    var title: String { label ?? id }
    var status: String {
        if builtin == true { return "Built-in app" }
        if running == true { return "Running" }
        if let lastExit, lastExit != 0 { return "Stopped · exit \(lastExit)" }
        return "Stopped"
    }
}

private struct NativePluginList: Decodable { let plugins: [NativePlugin] }
private struct NativePluginLogs: Decodable { let content: String }
private struct NativePluginField: Decodable, Identifiable {
    let key: String
    let label: String?
    let description: String?
    let help: String?
    let secret: Bool?
    let required: Bool?
    var id: String { key }
    var title: String { label ?? key }
    var sensitive: Bool {
        if secret == true { return true }
        let name = key.lowercased()
        return ["token", "password", "secret", "api_key", "apikey", "private_key", "cookie", "credential"].contains { name.contains($0) }
    }
}
private struct NativePluginConfigValue: Decodable {
    let text: String
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let string = try? value.decode(String.self) { text = string }
        else if let bool = try? value.decode(Bool.self) { text = bool ? "true" : "false" }
        else if let number = try? value.decode(Double.self) { text = String(number) }
        else { text = "" }
    }
}
private struct NativePluginConfig: Decodable {
    let configFields: [NativePluginField]
    let values: [String: NativePluginConfigValue]
}
private enum NativePluginAction: String, Identifiable {
    case start, restart, stop
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

private extension TaskManagerAPI {
    func nativePlugins() async throws -> NativePluginList { try await request(["api", "plugins"]) }
    func nativePlugin(_ id: String, action: NativePluginAction? = nil) async throws -> NativePlugin {
        try await request(["api", "plugins", id] + [action?.rawValue].compactMap { $0 },
                          method: action == nil ? nil : "POST")
    }
    func nativePluginConfig(_ id: String) async throws -> NativePluginConfig {
        try await request(["api", "plugins", id, "config"])
    }
    func saveNativePluginConfig(_ id: String, values: [String: String]) async throws -> AdminReceipt {
        try await request(["api", "plugins", id, "config"], method: "PUT",
                          body: JSONEncoder().encode(["env_vars": values]))
    }
    func nativePluginLogs(_ id: String) async throws -> NativePluginLogs {
        try await request(["api", "plugins", id, "logs"], query: [.init(name: "limit", value: "65536")])
    }
    func nativePluginURL(_ id: String) -> URL? {
        guard id.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil else { return nil }
        let url = baseURL.appendingPathComponent("plugins", isDirectory: true).appendingPathComponent(id, isDirectory: true)
        return Self.sameOrigin(url, baseURL) ? url : nil
    }

    func nativeBuiltinPluginURL(_ relative: String?) -> URL? {
        // Built-ins have a backend-relative ui_url, not a /plugins/app:… route.
        // Never use a server-provided absolute URL or lift the configured prefix.
        guard let relative, relative.hasPrefix("./") else { return nil }
        let parts = relative.dropFirst(2).split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty,
              parts.allSatisfy({ $0.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil })
        else { return nil }
        let url = parts.reduce(baseURL) { $0.appendingPathComponent(String($1)) }
        return Self.sameOrigin(url, baseURL) ? url : nil
    }
}

struct NativePluginsView: View {
    @Environment(\.workspacePanePalette) private var palette
    let api: TaskManagerAPI
    @State private var plugins: [NativePlugin] = []
    @State private var search = ""
    @State private var screen = PluginScreen.launch
    @State private var filter = PluginFilter.all
    @State private var selection: PluginSelection?
    @State private var webPage: ScopedPluginRoute?
    @State private var error: String?
    @State private var loading = true
    @Environment(\.dynamicTypeSize) private var dynamicType

    private struct PluginSelection: Hashable, Identifiable { let id: String }
    private enum PluginScreen: String, CaseIterable { case launch = "Launch", manage = "Manage" }
    private enum PluginFilter: String, CaseIterable {
        case all = "All", running = "Running", attention = "Needs attention", stopped = "Stopped"
    }

    private var managed: [NativePlugin] {
        plugins.filter { $0.builtin != true }.sorted {
            if $0.needsAttention != $1.needsAttention { return $0.needsAttention }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    private var visible: [NativePlugin] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return managed.filter { plugin in
            let matchesStatus: Bool
            switch filter {
            case .all: matchesStatus = true
            case .running: matchesStatus = plugin.running == true
            case .attention: matchesStatus = plugin.needsAttention
            case .stopped: matchesStatus = plugin.running != true
            }
            return matchesStatus && (term.isEmpty || [plugin.title, plugin.id, plugin.blurb ?? ""].contains {
                $0.localizedCaseInsensitiveContains(term)
            })
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Plugins view", selection: $screen) {
                ForEach(PluginScreen.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 330)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .accessibilityIdentifier("plugins-view-picker")

            if screen == .launch {
                launch
            } else {
                ModuleSplitViewport { layout in
                    if layout.split {
                        layout.columns {
                            directory(split: true)
                                .workspaceBottomSearch(query: $search, prompt: "Find a plugin", id: "plugins-bottom-search")
                                .background(WorkspacePaneSurface(palette.directory))
                        } detail: {
                            if let selection {
                                detail(selection, embedded: true)
                                    .accessibilityIdentifier(layout.book ? "plugins-book-detail" : "plugins-split-detail")
                            } else {
                                ContentUnavailableView("Select a plugin", systemImage: "powerplug",
                                                       description: Text("Inspect its status, configuration, and logs."))
                            }
                        }
                    } else {
                        directory(split: false)
                            .modifier(WorkspaceNativeSearch(query: $search, enabled: true, prompt: Text("Find a plugin")))
                            .navigationDestination(item: $selection) { detail($0, embedded: false) }
                    }
                }
            }
        }
        .workspacePaneCanvas(palette.grouped)
        .fullScreenCover(item: $webPage) { page in WorkspacePluginPage(route: page, api: api) }
        .navigationTitle("Plugins")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh plugins", systemImage: "arrow.clockwise") { Task { await load() } }
                    .disabled(loading)
            }
        }
    }

    private var launch: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 23) {
                if let error { failure(error) }
                launchGroup("Built-in", systemImage: "square.grid.2x2", plugins.filter { $0.builtin == true })
                launchGroup("Apps", systemImage: "app", managed.filter { $0.running == true && $0.hasHttp == true })
                launchGroup("Services", systemImage: "gearshape.2", managed.filter { $0.running == true && $0.hasHttp != true })
                if !loading && error == nil && !managed.contains(where: { $0.running == true }) {
                    ContentUnavailableView {
                        Label("No running plugins", systemImage: "powerplug")
                    } description: { Text("Use Manage to configure or start an installed plugin.") } actions: {
                        Button("Manage plugins") { screen = .manage }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 920)
            .frame(maxWidth: .infinity)
        }
        .workspacePaneLoading(loading && plugins.isEmpty && error == nil,
                              "Loading plugins…", id: "plugins-launch-initial-loading")
        .refreshable { await load() }
    }

    @ViewBuilder private func launchGroup(_ title: String, systemImage: String, _ entries: [NativePlugin]) -> some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(entries.count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicType.isAccessibilitySize ? 240 : 150,
                                                     maximum: dynamicType.isAccessibilitySize ? 360 : 260),
                                             spacing: 12, alignment: .topLeading)], alignment: .leading, spacing: 12) {
                    ForEach(entries) { plugin in
                        if let page = launchPage(plugin) {
                            Button { webPage = page } label: { launchTile(plugin, systemImage: systemImage, opens: true, native: page.nativeDestination != nil) }
                                .buttonStyle(.plain)
                        } else if plugin.builtin != true {
                            Button {
                                filter = .all
                                search = ""
                                screen = .manage
                                selection = PluginSelection(id: plugin.id)
                            } label: { launchTile(plugin, systemImage: systemImage, opens: false) }
                            .buttonStyle(.plain)
                        } else {
                            launchTile(plugin, systemImage: systemImage, opens: false)
                        }
                    }
                }
            }
        }
    }

    private func launchPage(_ plugin: NativePlugin) -> ScopedPluginRoute? {
        if plugin.builtin == true {
            return ScopedPluginRoute(base: api.baseURL, title: plugin.title, builtinURL: plugin.uiUrl)
        }
        guard plugin.hasHttp == true, plugin.running == true else { return nil }
        return ScopedPluginRoute(base: api.baseURL, title: plugin.title, pluginID: plugin.id)
    }

    private func launchTile(_ plugin: NativePlugin, systemImage: String, opens: Bool, native: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: systemImage).font(.title3.weight(.medium)).foregroundStyle(.tint)
                Spacer()
                Image(systemName: opens && !native ? "rectangle.on.rectangle" : "chevron.forward")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Text(plugin.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            if let blurb = plugin.blurb, !blurb.isEmpty {
                Text(blurb).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            PluginStateLabel(plugin: plugin)
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 106, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("plugin-launch-" + plugin.id)
    }

    private func directory(split: Bool) -> some View {
        VStack(spacing: 0) {
            if split {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Installed").font(.headline).accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("plugins-directory-title")
                        inventorySummary
                    }
                    Spacer(minLength: 0)
                    statusPicker.labelsHidden()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WorkspacePaneSurface(palette.directory))
                Divider()
            }
            directoryList(split: split)
        }
    }

    private var inventorySummary: some View {
        Text("\(managed.count) installed · \(managed.filter { $0.running == true }.count) running")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("plugins-directory-summary")
    }

    private var statusPicker: some View {
        Picker("Status", selection: $filter) {
            ForEach(PluginFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("plugins-status-filter")
    }

    private func directoryList(split: Bool) -> some View {
        List {
            if !split {
                Section { statusPicker } footer: { inventorySummary }
            }
            if let error { failure(error) }
            Section {
                if !loading && visible.isEmpty && error == nil {
                    ContentUnavailableView(search.isEmpty && filter == .all ? "No installed plugins" : "No matching plugins",
                                           systemImage: "powerplug")
                }
                ForEach(visible) { plugin in
                    Button {
                        selection = PluginSelection(id: plugin.id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: plugin.hasHttp == true ? "app" : "gearshape.2")
                                .frame(width: 21).foregroundStyle(.tint).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(plugin.title).font(.subheadline.weight(.semibold))
                                PluginStateLabel(plugin: plugin)
                            }
                            Spacer(minLength: 0)
                            if !split { Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary) }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, split ? 8 : 0)
                        .workspaceDirectorySelection(split && selection?.id == plugin.id)
                    }
                    .buttonStyle(.plain)
                    .workspaceSplitDirectoryRow(split)
                    .accessibilityAddTraits(split && selection?.id == plugin.id ? .isSelected : [])
                    .accessibilityIdentifier("plugin-manage-" + plugin.id)
                }
            } header: {
                if !split { Text("Installed") }
            }
        }
        .workspaceSplitDirectoryStyle(split)
        .scrollDismissesKeyboard(.interactively)
        .workspacePaneLoading(loading && plugins.isEmpty && error == nil,
                              "Loading plugins…", id: "plugins-manage-initial-loading")
        .refreshable { await load() }
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            Button("Retry") { Task { await load() } }
        }
    }

    @ViewBuilder private func detail(_ route: PluginSelection, embedded: Bool) -> some View {
        if let plugin = managed.first(where: { $0.id == route.id }) {
            NativePluginDetail(api: api, plugin: plugin, embedded: embedded) { updated in
                if let index = plugins.firstIndex(where: { $0.id == updated.id }) { plugins[index] = updated }
            }
            .id(plugin.id)
        } else {
            ContentUnavailableView("Plugin unavailable", systemImage: "powerplug")
        }
    }

    @MainActor private func load() async {
        defer { loading = false }
        do {
            let list = try await api.nativePlugins().plugins
            guard !Task.isCancelled else { return }
            plugins = list
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}

struct NativeDistributionPluginDetail: View {
    let api: TaskManagerAPI
    let pluginID: String
    @State private var plugin: NativePlugin?
    @State private var unavailable = false

    var body: some View {
        Group {
            if let plugin {
                NativePluginDetail(api: api, plugin: plugin, embedded: false) { _ in }
            } else if unavailable {
                ContentUnavailableView("Plugin unavailable", systemImage: "powerplug")
            } else {
                ProgressView("Loading plugin…")
            }
        }
        .task(id: pluginID) {
            do { plugin = try await api.nativePlugin(pluginID) }
            catch { if !Task.isCancelled { unavailable = true } }
        }
    }
}

private extension NativePlugin {
    var needsAttention: Bool { configured == false || (running != true && (lastExit ?? 0) != 0) }
    var statusColor: Color {
        if builtin == true { return .secondary }
        if running == true { return .green }
        return needsAttention ? .orange : .secondary
    }
}

private struct PluginStateLabel: View {
    let plugin: NativePlugin
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(plugin.statusColor).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(plugin.status).lineLimit(2)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct NativePluginDetail: View {
    let api: TaskManagerAPI
    let embedded: Bool
    @State private var plugin: NativePlugin
    let onUpdate: (NativePlugin) -> Void
    @State private var action: NativePluginAction?
    @State private var confirmsAction = false
    @State private var performing = false
    @State private var error: String?
    @State private var panel = PluginPanel.overview
    @State private var openedConfig = false
    @State private var webPage: ScopedPluginRoute?

    private enum PluginPanel: String, CaseIterable {
        case overview = "Overview", configuration = "Configuration", logs = "Logs"
    }

    init(api: TaskManagerAPI, plugin: NativePlugin, embedded: Bool, onUpdate: @escaping (NativePlugin) -> Void) {
        self.api = api
        self.embedded = embedded
        self.onUpdate = onUpdate
        _plugin = State(initialValue: plugin)
    }

    var body: some View {
        Group {
            if embedded {
                VStack(alignment: .leading, spacing: 0) {
                    header.padding(.horizontal, 20).padding(.vertical, 10)
                    Picker("Plugin detail", selection: $panel) {
                        ForEach(PluginPanel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("plugin-detail-picker")
                    Divider()
                    ZStack {
                        switch panel {
                        case .overview: overview
                        case .configuration: Color.clear
                        case .logs: NativePluginLogView(api: api, plugin: plugin, embedded: true)
                            .id(plugin.id)
                        }
                        if openedConfig {
                            NativePluginConfigView(api: api, plugin: plugin, embedded: true, onSaved: load)
                                .opacity(panel == .configuration ? 1 : 0)
                                .allowsHitTesting(panel == .configuration)
                                .accessibilityHidden(panel != .configuration)
                        }
                    }
                }
                .widePageRail(.reading, paneOwnsBackground: true)
                .onChange(of: panel) { _, next in
                    if next == .configuration { openedConfig = true }
                }
            } else {
                overview.navigationTitle(plugin.title).navigationBarTitleDisplayMode(.inline)
            }
        }
        .fullScreenCover(item: $webPage) { page in WorkspacePluginPage(route: page, api: api) }
        .task { await load() }
        .confirmationDialog("Change plugin state?", isPresented: $confirmsAction, titleVisibility: .visible) {
            if let action {
                Button("\(action.label) \(plugin.title)", role: action == .stop ? .destructive : nil) {
                    Task { await perform(action) }
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: plugin.hasHttp == true ? "app" : "gearshape.2")
                .font(.title3.weight(.semibold)).foregroundStyle(.tint)
                .frame(width: 42, height: 42)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(plugin.title).font(.headline).accessibilityAddTraits(.isHeader)
                PluginStateLabel(plugin: plugin)
            }
            Spacer(minLength: 0)
        }
    }

    private var overview: some View {
        List {
            if !embedded { Section { header } }
            Section("Runtime") {
                if let uptime = plugin.uptimeSec, plugin.running == true {
                    LabeledContent("Uptime", value: Duration.seconds(uptime).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
                }
                if let configured = plugin.configured {
                    LabeledContent("Configuration", value: configured ? "Ready" : "Needs attention")
                }
                if plugin.running == true {
                    if plugin.hasHttp == true, let page = ScopedPluginRoute(base: api.baseURL, title: plugin.title, pluginID: plugin.id) {
                        Button { webPage = page } label: { Label("Open plugin", systemImage: "rectangle.on.rectangle") }
                    }
                    Button("Restart", systemImage: "arrow.clockwise") { confirm(.restart) }.disabled(performing)
                    Button("Stop", systemImage: "stop.circle", role: .destructive) { confirm(.stop) }.disabled(performing)
                } else if plugin.configured == false {
                    if embedded {
                        Button("Configure plugin", systemImage: "gear") { panel = .configuration }
                    } else {
                        NavigationLink { NativePluginConfigView(api: api, plugin: plugin, onSaved: load) } label: {
                            Label("Configure plugin", systemImage: "gear")
                        }
                    }
                } else {
                    Button("Start", systemImage: "play.circle") { confirm(.start) }.disabled(performing)
                }
                if performing { ProgressView("Updating plugin") }
                if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
            }
            if !embedded {
                Section("Manage") {
                    NavigationLink { NativePluginConfigView(api: api, plugin: plugin, onSaved: load) } label: {
                        Label("Configuration", systemImage: "gear")
                    }
                    NavigationLink { NativePluginLogView(api: api, plugin: plugin) } label: {
                        Label("Logs", systemImage: "doc.text")
                    }
                }
            }
            Section("About") {
                if let blurb = plugin.blurb, !blurb.isEmpty { Text(blurb) }
                LabeledContent("Identifier", value: plugin.id)
                LabeledContent("Type", value: plugin.hasHttp == true ? "App" : "Background service")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(embedded ? .hidden : .automatic)
        .refreshable { await load() }
    }

    private func confirm(_ action: NativePluginAction) { self.action = action; confirmsAction = true }

    @MainActor private func load() async {
        guard !performing else { return }
        do {
            let updated = try await api.nativePlugin(plugin.id)
            guard !Task.isCancelled, !performing, updated.id == plugin.id else { return }
            plugin = updated
            onUpdate(updated)
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    @MainActor private func perform(_ action: NativePluginAction) async {
        guard !performing else { return }
        performing = true
        defer { performing = false }
        do {
            let updated = try await api.nativePlugin(plugin.id, action: action)
            guard updated.id == plugin.id else { throw TaskManagerAPI.Failure.invalidResponse }
            plugin = updated
            onUpdate(updated)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

/// Opens the same existing native configuration editor from the full-page
/// browser, without discarding web scroll position or creating a new API.
struct NativePluginConfigurationPage: View {
    let api: TaskManagerAPI
    let pluginID: String
    @Environment(\.dismiss) private var dismiss
    @State private var plugin: NativePlugin?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if let plugin {
                    NativePluginConfigView(api: api, plugin: plugin)
                } else if failed {
                    ContentUnavailableView("Couldn’t load plugin configuration", systemImage: "gear.badge.xmark")
                } else {
                    ProgressView("Loading configuration…")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("web-plugin-config-done")
                }
            }
            .task(id: pluginID) {
                do { plugin = try await api.nativePlugin(pluginID) }
                catch { if !Task.isCancelled { failed = true } }
            }
        }
    }
}

private struct NativePluginConfigView: View {
    let api: TaskManagerAPI
    let plugin: NativePlugin
    var embedded = false
    var onSaved: @MainActor () async -> Void = {}
    @State private var config: NativePluginConfig?
    @State private var draft: [String: String] = [:]
    @State private var saving = false
    @State private var confirmsSave = false
    @State private var error: String?
    @State private var notice: String?

    var body: some View {
        Form {
            if let config {
                Section {
                    if config.configFields.isEmpty { Text("No editable fields").foregroundStyle(.secondary) }
                    ForEach(config.configFields) { field in
                        VStack(alignment: .leading, spacing: 4) {
                            if field.sensitive {
                                let stored = config.values[field.key]?.text.isEmpty == false
                                if api.baseURL.scheme == "https" {
                                    Text(field.title)
                                    SecureField(stored ? "Saved · enter replacement" : "Enter value",
                                                text: value(for: field.key))
                                        .textContentType(.password)
                                } else {
                                    LabeledContent(field.title, value: stored ? "Saved" : "Not set")
                                    Text("Connect over HTTPS to edit this field.").font(.caption).foregroundStyle(.secondary)
                                }
                            } else {
                                TextField(field.title + (field.required == true ? " *" : ""), text: value(for: field.key))
                            }
                            if let help = field.description ?? field.help, !help.isEmpty {
                                Text(help).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("Secret values are never shown. Leaving a replacement blank preserves the saved value. Changes may require a restart.")
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView("Loading configuration"); Spacer() }
            }
            if let error { Text(error).foregroundStyle(.secondary) }
            if let notice { Text(notice).foregroundStyle(.secondary) }
            if embedded, config != nil {
                Section {
                    Button("Save configuration", systemImage: "checkmark") { confirmsSave = true }
                        .disabled(changes.isEmpty || saving)
                }
            }
        }
        .modifier(PluginPanelChrome(title: "Configuration", embedded: embedded, rail: .settings))
        .task { if config == nil { await load() } }
        .refreshable { if changes.isEmpty { await load() } }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if !embedded {
                    Button("Save") { confirmsSave = true }.disabled(changes.isEmpty || saving)
                }
            }
        }
        .confirmationDialog("Save changes to \(plugin.title)?", isPresented: $confirmsSave, titleVisibility: .visible) {
            Button("Save configuration") { Task { await save() } }
        }
    }

    private var changes: [String: String] {
        guard let config else { return [:] }
        return config.configFields.reduce(into: [:]) { updates, field in
            guard let value = draft[field.key] else { return }
            if field.sensitive {
                if api.baseURL.scheme == "https", !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { updates[field.key] = value }
            } else if value != config.values[field.key]?.text ?? "" {
                updates[field.key] = value
            }
        }
    }

    private func value(for key: String) -> Binding<String> {
        Binding(get: { draft[key] ?? "" }, set: { draft[key] = $0; notice = nil })
    }

    @MainActor private func load() async {
        do {
            let config = try await api.nativePluginConfig(plugin.id)
            self.config = config
            draft = config.configFields.reduce(into: [:]) { result, field in
                if !field.sensitive { result[field.key] = config.values[field.key]?.text ?? "" }
            }
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    @MainActor private func save() async {
        guard !saving else { return }
        let updates = changes
        guard !updates.isEmpty else { return }
        saving = true
        defer { saving = false }
        do {
            _ = try await api.saveNativePluginConfig(plugin.id, values: updates)
            await load()
            notice = "Saved. Restart the plugin if needed."
            await onSaved()
            for key in updates.keys where config?.configFields.first(where: { $0.key == key })?.sensitive == true {
                draft.removeValue(forKey: key)
            }
        } catch { self.error = error.localizedDescription }
    }
}

private struct NativePluginLogView: View {
    private struct Event: Decodable { let type: String; let text: String? }

    let api: TaskManagerAPI
    let plugin: NativePlugin
    var embedded = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var content: String?
    @State private var error: String?
    @State private var live = false
    @State private var receiving = false

    var body: some View {
        List {
            Section {
                Button(live ? "Stop live updates" : "Start live updates",
                       systemImage: live ? "stop.circle" : "play.circle") {
                    receiving = false
                    error = nil
                    live.toggle()
                }
                .accessibilityIdentifier("plugin-live-logs-toggle")
                if live {
                    Label(receiving ? "Live" : "Connecting…",
                          systemImage: receiving ? "dot.radiowaves.left.and.right" : "ellipsis")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Live updates stop when you leave this view. Only recent output is shown.")
            }
            Section("Recent log") {
                if let content {
                    Text(verbatim: content.isEmpty ? "No log output" : content)
                        .font(.footnote.monospaced()).textSelection(.enabled)
                        .accessibilityIdentifier("plugin-log-output")
                } else if error == nil {
                    HStack { Spacer(); ProgressView("Loading logs"); Spacer() }
                }
                if let error { Text(error).foregroundStyle(.secondary) }
            }
        }
        .modifier(PluginPanelChrome(title: "\(plugin.title) logs", embedded: embedded, rail: .reading))
        .refreshable { if !live { await load() } }
        .task(id: live) {
            if live { await tail() }
            else if content == nil && error == nil { await load() }
        }
        .onChange(of: scenePhase) { if scenePhase != .active { live = false } }
        .onDisappear { live = false }
    }

    @MainActor private func load() async {
        do {
            let snapshot = try await api.nativePluginLogs(plugin.id).content
            guard !Task.isCancelled, !live else { return }
            content = Self.bounded(snapshot)
            error = nil
        } catch {
            if !Task.isCancelled && !live { self.error = error.localizedDescription }
        }
    }

    @MainActor private func tail() async {
        var pending: String?
        var primer = true
        do {
            let lines = try await api.pluginLogLines(plugin.id)
            for try await line in lines {
                guard live, !Task.isCancelled else { return }
                if line.hasPrefix("data:") {
                    // The existing API uses one JSON data field per frame.
                    pending = String(line.dropFirst(5))
                } else if line.isEmpty {
                    guard let payload = pending else { continue }
                    pending = nil
                    guard let event = try? JSONDecoder().decode(Event.self, from: Data(payload.utf8)) else { continue }
                    if event.type == "heartbeat" { receiving = true }
                    if event.type == "log", let text = event.text {
                        // The first SSE message already contains recent output, so replace the REST snapshot.
                        content = Self.bounded((primer ? "" : content ?? "") + text)
                        primer = false
                        receiving = true
                    }
                }
            }
        } catch {
            guard !Task.isCancelled, live else { return }
        }
        guard !Task.isCancelled, live else { return }
        receiving = false
        error = "Live updates stopped. Start them again to reconnect."
        live = false
    }

    private static func bounded(_ text: String) -> String {
        let suffix = text.utf8.suffix(48 * 1024)
        // A byte-range tail can begin inside a Unicode scalar.
        return String(decoding: suffix.drop(while: { $0 & 0xC0 == 0x80 }), as: UTF8.self)
    }
}

private struct PluginPanelChrome: ViewModifier {
    let title: String
    let embedded: Bool
    let rail: WidePageRail

    func body(content: Content) -> some View {
        if embedded { content.scrollContentBackground(.hidden) }
        else { content.widePageRail(rail).navigationTitle(title).navigationBarTitleDisplayMode(.inline) }
    }
}
