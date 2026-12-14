import SwiftUI
import UniformTypeIdentifiers

struct ChatComposer: View {
    let api: TaskManagerAPI
    let conversation: Conversation
    @Binding var draft: String
    @Binding var focused: Bool
    let confirmedSend: ConfirmedChatSend?
    let sending: Bool
    let busy: Bool
    let openInfo: () -> Void
    let openActivity: () -> Void
    let send: () -> Void

    @State private var replacement: ComposerReplacement?
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var composing = false
    @State private var choosingFile = false
    @State private var uploadURL: URL?
    @State private var canInterrupt = false
    @State private var requestedStop = false
    @State private var toolError: String?
    @State private var dismissed: SlashTrigger?
    @State private var options: [SlashOption] = []
    @State private var displayed: SlashTrigger?
    @State private var selected = 0
    @State private var lookupError: String?
    @State private var loaded: (at: Date, descriptor: RunnerControls, commands: [RunnerCommand])?
    @State private var retry = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trigger: SlashTrigger? {
        guard focused, !composing, let active = SlashTrigger(draft, selection: selection), active != dismissed else { return nil }
        return active
    }
    private var hasChoices: Bool { trigger != nil && trigger == displayed && !options.isEmpty }
    private struct Request: Equatable {
        let trigger: SlashTrigger?
        let retry: Int
    }

    var body: some View {
        VStack(spacing: 4) {
            if hasChoices, let offer = displayed {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                                Button {
                                    accept(option, for: offer)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: option.token).font(.body.weight(.medium))
                                        if !option.detail.isEmpty {
                                            Text(verbatim: option.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                    }
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .background(index == selected ? Color.accentColor.opacity(0.12) : .clear)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("completion-" + option.token)
                                .accessibilityAddTraits(index == selected ? .isSelected : [])
                                .id(option.id)
                            }
                        }
                    }
                    .frame(maxHeight: 158)
                    .onChange(of: selected) { _, index in
                        if options.indices.contains(index) { proxy.scrollTo(options[index].id) }
                    }
                }
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .transition(.opacity)
            }
            if trigger != nil, displayed == trigger, let lookupError {
                HStack {
                    Text(lookupError).font(.footnote)
                    Button("Retry") { retry += 1 }
                }
            }
            if let toolError { Text(toolError).font(.footnote).foregroundStyle(.secondary) }
            if uploadURL != nil { ProgressView("Attaching file") }
            if busy { Text(requestedStop ? "Stop requested" : "Reply in progress").font(.caption).foregroundStyle(.secondary) }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button("Attach file", systemImage: "paperclip") { choosingFile = true }.disabled(uploadURL != nil)
                    Button("Model and usage", systemImage: "slider.horizontal.3", action: openInfo)
                    Button("Session activity", systemImage: "list.bullet.rectangle", action: openActivity)
                } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44)
                }.accessibilityLabel("Composer tools")
                ComposerTextView(text: $draft, selection: $selection, focused: $focused, composing: $composing,
                                 replacement: replacement, confirmedSend: confirmedSend, choices: hasChoices, handle: handle)
                    .overlay(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text("Message").foregroundStyle(.secondary).padding(.top, 10)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                if busy && canInterrupt {
                    Button("Stop reply", systemImage: "stop.fill") { Task { await stopReply() } }
                        .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(requestedStop)
                } else {
                    ChatSendButton(action: send)
                        .disabled(sending || busy || uploadURL != nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 4).padding(.vertical, 3)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 25, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 25).strokeBorder(.quaternary) }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hasChoices)
        .task(id: Request(trigger: trigger, retry: retry)) { await lookup(trigger) }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data]) { result in
            do { uploadURL = try result.get() }
            catch { if (error as NSError).code != NSUserCancelledError { toolError = error.localizedDescription } }
        }
        .task(id: uploadURL) {
            guard let url = uploadURL else { return }
            do {
                let bytes = try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    var data = Data()
                    while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty {
                        guard chunk.count <= ChatAttachment.maxBytes - data.count else { throw ChatAttachment.Failure.size }
                        data.append(chunk)
                    }
                    return data
                }.value
                try Task.checkCancellation()
                let reference = try await api.upload(bytes, filename: url.lastPathComponent, in: conversation.id)
                try Task.checkCancellation()
                let edit = ChatAttachment.insert(reference, in: draft, selection: selection)
                replaceDraft(with: edit.0, selection: edit.1)
                toolError = nil
                focused = true
            } catch { if !Task.isCancelled { toolError = error.localizedDescription } }
            if !Task.isCancelled { uploadURL = nil }
        }
        .task(id: busy) {
            requestedStop = false
            guard busy, let runner = conversation.runner else { canInterrupt = false; return }
            do {
                let descriptor = try await api.controls(for: runner)
                try Task.checkCancellation()
                canInterrupt = descriptor.supports("interrupt")
            } catch { if !Task.isCancelled { canInterrupt = false; toolError = error.localizedDescription } }
        }
        .onChange(of: draft) { _, _ in dismissed = nil }
    }

    @MainActor private func stopReply() async {
        guard busy, !requestedStop, let runner = conversation.runner else { return }
        requestedStop = true
        do { try await api.interrupt(conversation.id, runner: runner); toolError = nil }
        catch { requestedStop = false; toolError = error.localizedDescription }
    }

    @MainActor private func lookup(_ request: SlashTrigger?) async {
        options = []
        displayed = nil
        lookupError = nil
        guard let request, let runner = conversation.runner else { return }
        do {
            try await Task.sleep(for: .milliseconds(140))
            async let skillRequest = api.skills(matching: request.query)
            var commands: [RunnerCommand] = []
            var warning: String?
            let descriptor: RunnerControls
            if let loaded, Date.now.timeIntervalSince(loaded.at) < 30 {
                descriptor = loaded.descriptor
                commands = loaded.commands
            } else {
                descriptor = try await api.controls(for: runner)
                if conversation.running != false && descriptor.supports("server_info") {
                    do { commands = try await api.runnerCommands(in: conversation.id) }
                    catch { warning = "Runner commands could not be loaded." }
                }
                try Task.checkCancellation()
                if warning == nil { loaded = (.now, descriptor, commands) }
            }
            var skills: [ComposerSkill] = []
            do { skills = try await skillRequest }
            catch { warning = "Skills could not be loaded." }
            try Task.checkCancellation()
            guard trigger == request else { return }
            selected = 0
            options = SlashOption.options(request, commands: commands, skills: skills,
                                          prefix: descriptor.metadata?.skillCommandPrefix, runner: runner)
            lookupError = warning
            displayed = request
        } catch {
            guard !Task.isCancelled, trigger == request else { return }
            lookupError = error.localizedDescription
            displayed = request
        }
    }

    private func handle(_ key: ComposerKey) {
        guard let offer = displayed, !options.isEmpty else { return }
        switch key {
        case .next: selected = (selected + 1) % options.count
        case .previous: selected = (selected + options.count - 1) % options.count
        case .choose: if options.indices.contains(selected) { accept(options[selected], for: offer) }
        case .dismiss: dismissed = trigger
        }
    }

    private func accept(_ option: SlashOption, for offer: SlashTrigger) {
        // A picker tap may move focus before its action. Recheck the original fragment in the current draft.
        guard let result = offer.inserting(option.token, in: draft) else { return }
        options = []
        replaceDraft(with: result.text, selection: result.selection)
        focused = true
    }

    private func replaceDraft(with text: String, selection: NSRange) {
        draft = text
        self.selection = selection
        replacement = ComposerReplacement(text: text, selection: selection)
    }
}
