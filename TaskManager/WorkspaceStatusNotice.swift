import SwiftUI

/// Transient status text must stay legible over a scrolling canvas.
struct WorkspaceStatusNotice: View {
    let message: String
    let icon: String
    let identifier: String
    let actionTitle: String?
    let actionIdentifier: String
    let action: (() -> Void)?

    init(_ message: String, icon: String, identifier: String = "", actionTitle: String? = nil,
         actionIdentifier: String = "", action: (() -> Void)? = nil) {
        self.message = message
        self.icon = icon
        self.identifier = identifier
        self.actionTitle = actionTitle
        self.actionIdentifier = actionIdentifier
        self.action = action
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                status.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                actionButton
            }
            VStack(alignment: .leading, spacing: 4) {
                status
                actionButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(minHeight: 44)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(WorkspaceNoticeSurface())
    }

    private var status: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(verbatim: message)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(identifier)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.primary)
    }

    @ViewBuilder private var actionButton: some View {
        if let actionTitle, let action {
            Button(actionTitle, action: action)
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .accessibilityIdentifier(actionIdentifier)
        }
    }
}


/// Regular Liquid Glass blurs the transcript behind a notice. Clear glass
/// lets the underlying text compete; use an opaque system surface when
/// increased contrast or reduced transparency is requested.
struct WorkspaceNoticeSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    var radius: CGFloat = 14
    var raised = false
    var interactive = false

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        if #available(iOS 26.0, *), !reduceTransparency, contrast != .increased {
            content.glassEffect(.regular.tint(Color(uiColor: .systemBackground).opacity(0.55))
                .interactive(interactive), in: shape)
        } else {
            content
                .background {
                    shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
                        .shadow(color: .black.opacity(raised ? 0.18 : 0), radius: 8, y: 3)
                }
                .overlay {
                    shape.strokeBorder(Color(uiColor: .separator).opacity(0.35))
                        .allowsHitTesting(false)
                }
        }
    }
}
