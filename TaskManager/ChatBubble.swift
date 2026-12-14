import SwiftUI

struct ChatBubble: View {
    let turn: ChatEvent
    let pinned: Bool
    let highlighted: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var outgoing: Bool { turn.role == "user" }

    var body: some View {
        HStack(spacing: 0) {
            if outgoing { Spacer(minLength: typeSize.isAccessibilitySize ? 8 : 36) }
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(outgoing ? "You" : "Assistant").font(.caption.weight(.semibold))
                    if pinned { Label("Pinned", systemImage: "pin.fill").font(.caption2) }
                }.foregroundStyle(.secondary)
                if outgoing {
                    Text(verbatim: turn.text).textSelection(.enabled)
                } else {
                    ChatMarkdown(source: turn.text).equatable()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 19, style: .continuous)
                    .fill(outgoing ? Color.accentColor.opacity(0.16) : Color(uiColor: .secondarySystemBackground))
            }
            .overlay {
                if highlighted {
                    RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(.tint, lineWidth: 2)
                }
            }
            .frame(maxWidth: 580, alignment: outgoing ? .trailing : .leading)
            if !outgoing { Spacer(minLength: typeSize.isAccessibilitySize ? 8 : 36) }
        }
        .accessibilityElement(children: .combine)
    }
}
