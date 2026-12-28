import Foundation
import SwiftUI
import UIKit
#if targetEnvironment(macCatalyst)
import WebKit
#endif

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
/// Apply only to the scene hosting this view; native toolbar, title and
/// window controls are system-owned. The Chat split fills its own safe area.
struct CatalystWindowSizeProbe: UIViewRepresentable {
    let selection: String
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ uiView: Probe, context: Context) { uiView.applySize() }

    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            applySize()
        }
        func applySize() {
            window?.windowScene?.sizeRestrictions?.minimumSize = CGSize(width: 720, height: 520)
            if let window { CatalystScrollAppearance.schedule(in: window) }
        }
    }
}

/// Use Apple's thinner black/white native indicator styles instead of the
/// larger outlined default. This changes neither the offset nor the system's
/// scrollbar visibility and drag policy. Only app-owned UIKit scroll views
/// are styled; WebKit and editing controls retain their own appearance.
@MainActor private enum CatalystScrollAppearance {
    private static let applied = NSMapTable<UIScrollView, NSNumber>.weakToStrongObjects()
    private static var pending = Set<ObjectIdentifier>()

    static func schedule(in window: UIWindow) {
        let id = ObjectIdentifier(window)
        guard pending.insert(id).inserted else { return }
        DispatchQueue.main.async { [weak window] in
            pending.remove(id)
            guard let root = window?.rootViewController?.viewIfLoaded else { return }
            apply(to: root)
        }
    }

    private static func apply(to view: UIView) {
        guard !view.isHidden, !(view is WKWebView), !(view is UITextView) else { return }
        if let scroll = view as? UIScrollView {
            let previous = applied.object(forKey: scroll)?.intValue
            if scroll.indicatorStyle == .default || previous == scroll.indicatorStyle.rawValue {
                let style: UIScrollView.IndicatorStyle = scroll.traitCollection.userInterfaceStyle == .dark ? .white : .black
                if scroll.indicatorStyle != style { scroll.indicatorStyle = style }
                applied.setObject(NSNumber(value: style.rawValue), forKey: scroll)
            }
        }
        for child in view.subviews { apply(to: child) }
    }
}

struct CatalystScrollStyleProbe: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.refresh() }
    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            refresh()
        }
        func refresh() {
            if let window { CatalystScrollAppearance.schedule(in: window) }
        }
    }
}
#endif
