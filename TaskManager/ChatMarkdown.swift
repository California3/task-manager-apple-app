import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct ChatMarkdown: View, Equatable {
    let source: String
    let selectsText: Bool
    let continuedTable: Bool
    let cacheLayout: Bool
    let allowsLinks: Bool

    init(source: String, selectsText: Bool = true, continuedTable: Bool = false, cacheLayout: Bool = false, allowsLinks: Bool = true) {
        self.source = source
        self.selectsText = selectsText
        self.continuedTable = continuedTable
        self.cacheLayout = cacheLayout
        self.allowsLinks = allowsLinks
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.selectsText == rhs.selectsText
            && lhs.continuedTable == rhs.continuedTable && lhs.cacheLayout == rhs.cacheLayout
            && lhs.allowsLinks == rhs.allowsLinks
    }

    struct Block {
        var text: AttributedString
        var heading: Int?
        var marker: String?
        var quoted = false
        var isCode = false
        var language: String?
        var tableID: Int?
        var tableRow: Int?
        var tableColumn: Int?
        var tableHeader = false
        var tableAlignments: [PresentationIntent.TableColumn.Alignment] = []
        var depth = 0
    }

    static func blocks(_ source: String, allowsLinks: Bool = true) -> [Block] {
        guard let document = try? AttributedString(markdown: source),
              !document.characters.isEmpty else { return [Block(text: AttributedString(source))] }
        var seenListItems: Set<Int> = []
        return document.runs[\.presentationIntent].map { intent, range in
            var block = Block(text: AttributedString(document[range]))
            block.text.presentationIntent = nil
            for run in block.text.runs where run.link != nil {
                if allowsLinks, let scheme = run.link?.scheme?.lowercased(), ["http", "https"].contains(scheme) { continue }
                block.text[run.range].link = nil
            }
            for run in block.text.runs where run.inlinePresentationIntent?.contains(.code) == true {
                block.text[run.range].font = .system(.body, design: .monospaced)
            }
            var ordinal: Int?
            var itemID: Int?
            for component in intent?.components ?? [] {
                switch component.kind {
                case .header(let level): block.heading = level
                case .listItem(let number):
                    if ordinal == nil { ordinal = number; itemID = component.identity }
                    block.depth += 1
                case .orderedList where block.marker == nil: block.marker = ordinal.map { "\($0)." }
                case .unorderedList where block.marker == nil: block.marker = "•"
                case .blockQuote: block.quoted = true
                case .table(let columns):
                    block.tableID = component.identity
                    block.tableAlignments = columns.map(\.alignment)
                case .tableHeaderRow: block.tableRow = component.identity; block.tableHeader = true
                case .tableRow: block.tableRow = component.identity
                case .tableCell(let column): block.tableColumn = column
                case .codeBlock(let hint): block.isCode = true; block.language = hint
                default: break
                }
            }
            if let itemID, !seenListItems.insert(itemID).inserted { block.marker = nil }
            return block
        }
    }

    struct TableCellPresentation {
        let block: Block
        let numeric: Bool
    }
    struct TableRowPresentation: Identifiable {
        let id: Int
        let header: Bool
        let cells: [Int: TableCellPresentation]
    }
    struct TablePresentation {
        let rows: [TableRowPresentation]
        let columns: [ColumnPresentation]
    }

    struct SectionBlock {
        let block: Block
        var cells: [Block] = []
        var table: TablePresentation?
    }

    private static func layoutBlocks(_ source: String, allowsLinks: Bool, stableFromHeader: Bool) -> [SectionBlock] {
        var result: [SectionBlock] = []
        for block in blocks(source, allowsLinks: allowsLinks) {
            if let tableID = block.tableID, block.tableRow != nil, block.tableColumn != nil {
                if result.last?.block.tableID == tableID {
                    result[result.count - 1].cells.append(block)
                } else {
                    result.append(SectionBlock(block: block, cells: [block]))
                }
            } else {
                result.append(SectionBlock(block: block))
            }
        }
        for index in result.indices where !result[index].cells.isEmpty {
            result[index].table = tablePresentation(result[index].cells, stableFromHeader: stableFromHeader)
            // The row plan owns the blocks now; don't keep two arrays of cells.
            result[index].cells.removeAll(keepingCapacity: false)
        }
        return result
    }

    private final class CachedLayout {
        let sections: [SectionBlock]
        init(_ sections: [SectionBlock]) { self.sections = sections }
    }

    private static let transcriptLayouts: NSCache<NSString, CachedLayout> = {
        let cache = NSCache<NSString, CachedLayout>()
        cache.countLimit = 160
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

    // Internal for the synthetic regression benchmark. Never cache streaming
    // prefixes, inert/private documents, or resolved view geometry.
    static func preparedSections(_ source: String, cacheLayout: Bool, allowsLinks: Bool,
                                 stableFromHeader: Bool) -> [SectionBlock] {
        guard cacheLayout, allowsLinks else {
            return layoutBlocks(source, allowsLinks: allowsLinks, stableFromHeader: stableFromHeader)
        }
        let key = ((stableFromHeader ? "H:" : "T:") + source) as NSString
        if let cached = transcriptLayouts.object(forKey: key) { return cached.sections }
        let sections = layoutBlocks(source, allowsLinks: allowsLinks, stableFromHeader: stableFromHeader)
        let blocks = sections.reduce(0) { total, section in
            total + 1 + (section.table?.rows.reduce(0) { $0 + $1.cells.count } ?? 0)
        }
        transcriptLayouts.setObject(CachedLayout(sections), forKey: key,
                                    cost: source.utf8.count * 4 + blocks * 320)
        return sections
    }

    private var sections: [SectionBlock] {
        Self.preparedSections(source, cacheLayout: cacheLayout, allowsLinks: allowsLinks,
                              stableFromHeader: !selectsText)
    }

    enum ColumnAlignment: Equatable { case leading, center, trailing }
    struct ColumnPresentation: Equatable {
        let alignment: ColumnAlignment
        let widthUnits: Int
        let numeric: Bool
    }

    private static let numberPattern = try! NSRegularExpression(
        pattern: #"^[+−-]?\s*(?:\p{Sc}\s*)?(?:\p{Nd}+(?:[.,٬٫’\p{Zs}]\p{Nd}+)*|[.,٫]\p{Nd}+)(?:[eE][+−-]?\p{Nd}+)?(?:\s*[%‰％]|\s*\p{Sc})?$"#
    )

    static func numericValue(_ value: String) -> Bool {
        var candidate = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.first == "(" && candidate.last == ")" {
            candidate = String(candidate.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard !candidate.isEmpty, candidate.utf16.count <= 128 else { return false }
        return numberPattern.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)) != nil
    }

    static func columnPresentation(_ cells: [Block], stableFromHeader: Bool) -> [ColumnPresentation] {
        let byColumn = Dictionary(grouping: cells) { $0.tableColumn ?? 0 }
        let columnCount = max((byColumn.keys.max() ?? -1) + 1, cells.first?.tableAlignments.count ?? 0)
        let explicit = cells.first?.tableAlignments ?? []
        return (0..<columnCount).map { index in
            let column = byColumn[index] ?? []
            let header = column.first(where: \.tableHeader).map { String($0.text.characters.prefix(44)) } ?? ""
            let body = column.lazy.filter { !$0.tableHeader }.prefix(12)
                .map { String($0.text.characters.prefix(130)).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !["—", "–", "-", "N/A"].contains($0) }
            let numericHeader = ["#", "n", "count", "total", "amount", "price", "cost", "rate", "change", "%",
                                 "数量", "合计", "总数", "价格", "金额", "比例", "占比"].contains(header.lowercased())
            // Keep continued Wiki regions stable: body samples only affect chat columns.
            let numeric = stableFromHeader ? numericHeader : (!body.isEmpty && body.allSatisfy(numericValue))
            let alignment: ColumnAlignment = switch explicit.indices.contains(index) ? explicit[index] : .left {
            case .center: .center
            case .right: .trailing
            case .left: numeric ? .trailing : .leading
            @unknown default: numeric ? .trailing : .leading
            }
            let measured = (stableFromHeader ? [header] : [header] + body).map { value in
                value.prefix(40).reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
            }.max() ?? 0
            let proseHeader = ["description", "details", "notes", "context", "summary", "描述", "详情", "说明", "备注", "摘要"]
                .contains(header.lowercased())
            let floor = numeric ? 12 : (stableFromHeader ? (proseHeader ? 29 : 17) : 10)
            return ColumnPresentation(alignment: alignment,
                                      widthUnits: min(numeric ? 24 : 33, max(floor, measured)),
                                      numeric: numeric)
        }
    }

    @ScaledMetric(relativeTo: .callout) private var columnUnit: CGFloat = 7.4
    @ScaledMetric(relativeTo: .callout) private var horizontalPadding: CGFloat = 11
    @ScaledMetric(relativeTo: .callout) private var verticalPadding: CGFloat = 8
    @Environment(\.displayScale) private var displayScale

    static func tablePresentation(_ cells: [Block], stableFromHeader: Bool) -> TablePresentation {
        let grouped = Dictionary(grouping: cells) { $0.tableRow ?? 0 }
        let rows = grouped.keys.sorted().map { id in
            let row = grouped[id] ?? []
            let header = row.first?.tableHeader == true
            var mapped: [Int: TableCellPresentation] = [:]
            for block in row {
                guard let column = block.tableColumn, mapped[column] == nil else { continue }
                mapped[column] = .init(block: block,
                    numeric: !header && numericValue(String(block.text.characters.prefix(130))))
            }
            return TableRowPresentation(id: id, header: header, cells: mapped)
        }
        return TablePresentation(rows: rows, columns: columnPresentation(cells, stableFromHeader: stableFromHeader))
    }

    private func table(_ plan: TablePresentation, hideHeader: Bool) -> some View {
        let rows = plan.rows.filter { !hideHeader || !$0.header }
        let columns = plan.columns
        return ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    let header = row.header
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(columns.indices, id: \.self) { index in
                            let cell = row.cells[index]
                            let column = columns[index]
                            let numeric = cell?.numeric == true
                            let placement = numeric && column.alignment != .center ? .trailing : column.alignment
                            let align: Alignment = switch placement {
                            case .leading: .topLeading
                            case .center: .top
                            case .trailing: .topTrailing
                            }
                            let textAlign: TextAlignment = switch placement {
                            case .leading: .leading
                            case .center: .center
                            case .trailing: .trailing
                            }
                            let font: Font = header ? .callout.weight(.semibold) : .callout
                            Text(cell?.block.text ?? AttributedString())
                                .font(numeric ? font.monospacedDigit() : font)
                                .multilineTextAlignment(textAlign)
                                .accessibilityAddTraits(header ? .isHeader : [])
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(width: CGFloat(column.widthUnits) * columnUnit, alignment: align)
                                .padding(.horizontal, horizontalPadding)
                                .padding(.vertical, verticalPadding)
                                .modifier(MarkdownSelection(enabled: selectsText))
                        }
                    }
                    .background(header ? Color.primary.opacity(0.065) : .clear)
                    .overlay(alignment: .bottom) {
                        if row.id != rows.last?.id || header {
                            Rectangle().fill(Color.primary.opacity(header ? 0.14 : 0.08))
                                .frame(height: 1 / displayScale)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: columns.reduce(CGFloat.zero) { $0 + CGFloat($1.widthUnits) * columnUnit + 2 * horizontalPadding })
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 9))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .accessibilityIdentifier("chat-markdown-table")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(sections.enumerated()), id: \.offset) { offset, section in
                let block = section.block
                if let plan = section.table {
                    table(plan, hideHeader: continuedTable && offset == 0)
                } else if block.isCode {
                    let code = String(block.text.characters)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(verbatim: block.language ?? "Code").font(.caption)
                            Spacer()
                            Button("Copy code", systemImage: "doc.on.doc") {
                                #if canImport(UIKit)
                                UIPasteboard.general.string = code
                                #elseif canImport(AppKit)
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(code, forType: .string)
                                #endif
                            }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                        ScrollView(.horizontal) {
                            Text(verbatim: code).font(.system(.callout, design: .monospaced)).fixedSize().modifier(MarkdownSelection(enabled: selectsText))
                        }
                    }
                    .padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let marker = block.marker { Text(verbatim: marker).fixedSize() }
                        Text(block.text)
                            .font(block.heading.map { $0 == 1 ? .title2.bold() : .headline } ?? .body)
                            .accessibilityAddTraits(block.heading == nil ? [] : .isHeader)
                            .fixedSize(horizontal: false, vertical: true)
                            .modifier(MarkdownSelection(enabled: selectsText))
                    }
                    .padding(.leading, CGFloat(min(max(block.depth - 1, 0), 3) * 10 + (block.quoted ? 9 : 0)))
                    .overlay(alignment: .leading) {
                        if block.quoted { Capsule().fill(.secondary.opacity(0.55)).frame(width: 2).accessibilityHidden(true) }
                    }
                }
            }
        }
    }
}


private struct MarkdownSelection: ViewModifier {
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.textSelection(.enabled) }
        else { content }
    }
}
