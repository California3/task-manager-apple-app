import Foundation

struct RunnerQuestion: Decodable, Identifiable, Equatable {
    enum Method: String, Decodable { case select, confirm, input, editor }
    let id: String
    let method: Method
    let title: String?
    let message: String?
    let options: [String]?
    let placeholder: String?
    let prefill: String?

    enum Choice: Equatable {
        case value(String), confirmed(Bool), cancelled
    }

    func accepts(_ choice: Choice) -> Bool {
        switch (method, choice) {
        case (.select, .value(let value)): options?.contains(value) == true
        case (.confirm, .confirmed), (.input, .value), (.editor, .value), (.input, .cancelled), (.editor, .cancelled): true
        default: false
        }
    }

    struct Answer: Encodable {
        let id: String
        let value: String?
        let confirmed: Bool?
        let cancelled: Bool?
    }

    func answer(_ choice: Choice) -> Answer? {
        guard !id.isEmpty, accepts(choice) else { return nil }
        switch choice {
        case .value(let value): return Answer(id: id, value: value, confirmed: nil, cancelled: nil)
        case .confirmed(let confirmed): return Answer(id: id, value: nil, confirmed: confirmed, cancelled: nil)
        case .cancelled: return Answer(id: id, value: nil, confirmed: nil, cancelled: true)
        }
    }
}

#if canImport(SwiftUI)
import SwiftUI

struct RunnerQuestionCard: View {
    let request: RunnerQuestion
    let isPending: Bool
    let onSubmit: (RunnerQuestion.Choice) async throws -> Void
    @State private var text: String
    @State private var picked: Int?
    @State private var sending = false
    @State private var failure: String?

    init(request: RunnerQuestion, isPending: Bool, onSubmit: @escaping (RunnerQuestion.Choice) async throws -> Void) {
        self.request = request
        self.isPending = isPending
        self.onSubmit = onSubmit
        _text = State(initialValue: request.prefill ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(request.title ?? "Runner question", systemImage: "questionmark.bubble")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let message = request.message, !message.isEmpty {
                Text(verbatim: message).font(.footnote)
            }
            Group {
                switch request.method {
                case .select:
                    let options = request.options ?? []
                    ForEach(options.indices, id: \.self) { index in
                        Button { picked = index } label: {
                            Label(options[index], systemImage: picked == index ? "largecircle.fill.circle" : "circle")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(picked == index ? .isSelected : [])
                    }
                    Button("Submit answer") {
                        if let picked, options.indices.contains(picked) { send(.value(options[picked])) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(picked == nil)
                case .confirm:
                    HStack {
                        Button("No") { send(.confirmed(false)) }.buttonStyle(.bordered)
                        Button("Yes") { send(.confirmed(true)) }.buttonStyle(.borderedProminent)
                    }
                case .input, .editor:
                    TextField(request.placeholder ?? "Answer", text: $text,
                              axis: request.method == .editor ? .vertical : .horizontal)
                        .lineLimit(request.method == .editor ? 3...8 : 1...1)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Cancel") { send(.cancelled) }.buttonStyle(.bordered)
                        Button("Submit answer") { send(.value(text)) }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .disabled(sending || !isPending)
            if sending { ProgressView("Submitting…") }
            if let failure { Text(verbatim: failure).font(.footnote).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityIdentifier("runner-question-" + request.id)
    }

    private func send(_ answer: RunnerQuestion.Choice) {
        guard isPending, !sending, request.accepts(answer) else { return }
        sending = true
        failure = nil
        Task { @MainActor in
            defer { sending = false }
            do { try await onSubmit(answer) }
            catch { failure = error.localizedDescription }
        }
    }
}
#endif
