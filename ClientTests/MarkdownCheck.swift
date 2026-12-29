import Foundation
import SwiftUI

@main
struct MarkdownCheck {
    @MainActor static func main() {
        let report = "# Report\n\n> **Highlighted**\n\n3. [Read](https://example.invalid)\n4. Done\n\n```swift\nlet x = 1"
        let partial = ChatMarkdown.blocks(report)
        let complete = ChatMarkdown.blocks(report + "\n```\n\nFinished")
        precondition(partial.first?.heading == 1)
        precondition(partial.contains { $0.quoted && $0.text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true } })
        precondition(partial.contains { $0.marker == "3." && $0.text.runs.contains { $0.link?.scheme == "https" } })
        precondition(partial.last?.isCode == true && partial.last?.language == "swift")
        precondition(String(complete.first { $0.isCode }!.text.characters) == "let x = 1\n")
        precondition(String(complete.last!.text.characters) == "Finished")
        precondition(ChatMarkdown.blocks("[unsafe](file:///sample)").allSatisfy { $0.text.runs.allSatisfy { $0.link == nil } })
        let table = ChatMarkdown.blocks("| Name | Count |\n| --- | ---: |\n| [Notes](https://example.invalid) | 17 |")
        precondition(table.map(\.tableColumn) == [0, 1, 0, 1])
        precondition(table.map(\.tableHeader) == [true, true, false, false])
        precondition(table[2].text.runs.contains { $0.link?.host == "example.invalid" })
        precondition(Set(table.compactMap(\.tableRow)).count == 2)
        // AI Mail uses this exact parser with links disabled. Formatting
        // and visible labels survive, while URI and image targets stay inert.
        let mail = ChatMarkdown.blocks("## 邮件摘要\n\n**重要事项**\n\n- [Review](https://example.invalid)\n- [Unsafe](file:///private/test)\n\n| 状态 | 数量 |\n| --- | ---: |\n| [Ready](https://example.invalid) | 17 |\n\n![Remote](https://example.invalid/image.png)", allowsLinks: false)
        precondition(mail.first?.heading == 2 && String(mail.first!.text.characters) == "邮件摘要")
        precondition(mail.contains { $0.text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true } })
        precondition(mail.contains { $0.marker == "•" && String($0.text.characters) == "Review" })
        precondition(mail.filter { $0.tableID != nil }.count == 4)
        precondition(mail.allSatisfy { $0.text.runs.allSatisfy { $0.link == nil } })
        _ = ChatMarkdown(source: report, allowsLinks: false).body
        _ = ChatMarkdown(source: report).body
        let layout = ChatMarkdown.blocks("| Name | Count | Phase | Details |\n| --- | --- | :---: | --- |\n| Alpha | 1,234.50 | Ready | A longer description that should wrap and use more column space |\n| Beta | −12.5% | Done | Short |")
        let soft = ChatMarkdown.columnPresentation(layout, stableFromHeader: false)
        precondition(soft[1].alignment == .trailing && soft[1].numeric)
        precondition(soft[2].alignment == .center)
        precondition(soft[0].alignment == .leading && soft[3].widthUnits > soft[0].widthUnits)
        let headerOnly = ChatMarkdown.columnPresentation(layout.filter(\.tableHeader), stableFromHeader: true)
        precondition(headerOnly == ChatMarkdown.columnPresentation(layout, stableFromHeader: true))
        precondition(ChatMarkdown.numericValue("￥3,000"))
        precondition(ChatMarkdown.numericValue("(€1,234.50)") && ChatMarkdown.numericValue("−12.5%"))
        precondition(!ChatMarkdown.numericValue("2026-12-17") && !ChatMarkdown.numericValue("v1.2") && !ChatMarkdown.numericValue("cat 9"))
        // Verify the prepared render plan is identical to the original table
        // semantics, including header-only widths, duplicate-first and missing cells.
        for stable in [false, true] {
            let plan = ChatMarkdown.tablePresentation(layout, stableFromHeader: stable)
            precondition(plan.columns == ChatMarkdown.columnPresentation(layout, stableFromHeader: stable))
            let groups = Dictionary(grouping: layout) { $0.tableRow ?? 0 }
            precondition(plan.rows.map(\.id) == groups.keys.sorted())
            for row in plan.rows {
                let original = groups[row.id]!
                precondition(row.header == (original.first?.tableHeader == true))
                for i in plan.columns.indices {
                    let old = original.first { $0.tableColumn == i }
                    precondition(row.cells[i]?.block.text == old?.text)
                    precondition((row.cells[i]?.numeric == true) == (!row.header && old.map { ChatMarkdown.numericValue(String($0.text.characters.prefix(130))) } == true))
                }
            }
        }
        let cachedSource = "| Name | Count |\n| --- | --- |\n| [Link](https://example.invalid) | 200 |"
        let selected = ChatMarkdown.preparedSections(cachedSource, cacheLayout: true, allowsLinks: true, stableFromHeader: false)
        let stable = ChatMarkdown.preparedSections(cachedSource, cacheLayout: true, allowsLinks: true, stableFromHeader: true)
        precondition(selected.first?.table?.columns == ChatMarkdown.columnPresentation(ChatMarkdown.blocks(cachedSource), stableFromHeader: false))
        precondition(stable.first?.table?.columns == ChatMarkdown.columnPresentation(ChatMarkdown.blocks(cachedSource), stableFromHeader: true))
        let inert = ChatMarkdown.preparedSections(cachedSource, cacheLayout: true, allowsLinks: false, stableFromHeader: false)
        precondition(inert.flatMap { $0.table?.rows ?? [] }.flatMap { $0.cells.values }.allSatisfy { $0.block.text.runs.allSatisfy { $0.link == nil } })

        print("PASS adaptive Markdown table widths, numeric detection, native alignment and continued window stability")
        print("PASS native Markdown history, code fences, headings, links, tables, lists and quotes")
    }
}
