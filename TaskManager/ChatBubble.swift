import SwiftUI
import Observation
import UIKit
import ImageIO

/// The transcript parent observes only whether the transient row exists.
/// Individual delta text belongs to the row renderer, not the entire
/// conversation view. The authoritative accumulator still settles exactly
/// against canonical events.
@Observable final class LiveTranscriptPreview {
    private var preview = StreamPreview()
    private(set) var isEmpty = true

    var text: String { preview.text }
    var model: String? { preview.model }

    func append(delta: String, model: String?) {
        preview.append(delta: delta, model: model)
        updatePresence()
    }
    func clear() {
        preview.clear()
        updatePresence()
    }
    func settle(with added: [ChatEvent]) {
        preview.settle(with: added)
        updatePresence()
    }
    func isOrphaned(snapshot: String, among turns: [ChatEvent]) -> Bool {
        preview.isOrphaned(snapshot: snapshot, among: turns)
    }
    private func updatePresence() {
        let empty = preview.isEmpty
        if isEmpty != empty { isEmpty = empty }
    }
}

/// The same turn renderer is used by the main session and the subagent page.
/// The caller owns all mutations and the tool permission policy.
struct ChatTranscriptMessage<Tool: View>: View {
    let turn: ChatEvent
    let pinned: Bool
    let highlighted: Bool
    var streaming = false
    var keepMetadataHeight = false
    var retry: (() -> Void)? = nil
    var editInComposer: (() -> Void)? = nil
    var artifactSessionID: String? = nil
    var openArtifact: ((ChatArtifactReference.Item) -> Void)? = nil
    var openFullMessage: ((String) -> Void)? = nil
    var openWorker: ((Int) -> Void)? = nil
    var imageAPI: TaskManagerAPI? = nil
    var imageSessionID: String? = nil
    var livePreview: LiveTranscriptPreview? = nil
    let tool: (ChatToolCall) -> Tool

    var body: some View {
        // Read live text here, inside the individual row. All canonical
        // turns keep their existing layout and stable identity.
        let turn = livePreview.map {
            ChatEvent(id: self.turn.id, uuid: nil, timestamp: "", role: "assistant",
                      text: $0.text, model: $0.model ?? self.turn.model)
        } ?? self.turn
        VStack(alignment: .leading, spacing: 0) {
            if turn.hasToolCalls || turn.hasThinking {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(turn.assistantParts.enumerated()), id: \.offset) { _, part in
                        switch part {
                        case .tool(let call): tool(call)
                        case .thinking(let text): ChatThinkingRecord(text: text)
                        case .text(let text):
                            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                ChatBubble(turn: ChatEvent(id: turn.id, uuid: turn.uuid, timestamp: turn.timestamp,
                                                           role: turn.role, text: text, model: turn.model),
                                           pinned: pinned, highlighted: highlighted,
                                           openFullMessage: openFullMessage,
                                           imageAPI: imageAPI, imageSessionID: imageSessionID)
                            }
                        }
                    }
                }
                if !turn.photos.isEmpty {
                    ChatBubble(turn: ChatEvent(id: turn.id, uuid: turn.uuid, timestamp: turn.timestamp,
                                               role: turn.role, text: "", model: turn.model, photos: turn.photos),
                               pinned: pinned, highlighted: highlighted,
                               imageAPI: imageAPI, imageSessionID: imageSessionID)
                }
            } else {
                ChatBubble(turn: turn, pinned: pinned, highlighted: highlighted,
                           streaming: streaming, keepMetadataHeight: keepMetadataHeight,
                           retry: retry, editInComposer: editInComposer,
                           artifactSessionID: artifactSessionID, openArtifact: openArtifact,
                           openFullMessage: openFullMessage, openWorker: openWorker, imageAPI: imageAPI,
                           imageSessionID: imageSessionID)
            }
        }
    }

    static func spacing(before turn: ChatEvent, preceding: ChatEvent?) -> CGFloat {
        guard turn.hasToolCalls, !turn.hasText,
              let preceding, preceding.hasToolCalls, !preceding.hasText else { return 16 }
        return 4
    }
}

