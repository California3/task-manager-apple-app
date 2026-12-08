import SwiftUI

struct ChatComposer: View {
    let api: TaskManagerAPI
    let conversation: Conversation
    @Binding var draft: String
    @Binding var focused: Bool
    let sending: Bool
    let openInfo: () -> Void
    let openActivity: () -> Void
    let send: () -> Void

    @State private var selection = NSRange(location: 0, length: 0)
    @State private var composing = false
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
            if hasChoices {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                                Button {
                                    accept(option)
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
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button("Model and usage", systemImage: "slider.horizontal.3", action: openInfo)
                    Button("Session activity", systemImage: "list.bullet.rectangle", action: openActivity)
                } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44)
                }.accessibilityLabel("Composer tools")
                ComposerTextView(text: $draft, selection: $selection, focused: $focused, composing: $composing,
                                 choices: hasChoices, handle: handle)
                    .overlay(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text("Message").foregroundStyle(.secondary).padding(.top, 10)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                ChatSendButton(action: send)
                    .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 4).padding(.vertical, 3)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 25, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 25).strokeBorder(.quaternary) }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hasChoices)
        .task(id: Request(trigger: trigger, retry: retry)) { await lookup(trigger) }
        .onChange(of: draft) { _, _ in dismissed = nil }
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
        guard hasChoices else { return }
        switch key {
        case .next: selected = (selected + 1) % options.count
        case .previous: selected = (selected + options.count - 1) % options.count
        case .choose: if options.indices.contains(selected) { accept(options[selected]) }
        case .dismiss: dismissed = trigger
        }
    }

    private func accept(_ option: SlashOption) {
        guard hasChoices, let result = trigger?.inserting(option.token, in: draft) else { return }
        options = []
        draft = result.text
        selection = result.selection
        focused = true
    }
}
