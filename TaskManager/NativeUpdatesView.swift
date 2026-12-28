import Foundation

struct NativeUpdateStatus: Decodable, Equatable {
    struct Release: Decodable, Equatable {
        struct Item: Decodable, Equatable {
            let text: String
            enum Keys: String, CodingKey { case subject, rawSubject, title, hash }

            init(from decoder: Decoder) throws {
                if let text = try? decoder.singleValueContainer().decode(String.self) {
                    self.text = text
                } else if let value = try? decoder.container(keyedBy: Keys.self) {
                    self.text = [Keys.subject, .rawSubject, .title, .hash].lazy.compactMap {
                        try? value.decode(String.self, forKey: $0)
                    }.first ?? ""
                } else { self.text = "" }
            }
        }
        let version: String?
        let notes: String?
        let groups: [String: [Item]]?
        let items: [Item]?
    }
    struct SourceCache: Decodable, Equatable {
        struct Ranking: Decodable, Equatable {
            let source: String?
            let kbps: Double?
        }
        let winner: String?
        let metadataOnly: Bool?
        let expiresIn: Double?
        let ranking: [Ranking]?
    }
    struct Manifest: Decodable, Equatable {
        let version: String?
        let releaseInfo: Release?
    }
    struct Staged: Decodable, Equatable {
        let version: String?
        let releaseInfo: Release?
    }
    let currentVersion: String?
    let platform: String?
    let remoteVersion: String?
    let frozen: Bool?
    let clientEnabled: Bool?
    let updateReady: Bool?
    let checking: Bool?
    let lastError: String?
    let staged: Staged?
    let releaseInfo: Release?
    let sourceCache: SourceCache?
    let sourceUrl: String?
    let githubFallback: String?
    let servedManifest: Manifest?
}

extension TaskManagerAPI {
    func nativeUpdateStatus() async throws -> NativeUpdateStatus {
        try await request(["api", "update", "status"])
    }

    func applyNativeServerUpdate(expectedVersion: String) async throws {
        let latest = try await nativeUpdateStatus()
        guard latest.frozen == true, latest.updateReady == true,
              latest.staged?.version == expectedVersion else { throw Failure.invalidResponse }
        struct Receipt: Decodable { let ok: Bool? }
        let result: Receipt = try await request(["api", "update", "apply"], method: "POST")
        guard result.ok != false else { throw Failure.invalidResponse }
    }

    func checkNativeUpdates() async throws {
        struct Receipt: Decodable { let ok: Bool; let triggered: Bool }
        let result: Receipt = try await request(["api", "update", "check"], method: "POST")
        guard result.ok, result.triggered else { throw Failure.invalidResponse }
    }
}

#if os(iOS)
import SwiftUI
import UIKit

struct NativeUpdatesView: View {
    @Environment(\.workspacePanePalette) private var palette
    let api: TaskManagerAPI
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pageWidth: CGFloat = 0
    @State private var catalog = CatalogSnapshot()
    @State private var bufferedCatalog: CatalogSnapshot?
    @State private var scrollIsMoving = false
    private var status: NativeUpdateStatus? { catalog.status }
    private var skills: NativeUpdateSkills? { catalog.skills }
    private var plugins: NativeUpdatePlugins? { catalog.plugins }
    private var runtimes: NativeUpdateRuntimes? { catalog.runtimes }
    private var clients: NativeUpdateClients? { catalog.clients }
    private var failures: Set<Area> { catalog.failures }
    @State private var pending: Operation?
    @State private var active: Operation?
    @State private var destination: Destination?
    @State private var notice: String?
    @State private var showRelease = false
    @State private var pollGeneration = 0
    @State private var refreshing = false
    @State private var expectedRestartVersion: String?

    private enum Area: Hashable { case server, skills, plugins, runtimes, clients }
    private struct CatalogSnapshot: Equatable {
        var status: NativeUpdateStatus?
        var skills: NativeUpdateSkills?
        var plugins: NativeUpdatePlugins?
        var runtimes: NativeUpdateRuntimes?
        var clients: NativeUpdateClients?
        var failures: Set<Area> = []

        mutating func receive<Value>(_ value: Value?, at key: WritableKeyPath<Self, Value?>, area: Area) {
            if let value {
                self[keyPath: key] = value
                failures.remove(area)
            } else {
                failures.insert(area)
            }
        }
    }
    private enum Destination: Hashable {
        case skill(id: String, name: String)
        case plugin(String)
    }
    private enum Operation: Equatable {
        case check
        case apply(String)
        case skill(String, updating: Bool)
        case plugin(String, updating: Bool)
        case runtime(String, updating: Bool)