struct ChatBubble: View {
    let turn: ChatEvent
    let pinned: Bool
    let highlighted: Bool
    var streaming = false
    var keepMetadataHeight = false
    var retry: (() -> Void)? = nil
    var editInComposer: (() -> Void)? = nil
    var artifactSessionID: String? = nil
    var openArtifact: ((ChatArtifactReference.Item) -> Void)? = nil
    var openFullMessage: ((String) -> Void)? = nil
    var openWorker: ((Int) -> Void)? = nil
    var imageAPI: TaskManagerAPI? = nil
    var imageSessionID: String? = nil
    @State private var selectedPhoto: ChatPhoto?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var outgoing: Bool { turn.role == "user" }

    static func needsPreview(_ text: String) -> Bool {
        // Cap rendered height (line breaks) and cheaply reject very large
        // source before UIKit lays it out or SwiftUI parses the entire Markdown.
        if text.utf8.count > 12_000 { return true }
        var lineBreaks = 0
        for byte in text.utf8 where byte == 10 {
            lineBreaks += 1
            if lineBreaks > 100 { return true }
        }
        return false
    }
    // Keep link and code controls individually accessible. Avoid parsing
    // Markdown a second time on every stream update to decide grouping.
    private var hasInteractiveMarkdown: Bool {
        !outgoing && (turn.text.localizedCaseInsensitiveContains("http:") ||
                      turn.text.localizedCaseInsensitiveContains("https:") ||
                      turn.text.contains("~~~") || turn.text.contains("```"))
    }
    private var sending: Bool {
        if case .sending = turn.delivery { return true }
        return false
    }
    /// True for any failed delivery, even when the server gave no reason text.
    private var failed: Bool {
        if case .failed = turn.delivery { return true }
        return false
    }
    private var failureReason: String? {
        if case .failed(let reason) = turn.delivery { return reason }
        return nil
    }

    var body: some View {
        // Compute once for this presentation. The previous computed property
        // rescanned the same source for body selection, content and accessibility.
        let longInline = Self.needsPreview(turn.text)
        let modeText = ComposerMode.decode(turn.text)
        if (!longInline || turn.text.utf8.count <= 96_000 && TaskTranscriptCard.isSubagentEnvelope(modeText.text)),
           outgoing, turn.photos.isEmpty, case .canonical = turn.delivery, let card = TaskTranscriptCard.parse(modeText.text) {
            TaskTranscriptCardView(card: card, openWorker: openWorker, openFullMessage: openFullMessage)
        } else if !longInline, !streaming, turn.photos.isEmpty, case .canonical = turn.delivery,
                  outgoing || turn.role == "assistant",
                  let generic = GenericTranscriptCard.parse(outgoing ? modeText.text : turn.text),
                  !outgoing || ChatArtifactReference.parse(modeText.text) == nil,
                  ChatPhoto.attachments(in: outgoing ? modeText.text : turn.text).photos.isEmpty {
            GenericTranscriptCardView(card: generic, source: outgoing ? modeText.text : turn.text,
                                      pinned: pinned, highlighted: highlighted,
                                      model: turn.displayModel, timestamp: turn.messageDate,
                                      outgoing: outgoing, openFullMessage: openFullMessage)
        } else {
            messageBubble(reference: outgoing ? ChatArtifactReference.parse(modeText.text) : nil,
                          modeText: modeText, longInline: longInline)
                .sheet(isPresented: Binding(get: { selectedPhoto != nil }, set: { if !$0 { selectedPhoto = nil } })) {
                    if let photo = selectedPhoto {
                        ChatPhotoViewer(photo: photo, api: imageAPI, session: imageSessionID)
                    }
                }
        }
    }

