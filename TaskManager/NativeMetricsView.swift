import SwiftUI

private struct MetricSheet: Decodable, Identifiable, Equatable {
    struct Column: Codable, Equatable, Identifiable {
        let key: String
        var label: String
        var hidden: Bool?
        let color: String?
        let type: String?
        var highlight: String?
        var id: String { key }
    }
    struct ViewOptions: Decodable, Equatable {
        struct Sort: Decodable, Equatable { let key: String?; let dir: String? }
        let splitBy: String?
        let topK: Int?
        let sort: Sort?
    }
    let view: ViewOptions?
    let id: String
    let name: String
    let description: String?
    let columns: [Column]
    let rowCount: Int?
    let createdAt: Double?
    let updatedAt: Double?
}

private struct MetricRow: Decodable, Identifiable, Equatable {
    let id: Int
    let sheetId: String
    let data: [String: ChatToolValue]
    let note: String?
    let position: Double?
    let color: String?
    let cellColors: [String: ChatToolValue]?
    let createdAt: Double?
    let updatedAt: Double?
}

private struct MetricDocument: Decodable, Equatable {
    let sheet: MetricSheet
    let rows: [MetricRow]

    var completeForDeletion: Bool {
        !sheet.id.isEmpty && sheet.rowCount == rows.count
            && Set(rows.map(\.id)).count == rows.count
            && rows.allSatisfy { $0.sheetId == sheet.id }
    }
}

private enum MetricDeletionIssue: LocalizedError {
    case normalConnectionRequired, incompleteDocument

    var errorDescription: String? {
        switch self {
        case .normalConnectionRequired: "A normal server connection is required to verify and delete a sheet."
        case .incompleteDocument: "The server could not verify the complete sheet."
        }
    }
}

private struct MetricExtreme: OptionSet {
    let rawValue: Int
    static let minimum = Self(rawValue: 1)
    static let maximum = Self(rawValue: 2)
    var symbol: String {
        switch self {
        case .minimum: "arrow.down"
        case .maximum: "arrow.up"
        default: "arrow.up.arrow.down"
        }
    }
    var label: String {
        switch self {
        case .minimum: "Lowest"
        case .maximum: "Highest"
        default: "Highest and lowest"
        }
    }
}

private enum MetricPresentation {
    struct Group: Identifiable {
        let key: String?
        let rows: [MetricRow]
        let total: Int
        let extremes: [String: [Int: MetricExtreme]]
        var id: String? { key }
    }

    static func numeric(_ input: ChatToolValue?) -> Double? {
        switch input {
        case .number(let value): return value.isFinite ? value : nil
        case .string(let raw):
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: ",", with: "")
            if value.hasSuffix("%") { value.removeLast() }
            value.removeAll(where: \.isWhitespace)
            guard let number = Double(value), number.isFinite else { return nil }
            return number
        default: return nil
        }
    }

    static func text(_ input: ChatToolValue?) -> String {
        switch input {
        case nil, .null: ""
        case .object: "[object Object]"
        case .array(let values): values.map { text($0) }.joined(separator: ",")
        case .some(let value): value.literal ?? value.formatted
        }
    }

    static func groups(_ document: MetricDocument, sortKey: String?, descending: Bool, showAllRows: Bool) -> [Group] {
        let keys = Set(document.sheet.columns.map(\.key))
        let savedSort = document.sheet.view?.sort
        let k = sortKey ?? savedSort?.key
        let reverse = sortKey == nil ? savedSort?.dir == "desc" : descending
        let rows: [MetricRow]
        if let k, keys.contains(k) {
            rows = document.rows.enumerated().sorted { l, r in
                let a = l.element.data[k], b = r.element.data[k]
                let order: ComparisonResult
                if let x = numeric(a), let y = numeric(b) {
                    order = x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
                } else {
                    order = text(a).localizedCompare(text(b))
                }
                if order == .orderedSame { return l.offset < r.offset }
                return reverse ? order == .orderedDescending : order == .orderedAscending
            }.map(\.element)
        } else { rows = document.rows }

        let split = document.sheet.view?.splitBy.flatMap { keys.contains($0) ? $0 : nil }
        var names: [String?] = []
        var buckets: [String?: [MetricRow]] = [:]
        for row in rows {
            let label = split.map { key in
                let name = text(row.data[key]).trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? "—" : name
            }
            if buckets[label] == nil { names.append(label) }
            buckets[label, default: []].append(row)
        }
        return names.map { label in
            let all = buckets[label] ?? []
            let limit = showAllRows ? 0 : (document.sheet.view?.topK ?? 0)
            let visible = limit > 0 ? Array(all.prefix(limit)) : all
            var extremes: [String: [Int: MetricExtreme]] = [:]
            for column in document.sheet.columns where column.hidden != true {
                guard let mode = column.highlight, ["min", "max", "extremes"].contains(mode) else { continue }
                let values = visible.compactMap { row in numeric(row.data[column.key]).map { (row.id, $0) } }
                guard let low = values.map(\.1).min(), let high = values.map(\.1).max() else { continue }
                var marks: [Int: MetricExtreme] = [:]
                for (id, value) in values {
                    if value == high && mode != "min" { marks[id, default: []].insert(.maximum) }
                    if value == low && mode != "max" { marks[id, default: []].insert(.minimum) }
                }
                extremes[column.key] = marks
            }
            return Group(key: label, rows: visible, total: all.count, extremes: extremes)
        }
    }
}

private struct MetricImport: Encodable {
    struct Column: Encodable {
        let key: String
        let label: String
    }

    enum ParseError: LocalizedError {
        case tooLarge, noHeader, shape(Int), quote(Int), noRows, tooWide
        var errorDescription: String? {
            switch self {
            case .tooLarge: "Use at most 256 KB, 500 rows, and 4,000 characters per cell."
            case .noHeader: "Give every column a distinct, nonempty header."
            case .shape(let row): "Row \(row) has a different number of cells than the header."
            case .quote(let row): "Check the quotation marks in row \(row)."
            case .noRows: "Paste a header and at least one row of data."
            case .tooWide: "Use at most 40 columns."
            }
        }
    }

