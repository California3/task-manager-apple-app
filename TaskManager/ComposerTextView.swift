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

    override var keyCommands: [UIKeyCommand]? {
        guard offeringChoices, markedTextRange == nil else { return super.keyCommands }
        let bindings = [(UIKeyCommand.inputDownArrow, #selector(nextChoice)), (UIKeyCommand.inputUpArrow, #selector(previousChoice)),
                        ("\t", #selector(choose)), ("\r", #selector(choose)), (UIKeyCommand.inputEscape, #selector(closeChoices))]
        return bindings.map { input, action in
            let key = UIKeyCommand(input: input, modifierFlags: [], action: action)
            key.wantsPriorityOverSystemBehavior = true
            return key
        } + (super.keyCommands ?? [])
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
    let handle: (ComposerKey) -> Void

    func makeUIView(context: Context) -> CompletionTextView {
        let view = CompletionTextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityLabel = "Message"
        view.accessibilityIdentifier = "chat-composer"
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
        view.handle = handle
        if focused && !view.isFirstResponder && view.window != nil { view.becomeFirstResponder() }
        if !focused && view.isFirstResponder { view.resignFirstResponder() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: CompletionTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: min(max(44, measured.height), (uiView.font?.lineHeight ?? 22) * 6 + 20))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var owner: ComposerTextView
        var syncing = false
        var replacementID: UUID?
        var confirmationID: UUID?
        var initialized = false
        init(_ owner: ComposerTextView) { self.owner = owner }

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
            guard !syncing else { return }
            owner.selection = view.selectedRange
            owner.composing = view.markedTextRange != nil
        }
        func textViewDidBeginEditing(_ view: UITextView) { if !syncing { owner.focused = true } }
        func textViewDidEndEditing(_ view: UITextView) { if !syncing { owner.focused = false; owner.composing = false } }
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if owner.choices && text == "\n" && view.markedTextRange == nil { owner.handle(.choose); return false }
            return true
        }
    }
}