    private func messageBubble(reference: ChatArtifactReference?, modeText: (mode: ComposerMode, text: String),
                               longInline: Bool) -> some View {
        let source = reference?.body ?? (outgoing ? modeText.text : turn.text)
        let payload = streaming ? (photos: [ChatPhoto](), text: source) : ChatPhoto.attachments(in: source)
        let photos = Array((turn.photos + payload.photos).prefix(8))
        return HStack(spacing: 0) {
            if outgoing { Spacer(minLength: typeSize.isAccessibilitySize ? 8 : 36) }
            VStack(alignment: outgoing ? .trailing : .leading, spacing: 5) {
                if pinned || sending || failed || (outgoing && modeText.mode != .agent) {
                    HStack(spacing: 6) {
                        if outgoing && modeText.mode != .agent {
                            Label(modeText.mode.title, systemImage: modeText.mode.symbol).font(.caption2)
                        }
                        if pinned { Label("Pinned", systemImage: "pin.fill").font(.caption2) }
                        if sending {
                            Label("Sending", systemImage: "clock")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if failed {
                            Label("Not sent", systemImage: "exclamationmark.circle")
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                    }.foregroundStyle(.secondary)
                }
                ForEach(Array(photos.enumerated()), id: \.offset) { _, photo in
                    switch photo {
                    case .external(let url):
                        Link(destination: url) {
                            Label("Open external image", systemImage: "photo")
                                .font(.subheadline)
                        }
                    case .inline, .workspace:
                        Button { selectedPhoto = photo } label: {
                            ChatPhotoImage(photo: photo, api: imageAPI, session: imageSessionID, size: 520, preview: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("View image")
                        .accessibilityIdentifier("chat-photo")
                    }
                }
                if outgoing {
                    if let reference {
                        ForEach(reference.items) { artifact in
                            artifactCard(artifact, openable: reference.sessionID == artifactSessionID)
                        }
                        if reference.items.isEmpty {
                            Label("Artifact reference unavailable", systemImage: "doc.badge.ellipsis")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    let prose = payload.text
                    if longInline { fullMessagePreview(prose) }
                    else if !prose.isEmpty { Text(verbatim: prose).textSelection(.enabled) }
                } else if longInline {
                    fullMessagePreview(payload.text)
                } else if !payload.text.isEmpty {
                    ChatMarkdown(source: payload.text, cacheLayout: !streaming).equatable()
                        .fixedSize(horizontal: false, vertical: true)
                }
                ChatMessageMetadata(model: turn.displayModel, timestamp: turn.messageDate, outgoing: outgoing,
                                    streaming: streaming, reserveHeight: keepMetadataHeight)
                if failed {
                    VStack(alignment: .leading, spacing: 6) {
                        if let failureReason, !failureReason.isEmpty {
                            Text(verbatim: failureReason).font(.caption).foregroundStyle(.red)
                        }
                        HStack(spacing: 10) {
                            if let retry {
                                Button("Retry", systemImage: "arrow.clockwise", action: retry)
                                    .font(.caption.weight(.semibold))
                                    .accessibilityIdentifier("chat-retry")
                            }
                            if let editInComposer {
                                Button("Edit", systemImage: "pencil", action: editInComposer)
                                    .font(.caption)
                                    .accessibilityIdentifier("chat-edit-failed")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 19, style: .continuous)
                    .fill(outgoing ? Color.accentColor.opacity(sending ? 0.08 : 0.16)
                                   : Color(uiColor: .secondarySystemBackground))
            }
            .overlay {
                if highlighted {
                    RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(.tint, lineWidth: 2)
                }
                if failed {
                    RoundedRectangle(cornerRadius: 19, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.55), lineWidth: 1)
                }
            }
            .opacity(sending ? 0.72 : 1)
            .frame(maxWidth: 580, alignment: outgoing ? .trailing : .leading)
            if !outgoing { Spacer(minLength: typeSize.isAccessibilitySize ? 8 : 36) }
        }
        .accessibilityElement(children: failed || reference != nil || longInline || hasInteractiveMarkdown || !photos.isEmpty ? .contain : .combine)
        .accessibilityLabel(Text("You, \(longInline ? "" : modeText.text)"),
                            isEnabled: outgoing && !longInline && !failed && reference == nil && photos.isEmpty)
        .accessibilityValue(turn.messageDate.map { $0.formatted(.dateTime.month().day().hour().minute()) } ?? "",
                            isEnabled: outgoing && !failed && reference == nil)
    }

    @ViewBuilder private func fullMessagePreview(_ source: String) -> some View {
        if !source.isEmpty {
            Text(verbatim: String(source.prefix(480)))
                .lineLimit(6)
                .textSelection(.enabled)
            if let openFullMessage {
                Button("Read full message", systemImage: "text.document") { openFullMessage(source) }
                    .buttonStyle(.borderless)
                    .font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("chat-read-full-message")
            } else {
                NavigationLink {
                    ChatMessageSelectionView(text: source, fullMessage: true)
                } label: {
                    Label("Read full message", systemImage: "text.document")
                        .font(.footnote.weight(.semibold))
                }
            }
        }
    }

    @ViewBuilder private func artifactCard(_ artifact: ChatArtifactReference.Item, openable: Bool) -> some View {
        if openable, let openArtifact {
            Button { openArtifact(artifact) } label: { artifactLabel(artifact, openable: true) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat-artifact-reference-" + artifact.id)
        } else {
            artifactLabel(artifact, openable: false)
                .accessibilityLabel("Artifact reference, " + artifact.label)
        }
    }

    private func artifactLabel(_ artifact: ChatArtifactReference.Item, openable: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "doc.richtext").foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: String(artifact.label.prefix(160))).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(verbatim: artifact.type.map { String($0.prefix(24)).uppercased() + " · Artifact" } ?? "Artifact")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if openable {
                Spacer(minLength: 6)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 44, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }
}

struct ChatMessageMetadata: View {
    let model: String?
    let timestamp: Date?
    let outgoing: Bool
    var streaming = false
    var reserveHeight = false

    var body: some View {
        if model != nil || timestamp != nil || streaming {
            HStack(spacing: 4) {
                if let model {
                    Text(verbatim: model).lineLimit(1).truncationMode(.middle)
                }
                if model != nil && (timestamp != nil || streaming) {
                    Text("·").accessibilityHidden(true)
                }
                if let timestamp {
                    Text(timestamp, format: .dateTime.hour().minute())
                        .monospacedDigit()
                        .fixedSize()
                        .accessibilityLabel(Text(timestamp, format: .dateTime.month().day().hour().minute()))
                } else if streaming {
                    Text("Replying")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("chat-message-metadata")
        } else if reserveHeight {
            // A timestamp-less formal event must not collapse the live footer.
            Text(" ").font(.caption2).hidden().accessibilityHidden(true)
        }
    }
}

private struct TaskTranscriptCardView: View {
    let card: TaskTranscriptCard
    var openWorker: ((Int) -> Void)?
    var openFullMessage: ((String) -> Void)?
    @State private var expanded: Bool
    @State private var outputExpanded = false

    init(card: TaskTranscriptCard, openWorker: ((Int) -> Void)? = nil, openFullMessage: ((String) -> Void)? = nil) {
        self.card = card
        self.openWorker = openWorker
        self.openFullMessage = openFullMessage
        _expanded = State(initialValue: card.detailInitiallyExpanded ?? true)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label { Text(verbatim: card.title) } icon: { Image(systemName: card.icon) }
                .font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
            let facts = ([card.status, card.taskID] + card.metadata).filter { !$0.isEmpty }
            if !facts.isEmpty {
                Text(verbatim: facts.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !card.summary.isEmpty {
                if ChatBubble.needsPreview(card.summary), let openFullMessage {
                    Text(verbatim: String(card.summary.prefix(1600))).lineLimit(12).textSelection(.enabled)
                    Button("Read Full Summary") { openFullMessage(card.summary) }.font(.caption)
                } else {
                    ChatMarkdown(source: card.summary).equatable()
                }
            }
            ForEach(Array(card.workerTurns.enumerated()), id: \.offset) { index, turn in
                SubagentResultTurnView(turn: turn, initiallyExpanded: index == card.workerTurns.count - 1,
                                       openFullMessage: openFullMessage)
            }
            ForEach(Array(card.events.enumerated()), id: \.offset) { _, event in
                Label {
                    Text(verbatim: event).textSelection(.enabled)
                } icon: {
                    Image(systemName: "circle.fill").font(.system(size: 5)).foregroundStyle(.tertiary)
                }
                .font(.callout)
            }
            if !card.output.isEmpty {
                if card.detailInitiallyExpanded == nil {
                    TranscriptDisclosureGroup(isExpanded: $outputExpanded) { output } label: { Text("Output") }
                        .font(.caption.weight(.medium))
                } else {
                    output
                }
            }
        }
    }

    private var output: some View {
        ScrollView(.horizontal) {
            Text(verbatim: card.output).font(.system(.caption, design: .monospaced))
                .fixedSize().textSelection(.enabled)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 7) {
                if card.detailInitiallyExpanded != nil && card.hasDetails {
                    TranscriptDisclosureGroup(isExpanded: $expanded) { details.padding(.top, 5) } label: { header }
                } else {
                    header
                    details
                }
                if let workerID = card.workerID, let openWorker {
                    Divider()
                    Button("Open Subagent", systemImage: "arrow.up.right") { openWorker(workerID) }
                        .font(.caption.weight(.medium)).buttonStyle(.borderless)
                        .accessibilityIdentifier("chat-open-subagent-" + String(workerID))
                }
            }
            .padding(12)
            .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier("chat-system-card")
            if !card.trailingText.isEmpty {
                ChatMarkdown(source: card.trailingText).equatable()
            }
        }
        .frame(maxWidth: 580, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}


private struct SubagentResultTurnView: View {
    let turn: TaskTranscriptCard.WorkerTurn
    var openFullMessage: ((String) -> Void)?
    @State private var expanded: Bool

    init(turn: TaskTranscriptCard.WorkerTurn, initiallyExpanded: Bool, openFullMessage: ((String) -> Void)?) {
        self.turn = turn; self.openFullMessage = openFullMessage
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        TranscriptDisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Query").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if ChatBubble.needsPreview(turn.query), let openFullMessage {
                    Text(verbatim: String(turn.query.prefix(1200))).lineLimit(12).textSelection(.enabled)
                    Button("Read Full Query") { openFullMessage(turn.query) }.font(.caption)
                } else {
                    Text(verbatim: turn.query.isEmpty ? "No query" : turn.query).textSelection(.enabled)
                }
                Text("Reply").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if ChatBubble.needsPreview(turn.reply), let openFullMessage {
                    Text(verbatim: String(turn.reply.prefix(1600))).lineLimit(12).textSelection(.enabled)
                    Button("Read Full Reply") { openFullMessage(turn.reply) }.font(.caption)
                } else {
                    ChatMarkdown(source: turn.reply).equatable()
                }
            }
            .font(.callout).padding(.top, 5)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text("Turn \(turn.number)").font(.caption.weight(.semibold))
                Text(verbatim: turn.query.isEmpty ? "No query" : turn.query)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if let timestamp = turn.timestamp {
                    Text(Date(timeIntervalSince1970: timestamp), format: .dateTime.month().day().hour().minute())
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
        .accessibilityIdentifier("chat-subagent-result-turn-" + String(turn.number))
        .padding(8)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
    }
}


/// Shared by the main conversation and its subagent transcript.
private struct GenericTranscriptCardView: View {
    let card: GenericTranscriptCard
    let source: String
    let pinned: Bool
    let highlighted: Bool
    let model: String?
    let timestamp: Date?
    let outgoing: Bool
    var openFullMessage: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Structured message", systemImage: "list.bullet.indent")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    if pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Menu {
                        Button("Copy original", systemImage: "document.on.document") {
                            UIPasteboard.general.string = source
                        }
                        if let openFullMessage {
                            Button("View original", systemImage: "text.document") { openFullMessage(source) }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.body)
                    }
                    .accessibilityLabel("Structured message options")
                }
                ForEach(Array(card.roots.enumerated()), id: \.offset) { _, root in
                    GenericTranscriptNodeView(node: root, depth: 0)
                }
            }
            .padding(12)
            .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                if highlighted {
                    RoundedRectangle(cornerRadius: 14).strokeBorder(.tint, lineWidth: 2)
                }
            }
            .accessibilityIdentifier("chat-generic-card")
            if !card.trailingText.isEmpty {
                ChatMarkdown(source: card.trailingText).equatable()
            }
            ChatMessageMetadata(model: model, timestamp: timestamp, outgoing: outgoing)
        }
        .frame(maxWidth: 580, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

private struct GenericTranscriptNodeView: View {
    let node: GenericTranscriptCard.Node
    let depth: Int
    @State private var expanded: Bool

    init(node: GenericTranscriptCard.Node, depth: Int) {
        self.node = node
        self.depth = depth
        let textBytes = node.items.reduce(0) { count, item in
            if case .text(let raw) = item { return count + raw.utf8.count }
            return count
        }
        // Show the tree at a glance without laying out a massive branch.
        // Small leaves and first levels are expanded; long/deep branches are not.
        _expanded = State(initialValue: depth < 3 && textBytes <= (depth == 0 ? 1200 : 600)
                          && node.items.count <= (depth == 0 ? 14 : 8))
    }

    private var label: some View {
        Label {
            Text(verbatim: node.name).font(.subheadline.weight(.semibold))
        } icon: {
            Image(systemName: depth == 0 ? "chevron.left.forwardslash.chevron.right" : "circle.fill")
                .font(depth == 0 ? .caption : .system(size: 5))
        }
        .foregroundStyle(depth == 0 ? Color.accentColor : Color.primary)
        .textSelection(.enabled)
        .accessibilityIdentifier("chat-generic-node-" + node.name)
    }

    var body: some View {
        if node.items.isEmpty && node.attributes.isEmpty {
            label
        } else {
            TranscriptDisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(node.attributes.enumerated()), id: \.offset) { _, attribute in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: attribute.name).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            Text(verbatim: attribute.value).font(.callout).textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Array(node.items.enumerated()), id: \.offset) { _, item in
                        switch item {
                        case .text(let raw):
                            if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                ChatMarkdown(source: raw).equatable()
                            }
                        case .node(let child):
                            GenericTranscriptNodeView(node: child, depth: depth + 1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8)
                .padding(.top, 5)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color(uiColor: .separator)).frame(width: 1)
                }
            } label: {
                label
            }
        }
    }
}

struct SelectableChatMessage: Identifiable, Hashable {
    let id: String
    let text: String
    var fullMessage = false
}

struct ChatMessageSelectionView: View {
    let text: String
    var fullMessage = false
    @State private var pages: [Range<String.Index>] = []
    @State private var page = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Touch and hold a word, then drag the handles to select what to copy.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            if pages.count > 1 {
                HStack {
                    Button("Previous", systemImage: "chevron.left") { page -= 1 }
                        .disabled(page == 0)
                        .accessibilityIdentifier("chat-full-message-previous")
                    Spacer()
                    Text("\(page + 1) / \(pages.count)").monospacedDigit().font(.footnote)
                        .accessibilityIdentifier("chat-full-message-page")
                    Spacer()
                    Button("Next", systemImage: "chevron.right") { page += 1 }
                        .disabled(page + 1 >= pages.count)
                        .accessibilityIdentifier("chat-full-message-next")
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 16)
            }
            if ChatBubble.needsPreview(text) {
                if pages.indices.contains(page) {
                    MessageSelectionTextView(text: String(text[pages[page]])).id(page)
                } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            } else {
                MessageSelectionTextView(text: text)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(fullMessage ? "Full message" : "Select text")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if fullMessage || ChatBubble.needsPreview(text) {
                ToolbarItem(placement: .primaryAction) {
                    Button("Copy all", systemImage: "document.on.document") { UIPasteboard.general.string = text }
                }
            }
        }
        .task {
            guard pages.isEmpty, ChatBubble.needsPreview(text) else { return }
            var start = text.startIndex
            var chunks: [Range<String.Index>] = []
            while start < text.endIndex {
                let end = text.index(start, offsetBy: 4_000, limitedBy: text.endIndex) ?? text.endIndex
                chunks.append(start..<end)
                start = end
                if chunks.count.isMultiple(of: 16) { await Task.yield() }
                guard !Task.isCancelled else { return }
            }
            pages = chunks
        }
    }
}

private struct MessageSelectionTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.adjustsFontForContentSizeCategory = true
        view.font = .preferredFont(forTextStyle: .body)
        view.textColor = .label
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 8, left: 16, bottom: 16, right: 16)
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityIdentifier = "chat-message-selection"
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        // Setting text on every update clears UIKit's live selection.
        if view.text != text { view.text = text }
    }
}