    let columns: [Column]
    let rows: [[String]]

    init(tsv: String) throws {
        guard tsv.utf8.count <= 256 * 1024 else { throw ParseError.tooLarge }
        var input = tsv.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if input.first == "\u{FEFF}" { input.removeFirst() }
        var iterator = input.makeIterator()
        var table = [[String]](), row = [String](), cell = ""
        var quoted = false, closedQuote = false, startedCell = false
        func finishCell() throws {
            guard cell.count <= 4_000 else { throw ParseError.tooLarge }
            row.append(cell)
            guard row.count <= 40 else { throw ParseError.tooWide }
            cell = ""
            closedQuote = false
            startedCell = false
        }
        func finishRow() throws {
            try finishCell()
            if table.isEmpty || row.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                table.append(row)
                guard table.count <= 501 else { throw ParseError.tooLarge }
            }
            row = []
        }
        while let ch = iterator.next() {
            if quoted {
                if ch == "\"" {
                    quoted = false
                    closedQuote = true
                } else {
                    cell.append(ch)
                }
            } else if closedQuote, ch == "\"" {
                cell.append(ch)
                quoted = true
                closedQuote = false
            } else if ch == "\t" {
                try finishCell()
            } else if ch == "\n" {
                try finishRow()
            } else if closedQuote {
                throw ParseError.quote(table.count + 1)
            } else if !startedCell && ch == "\"" {
                startedCell = true
                quoted = true
            } else {
                startedCell = true
                cell.append(ch)
            }
        }
        guard !quoted else { throw ParseError.quote(table.count + 1) }
        if startedCell || !row.isEmpty { try finishRow() }
        guard let first = table.first else { throw ParseError.noRows }
        let headers = first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard headers.allSatisfy({ !$0.isEmpty && $0.count <= 100 && !$0.contains(where: \.isNewline) }),
              Set(headers.map { $0.lowercased() }).count == headers.count else { throw ParseError.noHeader }
        guard table.count > 1 else { throw ParseError.noRows }
        for (i, line) in table.dropFirst().enumerated() where line.count != headers.count {
            throw ParseError.shape(i + 2)
        }
        columns = headers.enumerated().map { Column(key: "column_\($0.offset + 1)", label: $0.element) }
        rows = Array(table.dropFirst())
    }
}

private extension TaskManagerAPI {
    func metricSheets() async throws -> [MetricSheet] {
        struct Reply: Decodable { let sheets: [MetricSheet] }
        let r: Reply = try await request(["api", "metrics", "sheets"])
        return r.sheets
    }

    func importMetricSheet(name: String, data: MetricImport) async throws -> MetricSheet {
        struct Reply: Decodable { let sheet: MetricSheet; let importedRows: Int; let importedColumns: Int }
        let result: Reply = try await request(
            ["api", "metrics", "sheets", "import"],
            query: [URLQueryItem(name: "name", value: name), URLQueryItem(name: "format", value: "json")],
            method: "POST", body: JSONEncoder().encode(data), contentType: "application/json"
        )
        guard !result.sheet.id.isEmpty, result.sheet.name == name,
              result.importedRows == data.rows.count, result.importedColumns == data.columns.count,
              result.sheet.columns.map(\.key) == data.columns.map(\.key),
              result.sheet.columns.map(\.label) == data.columns.map(\.label) else { throw Failure.invalidResponse }
        return result.sheet
    }

    func metricDocument(_ id: String) async throws -> MetricDocument {
        let r: MetricDocument = try await request(["api", "metrics", "sheets", id])
        guard r.sheet.id == id else { throw Failure.invalidResponse }
        return r
    }

    // Resolve the authenticated configured transport once. Deletion and its
    // preflight must never traverse the cached/presentational Bridge router,
    // even when another task changes the route mode during a request.
    func metricDeletionRoute() async throws -> TaskManagerAPI {
        let route = await materializedNormalRoute() ?? self
        guard !route.hasDeferredNormalRoute, await route.normalRouteAvailable() else {
            throw MetricDeletionIssue.normalConnectionRequired
        }
        return route
    }

    private func metricDirectRequest<T: Decodable>(_ path: [String], method: String) async throws -> T {
        guard !hasDeferredNormalRoute else { throw MetricDeletionIssue.normalConnectionRequired }
        let result = try await directResourceResponse(.init(segments: path, query: [],
            method: method, body: nil, contentType: nil, headers: [:],
            rawText: false, timeout: 15, includeToken: true))
        guard (200..<300).contains(result.status) else { throw Failure.http(result.status) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(T.self, from: result.data) }
        catch { throw Failure.invalidResponse }
    }

    func metricDocumentForDeletion(_ id: String) async throws -> MetricDocument {
        let document: MetricDocument = try await metricDirectRequest(["api", "metrics", "sheets", id], method: "GET")
        guard document.sheet.id == id else { throw Failure.invalidResponse }
        guard document.completeForDeletion else { throw MetricDeletionIssue.incompleteDocument }
        return document
    }

    func deleteMetricSheet(_ id: String) async throws {
        guard !id.isEmpty else { throw Failure.invalidResponse }
        struct Reply: Decodable { let deleted: String }
        let reply: Reply = try await metricDirectRequest(["api", "metrics", "sheets", id], method: "DELETE")
        guard reply.deleted == id else { throw Failure.invalidResponse }
    }

    func saveMetricColumns(sheetID: String, columns: [MetricSheet.Column]) async throws -> MetricSheet {
        struct Patch: Encodable { let columns: [MetricSheet.Column] }
        let r: MetricSheet = try await request(
            ["api", "metrics", "sheets", sheetID], method: "PATCH",
            body: JSONEncoder().encode(Patch(columns: columns)), contentType: "application/json"
        )
        guard r.id == sheetID, r.columns == columns else { throw Failure.invalidResponse }
        return r
    }

    func reorderMetricRows(sheetID: String, ids: [Int]) async throws {
        struct Reply: Decodable { let reordered: Int }
        let reply: Reply = try await request(
            ["api", "metrics", "sheets", sheetID, "rows", "reorder"],
            method: "POST", body: JSONEncoder().encode(["ids": ids]), contentType: "application/json"
        )
        guard reply.reordered == ids.count else { throw Failure.invalidResponse }
    }

