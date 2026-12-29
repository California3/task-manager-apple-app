import Foundation
import Security
import SwiftUI

struct ServerSettings: View {
    let currentAddress: String
    let allowCancel: Bool
    let tailnet: EmbeddedTailnetController
    let initialError: String?
    let profileSync: ServerProfileSync
    var activeMode: () async -> String? = { nil }
    var activeMetrics: () async -> BridgeClientMetrics? = { nil }
    var clearLocalCache: () async -> Void = {}
    let onConnect: (TaskManagerAPI, ServerRoute) -> Void
    let onDemo: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage("taskManagerProfiles") private var profileData = Data()
    private var profiles: [String] {
        var saved = (try? JSONDecoder().decode([String].self, from: profileData)) ?? []
        if !currentAddress.isEmpty && !saved.contains(currentAddress) { saved.append(currentAddress) }
        return saved
    }
    private var cloudProfiles: [CloudServerProfile] {
        guard profileSync.enabled else { return [] }
        let local = (try? ServerRouteBook.load()).map { book in
            profiles.compactMap { CloudServerProfile.saved(address: $0, book: book) }
        } ?? []
        return CloudServerProfile.visibleCloud(profileSync.profiles, locals: local)
    }
    @State private var selectedCloudProfile: CloudServerProfile?
    @State private var address = ""
    @State private var route: ServerRoute = .direct
    @State private var connectionSelection: ServerConnectionSelection = .normal
    @State private var routeReadable = true
    @State private var proxyHost = ""
    @State private var proxyPort = ""
    @State private var proxyUsername = ""
    @State private var proxyPassword = ""
    @State private var executorPassword = ""
    @State private var gatewayToken = ""
    @State private var token = ""
    @State private var adminKey = ""
    @State private var executorsAuth = ""
    @State private var loadedPrivilegeScope: String?
    @State private var hadAdminField = false
    @State private var hadExecutorsField = false
    @State private var authenticationExpanded = false
    @State private var adminExpanded = false
    @State private var executorsExpanded = false
    @State private var testing = false
    @State private var provisionalTailnet = false
    @State private var showLicenses = false
    @State private var submitted = false
    @State private var error: String?
    @State private var bridgeCandidates: [BridgeAvailability] = []
    @State private var displayedMode: String? = nil
    @State private var supportsDiagnostics = false
    @State private var bridgeLoading = false
    @State private var bridgeLookupFailed = false
    @State private var bridgeRefreshRevision = 0
    @State private var bridgeBadgesRefreshedAt: Date?
    @State private var bridgePending: [BridgeJournalEntry] = []
    @State private var pendingResolution: BridgeJournalEntry?
    @State private var bridgePendingNotice: String?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case address, token, proxyHost, proxyPort, proxyUser, proxyPassword, executorPassword, gatewayToken, adminKey, executorsAuth }
    private var proxySettings: ServerProxySettings {
        .init(host: proxyHost, port: proxyPort, username: proxyUsername)
    }
    private var credentialProfile: CloudServerProfile? {
        guard let url = try? TaskManagerAPI.serverURL(address) else { return nil }
        return CloudServerProfile(address: url.absoluteString, route: route,
                                  proxy: route.isProxy ? proxySettings : nil).validated
    }
    private var canConnect: Bool {
        guard !testing, routeReadable, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if connectionSelection == .bridge { return BridgeMobileConnection.eligibleProfile(credentialProfile, sync: profileSync) != nil }
        if route == .tailscale { return tailnet.phase == .ready }
        if route == .executorLock {
            guard let url = try? TaskManagerAPI.serverURL(address), ExecutorProxyAddress(url) != nil else { return false }
            return !executorPassword.isEmpty
        }
        if route.isProxy { return (try? proxySettings.configuration(route: route, password: proxyPassword)) != nil }
        return true
    }

    private var selectedBridgeProfile: CloudServerProfile? {
        return BridgeMobileConnection.eligibleProfile(credentialProfile, sync: profileSync) ??
            BridgeMobileConnection.legacyReconciliationProfile(credentialProfile, sync: profileSync)
    }

    private func bridges(for profile: CloudServerProfile) -> [BridgeAvailability] {
        bridgeCandidates.filter { $0.route == profile.bridgeIdentity }
            .sorted { $0.lastSeen > $1.lastSeen }
    }

    private func bridgeOnline(_ profile: CloudServerProfile) -> Bool {
        bridges(for: profile).contains { $0.available(at: Date(), for: .health) }
    }

    private func bridgeLabel(_ server: String) -> Bool {
        guard connectionSelection == .bridge, let book = try? ServerRouteBook.load(),
              let local = CloudServerProfile.saved(address: server, book: book),
              let profile = BridgeMobileConnection.eligibleProfile(local, sync: profileSync) else { return false }
        return bridgeOnline(profile)
    }

    private var diagnosticsFixture: Bool {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        #if targetEnvironment(macCatalyst)
        guard Bundle.main.bundleIdentifier == "com.california3.taskmanager.catalystqa" else { return false }
        #endif
        return ProcessInfo.processInfo.environment["TM_UI_BRIDGE_METRICS_FIXTURE"] == "1"
        #else
        false
        #endif
    }

    @MainActor private func diagnosticMetrics() async -> BridgeClientMetrics? {
        if diagnosticsFixture {
            var fixture = BridgeClientMetrics()
            fixture.memoryHits = 17; fixture.diskHits = 4
            fixture.cloudHits = 3; fixture.cloudReads = 3; fixture.cloudRecords = 9
            fixture.cloudBytes = 24000; fixture.reusedChunks = 12
            fixture.lastFetchMS = 480; fixture.lastCacheAgeSeconds = 2
            fixture.lastUpdated = Date(); fixture.diskEntries = 5; fixture.diskBytes = 89000
            return fixture
        }
        return await activeMetrics()
    }

    @MainActor private func diagnosticMode() async -> String? {
        if diagnosticsFixture { return "bridged" }
        return await activeMode()
    }

    @ViewBuilder
    private var bridgeSection: some View {
        if connectionSelection == .bridge || !bridgePending.isEmpty,
           let profile = selectedBridgeProfile {
            let hosts = bridges(for: profile)
            Section {
                if connectionSelection == .bridge {
                HStack(spacing: 8) {
                    Text("Bridge")
                    Spacer(minLength: 8)
                    if bridgeOnline(profile) {
                        Label("Available", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if bridgeLoading {
                        ProgressView().controlSize(.small)
                    } else if bridgeLookupFailed {
                        Label("Check failed", systemImage: "icloud.slash").foregroundStyle(.secondary)
                    } else {
                        Label(hosts.isEmpty ? "Not enabled" : "Offline", systemImage: "icloud.slash")
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("server-bridge-availability")
                if profile.address == currentAddress, let displayedMode {
                    LabeledContent("Current connection", value: displayedMode.capitalized)
                        .accessibilityIdentifier("server-bridge-mode")
                }
                if (profile.address == currentAddress || diagnosticsFixture), supportsDiagnostics {
                    NavigationLink {
                        MobileBridgeDiagnosticsView(metrics: { await diagnosticMetrics() },
                                                    mode: { await diagnosticMode() },
                                                    clearCache: clearLocalCache)
                    } label: {
                        Label("Bridge Diagnostics", systemImage: "waveform.path.ecg")
                    }
                    .accessibilityIdentifier("server-bridge-diagnostics")
                }
                ForEach(hosts, id: \.bridgeID) { host in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(host.hostName ?? "Mac Bridge").font(.subheadline.weight(.medium))
                            Text(host.enabled ? "Last seen " + host.lastSeen.formatted(.relative(presentation: .named)) : "Disabled")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: host.available(at: Date(), for: .health) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(host.available(at: Date(), for: .health) ? Color.green : Color.secondary)
                    }
                }
                }
                ForEach(bridgePending.filter { $0.ticket.route.serverID == profile.resolvedServerUUID }) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Label(entry.phase == .uncertain ? "Outcome not confirmed" : "Pending Bridge operation",
                              systemImage: entry.phase == .uncertain ? "exclamationmark.circle" : "clock")
                            .font(.subheadline.weight(.medium))
                        Text(entry.ticket.created.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                        if entry.phase == .uncertain {
                            Button("Resolve after checking the server…") { pendingResolution = entry }
                                .font(.footnote)
                        } else {
                            Button(entry.phase == .prepared ? "Remove unsent operation" : "Check outcome") {
                                Task {
                                    do {
                                        try await BridgeMobileConnection.reconcile(entry, sync: profileSync)
                                        bridgePending = await BridgeMobileConnection.pending(for: profile, sync: profileSync)
                                    } catch { bridgePendingNotice = error.localizedDescription }
                                }
                            }.font(.footnote)
                        }
                    }
                    .accessibilityIdentifier("server-bridge-pending")
                }
            } header: { Text("iCloud Bridge") }
            footer: {
                Text(connectionSelection == .bridge
                     ? "Bridge is the selected connection. It never switches to the normal route automatically. Cached data may be shown while offline; writes require a server acknowledgement."
                     : "Previous Bridge operations must be reconciled without resending them.")
            }
        }
    }

    @MainActor private func monitorBridge() async {
        while !Task.isCancelled {
            displayedMode = await activeMode()
            supportsDiagnostics = await diagnosticMetrics() != nil
            if let selectedBridgeProfile {
                bridgePending = await BridgeMobileConnection.pending(for: selectedBridgeProfile, sync: profileSync)
            } else { bridgePending = [] }
            if connectionSelection == .bridge && profileSync.enabled && BridgeMobileConnection.canDiscover {
                if let selected = selectedBridgeProfile {
                    bridgeLoading = !bridgeOnline(selected)
                    do {
                        let candidates = try await BridgeMobileConnection.discover(selected, sync: profileSync)
                        guard !Task.isCancelled else { return }
                        bridgeCandidates.removeAll { $0.route == selected.bridgeIdentity }
                        bridgeCandidates += candidates
                        bridgeLookupFailed = false
                    } catch {
                        guard !Task.isCancelled else { return }
                        // Keep a recently verified heartbeat during a transient query failure.
                        bridgeLookupFailed = true
                    }
                    bridgeLoading = false
                }
                // Opportunistic badges for other saved servers; do not let an
                // unrelated lookup obscure the selected profile's actual status.
                if bridgeBadgesRefreshedAt.map({ Date().timeIntervalSince($0) >= 60 }) ?? true {
                    let selected = selectedBridgeProfile?.bridgeIdentity
                    if let candidates = try? await BridgeMobileConnection.discoverAll(sync: profileSync, excluding: selected),
                       !Task.isCancelled {
                        bridgeCandidates = bridgeCandidates.filter { $0.route == selected } +
                            candidates.filter { $0.route != selected }
                        bridgeBadgesRefreshedAt = Date()
                    }
                }
            } else { bridgeCandidates = []; bridgeLoading = false; bridgeLookupFailed = false }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !profiles.isEmpty || !cloudProfiles.isEmpty {
                        Menu {
                            ForEach(profiles, id: \.self) { server in
                                Button {
                                    focusedField = nil
                                    selectedCloudProfile = nil
                                    address = server
                                    loadCredential(for: server)
                                    loadRoute(for: server, legacyDefault: true)
                                    loadPrivileges()
                                } label: {
                                    if server == address {
                                        Label(server, systemImage: "checkmark")
                                    } else if bridgeLabel(server) {
                                        Label(server, systemImage: "icloud.and.arrow.up")
                                    } else {
                                        Text(server)
                                    }
                                }
                                .accessibilityIdentifier("saved-server:" + server)
                            }
                            if !cloudProfiles.isEmpty {
                                Section("iCloud") {
                                    ForEach(cloudProfiles) { profile in
                                        Button {
                                            focusedField = nil
                                            selectedCloudProfile = profile
                                            address = profile.address
                                            loadCloudProfile(profile)
                                        } label: {
                                            Label(profile.address + " · " + profile.route.title,
                                                  systemImage: bridgeOnline(profile) ? "icloud.and.arrow.up" : "icloud")
                                        }
                                        .accessibilityIdentifier("icloud-server:" + profile.address)
                                    }
                                }
                            }
                        } label: {
                            HStack {
                                Label("Saved servers", systemImage: "server.rack")
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                    }
                    TextField("https://server.example.com", text: $address)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .address)
                        .accessibilityLabel("Server URL")
                        .onChange(of: address) { _, newAddress in
                            // Only look up a credential for an exact saved server.
                            if let selectedCloudProfile, selectedCloudProfile.address == newAddress {
                                loadCloudProfile(selectedCloudProfile)
                                return
                            }
                            selectedCloudProfile = nil
                            proxyPassword = ""
                            executorPassword = ""
                            gatewayToken = ""
                            loadCredential(for: newAddress)
                            loadRoute(for: newAddress, legacyDefault: false)
                        }
                    if TaskManagerAPI.isPlaintextHTTP(address) {
                        Label(route == .tailscale
                              ? "HTTP does not verify the server with a TLS certificate."
                              : connectionSelection == .bridge
                                ? "The Mac Bridge’s server connection uses HTTP. Use it on a trusted network."
                                : "HTTP is not encrypted. Use it on a trusted network.",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .font(.footnote)
                            .accessibilityIdentifier("server-plaintext-warning")
                    }
                } header: {
                    Text("Server")
                } footer: {
                    Text("Enter your Task Manager server’s HTTP or HTTPS address, including the port if needed.")
                }
                .disabled(testing)

                Section {
                    Picker("Connect using", selection: $connectionSelection) {
                        ForEach(ServerConnectionSelection.allCases) { choice in
                            Label(choice.title, systemImage: choice == .bridge ? "icloud" : "network").tag(choice)
                        }
                    }
                    .id(connectionSelection)
                    .accessibilityIdentifier("server-connection-selection")
                    if connectionSelection == .bridge {
                        LabeledContent("Server route used by Bridge", value: route.title)
                        if BridgeMobileConnection.eligibleProfile(credentialProfile, sync: profileSync) == nil {
                            Text("Select a matching iCloud-synced server profile before connecting through Bridge.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                    Picker("Connection", selection: $route) {
                        ForEach(ServerRoute.allCases.filter { $0 != .tailscale || tailnet.isAvailable || route == .tailscale }, id: \.self) { value in
                            Label(value.title, systemImage: value == .direct ? "network" : value == .tailscale ? "point.3.connected.trianglepath.dotted" : value == .executorLock ? "lock.shield" : "arrow.triangle.branch").tag(value)
                        }
                    }
                    .id(route)
                    .accessibilityIdentifier("server-connection-route")
                    if route == .tailscale {
                        if tailnet.isAvailable {
                            tailnetControls
                            Button("Open-source licenses") { showLicenses = true }
                        } else { Text(ServerRouteError.unavailable.localizedDescription).foregroundStyle(.secondary) }
                    }
                    if route == .executorLock {
                        SecureField("Executor Lock password", text: $executorPassword)
                            .textContentType(.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .executorPassword)
                            .accessibilityIdentifier("executor-lock-password")
                        if let url = try? TaskManagerAPI.serverURL(address),
                           let executor = ExecutorProxyAddress(url) {
                            LabeledContent("Gateway", value: executor.gateway.host ?? "")
                                .accessibilityIdentifier("executor-lock-gateway")
                        } else {
                            Text("Enter a URL ending in /api/proxy/<executor ID>/<port>.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if route.isProxy {
                        TextField("Proxy host", text: $proxyHost)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .focused($focusedField, equals: .proxyHost)
                            .accessibilityIdentifier("proxy-host")
                        TextField("Proxy port", text: $proxyPort)
                            .keyboardType(.numberPad).focused($focusedField, equals: .proxyPort)
                            .accessibilityIdentifier("proxy-port")
                        DisclosureGroup("Proxy authentication") {
                            TextField("Username", text: $proxyUsername)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .focused($focusedField, equals: .proxyUser)
                            SecureField("Password", text: $proxyPassword)
                                .focused($focusedField, equals: .proxyPassword)
                        }
                    }
                    }
                } header: {
                    Text("Connection method")
                } footer: {
                    if connectionSelection == .bridge {
                        Text("Only iCloud Bridge is used. Switch to the normal connection manually for features that require it.")
                    } else if route == .tailscale {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Only Task Manager traffic for this server uses Tailscale. Connecting registers this app as a device in your tailnet and shares connection metadata, such as its public key, network addresses and OS, with Tailscale to establish the connection.")
                            Link("Tailscale Privacy Policy", destination: URL(string: "https://tailscale.com/legal/privacy-policy")!)
                        }
                    } else if route == .executorLock {
                        Text("Unlock the gateway before connecting. The password is saved in this device’s Keychain after connection succeeds. Only use trusted gateways and executors.")
                    } else if route.isProxy {
                        Text("Only this server uses the configured proxy. If it is unavailable, the app will not connect directly.")
                    }
                }
                .disabled(testing || !routeReadable)

                Section {
                    DisclosureGroup(isExpanded: $authenticationExpanded) {
                        if route == .executorLock {
                            SecureField("Optional gateway access token", text: $gatewayToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .focused($focusedField, equals: .gatewayToken)
                                .accessibilityIdentifier("executor-gateway-token")
                        }
                        SecureField(route == .executorLock ? "Optional target access token" : "Optional access token", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .token)
                        Text(route == .executorLock
                             ? "Gateway and target server tokens are separate from the Executor Lock password."
                             : "Use the Task Manager access token if your server requires one.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } label: {
                        Label("Panel Authentication", systemImage: "lock")
                            .accessibilityIdentifier("server-authentication")
                    }
                }
                .disabled(testing)

                Section {
                    DisclosureGroup(isExpanded: $adminExpanded) {
                        SecureField("Optional Admin key", text: $adminKey)
                            .textContentType(.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .adminKey)
                            .accessibilityIdentifier("server-admin-key")
                        Text("Unlock Server Settings and supported admin-protected plugin operations automatically. Leave empty to unlock manually.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } label: {
                        Label("Admin Authentication", systemImage: "lock.shield")
                    }
                }
                .disabled(testing)

                Section {
                    DisclosureGroup(isExpanded: $executorsExpanded) {
                        SecureField("Optional Executors password", text: $executorsAuth)
                            .textContentType(.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .executorsAuth)
                            .accessibilityIdentifier("server-executors-auth")
                        Text("Unlock this server’s Executors tab automatically. This is separate from an Executor Lock gateway password.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } label: {
                        Label("Executors Authentication", systemImage: "lock.rectangle")
                    }
                }
                .disabled(testing)

                if !testing, let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("server-connection-error")
                    }
                }

                Section {
                    Toggle(isOn: Binding(get: { profileSync.enabled }, set: { profileSync.setEnabled($0) })) {
                        Label("Sync Saved Servers", systemImage: "icloud")
                    }
                    .accessibilityIdentifier("server-icloud-sync")
                    if profileSync.enabled {
                        LabeledContent("iCloud servers", value: profileSync.profiles.count.formatted())
                            .accessibilityIdentifier("server-icloud-count")
                        Button("Refresh iCloud servers", systemImage: "arrow.clockwise") {
                            profileSync.refresh()
                            bridgeBadgesRefreshedAt = nil
                            bridgeRefreshRevision += 1
                        }
                    }
                    if let message = profileSync.message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let message = profileSync.credentialMessage {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("iCloud")
                } footer: {
                    Text("Sync saved servers and authentication across your Apple devices. Passwords and tokens use iCloud Keychain, not ordinary iCloud storage. Your current connection and Tailscale device identity stay local.")
                }
                .disabled(testing)

                bridgeSection
                    .disabled(testing)

                Section {
                    Button("Open Demo Workspace", action: onDemo)
                        .disabled(testing)
                }
            }
            .frame(maxWidth: horizontalSizeClass == .regular ? 680 : .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .overlay(alignment: .center) {
                if testing {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Connecting…")
                            .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Connecting to server")
                    .accessibilityIdentifier("server-connection-loading")
                }
            }
            .navigationTitle("Connect to Server")
            .navigationBarTitleDisplayMode(horizontalSizeClass == .regular ? .inline : .automatic)
            .toolbar {
                if allowCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }.disabled(testing)
                    }
                }
            }
            .toolbar {
                if WorkspaceDesktopHost.isCatalyst {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Connect") {
                            focusedField = nil
                            Task { await connect() }
                        }
                        .disabled(!canConnect)
                        .id(canConnect)
                        .accessibilityIdentifier("Connect")
                    }
                }
            }
            .pagePrimaryAction("Connect", icon: "arrow.right",
                               enabled: canConnect, visible: !WorkspaceDesktopHost.isCatalyst) {
                focusedField = nil
                Task { await connect() }
            }
            .sheet(isPresented: $showLicenses) {
                NavigationStack {
                    ThirdPartyLicensesView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showLicenses = false }
                            }
                        }
                }
            }
            .interactiveDismissDisabled(testing)
            .onChange(of: credentialProfile?.credentialScope) { _, scope in
                if scope != loadedPrivilegeScope { loadPrivileges() }
            }
            .onChange(of: connectionSelection) { old, new in
                guard old == .bridge, new == .normal, !testing,
                      let profile = credentialProfile, profiles.contains(profile.address),
                      profileSync.credentials(for: profile) == nil else { return }
                // An unavailable iCloud account must not prevent a deliberate
                // switch back to the previously saved normal credentials.
                loadCredential(for: profile.address, forceNormal: true)
                do {
                    if profile.route.isProxy { proxyPassword = try ServerCredential.read("proxy:" + profile.address) }
                    if profile.route == .executorLock {
                        executorPassword = try ServerCredential.read("executor-lock:" + profile.address)
                        gatewayToken = try ServerCredential.read("executor-gateway:" + profile.address)
                    }
                } catch { self.error = error.localizedDescription }
                loadPrivileges()
            }
            .onChange(of: initialError) { _, message in
                if !testing, error == nil { error = message }
            }
            .confirmationDialog("Resolve this operation?", isPresented: Binding(
                get: { pendingResolution != nil }, set: { if !$0 { pendingResolution = nil } })) {
                Button("Confirmed executed") { if let entry = pendingResolution { resolve(entry, executed: true) } }
                Button("Confirmed not executed") { if let entry = pendingResolution { resolve(entry, executed: false) } }
                Button("Cancel", role: .cancel) { pendingResolution = nil }
            } message: {
                Text("Check the real server or conversation first. The Bridge will not resend this request.")
            }
            .alert("Bridge operation", isPresented: Binding(get: { bridgePendingNotice != nil },
                                                            set: { if !$0 { bridgePendingNotice = nil } })) {
                Button("OK") { bridgePendingNotice = nil }
            } message: { Text(bridgePendingNotice ?? "") }
            .task(id: "\(connectionSelection.rawValue):\(profileSync.enabled):\(credentialProfile?.credentialScope ?? ""):\(bridgeRefreshRevision)") {
                bridgeLookupFailed = false
                await monitorBridge()
            }
        }
        // A pushed diagnostics page is not an exit from the server editor.
        // Scope setup and provisional transport teardown to the entire stack.
        .onAppear {
            profileSync.refresh()
            selectedCloudProfile = nil
            address = currentAddress
            loadCredential(for: currentAddress)
            loadRoute(for: currentAddress, legacyDefault: true)
            loadPrivileges()
            if error == nil { error = initialError }
        }
        .onDisappear {
            if provisionalTailnet && !submitted { Task { await tailnet.disconnect() } }
        }
    }

    private func resolve(_ entry: BridgeJournalEntry, executed: Bool) {
        pendingResolution = nil
        Task {
            do {
                try await BridgeMobileConnection.resolve(entry, completed: executed, sync: profileSync)
                if let selectedBridgeProfile {
                    bridgePending = await BridgeMobileConnection.pending(for: selectedBridgeProfile, sync: profileSync)
                }
            } catch { bridgePendingNotice = error.localizedDescription }
        }
    }

    @ViewBuilder private var tailnetControls: some View {
        switch tailnet.phase {
        case .disconnected:
            Button("Connect to Tailscale", systemImage: "point.3.connected.trianglepath.dotted") {
                focusedField = nil
                provisionalTailnet = true
                tailnet.connect()
            }
            .accessibilityIdentifier("tailscale-start")
        case .starting:
            ProgressView("Starting Tailscale…")
                .accessibilityIdentifier("tailscale-starting")
            Button("Cancel Tailscale connection") { Task { await tailnet.disconnect() } }
        case .needsLogin(let url):
            Link(destination: url) { Label("Sign in to Tailscale", systemImage: "arrow.up.right.square") }
                .accessibilityIdentifier("tailscale-login")
            Button("Check sign-in status") { tailnet.resumeStatusPolling() }
            Button("Cancel Tailscale connection") { Task { await tailnet.disconnect() } }
        case .approval:
            Label("Waiting for device approval", systemImage: "clock")
            Button("Check approval status") { tailnet.resumeStatusPolling() }
            Button("Cancel Tailscale connection") { Task { await tailnet.disconnect() } }
        case .ready:
            Label("Tailscale connected", systemImage: "checkmark.circle")
                .accessibilityIdentifier("tailscale-ready")
            Button("Disconnect Tailscale") { Task { await tailnet.disconnect() } }
                .accessibilityIdentifier("tailscale-stop")
        case .failed:
            Label("Tailscale couldn't connect. No direct connection was used.", systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
            Button("Retry Tailscale") {
                Task { await tailnet.disconnect(); tailnet.connect() }
            }
            .accessibilityIdentifier("tailscale-retry")
        }
    }

    @MainActor private func loadCloudProfile(_ profile: CloudServerProfile) {
        // The user explicitly selected an iCloud variant. Do not reuse a
        // credential for a different route or proxy, even at the same URL.
        error = nil
        routeReadable = true
        route = profile.route
        proxyHost = profile.proxy?.host ?? ""
        proxyPort = profile.proxy?.port ?? ""
        proxyUsername = profile.proxy?.username ?? ""
        proxyPassword = ""; executorPassword = ""; gatewayToken = ""; token = ""
        authenticationExpanded = true
        if let credentials = profileSync.credentials(for: profile) {
            applySyncedCredentials(credentials)
        }
        connectionSelection = ServerConnectionSelection.saved(for: profile)
        loadPrivileges()
        if connectionSelection == .normal, route == .tailscale && !tailnet.isAvailable { error = ServerRouteError.unavailable.localizedDescription }
    }

    @MainActor private func loadRoute(for address: String, legacyDefault: Bool) {
        connectionSelection = .normal
        do {
            let book = try ServerRouteBook.load()
            routeReadable = true
            guard let url = try? TaskManagerAPI.serverURL(address) else {
                if legacyDefault { route = .direct }
                return
            }
            let savedProfile = CloudServerProfile.saved(address: url.absoluteString, book: book)
            connectionSelection = ServerConnectionSelection.saved(for: savedProfile)
            let synced = profiles.contains(url.absoluteString) ? savedProfile.flatMap { profileSync.credentials(for: $0) } : nil
            if let saved = book.savedRoute(for: url) {
                route = saved
                if saved.isProxy {
                    guard let proxy = book.proxy(for: url) else { throw ServerRouteError.invalidRouteData }
                    proxyHost = proxy.host
                    proxyPort = proxy.port
                    proxyUsername = proxy.username
                    proxyPassword = try synced?.proxyPassword ??
                        (connectionSelection == .bridge ? "" : ServerCredential.read("proxy:" + url.absoluteString))
                } else { proxyPassword = "" }
                if saved == .executorLock {
                    executorPassword = try synced?.executorPassword ??
                        (connectionSelection == .bridge ? "" : ServerCredential.read("executor-lock:" + url.absoluteString))
                    gatewayToken = try synced?.gatewayToken ??
                        (connectionSelection == .bridge ? "" : ServerCredential.read("executor-gateway:" + url.absoluteString))
                    if !gatewayToken.isEmpty { authenticationExpanded = true }
                } else {
                    executorPassword = ""; gatewayToken = ""
                }
            } else if ExecutorProxyAddress(url) != nil {
                // A pasted proxy address gets the correct route without
                // making the user enter the same gateway twice.
                route = .executorLock
            } else if legacyDefault {
                route = .direct
                proxyHost = ""; proxyPort = ""; proxyUsername = ""; proxyPassword = ""
                executorPassword = ""; gatewayToken = ""
            }
            if let synced {
                applySyncedCredentials(synced)
                // A Bridge profile uses its exact synchronized credentials,
                // not a separate locally stored normal-connection password.
                if connectionSelection == .bridge { error = nil }
            } else if connectionSelection == .bridge {
                token = ""
                error = BridgeRoutingError.bridgeUnavailable.localizedDescription
            }
            connectionSelection = ServerConnectionSelection.saved(for: credentialProfile)
            if connectionSelection == .normal, route == .tailscale, !tailnet.isAvailable { error = ServerRouteError.unavailable.localizedDescription }
        } catch {
            routeReadable = false
            self.error = error.localizedDescription
        }
    }

    @MainActor private func loadPrivileges() {
        let profile = credentialProfile
        loadedPrivilegeScope = profile?.credentialScope
        adminKey = ""; executorsAuth = ""
        hadAdminField = false; hadExecutorsField = false
        guard let profile else { return }
        let cloud = profileSync.credentials(for: profile)
        // Only exact stored transport fingerprints are eligible for automatic use.
        adminKey = cloud?.adminKey ?? (connectionSelection == .bridge ? "" : ((try? ServerCredential.read(profile.adminCredentialKey)) ?? ""))
        executorsAuth = cloud?.executorsAuth ?? (connectionSelection == .bridge ? "" : ((try? ServerCredential.read(profile.executorsCredentialKey)) ?? ""))
        hadAdminField = cloud?.adminKey != nil || !adminKey.isEmpty
        hadExecutorsField = cloud?.executorsAuth != nil || !executorsAuth.isEmpty
        if !adminKey.isEmpty { adminExpanded = true }
        if !executorsAuth.isEmpty { executorsExpanded = true }
    }

    @MainActor private func applySyncedCredentials(_ credentials: CloudServerCredentialSet) {
        token = credentials.token
        proxyPassword = credentials.proxyPassword
        executorPassword = credentials.executorPassword
        gatewayToken = credentials.gatewayToken
        if !token.isEmpty || !gatewayToken.isEmpty { authenticationExpanded = true }
    }

    @MainActor private func loadCredential(for server: String, forceNormal: Bool = false) {
        error = nil
        token = ""
        guard profiles.contains(server) else { return }
        if !forceNormal, let book = try? ServerRouteBook.load(),
           ServerConnectionSelection.saved(for: CloudServerProfile.saved(address: server, book: book)) == .bridge {
            return
        }
        do {
            token = try ServerCredential.read(server)
            if !token.isEmpty { authenticationExpanded = true }
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor private func connect() async {
        guard !testing else { return }
        guard canConnect else {
            error = "Check the selected connection and server configuration before connecting."
            return
        }
        testing = true
        error = nil
        defer { testing = false }
        do {
            let url = try TaskManagerAPI.serverURL(address)
            let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
            let selected = route
            let transportSelection = connectionSelection
            var book = try ServerRouteBook.load()
            let savedProxy = proxySettings
            let proposed = CloudServerCredentialSet(token: cleanToken, proxyPassword: proxyPassword,
                executorPassword: executorPassword, gatewayToken: gatewayToken.trimmingCharacters(in: .whitespacesAndNewlines),
                adminKey: adminKey, executorsAuth: executorsAuth)
            let privileges = ServerPrivilegedCredentials(adminKey: adminKey, executorsPassword: executorsAuth)
            let candidate = CloudServerProfile(address: url.absoluteString, route: selected,
                                                  proxy: selected.isProxy ? savedProxy : nil)
            let client = try await BridgeMobileConnection.connectConfigured(baseURL: url, profile: candidate,
                sync: profileSync, proposed: proposed, selection: transportSelection) {
                let direct = try await PinnedServerClientSelection.make(route: selected) {
                    TaskManagerAPI(baseURL: url, token: cleanToken)
                } tailscale: {
                    try await tailnet.client(for: url, token: cleanToken)
                } proxy: {
                    TaskManagerAPI(baseURL: url, token: cleanToken,
                        appScopedProxy: try savedProxy.tunnel(route: selected, password: proposed.proxyPassword))
                } executorLock: {
                    try await TaskManagerAPI.executorLocked(baseURL: url, password: proposed.executorPassword,
                        gatewayToken: proposed.gatewayToken, targetToken: cleanToken)
                }
                return direct.withPrivilegedCredentials(privileges)
            }
            var committed = false
            defer { if !committed { client.revokeConnectionSelection() } }
            try await client.checkConnection()
            let connectedMode = await client.currentRouteMode()
            if transportSelection == .normal {
                // Normal and Bridge each authenticate independently. Bridge
                // already verified the exact synchronized credentials; never
                // overwrite local normal-route secrets on a Bridge switch.
                try ServerCredential.save(cleanToken, for: url.absoluteString)
                if selected.isProxy { try ServerCredential.save(proposed.proxyPassword, for: "proxy:" + url.absoluteString) }
                if selected == .executorLock {
                    try ServerCredential.save(proposed.executorPassword, for: "executor-lock:" + url.absoluteString)
                    try ServerCredential.save(proposed.gatewayToken,
                                              for: "executor-gateway:" + url.absoluteString)
                }
            }
            book.save(selected, for: url, proxy: selected.isProxy ? savedProxy : nil)
            UserDefaults.standard.set(try book.encoded(), forKey: ServerRouteBook.key)
            // Keep the last successful connection at the top of Saved servers.
            // Failed attempts don't reorder or create a profile.
            let connected = url.absoluteString
            let updated = [connected] + profiles.filter { $0 != connected }
            if updated != profiles || profileData.isEmpty {
                profileData = try JSONEncoder().encode(updated)
            }
            if let cloudProfile = CloudServerProfile.saved(address: connected, book: book) {
                if transportSelection == .normal {
                    try ServerCredential.save(privileges.adminKey, for: cloudProfile.adminCredentialKey)
                    try ServerCredential.save(privileges.executorsPassword, for: cloudProfile.executorsCredentialKey)
                }
                transportSelection.save(for: cloudProfile)
                if connectedMode == "connected" {
                    profileSync.publish(cloudProfile, credentials: .init(token: cleanToken,
                    proxyPassword: proposed.proxyPassword, executorPassword: proposed.executorPassword,
                    gatewayToken: proposed.gatewayToken,
                    adminKey: privileges.adminKey.isEmpty && !hadAdminField ? nil : privileges.adminKey,
                    executorsAuth: privileges.executorsPassword.isEmpty && !hadExecutorsField ? nil : privileges.executorsPassword))
                }
            }
            submitted = true
            committed = true
            onConnect(client, selected)
        } catch {
            self.error = error.localizedDescription
        }
    }
}


/// An explicit diagnostics destination, keeping the Connect form compact.
/// No raw logs, identities, content or credentials enter this view.
private struct MobileBridgeDiagnosticsView: View {
    let metrics: () async -> BridgeClientMetrics?
    let mode: () async -> String?
    let clearCache: () async -> Void
    @Environment(\.scenePhase) private var phase
    @State private var value: BridgeClientMetrics?
    @State private var currentMode = ""
    @State private var confirmsClear = false
    @State private var clearing = false

    private func count(_ value: Int) -> String { value.formatted(.number) }
    private func bytes(_ value: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(max(0, value)), countStyle: .file) }
    private func duration(_ ms: Double?) -> String {
        guard let ms else { return "—" }
        return ms < 1000 ? "\(Int(ms.rounded())) ms" : String(format: "%.2f s", ms / 1000)
    }
    private func age(_ seconds: Double?) -> String {
        guard let seconds else { return "—" }
        let interval = max(0, seconds)
        return interval < 60 ? "\(Int(interval.rounded())) s" : "\(Int(interval / 60)) min"
    }
    var body: some View {
        Form {
            if let value {
                Section {
                    LabeledContent("Connection", value: currentMode.capitalized)
                    LabeledContent("Collected since", value: value.startedAt.formatted(date: .omitted, time: .shortened))
                    LabeledContent("Latest cache age", value: age(value.lastCacheAgeSeconds))
                    if let updated = value.lastUpdated {
                        LabeledContent("Last update", value: updated.formatted(date: .omitted, time: .standard))
                    }
                } header: { Text("Status") }
                Section {
                    LabeledContent("Memory hits", value: count(value.memoryHits))
                    LabeledContent("Disk hits", value: count(value.diskHits))
                    LabeledContent("iCloud hits", value: count(value.cloudHits))
                    LabeledContent("Cache misses", value: count(value.cacheMisses))
                    LabeledContent("Queued reads", value: count(value.queuedReads))
                } header: { Text("Cache") } footer: {
                    Text("Counts reflect this connection. Hits may be satisfied by local data or a verified iCloud snapshot; queued reads are the slower live-request fallback.")
                }
                Section {
                    LabeledContent("iCloud reads", value: count(value.cloudReads))
                    LabeledContent("Downloaded ciphertext", value: bytes(value.cloudBytes))
                    LabeledContent("Cloud records read", value: count(value.cloudRecords))
                    LabeledContent("Reused data blocks", value: count(value.reusedChunks))
                    LabeledContent("Last fetch", value: duration(value.lastFetchMS))
                    LabeledContent("Read errors", value: count(value.readErrors))
                } header: { Text("Sync") } footer: {
                    Text("Ciphertext bytes measure encrypted record payloads, not CloudKit transport overhead. An unavailable or unchanged snapshot is not a message send.")
                }
                Section {
                    LabeledContent("Local cached entries", value: count(value.diskEntries))
                    LabeledContent("Local cache size", value: bytes(value.diskBytes))
                    Button("Clear Local Bridge Cache", systemImage: "trash", role: .destructive) {
                        confirmsClear = true
                    }.disabled(clearing)
                } header: { Text("On-device cache") } footer: {
                    Text("Clears only the encrypted presentation cache on this device. Server data, saved servers, iCloud Bridge snapshots and pending writes remain unchanged.")
                }
            } else {
                ContentUnavailableView("No active Bridge connection", systemImage: "icloud.slash",
                                       description: Text("Connect to a synced server to see read-path statistics."))
            }
        }
        .navigationTitle("Bridge Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                value = await metrics()
                currentMode = await mode() ?? "offline"
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .confirmationDialog("Clear the local presentation cache?", isPresented: $confirmsClear) {
            Button("Clear Local Cache", role: .destructive) {
                clearing = true
                Task {
                    await clearCache()
                    value = await metrics()
                    clearing = false
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
