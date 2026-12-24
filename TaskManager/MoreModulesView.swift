import SwiftUI

struct MoreModulesView: View {
    let api: TaskManagerAPI
    @Binding var usesReadingSurface: Bool
    @Binding var requestedNotification: WorkspaceNotification?
    @Binding var requestedHomeModule: HomeModuleShortcut?
    let openNotificationEntity: (WorkspaceNotificationDestination) -> Void
    let openSettings: () -> Void
    @State private var search = ""
    @State private var selectedModule: Module?
    @State private var showsMailSettings = false
    @State private var showsNotebook = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isWideWorkspace) private var wideWorkspace
    @Environment(\.workspaceUsesSideTabs) private var sideWorkspace
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.workspaceManagementSurfaceEnabled) private var managementSurfaceEnabled

    private var usesWideGrid: Bool { wideWorkspace || sideWorkspace }
    private var gridWidth: CGFloat { sideWorkspace ? 1360 : (wideWorkspace ? 864 : 860) }
    private var gridInset: CGFloat { usesWideGrid ? 24 : 16 }

    private enum Module: String, CaseIterable, Identifiable {
        case todos, files, skills, metrics, mails, notebook, executors, keyvalue, plugins, settings, updates, notifications, systemStatus

        var id: String { rawValue }

        // The right edge continues the active module's reading or grouped
        // surface; it is not a gray panel belonging to the More landing page.
        var usesReadingSurface: Bool {
            switch self {
            case .mails, .skills: true
            default: false
            }
        }

        var usesManagementSurface: Bool {
            switch self {
            case .todos, .files, .notebook, .executors, .keyvalue, .settings, .notifications: true
            default: false
            }
        }

        var name: String {
            switch self {
            case .todos: "Todos"
            case .files: "Files"
            case .skills: "Skills"
            case .metrics: "Metrics"
            case .mails: "Mail"
            case .notebook: "Notebook"
            case .executors: "Executors"
            case .keyvalue: "Key–Value"
            case .plugins: "Plugins"
            case .settings: "Server Settings"
            case .updates: "Updates"
            case .notifications: "Notifications"
            case .systemStatus: "System Status"
            }
        }
        var symbol: String {
            switch self {
            case .todos: "checkmark.circle.fill"
            case .files: "folder.fill"
            case .skills: "lightbulb.fill"
            case .metrics: "chart.bar.xaxis"
            case .mails: "envelope.fill"
            case .notebook: "note.text"
            case .executors: "terminal.fill"
            case .keyvalue: "curlybraces"
            case .plugins: "powerplug.fill"
            case .settings: "gearshape.fill"
            case .updates: "arrow.down.circle.fill"
            case .notifications: "bell.fill"
            case .systemStatus: "gauge.with.dots.needle.67percent"
            }
        }
        var tint: Color {
            switch self {
            case .todos, .executors: .green
            case .files, .mails: .blue
            case .skills, .notifications, .notebook: .orange
            case .metrics, .systemStatus: .indigo
            case .keyvalue, .settings: .purple
            case .plugins, .updates: .teal
            }
        }

    }

    private var visibleModules: [Module] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return Module.allCases }
        return Module.allCases.filter {
            $0.name.localizedCaseInsensitiveContains(term) || $0.rawValue.localizedCaseInsensitiveContains(term)
        }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { viewport in
                let count = typeSize.isAccessibilitySize || viewport.size.width < 290 ? 1 : (viewport.size.width < 650 ? 2 : 3)
                let gap: CGFloat = usesWideGrid ? 16 : 12
                let columns = Array(repeating: GridItem(.flexible(), spacing: gap), count: count)
                let cardWidth = (min(viewport.size.width, gridWidth) - 2 * gridInset - CGFloat(count - 1) * gap) / CGFloat(count)
                let cardHeight = sideWorkspace ? min(144, max(114, cardWidth / 2.8)) : (wideWorkspace ? 114 : 102)
                if visibleModules.isEmpty {
                    ContentUnavailableView.search(text: search)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if usesWideGrid {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Workspace modules").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                                    Text("Files, tools, and server controls").font(.subheadline).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            LazyVGrid(columns: columns, alignment: .leading, spacing: gap) {
                                ForEach(visibleModules) { module in moduleLink(module, minHeight: cardHeight) }
                            }
                        }
                        .padding(gridInset)
                        .frame(maxWidth: gridWidth)
                        .frame(maxWidth: .infinity, alignment: sideWorkspace ? .leading : .center)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .accessibilityIdentifier("more-modules-grid")
                }
            }
            .background(palette.grouped.ignoresSafeArea(.container))
            .navigationTitle("More")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                WorkspaceDockableSearch(text: $search, prompt: "Find a module", identifier: "more-search",
                                        dockEnabled: usesWideGrid && !ProcessInfo.processInfo.isiOSAppOnMac)
                    .frame(height: 46)
                    .padding(.horizontal, gridInset)
                    .padding(.vertical, 8)
                    .frame(maxWidth: gridWidth)
                    .frame(maxWidth: .infinity, alignment: sideWorkspace ? .leading : .center)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Connection Settings", systemImage: "gearshape", action: openSettings)
                        .accessibilityIdentifier("more-server-settings")
                }
            }
            .navigationDestination(item: $selectedModule) { module in
                if usesWideGrid {
                    destination(module)
                        .background {
                            let surface = moduleSurfaceIsReading(module) ? palette.detail : palette.grouped
                            surface.ignoresSafeArea(.container)
                        }
                        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                } else {
                    destination(module)
                }
            }
        }
        .fullScreenCover(isPresented: $showsNotebook) {
            NotebookWorkspace(api: api) { showsNotebook = false }
                .workspaceManagementSurface()
        }
        .onChange(of: requestedHomeModule, initial: true) { _, module in
            guard let module else { return }
            if module.rawValue == "notebook" { showsNotebook = true }
            else { selectedModule = Module(rawValue: module.rawValue) }
            requestedHomeModule = nil
        }
        .onChange(of: requestedNotification?.id, initial: true) { _, id in
            if id != nil { selectedModule = .notifications }
        }
        .onChange(of: selectedModule.map(moduleSurfaceIsReading) ?? false, initial: true) { _, reading in
            usesReadingSurface = reading
        }
    }

    private func moduleSurfaceIsReading(_ module: Module) -> Bool {
        (module.usesReadingSurface && !(module == .mails && showsMailSettings))
            || (managementSurfaceEnabled && module.usesManagementSurface)
    }

    private func destination(_ module: Module) -> AnyView {
        let view = rawDestination(module)
        return module.usesManagementSurface ? AnyView(view.workspaceManagementSurface()) : view
    }

    private func rawDestination(_ module: Module) -> AnyView {
        switch module {
        case .todos: return AnyView(WorkspaceView(api: api, kind: .todos, embedded: true, openSettings: openSettings))
        case .files: return AnyView(NativeGlobalFilesView(api: api))
        case .skills: return AnyView(NativeSkillsView(api: api))
        case .metrics: return AnyView(NativeMetricsView(api: api))
        case .mails: return AnyView(NativeMailView(api: api, showsMailSettings: $showsMailSettings))
        case .notebook: return AnyView(NotebookWorkspace(api: api) { selectedModule = nil })
        case .executors: return AnyView(NativeExecutorsView(api: api))
        case .keyvalue: return AnyView(NativeKeyValueView(api: api))
        case .plugins: return AnyView(NativePluginsView(api: api))
        case .settings: return AnyView(NativeWorkspaceSettingsView(api: api))
        case .updates: return AnyView(NativeUpdatesView(api: api))
        case .notifications: return AnyView(NativeNotificationsView(api: api, requestedNotification: $requestedNotification, openEntity: openNotificationEntity))
        case .systemStatus: return AnyView(NativeSystemStatusView(api: api))
        }
    }

    private func moduleLink(_ module: Module, minHeight: CGFloat) -> some View {
        Button { if module == .notebook { showsNotebook = true } else { selectedModule = module } } label: { tile(module, minHeight: minHeight) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("more-module-" + module.id)
    }

    private func tile(_ module: Module, minHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(module.name)
                .font(.headline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: module.symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(module.tint)
                .accessibilityHidden(true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
        .background(palette.card, in: RoundedRectangle(cornerRadius: 19))
        .contentShape(RoundedRectangle(cornerRadius: 19))
        .accessibilityElement(children: .combine)
    }
}