    func saveMetricSheet(id: String?, name: String, description: String) async throws -> MetricSheet {
        var path = ["api", "metrics", "sheets"]
        if let id { path.append(id) }
        let payload = ["name": name, "description": description]
        let r: MetricSheet = try await request(path, method: id == nil ? "POST" : "PATCH", body: JSONEncoder().encode(payload))
        guard !r.id.isEmpty, id == nil || r.id == id else { throw Failure.invalidResponse }
        return r
    }

    func saveMetricRow(sheet: String, id: Int?, changes: [String: String], note: String?) async throws {
        struct Create: Encodable { let data: [String: String]; let note: String? }
        struct Update: Encodable {
            let data_patch: [String: String]
            let note: String?
        }
        if let id {
            let row: MetricRow = try await request(["api", "metrics", "rows", String(id)], method: "PATCH",
                                                   body: JSONEncoder().encode(Update(data_patch: changes, note: note)))
            guard row.id == id, row.sheetId == sheet else { throw Failure.invalidResponse }
        } else {
            struct Reply: Decodable { let inserted: [MetricRow] }
            let result: Reply = try await request(["api", "metrics", "sheets", sheet, "rows"], method: "POST",
                                                  body: JSONEncoder().encode(Create(data: changes, note: note)))
            guard result.inserted.count == 1, result.inserted.first?.sheetId == sheet else { throw Failure.invalidResponse }
        }
    }

    func deleteMetricRow(sheet: String, id: Int) async throws {
        let row: MetricRow = try await request(["api", "metrics", "rows", String(id)])
        guard row.id == id, row.sheetId == sheet else { throw Failure.invalidResponse }
        struct Reply: Decodable { let deleted: Int }
        let result: Reply = try await request(["api", "metrics", "rows", String(id)], method: "DELETE")
        guard result.deleted == id else { throw Failure.invalidResponse }
    }
}

struct NativeMetricsView: View {
    let api: TaskManagerAPI
    @Environment(\.workspacePanePalette) private var palette
    @State private var sheets: [MetricSheet]?
    @State private var removedSheetIDs: Set<String> = []
    @State private var query = ""
    @State private var error: String?
    @State private var new = false
    @State private var importTSV = false

    private var shown: [MetricSheet] {
        let word = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (sheets ?? []).filter {
            word.isEmpty || $0.name.localizedCaseInsensitiveContains(word)
                || ($0.description ?? "").localizedCaseInsensitiveContains(word)
        }
    }

    var body: some View {
        Group {
            if let error, sheets == nil {
                ContentUnavailableView {
                    Label("Couldn’t load metrics", systemImage: "chart.bar.xaxis")
                } description: { Text(error) } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else if sheets == nil {
                ProgressView("Loading sheets…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(shown) { sheet in
                        NavigationLink {
                            MetricSheetScreen(api: api, sheetID: sheet.id, title: sheet.name,
                                              changed: { await load() }, removed: { id in
                                removedSheetIDs.insert(id)
                                sheets?.removeAll { $0.id == id }
                                await load()
                            })
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(sheet.name).font(.headline)
                                    if let summary = sheet.description, !summary.isEmpty {
                                        Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Text("\(sheet.rowCount ?? 0) rows · \(sheet.columns.count) columns")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 4)
                            } icon: {
                                Image(systemName: "tablecells")
                                    .font(.body.weight(.semibold)).foregroundStyle(.tint)
                            }
                        }
                        .accessibilityIdentifier("metrics-sheet-" + sheet.id)
                    }
                    if shown.isEmpty {
                        ContentUnavailableView(query.isEmpty ? "No metric sheets" : "No matching sheets",
                                               systemImage: "chart.bar.xaxis")
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .refreshable { await load() }
            }
        }
        .workspacePaneCanvas(palette.grouped)
        .widePageRail(.directory)
        .navigationTitle("Metrics")
        .searchable(text: $query, prompt: "Find a sheet")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Import TSV", systemImage: "square.and.arrow.down") { importTSV = true }
                    .accessibilityIdentifier("metrics-import-tsv")
                Button("New sheet", systemImage: "plus") { new = true }
            }
        }
        .navigationDestination(isPresented: $new) {
            MetricSheetEditor(api: api, sheet: nil) { _ in await load() }
        }
        .navigationDestination(isPresented: $importTSV) {
            MetricImportScreen(api: api) {
                query = ""
                await load()
            }
        }
        .task { await load() }
        .modifier(BridgeVisibleRefresh(api: api, interval: 180, resources: ["metricsSheets"]) { await load() })
    }

    @MainActor private func load() async {
        do {
            let result = try await api.metricSheets()
            try Task.checkCancellation()
            sheets = result.filter { !removedSheetIDs.contains($0.id) }
            error = nil
        } catch where !Task.isCancelled { self.error = error.localizedDescription }
        catch {}
    }
}

