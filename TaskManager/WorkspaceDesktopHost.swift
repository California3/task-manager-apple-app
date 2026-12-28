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
/// Configure only the scene hosting this view; do not enumerate or touch other windows.
struct CatalystWindowSizeProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ uiView: Probe, context: Context) { uiView.applySize() }
    final class Probe: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); applySize() }
        func applySize() {
            window?.windowScene?.sizeRestrictions?.minimumSize = CGSize(width: 720, height: 520)
        }
    }
}
#endif
