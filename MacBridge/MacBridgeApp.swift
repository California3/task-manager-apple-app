import SwiftUI
import ServiceManagement
import CloudKit
import CryptoKit
import OSLog

@main
struct MacBridgeMain {
    @MainActor
    static func main() async {
        #if DEBUG
        let isProductionFixture = CommandLine.arguments.contains("--synthetic-cloudkit-validation-production")
        if isProductionFixture || CommandLine.arguments.contains("--synthetic-cloudkit-validation") {
            do {
                let result = try await BridgeCloudSelfTest.run(environment: isProductionFixture ? "Production" : "Development")
                print(result)
                Foundation.exit(result.hasSuffix("passed.") ? 0 : 1)
            } catch {
                print("Synthetic CloudKit validation failed: \(error)")
                Foundation.exit(1)
            }
        }
        #endif
        MacBridgeApp.main()
    }
}

struct MacBridgeApp: App {
    @State private var host = BridgeHost()
    var body: some Scene {
        WindowGroup("Task Manager Bridge", id: "servers") {
            BridgeServersView(host: host).frame(minWidth: 570, minHeight: 430)
        }
        Window("Bridge Logs", id: "logs") {
            BridgeDiagnosticsView(host: host)
                .frame(minWidth: 760, minHeight: 440)
        }
        .defaultSize(width: 980, height: 580)
        MenuBarExtra("Task Manager Bridge", systemImage: "icloud.and.arrow.up") {
            Text(host.summary)
            BridgeMenuLink()
            Divider()
            Button("Quit Bridge") { NSApplication.shared.terminate(nil) }
        }
    }
}

private struct BridgeMenuLink: View {
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Button("Servers…") { openWindow(id: "servers") }
        Button("Logs…") { openWindow(id: "logs") }
    }
}

private enum BridgeLogLevel: String, CaseIterable, Identifiable {
    case info = "Info", warning = "Warning", error = "Error"
    var id: Self { self }
    var icon: String {
        switch self {
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        }
    }
    var color: Color {
        switch self {
        case .info: .secondary
        case .warning: .orange
        case .error: .red
        }
    }
}

private struct BridgeLogEntry: Identifiable {
    let id = UUID()
    let date = Date()
    let level: BridgeLogLevel
    let server: UUID?
    let category: String
    let message: String
    var serverLabel: String { server.map { "Server " + $0.uuidString.prefix(8) } ?? "Bridge" }
    var line: String {
        "\(date.ISO8601Format(.iso8601.time(includingFractionalSeconds: true).dateTimeSeparator(.space)))  [\(level.rawValue)]  \(serverLabel) · \(category)  \(message)"
    }
}

/// Local-only diagnostics. All messages originate from fixed operation names,
/// counts and sanitized error codes; never log API bodies, URLs or credentials.
@MainActor @Observable
private final class BridgeDiagnosticLog {
    private(set) var entries: [BridgeLogEntry] = []
    private let logger = Logger(subsystem: "com.california3.taskmanager.bridge", category: "Diagnostics")
    static let capacity = 1000

    func add(_ level: BridgeLogLevel = .info, server: UUID? = nil, category: String, _ message: String) {
        if level != .info, let previous = entries.first(where: {
            $0.level == level && $0.server == server && $0.category == category && $0.message == message
        }), Date().timeIntervalSince(previous.date) < 15 { return }
        let entry = BridgeLogEntry(level: level, server: server, category: category, message: message)
        entries.insert(entry, at: 0)
        if entries.count > Self.capacity { entries.removeLast(entries.count - Self.capacity) }
        switch level {
        case .info: logger.info("\(entry.line, privacy: .public)")
        case .warning: logger.warning("\(entry.line, privacy: .public)")
        case .error: logger.error("\(entry.line, privacy: .public)")
        }
    }
    func clear() { entries.removeAll() }

    static func elapsed(_ started: Date) -> String {
        String(format: "%.0f ms", max(0, Date().timeIntervalSince(started) * 1000))
    }
    static func size(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }
    static func reason(_ error: Error) -> String {
        if let cloud = error as? CKError {
            let retry = cloud.retryAfterSeconds.map { ", retry after \(Int($0))s" } ?? ""
            return "CloudKit \(cloud.code) (#\(cloud.code.rawValue))" + retry
        }
        if let url = error as? URLError { return "Network error \(url.code.rawValue)" }
        if let bridge = error as? BridgeCloudError { return bridge.localizedDescription }
        if let failure = error as? TaskManagerAPI.Failure {
            switch failure {
            case .http(let status): return "HTTP \(status)"
            case .messageForkRejected: return "Server rejected fork"
            default: return failure.errorDescription ?? "Server request failed"
            }
        }
        if error is CancellationError { return "Cancelled" }
        return "Operation failed (\(String(describing: type(of: error))))"
    }
}

private struct BridgeDiagnosticsView: View {
    let host: BridgeHost
    @State private var level: BridgeLogLevel? = nil
    @State private var server: UUID? = nil
    @State private var search = ""
    @State private var frozen: [BridgeLogEntry]? = nil
    private var entries: [BridgeLogEntry] { frozen ?? host.diagnostics.entries }
    private var filtered: [BridgeLogEntry] {
        entries.filter {
            (level == nil || $0.level == level) && (server == nil || $0.server == server) &&
            (search.isEmpty || $0.line.localizedCaseInsensitiveContains(search))
        }
    }
    private var servers: [UUID] {
        Set(entries.compactMap(\.server) + host.profiles.profiles.map(\.resolvedServerUUID))
            .sorted { $0.uuidString < $1.uuidString }
    }
    private func name(_ id: UUID) -> String {
        let alias = "Server " + id.uuidString.prefix(8)
        guard let profile = host.profiles.profiles.first(where: { $0.resolvedServerUUID == id }),
              let url = URLComponents(string: profile.address), let hostname = url.host else { return alias }
        return hostname + (url.port.map { ":\($0)" } ?? "") + " · " + alias
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 15) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(frozen == nil ? "Live diagnostics" : "Display paused",
                          systemImage: frozen == nil ? "waveform.path" : "pause.circle")
                        .font(.headline)
                    Text("Cache, iCloud, requests and connectivity")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(frozen == nil ? "Pause Display" : "Resume Display",
                       systemImage: frozen == nil ? "pause" : "play") {
                    if frozen == nil { frozen = host.diagnostics.entries } else { frozen = nil }
                }
                Button("Copy Logs", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(filtered.reversed().map(\.line).joined(separator: "\n"), forType: .string)
                }.disabled(filtered.isEmpty)
                Button("Clear", systemImage: "trash") {
                    host.diagnostics.clear(); frozen = nil
                }.disabled(host.diagnostics.entries.isEmpty)
            }.padding(14)
            Divider()
            HStack(spacing: 12) {
                Picker("Level", selection: $level) {
                    Text("All").tag(nil as BridgeLogLevel?)
                    ForEach(BridgeLogLevel.allCases) { item in Text(item.rawValue).tag(Optional(item)) }
                }.pickerStyle(.segmented).frame(maxWidth: 300)
                Picker("Server", selection: $server) {
                    Text("All servers").tag(nil as UUID?)
                    ForEach(servers, id: \.self) { id in Text(name(id)).tag(Optional(id)) }
                }.frame(maxWidth: 300)
                Spacer()
                TextField("Filter logs", text: $search)
                    .textFieldStyle(.roundedBorder).frame(minWidth: 110, maxWidth: 190)
            }.padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            Table(filtered) {
                TableColumn("Time") { entry in Text(entry.date, format: .dateTime.hour().minute().second()).monospacedDigit() }
                    .width(min: 88, ideal: 95, max: 115)
                TableColumn("Level") { entry in
                    Label(entry.level.rawValue, systemImage: entry.level.icon).foregroundStyle(entry.level.color)
                }.width(min: 68, ideal: 85, max: 105)
                TableColumn("Server") { entry in Text(entry.serverLabel).font(.caption.monospaced()) }
                    .width(min: 112, ideal: 135, max: 150)
                TableColumn("Category", value: \.category).width(min: 70, ideal: 90, max: 130)
                TableColumn("Event") { entry in
                    Text(entry.message).lineLimit(2).help(entry.message)
                }.width(min: 240, ideal: 480)
            }
            .overlay { if filtered.isEmpty { ContentUnavailableView("No matching logs", systemImage: "list.bullet.rectangle") } }
            Divider()
            HStack {
                Text("\(filtered.count) shown · \(entries.count) of \(BridgeDiagnosticLog.capacity) recent events")
                Spacer()
                Text("Local only · No message content or credentials")
            }.font(.caption).foregroundStyle(.secondary).padding(10)
        }
    }
}