private struct MetricImportScreen: View {
    let api: TaskManagerAPI
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @FocusState private var editingTable: Bool
    @State private var name = ""
    @State private var bodyText = ""
    @State private var parsed: MetricImport?
    @State private var failure: String?
    @State private var confirm = false
    @State private var submitting = false
    @State private var needsVerification = false

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section("New sheet") {
                TextField("Sheet name", text: $name)
                    .accessibilityIdentifier("metrics-import-name")
            }
            Section {
                PasteButton(payloadType: String.self) { payload in
                    guard !submitting, !needsVerification, let text = payload.first else { return }
                    editingTable = false
                    bodyText = text
                }
                .accessibilityIdentifier("metrics-import-paste")
                .disabled(submitting || needsVerification)
                TextEditor(text: $bodyText)
                    .font(.body.monospaced()).frame(minHeight: 110)
                    .focused($editingTable)
                    .accessibilityLabel("Tab-separated data")
                    .accessibilityIdentifier("metrics-import-data")
                    .disabled(submitting || needsVerification)
                Button("Preview table") { preview() }
                    .accessibilityIdentifier("metrics-import-preview")
                    .disabled(bodyText.isEmpty || submitting || needsVerification)
            } header: {
                Text("Tab-separated data")
            } footer: {
                Text("Paste cells from a spreadsheet with column names in the first row. Values are imported as text.")
            }
            if let parsed {
                Section("Preview") {
                    Text("\(parsed.rows.count) rows · \(parsed.columns.count) columns")
                        .accessibilityIdentifier("metrics-import-count")
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: 6) {
                            previewRow(parsed.columns.map(\.label)).fontWeight(.semibold)
                            ForEach(0..<min(5, parsed.rows.count), id: \.self) { index in
                                previewRow(parsed.rows[index])
                            }
                        }
                    }
                    if parsed.rows.count > 5 {
                        Text("Showing the first 5 rows.").foregroundStyle(.secondary)
                    }
                    if submitting {
                        ProgressView("Importing…")
                    } else if !needsVerification {
                        Button("Create new sheet") { confirm = true }
                            .accessibilityIdentifier("metrics-import-save")
                            .disabled(title.isEmpty || title.count > 100)
                    }
                }
            }
            if let failure {
                Section { Text(failure).foregroundStyle(.red) }
            }
        }
        .scrollContentBackground(.hidden)
        .workspacePaneCanvas(palette.grouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Import TSV")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(submitting)
        #if DEBUG && targetEnvironment(simulator)
        .onAppear {
            let environment = ProcessInfo.processInfo.environment
            if bodyText.isEmpty, environment["TM_UI_FIXTURE"].flatMap(UUID.init(uuidString:)) != nil,
               let text = environment["TM_UI_METRIC_IMPORT_TSV"] {
                bodyText = text
            }
        }
        #endif
        .onChange(of: bodyText) {
            if !submitting && !needsVerification { parsed = nil; failure = nil }
        }
        .alert("Create a new sheet?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Import") { submit() }
        } message: {
            Text("Import the previewed rows into \(title). No existing sheets will be changed.")
        }
    }

    private func previewRow(_ values: [String]) -> some View {
        HStack(spacing: 12) {
            ForEach(values.indices, id: \.self) { index in
                Text(verbatim: values[index])
                    .lineLimit(2).frame(width: 126, alignment: .leading)
            }
        }
        .font(.callout)
    }

    private func preview() {
        editingTable = false
        do { parsed = try MetricImport(tsv: bodyText); failure = nil }
        catch { parsed = nil; failure = error.localizedDescription }
    }

    private func submit() {
        guard let parsed, !submitting, !needsVerification, !title.isEmpty, title.count <= 100 else { return }
        let name = title
        submitting = true
        Task {
            defer { submitting = false }
            do {
                _ = try await api.importMetricSheet(name: name, data: parsed)
                await changed()
                dismiss()
            } catch {
                await changed()
                needsVerification = true
                failure = "Couldn’t verify the import. Check the sheet list before importing again."
            }
        }
    }
}

private struct MetricSheetScreen: View {
    struct EditRoute: Identifiable, Hashable {
        let row: Int?
        var id: String { row.map(String.init) ?? "new" }
    }
    let api: TaskManagerAPI
    let sheetID: String
    let title: String
    let changed: () async -> Void
    let removed: (String) async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @State private var document: MetricDocument?
    @State private var failure: String?
    @State private var editSheet = false
    @State private var editColumns = false
    @State private var reorderRows = false
    @State private var rowRoute: EditRoute?
    @State private var selectedRowID: Int?
    @State private var showAllRows = false
    @State private var sortKey: String?
    @State private var descending = false
    @State private var export: URL?
    @State private var exporting = false
    @State private var confirmsDelete = false
    @State private var deleteSnapshot: MetricDocument?
    @State private var deleting = false
    @State private var needsDeleteVerification = false
    @State private var missingSheet = false

    init(api: TaskManagerAPI, sheetID: String, title: String, changed: @escaping () async -> Void,
         removed: @escaping (String) async -> Void) {
        self.api = api
        self.sheetID = sheetID
        self.title = title
        self.changed = changed
        self.removed = removed
    }

    private var columns: [MetricSheet.Column] { document?.sheet.columns.filter { $0.hidden != true } ?? [] }
    private var effectiveSortKey: String? { sortKey ?? document?.sheet.view?.sort?.key }
    private var effectiveDescending: Bool {
        sortKey == nil ? document?.sheet.view?.sort?.dir == "desc" : descending
    }

    private func value(_ row: MetricRow, _ key: String) -> String {
        guard let value = row.data[key], value != .null else { return "" }
        return value.literal ?? value.formatted
    }

