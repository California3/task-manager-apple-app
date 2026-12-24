import Foundation

struct AskUserQuestionPayload: Decodable {
    struct Question: Decodable, Equatable {
        struct Option: Decodable, Equatable {
            let label: String
            let description: String?
        }

        let header: String?
        let question: String
        let multiSelect: Bool?
        let options: [Option]
    }

    let questions: [Question]

    /// Mirrors the Desktop SDK wire body. Never post arbitrary option labels
    /// from UI state; use indexes into the currently displayed request.
    func answer(for selection: [Int: Set<Int>]) -> String? {
        guard !questions.isEmpty else { return nil }
        var lines: [String] = []
        for (index, question) in questions.enumerated() {
            let picked = (selection[index] ?? []).sorted()
            guard !question.options.isEmpty, picked.allSatisfy(question.options.indices.contains),
                  question.multiSelect == true || picked.count == 1 else { return nil }
            let headings = [question.header, question.question].compactMap { $0 }.filter { !$0.isEmpty }
            let heading = headings.first ?? "Q\(index + 1)"
            lines.append(heading + ": " + picked.map { question.options[$0].label }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }
}

#if canImport(SwiftUI)
import SwiftUI

struct AskUserQuestionCard: View {
    let toolUseID: String
    let inputJSON: Data
    let pending: Bool
    var result: String? = nil
    var waitingStatus: String? = nil
    var retryPending: (() -> Void)? = nil
    let onSubmit: (String) async throws -> Void
    @State private var selected: [Int: Set<Int>] = [:]
    @State private var submitting = false
    @State private var submitted = false
    @State private var failure: String?

    private var payload: AskUserQuestionPayload? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(AskUserQuestionPayload.self, from: inputJSON)
    }

    private var editable: Bool { pending && !submitting && !submitted }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Agent question", systemImage: "questionmark.bubble")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let payload, !payload.questions.isEmpty {
                ForEach(payload.questions.indices, id: \.self) { index in
                    question(payload.questions[index], index: index)
                }
                if pending && !submitted {
                    Button(submitting ? "Submitting…" : "Submit answer") {
                        guard editable, let answer = payload.answer(for: selected) else { return }
                        submitting = true
                        failure = nil
                        Task { @MainActor in
                            defer { submitting = false }
                            do {
                                try await onSubmit(answer)
                                submitted = true
                            } catch {
                                failure = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!editable || payload.answer(for: selected) == nil)
                    .accessibilityIdentifier("agent-question-submit")
                }
            } else {
                Text("These choices cannot be displayed.").font(.footnote).foregroundStyle(.secondary)
            }
            if let failure {
                Text(verbatim: failure).font(.footnote).foregroundStyle(.red)
            }
            if submitted {
                Text("Answer sent").font(.footnote).foregroundStyle(.secondary)
            }
            if !pending || submitted {
                if let result, !result.isEmpty {
                    Text(verbatim: result).font(.footnote).foregroundStyle(.secondary)
                } else if !submitted, let waitingStatus {
                    HStack {
                        Text(verbatim: waitingStatus).font(.footnote).foregroundStyle(.secondary)
                        if let retryPending { Button("Retry", action: retryPending).buttonStyle(.bordered) }
                    }
                } else if !submitted {
                    Text("No longer awaiting an answer").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("agent-question-" + toolUseID)
    }

    private func question(_ question: AskUserQuestionPayload.Question, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let header = question.header, !header.isEmpty {
                Text(verbatim: header).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            Text(verbatim: question.question).font(.subheadline)
            if editable && question.multiSelect == true {
                Text("Select any that apply").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(question.options.indices, id: \.self) { choice in
                let option = question.options[choice]
                let checked = selected[index]?.contains(choice) == true
                if pending || submitted {
                    Button {
                        guard editable else { return }
                        if question.multiSelect == true {
                            var picks = selected[index] ?? []
                            if checked { picks.remove(choice) } else { picks.insert(choice) }
                            selected[index] = picks
                        } else {
                            selected[index] = [choice]
                        }
                    } label: {
                        optionRow(option, icon: question.multiSelect == true
                                  ? (checked ? "checkmark.square.fill" : "square")
                                  : (checked ? "largecircle.fill.circle" : "circle"))
                    }
                    .buttonStyle(.plain)
                    .disabled(!editable)
                    .accessibilityAddTraits(checked ? .isSelected : [])
                    .accessibilityIdentifier("agent-question-option-\(index)-\(choice)")
                } else {
                    optionRow(option, icon: "circle")
                }
            }
        }
    }

    private func optionRow(_ option: AskUserQuestionPayload.Question.Option, icon: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: option.label).font(.subheadline.weight(.medium))
                if let description = option.description, !description.isEmpty {
                    Text(verbatim: description).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}
#endif