@MainActor
@Observable
final class BridgeHost {
    let profiles = ServerProfileSync()
    let tailnet = EmbeddedTailnetController()
    fileprivate let diagnostics = BridgeDiagnosticLog()
    private let defaults = UserDefaults.standard
    private let device: UUID
    private var enabled: [String: String]
    private var policies: [String: BridgeRetention]
    private(set) var globalRetention: BridgeRetention
    private(set) var usage: [String: BridgeCloudStore.Usage] = [:]
    private var clients: [String: TaskManagerAPI] = [:]
    private var clientCredentials: [String: CloudServerCredentialSet] = [:]
    private var lastRecovery: Date?
    private var lastTransferLog = Date.distantPast
    private var retryAfter = Date.distantPast
    private var published: [String: BridgeAvailability] = [:]
    private var store: BridgeCloudStore?
    private var key: SymmetricKey?
    private var cloudIdentity: String?
    private var loop: Task<Void, Never>?
    private var requestJobs: [UUID: Task<Void, Never>] = [:]
    private var activeClaims: [UUID: UUID] = [:]
    private var purging: Set<UUID> = []
    private var schedule = BridgeHostSchedule()
    private var maintenance: Task<Void, Never>?
    private var availabilitySweep: Task<Void, Never>?
    private var activeJobs: [UUID: Task<Void, Never>] = [:]
    private var wikiJobs: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    private var activeHostSchedule = BridgeHostSchedule()
    private var activeSessionSchedules: [UUID: BridgeActiveFeedSchedule] = [:]
    private var recentlyViewed: [UUID: [String: Date]] = [:]
    private var runningRosters: [UUID: BridgeReadCachePolicy.ActiveRoster] = [:]
    private var activeLoadBudgets: [UUID: BridgeActiveLoadBudget] = [:]
    // All speculative reads (roster, sessions, list warm-up) share one route budget.
    // Queued interactive operations bypass this gate.
    private var speculativeInFlight: [UUID: Int] = [:]
    private var layeredPublished: [UUID: [Data: (digest: Data, at: Date, proof: Data)]] = [:]
    private var legacyRoster: [UUID: BridgeReadSnapshot.Entry] = [:]
    private var listFetched: [UUID: [BridgeReadResource: BridgeRetrySchedule]] = [:]
    private var activePublished: [UUID: (route: BridgeRouteIdentity, signature: Data, at: Date)] = [:]


    private var observer: NSObjectProtocol?
    private(set) var statuses: [String: String] = [:]
    private(set) var lastSweep: Date?
    private(set) var lastPurgedCount = 0
    private(set) var summary = "Bridge paused"
    var error: String?
    let supported: Set<BridgeOperation> = Set(BridgeOperation.allCases)

    init() {
        if let value = defaults.string(forKey: "bridge.device.v1"), let uuid = UUID(uuidString: value) {
            device = uuid
        } else {
            let uuid = UUID()
            device = uuid
            defaults.set(uuid.uuidString, forKey: "bridge.device.v1")
        }
        enabled = defaults.dictionary(forKey: "bridge.enabled.v1") as? [String: String] ?? [:]
        policies = (try? JSONDecoder().decode([String: BridgeRetention].self,
                      from: defaults.data(forKey: "bridge.retention.v1") ?? Data())) ?? [:]
        globalRetention = (try? JSONDecoder().decode(BridgeRetention.self,
                           from: defaults.data(forKey: "bridge.globalRetention.v1") ?? Data())) ?? .init()
        observer = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                      object: nil, queue: .main) { [weak self] notification in
            Task { @MainActor in self?.profiles.observed(notification) }
        }
        profiles.refresh()
        diagnostics.add(category: "Lifecycle", "Bridge started; diagnostics are local only")
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    func isEnabled(_ profile: CloudServerProfile) -> Bool {
        CloudServerProfile.permitsHostGrant(profile, current: profiles.profiles, grants: enabled,
            currentAccount: profiles.bridgeAccountIdentity,
            grantAccount: defaults.string(forKey: "bridge.grantAccount.v1"))
    }
    func retention(_ profile: CloudServerProfile) -> BridgeRetention {
        policies[profile.resolvedServerUUID.uuidString] ?? globalRetention
    }
    func hasCustomRetention(_ profile: CloudServerProfile) -> Bool {
        policies[profile.resolvedServerUUID.uuidString] != nil
    }
    func setCustomRetention(_ enabled: Bool, for profile: CloudServerProfile) {
        policies[profile.resolvedServerUUID.uuidString] = enabled ? globalRetention : nil
        defaults.set(try? JSONEncoder().encode(policies), forKey: "bridge.retention.v1")
    }
    func updateGlobalRetention(_ policy: BridgeRetention) {
        globalRetention = policy
        defaults.set(try? JSONEncoder().encode(policy), forKey: "bridge.globalRetention.v1")
    }
    func isClearing(_ profile: CloudServerProfile) -> Bool { purging.contains(profile.resolvedServerUUID) }
    func clearCompleted(for profile: CloudServerProfile) async {
        let id = profile.resolvedServerUUID
        guard isEnabled(profile), let identity = profiles.bridgeAccountIdentity, let store else {
            error = "Bridge iCloud sync is not ready. Try again shortly."
            return
        }
        guard purging.insert(id).inserted else { return }
        defer { purging.remove(id) }
        // Cache management is independent of server connectivity. This local
        // route identity authorizes only acknowledged private CloudKit data.
        let availability = BridgeAvailability(route: profile.bridgeIdentity, bridgeID: device,
            enabled: false, lastSeen: Date(), supported: [])
        do {
            // Remove the replace-in-place warm list as well as historical
            // acknowledged receipts. A future scheduled sync may repopulate it.
            if var current = published[id.uuidString], current.route == profile.bridgeIdentity {
                current.sealedReadSnapshot = nil
                try await store.publish(current)
                published[id.uuidString] = current
            }
            try await store.clearActive(route: profile.bridgeIdentity, bridgeID: device)
            activePublished[id] = nil
            wikiJobs[id]?.task.cancel(); wikiJobs[id] = nil
            layeredPublished[id] = nil; listFetched[id] = nil; legacyRoster[id] = nil
            var total = 0
            for _ in 0..<10 {
                guard isEnabled(profile), profiles.bridgeAccountIdentity == identity else { return }
                let count = try await store.purge(availability, retention: retention(profile), clearAcknowledged: true)
                total += count
                if count < 100 { break }
            }
            guard isEnabled(profile), profiles.bridgeAccountIdentity == identity else { return }
            lastPurgedCount = total
            let current = try await store.usage(availability)
            if isEnabled(profile), profiles.bridgeAccountIdentity == identity { usage[id.uuidString] = current }
            if total == 1000 { error = "Cleared 1,000 completed records. Run Clear again if more remain." }
            // A single route's manual clear must not reset the global sweep.
        } catch { self.error = "Could not clear completed Bridge records. Original server data was not modified." }
    }
    func updateRetention(_ policy: BridgeRetention, for profile: CloudServerProfile) {
        policies[profile.resolvedServerUUID.uuidString] = policy
        defaults.set(try? JSONEncoder().encode(policies), forKey: "bridge.retention.v1")
    }
    func setEnabled(_ value: Bool, for profile: CloudServerProfile) {
        let id = profile.resolvedServerUUID.uuidString
        if value {
            guard let identity = profiles.bridgeAccountIdentity,
                  profiles.profiles.contains(where: { $0.bridgeIdentity == profile.bridgeIdentity }) else { return }
            if defaults.string(forKey: "bridge.grantAccount.v1") != identity {
                enabled.removeAll()
                defaults.set(identity, forKey: "bridge.grantAccount.v1")
            }
            enabled[id] = profile.credentialScope
        } else {
            enabled[id] = nil; clients[id] = nil; clientCredentials[id] = nil; statuses[id] = nil
            requestJobs[profile.resolvedServerUUID]?.cancel()
            activeJobs[profile.resolvedServerUUID]?.cancel()
            wikiJobs[profile.resolvedServerUUID]?.task.cancel(); wikiJobs[profile.resolvedServerUUID] = nil
            recentlyViewed[profile.resolvedServerUUID] = nil
            runningRosters[profile.resolvedServerUUID] = nil; activeLoadBudgets[profile.resolvedServerUUID] = nil
            activeSessionSchedules[profile.resolvedServerUUID] = nil
            layeredPublished[profile.resolvedServerUUID] = nil; listFetched[profile.resolvedServerUUID] = nil; legacyRoster[profile.resolvedServerUUID] = nil
        }
        defaults.set(enabled, forKey: "bridge.enabled.v1")
        diagnostics.add(server: profile.resolvedServerUUID, category: "Lifecycle", value ? "Bridge enabled" : "Bridge disabled")
    }

