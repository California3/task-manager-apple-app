import Combine
import Observation
import SwiftUI
import UIKit

enum ComposerKey { case next, previous, choose, dismiss }

struct ConfirmedChatSend {
    let id = UUID()
    let submitted: String
}

struct ComposerReplacement {
    let id = UUID()
    let text: String
    let selection: NSRange
}

/// Separate one session's draft from the root workspace's state graph. Typing
/// must not rebuild Home, the session roster or other sessions' transcripts.
@MainActor @Observable final class ConversationDraftState {
    var text = ""
    var selection = NSRange(location: 0, length: 0)
    var attachments: [DraftChatAttachment] = []
}

@MainActor final class ConversationDraftStore {
    private var sessions: [URL: [String: ConversationDraftState]] = [:]
    func entry(server: URL, session: String) -> ConversationDraftState {
        if let existing = sessions[server]?[session] { return existing }
        let draft = ConversationDraftState()
        sessions[server, default: [:]][session] = draft
        return draft
    }
}

final class CompletionTextView: UITextView {
    var handle: ((ComposerKey) -> Void)?
    var offeringChoices = false
    var hardwareSubmit: (() -> Void)?
    private(set) var insertingShortcutLineBreak = false
    private(set) var handlingMarkedEdit = false
    var compositionDidChange: (() -> Void)?
    private var resizePending = false

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        handlingMarkedEdit = true
        super.setMarkedText(markedText, selectedRange: selectedRange)
        handlingMarkedEdit = false
        compositionDidChange?()
    }

    override func unmarkText() {
        handlingMarkedEdit = true
        super.unmarkText()
        handlingMarkedEdit = false
        compositionDidChange?()
    }

    // Multiple text and selection delegate callbacks can arrive in one native
    // input transaction. Coalesce SwiftUI sizing to a single next-turn pass.
    func requestComposerResize() {
        guard !resizePending else { return }
        resizePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizePending = false
            self.invalidateIntrinsicContentSize()
        }
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    // Isolated test fixture only: leave a real UIKit marked range active
    // until the tester explicitly chooses a queue or branch control.
    var explicitIMEFixture: String? {
        guard !WorkspaceDesktopHost.isCatalyst ||
              Bundle.main.bundleIdentifier == "com.california3.taskmanager.catalystqa" else { return nil }
        switch ProcessInfo.processInfo.environment["TM_UI_FIXTURE"] {
        case "00000000-0000-4000-8000-000000000358": return "中文排队"
        case "00000000-0000-4000-8000-000000000359": return "中文分支"
        case "00000000-0000-4000-8000-000000000386": return String(repeating: "中文长文本", count: 20)
        default: return nil
        }
    }
    var explicitIMEFixtureStarted = false
    #endif

    #if DEBUG && targetEnvironment(simulator)
    // XCUITest exposes text but not UITextView's selected UTF-16 range.
    private let inspectSelection = ["00000000-0000-4000-8000-000000000006",
                                    "00000000-0000-4000-8000-000000000377"]
        .contains(ProcessInfo.processInfo.environment["TM_UI_FIXTURE"] ?? "")
    let inspectIME = ProcessInfo.processInfo.environment["TM_UI_FIXTURE"] == "00000000-0000-4000-8000-000000000095"
    var imeProbeSummary: String?
    private let inspectKeyboard = ProcessInfo.processInfo.environment["TM_UI_KEYBOARD_GEOMETRY"] == "1"

    private var keyboardEvents: [String] = []
    private var keyboardObservers: [AnyCancellable] = []
    func startKeyboardEventProbe() {
        guard inspectKeyboard, keyboardObservers.isEmpty else { return }
        let events: [(String, Notification.Name)] = [
            ("willShow", UIResponder.keyboardWillShowNotification),
            ("didShow", UIResponder.keyboardDidShowNotification),
            ("willHide", UIResponder.keyboardWillHideNotification),
            ("didHide", UIResponder.keyboardDidHideNotification),
            ("willFrame", UIResponder.keyboardWillChangeFrameNotification),
            ("didFrame", UIResponder.keyboardDidChangeFrameNotification)
        ]
        keyboardObservers = events.map { tag, name in
            NotificationCenter.default.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] note in
                    guard let self, let window = self.window else { return }
                    let begin = note.userInfo?[UIResponder.keyboardFrameBeginUserInfoKey] as? CGRect
                    let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                    let local = note.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool
                    let screen = (note.object as? UIScreen) ?? window.windowScene?.screen
                    func dimensions(_ rect: CGRect?) -> String {
                        guard let rect, let screen else { return "-" }
                        let frame = window.convert(rect, from: screen.coordinateSpace)
                        return "\(Int(frame.minY.rounded()))/\(Int(frame.width.rounded()))x\(Int(frame.height.rounded()))"
                    }
                    self.keyboardEvents.append("\(tag):\(dimensions(begin))>\(dimensions(end));local=\(local.map { $0 ? "1" : "0" } ?? "-");focus=\(self.isFirstResponder);active=\(window.windowScene?.activationState == .foregroundActive)")
                    if self.keyboardEvents.count > 12 { self.keyboardEvents.removeFirst() }
                }
        }
    }

    override var accessibilityValue: String? {
        get {
            if inspectKeyboard, let window {
                var responder: UIResponder? = next
                while let current = responder, !(current is UIViewController) {
                    responder = current.next
                }
                let hostBottom = (responder as? UIViewController)?.viewIfLoaded?.safeAreaInsets.bottom ?? -1
                let guide = window.keyboardLayoutGuide.layoutFrame
                let frame = window.bounds
                return "focus=\(isFirstResponder) windowBottom=\(window.safeAreaInsets.bottom) "
                    + "hostBottom=\(hostBottom) guideHeight=\(guide.height) guideY=\(guide.minY) "
                    + "windowHeight=\(frame.height) events={\(keyboardEvents.joined(separator: "|"))}"
            }
            if explicitIMEFixtureStarted, markedTextRange != nil { return "\(text ?? "") [IME HELD]" }
            if inspectIME, let imeProbeSummary { return "\(text ?? "") [\(imeProbeSummary)]" }
            return inspectSelection ? "\(text ?? "") [\(selectedRange.location),\(selectedRange.length)]" : super.accessibilityValue
        }
        set { super.accessibilityValue = newValue }
    }
    #endif

    @discardableResult override func resignFirstResponder() -> Bool {
        // UIKit can collapse the selection when its editing menu closes.
        // Never restore over an IME commit or a simultaneous draft change.
        let range = selectedRange
        let previous = markedTextRange == nil ? text : nil
        let resigned = super.resignFirstResponder()
        if resigned, let previous, text == previous, selectedRange != range,
           Range(range, in: previous) != nil {
            selectedRange = range
        }
        return resigned
    }

    override var keyCommands: [UIKeyCommand]? {
        // Do not steal Return from a marked-text input method.
        guard markedTextRange == nil, !handlingMarkedEdit else { return super.keyCommands }
        var bindings: [(String, UIKeyModifierFlags, Selector)] = []
        if offeringChoices {
            bindings = [
                (UIKeyCommand.inputDownArrow, [], #selector(nextChoice)),
                (UIKeyCommand.inputUpArrow, [], #selector(previousChoice)),
                ("\t", [], #selector(choose)),
                (UIKeyCommand.inputEscape, [], #selector(closeChoices))
            ]
        }
        // Mac compatibility mode forwards shortcuts through the responder
        // command system. On iPad handle the physical key in pressesBegan.
        if WorkspaceDesktopHost.isMac {
            if offeringChoices || hardwareSubmit != nil {
                bindings.append(("\r", [], #selector(performHardwareReturn)))
            }
            if hardwareSubmit != nil {
                bindings.append(("\r", .control, #selector(insertHardwareLineBreak)))
            }
        }
        return bindings.map { input, flags, action in
            let key = UIKeyCommand(input: input, modifierFlags: flags, action: action)
            key.wantsPriorityOverSystemBehavior = true
            return key
        } + (super.keyCommands ?? [])
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard !WorkspaceDesktopHost.isMac, isFirstResponder,
              markedTextRange == nil else {
            super.pressesBegan(presses, with: event)
            return
        }
        var remaining = presses
        for press in presses {
            guard let key = press.key,
                  key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter else { continue }
            let modifiers = key.modifierFlags.intersection([.shift, .control, .alternate, .command])
            if modifiers == .control && hardwareSubmit != nil {
                insertHardwareLineBreak()
                remaining.remove(press)
            } else if modifiers.isEmpty && (offeringChoices || hardwareSubmit != nil) {
                performHardwareReturn()
                remaining.remove(press)
            }
        }
        if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
    }

    @objc private func performHardwareReturn() {
        guard isFirstResponder, markedTextRange == nil, !handlingMarkedEdit else { return }
        if offeringChoices { handle?(.choose) }
        else { hardwareSubmit?() }
    }

    @objc private func insertHardwareLineBreak() {
        guard isFirstResponder, markedTextRange == nil, !handlingMarkedEdit, hardwareSubmit != nil else { return }
        // Route through UITextView so selection, undo and delegate updates
        // behave as they do for a normal newline, bypassing slash selection.
        insertingShortcutLineBreak = true
        defer { insertingShortcutLineBreak = false }
        insertText("\n")
    }

    @objc private func nextChoice() { handle?(.next) }
    @objc private func previousChoice() { handle?(.previous) }
    @objc private func choose() { handle?(.choose) }
    @objc private func closeChoices() { handle?(.dismiss) }
}

/// A deliberate click on a submit control can commit the current native IME
/// candidate. Hardware Return still belongs to the input method while marked
/// text is active. This handle never publishes intermediate keystrokes.
@MainActor final class ComposerNativeDraftAccess {
    fileprivate weak var view: CompletionTextView?
    fileprivate weak var coordinator: ComposerTextView.Coordinator?

    func commitForExplicitSubmission() -> String? {
        guard let view, let coordinator, !coordinator.syncing,
              !view.handlingMarkedEdit else { return nil }
        if view.markedTextRange != nil { view.unmarkText() }
        guard view.markedTextRange == nil, !view.handlingMarkedEdit else { return nil }
        coordinator.publishNativeEdit(view, textChanged: true)
        return view.text ?? ""
    }
}

struct ComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    @Binding var focused: Bool
    @Binding var composing: Bool
    let replacement: ComposerReplacement?
    let confirmedSend: ConfirmedChatSend?
    let choices: Bool
    var accessibilityTitle = "Message"
    var accessibilityID = "chat-composer"
    var hardwareSubmit: (() -> Void)? = nil
    var nativeDraftAccess: ComposerNativeDraftAccess? = nil
    var expanded = false
    var onMultiline: ((Bool) -> Void)? = nil
    let handle: (ComposerKey) -> Void

    func makeUIView(context: Context) -> CompletionTextView {
        let view = CompletionTextView()
        #if DEBUG && targetEnvironment(simulator)
        if accessibilityID == "chat-composer" { view.startKeyboardEventProbe() }
        #endif
        view.delegate = context.coordinator
        nativeDraftAccess?.view = view
        nativeDraftAccess?.coordinator = context.coordinator
        view.compositionDidChange = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.publishNativeEdit(view, textChanged: true)
        }
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 10, left: 0, bottom: 9, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityLabel = accessibilityTitle
        view.accessibilityIdentifier = accessibilityID
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: CompletionTextView, context: Context) {
        context.coordinator.owner = self
        nativeDraftAccess?.view = view
        nativeDraftAccess?.coordinator = context.coordinator
        context.coordinator.syncing = true
        defer { context.coordinator.syncing = false }
        let coordinator = context.coordinator
        // UIKit owns typing and marked text. Only explicit external edits replace its buffer.
        if view.markedTextRange == nil, !view.handlingMarkedEdit {
            if !coordinator.initialized {
                coordinator.apply(text, selection: selection, to: view)
                coordinator.initialized = true
            } else if let confirmedSend, coordinator.confirmationID != confirmedSend.id {
                if view.text == confirmedSend.submitted {
                    coordinator.apply("", selection: NSRange(location: 0, length: 0), to: view)
                }
            } else if let replacement, coordinator.replacementID != replacement.id {
                // The represented view may update before the parent draft binding is re-read.
                coordinator.apply(replacement.text, selection: replacement.selection, to: view)
            }
            coordinator.replacementID = replacement?.id
            coordinator.confirmationID = confirmedSend?.id
        }
        view.offeringChoices = choices
        view.hardwareSubmit = hardwareSubmit
        view.handle = handle
        coordinator.updateFocus(of: view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CompletionTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let lineHeight = uiView.font?.lineHeight ?? 22
        let insets = uiView.textContainerInset.top + uiView.textContainerInset.bottom
        // Expanded mode takes the finite height from the same footer layout;
        // UIKit continues owning the buffer, cursor and marked-text range.
        if expanded, let height = proposal.height, height.isFinite, height >= 44 {
            return CGSize(width: width, height: height)
        }
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        if !expanded {
            // UIKit can measure its one-line minimum (44pt) slightly
            // taller than font metrics plus insets. Only genuine wrapped
            // or explicit extra lines should expose the expand control.
            let oneLine = max(44, ceil(lineHeight + insets))
            context.coordinator.reportMultiline(measured.height > oneLine + 1)
        }
        let fourLines = ceil(lineHeight * 4 + insets)
        return CGSize(width: width, height: min(max(44, measured.height), fourLines))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var owner: ComposerTextView
        var syncing = false
        var replacementID: UUID?
        var confirmationID: UUID?
        var initialized = false
        private var pendingFocus: (id: UUID, focused: Bool)?
        private var measuredMultiline: Bool?
        private var reportedMultiline: Bool?
        private var multilineUpdatePending = false
        init(_ owner: ComposerTextView) { self.owner = owner }

        // A layout proposal is not a user interaction. Only publish a changed
        // multiline state after layout, coalesced across measurement passes.
        func reportMultiline(_ value: Bool) {
            guard owner.onMultiline != nil else { return }
            measuredMultiline = value
            guard !multilineUpdatePending, reportedMultiline != value else { return }
            multilineUpdatePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.multilineUpdatePending = false
                guard !self.owner.expanded, let measured = self.measuredMultiline,
                      measured != self.reportedMultiline else { return }
                self.reportedMultiline = measured
                self.owner.onMultiline?(measured)
            }
        }

        func updateFocus(of view: CompletionTextView) {
            let desired = owner.focused
            guard view.isFirstResponder != desired else {
                pendingFocus = nil
                return
            }
            guard pendingFocus?.focused != desired else { return }
            let id = UUID()
            pendingFocus = (id, desired)

            // UIKit asks the hosting view for the next responder. Calling
            // this inside updateUIView can re-enter SwiftUI's layout graph.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, self.pendingFocus?.id == id else { return }
                self.pendingFocus = nil
                guard let view, view.window != nil, self.owner.focused == desired,
                      view.isFirstResponder != desired else { return }
                if desired {
                    view.becomeFirstResponder()
                } else {
                    view.resignFirstResponder()
                }
            }
        }

        func apply(_ text: String, selection: NSRange, to view: UITextView) {
            if view.text != text { view.text = text }
            if Range(selection, in: text) != nil, view.selectedRange != selection { view.selectedRange = selection }
            view.invalidateIntrinsicContentSize()
        }

        func publishNativeEdit(_ view: UITextView, textChanged: Bool) {
            guard !syncing else { return }
            let native = view as? CompletionTextView
            if textChanged { native?.requestComposerResize() }
            if view.markedTextRange != nil || native?.handlingMarkedEdit == true {
                // Leave incomplete IME candidates entirely inside UITextView.
                // Only the transition into composition affects SwiftUI, so
                // typing pinyin doesn't rewrite the workspace's draft or caret.
                if !owner.composing { owner.composing = true }
                return
            }
            if textChanged || owner.composing {
                let committed = view.text ?? ""
                if owner.text != committed { owner.text = committed }
            }
            let range = view.selectedRange
            if range.location != NSNotFound, owner.selection != range { owner.selection = range }
            if owner.composing { owner.composing = false }
        }

        func textViewDidChange(_ view: UITextView) {
            publishNativeEdit(view, textChanged: true)
        }
        func textViewDidChangeSelection(_ view: UITextView) {
            guard view.isFirstResponder else { return }
            publishNativeEdit(view, textChanged: false)
        }
        func textViewDidBeginEditing(_ view: UITextView) {
            if !syncing && !owner.focused { owner.focused = true }
            #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
            if let native = view as? CompletionTextView, let candidate = native.explicitIMEFixture,
               !native.explicitIMEFixtureStarted, owner.accessibilityID == "chat-composer" {
                native.explicitIMEFixtureStarted = true
                DispatchQueue.main.async { [weak self, weak native] in
                    guard let self, let native, native.isFirstResponder,
                          self.owner.text.isEmpty, native.text.isEmpty else { return }
                    native.setMarkedText(candidate, selectedRange: NSRange(location: candidate.utf16.count, length: 0))
                }
            }
            #endif
            #if DEBUG && targetEnvironment(simulator)
            if let native = view as? CompletionTextView, native.inspectIME,
               native.imeProbeSummary == nil, owner.accessibilityID == "chat-composer" {
                native.imeProbeSummary = "IME PROBE"
                DispatchQueue.main.async { [weak self, weak native] in
                    guard let self, let native, native.isFirstResponder,
                          self.owner.text.isEmpty, native.text.isEmpty else { return }
                    var held = true
                    let before = self.owner.selection
                    // Exercise UIKit's marked-text API without requiring a
                    // specific physical keyboard or changing system settings.
                    for candidate in ["n", "ni", "nih", "nihao", "你好"] {
                        native.setMarkedText(candidate, selectedRange: NSRange(location: candidate.utf16.count, length: 0))
                        held = held && native.markedTextRange != nil && self.owner.composing
                            && self.owner.text.isEmpty && self.owner.selection == before
                    }
                    native.unmarkText()
                    let committed = self.owner.text == "你好" && !self.owner.composing
                        && native.markedTextRange == nil
                    native.imeProbeSummary = held && committed ? "IME PASS" : "IME FAIL held=\(held) commit=\(committed)"
                }
            }
            #endif
        }
        func textViewDidEndEditing(_ view: UITextView) {
            guard !syncing else { return }
            // End editing commits/cancels marked text through UIKit. Persist
            // that final native buffer before another session takes focus.
            if view.markedTextRange != nil { view.unmarkText() }
            publishNativeEdit(view, textChanged: true)
            if owner.focused { owner.focused = false }
        }
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if owner.choices, text == "\n", view.markedTextRange == nil,
               (view as? CompletionTextView)?.insertingShortcutLineBreak != true {
                owner.handle(.choose)
                return false
            }
            return true
        }
    }
}
