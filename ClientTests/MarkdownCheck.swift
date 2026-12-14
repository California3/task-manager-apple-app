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
        _ = ChatMarkdown(source: report).body
        print("PASS native Markdown history, unfinished and finished code fences, headings, links, lists and quotes")
    }
}
