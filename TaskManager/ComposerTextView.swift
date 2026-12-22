import Combine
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

final class CompletionTextView: UITextView {
    var handle: ((ComposerKey) -> Void)?
    var offeringChoices = false
    var hardwareSubmit: (() -> Void)?
    private(set) var insertingShortcutLineBreak = false

    #if DEBUG && targetEnvironment(simulator)
    // XCUITest exposes text but not UITextView's selected UTF-16 range.
    private let inspectSelection = ProcessInfo.processInfo.environment["TM_UI_FIXTURE"] == "00000000-0000-4000-8000-000000000006"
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
        guard markedTextRange == nil else { return super.keyCommands }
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
        if ProcessInfo.processInfo.isiOSAppOnMac {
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
        guard !ProcessInfo.processInfo.isiOSAppOnMac, isFirstResponder,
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
        guard isFirstResponder, markedTextRange == nil else { return }
        if offeringChoices { handle?(.choose) }
        else { hardwareSubmit?() }
    }

    @objc private func insertHardwareLineBreak() {
        guard isFirstResponder, markedTextRange == nil, hardwareSubmit != nil else { return }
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
    let handle: (ComposerKey) -> Void

    func makeUIView(context: Context) -> CompletionTextView {
        let view = CompletionTextView()
        #if DEBUG && targetEnvironment(simulator)
        if accessibilityID == "chat-composer" { view.startKeyboardEventProbe() }
        #endif
        view.delegate = context.coordinator
        context.coordinator.observeDockedKeyboardDismissal(for: view)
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
        context.coordinator.syncing = true
        defer { context.coordinator.syncing = false }
        let coordinator = context.coordinator
        // UIKit owns typing and marked text. Only explicit external edits replace its buffer.
        if view.markedTextRange == nil {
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
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let fourLines = ceil((uiView.font?.lineHeight ?? 22) * 4 + uiView.textContainerInset.top + uiView.textContainerInset.bottom)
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
        init(_ owner: ComposerTextView) { self.owner = owner }

        private var keyboardFrameObserver: AnyCancellable?
        private var sawDockedSoftwareKeyboard = false

        func observeDockedKeyboardDismissal(for view: CompletionTextView) {
            guard owner.accessibilityID == "chat-composer",
                  UIDevice.current.userInterfaceIdiom == .pad,
                  !ProcessInfo.processInfo.isiOSAppOnMac else { return }
            keyboardFrameObserver = NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)
                .sink { [weak self, weak view] note in
                    guard let self, let view, let window = view.window,
                          let scene = window.windowScene, window.isKeyWindow,
                          scene.activationState == .foregroundActive, view.isFirstResponder,
                          (note.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool) != false,
                          let screenStart = note.userInfo?[UIResponder.keyboardFrameBeginUserInfoKey] as? CGRect,
                          let screenEnd = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                    let screen = (note.object as? UIScreen) ?? scene.screen
                    guard screen === scene.screen else { return }
                    let start = window.convert(screenStart, from: screen.coordinateSpace)
                    let end = window.convert(screenEnd, from: screen.coordinateSpace)
                    let bounds = window.bounds
                    let shown = bounds.intersection(end)
                    if !shown.isNull, shown.height > 1 {
                        if shown.width < bounds.width - 1 || shown.maxY < bounds.maxY - 1 {
                            // Floating keyboards can move without ending the edit.
                            self.sawDockedSoftwareKeyboard = false
                        } else if shown.height >= 3 * 44 {
                            // At least three standard key rows; a hardware
                            // keyboard's shortcut strip alone must not arm this.
                            self.sawDockedSoftwareKeyboard = true
                        }
                        return
                    }

                    // Native Hide Keyboard can emit only frame changes. Act
                    // on the terminal empty frame at the bottom, not the
                    // intermediate shortcut strip or movement within the window.
                    let previous = bounds.intersection(start)
                    guard self.sawDockedSoftwareKeyboard, self.owner.focused,
                          end.height <= 1, end.minY >= bounds.maxY - 1,
                          !previous.isNull, previous.height > 1,
                          previous.width >= bounds.width - 1, previous.maxY >= bounds.maxY - 1 else { return }
                    self.sawDockedSoftwareKeyboard = false
                    self.owner.focused = false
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

        func textViewDidChange(_ view: UITextView) {
            guard !syncing else { return }
            owner.composing = view.markedTextRange != nil
            owner.selection = view.selectedRange
            owner.text = view.text
            view.invalidateIntrinsicContentSize()
        }
        func textViewDidChangeSelection(_ view: UITextView) {
            guard !syncing, view.isFirstResponder, view.selectedRange.location != NSNotFound else { return }
            owner.selection = view.selectedRange
            owner.composing = view.markedTextRange != nil
        }
        func textViewDidBeginEditing(_ view: UITextView) {
            if !syncing && !owner.focused { owner.focused = true }
        }
        func textViewDidEndEditing(_ view: UITextView) {
            sawDockedSoftwareKeyboard = false
            guard !syncing else { return }
            if owner.focused { owner.focused = false }
            if owner.composing { owner.composing = false }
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