        var title: String {
            switch self {
            case .check: "Check for server updates?"
            case .apply(let version): "Apply \(version) and restart?"
            case .skill(let name, let update), .plugin(let name, let update), .runtime(let name, let update):
                "\(update ? "Update" : "Install") \(name)?"
            }
        }

        var button: String {
            switch self {
            case .check: "Check for updates"
            case .apply: "Apply & restart"
            case .skill(_, let update), .plugin(_, let update), .runtime(_, let update):
                update ? "Update" : "Install"
            }
        }

        var message: String {
            switch self {
            case .check: "The connected server may download and stage an update. It won’t restart."
            case .apply: "This restarts the connected Task Manager server. Its service will be temporarily unavailable."
            case .skill: "This changes the skill installed on the connected Task Manager server."
            case .plugin: "This downloads and installs the plugin on the connected Task Manager server."
            case .runtime: "This changes the runtime managed by the connected Task Manager server, not the apps on this device."
            }
        }

        var destructive: Bool {
            if case .apply = self { return true }
            return false
        }
    }

    private var awaitingInitialContent: Bool {
        status == nil && skills == nil && plugins == nil && runtimes == nil && clients == nil && failures.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                serverStrip
                if let notice {
                    Text(notice).font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("update-operation-feedback")
                }
                skillsSection
                pluginsSection
                runtimesSection
                releaseSection
                sourceFooter
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: 1040)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
            .frame(maxWidth: .infinity)
            .opacity(awaitingInitialContent ? 0 : 1)
            .accessibilityHidden(awaitingInitialContent)
            .allowsHitTesting(!awaitingInitialContent)
        }
        .accessibilityIdentifier("updates-scroll")
        .onScrollPhaseChange { _, phase in
            let moving = phase == .interacting || phase == .tracking || phase == .decelerating
            if scrollIsMoving != moving { scrollIsMoving = moving }
            if !moving, let bufferedCatalog {
                self.bufferedCatalog = nil
                publish(bufferedCatalog)
            }
        }
        .background(WorkspacePaneSurface(palette.grouped).ignoresSafeArea(.container))
        .workspacePaneLoading(awaitingInitialContent, "Loading updates…", id: "updates-initial-loading")
        .navigationTitle("Updates")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh distribution", systemImage: "arrow.clockwise") {
                    Task { await load(remote: true) }
                }
                .disabled(refreshing)
            }
        }
        .navigationDestination(item: $destination) { route in
            switch route {
            case .skill(let id, let name):
                NativeSkillDetail(api: api, skillID: id, name: name, embedded: false)
            case .plugin(let id):
                NativeDistributionPluginDetail(api: api, pluginID: id)
            }
        }
        .task {
            await load(remote: true)
            if hasBackgroundJobs { pollGeneration += 1 }
        }
        .refreshable { await load(remote: true) }
        .task(id: pollGeneration) {
            guard pollGeneration > 0 else { return }
            for step in 0..<36 {
                do { try await Task.sleep(for: .seconds(step < 8 ? 2.5 : 5)) } catch { return }
                await load(remote: false)
                if step >= 3, active == nil, !hasBackgroundJobs { break }
            }
            if !Task.isCancelled, let expectedRestartVersion,
               (bufferedCatalog ?? catalog).status?.currentVersion != expectedRestartVersion {
                self.expectedRestartVersion = nil
                notice = "Couldn’t confirm the new version. Refresh the server status before trying again."
            }
        }
        .confirmationDialog(pending?.title ?? "", isPresented: confirmationVisible,
                            titleVisibility: .visible, presenting: pending) { operation in
            Button(operation.button, role: operation.destructive ? .destructive : nil) {
                pending = nil
                Task { await perform(operation) }
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { operation in
            Text(operation.message)
        }
    }

    private var confirmationVisible: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    // A short, finite catalog benefits from measured heights: offscreen rows
    // are not estimated and then substituted as the user decelerates.
    private func catalogRows<Item: Identifiable, Row: View>(
        _ items: [Item], @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        let count = pageWidth >= 735 && !typeSize.isAccessibilitySize ? 2 : 1
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(stride(from: 0, to: items.count, by: count)), id: \.self) { index in
                HStack(alignment: .top, spacing: 12) {
                    ForEach(items[index..<min(index + count, items.count)]) { item in
                        row(item).frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    if count == 2 && index + 1 == items.count {
                        Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
                    }
                }
            }
        }
    }

    private struct CatalogRow<Value>: Identifiable {
        let id: String
        let value: Value
    }

    private var hasBackgroundJobs: Bool {
        let latest = bufferedCatalog ?? catalog
        let plugins = latest.plugins
        if expectedRestartVersion != nil || latest.status?.checking == true { return true }
        if plugins?.plugins.values.contains(where: { $0.install?.status == "running" || $0.awaitingStage(stageEnabled: plugins?.stageEnabled == true) }) == true { return true }
        return latest.runtimes?.runtimes.values.contains(where: { $0.install?.status == "running" }) == true
    }

    @ViewBuilder private var serverStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Distribution & Extensions")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let status {
                let serverState = status.frozen == false ? "Source" :
                    status.updateReady == true ? "Update ready" :
                    status.checking == true ? "Checking…" :
                    status.clientEnabled == false ? "Auto-update off" : "Server"
                Text(serverState).font(.subheadline.weight(.semibold)).foregroundStyle(.blue)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { versionPills(status) }
                    VStack(alignment: .leading, spacing: 6) { versionPills(status) }
                }
                if let fallback = status.githubFallback, !fallback.isEmpty {
                    Text("GitHub fallback: " + fallback)
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if status.lastError?.isEmpty == false {
                    Label("The last server update check failed.", systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.orange)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { serverActions(status) }
                    VStack(alignment: .leading) { serverActions(status) }
                }
            } else if failures.contains(.server) {
                Text("Server update status unavailable.").font(.footnote).foregroundStyle(.secondary)
            } else {
                ProgressView("Loading update status…").font(.footnote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func versionPills(_ st: NativeUpdateStatus) -> some View {
        pill("Current", st.currentVersion ?? (st.frozen == false ? "source" : "Not reported"))
        if let staged = st.staged?.version { pill("Staged", staged) }
        else if let latest = st.remoteVersion { pill("Latest", latest) }
        if st.frozen == false, let version = st.servedManifest?.version { pill("Publishing", version) }
    }

    private func pill(_ label: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text(label).foregroundStyle(.secondary)
            Text(verbatim: value).fontWeight(.medium)
        }
        .font(.footnote.monospacedDigit())
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.quaternary, in: Capsule())
    }

    @ViewBuilder private func serverActions(_ st: NativeUpdateStatus) -> some View {
        if st.clientEnabled == true {
            Button("Check for updates", systemImage: "arrow.clockwise") { pending = .check }
                .disabled(active != nil || st.checking == true || expectedRestartVersion != nil)
        }
        if st.frozen == true, st.updateReady == true, let version = st.staged?.version {
            Button("Apply & restart", systemImage: "arrow.down.circle") { pending = .apply(version) }
                .disabled(active != nil || expectedRestartVersion != nil)
        }
    }

    private var skillsSection: some View {
        section("Skills", caption: "Agent capabilities", area: .skills, waiting: skills == nil) {
            if let skills, skills.bundleAvailable != false, !skills.skills.isEmpty {
                catalogRows(skills.skills.map { CatalogRow(id: $0.name, value: $0) }) {
                    skillRow($0.value, home: skills.home)
                }
            } else if skills != nil {
                empty("No companion skills published.")
            }
        }
    }

    private var pluginsSection: some View {
        section("Plugins", caption: "Background integrations", area: .plugins, waiting: plugins == nil) {
            if let plugins, !plugins.plugins.isEmpty {
                catalogRows(plugins.plugins.sorted { $0.key < $1.key }.map { CatalogRow(id: $0.key, value: $0.value) }) {
                    pluginRow($0.id, $0.value, staging: plugins.stageEnabled == true)
                }
            } else if plugins != nil {
                empty("No plugins reported by the update source.")
            }
        }
    }

    private var runtimesSection: some View {
        section("Runtimes", caption: "Tools on the server", area: .runtimes, waiting: runtimes == nil) {
            if let runtimes, !runtimes.runtimes.isEmpty {
                catalogRows(runtimes.runtimes.sorted { $0.key < $1.key }.map { CatalogRow(id: $0.key, value: $0.value) }) {
                    runtimeRow($0.id, $0.value, packaged: runtimes.runtimesPackaged != false)
                }
            } else if runtimes != nil {
                empty("No runtimes reported for this server.")
            }
        }
    }

    @ViewBuilder private var releaseSection: some View {
        if let status {
            let release = status.frozen == false ? (status.servedManifest?.releaseInfo ?? status.releaseInfo)
                : (status.staged?.releaseInfo ?? status.releaseInfo)
            if release != nil || status.frozen == false {
                DisclosureGroup("Release", isExpanded: $showRelease) {
                    VStack(alignment: .leading, spacing: 15) {
                        if let release { releaseNotes(release) }
                        if status.frozen == false { fleet }
                    }
                    .frame(maxWidth: 746, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 14)
                }
                .font(.headline)
                .padding(14)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityIdentifier("updates-release")
            }
        }
    }

    @ViewBuilder private var fleet: some View {
        Text("Binary client fleet").font(.headline)
        if let clients, !clients.clients.isEmpty {
            Text("\(clients.clients.filter { $0.active == true }.count) active · \(clients.clients.count) total")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Array(clients.clients.enumerated()), id: \.offset) { _, client in
                let address = client.address
                HStack {
                    Text(address).font(.footnote.monospaced()).textSelection(.enabled)
                    Spacer()
                    Text(client.version ?? "—").font(.footnote.monospacedDigit())
                    Image(systemName: "circle.fill")
                        .font(.caption2)
                        .foregroundStyle(client.active == true ? Color.green : Color.secondary)
                        .accessibilityLabel(client.active == true ? "Active" : "Inactive")
                }
            }
        } else if clients != nil {
            empty("No binary clients have checked in.")
        } else if failures.contains(.clients) {
            empty("Client fleet unavailable.")
        } else {
            ProgressView("Loading client fleet…").font(.caption)
        }
    }

    private func releaseNotes(_ release: NativeUpdateStatus.Release) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let version = release.version { Text("Release notes · \(version)").font(.headline) }
            if let notes = release.notes, !notes.isEmpty { ChatMarkdown(source: notes).equatable() }
            let groups = [("features", "Features"), ("fixes", "Fixes"), ("improvements", "Improvements"), ("internal", "Internal changes")]
            let populated = groups.compactMap { key, title -> (String, [NativeUpdateStatus.Release.Item])? in
                guard let items = release.groups?[key]?.filter({ !$0.text.isEmpty }), !items.isEmpty else { return nil }
                return (title, items)
            }
            if populated.isEmpty {
                entries(release.items ?? [])
            } else {
                ForEach(Array(populated.enumerated()), id: \.offset) { _, group in
                    Text(group.0).font(.subheadline.bold())
                    entries(group.1)
                }
            }
        }
    }

    private func entries(_ items: [NativeUpdateStatus.Release.Item]) -> some View {
        ForEach(Array(items.filter { !$0.text.isEmpty }.enumerated()), id: \.offset) { _, item in
            Text("• " + item.text).font(.subheadline)
        }
    }

    @ViewBuilder private var sourceFooter: some View {
        if let status {
            VStack(alignment: .leading, spacing: 5) {
                Text("Update source").font(.headline)
                if let cache = status.sourceCache {
                    Text(sourceName(cache.winner)).font(.subheadline.weight(.medium))
                    Text(cache.metadataOnly == true ? "Catalog / version selection" : "Fastest download source")
                    if let expiry = cache.expiresIn, expiry.isFinite {
                        Text("Recheck in " + max(0, expiry).formatted(.number.precision(.fractionLength(0))) + " seconds")
                    }
                    ForEach(Array((cache.ranking ?? []).prefix(4).enumerated()), id: \.offset) { _, row in
                        let rate = row.kbps ?? 0
                        Text(sourceName(row.source) + ": " + (rate > 0 ? rate.formatted(.number.precision(.fractionLength(0...1))) + " KB/s" : "Unavailable"))
                    }
                } else {
                    Text("No source ranking available.")
                }
                if let url = status.sourceUrl, !url.isEmpty {
                    Text(verbatim: url).textSelection(.enabled)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sourceName(_ source: String?) -> String {
        switch source {
        case "CENTRAL": "Configured source"
        case "DIRECT": "GitHub direct"
        case let source?: source
        default: "Not selected"
        }
    }

    private func section<Content: View>(_ title: String, caption: String, area: Area, waiting: Bool,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            if waiting && !failures.contains(area) { ProgressView().padding(.vertical, 8) }
            if failures.contains(area) { empty("Couldn’t refresh this section. Pull down to try again.") }
            content()
        }
    }

    private func empty(_ title: String) -> some View {
        Text(title).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 4)
    }

    private func productRow<Action: View>(name: String, subtitle: String?, meta: String?,
                                          badge: String, tint: Color, symbol: String,
                                          @ViewBuilder action: () -> Action) -> some View {
        let metadata = VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: name).font(.headline).foregroundStyle(.primary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            Text(badge).font(.caption2.weight(.semibold)).foregroundStyle(tint)
            if let subtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }
            if let meta, !meta.isEmpty {
                Text(verbatim: meta).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 3).truncationMode(.middle)
            }
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .frame(width: 40, height: 40)
                .foregroundStyle(tint)
                .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { metadata; action() }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                metadata.frame(maxWidth: .infinity, alignment: .leading)
                action().padding(.top, 4)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 77, alignment: .topLeading)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
    }

    @MainActor private func load(remote: Bool) async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        async let server = try? api.nativeUpdateStatus()
        async let skill = try? api.nativeUpdateSkills()
        async let plugin = try? api.nativeUpdatePlugins(remote: remote)
        async let runtime = try? api.nativeUpdateRuntimes(remote: remote)
        let (serverResult, skillResult, pluginResult, runtimeResult) = await (server, skill, plugin, runtime)
        guard !Task.isCancelled else { return }

        var next = bufferedCatalog ?? catalog
        next.receive(serverResult, at: \.status, area: .server)
        next.receive(skillResult, at: \.skills, area: .skills)
        let refreshedPlugins = pluginResult.map { remote ? $0 : $0.preservingRemote(from: next.plugins) }
        let refreshedRuntimes = runtimeResult.map { remote ? $0 : $0.preservingRemote(from: next.runtimes) }
        next.receive(refreshedPlugins, at: \.plugins, area: .plugins)
        next.receive(refreshedRuntimes, at: \.runtimes, area: .runtimes)
        if next.status?.frozen == false, remote || next.clients == nil {
            let clientResult = try? await api.nativeUpdateClients()
            guard !Task.isCancelled else { return }
            next.receive(clientResult, at: \.clients, area: .clients)
        }

        // Commit one coherent refresh, and never change the content size
        // under the gesture or native momentum. Keep only the latest refresh.
        if scrollIsMoving, !awaitingInitialContent {
            bufferedCatalog = next
        } else {
            bufferedCatalog = nil
            publish(next)
        }
    }

    @MainActor private func publish(_ next: CatalogSnapshot) {
        if next != catalog { catalog = next }
        if let expectedRestartVersion, next.status?.currentVersion == expectedRestartVersion {
            notice = "Server is now running \(expectedRestartVersion)."
            self.expectedRestartVersion = nil
        }
    }

    @MainActor private func perform(_ operation: Operation) async {
        guard active == nil, expectedRestartVersion == nil else { return }
        active = operation
        defer { active = nil }
        do {
            switch operation {
            case .check:
                try await api.checkNativeUpdates()
                notice = "Checking the server for updates…"
            case .apply(let version):
                try await api.applyNativeServerUpdate(expectedVersion: version)
                expectedRestartVersion = version
                notice = "Server is restarting to apply \(version)."
            case .skill(let name, _):
                try await api.installNativeUpdateSkill(name)
                notice = "Server accepted the skill change."
            case .plugin(let id, _):
                try await api.refreshNativeUpdatePlugin(id)
                notice = "Server accepted the plugin job."
            case .runtime(let name, _):
                try await api.refreshNativeUpdateRuntime(name)
                notice = "Server accepted the runtime job."
            }
            pollGeneration += 1
        } catch {
            notice = "The server did not confirm this action. Refresh to check its status before retrying."
            await load(remote: false)
        }
    }

    // Catalog row policies live with the display phase and never trigger a
    // network mutation until the user confirms the explicitly named operation.
    private func skillRow(_ skill: NativeUpdateSkill, home: String?) -> some View {
        let installed = skill.installed == true
        let canInstall = skill.bundled == true && (!installed || skill.needsUpdate == true || skill.upToDate == false)
        let badge = skill.bundled == false ? "Missing package" :
            !installed ? "Not installed" : canInstall ? "Update available" : "Up to date"
        return productRow(name: skill.name, subtitle: skill.blurb,
                          meta: installed ? (home.map { "Installed in " + $0 }) : "Agent skill package",
                          badge: badge, tint: installed && !canInstall ? .green : .blue, symbol: "sparkle") {
            if canInstall {
                operationButton(.skill(skill.name, updating: installed), label: installed ? "Update" : "Get")
            } else if installed, let id = skill.contentID(home: home) {
                Button("Open") { destination = .skill(id: id, name: skill.name) }
                    .accessibilityIdentifier("updates-skill-open-" + skill.name)
            }
        }
    }

    private func pluginRow(_ id: String, _ plugin: NativeUpdatePlugin, staging: Bool) -> some View {
        let installed = plugin.installed == true
        let waiting = plugin.awaitingStage(stageEnabled: staging)
        let running = plugin.install?.isRunning == true
        let hasAction = plugin.isStaged || plugin.hasUpdate == true || !installed
        let phase = jobLabel(plugin.install)
        let badge = running ? phase ?? "Installing" : waiting ? "Preparing" :
            plugin.install?.status == "failed" ? "Failed" : plugin.isStaged ? "Ready" :
            plugin.hasUpdate == true ? "Update available" : installed ? "Installed" : "Not installed"
        let versions = versionsLine(local: plugin.localVersion, remote: plugin.remoteVersion)
        let meta = [versions, plugin.execAbs, jobDetail(plugin.install)].compactMap { $0 }.joined(separator: "\n")
        return productRow(name: plugin.meta?.label ?? id, subtitle: plugin.meta?.blurb,
                          meta: meta, badge: badge, tint: installed && !hasAction ? .green : .blue,
                          symbol: "powerplug.fill") {
            if running || waiting {
                ProgressView().controlSize(.small).accessibilityLabel(badge)
            } else if hasAction {
                operationButton(.plugin(id, updating: installed), label: installed ? "Update" : "Get")
            } else {
                Button("Open") { destination = .plugin(id) }
                    .accessibilityIdentifier("updates-plugin-open-" + id)
            }
        }
    }

    private func runtimeRow(_ name: String, _ runtime: NativeUpdateRuntime, packaged: Bool) -> some View {
        let system = runtime.source == "system"
        let installed = system || runtime.source == "fetched"
        let available = runtime.source == "fetched" && runtime.localVersion != nil &&
            runtime.remoteVersion != nil && runtime.localVersion != runtime.remoteVersion
        let running = runtime.install?.isRunning == true
        let badge = running ? jobLabel(runtime.install) ?? "Installing" : system ? "System" : available ? "Update available" :
            installed ? "Managed" : runtime.install?.status == "failed" ? "Failed" : "Not installed"
        let meta = [versionsLine(local: runtime.version ?? runtime.localVersion, remote: runtime.remoteVersion),
                    jobDetail(runtime.install)].compactMap { $0 }.joined(separator: "\n")
        return productRow(name: name, subtitle: runtime.path, meta: meta,
                          badge: badge, tint: installed && !available ? .green : .blue,
                          symbol: "terminal.fill") {
            if running {
                ProgressView().controlSize(.small).accessibilityLabel(badge)
            } else if !packaged, runtime.onPath != true, let url = runtime.officialInstallURL {
                Link("Install guide", destination: url)
            } else if packaged && (!installed || available) {
                operationButton(.runtime(name, updating: available), label: available ? "Update" : "Get")
            } else if let path = runtime.path, !path.isEmpty {
                Button("Path") {
                    UIPasteboard.general.string = path
                    notice = "Copied the server path for \(name)."
                }
                .accessibilityHint("Copies the executable path")
                .accessibilityIdentifier("updates-runtime-path-" + name)
            }
        }
    }

    private func operationButton(_ operation: Operation, label: String) -> some View {
        Button(active == operation ? "Starting…" : label) { pending = operation }
            .disabled(active != nil || expectedRestartVersion != nil)
    }

    private func versionsLine(local: String?, remote: String?) -> String? {
        let parts = [local.map { "Installed " + $0 }, remote.map { "Remote " + $0 }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func jobLabel(_ job: NativeUpdateJob?) -> String? {
        guard let job, let phase = job.phase ?? job.status else { return nil }
        return phase.replacingOccurrences(of: "-", with: " ").capitalized
    }

    private func jobDetail(_ job: NativeUpdateJob?) -> String? {
        guard let job else { return nil }
        let progress = job.progressPct.flatMap { value in
            value.isFinite ? "\(Int(max(0, min(100, value))))%" : nil
        }
        let parts = [jobLabel(job), progress, job.error ?? job.message].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
#endif
