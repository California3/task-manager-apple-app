import SwiftUI

struct WorkspaceSystemStatus: Decodable {
    let ts: Double?
    let cpu: CPU?
    let memory: Memory?
    let disk: Usage?
    let sessions: Sessions?
    let tmProcess: ServerProcess?
    let gpus: [GPU]?
    let processes: [ProcessRow]?

    enum CodingKeys: String, CodingKey {
        case ts, cpu, memory, disk, sessions, gpus, processes
        case tmProcess = "tmProcess"
    }

    struct CPU: Decodable {
        let percent: Double?
        let cores: Int?
        let load: Double?
        enum CodingKeys: String, CodingKey {
            case percent
            case cores = "coresLogical", load = "load1m"
        }
    }

    struct Usage: Decodable {
        let percent: Double?
        let used: Double?
        let total: Double?
        let available: Double?
        let free: Double?
        enum CodingKeys: String, CodingKey {
            case percent
            case used = "usedGb", total = "totalGb", available = "availableGb", free = "freeGb"
        }
        var measuredPercent: Double? { total == 0 ? nil : percent }
    }

    struct Memory: Decodable { let virtual: Usage?; let swap: Usage? }
    struct Sessions: Decodable { let total: Int?; let pty: Int?; let sdk: Int? }

    struct ServerProcess: Decodable {
        let memory: Double?
        let threads: Int?
        let descriptors: Int?
        enum CodingKeys: String, CodingKey {
            case memory = "rssInclChildrenGb", threads = "numThreads", descriptors = "openFds"
        }
    }

    struct GPU: Decodable, Identifiable {
        let index: Int
        let name: String
        let utilization: Double?
        let used: Double?
        let total: Double?
        let temperature: Double?
        var id: Int { index }
        enum CodingKeys: String, CodingKey {
            case index, name
            case utilization = "utilPercent", used = "memUsedMb", total = "memTotalMb"
            case temperature = "temperatureC"
        }
    }

    struct ProcessRow: Decodable, Identifiable {
        let pid: Int
        let name: String
        let memory: Double?
        var id: Int { pid }
        enum CodingKeys: String, CodingKey {
            case pid, name
            case memory = "rssMb"
        }
    }
}

extension TaskManagerAPI {
    func workspaceSystemStatus() async throws -> WorkspaceSystemStatus {
        let status: WorkspaceSystemStatus = try await request(["api", "system", "status"])
        guard status.ts != nil || status.cpu != nil || status.memory != nil || status.disk != nil ||
              status.sessions != nil || status.tmProcess != nil || status.gpus != nil || status.processes != nil
        else { throw Failure.invalidResponse }
        return status
    }
}

struct NativeSystemStatusView: View {
    let api: TaskManagerAPI
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @State private var status: WorkspaceSystemStatus?
    @State private var failed = false
    @State private var loading = false

    var body: some View {
        Group {
            if let status {
                List {
                    Section {
                        if failed {
                            Label("Couldn’t refresh. Showing the last snapshot.", systemImage: "exclamationmark.circle")
                                .font(.subheadline)
                        }
                        if let ts = status.ts, ts > 0 {
                            LabeledContent("Updated") {
                                Text(Date(timeIntervalSince1970: ts), format: .dateTime.hour().minute().second())
                            }
                        }
                    } header: {
                        Text("Connected server")
                    }
                    Section("Resources") {
                        meter("CPU", value: status.cpu?.percent,
                              note: status.cpu?.cores.map { "\($0) logical cores" },
                              id: "system-cpu")
                        meter("Memory", value: status.memory?.virtual?.measuredPercent,
                              note: capacity(status.memory?.virtual), id: "system-memory")
                        meter("Workspace disk", value: status.disk?.measuredPercent,
                              note: capacity(status.disk), id: "system-disk")
                        if let swap = status.memory?.swap, let total = swap.total, total > 0 {
                            meter("Swap", value: swap.measuredPercent,
                                  note: capacity(swap), id: "system-swap")
                        }
                    }
                    if let gpus = status.gpus, !gpus.isEmpty {
                        Section("GPUs") {
                            ForEach(gpus) { gpu in
                                meter(gpu.name, value: gpu.utilization, note: gpuNote(gpu),
                                      id: "system-gpu-\(gpu.index)")
                            }
                        }
                    }
                    if status.tmProcess != nil || status.sessions != nil {
                        Section("Task Manager") {
                            if let process = status.tmProcess {
                                LabeledContent("Memory including child processes", value: amount(process.memory, "GB"))
                                LabeledContent("Threads", value: process.threads.map(String.init) ?? "—")
                                LabeledContent("Open file descriptors", value: process.descriptors.map(String.init) ?? "—")
                            }
                            if let sessions = status.sessions {
                                LabeledContent("Sessions", value: sessions.total.map(String.init) ?? "—")
                            }
                        }
                    }
                    if let processes = status.processes, !processes.isEmpty {
                        Section("Processes by memory") {
                            ForEach(processes) { process in
                                LabeledContent {
                                    Text(amount(process.memory, "MiB"))
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: process.name)
                                        Text("PID \(process.pid.formatted(.number.grouping(.never)))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .refreshable { await reload() }
            } else if failed {
                ContentUnavailableView {
                    Label("Couldn’t load system status", systemImage: "chart.bar.xaxis")
                } actions: {
                    Button("Try Again") { Task { await reload() } }
                }
            } else {
                ProgressView("Loading system status")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(WorkspacePaneSurface(palette.grouped).ignoresSafeArea(.container))
        .navigationTitle("System Status")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await reload() } }
                    .disabled(loading).accessibilityIdentifier("system-status-refresh")
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await reload()
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }

    private func meter(_ name: String, value raw: Double?, note: String?, id: String) -> some View {
        let value = raw.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil }
        return VStack(alignment: .leading, spacing: 7) {
            LabeledContent(name, value: value.map {
                ($0 / 100).formatted(.percent.precision(.fractionLength(0...1)))
            } ?? "Unavailable")
            if let value {
                ProgressView(value: value, total: 100)
                    .tint(value >= 90 ? .red : value >= 75 ? .orange : .blue)
                    .accessibilityHidden(true)
            }
            if let note {
                Text(verbatim: note).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func amount(_ value: Double?, _ unit: String) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(0...1))) + " " + unit
    }

    private func capacity(_ usage: WorkspaceSystemStatus.Usage?) -> String? {
        guard let usage, let total = usage.total, total > 0 else { return nil }
        return "\(amount(usage.used, "GB")) used of \(amount(total, "GB"))"
    }

    private func gpuNote(_ gpu: WorkspaceSystemStatus.GPU) -> String? {
        var parts: [String] = []
        if let total = gpu.total, total > 0 {
            parts.append("VRAM \(amount(gpu.used, "MiB")) / \(amount(total, "MiB"))")
        }
        if let temp = gpu.temperature { parts.append(amount(temp, "°C")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @MainActor private func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let next = try await api.workspaceSystemStatus()
            guard !Task.isCancelled else { return }
            status = next
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}
