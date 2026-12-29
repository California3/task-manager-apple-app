import SwiftUI

/// Catalog choices change only the caller's draft. Existing session writes,
/// new-session submission, and confirmation are owned by the calling screen.
struct SessionModelBrowser: View {
    let runnerLabel: String
    let current: SessionModelChoice?
    let reload: @MainActor () async throws -> SessionModelCatalog
    let onUse: (SessionModelChoice, SessionModelCatalog) -> Void
    let dismissOnUse: Bool
    var useDisabled: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage private var favoritesData: Data
    @State private var catalog: SessionModelCatalog
    @State private var groups: [SessionModelCatalog.Group]
    @State private var modelIndex: [String: ChatModel]
    @State private var favorites: [String: String] = [:]
    @State private var choice: SessionModelChoice
    @State private var search = ""
    @State private var scope: Scope = .all

    private enum Scope: Hashable {
        case all, favorites
    }
    @State private var custom = false
    @State private var customID = ""
    @State private var closedGroups: Set<String> = []
    @State private var refreshing = false
    @State private var refreshFailed = false
    @FocusState private var editingCustom: Bool

    init(runner: String, runnerLabel: String, catalog: SessionModelCatalog, choice: SessionModelChoice,
         current: SessionModelChoice? = nil, reload: @escaping @MainActor () async throws -> SessionModelCatalog,
         dismissOnUse: Bool = true, useDisabled: Bool = false, onUse: @escaping (SessionModelChoice, SessionModelCatalog) -> Void) {
        self.runnerLabel = runnerLabel
        self.current = current
        self.reload = reload
        self.onUse = onUse
        self.dismissOnUse = dismissOnUse
        self.useDisabled = useDisabled
        _catalog = State(initialValue: catalog)
        let groups = catalog.groups
        _groups = State(initialValue: groups)
        _modelIndex = State(initialValue: Self.index(groups))
        _choice = State(initialValue: choice)
        _favoritesData = AppStorage(wrappedValue: Data(), "taskManagerModelFavorites.v1." + runner)
        if !choice.base.isEmpty && !catalog.choices.contains(where: { $0.id == choice.base }) {
            _custom = State(initialValue: true)
            _customID = State(initialValue: choice.base)
        }
    }

    private static func index(_ groups: [SessionModelCatalog.Group]) -> [String: ChatModel] {
        Dictionary(uniqueKeysWithValues: groups.flatMap(\.models).map { ($0.id, $0) })
    }