    func checkAndSave(_ profile: CloudServerProfile, credentials: CloudServerCredentialSet) async throws {
        guard let identity = profiles.bridgeAccountIdentity else { throw BridgeCloudError.invalidRecord }
        let checked = try await connect(profile, credentials: credentials)
        try await checked.checkConnection()
        guard profiles.bridgeAccountIdentity == identity else { throw BridgeCloudError.invalidRecord }
        profiles.publish(profile, credentials: credentials)
        guard profiles.profiles.contains(where: { $0.credentialScope == profile.credentialScope }),
              profiles.credentialMessage == nil else { throw BridgeCloudError.invalidRecord }
    }

    func connect(_ profile: CloudServerProfile, credentials: CloudServerCredentialSet) async throws -> TaskManagerAPI {
        let url = try TaskManagerAPI.serverURL(profile.address)
        return try await PinnedServerClientSelection.make(route: profile.route) {
            TaskManagerAPI(baseURL: url, token: credentials.token)
        } tailscale: {
            try await self.tailnet.client(for: url, token: credentials.token)
        } proxy: {
            guard let settings = profile.proxy else { throw ServerRouteError.invalidProxy }
            return TaskManagerAPI(baseURL: url, token: credentials.token,
                appScopedProxy: try settings.tunnel(route: profile.route, password: credentials.proxyPassword))
        } executorLock: {
            try await TaskManagerAPI.executorLocked(baseURL: url, password: credentials.executorPassword,
                gatewayToken: credentials.gatewayToken, targetToken: credentials.token)
        }
    }

