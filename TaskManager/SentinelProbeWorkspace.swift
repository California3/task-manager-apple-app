import SwiftUI
import Charts

private enum SentinelHealth: String, CaseIterable {
    case normal, warning, abnormal, pending
    init(_ raw: String?) { self = Self(rawValue: raw ?? "") ?? .pending }
    var title: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Warning"
        case .abnormal: "Abnormal"
        case .pending: "Not run"
        }
    }
    var icon: String {
        switch self {
        case .normal: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .abnormal: "xmark.octagon.fill"
        case .pending: "clock"
        }
    }
    var color: Color {
        switch self {
        case .normal: .green
        case .warning: .orange
        case .abnormal: .red
        case .pending: .secondary
        }
    }

    // Semantic colors that remain legible on a light selected-row tint.
    func labelColor(in scheme: ColorScheme) -> Color {
        if scheme == .dark { return color }
        switch self {
        case .normal: return Color(red: 0.04, green: 0.38, blue: 0.16)
        case .warning: return Color(red: 0.55, green: 0.28, blue: 0.02)
        case .abnormal: return Color(red: 0.64, green: 0.09, blue: 0.12)
        case .pending: return .secondary
        }
    }
}

private struct SentinelHealthLabel: View {
    let status: SentinelHealth
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Label(status.title, systemImage: status.icon)
            .font(.caption.weight(.medium))
            .foregroundStyle(status.labelColor(in: scheme))
    }
}

private enum SentinelRange: Int, CaseIterable, Identifiable {
    case hour = 3600, sixHours = 21600, day = 86400, week = 604800, month = 2592000
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .hour: "1h"
        case .sixHours: "6h"
        case .day: "24h"
        case .week: "7d"
        case .month: "30d"
        }
    }
}

/// Independent native plugin page. All responses are obtained from the
/// selected server using the same client/connection method as the workspace.
struct SentinelProbeWorkspace: View {
    let api: TaskManagerAPI
    let close: () -> Void
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var list: SentinelProbeList?
    @State private var selectedID: String?
    @State private var column: NavigationSplitViewColumn
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var query = ""
    @State private var filter: String = "all"
    @State private var loadError: String?
    @State private var isLoading = false
    @State private var editor: EditorTarget?
    @State private var action: PendingAction?
    @State private var mutationInFlight = false
    @State private var actionError: String?
    @State private var revision = UUID()

    private struct EditorTarget: Identifiable {
        var id = UUID()
        let probe: SentinelProbe?
    }
    private enum PendingAction: Identifiable {
        case run(SentinelProbe), toggle(SentinelProbe), delete(SentinelProbe)
        var probe: SentinelProbe {
            switch self { case .run(let p), .toggle(let p), .delete(let p): p }
        }
        var id: String { title + probe.id }
        var title: String {
            switch self {
            case .run: "Run Probe"
            case .toggle(let p): p.enabled ? "Disable Schedule" : "Enable Schedule"
            case .delete: "Delete Probe"
            }
        }
        var message: String {
            switch self {
            case .run(let p): "Execute “\(p.name)” on the server now?"
            case .toggle(let p): p.enabled ? "Stop future scheduled runs of “\(p.name)”?" :
                "Allow “\(p.name)” to execute its stored script immediately and on its schedule?"
            case .delete(let p): "Permanently delete “\(p.name)” and all its execution history?"
            }
        }
        var destructive: Bool { if case .delete = self { true } else { false } }
    }

    init(api: TaskManagerAPI, probeID: String? = nil, close: @escaping () -> Void) {
        self.api = api; self.close = close
        _selectedID = State(initialValue: probeID)
        _column = State(initialValue: probeID == nil ? .sidebar : .detail)
    }

