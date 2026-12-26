import Foundation
import SwiftUI

// These projections intentionally omit upstream credentials, header overrides,
// plaintext token keys, and raw server error bodies. Never persist admin data.
private struct GatewayOverview: Decodable {
    struct Totals: Decodable {
        let requests: Int
        let okRequests: Int
        let totalTokens: Int
        let costMicrousd: Int
        let avgLatencyMs: Double
        let usageMissing: Int
    }
    struct Ranked: Decodable {
        let model: String?
        let channelId: String?
        let requests: Int
        let totalTokens: Int
        let costMicrousd: Int
    }
    let hours: Int
    let totals: Totals
    let topModels: [Ranked]
    let topChannels: [Ranked]
    let channels: Int
    let tokens: Int
    let pricing: Int
}
private struct GatewayChannel: Decodable, Identifiable {
    let id: String
    let name: String
    let type: String
    let status: String
    let group: String
    let models: [String]
    let keyCount: Int
    let responseTime: Int
    let priority: Int
    let weight: Int
    let authType: String?
}
private struct GatewayToken: Decodable, Identifiable {
    let id: String
    let name: String
    let status: String
    let group: String
    let unlimitedQuota: Bool
    let remainQuotaMicrousd: Int
    let spentMicrousd: Int
    let expiredTime: Double
    let rpmLimit: Int
    let tpmLimit: Int
    let maxConcurrency: Int
    let modelLimits: [String]
}
private struct GatewayPrice: Decodable, Identifiable {
    let modelName: String
    let quotaType: String
    let modelRatio: Double
    let modelPrice: Double
    let completionRatio: Double
    let cacheRatio: Double
    var id: String { modelName }
}
private struct GatewayLog: Decodable, Identifiable {
    let id: String
    let createdAt: Double
    let model: String
    let channelId: String
    let status: String
    let httpStatus: Int
    let latencyMs: Int
    let totalTokens: Int
    let costMicrousd: Int
}
private struct GatewayChannelList: Decodable { let channels: [GatewayChannel] }
private struct GatewayTokenList: Decodable { let tokens: [GatewayToken] }
private struct GatewayPriceList: Decodable { let pricing: [GatewayPrice] }
private struct GatewayLogList: Decodable { let logs: [GatewayLog] }

private enum GatewaySection: String, CaseIterable, Identifiable {
    case overview, channels, tokens, pricing, logs
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: "Dashboard"
        case .channels: "Channels"
        case .tokens: "Tokens"
        case .pricing: "Model Pricing"
        case .logs: "Logs"
        }
    }
    var icon: String {
        switch self {
        case .overview: "chart.bar.xaxis"
        case .channels: "point.3.connected.trianglepath.dotted"
        case .tokens: "key.horizontal"
        case .pricing: "dollarsign.circle"
        case .logs: "list.bullet.rectangle"
        }
    }
}

private extension TaskManagerAPI {
    func gatewayRead<Value: Decodable>(_ section: GatewaySection, query: [URLQueryItem] = []) async throws -> Value {
        // The scoped transport binds the request to this exact configured
        // origin and the existing admin session. No credentials in URLs,
        // arbitrary plugin paths, Bridge cache, or external redirects.
        if hasResourceRouter { guard await normalRouteAvailable() else { throw URLError(.notConnectedToInternet) } }
        guard let scope = ScopedPluginRoute(base: baseURL, title: "New API", pluginID: "new-api"),
              let endpoint = URL(string: "api/admin/" + section.rawValue, relativeTo: scope.entry),
              var parts = URLComponents(url: endpoint.absoluteURL, resolvingAgainstBaseURL: false) else { throw Failure.invalidURL }
        parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url, scope.allowsSettingsToken(url, method: "GET") else { throw Failure.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(ScopedPluginRoute.managedAdminMarker, forHTTPHeaderField: "X-Settings-Token")
        let result = try await scopedPluginResponse(request, route: scope)
        guard (200..<300).contains(result.status) else { throw Failure.http(result.status) }
        guard result.body.count <= 8 * 1024 * 1024 else { throw Failure.invalidResponse }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Value.self, from: result.body)
    }
}