private struct ChatPhotoImage: View {
    let photo: ChatPhoto
    let api: TaskManagerAPI?
    let session: String?
    let size: Int
    let preview: Bool
    @State private var rendered: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image = rendered {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityIdentifier(preview ? "chat-photo-rendered" : "chat-photo-full-rendered")
                    .accessibilityLabel("Image attachment")
            } else if failed {
                Label("Image unavailable", systemImage: "photo.badge.exclamationmark")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ProgressView().accessibilityLabel("Loading image")
            }
        }
        .frame(maxWidth: preview ? 260 : .infinity)
        .frame(height: preview ? 150 : nil)
        .frame(maxHeight: preview ? 150 : .infinity)
        .background(preview ? Color(uiColor: .tertiarySystemFill) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10))
        .task(id: photo) {
            do {
                let decoded: CGImage?
                switch photo {
                case .inline(let encoded):
                    decoded = await Task.detached(priority: .utility) {
                        guard let data = Data(base64Encoded: encoded) else { return nil as CGImage? }
                        let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
                        return Self.thumbnail(source, limit: size)
                    }.value
                case .workspace(let path):
                    guard let api, let session else { failed = true; return }
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try await api.downloadWorkspaceFile(session, path: path, to: file)
                    decoded = await Task.detached(priority: .utility) {
                        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                        guard (1...ChatAttachment.maxBytes).contains(bytes) else { return nil as CGImage? }
                        let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
                        return Self.thumbnail(source, limit: size)
                    }.value
                case .external:
                    return
                }
                try Task.checkCancellation()
                rendered = decoded.map { UIImage(cgImage: $0) }
                failed = decoded == nil
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private nonisolated static func thumbnail(_ source: CGImageSource?, limit: Int) -> CGImage? {
        guard let source,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...24_000).contains(width), (1...24_000).contains(height),
              width * height <= 120_000_000 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ] as CFDictionary)
    }
}

private struct ChatPhotoViewer: View {
    let photo: ChatPhoto
    let api: TaskManagerAPI?
    let session: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ChatPhotoImage(photo: photo, api: api, session: session, size: 2560, preview: false)
                .padding()
                .navigationTitle("Image")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                }
        }
        .presentationDetents([.large])
    }
}