    private func tick() async {
        profiles.refresh()
        guard let identity = profiles.bridgeAccountIdentity else {
            // A new iCloud account must never inherit another account's
            // local Enable Bridge grants, even for equal address hashes.
            if !profiles.enabled {
                enabled.removeAll()
                defaults.removeObject(forKey: "bridge.enabled.v1")
                defaults.removeObject(forKey: "bridge.grantAccount.v1")
            }
            requestJobs.values.forEach { $0.cancel() }; maintenance?.cancel(); availabilitySweep?.cancel()
            activeJobs.values.forEach { $0.cancel() }
            wikiJobs.values.forEach { $0.task.cancel() }; wikiJobs.removeAll()
            recentlyViewed.removeAll(); runningRosters.removeAll(); activeSessionSchedules.removeAll(); activeLoadBudgets.removeAll(); activePublished.removeAll(); layeredPublished.removeAll(); listFetched.removeAll(); legacyRoster.removeAll()
            activeSessionSchedules.removeAll(); activeHostSchedule = BridgeHostSchedule()
            clients.removeAll(); clientCredentials.removeAll(); published.removeAll()
            key = nil; store = nil; cloudIdentity = nil
            let next = profiles.enabled ? "iCloud Sync unavailable" : "iCloud Sync is off"
            if summary != next { diagnostics.add(.warning, category: "Connectivity", next) }
            summary = next
            return
        }
        if defaults.string(forKey: "bridge.grantAccount.v1") != identity {
            enabled.removeAll()
            defaults.removeObject(forKey: "bridge.enabled.v1")
        }
        if cloudIdentity != identity {
            requestJobs.values.forEach { $0.cancel() }; maintenance?.cancel(); availabilitySweep?.cancel()
            activeJobs.values.forEach { $0.cancel() }
            wikiJobs.values.forEach { $0.task.cancel() }; wikiJobs.removeAll()
            recentlyViewed.removeAll(); runningRosters.removeAll(); activeSessionSchedules.removeAll(); activeLoadBudgets.removeAll(); activePublished.removeAll(); layeredPublished.removeAll(); listFetched.removeAll(); legacyRoster.removeAll()
            activeSessionSchedules.removeAll(); activeHostSchedule = BridgeHostSchedule()
            lastRecovery = nil; lastSweep = nil; schedule = BridgeHostSchedule()
            clients.removeAll(); clientCredentials.removeAll(); published.removeAll()
            key = nil; store = nil; cloudIdentity = identity
        }
        guard Date() >= retryAfter else { return }
        let selected = profiles.profiles.filter(isEnabled)
        if selected.contains(where: { $0.route == .tailscale }), tailnet.phase == .disconnected {
            tailnet.connect()
        }
        if selected.isEmpty && published.isEmpty { summary = "No servers enabled"; return }
        do {
            if store == nil {
                let container = CKContainer(identifier: BridgeCloudStore.proposedContainer)
                guard try await container.accountStatus() == .available else {
                    summary = "Sign in to iCloud"; return
                }
                let cloud = BridgeCloudStore(container: container)
                try await cloud.prepare()
                guard profiles.bridgeAccountIdentity == identity else { return }
                let hostKey = try BridgeSharedKeychain.createHostKey(device)
                store = cloud
                key = hostKey
                diagnostics.add(category: "Connectivity", "Private CloudKit connected")
            }
            guard let store, let key else { throw BridgeCloudError.invalidKey }
            let selectedIDs = Set(selected.map { $0.resolvedServerUUID.uuidString })
            for id in published.keys.filter({ !selectedIDs.contains($0) }) {
                guard let old = published[id] else { continue }
                try await store.publish(.init(route: old.route, bridgeID: device, enabled: false,
                                               lastSeen: Date(), supported: []))
                try? await store.clearActive(route: old.route, bridgeID: device)
                if let uuid = UUID(uuidString: id) {
                    activePublished[uuid] = nil; activeSessionSchedules[uuid] = nil
                    runningRosters[uuid] = nil; activeLoadBudgets[uuid] = nil; recentlyViewed[uuid] = nil
                    wikiJobs[uuid]?.task.cancel(); wikiJobs[uuid] = nil
                    layeredPublished[uuid] = nil; listFetched[uuid] = nil; legacyRoster[uuid] = nil
                }
                published[id] = nil
                clients[id] = nil
                clientCredentials[id] = nil
            }
            // Keep health probing out of the request scheduler as well. The
            // current batch may take a network timeout, but a previously
            // verified reachable server can still handle its own queue.
            if availabilitySweep == nil {
                availabilitySweep = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.availabilitySweep = nil }
                    for offset in stride(from: 0, to: selected.count, by: 4) {
                        guard !Task.isCancelled, self.profiles.bridgeAccountIdentity == identity else { return }
                        let batch = selected[offset..<min(selected.count, offset + 4)]
                        await withTaskGroup(of: Void.self) { group in
                            for profile in batch {
                                group.addTask { @MainActor in
                                    await self.refreshAvailability(profile, identity: identity, store: store)
                                }
                            }
                        }
                    }
                }
            }
            // Health publication and the next polling tick must not wait for
            // a slow file or server. One job per route, four jobs globally.
            let ready = Dictionary(selected.filter { profile in
                let id = profile.resolvedServerUUID.uuidString
                return isEnabled(profile) && published[id]?.route == profile.bridgeIdentity &&
                    published[id]?.available(at: Date(), for: .health) == true && clients[id] != nil
            }.map { ($0.resolvedServerUUID, $0) }, uniquingKeysWith: { first, _ in first })
            for id in schedule.take(ready: Array(ready.keys), active: Set(requestJobs.keys)) {
                guard let profile = ready[id] else { continue }
                requestJobs[id] = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.requestJobs[id] = nil }
                    await self.processQueue(profile, identity: identity, store: store, key: key)
                }
            }
            // Independent, bounded active-feed work does not delay queued
            // writes or the ordinary roster/heartbeat loop.
            let eligibleActive = ready.keys.filter { id in
                !purging.contains(id)
            }
            for id in activeHostSchedule.take(ready: Array(eligibleActive), active: Set(activeJobs.keys), maximum: 2) {
                guard let profile = ready[id] else { continue }
                activeJobs[id] = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.activeJobs[id] = nil }
                    await self.refreshActive(profile, identity: identity, store: store, key: key)
                }
            }
            if maintenance == nil, (lastRecovery.map({ Date().timeIntervalSince($0) > 60 }) ?? true) ||
                (lastSweep.map({ Date().timeIntervalSince($0) > 3600 }) ?? true) {
                maintenance = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer { self.maintenance = nil }
                    await self.maintain(selected, identity: identity, store: store, key: key)
                }
            }
            summary = "\(published.values.filter { $0.available(at: Date(), for: .health) }.count) servers available"
            if Date().timeIntervalSince(lastTransferLog) >= 60 {
                lastTransferLog = Date()
                let stats = await store.layeredTransferStats()
                diagnostics.add(category: "iCloud transfer", "All routes since CloudKit connection: \(BridgeDiagnosticLog.size(stats.bytesSaved)) encrypted saved · \(BridgeDiagnosticLog.size(stats.bytesRead)) read · \(stats.chunksSaved) chunks saved · \(stats.chunksReused) reused · \(stats.manifestsSaved) manifests saved (metadata excluded)")
            }
        } catch {
            summary = "Bridge sync unavailable"
            diagnostics.add(.error, category: "CloudKit", BridgeDiagnosticLog.reason(error))
            let delay = (error as? CKError)?.retryAfterSeconds ?? 15
            retryAfter = Date().addingTimeInterval(min(300, max(15, delay)))
        }
    }

    private func handleCloudFailure(_ error: Error, server: UUID? = nil, category: String = "CloudKit") {
        if !(error is CancellationError) {
            diagnostics.add(.error, server: server, category: category, BridgeDiagnosticLog.reason(error))
        }
        if let delay = (error as? CKError)?.retryAfterSeconds {
            retryAfter = max(retryAfter, Date().addingTimeInterval(min(300, max(15, delay))))
        }
    }

    private func processQueue(_ profile: CloudServerProfile, identity: String, store: BridgeCloudStore,
                              key: SymmetricKey) async {
        let id = profile.resolvedServerUUID.uuidString
        guard !Task.isCancelled, isEnabled(profile), profiles.bridgeAccountIdentity == identity else { return }
        do {
            let pollStarted = Date()
            let candidates = try await store.queued(for: device, route: profile.bridgeIdentity, limit: 4)
            if !candidates.isEmpty { diagnostics.add(server: profile.resolvedServerUUID, category: "Queue", "Ready: \(candidates.count) requests · poll \(BridgeDiagnosticLog.elapsed(pollStarted))") }
            for queued in candidates {
                guard !Task.isCancelled, isEnabled(profile), profiles.bridgeAccountIdentity == identity,
                      let availability = published[id], availability.route == queued.route,
                      let client = clients[id], let credentials = clientCredentials[id],
                      profiles.credentials(for: profile) == credentials else { return }
                let authorized: @MainActor @Sendable () -> Bool = {
                    !Task.isCancelled && self.isEnabled(profile) && self.profiles.bridgeAccountIdentity == identity &&
                    self.profiles.credentials(for: profile) == credentials
                }
                let started = Date()
                let request: BridgeRequestEnvelope
                do { request = try await store.claim(queued.id, availability: availability, key: key) }
                catch { handleCloudFailure(error, server: profile.resolvedServerUUID, category: "Request claim"); continue }
                activeClaims[profile.resolvedServerUUID] = request.requestID
                defer { activeClaims[profile.resolvedServerUUID] = nil }
                // A claimed but not dispatched operation can safely be marked
                // failed if this is still the original iCloud account.
                guard authorized() else {
                    if profiles.bridgeAccountIdentity == identity {
                        try await store.complete(.init(requestID: request.requestID, route: request.route,
                            bridgeID: request.bridgeID, state: .failed, httpStatus: nil, response: nil, completed: Date()), key: key)
                    }
                    return
                }
                if let read = request.payload.nativeRead, read.resource == .messages,
                   let session = BridgeReadCachePolicy.activeSession(request.operation, request.payload) {
                    // Only explicit latest-history requests count as a mobile
                    // viewing hint; roster previews and historical pages do not.
                    recentlyViewed[profile.resolvedServerUUID, default: [:]][session] = Date()
                }
                if request.operation == .sendMessage, let session = request.payload.sessionID {
                    recentlyViewed[profile.resolvedServerUUID, default: [:]][session] = Date()
                }
                let resource = request.payload.nativeRead?.resource.rawValue ?? request.payload.nativeMutation?.resource.rawValue
                let operation = request.operation.rawValue + (resource.map { " · " + $0 } ?? "")
                if request.operation == .downloadFile {
                    let state = try await BridgeFileRunner.execute(request, localRoute: profile.bridgeIdentity,
                        client: client, store: store, key: key, authorized: authorized)
                    diagnostics.add(state == .succeeded ? .info : .warning, server: profile.resolvedServerUUID,
                        category: "Request", "\(operation): \(state.rawValue) · \(BridgeDiagnosticLog.elapsed(started))")
                } else {
                    let reply = await BridgeAPIRunner.execute(request, localRoute: profile.bridgeIdentity, client: client)
                    guard authorized() else { return }
                    let recorded = try await BridgeAPIRunner.complete(reply, request: request, store: store, key: key, authorized: authorized)
                    let http = recorded.httpStatus.map { " · HTTP \($0)" } ?? ""
                    let size = recorded.attachment.map { " · encrypted large read \(BridgeDiagnosticLog.size($0.bytes))" } ?? ""
                    diagnostics.add(recorded.state == .succeeded ? .info : .warning, server: profile.resolvedServerUUID,
                        category: "Request", "\(operation): \(recorded.state.rawValue)\(http)\(size) · \(BridgeDiagnosticLog.elapsed(started))")
                }
            }
        } catch { handleCloudFailure(error, server: profile.resolvedServerUUID, category: "Request") }
    }

    private func maintain(_ selected: [CloudServerProfile], identity: String,
                          store: BridgeCloudStore, key: SymmetricKey) async {
        func localRoute(_ profile: CloudServerProfile) -> BridgeAvailability {
            .init(route: profile.bridgeIdentity, bridgeID: device, enabled: false, lastSeen: Date(), supported: [])
        }
        do {
            if lastRecovery.map({ Date().timeIntervalSince($0) > 60 }) ?? true {
                for profile in selected {
                    guard !Task.isCancelled, profiles.bridgeAccountIdentity == identity else { return }
                    guard isEnabled(profile) else { continue }
                    // Exclude only the current claim, not its whole route:
                    // another expired request must still be processed.
                    try await store.expireAndRecover(localRoute(profile), key: key,
                        excludingClaim: activeClaims[profile.resolvedServerUUID])
                }
                lastRecovery = Date()
            }
            if lastSweep.map({ Date().timeIntervalSince($0) > 3600 }) ?? true {
                var count = 0
                for profile in selected {
                    guard !Task.isCancelled, profiles.bridgeAccountIdentity == identity else { return }
                    let id = profile.resolvedServerUUID
                    guard isEnabled(profile), purging.insert(id).inserted else { continue }
                    defer { purging.remove(id) }
                    let availability = localRoute(profile)
                    count += try await store.purge(availability, retention: retention(profile))
                    let current = try? await store.usage(availability)
                    guard !Task.isCancelled, profiles.bridgeAccountIdentity == identity else { return }
                    if isEnabled(profile) { usage[profile.resolvedServerUUID.uuidString] = current }
                }
                lastSweep = Date(); lastPurgedCount = count
                diagnostics.add(category: "Retention", "Scheduled cleanup removed \(count) completed records")
            }
        } catch { handleCloudFailure(error) }
    }

    private func publishLayered(_ values: [(BridgeNativeRead, BridgeReadSnapshot.Entry)], route: BridgeRouteIdentity,
                                material: Data, store: BridgeCloudStore, key: SymmetricKey) async throws {
        let id = route.serverID
        let proof = BridgeReadSnapshot.proof(material, key: key)
        let now = Date()
        guard !values.isEmpty else { return }
        let contentChanged = values.filter { _, entry in
            let previous = layeredPublished[id]?[entry.key]
            return previous?.proof != proof || previous?.digest != Data(SHA256.hash(data: entry.data))
        }.count
        let changed = values.filter { read, entry in
            let digest = Data(SHA256.hash(data: entry.data))
            guard let previous = layeredPublished[id]?[entry.key], previous.proof == proof,
                  previous.digest == digest else { return true }
            // Unchanged data does not need to be transferred every poll.
            return now.timeIntervalSince(previous.at) >= BridgeReadCachePolicy.snapshotAge(read) / 2
        }
        let kind = Set(values.map { $0.0.resource.rawValue }).sorted().joined(separator: ", ")
        guard !changed.isEmpty else {
            diagnostics.add(server: id, category: "Cache", "\(kind): \(values.count) refreshed, unchanged; no iCloud upload")
            return
        }
        let started = Date()
        try await store.publishLayered(route: route, bridgeID: device, material: material, entries: changed, key: key)
        let rawBytes = changed.reduce(0) { $0 + $1.1.data.count }
        diagnostics.add(server: id, category: "iCloud", "\(kind): \(contentChanged) changed · \(changed.count - contentChanged) freshness renewals · \(values.count - changed.count) unchanged · \(BridgeDiagnosticLog.size(rawBytes)) logical payload · \(BridgeDiagnosticLog.elapsed(started))")
        for (_, entry) in changed {
            layeredPublished[id, default: [:]][entry.key] = (Data(SHA256.hash(data: entry.data)), entry.collected, proof)
        }
        layeredPublished[id] = layeredPublished[id]?.filter { now.timeIntervalSince($0.value.at) < 600 }
    }

    private func reserveSpeculativeRead(server: UUID) async -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while !Task.isCancelled {
            let capacity = activeClaims[server] == nil ? 4 : 3
            if speculativeInFlight[server, default: 0] < capacity {
                speculativeInFlight[server, default: 0] += 1
                return true
            }
            guard Date() < deadline else { return false }
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return false }
        }
        return false
    }

    private func fetchLayered(_ read: BridgeNativeRead, client: TaskManagerAPI, server: UUID) async -> (BridgeNativeRead, BridgeReadSnapshot.Entry)? {
        let started = Date()
        var query = read.query.map { URLQueryItem(name: $0.name, value: $0.value) }
        if read.resource == .wikiPages, !query.contains(where: { $0.name == "limit" }) {
            query.append(.init(name: "limit", value: "200"))
        }
        guard !Task.isCancelled, let segments = read.segments,
              let cacheKey = try? BridgeReadCachePolicy.key(.nativeRead, .init(nativeRead: read)) else { return nil }
        guard await reserveSpeculativeRead(server: server) else { return nil }
        defer {
            let count = (speculativeInFlight[server] ?? 1) - 1
            speculativeInFlight[server] = count > 0 ? count : nil
        }
        guard !Task.isCancelled else { return nil }
        do {
            let response = try await client.resourceResponse(segments, query: query,
                  method: "GET", body: nil, contentType: nil, headers: [:], rawText: false, timeout: 5)
            guard !Task.isCancelled else { return nil }
            guard (200..<300).contains(response.status) else {
                diagnostics.add(.warning, server: server, category: "Cache",
                    "\(read.resource.rawValue): HTTP \(response.status) · \(BridgeDiagnosticLog.elapsed(started))")
                return nil
            }
            if BridgeReadCachePolicy.wikiDetail(read) {
                struct Result: Decodable {
                    struct Page: Decodable { let id: String; let content: String? }
                    let page: Page
                }
                guard response.data.count <= BridgeReadCachePolicy.wikiDetailMaximumBytes,
                      let page = try? JSONDecoder().decode(Result.self, from: response.data).page,
                      page.id == read.ids.first, page.content != nil else { return nil }
            }
            guard let bounded = BridgeReadCachePolicy.boundedList(read, data: response.data,
                            maximumBytes: BridgeLayeredSnapshot.maximumLogicalBytes) else {
                diagnostics.add(.warning, server: server, category: "Cache",
                    "\(read.resource.rawValue): snapshot exceeds cache bound (\(BridgeDiagnosticLog.size(response.data.count)))")
                return nil
            }
            diagnostics.add(server: server, category: "Read",
                "\(read.resource.rawValue): fetched \(BridgeDiagnosticLog.size(bounded.0.count))\(bounded.1 ? " (prefix)" : "") · \(BridgeDiagnosticLog.elapsed(started))")
            return (read, .init(key: cacheKey, data: bounded.0, collected: started, partial: bounded.1 ? true : nil))
        } catch {
            if !(error is CancellationError) {
                diagnostics.add(.warning, server: server, category: "Cache",
                    "\(read.resource.rawValue): \(BridgeDiagnosticLog.reason(error)) · \(BridgeDiagnosticLog.elapsed(started))")
            }
            return nil
        }
    }

    private func recordList(_ read: BridgeNativeRead, server: UUID, success: Bool) {
        var retry = listFetched[server]?[read.resource] ?? BridgeRetrySchedule()
        let now = Date()
        retry.record(success: success, now: now, interval: BridgeReadCachePolicy.listInterval(read))
        listFetched[server, default: [:]][read.resource] = retry
        if !success { diagnostics.add(.warning, server: server, category: "Cache",
            "\(read.resource.rawValue): retry cooldown \(Int(ceil(retry.next.timeIntervalSince(now))))s") }
    }

    private func refreshActive(_ profile: CloudServerProfile, identity: String,
                               store: BridgeCloudStore, key: SymmetricKey) async {
        let id = profile.resolvedServerUUID, serverKey = id.uuidString
        guard !Task.isCancelled, isEnabled(profile), profiles.bridgeAccountIdentity == identity,
              !purging.contains(id), let client = clients[serverKey],
              let credentials = clientCredentials[serverKey], profiles.credentials(for: profile) == credentials,
              let material = credentials.bridgeSnapshotMaterial(for: profile.route) else { return }
        func authorized() -> Bool {
            !Task.isCancelled && isEnabled(profile) && profiles.bridgeAccountIdentity == identity &&
                profiles.credentials(for: profile) == credentials && !purging.contains(id)
        }
        let now = Date()
        // Fast roster refresh is independent of slow Wiki/files/health refresh.
        let rosterRead = BridgeReadCachePolicy.warmReads[0]
        if listFetched[id]?[.sessions]?.due(at: now) ?? true {
            if let roster = await fetchLayered(rosterRead, client: client, server: id), authorized(),
               let active = BridgeReadCachePolicy.activeRosterDetails(roster.1.data) {
                runningRosters[id] = active
                diagnostics.add(server: id, category: "Roster", "\(active.ids.count) active · \(active.replying.count) replying")
                legacyRoster[id] = roster.1
                do {
                    try await publishLayered([roster], route: profile.bridgeIdentity, material: material, store: store, key: key)
                    if authorized() { recordList(rosterRead, server: id, success: true) }
                } catch {
                    if authorized() { recordList(rosterRead, server: id, success: false) }
                    handleCloudFailure(error, server: id, category: "Roster publish")
                }
            } else if authorized() { recordList(rosterRead, server: id, success: false) }
        }
        guard authorized() else { return }
        let viewed = (recentlyViewed[id] ?? [:]).filter { now.timeIntervalSince($0.value) < 180 }
        recentlyViewed[id] = viewed
        var scheduler = activeSessionSchedules[id] ?? BridgeActiveFeedSchedule()
        var budget = activeLoadBudgets[id] ?? BridgeActiveLoadBudget()
        let busy = activeClaims[id] != nil
        let capacity = budget.allowed(busy: busy)
        let roster = runningRosters[id]
        let selected = scheduler.choose(viewed: viewed, active: roster?.ids ?? [], now: now,
                                        replying: roster?.replying ?? [], capacity: capacity)
        let batchStarted = Date()
        diagnostics.add(server: id, category: "Active", "Selected \(selected.count)/\(roster?.ids.count ?? 0) active · \(viewed.count) recently viewed · \(capacity) slots · queue \(busy ? "busy" : "clear")")
        activeSessionSchedules[id] = scheduler
        guard !selected.isEmpty else {
            if activePublished[id] != nil { try? await store.clearActive(route: profile.bridgeIdentity, bridgeID: device); activePublished[id] = nil }
            return
        }
        struct State: Decodable { let id: String; let locked: Bool? }
        let values = await withTaskGroup(of: [(BridgeNativeRead, BridgeReadSnapshot.Entry)].self) { group in
            for session in selected {
                group.addTask { @MainActor in
                    let reads = BridgeReadCachePolicy.activeReads(session)
                    guard reads.count == 2, let state = await self.fetchLayered(reads[0], client: client, server: id),
                          let decoded = try? JSONDecoder().decode(State.self, from: state.1.data),
                          decoded.id == session, decoded.locked != true else { return [] }
                    if let history = await self.fetchLayered(reads[1], client: client, server: id) { return [state, history] }
                    return [state]
                }
            }
            var results: [(BridgeNativeRead, BridgeReadSnapshot.Entry)] = []
            for await entries in group { results += entries }
            return results
        }
        guard authorized() else { return }
        let fetchDuration = Date().timeIntervalSince(batchStarted)
        budget.observe(elapsed: fetchDuration, failed: values.count < selected.count, busy: activeClaims[id] != nil)
        activeLoadBudgets[id] = budget
        diagnostics.add(server: id, category: "Active", "Collected \(values.count)/\(selected.count * 2) snapshots · fetch \(BridgeDiagnosticLog.elapsed(batchStarted)) · next budget \(budget.capacity)")
        do {
            try await publishLayered(values, route: profile.bridgeIdentity, material: material, store: store, key: key)
            // Build 109 compatibility until the client upgrade arrives.
            if authorized(), Date().timeIntervalSince(activePublished[id]?.at ?? .distantPast) >= 12 {
                var bytes = 0
                let bounded = values.map(\.1).filter {
                    guard bytes + $0.key.count + $0.data.count < BridgeReadSnapshot.maximumBytes else { return false }
                    bytes += $0.key.count + $0.data.count
                    return true
                }.prefix(BridgeActiveFeedSchedule.maximum * 2)
                if !bounded.isEmpty {
                    let snapshot = BridgeActiveSnapshot(route: profile.bridgeIdentity, bridgeID: device,
                        credentialProof: BridgeReadSnapshot.proof(material, key: key), entries: Array(bounded), published: Date())
                    try await store.publishActive(snapshot, key: key)
                    if authorized() { activePublished[id] = (profile.bridgeIdentity, Data(), Date()) }
                }
            }
        } catch { handleCloudFailure(error, server: id, category: "Active cache publish") }
    }

    private func scheduleWikiWarmup(_ data: Data, client: TaskManagerAPI, route: BridgeRouteIdentity,
                                    material: Data, key: SymmetricKey, store: BridgeCloudStore,
                                    profile: CloudServerProfile, identity: String, credentials: CloudServerCredentialSet) {
        let id = route.serverID
        let reads = BridgeReadCachePolicy.wikiDetailReads(data)
        guard wikiJobs[id] == nil, !reads.isEmpty else { return }
        let job = UUID()
        let task = Task { @MainActor in
            defer { if self.wikiJobs[id]?.id == job { self.wikiJobs[id] = nil } }
            @MainActor func authorized() -> Bool {
                !Task.isCancelled && self.isEnabled(profile) && self.profiles.bridgeAccountIdentity == identity &&
                self.profiles.credentials(for: profile) == credentials && !self.purging.contains(id)
            }
            var collected: [(BridgeNativeRead, BridgeReadSnapshot.Entry)] = []
            let started = Date()
            // Speculative work is separate from heartbeats; only two slots at a time.
            for offset in stride(from: 0, to: reads.count, by: 2) {
                guard authorized() else { return }
                let batch = Array(reads[offset..<min(offset + 2, reads.count)])
                let entries = await withTaskGroup(of: (BridgeNativeRead, BridgeReadSnapshot.Entry)?.self) { group in
                    for read in batch {
                        group.addTask { @MainActor in await self.fetchLayered(read, client: client, server: id) }
                    }
                    var results: [(BridgeNativeRead, BridgeReadSnapshot.Entry)] = []
                    for await value in group { if let value { results.append(value) } }
                    return results
                }
                guard authorized() else { return }
                collected += entries
            }
            guard authorized() else { return }
            do {
                // Batch manifest/block I/O rather than six CloudKit round trips.
                try await self.publishLayered(collected, route: route, material: material, store: store, key: key)
                if authorized() {
                    self.diagnostics.add(server: id, category: "Wiki", "Warmed \(collected.count)/\(reads.count) pages · \(BridgeDiagnosticLog.elapsed(started))")
                }
            } catch { self.handleCloudFailure(error, server: id, category: "Wiki detail cache publish") }
        }
        wikiJobs[id] = (job, task)
    }

    private func warmLists(client: TaskManagerAPI, route: BridgeRouteIdentity,
                           credentialMaterial: Data, key: SymmetricKey, store: BridgeCloudStore,
                           profile: CloudServerProfile, identity: String, credentials: CloudServerCredentialSet) async -> Data? {
        let now = Date(), id = route.serverID
        let reads = BridgeReadCachePolicy.layeredLists.filter {
            $0.resource != .sessions && (listFetched[id]?[$0.resource]?.due(at: now) ?? true)
        }
        let started = Date()
        // Bound fan-out to leave connection/CloudKit capacity for queued commands.
        var results: [(BridgeNativeRead, BridgeReadSnapshot.Entry)] = []
        for offset in stride(from: 0, to: reads.count, by: 3) {
            guard !Task.isCancelled, isEnabled(profile), profiles.bridgeAccountIdentity == identity,
                  profiles.credentials(for: profile) == credentials, !purging.contains(id) else { return nil }
            let batch = Array(reads[offset..<min(offset + 3, reads.count)])
            results += await withTaskGroup(of: (BridgeNativeRead, BridgeReadSnapshot.Entry)?.self) { group in
                for read in batch { group.addTask { @MainActor in await self.fetchLayered(read, client: client, server: id) } }
                var fetched: [(BridgeNativeRead, BridgeReadSnapshot.Entry)] = []
                for await result in group { if let result { fetched.append(result) } }
                return fetched
            }
        }
        guard !Task.isCancelled, isEnabled(profile), profiles.bridgeAccountIdentity == identity,
              profiles.credentials(for: profile) == credentials, !purging.contains(id) else { return nil }
        var success = false
        do {
            try await publishLayered(results, route: route, material: credentialMaterial, store: store, key: key)
            success = true
        } catch { handleCloudFailure(error, server: id, category: "List cache publish") }
        guard !Task.isCancelled, isEnabled(profile), profiles.bridgeAccountIdentity == identity,
              profiles.credentials(for: profile) == credentials, !purging.contains(id) else { return nil }
        if success, let wiki = results.first(where: { $0.0.resource == .wikiPages }) {
            scheduleWikiWarmup(wiki.1.data, client: client, route: route, material: credentialMaterial,
                key: key, store: store, profile: profile, identity: identity, credentials: credentials)
        }
        let fetched = Set(results.map { $0.0.resource })
        for read in reads { recordList(read, server: id, success: success && fetched.contains(read.resource)) }
        if !reads.isEmpty { diagnostics.add(server: id, category: "Lists",
            "Fetched \(results.count)/\(reads.count) lists · \(BridgeDiagnosticLog.elapsed(started))") }
        // Legacy heartbeat format only includes exact complete old lists.
        var bytes = 0
        let legacyEntries = [legacyRoster[id]].compactMap { $0 } + results.filter {
            BridgeReadCachePolicy.warmReads.contains($0.0) && $0.1.partial != true
        }.map(\.1)
        let bounded = legacyEntries.filter {
            guard bytes + $0.data.count + $0.key.count < BridgeReadSnapshot.maximumBytes else { return false }
            bytes += $0.data.count + $0.key.count
            return true
        }
        guard !bounded.isEmpty else { return nil }
        return try? BridgeReadSnapshot(route: route, bridgeID: device,
            credentialProof: BridgeReadSnapshot.proof(credentialMaterial, key: key), entries: bounded).seal(key: key)
    }

    private func refreshAvailability(_ profile: CloudServerProfile, identity: String,
                                     store: BridgeCloudStore) async {
        let id = profile.resolvedServerUUID.uuidString
        guard !Task.isCancelled, isEnabled(profile), profiles.bridgeAccountIdentity == identity else { return }
        let started = Date()
        do {
            guard let credentials = profiles.credentials(for: profile) else {
                statuses[id] = "Waiting for authentication sync"
                throw BridgeCloudError.invalidKey
            }
            let client: TaskManagerAPI
            if let current = clients[id], clientCredentials[id] == credentials,
               let previous = published[id], previous.route == profile.bridgeIdentity {
                // Queue polling is fast; heartbeat and list prefetch have a
                // separate cadence to avoid CloudKit churn.
                if previous.available(at: Date(), for: .health),
                   Date().timeIntervalSince(previous.lastSeen) < 30 { return }
                client = current
            } else {
                wikiJobs[profile.resolvedServerUUID]?.task.cancel(); wikiJobs[profile.resolvedServerUUID] = nil
                layeredPublished[profile.resolvedServerUUID] = nil
                listFetched[profile.resolvedServerUUID] = nil
                runningRosters[profile.resolvedServerUUID] = nil; activeLoadBudgets[profile.resolvedServerUUID] = nil
                recentlyViewed[profile.resolvedServerUUID] = nil; activeSessionSchedules[profile.resolvedServerUUID] = nil
                legacyRoster[profile.resolvedServerUUID] = nil
                client = try await connect(profile, credentials: credentials)
            }
            try await client.checkConnection()
            guard !Task.isCancelled, isEnabled(profile), profiles.bridgeAccountIdentity == identity,
                  profiles.credentials(for: profile) == credentials else { return }
            clients[id] = client
            clientCredentials[id] = credentials
            var availability = BridgeAvailability(route: profile.bridgeIdentity, bridgeID: device,
                enabled: true, lastSeen: Date(), supported: supported,
                hostName: Host.current().localizedName.map { String($0.prefix(128)) }, interactionVersion: 1)
            // Publish the first healthy heartbeat immediately so queue work
            // never waits for a slow browse endpoint on cold start.
            if published[id] == nil {
                try await store.publish(availability)
                guard !Task.isCancelled, isEnabled(profile), profiles.bridgeAccountIdentity == identity,
                      profiles.credentials(for: profile) == credentials else { return }
                published[id] = availability
            }
            if !purging.contains(profile.resolvedServerUUID), let key,
               let material = credentials.bridgeSnapshotMaterial(for: profile.route) {
                availability.sealedReadSnapshot = await warmLists(client: client, route: profile.bridgeIdentity,
                    credentialMaterial: material, key: key, store: store,
                    profile: profile, identity: identity, credentials: credentials)
            }
            guard !Task.isCancelled, isEnabled(profile), profiles.bridgeAccountIdentity == identity,
                  profiles.credentials(for: profile) == credentials else { return }
            if purging.contains(profile.resolvedServerUUID) { availability.sealedReadSnapshot = nil }
            availability = BridgeAvailability(route: profile.bridgeIdentity, bridgeID: device,
                enabled: true, lastSeen: Date(), supported: supported, hostName: availability.hostName,
                sealedReadSnapshot: availability.sealedReadSnapshot, interactionVersion: 1)
            try await store.publish(availability)
            guard profiles.bridgeAccountIdentity == identity else { return }
            guard !Task.isCancelled, isEnabled(profile), profiles.credentials(for: profile) == credentials else {
                clients[id] = nil; clientCredentials[id] = nil
                try? await store.publish(.init(route: availability.route, bridgeID: device, enabled: false,
                                                lastSeen: Date(), supported: []))
                published[id] = nil
                return
            }
            published[id] = availability
            statuses[id] = "Available"
            diagnostics.add(server: profile.resolvedServerUUID, category: "Connectivity",
                "Available; heartbeat published · \(BridgeDiagnosticLog.elapsed(started))")
        } catch {
            guard !Task.isCancelled, profiles.bridgeAccountIdentity == identity else { return }
            diagnostics.add(.error, server: profile.resolvedServerUUID, category: "Connectivity", BridgeDiagnosticLog.reason(error))
            if let retry = (error as? CKError)?.retryAfterSeconds {
                retryAfter = max(retryAfter, Date().addingTimeInterval(min(300, max(15, retry))))
            }
            clients[id] = nil; clientCredentials[id] = nil
            if statuses[id] != "Waiting for authentication sync" { statuses[id] = "Server unavailable" }
            if profiles.bridgeAccountIdentity == identity, let old = published[id] {
                try? await store.publish(.init(route: old.route, bridgeID: device, enabled: false,
                                                lastSeen: Date(), supported: []))
                published[id] = nil
            }
        }
    }
}

