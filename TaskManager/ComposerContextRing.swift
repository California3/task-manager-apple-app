import SwiftUI

private struct ChatContextTabVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var chatContextTabVisible: Bool {
        get { self[ChatContextTabVisibleKey.self] }
        set { self[ChatContextTabVisibleKey.self] = newValue }
    }
}

struct ComposerContextReading {
    let percent: Int
    let used: Int
    let capacity: Int

    init?(_ context: ChatContext) {
        guard let used = context.used, used >= 0,
              let capacity = context.capacity, capacity > 0 else { return nil }
        self.used = used
        self.capacity = capacity
        let reported = context.percentage ?? context.contextPercent
        let value = reported.flatMap { $0.isFinite ? $0 : nil } ?? (100 * Double(used) / Double(capacity))
        percent = Int(min(100, max(0, value.rounded())))
    }

    var tint: Color {
        switch percent {
        case 85...: .red
        case 70...: .orange
        default: .blue
        }
    }
}

// An actual capsule perimeter, starting at the left midpoint and sweeping
// over the top. An opaque foreground stroke stays visible over Liquid Glass.
private struct ComposerContextSweep: Shape {
    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: 1.5, dy: 1.5)
        let radius = min(bounds.width, bounds.height) / 2
        guard radius > 0 else { return Path() }
        let left = CGPoint(x: bounds.minX + radius, y: bounds.midY)
        let right = CGPoint(x: bounds.maxX - radius, y: bounds.midY)
        var path = Path()
        path.move(to: CGPoint(x: bounds.minX, y: bounds.midY))
        path.addArc(center: left, radius: radius, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.addLine(to: CGPoint(x: right.x, y: bounds.minY))
        path.addArc(center: right, radius: radius, startAngle: .degrees(270), endAngle: .degrees(450), clockwise: false)
        path.addLine(to: CGPoint(x: left.x, y: bounds.maxY))
        path.addArc(center: left, radius: radius, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.closeSubpath()
        return path
    }
}

struct ComposerContextRing: View {
    let reading: ComposerContextReading

    var body: some View {
        ZStack {
            Capsule().strokeBorder(.secondary.opacity(0.22), lineWidth: 1)
            if reading.percent > 0 {
                ComposerContextSweep()
                    .trim(from: 0, to: Double(reading.percent) / 100)
                    .stroke(reading.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct ComposerContextSummary: View {
    let reading: ComposerContextReading

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Context").font(.subheadline.weight(.semibold))
                Spacer(minLength: 12)
                Text("\(reading.percent)%").font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(reading.tint)
            }
            ProgressView(value: Double(reading.percent), total: 100)
                .tint(reading.tint)
            Text("\(reading.used.formatted(.number.notation(.compactName))) / \(reading.capacity.formatted(.number.notation(.compactName))) tokens")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("composer-context-summary")
    }
}