struct NewAPIWorkspace: View {
    let api: TaskManagerAPI
    let route: ScopedPluginRoute
    let close: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var section: GatewaySection = .overview
    @State private var hours = 24
    @State private var overview: GatewayOverview?
    @State private var channels: [GatewayChannel]?
    @State private var tokens: [GatewayToken]?
    @State private var pricing: [GatewayPrice]?
    @State private var logs: [GatewayLog]?
    @State private var hasMoreLogs = false
    @State private var logOffset = 0
    @State private var search = ""
    @State private var loading = false
    @State private var error: String?
    @State private var locked = false
    @State private var generation = UUID()
    @State private var showUnlock = false
    @State private var key = ""
    @State private var unlockError: String?
    @State private var unlocking = false
    @FocusState private var adminKeyFocused: Bool
    @State private var webManagement = false

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let wide = geometry.size.width >= 700 && sizeClass != .compact
                HStack(spacing: 0) {
                    if wide {
                        List {
                            Section("New API") {
                                ForEach(GatewaySection.allCases) { item in
                                    Button {
                                        select(item)
                                    } label: {
                                        Label(item.title, systemImage: item.icon)
                                            .foregroundStyle(.primary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 10)
                                            .frame(minHeight: 44)
                                            .background(item == section ? Color.accentColor.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .listRowBackground(Color.clear)
                                    .listRowSeparator(.hidden)
                                    .listRowInsets(EdgeInsets(top: 3, leading: 12, bottom: 3, trailing: 12))
                                    .accessibilityAddTraits(item == section ? .isSelected : [])
                                    .accessibilityIdentifier("new-api-section-" + item.rawValue)
                                }
                            }
                        }
                        .listStyle(.sidebar)
                        .frame(width: min(280, geometry.size.width * 0.29))
                        Divider()
                    }
                    VStack(spacing: 0) {
                        if !wide {
                            HStack {
                                Menu {
                                    ForEach(GatewaySection.allCases) { item in
                                        Button { select(item) } label: {
                                            Label(item.title, systemImage: item == section ? "checkmark" : item.icon)
                                        }
                                        .accessibilityIdentifier("new-api-section-" + item.rawValue)
                                    }
                                } label: {
                                    Label(section.title, systemImage: section.icon)
                                        .font(.headline)
                                }
                                .accessibilityIdentifier("new-api-section-menu")
                                Spacer()
                            }
                            .padding(.horizontal, 20).padding(.vertical, 12)
                        }
                        content(wide: wide)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(Color(uiColor: .systemGroupedBackground))
            }
            .navigationTitle("New API")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark", action: close) }
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }
                        .disabled(loading).accessibilityIdentifier("new-api-refresh")
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Admin Authentication", systemImage: "lock.shield") { showUnlock = true }
                        Button("Advanced Management (Web)", systemImage: "globe") { webManagement = true }
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("New API options") }
                }
            }
            .task(id: section) { await load() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await load() } }
            }
            .sheet(isPresented: $showUnlock, onDismiss: { key = ""; unlockError = nil }) { authentication }
            // All complex management workflows remain reachable, without
            // automatically opening a WebView for the native plugin entry.
            .fullScreenCover(isPresented: $webManagement, onDismiss: { Task { await load() } }) {
                PluginWebPage(route: route, api: api)
            }
        }.accessibilityIdentifier("new-api-native")
    }

    private func select(_ item: GatewaySection) {
        guard section != item else { return }
        generation = UUID()
        search = ""; error = nil; locked = false; loading = false
        section = item
    }

    @ViewBuilder private func content(wide: Bool) -> some View {
        if locked {
            ContentUnavailableView {
                Label("Admin Authentication", systemImage: "lock.shield")
            } description: {
                Text("Unlock the configured Task Manager server to view New API.")
            } actions: {
                Button("Unlock") { showUnlock = true }.buttonStyle(.borderedProminent).accessibilityIdentifier("new-api-unlock-open")
            }
        } else if !hasContent && loading {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(0..<4) { _ in
                    VStack(alignment: .leading, spacing: 10) {
                        RoundedRectangle(cornerRadius: 5).frame(width: 132, height: 15)
                        RoundedRectangle(cornerRadius: 5).frame(height: 26)
                    }
                    .foregroundStyle(Color.secondary.opacity(0.14))
                    .padding(18).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                }
                Spacer()
            }.padding(20).accessibilityLabel("Loading New API")
        } else if !hasContent, let error {
            ContentUnavailableView {
                Label("Couldn’t load New API", systemImage: "exclamationmark.triangle")
            } description: { Text(error) } actions: {
                Button("Retry") { Task { await load() } }.buttonStyle(.borderedProminent)
            }
        } else {
            List {
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary) }
                }
                switch section {
                case .overview: if let overview { dashboard(overview, wide: wide) }
                case .channels: channelRows
                case .tokens: tokenRows
                case .pricing: priceRows
                case .logs: logRows
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await load() }
            .accessibilityIdentifier("new-api-content-" + section.rawValue)
        }
    }

    private var hasContent: Bool {
        switch section {
        case .overview: overview != nil
        case .channels: channels != nil
        case .tokens: tokens != nil
        case .pricing: pricing != nil
        case .logs: logs != nil
        }
    }

    @ViewBuilder private func dashboard(_ value: GatewayOverview, wide: Bool) -> some View {
        Section {
            Picker("Period", selection: $hours) {
                Text("24 hours").tag(24)
                Text("7 days").tag(168)
                Text("30 days").tag(720)
            }.onChange(of: hours) { _, _ in Task { await load(replace: true) } }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .leading), count: dynamicType.isAccessibilitySize ? 1 : wide ? 3 : 2), alignment: .leading, spacing: 18) {
                metric("Requests", value.totals.requests.formatted(), "arrow.up.arrow.down")
                metric("Success", value.totals.requests > 0 ?
                       (Double(value.totals.okRequests) / Double(value.totals.requests)).formatted(.percent.precision(.fractionLength(0...1))) : "—", "checkmark.circle")
                metric("Tokens", value.totals.totalTokens.formatted(), "number")
                metric("Cost", money(value.totals.costMicrousd), "dollarsign.circle")
                metric("Avg. latency", value.totals.avgLatencyMs.formatted(.number.precision(.fractionLength(0))) + " ms", "timer")
                metric("Missing usage", value.totals.usageMissing.formatted(), "exclamationmark.circle")
            }.padding(.vertical, 8)
            .accessibilityIdentifier("new-api-overview-metrics")
        } header: { Text("Usage and cost") }
        Section("Gateway") {
            summaryLink(.channels, count: value.channels)
            summaryLink(.tokens, count: value.tokens)
            summaryLink(.pricing, count: value.pricing)
        }
        Section("Top models") { rankings(value.topModels) }
        Section("Top channels") { rankings(value.topChannels) }
    }

    private func metric(_ name: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(name, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit()).minimumScaleFactor(0.75)
        }.accessibilityElement(children: .combine)
    }
    private func summaryLink(_ item: GatewaySection, count: Int) -> some View {
        Button { select(item) } label: {
            HStack { Label(item.title, systemImage: item.icon); Spacer(); Text(count.formatted()).foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                .foregroundStyle(.primary)
        }.buttonStyle(.plain)
    }
    @ViewBuilder private func rankings(_ rows: [GatewayOverview.Ranked]) -> some View {
        if rows.isEmpty { Text("No recent activity").foregroundStyle(.secondary) }
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            VStack(alignment: .leading, spacing: 5) {
                Text(row.model ?? row.channelId ?? "—").font(.headline)
                Text("\(row.requests.formatted()) requests · \(row.totalTokens.formatted()) tokens · \(money(row.costMicrousd))")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 3)
        }
    }

    @ViewBuilder private var channelRows: some View {
        Section {
            TextField("Search channels", text: $search)
            if let channels, channels.isEmpty { Text("No channels").foregroundStyle(.secondary) }
            ForEach((channels ?? []).filter { matches($0.name, $0.id, $0.group) }) { channel in
                NavigationLink {
                    List {
                        Section("Configuration") {
                            LabeledContent("Status", value: channel.status)
                            LabeledContent("Type", value: channel.type)
                            LabeledContent("Group", value: channel.group)
                            LabeledContent("Priority", value: channel.priority.formatted())
                            LabeledContent("Weight", value: channel.weight.formatted())
                            LabeledContent("Configured keys", value: channel.keyCount.formatted())
                            LabeledContent("Authentication", value: channel.authType ?? "—")
                        }
                        Section("Models") { ForEach(Array(channel.models.enumerated()), id: \.offset) { _, model in Text(model) } }
                        Section { Button("Advanced Management (Web)") { webManagement = true } }
                    }.navigationTitle(channel.name)
                } label: {
                    record(channel.name, subtitle: "\(channel.group) · \(channel.models.count) models · \(channel.responseTime) ms", status: channel.status)
                }.accessibilityIdentifier("new-api-channel-" + channel.id)
            }
        } header: { Text("Channels") }
    }

    @ViewBuilder private var tokenRows: some View {
        Section {
            TextField("Search tokens", text: $search)
            if let tokens, tokens.isEmpty { Text("No tokens").foregroundStyle(.secondary) }
            ForEach((tokens ?? []).filter { matches($0.name, $0.group) }) { token in
                NavigationLink {
                    List {
                        Section("Quota") {
                            LabeledContent("Status", value: token.status)
                            LabeledContent("Group", value: token.group.isEmpty ? "—" : token.group)
                            LabeledContent("Remaining", value: token.unlimitedQuota ? "Unlimited" : money(token.remainQuotaMicrousd))
                            LabeledContent("Spent", value: money(token.spentMicrousd))
                            LabeledContent("Expires", value: token.expiredTime <= 0 ? "Never" : Date(timeIntervalSince1970: token.expiredTime).formatted())
                        }
                        Section("Limits") {
                            LabeledContent("RPM", value: token.rpmLimit.formatted())
                            LabeledContent("TPM", value: token.tpmLimit.formatted())
                            LabeledContent("Concurrency", value: token.maxConcurrency.formatted())
                            ForEach(Array(token.modelLimits.enumerated()), id: \.offset) { _, model in Text(model) }
                        }
                        Section { Button("Advanced Management (Web)") { webManagement = true } }
                    }.navigationTitle(token.name)
                } label: {
                    record(token.name, subtitle: token.unlimitedQuota ? "Unlimited quota" : "Remaining " + money(token.remainQuotaMicrousd), status: token.status)
                }.accessibilityIdentifier("new-api-token-" + token.id)
            }
        } header: { Text("Tokens") }
    }

    @ViewBuilder private var priceRows: some View {
        Section {
            TextField("Search models", text: $search)
            if let pricing, pricing.isEmpty { Text("No model prices").foregroundStyle(.secondary) }
            ForEach((pricing ?? []).filter { matches($0.modelName) }) { price in
                NavigationLink {
                    List {
                        LabeledContent("Quota type", value: price.quotaType)
                        LabeledContent("Model ratio", value: price.modelRatio.formatted())
                        LabeledContent("Model price", value: price.modelPrice.formatted(.currency(code: "USD")))
                        LabeledContent("Completion ratio", value: price.completionRatio.formatted())
                        LabeledContent("Cache ratio", value: price.cacheRatio.formatted())
                        Button("Advanced Management (Web)") { webManagement = true }
                    }.navigationTitle(price.modelName)
                } label: {
                    record(price.modelName, subtitle: "Ratio " + price.modelRatio.formatted(), status: price.quotaType)
                }
            }
        } header: { Text("Model pricing") }
    }

    @ViewBuilder private var logRows: some View {
        Section {
            if let logs, logs.isEmpty { Text("No recent requests").foregroundStyle(.secondary) }
            ForEach(logs ?? []) { log in
                NavigationLink {
                    List {
                        LabeledContent("Status", value: log.status)
                        LabeledContent("HTTP", value: log.httpStatus.formatted())
                        LabeledContent("Channel", value: log.channelId)
                        LabeledContent("Tokens", value: log.totalTokens.formatted())
                        LabeledContent("Latency", value: "\(log.latencyMs) ms")
                        LabeledContent("Cost", value: money(log.costMicrousd))
                        LabeledContent("Time", value: Date(timeIntervalSince1970: log.createdAt).formatted())
                    }.navigationTitle(log.model.isEmpty ? "Request" : log.model)
                } label: {
                    record(log.model.isEmpty ? "Request" : log.model, subtitle: Date(timeIntervalSince1970: log.createdAt).formatted(date: .abbreviated, time: .shortened) + " · \(log.latencyMs) ms · " + money(log.costMicrousd), status: log.status)
                }
            }
            if hasMoreLogs {
                Button("Load More") { Task { await load(more: true) } }.disabled(loading)
            }
        } header: { Text("Recent requests · \(hours) hours") }
    }

    private func record(_ title: String, subtitle: String, status: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline)
            Text(status).font(.subheadline)
                .foregroundStyle(["active", "ok"].contains(status.lowercased()) ? Color.green : Color.secondary)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
    }
    private func matches(_ values: String...) -> Bool {
        search.isEmpty || values.contains { $0.localizedCaseInsensitiveContains(search) }
    }
    private func money(_ microusd: Int) -> String {
        (Double(microusd) / 1_000_000).formatted(.currency(code: "USD").precision(.fractionLength(2...6)))
    }

    private var authentication: some View {
        NavigationStack {
            Form {
                SecureField("Admin key", text: $key).textContentType(.password)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("new-api-admin-key")
                    .focused($adminKeyFocused).submitLabel(.go)
                    .onSubmit { Task { await unlock() } }
                if api.baseURL.scheme == "http" { Text("HTTP is not encrypted. Use only a trusted network.").foregroundStyle(.orange) }
                if let unlockError { Text(unlockError).foregroundStyle(.secondary) }
                Text("The key is sent only to the configured Task Manager server.").font(.footnote).foregroundStyle(.secondary)
            }.navigationTitle("Admin Authentication").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showUnlock = false }.disabled(unlocking) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Unlock") { Task { await unlock() } }.disabled(key.isEmpty || unlocking).accessibilityIdentifier("new-api-unlock-submit")
                    }
                }
        }
    }

    @MainActor private func unlock() async {
        guard !key.isEmpty, !unlocking else { return }
        let password = key; key = ""; unlocking = true; unlockError = nil; adminKeyFocused = false
        defer { unlocking = false }
        do {
            if api.hasResourceRouter { guard await api.normalRouteAvailable() else { throw URLError(.notConnectedToInternet) } }
            let token = try await api.nativeSettingsUnlock(password)
            await api.privilegeSession.installSettingsToken(token)
            showUnlock = false
            await load(replace: true)
        } catch { unlockError = "Couldn’t unlock the configured server. Check the connection and key." }
    }

    @MainActor private func load(more: Bool = false, replace: Bool = false) async {
        guard !loading || replace else { return }
        let current = UUID(); generation = current; loading = true; error = nil
        let selected = section
        let range = hours
        defer { if generation == current { loading = false } }
        do {
            switch selected {
            case .overview:
                let result: GatewayOverview = try await api.gatewayRead(.overview, query: [.init(name: "hours", value: String(range))])
                guard current == generation, !Task.isCancelled else { return }; overview = result
            case .channels:
                let result: GatewayChannelList = try await api.gatewayRead(.channels)
                guard current == generation, !Task.isCancelled else { return }; channels = result.channels
            case .tokens:
                let result: GatewayTokenList = try await api.gatewayRead(.tokens)
                guard current == generation, !Task.isCancelled else { return }; tokens = result.tokens
            case .pricing:
                let result: GatewayPriceList = try await api.gatewayRead(.pricing)
                guard current == generation, !Task.isCancelled else { return }; pricing = result.pricing
            case .logs:
                let result: GatewayLogList = try await api.gatewayRead(.logs, query: [
                    .init(name: "limit", value: "100"), .init(name: "offset", value: String(more ? logOffset : 0)), .init(name: "hours", value: String(range))])
                guard current == generation, !Task.isCancelled else { return }
                let old = more ? logs ?? [] : []
                var seen = Set(old.map(\.id))
                logs = old + result.logs.filter { seen.insert($0.id).inserted }
                logOffset = (more ? logOffset : 0) + result.logs.count
                hasMoreLogs = result.logs.count == 100 && logOffset < 1000 && (logs?.count ?? 0) > old.count
            }
            locked = false
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            if case TaskManagerAPI.Failure.http(401) = error {
                overview = nil; channels = nil; tokens = nil; pricing = nil; logs = nil; logOffset = 0; hasMoreLogs = false
                locked = true
            } else {
                self.error = "New API is unavailable on the normal server connection. Retry when connected."
            }
        }
    }
}
