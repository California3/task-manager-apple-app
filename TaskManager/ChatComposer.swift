import SwiftUI
import ImageIO
import PhotosUI
import UniformTypeIdentifiers

struct ChatComposer: View {
    let api: TaskManagerAPI
    let conversation: Conversation
    let mentionSessions: [Conversation]
    let mentionArtifacts: [ComposerArtifact]
    let branchMention: (String, String) -> Void
    @Binding var draft: String
    @Binding var selection: NSRange
    @Binding var attachments: [DraftChatAttachment]
    @Binding var focused: Bool
    @Binding var expanded: Bool
    @Binding var mode: ComposerMode
    @Binding var toolError: String?
    let canChooseMode: Bool
    let supportsContextUsage: Bool
    let showsInlineSessionTools: Bool
    let pinCount: Int
    let workerCount: Int
    let watcherCount: Int
    let artifactCount: Int
    let queueCount: Int
    let queueAvailable: Bool
    let confirmedSend: ConfirmedChatSend?
    let restoredDraft: ComposerReplacement?
    let sending: Bool
    let busy: Bool
    let replyPhase: String?
    let runnerRetry: ChatRetryPresentation?
    let latestTimeline: SessionTimelineEntry?
    let openSettings: () -> Void
    let openWorkspaceFiles: () -> Void
    let forkDisabled: Bool
    let openFork: () -> Void
    let openActivity: () -> Void
    let openPins: () -> Void
    let openWatchers: () -> Void
    let openArtifacts: () -> Void
    let openQueue: () -> Void
    let jumpToLatest: (() -> Void)?
    let forkBusyDraft: (() -> Void)?
    let send: () -> Void

