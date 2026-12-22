import Foundation

@main
struct MailBodyCheck {
    static func main() {
        let html = """
        <style>hidden style</style>
        <!-- hidden comment -->
        <table class="layout"><tr><td><p>Before report</p>
        <TABLE aria-label="A > B"><caption>Quality</caption>
        <tr><th colspan='2'>Daily report</th></tr>
        <tr><td>Metric<td>Amount
        <tr><td>A &amp; B<td>&#x2212;1.2%
        </TABLE>
        <img src="https://example.invalid/pixel" onerror="doNotRun()">
        <script>hidden script</script><p>After report &lt;b&gt;</p>
        </td></tr></table>
        """
        let blocks = MailBodyDocument.render(text: "Flattened fallback", html: html)
        precondition(blocks.count == 3)
        guard case .text(let first) = blocks[0], case .table(let table) = blocks[1],
              case .text(let last) = blocks[2] else { fatalError("Missing native document blocks") }
        precondition(first == "Before report" && last == "After report <b>")
        precondition(table.columnCount == 2)
        precondition(table.rows.map { $0.map(\.text) } == [["Daily report"], ["Metric", "Amount"], ["A & B", "−1.2%"]])
        precondition(table.rows[0].first?.columns == 2 && table.rows[0].first?.heading == true)
        let plain = MailBodyDocument.render(text: "Plain only", html: "<div>Alternate HTML</div>")
        guard case .text("Plain only") = plain.first else { fatalError("Missing plaintext fallback") }
        let markup = MailBodyDocument.render(text: nil, html: "<p>HTML only.</p><script>hidden</script>")
        guard case .text("HTML only.") = markup.first else { fatalError("Missing inert HTML fallback") }
        print("PASS Mail table structure, dual MIME preference, skipped resources, escaped markup and fallback")
    }
}
