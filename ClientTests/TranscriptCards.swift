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

        let genericSource = #"<workflow id='a>b' note="quoted 'value'">**Before**<step key="one"><result>Done & okay</result>after</step><empty /></workflow>"#
            + "\n<verification>Pass</verification>\n\nTrailing prose"
        guard let generic = GenericTranscriptCard.parse(genericSource) else { fatalError("Generic tree missing") }
        precondition(generic.roots.map(\.name) == ["workflow", "verification"])
        precondition(generic.trailingText == "Trailing prose")
        let root = generic.roots[0]
        precondition(root.attributes.map(\.value) == ["a>b", "quoted 'value'"])
        guard case .text("**Before**") = root.items[0],
              case .node(let step) = root.items[1],
              case .node(let empty) = root.items[2],
              case .node(let resultNode) = step.items[0],
              case .text("Done & okay") = resultNode.items[0],
              case .text("after") = step.items[1] else { fatalError("Mixed content order lost") }
        precondition(step.name == "step" && empty.name == "empty" && empty.items.isEmpty)
        let exampleInCard = "<event>\n```xml\n<something>not a child</something>\n```\n`<inline>`\n<item>yes</item></event>"
        guard let literal = GenericTranscriptCard.parse(exampleInCard),
              case .text(let code) = literal.roots[0].items[0],
              case .node(let child) = literal.roots[0].items[1] else { fatalError("Code became structure") }
        precondition(code.contains("<something>") && code.contains("<inline>") && child.name == "item")
        for example in ["prefix <unknown>x</unknown>", "`<unknown>x</unknown>`",
                        "```xml\n<unknown>x</unknown>\n```", "<div>HTML</div>",
                        "<task-done>Known</task-done>", "<unknown/>", "<unknown>incomplete",
                        "<unknown><child></unknown>", "<unknown></unknown><next>",
                        "<unknown attr=unquoted></unknown>", "<unknown></other>",
                        "<unknown><!DOCTYPE x></unknown>", "<unknown></unknown></extra>",
                        String(repeating: "<a-tag>", count: 9) + String(repeating: "</a-tag>", count: 9),
                        "<a-tag>" + String(repeating: "<x />", count: 130) + "</a-tag>",
                        "<unknown>" + String(repeating: "x", count: 12_000) + "</unknown>"] {
            precondition(GenericTranscriptCard.parse(example) == nil, example.prefix(100).description)
        }
        print("PASS generic transcript hierarchy, mixed content, attributes, code, safety and limits")

        print("PASS native task envelope parsing, metadata, defaults and plain-text fallbacks")
    }
}