    var body: some View {
        Group {
            if missingSheet {
                ContentUnavailableView {
                    Label("Sheet no longer available", systemImage: "tablecells")
                } description: {
                    Text(failure ?? "The server no longer has this sheet.")
                } actions: {
                    Button("Back to metrics") { Task { await finishRemoval() } }
                        .accessibilityIdentifier("metrics-missing-back")
                        .disabled(deleting)
                }
            } else if let failure, document == nil {
                ContentUnavailableView {
                    Label("Couldn’t open sheet", systemImage: "tablecells")
                } description: { Text(failure) } actions: { Button("Retry") { Task { await load() } } }
            } else if let document {
                let groups = MetricPresentation.groups(document, sortKey: sortKey, descending: descending,
                                                       showAllRows: showAllRows)
                let visibleCount = groups.reduce(0) { $0 + $1.rows.count }
                VStack(alignment: .leading, spacing: 0) {
                    sheetContext(document, visibleCount: visibleCount)
                    if let failure {
                        Text(failure).font(.footnote).foregroundStyle(.red).padding(12)
                            .accessibilityIdentifier("metrics-sheet-status")
                    }
                    if deleting { ProgressView("Checking sheet…").padding(12) }
                    if needsDeleteVerification {
                        Button("Check current status", systemImage: "arrow.clockwise") {
                            Task { await verifyDeletionStatus() }
                        }
                        .accessibilityIdentifier("metrics-check-delete-status")
                        .disabled(deleting)
                        .padding(12)
                    }
                    if let export {
                        ShareLink(item: export) { Label("Share exported TSV", systemImage: "square.and.arrow.up") }.padding(12)
                    }
                    if visibleCount == 0 {
                        ContentUnavailableView("No rows yet", systemImage: "tablecells")
                    } else {
                        dataGrid(groups)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Opening sheet…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle(document?.sheet.name ?? title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(deleting)
        .toolbar {
            if document != nil {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Column Settings", systemImage: "slider.horizontal.3") { editColumns = true }
                        .accessibilityIdentifier("metrics-column-settings")
                        .disabled(deleting || needsDeleteVerification)
                    Button("Add row", systemImage: "plus") { rowRoute = EditRoute(row: nil) }
                        .disabled(deleting || needsDeleteVerification)
                    Menu {
                        Button("Edit sheet", systemImage: "pencil") { editSheet = true }
                            .disabled(deleting || needsDeleteVerification)
                        Button("Export TSV", systemImage: "square.and.arrow.up") { Task { await exportTSV() } }
                            .disabled(exporting || deleting || needsDeleteVerification)
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }
                            .disabled(deleting || needsDeleteVerification)
                        Button("Delete sheet", systemImage: "trash", role: .destructive) {
                            deleteSnapshot = document
                            confirmsDelete = true
                        }
                        .accessibilityIdentifier("metrics-delete-sheet")
                        .disabled(deleting || exporting || needsDeleteVerification || document?.completeForDeletion != true)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Sheet actions")
                    .accessibilityIdentifier("metrics-sheet-actions")
                }
            }
        }
        .navigationDestination(isPresented: $editSheet) {
            if let sheet = document?.sheet {
                MetricSheetEditor(api: api, sheet: sheet) { _ in await refreshChanged() }
            }
        }
        .navigationDestination(isPresented: $editColumns) {
            if let sheet = document?.sheet {
                MetricColumnSettings(api: api, sheet: sheet) { verified in
                    document = verified
                    if let sortKey, !verified.sheet.columns.contains(where: { $0.key == sortKey && $0.hidden != true }) {
                        self.sortKey = nil
                    }
                    failure = nil
                    await changed()
                }
            }
        }
        .navigationDestination(isPresented: $reorderRows) {
            if let document {
                MetricRowOrderScreen(api: api, snapshot: document) { verified in
                    self.document = verified
                    sortKey = nil
                    failure = nil
                }
            }
        }
        .navigationDestination(item: $rowRoute) { route in
            if let document {
                let existing = document.rows.first { $0.id == route.row }
                if route.row != nil && existing == nil {
                    ContentUnavailableView("Row no longer available", systemImage: "tablecells")
                } else {
                    MetricRowEditor(api: api, sheetID: sheetID, columns: columns, initial: existing) {
                        await refreshChanged()
                    }
                }
            }
        }
        .alert("Delete this sheet?", isPresented: $confirmsDelete, presenting: deleteSnapshot) { snapshot in
            Button("Cancel", role: .cancel) { deleteSnapshot = nil }
            Button("Delete", role: .destructive) {
                Task { await deleteSheet(snapshot) }
            }
        } message: { snapshot in
            Text("Permanently delete \(snapshot.sheet.name) and all \(snapshot.rows.count) rows from the shared server? This cannot be undone.")
        }
        .task { await load() }
        .onDisappear {
            if let export { try? FileManager.default.removeItem(at: export.deletingLastPathComponent()); self.export = nil }
        }
    }

    private func sheetContext(_ document: MetricDocument, visibleCount: Int) -> some View {
        let sheet = document.sheet
        let loaded = document.rows.count
        let count = visibleCount == loaded ? "\(loaded) rows" : "\(visibleCount) of \(loaded) rows"
        return VStack(alignment: .leading, spacing: 6) {
            Label("Data table", systemImage: "tablecells")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
            if let summary = sheet.description, !summary.isEmpty {
                Text(verbatim: summary).font(.subheadline).lineLimit(2)
            }
            Text(count + " · \(columns.count) columns" +
                 (selectedRowID.map { " · Row #\($0) selected" } ?? ""))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .accessibilityIdentifier("metrics-grid-context")
            if visibleCount < loaded || (showAllRows && (sheet.view?.topK ?? 0) > 0) {
                Button(showAllRows ? "Use saved row limit" : "Show all rows") { showAllRows.toggle() }
                    .font(.subheadline)
                    .accessibilityIdentifier("metrics-toggle-row-limit")
            }
            if MetricRowOrderScreen.canReorder(document) {
                Button("Reorder rows", systemImage: "arrow.up.arrow.down") { reorderRows = true }
                    .font(.subheadline)
                    .accessibilityIdentifier("metrics-reorder")
                    .disabled(deleting || needsDeleteVerification)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(WorkspacePaneSurface(palette.grouped))
    }

    private func dataGrid(_ groups: [MetricPresentation.Group]) -> some View {
        GeometryReader { viewport in
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(groups) { group in
                            if let name = group.key {
                                HStack(spacing: 8) {
                                    Text(verbatim: name).fontWeight(.semibold).lineLimit(1)
                                    Text(group.rows.count < group.total
                                         ? "\(group.rows.count) of \(group.total) rows" : "\(group.total) rows")
                                        .foregroundStyle(.secondary)
                                }
                                .font(.footnote)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .secondarySystemGroupedBackground))
                                .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(group.rows) { row in
                                gridRow(row, extremes: group.extremes)
                            }
                        }
                    } header: {
                        gridHeader
                    }
                }
                .frame(width: max(viewport.size.width, gridWidth), alignment: .leading)
            }
        }
        .accessibilityIdentifier("metrics-data-grid")
    }

    private var gridWidth: CGFloat {
        56 + columns.reduce(0) { $0 + columnWidth($1) + 20 }
    }

    private var gridHeader: some View {
        HStack(spacing: 0) {
            Text("#").font(.caption.weight(.semibold))
                .frame(width: 56)
                .accessibilityLabel("Row number")
            ForEach(columns) { column in
                Button {
                    descending = effectiveSortKey == column.key && !effectiveDescending
                    sortKey = column.key
                } label: {
                    HStack {
                        Text(column.label).font(.subheadline.weight(.semibold)).lineLimit(2)
                        if effectiveSortKey == column.key {
                            Image(systemName: effectiveDescending ? "chevron.down" : "chevron.up")
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(width: columnWidth(column), alignment: .leading)
                    .padding(.horizontal, 10)
                }
                .buttonStyle(.plain)
                .accessibilityValue(effectiveSortKey == column.key ? (effectiveDescending ? "Descending" : "Ascending") : "")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(alignment: .bottom) { Divider() }

    }

    private func gridRow(_ row: MetricRow, extremes: [String: [Int: MetricExtreme]]) -> some View {
        Button {
            selectedRowID = row.id
            rowRoute = EditRoute(row: row.id)
        } label: {
            HStack(alignment: .top, spacing: 0) {
                Text("#\(row.id)").font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 56).padding(.vertical, 9)
                ForEach(columns) { column in
                    let text = value(row, column.key)
                    let number = column.type == "number" || ChatMarkdown.numericValue(text)
                    let mark = extremes[column.key]?[row.id]
                    HStack(spacing: 4) {
                        if let mark {
                            Image(systemName: mark.symbol)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                        Text(text.isEmpty ? "—" : text)
                            .font(number ? .callout.monospacedDigit() : .callout)
                            .lineLimit(3)
                            .accessibilityLabel(mark.map { "\(text), \($0.label)" } ?? (text.isEmpty ? "—" : text))
                    }
                    .frame(width: columnWidth(column), alignment: number ? .trailing : .leading)
                    .padding(.vertical, 9).padding(.horizontal, 10)
                    .background(mark == nil ? Color.clear : Color.accentColor.opacity(0.10))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(selectedRowID == row.id ? Color.accentColor.opacity(0.13) : .clear)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityAddTraits(selectedRowID == row.id ? .isSelected : [])
        .accessibilityIdentifier("metrics-row-\(row.id)")
        .disabled(deleting || needsDeleteVerification)
    }

    private func columnWidth(_ column: MetricSheet.Column) -> CGFloat {
        min(240, max(106, CGFloat(column.label.count) * 9 + 28))
    }

    @MainActor private func load() async {
        guard !deleting, !needsDeleteVerification, !missingSheet else { return }
        do {
            let result = try await api.metricDocument(sheetID)
            try Task.checkCancellation()
            guard !deleting, !needsDeleteVerification, !missingSheet else { return }
            document = result
            if let selectedRowID, !result.rows.contains(where: { $0.id == selectedRowID }) { self.selectedRowID = nil }
            failure = nil
        } catch where !Task.isCancelled { failure = error.localizedDescription }
        catch {}
    }

    @MainActor private func refreshChanged() async {
        await load()
        await changed()
    }

    @MainActor private func deleteSheet(_ snapshot: MetricDocument) async {
        guard !deleting, !exporting, !needsDeleteVerification, !missingSheet,
              snapshot.sheet.id == sheetID, snapshot.completeForDeletion,
              document == snapshot else {
            failure = "The sheet changed. Review it before trying again. Nothing was sent."
            return
        }
        deleteSnapshot = nil
        deleting = true
        failure = nil
        defer { deleting = false }
        let route: TaskManagerAPI
        do {
            route = try await api.metricDeletionRoute()
            let latest = try await route.metricDocumentForDeletion(sheetID)
            guard latest == snapshot else {
                applyDeleteRead(latest)
                failure = "The sheet changed on the server. Review it before trying again. Nothing was deleted."
                return
            }
        } catch TaskManagerAPI.Failure.http(404) {
            missingSheet = true
            document = nil
            failure = "The sheet no longer exists on the server. No deletion request was sent."
            return
        } catch {
            failure = "Couldn’t verify the sheet. Nothing was sent. \(error.localizedDescription)"
            return
        }
        do {
            try Task.checkCancellation()
            try await route.deleteMetricSheet(sheetID)
            await finishRemoval()
        } catch TaskManagerAPI.Failure.http(405), TaskManagerAPI.Failure.http(501) {
            failure = "This server doesn’t support deleting metric sheets."
        } catch {
            // A request can commit before losing its response. Keep the page
            // readable, but don't allow a second write before a fresh check.
            needsDeleteVerification = true
            failure = "Couldn’t verify the deletion. Check the current status before taking another action."
        }
    }

    @MainActor private func verifyDeletionStatus() async {
        guard needsDeleteVerification, !deleting else { return }
        deleting = true
        defer { deleting = false }
        do {
            let route = try await api.metricDeletionRoute()
            let latest = try await route.metricDocumentForDeletion(sheetID)
            applyDeleteRead(latest)
            needsDeleteVerification = false
            failure = "The sheet still exists. Review the current contents before trying again."
        } catch TaskManagerAPI.Failure.http(404) {
            missingSheet = true
            document = nil
            needsDeleteVerification = false
            failure = "The sheet is no longer on the server. No repeat deletion request was sent."
        } catch {
            failure = "Couldn’t verify the current status. No repeat deletion request was sent. \(error.localizedDescription)"
        }
    }

    @MainActor private func applyDeleteRead(_ latest: MetricDocument) {
        document = latest
        if let selectedRowID, !latest.rows.contains(where: { $0.id == selectedRowID }) { self.selectedRowID = nil }
    }

    @MainActor private func finishRemoval() async {
        deleting = true
        defer { deleting = false }
        dismiss()
        await removed(sheetID)
    }

    @MainActor private func exportTSV() async {
        guard !exporting else { return }
        exporting = true
        defer { exporting = false }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent("Metrics.tsv")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try await api.downloadResource(["api", "metrics", "sheets", sheetID, "export"],
                                           query: [.init(name: "format", value: "tsv")], to: file)
            if let export { try? FileManager.default.removeItem(at: export.deletingLastPathComponent()) }
            export = file
            failure = nil
        } catch {
            try? FileManager.default.removeItem(at: folder)
            failure = error.localizedDescription
        }
    }
}

private struct MetricRowOrderScreen: View {
    let api: TaskManagerAPI
    let snapshot: MetricDocument
    let saved: (MetricDocument) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePanePalette) private var palette
    @State private var draft: [MetricRow]
    @State private var confirm = false
    @State private var saving = false
    @State private var mustReopen = false
    @State private var failure: String?

    init(api: TaskManagerAPI, snapshot: MetricDocument, saved: @escaping (MetricDocument) -> Void) {
        self.api = api
        self.snapshot = snapshot
        self.saved = saved
        _draft = State(initialValue: snapshot.rows)
    }

    static func canReorder(_ document: MetricDocument) -> Bool {
        document.rows.count > 1 && complete(document)
    }

    private static func complete(_ document: MetricDocument) -> Bool {
        document.sheet.rowCount == document.rows.count
            && Set(document.rows.map(\.id)).count == document.rows.count
            && document.rows.allSatisfy { $0.sheetId == document.sheet.id }
    }

    var body: some View {
        List {
            Section {
                ForEach(draft) { row in
                    LabeledContent {
                        Text("#\(row.id)").monospacedDigit().foregroundStyle(.secondary)
                    } label: {
                        Text(verbatim: rowLabel(row)).lineLimit(2)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("metrics-reorder-row-\(row.id)")
                    .moveDisabled(saving || mustReopen)
                }
                .onMove { source, destination in
                    guard !saving, !mustReopen else { return }
                    draft.move(fromOffsets: source, toOffset: destination)
                }
            } header: { Text("Saved row order") }
              footer: { Text("Drag the handles to move rows. Sorting a column does not change this order.") }
            if let failure { Section { Text(failure).foregroundStyle(.red) } }
            if saving { Section { ProgressView("Saving order…") } }
        }
        .environment(\.editMode, .constant(.active))
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .workspacePaneCanvas(palette.grouped)
        .navigationTitle("Reorder rows")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save order") { confirm = true }
                    .accessibilityIdentifier("metrics-reorder-save")
                    .disabled(saving || mustReopen || draft.map(\.id) == snapshot.rows.map(\.id))
            }
        }
        .alert("Save this row order?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Save order") { submit() }
        } message: {
            Text("This updates the saved order of all rows in this sheet.")
        }
    }

    private func rowLabel(_ row: MetricRow) -> String {
        for column in snapshot.sheet.columns where column.hidden != true {
            guard let cell = row.data[column.key], cell != .null else { continue }
            let text = cell.literal ?? cell.formatted
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return "Row"
    }

    private func submit() {
        let original = snapshot.rows.map(\.id)
        let desired = draft.map(\.id)
        guard !saving, !mustReopen, Self.canReorder(snapshot), desired != original,
              desired.count == original.count, Set(desired) == Set(original) else { return }
        let sheetID = snapshot.sheet.id
        saving = true
        Task {
            defer { saving = false }
            guard let latest = try? await api.metricDocument(sheetID) else {
                failure = "Couldn’t check the current row order. Nothing was sent."
                return
            }
            guard Self.complete(latest), latest.rows.map(\.id) == original else {
                saved(latest)
                mustReopen = true
                failure = "The sheet changed. Go back and reopen Reorder rows to try again."
                return
            }
            // A timed-out POST may nevertheless have succeeded. Always read back, never auto-retry.
            _ = try? await api.reorderMetricRows(sheetID: sheetID, ids: desired)
            guard let verified = try? await api.metricDocument(sheetID),
                  Self.complete(verified), verified.rows.map(\.id) == desired else {
                mustReopen = true
                failure = "Couldn’t verify the saved order. Go back and refresh the sheet before trying again."
                return
            }
            saved(verified)
            dismiss()
        }
    }
}

private struct MetricColumnSettings: View {
    let api: TaskManagerAPI
    let sheet: MetricSheet
    let saved: (MetricDocument) async -> Void
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var columns: [MetricSheet.Column]
    @State private var newName = ""
    @State private var confirmsSave = false
    @State private var saving = false
    @State private var blocked = false
    @State private var failure: String?

    private enum Highlight: String, CaseIterable, Identifiable {
        case off = "", min, max, extremes
        var id: String { rawValue }
        var title: String {
            switch self {
            case .off: "Off"
            case .min: "Lowest value"
            case .max: "Highest value"
            case .extremes: "Highest and lowest"
            }
        }
    }

    init(api: TaskManagerAPI, sheet: MetricSheet, saved: @escaping (MetricDocument) async -> Void) {
        self.api = api
        self.sheet = sheet
        self.saved = saved
        _columns = State(initialValue: sheet.columns)
    }

    private var prepared: [MetricSheet.Column] {
        columns.map { column in
            var result = column
            result.label = result.label.trimmingCharacters(in: .whitespacesAndNewlines)
            result.hidden = result.hidden == true ? true : nil
            return result
        }
    }

    private var valid: Bool {
        !saving && !blocked && prepared != sheet.columns && !prepared.contains(where: { $0.label.isEmpty })
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Sheet", value: sheet.name)
                LabeledContent("Visible columns", value: "\(columns.filter { $0.hidden != true }.count) of \(columns.count)")
            }
            ForEach($columns) { $column in
                Section {
                    TextField("Column name", text: $column.label)
                        .accessibilityIdentifier("metrics-column-name-" + column.key)
                    Toggle("Show in table", isOn: Binding(
                        get: { column.hidden != true },
                        set: { column.hidden = $0 ? nil : true }
                    ))
                    .accessibilityIdentifier("metrics-column-visible-" + column.key)
                    Picker("Highlight", selection: Binding(
                        get: { Highlight(rawValue: column.highlight ?? "") ?? .off },
                        set: { column.highlight = $0 == .off ? nil : $0.rawValue }
                    )) {
                        ForEach(Highlight.allCases) { option in Text(option.title).tag(option) }
                    }
                    .accessibilityIdentifier("metrics-column-highlight-" + column.key)
                } header: {
                    Text(sheet.columns.first(where: { $0.key == column.key })?.label ?? "New column")
                }
            }
            Section {
                TextField("New column name", text: $newName)
                    .accessibilityIdentifier("metrics-column-new-name")
                Button("Add column", systemImage: "plus", action: add)
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("metrics-column-add")
            } footer: {
                Text("New columns start empty. Hiding a column doesn't remove its data.")
            }
            if let failure {
                Section { Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            }
            if saving { Section { ProgressView("Saving columns…") } }
        }
        .scrollContentBackground(.hidden)
        .workspacePaneCanvas(palette.grouped)
        .widePageRail(.settings)
        .navigationTitle("Column Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Save", systemImage: "checkmark") { confirmsSave = true }
                    .disabled(!valid)
                    .accessibilityIdentifier("metrics-columns-save")
            }
        }
        .alert("Save column settings?", isPresented: $confirmsSave) {
            Button("Cancel", role: .cancel) {}
            Button("Save") { Task { await submit() } }
        } message: {
            Text("The settings apply to this sheet for everyone using it. Existing values and row order stay unchanged.")
        }
    }

    private func add() {
        let label = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return }
        var index = columns.count + 1
        while columns.contains(where: { $0.key == "column_\(index)" }) { index += 1 }
        columns.append(.init(key: "column_\(index)", label: label, hidden: nil, color: nil, type: nil, highlight: nil))
        newName = ""
    }

    @MainActor private func submit() async {
        guard valid else { return }
        let desired = prepared
        saving = true
        failure = nil
        defer { saving = false }
        var writeStarted = false
        do {
            let current = try await api.metricDocument(sheet.id)
            guard current.sheet.columns == sheet.columns else {
                blocked = true
                failure = "Columns changed on the server. Reopen this page before editing."
                return
            }
            // The server replaces columns as a unit; avoid changing view options or row data.
            writeStarted = true
            _ = try await api.saveMetricColumns(sheetID: sheet.id, columns: desired)
            let verified = try await api.metricDocument(sheet.id)
            guard verified.sheet.columns == desired else { throw TaskManagerAPI.Failure.invalidResponse }
            await saved(verified)
            dismiss()
        } catch {
            blocked = writeStarted
            failure = writeStarted
                ? "Couldn’t verify the save. Go back and refresh the sheet before trying again."
                : "Couldn’t check the latest columns. No changes were sent."
        }
    }
}

private struct MetricSheetEditor: View {
    let api: TaskManagerAPI
    let sheet: MetricSheet?
    let saved: (MetricSheet) async -> Void
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var description: String
    @State private var saving = false
    @State private var failure: String?

    init(api: TaskManagerAPI, sheet: MetricSheet?, saved: @escaping (MetricSheet) async -> Void) {
        self.api = api; self.sheet = sheet; self.saved = saved
        _name = State(initialValue: sheet?.name ?? "")
        _description = State(initialValue: sheet?.description ?? "")
    }

    var body: some View {
        Form {
            TextField("Name", text: $name).accessibilityIdentifier("metrics-sheet-name")
            TextField("Description", text: $description, axis: .vertical)
            if let failure { Text(failure).foregroundStyle(.red) }
        }
        .scrollContentBackground(.hidden)
        .workspacePaneCanvas(palette.grouped)
        .widePageRail(.settings)
        .navigationTitle(sheet == nil ? "New sheet" : "Edit sheet")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Save", systemImage: "checkmark") { Task { await save() } }
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @MainActor private func save() async {
        saving = true
        defer { saving = false }
        do {
            let result = try await api.saveMetricSheet(id: sheet?.id, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                                        description: description)
            await saved(result)
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}

private struct MetricRowEditor: View {
    let api: TaskManagerAPI
    let sheetID: String
    let columns: [MetricSheet.Column]
    let initial: MetricRow?
    let saved: () async -> Void
    @Environment(\.workspacePanePalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String]
    @State private var note: String
    @State private var newColumn = ""
    @State private var newValue = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var confirmsDelete = false

    init(api: TaskManagerAPI, sheetID: String, columns: [MetricSheet.Column], initial: MetricRow?, saved: @escaping () async -> Void) {
        self.api = api; self.sheetID = sheetID; self.columns = columns; self.initial = initial; self.saved = saved
        _values = State(initialValue: Self.original(initial))
        _note = State(initialValue: initial?.note ?? "")
    }

    private static func original(_ row: MetricRow?) -> [String: String] {
        row?.data.mapValues { $0 == .null ? "" : ($0.literal ?? $0.formatted) } ?? [:]
    }

    var body: some View {
        Form {
            if !columns.isEmpty {
                Section("Columns") {
                    ForEach(columns) { column in
                        TextField(column.label, text: Binding(get: { values[column.key] ?? "" },
                                                               set: { values[column.key] = $0 }))
                            .accessibilityIdentifier("metrics-cell-" + column.key)
                    }
                }
            }
            if initial == nil || columns.isEmpty {
                Section("New column") {
                    TextField("Column name", text: $newColumn)
                    TextField("Value", text: $newValue)
                }
            }
            Section("Note") { TextField("Note", text: $note, axis: .vertical) }
            if let failure { Text(failure).foregroundStyle(.red) }
            if initial != nil {
                Button("Delete row", role: .destructive) { confirmsDelete = true }.disabled(busy)
            }
        }
        .scrollContentBackground(.hidden)
        .workspacePaneCanvas(palette.grouped)
        .widePageRail(.settings)
        .navigationTitle(initial == nil ? "Add row" : "Edit row")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Save", systemImage: "checkmark") { Task { await save() } }.disabled(busy)
            }
        }
        .alert("Delete this row?", isPresented: $confirmsDelete) {
            Button("Delete", role: .destructive) { Task { await remove() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes the row from the shared sheet.") }
    }

    @MainActor private func save() async {
        let originals = Self.original(initial)
        var patch = values.filter { (originals[$0.key] ?? "") != $0.value }
        let key = newColumn.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { patch[key] = newValue }
        let noteChange = note == (initial?.note ?? "") ? nil : note
        if initial != nil, patch.isEmpty && noteChange == nil { dismiss(); return }
        busy = true
        defer { busy = false }
        do {
            try await api.saveMetricRow(sheet: sheetID, id: initial?.id, changes: patch, note: noteChange)
            await saved()
            dismiss()
        } catch { failure = error.localizedDescription }
    }

    @MainActor private func remove() async {
        guard let initial else { return }
        busy = true
        defer { busy = false }
        do {
            try await api.deleteMetricRow(sheet: sheetID, id: initial.id)
            await saved()
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}
