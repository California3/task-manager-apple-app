import Foundation
import SwiftUI
import UIKit

enum WorkspaceDesktopHost {
    static var isMac: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        ProcessInfo.processInfo.isiOSAppOnMac
        #endif
    }

    static var isCatalyst: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }
}

#if targetEnvironment(macCatalyst)
/// Configure only the scene hosting this view; retain the standard window
/// Close/Minimize/Zoom controls. Hide the redundant system title bar *only*
/// for Chats, whose three columns have their own SwiftUI navigation headers.
struct CatalystWindowChromeProbe: UIViewRepresentable {
    let hidesTitlebar: Bool

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.hidesTitlebar = hidesTitlebar
        return view
    }

    func updateUIView(_ uiView: Probe, context: Context) {
        uiView.hidesTitlebar = hidesTitlebar
        uiView.applyChrome()
    }

    final class Probe: UIView {
        var hidesTitlebar = false
        private weak var scene: UIWindowScene?
        private var didHideTitlebar = false
        private var previousVisibility: UITitlebarTitleVisibility = .visible
        private var previousToolbar: NSToolbar?
        private var previousSeparator: UITitlebarSeparatorStyle = .automatic

        override func didMoveToWindow() {
            super.didMoveToWindow()
            applyChrome()
        }

        func applyChrome() {
            guard let current = window?.windowScene else { return }
            if scene !== current {
                scene = current
                didHideTitlebar = false
                previousToolbar = nil
            }
            current.sizeRestrictions?.minimumSize = CGSize(width: 720, height: 520)
            guard let titlebar = current.titlebar else { return }
            if hidesTitlebar {
                if !didHideTitlebar {
                    previousVisibility = titlebar.titleVisibility
                    previousToolbar = titlebar.toolbar
                    previousSeparator = titlebar.separatorStyle
                    didHideTitlebar = true
                }
                // The supported Catalyst API removes the title bar's height
                // and divider without suppressing system window controls.
                if titlebar.titleVisibility != .hidden { titlebar.titleVisibility = .hidden }
                if titlebar.toolbar != nil { titlebar.toolbar = nil }
                if titlebar.separatorStyle != .none { titlebar.separatorStyle = .none }
            } else if didHideTitlebar {
                didHideTitlebar = false
                titlebar.titleVisibility = previousVisibility
                titlebar.separatorStyle = previousSeparator
                // SwiftUI may already have installed the newly active tab's
                // toolbar. Never replace that with an earlier tab's toolbar.
                if titlebar.toolbar == nil { titlebar.toolbar = previousToolbar }
                previousToolbar = nil
            }
        }
    }
}
#endif
