import SwiftUI
import UIKit

/// SwiftUI doesn't expose the division region of the host view. Read it from
/// UIKit in the same coordinate space as the two panes, not from screen height
/// or the remaining, keyboard-adjusted SwiftUI viewport.
@available(iOS 27.1, *)
struct DuoHorizontalDivisionProbe: UIViewRepresentable {
    let observesHinge: Bool
    let report: (CGRect?) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let probe = ProbeView()
        probe.isUserInteractionEnabled = false
        probe.isAccessibilityElement = false
        return probe
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.report = report
        if uiView.observesHinge != observesHinge {
            uiView.observesHinge = observesHinge
            uiView.setNeedsLayout()
        }
    }

    final class ProbeView: UIView {
        var observesHinge = false
        var report: ((CGRect?) -> Void)?
        private var lastRegion: CGRect?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let region = horizontalDivision()
            guard region != lastRegion else { return }
            lastRegion = region
            // UIKit invalidates layout when the division region changes.
            // Publish after the pass to avoid changing SwiftUI state during layout.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastRegion == region else { return }
                self.report?(region)
            }
        }

        private func horizontalDivision() -> CGRect? {
            guard let window, bounds.width > 0 else { return nil }
            #if DEBUG && targetEnvironment(simulator)
            let environment = ProcessInfo.processInfo.environment
            if environment["TM_UI_FIXTURE"] != nil,
               environment["TM_UI_DUO_TABLETOP"] == "1",
               window.bounds.height > window.bounds.width {
                let midpoint = convert(CGPoint(x: window.bounds.midX, y: window.bounds.midY), from: window)
                return CGRect(x: 0, y: midpoint.y - 7, width: bounds.width, height: 14)
            }
            #endif
            guard observesHinge else { return nil }

            // Query also in the window when the keyboard shortens the editor's
            // local view enough to put the hinge outside its current bounds.
            let local = reservedRegions(kind: .division).map { (frame: $0.frame, isActive: $0.isActive) }
            let fromWindow = window.reservedRegions(kind: .division).map {
                (frame: convert($0.frame, from: window), isActive: $0.isActive)
            }
            return (local + fromWindow)
                .filter { $0.isActive && !$0.frame.isNull && !$0.frame.isInfinite &&
                          $0.frame.width >= bounds.width * 0.5 &&
                          $0.frame.width > $0.frame.height * 4 }
                .max { $0.frame.width < $1.frame.width }?
                .frame.integral
        }
    }
}

/// Keeps transcript and composer identity when a fold opens or closes.
/// The lower area's spacer is intentional: tools stay next to the keyboard.
struct DuoTabletopChatLayout: Layout {
    let division: CGRect

    private func seam(in height: CGFloat) -> (above: CGFloat, below: CGFloat) {
        (above: min(height, max(0, division.minY - 8)),
         below: min(height, max(0, division.maxY + 8)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let fold = seam(in: bounds.height)
        subviews[0].place(at: bounds.origin, anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: fold.above))

        let available = max(0, bounds.height - fold.below)
        subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.maxY), anchor: .bottom,
                          proposal: ProposedViewSize(width: bounds.width, height: available))
    }
}

/// A short lower pane can occur with the on-screen keyboard or larger text.
/// Keep the send row reachable and let the user scroll to the rest of the
/// composer without moving it into the reserved division or hiding the keyboard.
struct DuoTabletopComposerArea<Content: View>: View {
    let active: Bool
    var expanded = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        if active {
            GeometryReader { viewport in
                ScrollView {
                    // The ScrollView normally proposes no height to its
                    // child. Give expansion the lower pane's real height,
                    // only exceeding it if the natural composer doesn't fit.
                    // No fixed minimum can strand the collapse button above
                    // the visible hinge-safe viewport on a short keyboard pane.
                    DuoTabletopComposerViewport(expansionHeight: expanded ? viewport.size.height : nil) {
                        content()
                    }
                }
                .defaultScrollAnchor(.bottom)
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.never)
                .accessibilityIdentifier("duo-tabletop-composer-area")
            }
        } else {
            content()
        }
    }
}

/// Retains the composer's native view identity during expansion. A tight
/// keyboard/accessibility viewport can still scroll to the intrinsic controls.
private struct DuoTabletopComposerViewport: Layout {
    let expansionHeight: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let natural = content.sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? natural.width,
                      height: max(natural.height, expansionHeight ?? 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: .init(width: bounds.width, height: expansionHeight == nil ? nil : bounds.height))
    }
}
