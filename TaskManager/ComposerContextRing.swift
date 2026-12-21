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

    init?(_ context: ChatContext) {
        guard let used = context.used, used >= 0,
              let capacity = context.capacity, capacity > 0 else { return nil }
        let reported = context.percentage ?? context.contextPercent
        let value = reported.flatMap { $0.isFinite ? $0 : nil } ?? (100 * Double(used) / Double(capacity))
        percent = Int(min(100, max(0, value.rounded())))
    }
}

struct ComposerContextRing: View {
    let reading: ComposerContextReading

    private var tint: Color {
        switch reading.percent {
        case 85...: .red
        case 70...: .yellow
        default: .accentColor
        }
    }

    var body: some View {
        let fraction = Double(reading.percent) / 100
        let remaining = Color.secondary.opacity(0.23)
        if reading.percent == 0 {
            Capsule().strokeBorder(remaining, lineWidth: 2)
        } else if reading.percent == 100 {
            Capsule().strokeBorder(tint, lineWidth: 2)
        } else {
            // Same sweep as CSS conic-gradient(from -90deg): left midpoint,
            // passing over the top, while the original glass fill stays intact.
            Capsule().strokeBorder(
                AngularGradient(stops: [.init(color: tint, location: 0),
                                        .init(color: tint, location: fraction),
                                        .init(color: remaining, location: fraction),
                                        .init(color: remaining, location: 1)],
                                center: .center, startAngle: .degrees(-180), endAngle: .degrees(180)),
                lineWidth: 2
            )
        }
    }
}