    private var selected: SentinelProbe? { list?.items.first { $0.id == selectedID } }
    private var visibleProbes: [SentinelProbe] {
        (list?.items ?? []).filter {
            (filter == "all" || SentinelHealth($0.latestRun?.status).rawValue == filter) &&
            (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.description.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            // Bound scrolling to the safe-area viewport. Native List normally
            // extends under navigation chrome even with a custom background.
            GeometryReader { viewport in
                directory
                    .frame(width: viewport.size.width, height: viewport.size.height)
                    .clipped()
            }
                .navigationTitle(horizontalSizeClass == .compact ? "Sentinel Probe" : "Probes")
                .navigationBarTitleDisplayMode(.inline)
                .navigationSplitViewColumnWidth(min: 235, ideal: 325, max: 400)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { closeButton }
                    ToolbarItem(placement: .primaryAction) {
                        Button("New Probe", systemImage: "plus") { editor = .init(probe: nil) }
                            .accessibilityIdentifier("sentinel-new-probe")
                            .disabled(list == nil || mutationInFlight)
                    }
                }
                .workspacePaneCanvas(horizontalSizeClass == .compact ? palette.grouped : palette.directory)
        } detail: {
            NavigationStack {
                if let selectedID {
                    if let selected {
                        SentinelProbeDetail(api: api, probe: selected, revision: revision)
                            .id(selectedID)
                            .toolbar {
                                ToolbarItem(placement: .primaryAction) { actions(selected) }
                            }
                    } else if list == nil && loadError == nil {
                        ProgressView().accessibilityLabel("Loading probe")
                    } else {
                        ContentUnavailableView("Probe unavailable", systemImage: "exclamationmark.magnifyingglass",
                            description: Text("Return to the probe list and refresh."))
                    }
                } else {
                    ContentUnavailableView("Select a Probe", systemImage: "waveform.path.ecg",
                        description: Text("View status, metrics and execution history."))
                }
            }
            .toolbar {
                if horizontalSizeClass == .compact || visibility == .detailOnly {
                    ToolbarItem(placement: .cancellationAction) { closeButton }
                }
            }
            .workspacePaneCanvas(palette.grouped)
        }
        .navigationSplitViewStyle(.balanced)
        // Own the keyboard overlay in this presented page. It follows the
        // mobile keyboard’s safe area; Mac uses a native inline search field.
        .modifier(WorkspaceSearchHost())
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await load()
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
        .onChange(of: selectedID) { _, next in
            if next != nil { column = .detail }
        }
        .fullScreenCover(item: $editor) { target in
            SentinelProbeEditor(api: api, existing: target.probe) { saved in
                editor = nil
                selectedID = saved.id
                revision = UUID()
                Task { await load() }
            } close: { editor = nil }
        }
        .confirmationDialog(action?.title ?? "Confirm Action", isPresented: Binding(
            get: { action != nil }, set: { if !$0 { action = nil } }
        ), titleVisibility: .visible, presenting: action) { pending in
            Button(pending.title, role: pending.destructive ? .destructive : nil) {
                action = nil
                Task { await perform(pending) }
            }
            Button("Cancel", role: .cancel) { action = nil }
        } message: { pending in
            Text(pending.message)
        }
        .alert("Probe Action", isPresented: Binding(get: { actionError != nil },
            set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: { Text(actionError ?? "") }
    }

    private var closeButton: some View {
        Button("Close", systemImage: "xmark", action: close)
            .accessibilityIdentifier("sentinel-close")
    }

    private var filterMenu: some View {
        Menu("Filter Probes", systemImage: "line.3.horizontal.decrease") {
            Picker("Status", selection: $filter) {
                Text("All Probes").tag("all")
                ForEach(SentinelHealth.allCases, id: \.rawValue) { status in
                    Text(status.title).tag(status.rawValue)
                }
            }
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await load(); revision = UUID() } }
        }
    }