    @State private var replacement: ComposerReplacement?
    @State private var composing = false
    @State private var multiline = false
    @State private var nativeDraftAccess = ComposerNativeDraftAccess()
    @State private var choosingFile = false
    @State private var choosingPhoto = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var choosingMode = false
    @State private var uploadURL: URL?
    @State private var canInterrupt = false
    @State private var requestedStop = false
    @State private var dismissed: ComposerCompletionTrigger?
    @State private var options: [ComposerCompletionChoice] = []
    @State private var displayed: ComposerCompletionTrigger?
    @State private var selected = 0
    @State private var lookupError: String?
    @State private var loaded: (at: Date, descriptor: RunnerControls, commands: [RunnerCommand])?
    @State private var mentionCapabilities: (at: Date, allowed: Set<String>)?
    @State private var refreshedMentions: (at: Date, items: [ComposerArtifact])?
    @State private var retry = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.chatContextTabVisible) private var chatTabVisible
    @State private var contextReading: (ContextMeterSource, ComposerContextReading)?
    @State private var contextBump = 0

    private struct ContextMeterSource: Equatable {
        let server: URL
        let session: String
        let runner: String
    }
    private struct ContextMeterPoll: Equatable {
        let source: ContextMeterSource?
        let bump: Int
    }

    private var contextSource: ContextMeterSource? {
        guard canChooseMode, supportsContextUsage, chatTabVisible, scenePhase == .active,
              conversation.locked != true,
              conversation.id != "agents", !conversation.id.hasPrefix("agents:"),
              let runner = conversation.runner else { return nil }
        return ContextMeterSource(server: api.baseURL, session: conversation.id, runner: runner)
    }

    private var displayedContext: ComposerContextReading? {
        guard let contextSource, let contextReading,
              contextReading.0 == contextSource else { return nil }
        return contextReading.1
    }

    private var modeAccessibilityValue: String {
        guard let reading = displayedContext else { return mode.title }
        return "\(mode.title), \(reading.percent)% context used"
    }

    private var uploadingAttachment: Bool { uploadURL != nil || selectedPhoto != nil }

    private var hasDraft: Bool { composing || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty }
    private var sendsToQueue: Bool { queueAvailable && (busy || queueCount > 0) }
    private var canActOnDraft: Bool { hasDraft && !sending && !uploadingAttachment }
    private var canSubmitDraft: Bool { canActOnDraft && (sendsToQueue || !busy) }

    private func submitDraftFromKeyboard() {
        // A Return used to confirm an IME candidate must not send.
        guard canSubmitDraft, !composing else { return }
        submitCommittedDraft(send)
    }

    private func submitCommittedDraft(_ action: () -> Void) {
        guard canActOnDraft else { return }
        // Native input owns the current buffer, including a candidate still
        // visible when the user deliberately clicks Queue/Branch. Commit once
        // before using the binding; never submit provisional or stale text.
        guard let committed = nativeDraftAccess.commitForExplicitSubmission(),
              !committed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
        else { return }
        action()
    }

    private var livePhaseTitle: String {
        if requestedStop { return "Stopping" }
        if let runnerRetry { return runnerRetry.status.title }
        switch replyPhase {
        case "thinking": return "Thinking"
        case "tool": return "Running tool"
        case "responding": return "Responding"
        case "working": return "Working"
        default: return "Replying"
        }
    }

    private func timelinePreview(_ entry: SessionTimelineEntry) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(.tint)
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            Text(entry.title)
                .lineLimit(1)
                .truncationMode(.tail)
            if let happened = entry.jumpDate() {
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    Text(happened, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: 300, maxHeight: 44, alignment: .trailing)
        .padding(.trailing, 5)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("composer-timeline-preview")
    }

    private var placeholder: String {
        if busy {
            return sendsToQueue && !requestedStop ? "\(livePhaseTitle)… type to queue" : "\(livePhaseTitle)…"
        }
        if sendsToQueue { return "Message… sends when ready" }
        return focused ? "Message…  / for skills, @ for references" : "Message…"
    }

    private var trigger: ComposerCompletionTrigger? {
        guard focused, !composing, !sending,
              let active = ComposerCompletionTrigger(draft, selection: selection), active != dismissed else { return nil }
        return active
    }
    private var hasChoices: Bool { trigger != nil && trigger == displayed && !options.isEmpty }
    private struct Request: Equatable {
        let trigger: ComposerCompletionTrigger?
        let retry: Int
    }

    var body: some View {
        let outer = expanded ? AnyLayout(ComposerStretchStack(spacing: 4)) : AnyLayout(VStackLayout(spacing: 4))
        let card = expanded ? AnyLayout(ComposerStretchStack(spacing: 2)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        return outer {
            if hasChoices, let offer = displayed {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                                Button {
                                    accept(option, for: offer)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        if let icon = option.icon {
                                            Label { Text(verbatim: option.title) } icon: { Image(systemName: icon) }
                                                .font(.body.weight(.medium))
                                                .lineLimit(1)
                                        } else {
                                            Text(verbatim: option.title).font(.body.weight(.medium))
                                        }
                                        if !option.detail.isEmpty {
                                            Text(verbatim: option.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                    }
                                    .padding(.horizontal, 13).padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .background(index == selected ? Color.accentColor.opacity(0.12) : .clear)
                                }
                                .buttonStyle(.plain)
                                .disabled(option.disabled)
                                .opacity(option.disabled ? 0.55 : 1)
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
                WorkspaceStatusNotice(lookupError, icon: "exclamationmark.circle", actionTitle: "Retry") { retry += 1 }
            }
            if uploadingAttachment {
                ProgressView("Attaching file")
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            }
            if showsStatusStrip {
                HStack(spacing: 4) {
                    statusRail
                    if let jumpToLatest { jumpButton(jumpToLatest) }
                }
                // Hiding the 44-point arrow must not resize the viewport
                // while the transcript is still scrolling to its tail.
                .frame(minHeight: 44)
            }
            card {
                if !attachments.isEmpty {
                    attachmentPreviews
                }
                HStack(alignment: .top, spacing: 0) {
                    ComposerTextView(text: $draft, selection: $selection, focused: $focused, composing: $composing,
                                 replacement: replacement, confirmedSend: confirmedSend, choices: hasChoices,
                                 hardwareSubmit: submitDraftFromKeyboard, nativeDraftAccess: nativeDraftAccess,
                                 expanded: expanded, onMultiline: { multiline = $0 }, handle: handle)
                    .overlay(alignment: .topLeading) {
                        if draft.isEmpty && !composing {
                            Text(placeholder)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.top, 10)
                                .allowsHitTesting(false)
                                .accessibilityHidden(!busy)
                                .accessibilityIdentifier("composer-reply-phase")
                        }
                    }
                    .frame(maxHeight: expanded ? .infinity : nil)
                    if showsExpandControl { expandControl }
                }
                .frame(maxHeight: expanded ? .infinity : nil)
                .padding(.horizontal, 12)
                .layoutValue(key: ComposerStretchKey.self, value: true)
                HStack(spacing: 1) {
                    attachmentMenu
                    bottomTool("Session settings", icon: "gearshape", id: "composer-settings", action: openSettings)
                    bottomTool("Fork conversation", icon: "arrow.triangle.branch", id: "composer-fork", action: openFork)
                        .disabled(forkDisabled)
                    Spacer(minLength: 4)
                    if !showsStatusStrip, let jumpToLatest { jumpButton(jumpToLatest) }
                    if let latestTimeline, !(busy && (composing || !draft.isEmpty)), runnerRetry == nil {
                        timelinePreview(latestTimeline)
                    }
                    if let runnerRetry {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(runnerRetry.title(at: context.date))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(height: 44)
                        }
                        .accessibilityIdentifier("composer-runner-retry")
                    } else if busy && (composing || !draft.isEmpty) {
                        Text(livePhaseTitle)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(height: 44)
                            .accessibilityIdentifier("composer-active-phase")
                    }
                    if busy, hasDraft, let forkBusyDraft {
                        sendControl("Fork as subagent", icon: "person.badge.plus", tint: .accentColor,
                                    enabled: canActOnDraft, id: "chat-busy-fork") { submitCommittedDraft(forkBusyDraft) }
                    }
                    if busy && canInterrupt && !hasDraft {
                        sendControl("Stop reply", icon: "stop.fill", tint: .red, enabled: !requestedStop) {
                            Task { await stopReply() }
                        }
                    } else if sendsToQueue {
                        sendControl("Add to queue", icon: "plus", tint: .accentColor,
                                    enabled: canSubmitDraft, id: "chat-queue-send") { submitCommittedDraft(send) }
                    } else {
                        sendControl("Send", icon: "arrow.up", tint: .accentColor,
                                    enabled: canSubmitDraft, id: "chat-send") { submitCommittedDraft(send) }
                    }
                }
                .padding(.horizontal, 4)
            }
            .padding(.vertical, 2)
            .background { ChatComposerSurface(expanded: expanded) }
            .layoutValue(key: ComposerStretchKey.self, value: true)
        }
        .frame(maxHeight: expanded ? .infinity : nil, alignment: .bottom)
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
                try await uploadAttachment(bytes, filename: url.lastPathComponent)
            } catch { if !Task.isCancelled { toolError = error.localizedDescription } }
            if !Task.isCancelled { uploadURL = nil }
        }
        .photosPicker(isPresented: $choosingPhoto, selection: $selectedPhoto, matching: .images,
                      preferredItemEncoding: .current)
        .task(id: selectedPhoto) {
            guard let item = selectedPhoto else { return }
            do {
                guard let bytes = try await item.loadTransferable(type: Data.self) else {
                    throw CocoaError(.fileReadUnknown)
                }
                try Task.checkCancellation()
                let ext = item.supportedContentTypes.first(where: { $0.conforms(to: .image) })?.preferredFilenameExtension ?? "jpg"
                try await uploadAttachment(bytes, filename: "photo-" + String(UUID().uuidString.prefix(8)) + "." + ext)
            } catch {
                if !Task.isCancelled { toolError = error.localizedDescription }
            }
            if !Task.isCancelled, selectedPhoto == item { selectedPhoto = nil }
        }
        .task(id: busy) {
            requestedStop = false
            guard busy, let runner = conversation.runner else { canInterrupt = false; return }
            do {
                let descriptor = try await api.controls(for: runner)
                try Task.checkCancellation()
                canInterrupt = descriptor.supports("interrupt")
            } catch { if !Task.isCancelled { canInterrupt = false } }
        }
        .task(id: ContextMeterPoll(source: contextSource, bump: contextBump)) {
            await pollContext(contextSource, debounce: contextBump > 0)
        }
        .onChange(of: busy) { wasBusy, isBusy in
            // A completed turn can change occupancy without reopening the chat.
            if wasBusy && !isBusy { contextBump &+= 1 }
        }
        .onChange(of: draft) { _, _ in dismissed = nil }
        .onChange(of: restoredDraft?.id, initial: true) { _, _ in
            guard let restoredDraft, restoredDraft.text == draft else { return }
            selection = restoredDraft.selection
            replacement = restoredDraft
        }
    }

    private var showsExpandControl: Bool { expanded || (multiline && hasDraft) }

    private var expandControl: some View {
        Button {
            // Change only geometry: don't recreate the native view, replace
            // the draft, move the caret, or treat a marked candidate as sent.
            expanded.toggle()
            if expanded { focused = true }
        } label: {
            Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "Collapse message editor" : "Expand message editor")
        .accessibilityIdentifier(expanded ? "composer-collapse" : "composer-expand")
    }

    private var attachmentPreviews: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(attachments) { file in
                    HStack(spacing: 5) {
                        if let data = file.thumbnail, let image = UIImage(data: data) {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: 44, height: 44).clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .accessibilityHidden(true)
                        } else {
                            Image(systemName: "doc").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        Text(verbatim: file.filename)
                            .font(.footnote.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        Button {
                            attachments.removeAll { $0.id == file.id }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove " + file.filename)
                        .accessibilityIdentifier("composer-remove-attachment")
                    }
                    .padding(.leading, 8)
                    .frame(maxWidth: 212)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(.horizontal, 12)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 8)
    }

    private var attachmentMenu: some View {
        Menu {
            Button("Files on this device", systemImage: "doc", action: chooseAttachment)
                .accessibilityIdentifier("composer-attach-local")
            Button("Choose from Workspace", systemImage: "folder", action: openWorkspaceFiles)
                .accessibilityIdentifier("composer-attach-workspace")
            Button("Photo Library", systemImage: "photo.on.rectangle") {
                focused = false
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                choosingPhoto = true
            }
            .accessibilityIdentifier("composer-attach-photos")
        } label: {
            Label("Add attachment", systemImage: "paperclip")
                .labelStyle(.iconOnly)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add attachment")
        .accessibilityIdentifier("composer-attach")
        .disabled(uploadingAttachment)
    }

    @MainActor private func uploadAttachment(_ bytes: Data, filename: String) async throws {
        let reference = try await api.upload(bytes, filename: filename, in: conversation.id)
        try Task.checkCancellation()
        let thumb = await Task.detached(priority: .utility) { Self.thumbnail(from: bytes) }.value
        try Task.checkCancellation()
        attachments.append(DraftChatAttachment(filename: filename, reference: reference, thumbnail: thumb))
        toolError = nil
        focused = true
    }

    private func chooseAttachment() {
        focused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["TM_UI_ATTACHMENT_FIXTURE"] == "1" {
            do {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("composer-fixture")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let imageFixture = conversation.id == "image-chat"
                let file = folder.appendingPathComponent(imageFixture ? "test-photo.png" : "notes.txt")
                if imageFixture {
                    let encoded = "iVBORw0KGgoAAAANSUhEUgAAABgAAAAYCAIAAABvFaqvAAAAH0lEQVR4nGMQyXhAFcQwatCoQaMGjRo0atCoQQNvEAAswg8u9uBbMAAAAABJRU5ErkJggg=="
                    guard let photo = Data(base64Encoded: encoded) else { throw CocoaError(.fileReadCorruptFile) }
                    try photo.write(to: file)
                } else {
                    try Data("two synthetic notes".utf8).write(to: file)
                }
                uploadURL = file
            } catch { toolError = error.localizedDescription }
            return
        }
        #endif
        choosingFile = true
    }

    private nonisolated static func thumbnail(from bytes: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 160,
              ] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? (data as Data) : nil
    }

    private func bottomTool(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    private func sendControl(_ title: String, icon: String, tint: Color, enabled: Bool, id: String? = nil,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(enabled ? Color.white : Color.secondary)
                .frame(width: 31, height: 31)
                .background(enabled ? tint : Color.secondary.opacity(0.10), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id ?? "chat-stop")
        .disabled(!enabled)
    }

    private var showsStatusStrip: Bool { canChooseMode || showsInlineSessionTools }

    private func jumpButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            let arrow = Label("Jump to latest message", systemImage: "arrow.down")
                .labelStyle(.iconOnly)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 30, height: 30)
            Group {
                if #available(iOS 26.0, *) {
                    arrow.glassEffect(.regular.interactive(), in: Circle())
                } else {
                    arrow.background(.regularMaterial, in: Circle())
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat-jump-to-latest")
    }

    private var statusRail: some View {
        ViewThatFits(in: .horizontal) {
            glassRail(compact: false).fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal) {
                glassRail(compact: true)
                    .padding(.horizontal, 2)
            }.scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func glassRail(compact: Bool) -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 4) { railItems(compact: compact) }
        } else {
            railItems(compact: compact)
        }
    }

    @ViewBuilder private func capsuleGlass<V: View>(_ label: V, tint: Color) -> some View {
        if #available(iOS 26.0, *) {
            label.glassEffect(.regular.tint(tint == .secondary ? nil : tint.opacity(0.13)).interactive(), in: Capsule())
        } else {
            label.background(.regularMaterial, in: Capsule())
        }
    }

    private func railItems(compact: Bool) -> some View {
        HStack(spacing: 4) {
            if canChooseMode {
                Button { choosingMode = true } label: {
                    capsuleLabel(mode.title, icon: mode.symbol, count: nil, compact: compact,
                                 tint: mode == .agent ? .secondary : .accentColor, context: displayedContext)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $choosingMode, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 0) {
                        if let reading = displayedContext {
                            ComposerContextSummary(reading: reading)
                            Divider().padding(.horizontal, 10)
                        }
                        ForEach(ComposerMode.allCases) { option in
                            Button {
                                mode = option
                                choosingMode = false
                            } label: {
                                HStack {
                                    Label(option.title, systemImage: option.symbol)
                                    Spacer(minLength: 18)
                                    if mode == option {
                                        Image(systemName: "checkmark").foregroundStyle(.tint)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(mode == option ? .isSelected : [])
                        }
                    }
                    .padding(6)
                    .frame(minWidth: 168)
                    .presentationCompactAdaptation(.popover)
                }
                .accessibilityLabel("Composer mode")
                .accessibilityValue(modeAccessibilityValue)
                .accessibilityIdentifier("composer-mode")
            }
            if showsInlineSessionTools {
                capsule("Workers", icon: "person.2", count: workerCount, compact: compact, id: "composer-workers", action: openActivity)
                if watcherCount > 0 {
                    capsule("Watchers", icon: "eye", count: watcherCount, compact: compact, tint: .teal, id: "composer-watchers", action: openWatchers)
                }
                if artifactCount > 0 {
                    capsule("Artifacts", icon: "doc.richtext", count: artifactCount, compact: compact, tint: .accentColor, id: "composer-artifacts", action: openArtifacts)
                }
                if queueCount > 0 {
                    capsule("Queue", icon: "clock", count: queueCount, compact: compact, tint: .accentColor, id: "composer-queue", action: openQueue)
                }
                if pinCount > 0 {
                    capsule("Pinned", icon: "pin", count: pinCount, compact: compact, id: "composer-pins", action: openPins)
                }
            }
        }
        .font(.caption.weight(.medium))
    }

    private func capsule(_ title: String, icon: String, count: Int, compact: Bool, tint: Color = .secondary, id: String,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) { capsuleLabel(title, icon: icon, count: count, compact: compact, tint: tint) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(count > 0 ? "\(count)" : "")
            .accessibilityIdentifier(id)
    }

    private func capsuleLabel(_ title: String, icon: String, count: Int?, compact: Bool, tint: Color,
                              context: ComposerContextReading? = nil) -> some View {
        let label = HStack(spacing: compact ? 3 : 6) {
            Label(title, systemImage: icon)
                .labelStyle(compact ? AnyComposerLabelStyle.icon : AnyComposerLabelStyle.title)
                .foregroundStyle(tint == .secondary ? Color.primary : tint)
            if let count, count > 0 {
                // Both the icon and the digits are foreground content in the
                // same capsule. No overhang or competing glass layers.
                Text(count > 99 ? "99+" : "\(count)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(tint == .secondary ? Color(uiColor: .secondaryLabel) : tint, in: Capsule())
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, compact ? 6 : 10)
        .frame(minWidth: 34, minHeight: 29)
        // Include the meter in the foreground content of the glass view,
        // not in a separate layer composited behind the glass rim.
        return Group {
            if let context {
                capsuleGlass(label.overlay { ComposerContextRing(reading: context) }, tint: tint)
            } else {
                capsuleGlass(label, tint: tint)
                    .overlay {
                        Capsule().strokeBorder(tint.opacity(tint == .secondary ? 0.10 : 0.20))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }

    @MainActor private func pollContext(_ source: ContextMeterSource?, debounce: Bool) async {
        guard let source else { return }
        do {
            if debounce { try await Task.sleep(for: .milliseconds(1500)) }
            var retry: Double = 15
            while !Task.isCancelled && source == contextSource {
                var delay = retry
                do {
                    let context = try await api.context(source.session)
                    try Task.checkCancellation()
                    guard source == contextSource else { return }
                    // A missing, rejected, or malformed reading is not a new
                    // measurement. Keep the last confirmed value for this
                    // exact session and retry with bounded backoff.
                    if let context, let reading = ComposerContextReading(context) {
                        contextReading = (source, reading)
                        retry = 15
                        delay = 30
                    } else {
                        retry = min(retry * 2, 60)
                    }
                } catch {
                    if Task.isCancelled || source != contextSource { return }
                    retry = min(retry * 2, 60)
                }
                try await Task.sleep(for: .seconds(delay))
            }
        } catch { /* View disappeared or polling was superseded. */ }
    }

    @MainActor private func stopReply() async {
        guard busy, !requestedStop, let runner = conversation.runner else { return }
        requestedStop = true
        do { try await api.interrupt(conversation.id, runner: runner); toolError = nil }
        catch { requestedStop = false; toolError = error.localizedDescription }
    }

    @MainActor private func lookup(_ request: ComposerCompletionTrigger?) async {
        options = []
        displayed = nil
        lookupError = nil
        guard let request else { return }
        if case .mention(let mention) = request {
            await lookupMention(mention, request: request)
            return
        }
        guard case .slash(let slash) = request, let runner = conversation.runner else { return }
        do {
            try await Task.sleep(for: .milliseconds(140))
            async let skillRequest = api.skills(matching: slash.query)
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
            options = SlashOption.options(slash, commands: commands, skills: skills,
                                          prefix: descriptor.metadata?.skillCommandPrefix, runner: runner)
                .map(ComposerCompletionChoice.init)
            lookupError = warning
            displayed = request
        } catch {
            guard !Task.isCancelled, trigger == request else { return }
            lookupError = error.localizedDescription
            displayed = request
        }
    }

    @MainActor private func lookupMention(_ mention: MentionTrigger, request: ComposerCompletionTrigger) async {
        // Existing roster contains all groups. Fetch only Runner capability
        // metadata (cached) and current session artifacts; never history bodies.
        do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
        let cachedCapabilities = mentionCapabilities.flatMap { Date.now.timeIntervalSince($0.at) < 30 ? $0.allowed : nil }
        let cachedItems = refreshedMentions.flatMap { Date.now.timeIntervalSince($0.at) < 5 ? $0.items : nil }
        // Catalog and artifact list are independent. Do not issue a request per
        // runner or per keystroke; reuse recent completed lookups.
        async let catalog: [RunnerControls]? = cachedCapabilities == nil ? try? api.mentionRunnerCatalog() : nil
        async let freshItems: [ComposerArtifact]? = cachedItems == nil ? try? api.composerArtifacts(conversation.id) : nil
        let (descriptors, refreshed) = await (catalog, freshItems)
        guard !Task.isCancelled, trigger == request else { return }
        let forkable: Set<String>
        if let cachedCapabilities { forkable = cachedCapabilities }
        else if let descriptors {
            forkable = Set(descriptors.filter {
                $0.available != false && ($0.features?["fork"] ?? $0.capabilities?["fork"])?.supported == true
            }.map(\.id))
            mentionCapabilities = (.now, forkable)
        } else { forkable = [] }
        let items: [ComposerArtifact]
        if let cachedItems { items = cachedItems }
        else if let refreshed {
            refreshedMentions = (.now, refreshed)
            items = refreshed
        } else { items = mentionArtifacts }
        options = ComposerCompletionChoice.mentionOptions(mention.query, current: conversation.id,
                                                           sessions: mentionSessions, artifacts: items,
                                                           forkableRunners: forkable)
        selected = options.firstIndex { !$0.disabled } ?? 0
        displayed = request
    }

    private func handle(_ key: ComposerKey) {
        guard let offer = displayed, !options.isEmpty else { return }
        switch key {
        case .next, .previous:
            let step = key == .next ? 1 : -1
            for offset in 1...options.count {
                let index = (selected + step * offset + options.count) % options.count
                if !options[index].disabled { selected = index; break }
            }
        case .choose: if options.indices.contains(selected) { accept(options[selected], for: offer) }
        case .dismiss: dismissed = trigger
        }
    }

    private func accept(_ option: ComposerCompletionChoice, for offer: ComposerCompletionTrigger) {
        guard !option.disabled, !composing, !sending else { return }
        let result: (text: String, selection: NSRange)?
        switch offer {
        case .slash(let slash):
            result = slash.inserting(option.token, in: draft)
        case .mention(let mention):
            if option.selfBranch {
                // Selection is the explicit fork action in Web. Keep the source
                // draft until the branch creation is confirmed.
                guard let carried = mention.replacing("", in: draft) else { return }
                options = []
                dismissed = offer
                branchMention(draft, carried.text.trimmingCharacters(in: .whitespacesAndNewlines))
                return
            }
            result = mention.replacing(option.token + " ", in: draft)
        }
        guard let result else { return }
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


private struct AnyComposerLabelStyle: LabelStyle {
    let iconOnly: Bool
    static let icon = Self(iconOnly: true)
    static let title = Self(iconOnly: false)

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if iconOnly { configuration.icon }
        else { HStack(spacing: 5) { configuration.icon; configuration.title } }
    }
}


struct SessionWorkspaceFilesView: View {
    let api: TaskManagerAPI
    let sessionID: String
    let attach: (DraftChatAttachment) -> Void
    @State private var query = ""
    @State private var page: ChatWorkspaceFilePage?
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        Group {
            if loading && page == nil {
                ProgressView("Loading Workspace…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn’t load Workspace", systemImage: "folder.badge.questionmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry") { Task { await search(query) } }
                }
            } else if let page, page.files.isEmpty {
                if query.isEmpty { ContentUnavailableView("No files in this Workspace", systemImage: "folder") }
                else { ContentUnavailableView.search(text: query) }
            } else if let page {
                List {
                    Section {
                        ForEach(page.files) { file in
                            Button {
                                do {
                                    let reference = try ChatAttachment.workspaceReference(file.path)
                                    attach(DraftChatAttachment(filename: file.name, reference: reference, thumbnail: nil))
                                } catch { self.error = error.localizedDescription }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "doc").foregroundStyle(.tint).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(file.name).foregroundStyle(.primary).lineLimit(1)
                                        Text(String(file.path.dropFirst(2)))
                                            .font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer(minLength: 4)
                                    if let size = file.size {
                                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .accessibilityIdentifier("workspace-attachment-" + file.path)
                        }
                    } footer: {
                        if page.truncated { Text("More files are available. Refine your search.") }
                    }
                }
                .refreshable { await search(query) }
            }
        }
        .navigationTitle("Workspace")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .searchable(text: $query, prompt: "Search file paths")
        .task(id: query) {
            if !query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            await search(query)
        }
    }

    @MainActor private func search(_ query: String) async {
        loading = true
        error = nil
        do {
            let result = try await api.workspaceFiles(sessionID, matching: query)
            try Task.checkCancellation()
            guard query == self.query else { return }
            page = result
        } catch {
            guard !Task.isCancelled, query == self.query else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }
}

/// The common background for session and worker message entry.
struct ChatComposerSurface: View {
    var expanded = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if expanded {
            // A full-height editor is a reading surface rather than glass
            // chrome. Keep underlying transcript text from showing through.
            shape.fill(Color(uiColor: .systemBackground))
                .overlay { shape.strokeBorder(Color.secondary.opacity(0.17)) }
                .allowsHitTesting(false)
        } else if #available(iOS 26.0, *) {
            shape.fill(.clear).glassEffect(.regular, in: shape)
                .overlay { shape.strokeBorder(Color.secondary.opacity(0.10)) }
                .allowsHitTesting(false)
        } else {
            shape.fill(.regularMaterial)
                .overlay { shape.strokeBorder(Color.secondary.opacity(0.17)) }
                .allowsHitTesting(false)
        }
    }

}

/// Allocate the expanded editor the remaining finite height after its real
/// tool rows, without replacing the native text view or its marked text.
struct ComposerStretchKey: LayoutValueKey {
    static let defaultValue = false
}

struct ComposerStretchStack: Layout {
    let spacing: CGFloat

    private func sizes(_ subviews: Subviews, width: CGFloat?, height: CGFloat?) -> [CGSize] {
        var values = subviews.map { $0.sizeThatFits(.init(width: width, height: nil)) }
        guard let height, height.isFinite,
              let index = subviews.firstIndex(where: { $0[ComposerStretchKey.self] }) else { return values }
        let fixed = values.enumerated().filter { $0.offset != index }.reduce(CGFloat(0)) { $0 + $1.element.height }
        let remaining = max(44, height - fixed - spacing * CGFloat(max(0, subviews.count - 1)))
        values[index].height = remaining
        return values
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let values = sizes(subviews, width: proposal.width, height: proposal.height)
        return CGSize(width: proposal.width ?? values.map(\.width).max() ?? 0,
                      height: values.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, values.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let values = sizes(subviews, width: bounds.width, height: bounds.height)
        var y = bounds.minY
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                          proposal: .init(width: bounds.width, height: values[index].height))
            y += values[index].height + spacing
        }
    }
}
