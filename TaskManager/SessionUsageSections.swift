import SwiftUI

struct SessionUsageSections: View {
    let usage: ChatUsage?
    let context: ChatContext?
    let showsContext: Bool
    let loading: Bool
    let usageError: String?
    let contextError: String?

    var body: some View {
        if showsContext {
            Section("Context window") {
                if let context, let fraction = context.fractionUsed, let used = context.used, let capacity = context.capacity {
                    let percent = fraction.formatted(.percent.precision(.fractionLength(0...1)))
                    LabeledContent("Context used", value: percent)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Context used")
                        .accessibilityValue(percent)
                        .accessibilityIdentifier("session-context-used")
                    ProgressView(value: fraction).accessibilityHidden(true)
                    Text("\(used.formatted()) of \(capacity.formatted()) tokens").font(.subheadline)
                    if let categories = context.categories, !categories.isEmpty {
                        DisclosureGroup("Context breakdown") {
                            ForEach(Array(categories.enumerated()), id: \.offset) { _, category in
                                LabeledContent(category.name, value: category.tokens.formatted())
                            }
                        }
                    }
                    if context.isAutoCompactEnabled == true, let threshold = context.autoCompactThreshold {
                        LabeledContent("Auto-compact threshold", value: threshold.formatted())
                    }
                } else if loading {
                    ProgressView("Loading context")
                } else {
                    Text(contextError ?? "Live context unavailable").foregroundStyle(.secondary)
                }
            }
        }
        Section("Session usage") {
            if let usage, usage.hasData {
                if let total = usage.totalTokens { LabeledContent("Total tokens", value: total.formatted()) }
                breakdown(usage.totals)
                if let rate = usage.cacheHitPct {
                    LabeledContent("Cache hit rate", value: (rate / 100).formatted(.percent.precision(.fractionLength(0...1))))
                }
                if !usage.byModel.isEmpty {
                    DisclosureGroup("Usage by model") {
                        ForEach(usage.byModel.keys.sorted(), id: \.self) { model in
                            if let amounts = usage.byModel[model] {
                                DisclosureGroup(model) { breakdown(amounts) }
                            }
                        }
                    }
                }
            } else if loading {
                ProgressView("Loading usage")
            } else {
                Text(usageError ?? "Usage unavailable").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func breakdown(_ item: TokenBreakdown) -> some View {
        if let cost = item.costUsd {
            LabeledContent("Estimated cost", value: cost.formatted(.currency(code: "USD").precision(.fractionLength(2...5))))
        }
        if let estimate = item.estimatedCostUsd, estimate > 0 {
            LabeledContent("At fallback prices", value: estimate.formatted(.currency(code: "USD").precision(.fractionLength(2...5))))
        }
        if let input = item.inputTokens { LabeledContent("Input tokens", value: input.formatted()) }
        if let output = item.outputTokens { LabeledContent("Output tokens", value: output.formatted()) }
        if let read = item.cacheReadInputTokens { LabeledContent("Cache read tokens", value: read.formatted()) }
        if let created = item.cacheCreationInputTokens { LabeledContent("Cache write tokens", value: created.formatted()) }
    }
}
