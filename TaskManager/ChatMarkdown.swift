import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct ChatMarkdown: View, Equatable {
    let source: String

    struct Block {
        var text: AttributedString
        var heading: Int?
        var marker: String?
        var quoted = false
        var isCode = false
        var language: String?
    }

    static func blocks(_ source: String) -> [Block] {
        guard let document = try? AttributedString(markdown: source),
              !document.characters.isEmpty else { return [Block(text: AttributedString(source))] }
        return document.runs[\.presentationIntent].map { intent, range in
            var block = Block(text: AttributedString(document[range]))
            block.text.presentationIntent = nil
            for run in block.text.runs where run.link != nil {
                if let scheme = run.link?.scheme?.lowercased(), ["http", "https"].contains(scheme) { continue }
                block.text[run.range].link = nil
            }
            var ordinal: Int?
            for component in intent?.components ?? [] {
                switch component.kind {
                case .header(let level): block.heading = level
                case .listItem(let number): ordinal = number
                case .orderedList where block.marker == nil: block.marker = ordinal.map { "\($0)." }
                case .unorderedList where block.marker == nil: block.marker = "•"
                case .blockQuote: block.quoted = true
                case .codeBlock(let hint): block.isCode = true; block.language = hint
                default: break
                }
            }
            return block
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(Self.blocks(source).enumerated()), id: \.offset) { _, block in
                if block.isCode {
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
                            Text(verbatim: code).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    .padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if block.quoted { Rectangle().fill(.secondary).frame(width: 2).accessibilityHidden(true) }
                        if let marker = block.marker { Text(verbatim: marker) }
                        Text(block.text)
                            .font(block.heading.map { $0 == 1 ? .title2.bold() : .headline } ?? .body)
                            .accessibilityAddTraits(block.heading == nil ? [] : .isHeader)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}