struct BridgeServersView: View {
    @Environment(\.openWindow) private var openWindow
    @Bindable var host: BridgeHost
    @State private var editing = false
    @State private var editProfile: CloudServerProfile?
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    @State private var clearProfile: CloudServerProfile?
    #if DEBUG
    @State private var selfTestRunning = false
    #endif
    var body: some View {
        Form {
            Section("iCloud Connect") {
                Toggle("Sync Saved Servers", isOn: Binding(get: { host.profiles.enabled },
                                                           set: { host.profiles.setEnabled($0) }))
                LabeledContent("Status", value: host.summary)
                Button("Open Logs", systemImage: "list.bullet.rectangle") { openWindow(id: "logs") }
                Toggle("Launch at Login", isOn: Binding(get: { loginEnabled }, set: { enabled in
                    do {
                        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch { host.error = error.localizedDescription }
                    loginEnabled = SMAppService.mainApp.status == .enabled
                }))
                if let message = host.profiles.message { Text(message).foregroundStyle(.secondary) }
                if let message = host.profiles.credentialMessage { Text(message).foregroundStyle(.secondary) }
            }
            Section("Saved Servers") {
                if host.profiles.profiles.isEmpty { Text("Enable iCloud sync to discover your saved servers.").foregroundStyle(.secondary) }
                ForEach(host.profiles.profiles) { profile in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            LabeledContent(profile.address, value: profile.route.title)
                            Button("Edit", systemImage: "pencil") { editProfile = profile }
                                .buttonStyle(.borderless)
                        }
                        Toggle("Enable Bridge", isOn: Binding(get: { host.isEnabled(profile) },
                                                              set: { host.setEnabled($0, for: profile) }))
                            .disabled(profile.route == .tailscale && !host.tailnet.isAvailable)
                        if profile.route == .tailscale {
                            BridgeTailnetControls(tailnet: host.tailnet)
                        }
                        if let status = host.statuses[profile.resolvedServerUUID.uuidString] {
                            Text(status + " · Server " + profile.resolvedServerUUID.uuidString.prefix(8))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Toggle("Custom retention", isOn: Binding(
                            get: { host.hasCustomRetention(profile) },
                            set: { host.setCustomRetention($0, for: profile) }))
                        if host.hasCustomRetention(profile) {
                            RetentionPickers(policy: Binding(get: { host.retention(profile) },
                                                             set: { host.updateRetention($0, for: profile) }))
                        }
                        if let usage = host.usage[profile.resolvedServerUUID.uuidString] {
                            LabeledContent("Estimated iCloud usage",
                                value: (usage.atLeast ? "≥ " : "") + ByteCountFormatter.string(fromByteCount: Int64(usage.bytes), countStyle: .file))
                        }
                        Button("Clear received Bridge data…", role: .destructive) { clearProfile = profile }
                            .disabled(!host.isEnabled(profile) || host.isClearing(profile))
                    }.padding(.vertical, 4)
                }
                Button("New Server…", systemImage: "plus") { editing = true }.disabled(!host.profiles.enabled)
            }
            #if DEBUG
            Section("Development Validation") {
                Button(selfTestRunning ? "Testing…" : "Run synthetic CloudKit validation") {
                    selfTestRunning = true
                    Task {
                        defer { selfTestRunning = false }
                        do { host.error = try await BridgeCloudSelfTest.run() }
                        catch { host.error = error.localizedDescription }
                    }
                }.disabled(selfTestRunning)
            }
            #endif
            Section("Default Data Retention") {
                RetentionPickers(policy: Binding(get: { host.globalRetention }, set: { host.updateGlobalRetention($0) }))
                Text("Applies only to acknowledged CloudKit transfer data, never to your Task Manager server.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Cloud Data") {
                if let last = host.lastSweep {
                    LabeledContent("Last cleanup") { Text(last, style: .relative) }
                    LabeledContent("Requests removed", value: "\(host.lastPurgedCount)")
                } else { Text("Completed, acknowledged requests are cleaned automatically.").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $editing) { BridgeServerEditor(host: host) }
        .sheet(item: $editProfile) { profile in BridgeServerEditor(host: host, original: profile) }
        .confirmationDialog("Clear received Bridge data?", isPresented: Binding(
            get: { clearProfile != nil }, set: { if !$0 { clearProfile = nil } })) {
            Button("Clear acknowledged data", role: .destructive) {
                if let profile = clearProfile { Task { await host.clearCompleted(for: profile) } }
                clearProfile = nil
            }
            Button("Cancel", role: .cancel) { clearProfile = nil }
        } message: {
            Text("Only acknowledged iCloud transfer data is deleted. Pending requests and original server files and chats remain unchanged.")
        }
        .alert("Bridge", isPresented: Binding(get: { host.error != nil }, set: { if !$0 { host.error = nil } })) {
            Button("OK") { host.error = nil }
        } message: { Text(host.error ?? "") }
    }
}

private struct BridgeServerEditor: View {
    @Environment(\.dismiss) private var dismiss
    let host: BridgeHost
    var original: CloudServerProfile? = nil
    @State private var address = ""
    @State private var token = ""
    @State private var route = ServerRoute.direct
    @State private var proxy = ServerProxySettings(host: "", port: "", username: "")
    @State private var proxyPassword = ""
    @State private var executorPassword = ""
    @State private var gatewayToken = ""
    @State private var admin = ""
    @State private var executors = ""
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        VStack {
            Form {
                TextField("Server URL", text: $address)
                    .disabled(original != nil)
                Picker("Connection Method", selection: $route) {
                    ForEach(ServerRoute.allCases, id: \.self) { item in Text(item.title).tag(item) }
                }
                if route == .tailscale { BridgeTailnetControls(tailnet: host.tailnet) }
                if route.isProxy {
                    TextField("Proxy host", text: $proxy.host)
                    TextField("Port", text: $proxy.port)
                    TextField("Username", text: $proxy.username)
                    SecureField("Proxy password", text: $proxyPassword)
                }
                if route == .executorLock {
                    SecureField("Executor Lock password", text: $executorPassword)
                    SecureField("Gateway token", text: $gatewayToken)
                }
                SecureField("Panel Authentication", text: $token)
                SecureField("Admin Authentication (optional)", text: $admin)
                SecureField("Executors Authentication (optional)", text: $executors)
                if let error { Text(error).foregroundStyle(.red) }
            }.formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button(busy ? "Checking…" : "Save") {
                    busy = true; error = nil
                    Task {
                        defer { busy = false }
                        do {
                            let url = try TaskManagerAPI.serverURL(address)
                            let profile = CloudServerProfile(address: url.absoluteString, route: route,
                                                             proxy: route.isProxy ? proxy : nil)
                            guard profile.validated != nil else { throw BridgeCloudError.invalidRecord }
                            try await host.checkAndSave(profile, credentials: .init(token: token, proxyPassword: proxyPassword,
                                executorPassword: executorPassword, gatewayToken: gatewayToken, adminKey: admin, executorsAuth: executors))
                            if let original, original.credentialScope != profile.credentialScope {
                                host.setEnabled(false, for: original)
                            }
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent).disabled(busy || address.isEmpty)
            }.padding()
        }.frame(width: 500, height: 460)
        .onAppear {
            guard let original else { return }
            address = original.address; route = original.route
            if let value = original.proxy { proxy = value }
            if let saved = host.profiles.credentials(for: original) {
                token = saved.token; proxyPassword = saved.proxyPassword
                executorPassword = saved.executorPassword; gatewayToken = saved.gatewayToken
                admin = saved.adminKey ?? ""; executors = saved.executorsAuth ?? ""
            }
        }
    }
}

private struct BridgeTailnetControls: View {
    let tailnet: EmbeddedTailnetController
    var body: some View {
        switch tailnet.phase {
        case .disconnected:
            Button("Connect to Tailscale", systemImage: "point.3.connected.trianglepath.dotted") { tailnet.connect() }
                .disabled(!tailnet.isAvailable)
        case .starting:
            ProgressView("Starting Tailscale…")
        case .needsLogin(let url):
            Link("Sign in to Tailscale", destination: url)
        case .approval:
            Label("Waiting for device approval", systemImage: "clock")
            Button("Check status") { tailnet.resumeStatusPolling() }
        case .ready:
            Label("Tailscale connected", systemImage: "checkmark.circle").foregroundStyle(.green)
            Button("Disconnect Tailscale") { Task { await tailnet.disconnect() } }
        case .failed:
            Button("Retry Tailscale") { Task { await tailnet.disconnect(); tailnet.connect() } }
        }
    }
}

private struct RetentionPickers: View {
    @Binding var policy: BridgeRetention
    var body: some View {
        Picker("Execution receipts", selection: $policy.receiptDays) { days }
        Picker("Read snapshots", selection: $policy.snapshotDays) { days }
        Picker("Received attachments", selection: $policy.attachmentDays) { days }
    }
    private var days: some View {
        ForEach(BridgeRetention.Days.allCases, id: \.self) { day in Text("\(day.rawValue) days").tag(day) }
    }
}