    private var directory: some View {
        List {
            if let list {
                Section {
                    VStack(alignment: .leading, spacing: 13) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(list.items.count.formatted()).font(.system(.title, design: .rounded, weight: .bold)).monospacedDigit()
                                .accessibilityIdentifier("sentinel-probe-count")
                            Text(list.items.count == 1 ? "Probe" : "Probes").foregroundStyle(.secondary)
                            Spacer()
                            filterMenu
                                .font(.body.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                                .frame(minWidth: 32, minHeight: 32)
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 14) { healthCounts(list.items) }
                            VStack(alignment: .leading, spacing: 7) { healthCounts(list.items) }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.card, in: RoundedRectangle(cornerRadius: 15))
                    .workspaceSplitDirectoryRow()
                }
                if let loadError {
                    Section {
                        Label("Refresh failed. Showing last result.", systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(loadError).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section {
                    // Keep this heading in the same scroll flow as its rows.
                    // A native pinned List section header with a transparent
                    // canvas can overlap the first visible probe during scroll.
                    Text("Monitoring")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 12)
                        .padding(.horizontal, 10)
                        .workspaceSplitDirectoryRow()
                    if visibleProbes.isEmpty {
                        ContentUnavailableView(query.isEmpty && filter == "all" ? "No Probes" : "No Matching Probes",
                            systemImage: "waveform.path.ecg", description: Text("Create a probe or change the filters."))
                            .listRowBackground(Color.clear)
                    }
                    ForEach(visibleProbes) { probe in
                        // A native selectable List can apply white foreground
                        // styles even though our custom highlight is only a
                        // translucent accent tint. Own the selection with a
                        // plain row button, as other workspace directories do.
                        Button {
                            selectedID = probe.id
                            column = .detail
                        } label: {
                            SentinelProbeRow(probe: probe)
                                .foregroundStyle(.primary)
                                .padding(.vertical, 9).padding(.horizontal, 10)
                                .workspaceDirectorySelection(selectedID == probe.id)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selectedID == probe.id ? .isSelected : [])
                        .workspaceSplitDirectoryRow()
                        .accessibilityIdentifier("sentinel-probe-" + probe.id)
                        .contextMenu { actionButtons(probe) }
                    }
                }
                if let version = list.version {
                    Section {
                        LabeledContent("Plugin version", value: version)
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .workspaceSplitDirectoryRow()
                    }
                }
            } else if let loadError {
                ContentUnavailableView {
                    Label("Sentinel Probe unavailable", systemImage: "exclamationmark.circle")
                } description: {
                    Text(loadError)
                } actions: { Button("Retry") { Task { await load() } } }
                .listRowBackground(Color.clear)
            } else {
                WorkspaceDirectorySection(plainOnCatalyst: true) {
                    ForEach(0..<5, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 10) {
                            Capsule().frame(width: CGFloat(108 + (index % 3) * 22), height: 13)
                            Capsule().frame(width: 82, height: 9)
                            Capsule().frame(maxWidth: 180).frame(height: 8)
                        }
                        .foregroundStyle(.secondary.opacity(0.14))
                        .padding(.vertical, 13)
                        .padding(.horizontal, 10)
                        .workspaceSplitDirectoryRow()
                        .accessibilityHidden(true)
                    }
                } header: { Text("Loading probes…").accessibilityIdentifier("sentinel-loading") }
            }
        }
        .workspaceSplitDirectoryStyle(true)
        .accessibilityIdentifier("sentinel-probe-list")
        .modifier(SentinelDirectoryScrollEdge())
        .workspaceBottomSearch(query: $query, prompt: "Search Probes", id: "sentinel-search",
                               dockEnabled: horizontalSizeClass != .compact && !WorkspaceDesktopHost.isMac)
        .refreshable { await load(); revision = UUID() }
    }

    @ViewBuilder private func healthCounts(_ items: [SentinelProbe]) -> some View {
        ForEach([SentinelHealth.normal, .warning, .abnormal], id: \.rawValue) { health in
            let count = items.filter { SentinelHealth($0.latestRun?.status) == health }.count
            VStack(alignment: .leading, spacing: 3) {
                Label(count.formatted(), systemImage: health.icon)
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(health.labelColor(in: scheme))
                Text(health.title).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(health.title + " " + count.formatted())
        }
    }

    private func actions(_ probe: SentinelProbe) -> some View {
        Menu("Probe Actions", systemImage: "ellipsis.circle") { actionButtons(probe) }
            .accessibilityIdentifier("sentinel-actions")
    }
    @ViewBuilder private func actionButtons(_ probe: SentinelProbe) -> some View {
        Button("Run Now", systemImage: "play") { action = .run(probe) }
            .disabled(probe.running || mutationInFlight).accessibilityIdentifier("sentinel-run")
        Button("Edit Probe", systemImage: "pencil") { editor = .init(probe: probe) }
            .disabled(probe.running || mutationInFlight).accessibilityIdentifier("sentinel-edit")
        Button(probe.enabled ? "Disable Schedule" : "Enable Schedule", systemImage: probe.enabled ? "pause.circle" : "play.circle") {
            action = .toggle(probe)
        }.disabled(probe.running || mutationInFlight)
        Button("Delete Probe", systemImage: "trash", role: .destructive) { action = .delete(probe) }
            .disabled(probe.running || mutationInFlight)
    }

    @MainActor private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await api.sentinelProbes()
            guard !Task.isCancelled else { return }
            list = result
            loadError = nil
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }

    @MainActor private func perform(_ pending: PendingAction) async {
        guard !mutationInFlight else { return }
        mutationInFlight = true
        defer { mutationInFlight = false }
        do {
            switch pending {
            case .run(let probe): try await api.sentinelRun(probe.id)
            case .toggle(let probe): _ = try await api.sentinelToggle(probe)
            case .delete(let probe):
                try await api.sentinelDelete(probe.id)
                if selectedID == probe.id { selectedID = nil; column = .sidebar }
            }
        } catch {
            actionError = error.localizedDescription + " Refresh to confirm the result before repeating."
        }
        await load()
        revision = UUID()
    }
}

// The native split sidebar already reserves space for its navigation toolbar.
// On the Mac-compatible runtime the additional top scroll-edge blur extends
// below that toolbar and covers the first, interactive statistics card.
// Keep list scrolling, the native toolbar and the bottom search unchanged.
private struct SentinelDirectoryScrollEdge: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

private struct SentinelProbeRow: View {
    let probe: SentinelProbe
    private var mainMetrics: [SentinelMetricDefinition] {
        let visible = probe.metrics.filter { $0.display == "primary" || $0.display == "chart" }
        let primary = visible.filter { $0.display == "primary" }
        return Array((primary.isEmpty ? visible : primary).prefix(2))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(probe.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                Spacer(minLength: 0)
                if probe.running {
                    ProgressView().controlSize(.small).accessibilityLabel("Running")
                }
            }
            HStack {
                SentinelHealthLabel(status: .init(probe.latestRun?.status))
                if !probe.enabled { Text("Paused").font(.caption).foregroundStyle(.secondary) }
            }
            if !probe.description.isEmpty {
                Text(probe.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if let run = probe.latestRun {
                if !mainMetrics.isEmpty {
                    ForEach(mainMetrics, id: \.key) { metric in
                        if let value = run.metrics[metric.key] {
                            HStack(alignment: .firstTextBaseline) {
                                Text(metric.label.isEmpty ? metric.key : metric.label).foregroundStyle(.secondary)
                                Spacer()
                                Text(value.formatted(precision: metric.precision) + (metric.unit.isEmpty ? "" : " " + metric.unit))
                                    .monospacedDigit().fontWeight(.medium)
                            }.font(.caption)
                        }
                    }
                } else if let summary = run.summary, !summary.isEmpty {
                    Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(run.start, style: .relative).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SentinelProbeDetail: View {
    let api: TaskManagerAPI
    let probe: SentinelProbe
    let revision: UUID
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.workspacePanePalette) private var palette
    @State private var range: SentinelRange = .day
    @State private var history: SentinelHistory?
    @State private var historyLimit = 100
    @State private var shown = 30
    @State private var chartMetric: String?
    @State private var error: String?
    @State private var selectedRun: SentinelRun?
    @State private var requestID = UUID()

    private struct LoadKey: Equatable {
        let range: SentinelRange
        let limit: Int
        let revision: UUID
        let scene: ScenePhase
    }
    private var metrics: [SentinelMetricDefinition] {
        let declared = probe.metrics.filter { $0.display != "hidden" && $0.display != "summary" }
        let known = Set(probe.metrics.map(\.key))
        let additional = (history?.items.first?.metrics ?? probe.latestRun?.metrics ?? [:]).keys.sorted().filter {
            !known.contains($0) && (history?.items.first?.metrics[$0] ?? probe.latestRun?.metrics[$0])?.numeric != nil
        }
        return declared + additional.map {
            .init(key: $0, label: $0 == "duration_ms" ? "Duration" : $0, unit: $0 == "duration_ms" ? "ms" : "",
                  display: "chart", lowerIsBetter: true, precision: 2)
        }
    }
    private var chosenMetric: SentinelMetricDefinition? { metrics.first(where: { $0.key == chartMetric }) ?? metrics.first }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        SentinelHealthLabel(status: .init(probe.latestRun?.status))
                        Spacer()
                        Label(probe.running ? "Running" : probe.enabled ? "Scheduled" : "Paused",
                              systemImage: probe.running ? "arrow.triangle.2.circlepath" : probe.enabled ? "clock" : "pause.circle")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if !probe.description.isEmpty { Text(probe.description).font(.subheadline).foregroundStyle(.secondary) }
                    if let run = probe.latestRun {
                        if let summary = run.summary, !summary.isEmpty { Text(summary).font(.body).textSelection(.enabled) }
                        if let condition = run.matchedCondition, !condition.isEmpty {
                            Label(condition, systemImage: "checkmark.seal").font(.subheadline)
                        }
                    }
                }
                .padding(.vertical, 6)
                LabeledContent("Interval", value: probe.intervalSeconds.formatted() + " s")
                LabeledContent("Timeout", value: probe.timeoutSeconds.formatted() + " s")
                if let time = probe.latestRun?.start {
                    LabeledContent("Last Run") { Text(time, format: .dateTime.month().day().hour().minute().second()) }
                }
                if let next = probe.nextRunAt, probe.enabled {
                    LabeledContent("Next Run") { Text(Date(timeIntervalSince1970: next), style: .relative) }
                }
            } header: { Text("Overview") }
            if let run = probe.latestRun {
                Section("Latest Metrics") {
                    let defs = probe.metrics.filter { $0.display != "hidden" && $0.display != "summary" }
                    let hidden = Set(probe.metrics.filter { $0.display == "hidden" }.map(\.key))
                    if defs.isEmpty {
                        ForEach(run.metrics.keys.sorted().filter { !hidden.contains($0) }, id: \.self) { key in
                            LabeledContent(key, value: run.metrics[key]?.formatted() ?? "—").monospacedDigit()
                        }
                    } else {
                        ForEach(defs, id: \.key) { metric in
                            LabeledContent(metric.label.isEmpty ? metric.key : metric.label,
                                           value: (run.metrics[metric.key]?.formatted(precision: metric.precision) ?? "—") + (metric.unit.isEmpty ? "" : " " + metric.unit))
                                .monospacedDigit()
                        }
                    }
                }
            }
            Section("History") {
                Picker("Range", selection: $range) {
                    ForEach(SentinelRange.allCases) { item in Text(item.title).tag(item) }
                }.pickerStyle(.segmented).accessibilityIdentifier("sentinel-history-range")
                if let error {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary).font(.footnote)
                }
                if let history {
                    if let chosenMetric {
                        Menu {
                            ForEach(metrics, id: \.key) { metric in
                                Button(metric.label.isEmpty ? metric.key : metric.label) { chartMetric = metric.key }
                            }
                        } label: {
                            HStack {
                                Text(chosenMetric.label.isEmpty ? chosenMetric.key : chosenMetric.label)
                                Spacer()
                                if let last = history.items.first?.metrics[chosenMetric.key] {
                                    Text(last.formatted(precision: chosenMetric.precision) + " " + chosenMetric.unit)
                                        .font(.headline).monospacedDigit()
                                }
                                Image(systemName: "chevron.up.chevron.down").font(.caption)
                            }
                        }.accessibilityIdentifier("sentinel-chart-metric")
                        metricChart(chosenMetric, runs: history.items)
                    }
                    if history.items.isEmpty { Text("No runs in this interval.").foregroundStyle(.secondary) }
                    ForEach(history.items.prefix(shown)) { run in
                        NavigationLink {
                            SentinelRunDetail(api: api, probeID: probe.id, run: run)
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    SentinelHealthLabel(status: .init(run.status))
                                    Spacer()
                                    Text(run.durationMs.formatted(.number.precision(.fractionLength(0))) + " ms")
                                        .foregroundStyle(.secondary).monospacedDigit().font(.caption)
                                }
                                if let summary = run.summary, !summary.isEmpty { Text(summary).font(.subheadline).lineLimit(2) }
                                Text(run.start, format: .dateTime.month().day().hour().minute().second())
                                    .font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical, 3)
                        }.accessibilityIdentifier("sentinel-history-" + run.id)
                    }
                    if shown < history.items.count {
                        Button("Show more") { shown += 50 }
                    } else if history.items.count == historyLimit && historyLimit < 500 {
                        Button("Load more history") { historyLimit = min(500, historyLimit + 100); shown = historyLimit }
                    }
                } else if error == nil {
                    VStack(alignment: .leading, spacing: 10) {
                        RoundedRectangle(cornerRadius: 10).fill(.secondary.opacity(0.12)).frame(height: 125)
                        ForEach(0..<3) { _ in RoundedRectangle(cornerRadius: 5).fill(.secondary.opacity(0.1)).frame(height: 12) }
                    }.accessibilityLabel("Loading history")
                }
            }
            Section("Conditions") {
                ForEach(Array(probe.conditions.enumerated()), id: \.offset) { _, condition in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(condition.name).font(.subheadline.weight(.medium))
                            Spacer()
                            SentinelHealthLabel(status: .init(condition.status))
                        }
                        Text(condition.expression).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .navigationTitle(probe.name)
        .navigationBarTitleDisplayMode(.inline)
        .workspacePaneCanvas(palette.grouped)
        .task(id: LoadKey(range: range, limit: historyLimit, revision: revision, scene: scenePhase)) {
            guard scenePhase == .active else { return }
            let requestedRange = range
            let request = UUID(); requestID = request
            while !Task.isCancelled {
                await load(range: requestedRange, id: request)
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
            }
        }
        .onChange(of: range) { _, _ in history = nil; shown = 30; historyLimit = 100; error = nil }
        .refreshable { await load(range: range, id: requestID) }
    }

