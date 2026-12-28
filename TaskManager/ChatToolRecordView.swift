import SwiftUI

// Surface a user-initiated disclosure change *before* its size changes.
// Other uses (for example the worker detail page) keep their native behavior
// unless their containing transcript explicitly installs an anchor callback.
private struct TranscriptDisclosureChangeKey: EnvironmentKey {
    static let defaultValue: ((Bool) -> Void)? = nil
}

extension EnvironmentValues {
    var transcriptDisclosureChange: ((Bool) -> Void)? {
        get { self[TranscriptDisclosureChangeKey.self] }
        set { self[TranscriptDisclosureChangeKey.self] = newValue }
    }
}

struct TranscriptDisclosureGroup<Content: View, Header: View>: View {
    @Binding var isExpanded: Bool
    @Environment(\.transcriptDisclosureChange) private var willChange
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Header

    var body: some View {
        DisclosureGroup(isExpanded: Binding(get: { isExpanded }, set: { value in
            guard value != isExpanded else { return }
            willChange?(value)
            isExpanded = value
        }), content: content, label: label)
    }
}

struct ChatToolRecordView: View {
    let call: ChatToolCall
    let result: ChatToolResult?
    let sessionBusy: Bool
    @State private var expanded = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .footnote) private var maximumNameWidth: CGFloat = 88

    private var icon: String {
        switch call.name {
        case "Bash": "terminal"
        case "Read": "book"
        case "Edit", "Write", "NotebookEdit": "pencil"
        case "Grep", "Glob", "WebSearch": "magnifyingglass"
        case "WebFetch": "globe"
        case "Monitor": "waveform"
        case "Agent": "person.2"
        case "AskUserQuestion": "questionmark.bubble"
        case "ExitPlanMode": "list.clipboard"
        default: "wrench"
        }
    }

    private var status: String {
        if let result {
            if call.isInteractive { return "Answered" }
            return result.failed ? "Failed" : "Done"
        }
        if !sessionBusy { return "No result" }
        return call.isInteractive ? "Waiting for input" : "Running"
    }

    private var statusIcon: String {
        if let result {
            return result.failed && !call.isInteractive ? "xmark.circle.fill" : "checkmark.circle"
        }
        return sessionBusy ? "clock" : "minus.circle"
    }

    private var statusColor: Color {
        guard let result else { return .secondary }
        return result.failed && !call.isInteractive ? .red : .green
    }

    private var summary: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 3) {
                    name
                    if !call.subtitle.isEmpty {
                        Text(verbatim: call.subtitle).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                    }
                    badge
                }
            } else {
                HStack(spacing: 6) {
                    name.lineLimit(1)
                        .frame(maxWidth: maximumNameWidth, alignment: .leading)
                        .layoutPriority(1)
                    if !call.subtitle.isEmpty {
                        Text(verbatim: call.subtitle)
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Spacer(minLength: 0)
                    }
                    badge.fixedSize()
                }
            }
        }
        .padding(.vertical, typeSize.isAccessibilitySize ? 4 : 1)
    }

    private var name: some View {
        Label { Text(verbatim: call.name) } icon: { Image(systemName: icon) }
            .font(.footnote.weight(.semibold)).foregroundStyle(.primary)
    }

    private var badge: some View {
        Label {
            if let result {
                Text(verbatim: "\(status) · \(result.characters.formatted()) chars")
            } else {
                Text(verbatim: status)
            }
        } icon: {
            Image(systemName: statusIcon)
        }
        .font(.caption.weight(.medium)).foregroundStyle(statusColor)
    }

    var body: some View {
        TranscriptDisclosureGroup(isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let input = call.input, input != .null {
                        plainSection("Input", String(input.formatted.prefix(32_768)))
                    }
                    if let result {
                        if result.text.isEmpty {
                            Text("No text output").font(.caption).foregroundStyle(.secondary)
                        } else {
                            plainSection("Output", result.text)
                            if result.text.count < result.characters {
                                Text("Showing the beginning of the output.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else if sessionBusy && call.isInteractive {
                        Text("Open this conversation on the web to respond.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 6)
            }
        } label: {
            summary
        }
        .padding(.horizontal, 9)
        .padding(.vertical, typeSize.isAccessibilitySize || expanded ? 6 : 3)
        .background(.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .frame(maxWidth: 640, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("chat-tool-" + call.id)
    }

    private func plainSection(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                Text(verbatim: value)
                    .font(.caption.monospaced()).textSelection(.enabled)
                    .fixedSize()
            }
        }
    }
}


struct ChatThinkingRecord: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        TranscriptDisclosureGroup(isExpanded: $expanded) {
            if expanded {
                Text(verbatim: text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                    .accessibilityIdentifier("chat-thinking-text")
            }
        } label: {
            Label {
                Text("Thinking").font(.subheadline.weight(.medium))
            } icon: {
                Image(systemName: "brain")
            }
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("chat-thinking-toggle")
        }
        .tint(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 640)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct ChatPermissionDecisionCard: View {
    let call: ChatToolCall
    let pending: Bool
    let result: ChatToolResult?
    var waitingStatus: String? = nil
    var retryPending: (() -> Void)? = nil
    let submit: (Bool, String?, String?) async throws -> Void
    @State private var proposed: Decision?
    @State private var note = ""
    @State private var busy = false
    @State private var error: String?

    private enum Decision { case approve, proceed, revise, deny }
    private var isPlan: Bool { call.name == "ExitPlanMode" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(isPlan ? "Plan review" : "Permission request", systemImage: isPlan ? "clipboard" : "lock.shield")
                .font(.headline)
            if isPlan, let plan = call.input?.text(for: "plan"), !plan.isEmpty {
                ChatMarkdown(source: plan).equatable()
            } else if !isPlan {
                Text(verbatim: call.name).font(.subheadline.weight(.semibold))
                if let input = call.input?.formatted, !input.isEmpty {
                    Text(verbatim: input).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
            if let result, !result.text.isEmpty {
                Text(verbatim: result.text).font(.footnote).foregroundStyle(.secondary)
            }
            if pending {
                if let proposed {
                    Text(isPlan ? "Confirm plan decision" : "Confirm tool permission")
                        .font(.subheadline.weight(.semibold))
                    Text(isPlan ? "This sends your decision to the current session." : "This applies only to this request.")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button("Cancel") { self.proposed = nil }.buttonStyle(.bordered)
                        Button("Confirm: " + choiceTitle(proposed), role: proposed == .deny ? .destructive : nil) {
                            Task { await respond(proposed) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy)
                    }
                } else {
                    if isPlan {
                        TextField("Revision notes (optional)", text: $note, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack { choices }
                        VStack(alignment: .leading) { choices }
                    }
                    .disabled(busy)
                }
            } else if result == nil, let waitingStatus {
                HStack {
                    Text(verbatim: waitingStatus).font(.footnote).foregroundStyle(.secondary)
                    if let retryPending { Button("Retry", action: retryPending).buttonStyle(.bordered) }
                }
            } else if result == nil {
                Text("No response required here.").font(.footnote).foregroundStyle(.secondary)
            }
            if busy { ProgressView() }
            if let error { Text(verbatim: error).font(.footnote).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("chat-permission-" + call.id)

    }

    @ViewBuilder private var choices: some View {
        if isPlan {
            Button("Approve with review") { proposed = .approve }.buttonStyle(.borderedProminent)
            Button("Proceed") { proposed = .proceed }.buttonStyle(.bordered)
            Button("Request changes") { proposed = .revise }.buttonStyle(.bordered)
        } else {
            Button("Allow once") { proposed = .approve }.buttonStyle(.borderedProminent)
            Button("Deny") { proposed = .deny }.buttonStyle(.bordered)
        }
    }

    private func choiceTitle(_ choice: Decision) -> String {
        switch choice {
        case .approve: isPlan ? "Approve with review" : "Allow once"
        case .proceed: "Proceed"
        case .revise: "Request changes"
        case .deny: "Deny"
        }
    }

    @MainActor private func respond(_ choice: Decision) async {
        guard pending, !busy else { return }
        proposed = nil
        busy = true
        error = nil
        defer { busy = false }
        do {
            let feedback = note.trimmingCharacters(in: .whitespacesAndNewlines)
            switch choice {
            case .approve: try await submit(true, isPlan ? "default" : nil, nil)
            case .proceed: try await submit(true, nil, nil)
            case .revise: try await submit(false, nil, feedback.isEmpty ? "Don't proceed yet — keep refining the plan." : feedback)
            case .deny: try await submit(false, nil, "The user denied this tool request.")
            }
        } catch { self.error = error.localizedDescription }
    }
}
