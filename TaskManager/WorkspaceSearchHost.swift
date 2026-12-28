import SwiftUI
import UIKit

@MainActor @Observable
private final class WorkspaceSearchPresentation {
    struct Search: Identifiable {
        let id = UUID()
        let owner: UUID
        let text: Binding<String>
        let prompt: String
        let identifier: String
        let onSubmit: (() -> Void)?
    }

    var active: Search?
    weak var window: UIWindow?
    private var dismissing = false

    func close(_ sessionID: UUID) {
        guard active?.id == sessionID else { return }
        active = nil
    }

    func ownerDisappeared(_ owner: UUID) {
        guard active?.owner == owner else { return }
        dismissKeyboard()
    }

    func canFocus(_ sessionID: UUID) -> Bool {
        !dismissing && active?.id == sessionID
    }

    func dismissKeyboard() {
        guard !dismissing else { return }
        dismissing = true
        defer { dismissing = false }
        window?.endEditing(true)
        active = nil
    }
}

struct WorkspaceDockableSearch: View {
    @Environment(WorkspaceSearchPresentation.self) private var presentation: WorkspaceSearchPresentation?
    @State private var owner = UUID()
    @Binding var text: String
    let prompt: String
    let identifier: String
    var onSubmit: (() -> Void)? = nil
    var dockEnabled = true

    var body: some View {
        if let presentation, dockEnabled, !WorkspaceDesktopHost.isCatalyst {
            ZStack {
                if presentation.active?.owner == owner {
                    // Keep the directory inset while the editor is above the keyboard.
                    Color.clear
                } else {
                    // The docked control is a launcher, not a focus target.
                    // UIKit focus restoration must not reopen the promoted editor.
                    Button {
                        guard presentation.active == nil else { return }
                        presentation.active = .init(owner: owner, text: $text, prompt: prompt,
                                                    identifier: identifier, onSubmit: onSubmit)
                    } label: {
                        ZStack {
                            Color.clear
                            WorkspaceSystemSearchBar(text: $text, prompt: prompt, identifier: identifier + "-preview", allowsEditing: false)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(prompt)
                    .accessibilityValue(text)
                    .accessibilityIdentifier(identifier)
                }
            }
            .onDisappear { presentation.ownerDisappeared(owner) }
        } else {
            WorkspaceSystemSearchBar(text: $text, prompt: prompt, identifier: identifier, onSubmit: onSubmit)
        }
    }
}

struct WorkspaceSearchHost: ViewModifier {
    @State private var presentation = WorkspaceSearchPresentation()

    func body(content: Content) -> some View {
        content
            .environment(presentation)
            .background(SearchWindowProbe { presentation.window = $0 }.allowsHitTesting(false))
            .overlay(alignment: .bottom) {
                if let search = presentation.active {
                    HStack(spacing: 10) {
                        WorkspaceSystemSearchBar(text: search.text, prompt: search.prompt,
                                                 identifier: search.identifier, onSubmit: {
                            search.onSubmit?()
                            presentation.close(search.id)
                        }, canAutofocus: { presentation.canFocus(search.id) }, onEndEditing: {
                            presentation.close(search.id)
                        })
                        // The native search field draws its own capsule.
                        // A second glass backing shows through at both ends.
                        .frame(height: 46)
                        Button {
                            presentation.dismissKeyboard()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.body.weight(.semibold))
                                .frame(width: 46, height: 46)
                                .modifier(KeyboardControlGlass())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close search and hide keyboard")
                        .accessibilityHint("Keeps your search text")
                        .accessibilityIdentifier("workspace-close-search")
                    }
                    .id(search.id)
                    .frame(maxWidth: 660)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                    .accessibilityAction(.escape) { presentation.dismissKeyboard() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                // Some keyboards hide without ending the search field's
                // UIKit editing session, so return to the sidebar explicitly.
                if presentation.active != nil { presentation.dismissKeyboard() }
            }
    }
}

private struct KeyboardControlGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content.background(.regularMaterial, in: Circle())
        }
    }
}

private struct SearchWindowProbe: UIViewRepresentable {
    let moved: @MainActor (UIWindow?) -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.moved = moved
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.moved = moved }

    final class Probe: UIView {
        var moved: (@MainActor (UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            moved?(window)
        }
    }
}
