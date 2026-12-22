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
        print("PASS adaptive Markdown table widths, numeric detection, native alignment and continued window stability")
        print("PASS native Markdown history, code fences, headings, links, tables, lists and quotes")
    }
}
