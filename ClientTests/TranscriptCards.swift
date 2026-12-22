import Foundation

@main
struct TranscriptCards {
    static func main() {
        func card(_ text: String) -> TaskTranscriptCard {
            guard let card = TaskTranscriptCard.parse(text) else { fatalError("Missing card: " + text) }
            return card
        }
        let done = card(#"<task-done task-id="a" type="build" name="Build &amp; Test">**Verified**</task-done>"# + "\n\nAfterwards")
        precondition(done.title == "Task done · Build & Test")
        precondition(done.status == "success" && done.detailInitiallyExpanded == false)
        precondition(done.summary == "**Verified**" && done.trailingText == "Afterwards")
        let failed = card(#"<task-done task-id="a" status="failed">Use &lt;none&gt; &amp; &#x4E2D;</task-done>"#)
        precondition(failed.summary == "Use <none> & 中" && failed.detailInitiallyExpanded == true)
        let intervention = card(#"<bg-intervention kind="runner" verdict="slow">assessment: Wait</bg-intervention>"#)
        precondition(intervention.events == ["assessment: Wait"] && intervention.detailInitiallyExpanded == true)
        let progress = card(#"<bg-task-progress iterations="2" health="flagged">Inspect output</bg-task-progress>"#)
        precondition(progress.metadata == ["Iterations: 2"] && progress.detailInitiallyExpanded == true)
        let review = card(#"<bg-review check="permissions">**Check settings**"#)
        precondition(review.summary == "**Check settings**" && review.detailInitiallyExpanded == true)
        let subagent = card("<subagent-result><title>Proofread</title><status>failed</status><error>Fixture failed</error><duration_ms>1000</duration_ms></subagent-result>")
        precondition(subagent.output == "Fixture failed" && subagent.metadata == ["Duration ms: 1000"])
        let result = card("<bg-task-result><task-id>42</task-id><exit-code>0</exit-code><summary>Finished</summary></bg-task-result>")
        precondition(result.metadata == ["Exit: 0"] && result.summary == "Finished")
        for example in ["<task-done><not-closed>", "<task-done />", "<task-done> </task-done>",
                        "Example: <task-done>test</task-done>", "```xml\n<task-done>test</task-done>\n```",
                        "<task-done-example>abc</task-done-example>", "<bg-review>incomplete"] {
            precondition(TaskTranscriptCard.parse(example) == nil, example)
        }
        print("PASS native task envelope parsing, metadata, defaults and plain-text fallbacks")
    }
}