    @ViewBuilder private func metricChart(_ metric: SentinelMetricDefinition, runs: [SentinelRun]) -> some View {
        let samples = runs.reversed().filter { $0.metrics[metric.key]?.numeric != nil }
        if samples.isEmpty {
            ContentUnavailableView("No Numeric Samples", systemImage: "chart.xyaxis.line")
                .frame(minHeight: 100)
        } else {
            Chart {
                ForEach(samples) { run in
                    if let value = run.metrics[metric.key]?.numeric {
                        LineMark(x: .value("Time", run.start), y: .value(metric.label, value))
                            .foregroundStyle(Color.accentColor)
                        if samples.count == 1 {
                            PointMark(x: .value("Time", run.start), y: .value(metric.label, value))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
            .frame(height: 178)
            .accessibilityIdentifier("sentinel-history-chart")
        }
    }
    @MainActor private func load(range requestedRange: SentinelRange, id: UUID) async {
        do {
            let response = try await api.sentinelHistory(probeID: probe.id, seconds: requestedRange.rawValue, limit: historyLimit)
            guard !Task.isCancelled, requestID == id, requestedRange == range else { return }
            history = response; error = nil
        } catch {
            guard !Task.isCancelled, requestID == id, requestedRange == range else { return }
            self.error = error.localizedDescription
        }
    }
}

private struct SentinelRunDetail: View {
    let api: TaskManagerAPI
    let probeID: String
    @State var run: SentinelRun
    @State private var error: String?
    @Environment(\.workspacePanePalette) private var palette

    var body: some View {
        List {
            Section("Result") {
                SentinelHealthLabel(status: .init(run.status))
                LabeledContent("Started") { Text(run.start, format: .dateTime.month().day().hour().minute().second()) }
                if let trend = run.trend { LabeledContent("Trend", value: trend.capitalized) }
                LabeledContent("Duration", value: run.durationMs.formatted(.number.precision(.fractionLength(0...1))) + " ms")
                LabeledContent("Exit Code", value: run.exitCode.map(String.init) ?? "—")
                LabeledContent("Trigger", value: run.manual == true ? "Manual" : "Scheduled")
                if let condition = run.matchedCondition, !condition.isEmpty { LabeledContent("Condition", value: condition) }
                if let summary = run.summary, !summary.isEmpty { Text(summary).textSelection(.enabled) }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("Metrics") {
                ForEach(run.metrics.keys.sorted(), id: \.self) { key in
                    LabeledContent(key, value: run.metrics[key]?.formatted() ?? "—").monospacedDigit()
                }
            }
            if let error = run.error, !error.isEmpty { output("Execution Message", error) }
            output(run.stdoutTruncated == true ? "Standard Output (Truncated)" : "Standard Output", run.stdout ?? "")
            output(run.stderrTruncated == true ? "Standard Error (Truncated)" : "Standard Error", run.stderr ?? "")
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .navigationTitle("Run Details")
        .navigationBarTitleDisplayMode(.inline)
        .workspacePaneCanvas(palette.grouped)
        .task(id: run.id) {
            do {
                let response = try await api.sentinelRunDetail(probeID: probeID, runID: run.id)
                if !Task.isCancelled { run = response }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    private func output(_ title: String, _ text: String) -> some View {
        Section(title) {
            if text.isEmpty { Text("Empty").foregroundStyle(.secondary) }
            else {
                Text(verbatim: text).font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
        }
    }
}
