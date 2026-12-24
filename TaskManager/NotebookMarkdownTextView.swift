import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Keep the UITextView as the single owner of active selection and undo.
// Toolbar edits use the same native replacement pathway as keyboard edits.
@MainActor final class NotebookTextController {
    weak var view: NotebookSourceTextView?
    var selection = NSRange(location: 0, length: 0)

    func apply(_ action: NotebookMarkdownAction) { view?.apply(action) }
    func insert(_ markdown: String) { view?.insertMarkdown(markdown) }
    func undo() { view?.undoManager?.undo() }
    func redo() { view?.undoManager?.redo() }
}

final class NotebookSourceTextView: UITextView {
    var changed: ((String, NSRange) -> Void)?
    var saveShortcut: (() -> Void)?
    var attachmentPaste: ((Data, String, String) -> Void)?
    var lastSelection = NSRange(location: 0, length: 0)

    func apply(_ action: NotebookMarkdownAction) {
        guard markedTextRange == nil else { return }
        let (next, selection) = action.apply(to: text ?? "", range: selectedRange)
        replaceBuffer(next, selection: selection)
    }

    func insertMarkdown(_ input: String) {
        guard markedTextRange == nil else { return }
        let body = text ?? ""
        let range = Range(selectedRange, in: body) ?? body.endIndex..<body.endIndex
        let prefix = range.lowerBound != body.startIndex && body[body.index(before: range.lowerBound)] != "\n" ? "\n" : ""
        let value = prefix + input + "\n"
        replaceBuffer(body.replacingCharacters(in: range, with: value),
                      selection: NSRange(location: NSRange(range, in: body).location + value.utf16.count, length: 0))
    }

    private func replaceBuffer(_ next: String, selection: NSRange) {
        guard let current = text, next != current else { selectedRange = selection; return }
        let previousSelection = selectedRange
        undoManager?.registerUndo(withTarget: self) { target in
            target.replaceBuffer(current, selection: previousSelection)
        }
        text = next
        selectedRange = selection
        lastSelection = selection
        becomeFirstResponder()
        scrollRangeToVisible(selection)
        changed?(next, selection)
    }

    override var keyCommands: [UIKeyCommand]? {
        guard markedTextRange == nil else { return super.keyCommands }
        return [
            UIKeyCommand(input: "b", modifierFlags: .command, action: #selector(bold)),
            UIKeyCommand(input: "i", modifierFlags: .command, action: #selector(italic)),
            UIKeyCommand(input: "k", modifierFlags: .command, action: #selector(link)),
            UIKeyCommand(input: "s", modifierFlags: .command, action: #selector(save)),
            UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(indent))
        ] + (super.keyCommands ?? [])
    }

    @objc private func bold() { apply(.bold) }
    @objc private func italic() { apply(.italic) }
    @objc private func link() { apply(.link) }
    @objc private func save() { saveShortcut?() }
    @objc private func indent() { apply(.indent) }

    override func paste(_ sender: Any?) {
        // Only inspect the clipboard for a user-initiated Paste.
        guard markedTextRange == nil else { super.paste(sender); return }
        if let image = UIPasteboard.general.image, let data = image.pngData(), let attachmentPaste {
            attachmentPaste(data, "Pasted-image.png", "image/png")
        } else {
            super.paste(sender)
        }
    }
}

struct NotebookMarkdownTextView: UIViewRepresentable {
    @Binding var content: String
    let controller: NotebookTextController
    let enabled: Bool
    let onSave: () -> Void
    let onPaste: (Data, String, String) -> Void

    func makeUIView(context: Context) -> NotebookSourceTextView {
        let v = NotebookSourceTextView()
        v.delegate = context.coordinator
        v.text = content
        v.selectedRange = controller.selection
        v.backgroundColor = .clear
        v.font = UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
        v.adjustsFontForContentSizeCategory = true
        v.textContainerInset = UIEdgeInsets(top: 16, left: 10, bottom: 24, right: 10)
        v.textContainer.lineFragmentPadding = 0
        v.autocapitalizationType = .sentences
        v.autocorrectionType = .default
        v.smartQuotesType = .no
        v.smartDashesType = .no
        v.smartInsertDeleteType = .no
        v.keyboardDismissMode = .interactive
        v.accessibilityLabel = "Markdown source"
        v.accessibilityIdentifier = "notebook-editor-content"
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        controller.view = v
        return v
    }

    func updateUIView(_ view: NotebookSourceTextView, context: Context) {
        context.coordinator.owner = self
        controller.view = view
        view.isEditable = enabled
        // A marked CJK input sequence must never be replaced by a rerender.
        if view.markedTextRange == nil, view.text != content {
            let keepOffset = view.contentOffset
            let count = content.utf16.count
            let location = min(view.selectedRange.location, count)
            let length = min(view.selectedRange.length, count - location)
            // Programmatic changes (not keyboard edits) may replace a clean
            // document with a server version. Preserve the reading offset
            // and selection; stale undo entries cannot resurrect old text.
            view.text = content
            view.undoManager?.removeAllActions()
            view.selectedRange = NSRange(location: location, length: length)
            controller.selection = view.selectedRange
            view.layoutIfNeeded()
            let minY = -view.adjustedContentInset.top
            let maxY = max(minY, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
            view.setContentOffset(CGPoint(x: keepOffset.x, y: min(max(keepOffset.y, minY), maxY)), animated: false)
        }
        view.changed = { [weak coordinator = context.coordinator] text, selection in
            coordinator?.owner.content = text
            coordinator?.owner.controller.selection = selection
        }
        view.saveShortcut = onSave
        view.attachmentPaste = onPaste
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UITextViewDelegate {
        var owner: NotebookMarkdownTextView
        init(_ owner: NotebookMarkdownTextView) { self.owner = owner }
        func textViewDidChange(_ textView: UITextView) {
            owner.content = textView.text ?? ""
            owner.controller.selection = textView.selectedRange
        }
        func textViewDidChangeSelection(_ textView: UITextView) { owner.controller.selection = textView.selectedRange }
    }
}