    private var searchTerm: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var customValue: SessionModelChoice? {
        let value = customID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 256,
              !value.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
              }) else { return nil }
        var selection = SessionModelChoice(value)
        guard !selection.base.isEmpty else { return nil }
        selection.extended = catalog.supports1M == true && (choice.extended || selection.extended)
        return selection
    }

    private var selected: SessionModelChoice? { custom ? customValue : choice }
    private var visibleGroups: [SessionModelCatalog.Group] {
        guard !searchTerm.isEmpty else { return groups }
        return groups.compactMap { group in
            let matchesProvider = group.name.localizedCaseInsensitiveContains(searchTerm)
            let models = group.models.filter {
                matchesProvider || $0.label.localizedCaseInsensitiveContains(searchTerm)
                    || $0.id.localizedCaseInsensitiveContains(searchTerm)
            }
            return models.isEmpty ? nil : .init(id: group.id, name: group.name, models: models)
        }
    }

    private var favoriteEntries: [String] {
        favorites.keys.filter { id in
            searchTerm.isEmpty || id.localizedCaseInsensitiveContains(searchTerm)
                || (modelIndex[id]?.label ?? favorites[id] ?? id).localizedCaseInsensitiveContains(searchTerm)
        }.sorted {
            let a = modelIndex[$0]?.label ?? favorites[$0] ?? $0
            let b = modelIndex[$1]?.label ?? favorites[$1] ?? $1
            let order = a.localizedStandardCompare(b)
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                if proxy.size.width >= 760 && !typeSize.isAccessibilitySize {
                    HStack(spacing: 0) {
                        browser
                        Divider()
                        inspector
                            .frame(width: min(355, max(290, proxy.size.width * 0.34)))
                    }
                } else {
                    browser
                        .safeAreaInset(edge: .bottom, spacing: 0) { compactActions }
                }
            }
            .workspacePaneCanvas(palette.grouped)
            .navigationTitle("Session Model")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: favoritesData, initial: true) { _, newData in
                favorites = (try? JSONDecoder().decode([String: String].self, from: newData)) ?? [:]
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("model-browser-close")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh catalog", systemImage: "arrow.clockwise") { Task { await refresh() } }
                        .labelStyle(.iconOnly)
                        .disabled(refreshing)
                        .accessibilityIdentifier("model-browser-refresh")
                }
            }
        }
    }

    private var browser: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                WorkspaceDirectorySearch(query: $search, prompt: "Search models", identifier: "model-browser-search")
                Picker("Model collection", selection: $scope) {
                    Text("All Models").tag(Scope.all)
                    Text("Favorites").tag(Scope.favorites)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("model-browser-scope")
            }
            .frame(maxWidth: 630)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            Divider()
            List {
                if refreshing { ProgressView("Refreshing model catalog…") }
                if refreshFailed {
                    Label("Couldn’t refresh. Showing the last catalog.", systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
                if scope == .all {
                    if searchTerm.isEmpty { defaultSection }
                    ForEach(visibleGroups) { group in provider(group) }
                    if visibleGroups.isEmpty {
                        emptyState(searchTerm.isEmpty ? "No models in the catalog" : "No matching models",
                                   icon: searchTerm.isEmpty ? "cpu" : "magnifyingglass",
                                   detail: searchTerm.isEmpty ? "You can still use the runner default or enter a model ID." : "Try a model name, ID, or provider.")
                    }
                    if searchTerm.isEmpty || visibleGroups.isEmpty || custom { customSection }
                } else {
                    favoritesSection
                }
            }
            .listStyle(.plain)
            .modifier(ModelCatalogScrollEdge())
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await refresh() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspacePaneSurface(palette.grouped))
    }

    private func emptyState(_ title: String, icon: String, detail: String) -> some View {
        ContentUnavailableView(title, systemImage: icon, description: Text(detail))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    @ViewBuilder private var favoritesSection: some View {
        if favoriteEntries.isEmpty {
            emptyState(searchTerm.isEmpty ? "No favorites yet" : "No matching favorites",
                       icon: searchTerm.isEmpty ? "star" : "magnifyingglass",
                       detail: searchTerm.isEmpty ? "Star a model in All Models to find it here." : "Search another name or switch to All Models.")
        } else {
            Section {
                catalogSectionLabel("Favorites on this device")
                ForEach(favoriteEntries, id: \.self) { id in
                    if let model = modelIndex[id] {
                        modelRow(model, favoriteCollection: true)
                    } else {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: favorites[id] ?? id)
                                Text("Unavailable in this catalog").font(.caption)
                            }
                            .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            favoriteButton(id, label: favorites[id] ?? id, favoriteCollection: true)
                        }
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("model-browser-favorite-" + id)
                    }
                }
            }
        }
    }

    private var defaultSection: some View {
        Section {
            catalogSectionLabel(runnerLabel)
            Button { select("") } label: {
                choiceRow("Runner default", note: catalog.configuredDefault, chosen: !custom && choice.base.isEmpty,
                          applied: current?.base == "", icon: "sparkles", detail: defaultProvenance)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("model-browser-default")
            .listRowBackground(Color.clear)
        }
    }

    private func catalogSectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
            .listRowBackground(palette.grouped)
            .listRowSeparator(.hidden)
    }

    private var defaultProvenance: String? {
        guard let source = catalog.defaultSource, !source.isEmpty else { return nil }
        return "Source: " + source
    }

    private func provider(_ group: SessionModelCatalog.Group) -> some View {
        let expanded = searchTerm.isEmpty ? !closedGroups.contains(group.id) : true
        return Section {
            Button {
                if !closedGroups.insert(group.id).inserted { closedGroups.remove(group.id) }
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: group.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text(group.models.count, format: .number)
                        .font(.caption.monospacedDigit())
                    if searchTerm.isEmpty {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!searchTerm.isEmpty)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(searchTerm.isEmpty ? (expanded ? "Expanded" : "Collapsed") : "")
            .accessibilityIdentifier("model-browser-provider-" + group.id)
            .listRowBackground(palette.grouped)
            .listRowSeparator(.hidden)
            if expanded {
                ForEach(group.models) { model in modelRow(model) }
            }
        }
    }

    private func modelRow(_ model: ChatModel, favoriteCollection: Bool = false) -> some View {
        let chosen = !custom && choice.base == model.id
        return HStack(spacing: 8) {
            Button { select(model.id) } label: {
                choiceRow(model.label, note: searchTerm.isEmpty || model.id == model.label ? nil : model.id,
                          chosen: chosen, applied: current?.base == model.id)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("model-browser-choice-" + model.id)
            favoriteButton(model.id, label: model.label, favoriteCollection: favoriteCollection)
        }
        .listRowBackground(chosen ? Color.accentColor.opacity(0.07) : Color.clear)
    }

    private func favoriteButton(_ id: String, label: String, favoriteCollection: Bool) -> some View {
        let starred = favorites[id] != nil
        return Button(starred ? "Remove favorite" : "Add favorite", systemImage: starred ? "star.fill" : "star") {
            toggleFavorite(id, label: label)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(starred ? Color.accentColor : Color.secondary)
        .frame(minWidth: 44, minHeight: 44)
        .accessibilityLabel(favoriteCollection && starred ? "Remove " + label + " from favorites"
                            : (starred ? "Remove favorite" : "Add favorite"))
        .accessibilityIdentifier(favoriteCollection ? "model-browser-favorite-" + id : "model-browser-star-" + id)
    }

    private func choiceRow(_ title: String, note: String?, chosen: Bool, applied: Bool = false,
                           icon: String? = nil, detail: String? = nil) -> some View {
        HStack(spacing: 10) {
            if let icon {
                Image(systemName: icon)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(.body.weight(chosen ? .semibold : .regular))
                if let note, !note.isEmpty {
                    Text(verbatim: note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if applied {
                    Text("In use").font(.caption).foregroundStyle(.secondary)
                }
                if let detail {
                    Text(verbatim: detail).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if chosen {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityAddTraits(chosen ? [.isSelected] : [])
    }

    private var customSection: some View {
        Section {
            catalogSectionLabel("Advanced")
            Button {
                custom = true
                editingCustom = true
            } label: {
                choiceRow("Enter Model ID", note: nil, chosen: custom, icon: "terminal")
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            if custom {
                TextField("Model ID", text: $customID)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($editingCustom)
                    .accessibilityIdentifier("model-browser-custom")
                    .listRowBackground(Color.clear)
                if !customID.isEmpty && customValue == nil {
                    Text("Enter a model ID without spaces, up to 256 bytes.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
        } footer: {
            if custom { Text("Custom IDs are not validated by the catalog.") }
        }
    }

    private var selectedName: String {
        selected.map { catalog.displayName(for: SessionModelChoice($0.base)) } ?? "Enter a model ID"
    }
    private var selectedProvider: String? {
        guard let selected, !selected.base.isEmpty else { return nil }
        return groups.first(where: { $0.models.contains(where: { $0.id == selected.base }) })?.name
    }

    private var inspector: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 7) {
                        Image(systemName: "cpu")
                            .font(.title2.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                        Text("Selected Model")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(verbatim: selectedName)
                            .font(.title2.weight(.semibold))
                            .accessibilityIdentifier("model-browser-inspector-title")
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        LabeledContent("Runner", value: runnerLabel)
                        if let selectedProvider { LabeledContent("Provider", value: selectedProvider) }
                        if let current { LabeledContent("In use", value: catalog.displayName(for: current)) }
                        if let id = selected?.base, !id.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Model ID").foregroundStyle(.secondary)
                                Text(verbatim: id).font(.footnote.monospaced()).textSelection(.enabled)
                            }
                        }
                        if selected?.base.isEmpty == true, let source = catalog.defaultSource, !source.isEmpty {
                            LabeledContent("Default source", value: source)
                        }
                    }
                    .font(.subheadline)
                    if catalog.supports1M == true {
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Context window")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            if selected?.base.isEmpty == false {
                                Picker("Context window", selection: contextBinding) {
                                    Text("Standard").tag(false)
                                    Text("1M").tag(true)
                                }
                                .pickerStyle(.segmented)
                                .accessibilityIdentifier("model-browser-context-segments")
                            } else {
                                Text(contextValue)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text(useDisabled ? "Model changes are currently unavailable; you can still browse the catalog." : (current == nil ? "Used when you create the session." : "Review and confirm the change before applying."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                useButton(expanded: true)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(palette.detail)
    }

    private var extendedContext: Bool { selected?.extended == true }
    private var contextValue: String {
        guard let selected else { return "Unavailable" }
        if selected.base.isEmpty { return "Runner-managed" }
        return extendedContext ? "1M" : "Standard"
    }

    private var contextBinding: Binding<Bool> {
        Binding(get: { extendedContext }, set: setExtended)
    }

    private var compactContextMenu: some View {
        Menu {
            Picker("Context window", selection: contextBinding) {
                Text("Standard").tag(false)
                Text("1M tokens").tag(true)
            }
        } label: {
            HStack(spacing: 4) {
                Text(contextValue + " context")
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.medium))
                    .accessibilityHidden(true)
            }
            .font(.footnote)
            .frame(minHeight: 36, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.borderless)
        .foregroundStyle(extendedContext ? Color.accentColor : Color.secondary)
        .disabled(selected?.base.isEmpty != false)
        .accessibilityLabel("Context window")
        .accessibilityValue(contextValue)
        .accessibilityIdentifier("model-browser-context")
    }

    private var compactActions: some View {
        VStack(alignment: .leading, spacing: 9) {
            if useDisabled {
                Text("Model changes are currently unavailable.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    compactSelection
                    Spacer(minLength: 0)
                    useButton(expanded: false)
                }
                VStack(alignment: .leading, spacing: 8) {
                    compactSelection
                    useButton(expanded: true)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var compactSelection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if catalog.supports1M != true {
                Text("Selected Model").font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: selectedName)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .accessibilityLabel("Selected model: " + selectedName)
                .accessibilityIdentifier("model-browser-selection")
            if catalog.supports1M == true {
                compactContextMenu
            }
        }
    }

    private func useButton(expanded: Bool) -> some View {
        Button {
            guard let selected, !useDisabled else { return }
            onUse(selected, catalog)
            if dismissOnUse { dismiss() }
        } label: {
            Text("Use Model")
                .frame(maxWidth: expanded ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent)
        .disabled(selected == nil || refreshing || useDisabled)
        .accessibilityIdentifier("model-browser-use")
    }

    private func select(_ id: String) {
        choice = SessionModelChoice(id)
        custom = false
        editingCustom = false
    }

    private func setExtended(_ enabled: Bool) {
        if custom && !enabled { customID = SessionModelChoice(customID).base }
        choice.extended = enabled
    }

    private func toggleFavorite(_ id: String, label: String) {
        var updated = favorites
        if updated.removeValue(forKey: id) == nil {
            guard updated.count < 64 else { return }
            updated[id] = label
        }
        if let data = try? JSONEncoder().encode(updated) { favoritesData = data }
    }

    @MainActor private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        refreshFailed = false
        defer { refreshing = false }
        do {
            let fresh = try await reload()
            try Task.checkCancellation()
            catalog = fresh
            groups = fresh.groups
            modelIndex = Self.index(groups)
            if fresh.supports1M != true { choice.extended = false }
            if !choice.base.isEmpty && !custom && modelIndex[choice.base] == nil {
                custom = true
                customID = choice.base
            }
        } catch {
            if !Task.isCancelled { refreshFailed = true }
        }
    }
}


// Search and the segmented control already occupy a dedicated, non-scrolling
// header. The system top-edge effect can extend far into the catalog on wide
// windows, blurring real rows even though they are below the fixed header.
// Keep the native List and controls; remove only its redundant top-edge effect.
private struct ModelCatalogScrollEdge: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}
