import SwiftUI

/// A purely visual overlay of the transcript's initial loading state. It
/// never inserts placeholder turns into the scroll view or its anchor model.
struct ChatHistorySkeleton: View {
    let wide: Bool
    var bottomClearance: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private struct Bubble {
        let outgoing: Bool
        let width: CGFloat
        let lines: [CGFloat]
    }

    private let bubbles: [Bubble] = [
        .init(outgoing: false, width: 0.69, lines: [0.88, 0.64]),
        .init(outgoing: true,  width: 0.41, lines: [0.78]),
        .init(outgoing: false, width: 0.83, lines: [0.92, 0.73, 0.56]),
        .init(outgoing: true,  width: 0.51, lines: [0.82, 0.48]),
        .init(outgoing: false, width: 0.74, lines: [0.90, 0.65, 0.40]),
        .init(outgoing: true,  width: 0.34, lines: [0.68]),
        .init(outgoing: false, width: 0.58, lines: [0.91, 0.52])
    ]

    private var rowScale: CGFloat { min(max(scale, 1), 1.35) }

    var body: some View {
        GeometryReader { geometry in
            let gutter: CGFloat = wide ? 22 : 16
            let column = max(0, min(760, geometry.size.width) - gutter * 2)
            let clearance = min(max(0, bottomClearance), geometry.size.height / 3)
            let height = max(0, geometry.size.height - clearance - 24)
            Group {
                if reduceMotion || phase != .active {
                    silhouettes(width: column, height: height, timestamp: nil)
                } else {
                    // A quiet, staggered pulse with a rest interval, rather
                    // than an endless bright sweep. The timeline only exists
                    // while the initial-loading overlay is visible.
                    TimelineView(.animation(minimumInterval: 0.05)) { frame in
                        silhouettes(width: column, height: height, timestamp: frame.date)
                    }
                }
            }
            .frame(width: column, height: max(0, geometry.size.height - clearance), alignment: .center)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading conversation")
        .accessibilityIdentifier("chat-initial-progress")
        .allowsHitTesting(false)
    }

    private func rowHeight(_ bubble: Bubble) -> CGFloat {
        (32 + CGFloat(bubble.lines.count) * 15) * rowScale
    }

    private func visibleBubbles(height: CGFloat) -> [Bubble] {
        var result: [Bubble] = []
        var used: CGFloat = 0
        for bubble in bubbles {
            let next = rowHeight(bubble) + (result.isEmpty ? 0 : 13)
            guard used + next <= height else { break }
            result.append(bubble)
            used += next
        }
        return result
    }

    @ViewBuilder private func silhouettes(width: CGFloat, height: CGFloat, timestamp: Date?) -> some View {
        if width >= 72, height >= rowHeight(bubbles[1]) {
            let visible = visibleBubbles(height: height)
            let rows = visible.isEmpty ? [bubbles[1]] : visible
            VStack(spacing: 13) {
                ForEach(rows.indices, id: \.self) { index in
                    let bubble = rows[index]
                    let bubbleWidth = min(520, width * bubble.width)
                    placeholder(bubble, width: bubbleWidth)
                        .opacity(pulse(index: index, timestamp: timestamp))
                        .frame(maxWidth: .infinity, alignment: bubble.outgoing ? .trailing : .leading)
                }
            }
        }
    }

    private func placeholder(_ bubble: Bubble, width: CGFloat) -> some View {
        let inset = min(14 * rowScale, width / 4)
        let inner = max(1, width - inset * 2)
        return VStack(alignment: bubble.outgoing ? .trailing : .leading, spacing: 7 * rowScale) {
            ForEach(bubble.lines.indices, id: \.self) { index in
                Capsule()
                    .fill(Color.primary.opacity(0.13))
                    .frame(width: inner * bubble.lines[index], height: 8 * rowScale)
            }
            Capsule()
                .fill(Color.primary.opacity(0.075))
                .frame(width: min(inner * 0.46, 64), height: 5 * rowScale)
                .padding(.top, 1)
        }
        .padding(.horizontal, inset)
        .frame(width: width, height: rowHeight(bubble), alignment: bubble.outgoing ? .trailing : .leading)
        .background {
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(bubble.outgoing ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.065))
        }
    }

    private func pulse(index: Int, timestamp: Date?) -> Double {
        guard let timestamp else { return 1 }
        let offset = timestamp.timeIntervalSinceReferenceDate - Double(index) * 0.13
        let moment = offset.truncatingRemainder(dividingBy: 2.8)
        guard moment >= 0, moment < 1.8 else { return 0.70 }
        return 0.70 + 0.30 * (1 - cos(2 * .pi * moment / 1.8)) / 2
    }
}
