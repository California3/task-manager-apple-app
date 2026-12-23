import SwiftUI

extension TaskManagerAPI {
    func notificationHistory() async throws -> [WorkspaceNotification] {
        struct Reply: Decodable { let events: [WorkspaceNotification] }
        let reply: Reply = try await request(["api", "claudes", "notify", "log"],
                                             query: [URLQueryItem(name: "hours", value: "12")])
        return reply.events.sorted { ($0.ts, $0.id) > ($1.ts, $1.id) }
    }
}

struct NativeNotificationsView: View {
    let api: TaskManagerAPI
    @Binding var requestedNotification: WorkspaceNotification?
    let openEntity: (WorkspaceNotificationDestination) -> Void
    @Environment(\.workspacePanePalette) private var palette
    @State private var launchNotice: WorkspaceNotification?
    @State private var compactDetail: WorkspaceNotification?
    @State private var notifications: [WorkspaceNotification]?
    @State private var failed = false
    @State private var selectedID: Int?
    @State private var showsSettings = false
    @State private var loading = false
    @State private var eventFilter: String?
    @State private var channelFilter: Channel = .all

    private enum Channel: String, CaseIterable, Identifiable {
        case all, bark, webhook
        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .all: "All channels"
            case .bark: "Bark"
            case .webhook: "Webhook"
            }
        }

        func matches(_ notification: WorkspaceNotification) -> Bool {
            switch self {
            case .all: true
            case .bark: (notification.bark ?? 0) > 0
            case .webhook: (notification.webhook ?? 0) > 0
            }
        }
    }

    private var isFiltered: Bool { eventFilter != nil || channelFilter != .all }

    private var visibleNotifications: [WorkspaceNotification]? {
        guard let launchNotice else { return notifications }
        let rows = notifications ?? []
        guard !rows.contains(where: { $0.id == launchNotice.id }) else { return rows }
        return ([launchNotice] + rows).sorted { ($0.ts, $0.id) > ($1.ts, $1.id) }
    }

    private var filtered: [WorkspaceNotification] {
        (visibleNotifications ?? []).filter {
            (eventFilter == nil || $0.event == eventFilter) && channelFilter.matches($0)
        }
    }

    var body: some View {
        ModuleSplitViewport { layout in
            Group {
            if layout.split {
                layout.columns(detailCanvas: palette.grouped) {
                    history(split: true)
                } detail: {
                    if let item = filtered.first(where: { $0.id == selectedID }) {
                        detail(item, embedded: true)
                    } else {
                        ContentUnavailableView("Select a notification", systemImage: "bell",
                                               description: Text("Choose an event to see its delivery details."))
                    }
                }
                .accessibilityIdentifier("notifications-split")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Text("Last 12 hours")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityIdentifier("notifications-history-period")
                    }
                }
            } else {
                history(split: false)
                    .navigationDestination(item: $compactDetail) { item in
                        detail(item, embedded: false)
                    }
            }
            }
            .onChange(of: requestedNotification?.id, initial: true) { _, _ in
                guard let notice = requestedNotification else { return }
                // The notification may be newer than the history view's last
                // fetch. Its authenticated banner snapshot is enough to open
                // the actual detail immediately, before the list refreshes.
                launchNotice = notice
                eventFilter = nil
                channelFilter = .all
                selectedID = notice.id
                if !layout.split { compactDetail = notice }
                requestedNotification = nil
            }
        }
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await reload() } }
                    .disabled(loading)
                    .accessibilityIdentifier("notifications-refresh")
                Button("Notification Settings", systemImage: "gearshape") { showsSettings = true }
                    .accessibilityIdentifier("notifications-settings")
            }
        }
        .navigationDestination(isPresented: $showsSettings) {
            NativeNotificationSourceSettings(api: api)
        }
        .onChange(of: filtered.map(\.id)) { _, ids in
            if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
        }
        .task { if notifications == nil { await reload() } }
        .modifier(BridgeVisibleRefresh(api: api, interval: 24, resources: ["notifications"]) { await reload() })
    }

    @ViewBuilder private func history(split: Bool) -> some View {
        if let notifications = visibleNotifications {
            List {
                if failed {
                    Label("Couldn’t refresh. Showing previous notifications.", systemImage: "exclamationmark.circle")
                        .font(.subheadline)
                        .workspaceSplitDirectoryRow(split)
                }
                if !notifications.isEmpty || isFiltered {
                    filters(notifications, split: split)
                }
                if filtered.isEmpty {
                    Section {
                        if isFiltered {
                            ContentUnavailableView {
                                Label("No matching notifications", systemImage: "line.3.horizontal.decrease")
                            } actions: {
                                Button("Clear Filters") {
                                    eventFilter = nil
                                    channelFilter = .all
                                }
                                .accessibilityIdentifier("notifications-clear-filters")
                            }
                        } else {
                            ContentUnavailableView("No notifications", systemImage: "bell",
                                                   description: Text("Nothing was recorded in the last 12 hours."))
                        }
                    }
                    .workspaceSplitDirectoryRow(split)
                } else {
                    Section {
                        ForEach(filtered) { item in
                            if split {
                                Button { selectedID = item.id } label: {
                                    notificationRow(item)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .workspaceDirectorySelection(selectedID == item.id)
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selectedID == item.id ? .isSelected : [])
                                .accessibilityIdentifier("notification-\(item.id)")
                                .workspaceSplitDirectoryRow()
                            } else {
                                Button { compactDetail = item } label: {
                                    HStack {
                                        notificationRow(item)
                                        Spacer(minLength: 8)
                                        Image(systemName: "chevron.forward")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                            .accessibilityHidden(true)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("notification-\(item.id)")
                            }
                        }
                    } header: {
                        if !split { Text("Last 12 hours") }
                    }
                }
            }
            .workspaceSplitDirectoryStyle(split)
            .scrollContentBackground(.hidden)
            .refreshable { await reload() }
        } else if failed {
            ContentUnavailableView {
                Label("Couldn’t load notifications", systemImage: "bell.slash")
            } actions: {
                Button("Try Again") { Task { await reload() } }
            }
        } else {
            ProgressView("Loading notifications")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func notificationRow(_ item: WorkspaceNotification) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: item.title).font(.headline)
            if let body = item.body, !body.isEmpty {
                Text(verbatim: body).lineLimit(2).foregroundStyle(.secondary)
            }
            HStack {
                if !item.kind.isEmpty { Text(verbatim: item.kind).lineLimit(1) }
                Text(item.date, format: .dateTime.hour().minute())
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func filters(_ notifications: [WorkspaceNotification], split: Bool) -> some View {
        let keys = Set(notifications.map(\.event).filter { !$0.isEmpty })
        let retainingSelected = eventFilter.map { keys.union([$0]) } ?? keys
        return Section {
            Picker("Event", selection: $eventFilter) {
                Text("All events").tag(nil as String?)
                ForEach(retainingSelected.sorted(), id: \.self) { event in
                    Text(verbatim: event.replacingOccurrences(of: "_", with: " ").capitalized)
                        .tag(Optional(event))
                }
            }
            .accessibilityIdentifier("notifications-event-filter")
            .workspaceSplitDirectoryRow(split)
            Picker("Channel", selection: $channelFilter) {
                ForEach(Channel.allCases) { channel in Text(channel.title).tag(channel) }
            }
            .accessibilityIdentifier("notifications-channel-filter")
            .workspaceSplitDirectoryRow(split)
        } header: {
            Text("Filters")
        }
        .pickerStyle(.menu)
    }

    @ViewBuilder private func detail(_ notification: WorkspaceNotification, embedded: Bool) -> some View {
        if embedded {
            // List's automatic inset can be zero at the custom split's divider.
            // Center the reading column inside the pane with real outer gutters.
            detailList(notification, embedded: true)
                .frame(maxWidth: 760)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            detailList(notification, embedded: false)
                .navigationTitle("Notification")
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func detailList(_ notification: WorkspaceNotification, embedded: Bool) -> some View {
        List {
            Section {
                Text(verbatim: notification.title).font(embedded ? .title2.bold() : .headline)
                if let body = notification.body, !body.isEmpty {
                    Text(verbatim: body).textSelection(.enabled)
                        .accessibilityIdentifier("notification-detail-body")
                }
            }
            if let destination = notification.destination(base: api.baseURL) {
                Section {
                    Button { openEntity(destination) } label: {
                        Label("Open", systemImage: "arrow.up.right")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityIdentifier("notification-open-entity")
                }
            }
            Section("Details") {
                if !notification.kind.isEmpty { LabeledContent("Event", value: notification.kind) }
                LabeledContent("Time") {
                    Text(notification.date, format: .dateTime.month().day().hour().minute())
                }
                if let bark = notification.bark, bark > 0 { LabeledContent("Bark sends", value: String(bark)) }
                if let webhook = notification.webhook, webhook > 0 {
                    LabeledContent("Webhook sends", value: String(webhook))
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .workspacePaneCanvas(palette.grouped)
    }

    @MainActor private func reload() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await api.notificationHistory()
            guard !Task.isCancelled else { return }
            notifications = result
            if let launchNotice, result.contains(where: { $0.id == launchNotice.id }) ||
                launchNotice.date.timeIntervalSinceNow < -43_200 {
                self.launchNotice = nil
            }
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
        }
    }
}


private enum WorkspaceNotificationSource: String, CaseIterable, Identifiable {
    case awaiting, taskTerminal = "task_terminal", sessionExit = "session_exit", webhook, probe
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .awaiting: "Awaiting your response"
        case .taskTerminal: "Task completion"
        case .sessionExit: "Session exit"
        case .webhook: "Incoming webhooks"
        case .probe: "Health probes"
        }
    }

    var explanation: LocalizedStringKey {
        switch self {
        case .awaiting: "A chat needs your input or approval."
        case .taskTerminal: "A task succeeds or fails."
        case .sessionExit: "A chat session exits."
        case .webhook: "An incoming webhook produces a notification."
        case .probe: "A health check detects a problem or recovery."
        }
    }

    var symbol: String {
        switch self {
        case .awaiting: "bubble.left.and.exclamationmark.bubble.right"
        case .taskTerminal: "checkmark.circle"
        case .sessionExit: "rectangle.portrait.and.arrow.right"
        case .webhook: "link"
        case .probe: "waveform.path.ecg"
        }
    }
}

private extension TaskManagerAPI {
    var notificationSourcesPath: [String] { ["api", "claudes", "notify", "sources"] }

    func notificationSources() async throws -> [String: Bool] {
        let result: [String: Bool] = try await request(notificationSourcesPath)
        return try knownNotificationSources(result)
    }

    func patchNotificationSources(_ changed: [String: Bool]) async throws -> [String: Bool] {
        let result: [String: Bool] = try await request(notificationSourcesPath, method: "PATCH",
                                                      body: JSONEncoder().encode(changed), contentType: "application/json")
        return try knownNotificationSources(result)
    }

    func knownNotificationSources(_ values: [String: Bool]) throws -> [String: Bool] {
        var known: [String: Bool] = [:]
        for source in WorkspaceNotificationSource.allCases {
            guard let value = values[source.rawValue] else { throw Failure.invalidResponse }
            known[source.rawValue] = value
        }
        return known
    }
}

private struct NativeNotificationSourceSettings: View {
    let api: TaskManagerAPI
    @Environment(\.workspacePanePalette) private var palette
    @State private var saved: [String: Bool]?
    @State private var draft: [String: Bool] = [:]
    @State private var isBusy = false
    @State private var asksToSave = false
    @State private var requiresReload = false
    @State private var message: String?

    private var changes: [String: Bool] {
        guard let saved else { return [:] }
        return draft.filter { saved[$0.key] != $0.value }
    }

    var body: some View {
        Group {
            if saved != nil {
                Form {
                    Section {
                        ForEach(WorkspaceNotificationSource.allCases) { source in
                            Toggle(isOn: binding(source)) {
                                Label {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(source.title)
                                        Text(source.explanation).font(.caption).foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: source.symbol).foregroundStyle(Color.accentColor)
                                }
                            }
                            .disabled(requiresReload)
                            .accessibilityIdentifier("notifications-source-" + source.rawValue)
                        }
                    } header: {
                        Text("What to notify")
                    } footer: {
                        Text("These settings apply to all delivery channels on this server. They don’t change iOS notification permissions or send a test notification.")
                    }
                    Section {
                        if let message {
                            Text(verbatim: message).foregroundStyle(.secondary)
                                .accessibilityIdentifier("notifications-settings-message")
                        }
                        if isBusy {
                            ProgressView("Checking server settings…")
                        } else if requiresReload {
                            Button("Reload settings") { Task { await reload() } }
                        } else {
                            Button("Save changes") { asksToSave = true }
                                .disabled(changes.isEmpty)
                                .accessibilityIdentifier("notifications-save")
                        }
                    }
                }
                .disabled(isBusy)
                .scrollContentBackground(.hidden)
                .widePageRail(.settings, paneOwnsBackground: true)
            } else if message != nil {
                ContentUnavailableView {
                    Label("Couldn’t load notification settings", systemImage: "bell.slash")
                } actions: {
                    Button("Try Again") { Task { await reload() } }
                }
            } else {
                ProgressView("Loading settings…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle("Notification Settings")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isBusy)
        .task { if saved == nil { await reload() } }
        .alert("Save notification settings?", isPresented: $asksToSave) {
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { await save() } }
        } message: {
            Text("This changes which events trigger notifications for everyone using this server.")
        }
    }

    private func binding(_ source: WorkspaceNotificationSource) -> Binding<Bool> {
        Binding(get: { draft[source.rawValue] == true },
                set: {
                    guard !isBusy, !requiresReload else { return }
                    draft[source.rawValue] = $0
                    message = nil
                })
    }

    @MainActor private func reload() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let current = try await api.notificationSources()
            saved = current
            draft = current
            requiresReload = false
            message = nil
        } catch {
            message = "Couldn’t load the current settings."
        }
    }

    @MainActor private func save() async {
        guard let saved, !isBusy, !requiresReload, !changes.isEmpty else { return }
        let patch = changes
        isBusy = true
        defer { isBusy = false }
        do {
            let current = try await api.notificationSources()
            guard patch.keys.allSatisfy({ current[$0] == saved[$0] }) else {
                self.saved = current
                draft = current
                message = "These settings changed on the server. The latest values are shown."
                return
            }
        } catch {
            message = "Couldn’t check the current settings. No update was sent."
            return
        }
        do {
            let receipt = try await api.patchNotificationSources(patch)
            let current = try await api.notificationSources()
            guard patch.allSatisfy({ receipt[$0.key] == $0.value && current[$0.key] == $0.value }) else {
                throw TaskManagerAPI.Failure.invalidResponse
            }
            self.saved = current
            draft = current
            message = "Notification settings saved."
        } catch {
            requiresReload = true
            message = "Couldn’t verify the update. Reload settings before trying again."
        }
    }
}
