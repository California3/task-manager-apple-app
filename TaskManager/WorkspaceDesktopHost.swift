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

/// Custom UIBarButtonItem content is hosted by NSToolbar on Catalyst.
/// Unlike an overlay or UINavigationItem.titleView, it can receive mouse events.
struct CatalystSessionTitleToolbarHost<Content: View>: UIViewControllerRepresentable {
    let active: Bool
    var centersInWindow = false
    let content: Content

    func makeUIViewController(context: Context) -> Probe { Probe() }
    func updateUIViewController(_ controller: Probe, context: Context) {
        controller.update(active: active, centersInWindow: centersInWindow, content: content)
    }
    static func dismantleUIViewController(_ controller: Probe, coordinator: ()) { controller.restore() }

    final class Probe: UIViewController {
        private var active = false
        private var appeared = false
        private var centersInWindow = false
        private var restoreWindowTitle: (() -> Void)?
        private var restoreToolbarCenter: (() -> Void)?
        private var currentContent: Content?
        private weak var installedItem: UINavigationItem?
        private var previousStyle: UINavigationItem.ItemStyle = .navigator
        private var installedGroup: UIBarButtonItemGroup?
        private var hostedView: (UIView & UIContentView)?
        private var pending = false

        override func loadView() {
            let anchor = UIView(frame: .zero)
            anchor.isUserInteractionEnabled = false
            view = anchor
        }
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            schedule()
        }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); appeared = true; schedule() }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); appeared = true; schedule() }
        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); schedule() }
        override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); appeared = false; restore() }

        func update(active: Bool, centersInWindow: Bool, content: Content) {
            self.active = active
            self.centersInWindow = centersInWindow
            currentContent = content
            guard active else { restore(); return }
            if let hostedView {
                hostedView.configuration = UIHostingConfiguration { content }.margins(.all, 0)
                hostedView.invalidateIntrinsicContentSize()
            }
            schedule()
        }
        private func schedule() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                self.install()
            }
        }
        private func install() {
            guard active, appeared, viewIfLoaded?.window != nil, let content = currentContent,
                  let nav = navigationController, let top = nav.topViewController else { return }
            // Never mutate a pushed page's navigation item.
            var parentController = parent
            var ownsTop = false
            while let candidate = parentController {
                if candidate === top { ownsTop = true; break }
                parentController = candidate.parent
            }
            guard ownsTop else { return }
            let item = top.navigationItem
            if installedItem === item, let installedGroup,
               item.centerItemGroups.contains(where: { $0 === installedGroup }) {
                centerWindowItemIfAvailable()
                return
            }
            restore()
            let config = UIHostingConfiguration { content }.margins(.all, 0)
            let customView = config.makeContentView()
            if centersInWindow { customView.accessibilityIdentifier = "artifact-native-toolbar-host" }
            let button = UIBarButtonItem(customView: customView)
            let group = button.creatingFixedGroup()
            previousStyle = item.style
            let previousGroups = item.centerItemGroups
            installedItem = item
            installedGroup = group
            hostedView = customView
            item.style = .editor
            item.centerItemGroups = previousGroups + [group]
            if centersInWindow, let titlebar = view.window?.windowScene?.titlebar {
                let previous = titlebar.titleVisibility
                titlebar.titleVisibility = .hidden
                restoreWindowTitle = { [weak titlebar] in
                    guard let titlebar, titlebar.titleVisibility == .hidden else { return }
                    titlebar.titleVisibility = previous
                }
            }
            centerWindowItemIfAvailable()
        }
        private func centerWindowItemIfAvailable() {
            guard centersInWindow, restoreToolbarCenter == nil, let hostedView,
                  let toolbar = view.window?.windowScene?.titlebar?.toolbar else { return }
            guard let item = toolbar.items.compactMap({ $0 as? NSUIViewToolbarItem }).first(where: {
                $0.uiView === hostedView || $0.uiView.accessibilityIdentifier == "artifact-native-toolbar-host"
            }) else { return }
            let previous = toolbar.centeredItemIdentifiers
            let centered: Set<NSToolbarItem.Identifier> = [item.itemIdentifier]
            toolbar.centeredItemIdentifiers = centered
            restoreToolbarCenter = { [weak toolbar] in
                guard let toolbar, toolbar.centeredItemIdentifiers == centered else { return }
                toolbar.centeredItemIdentifiers = previous
            }
        }
        func restore() {
            restoreToolbarCenter?()
            restoreToolbarCenter = nil
            restoreWindowTitle?()
            restoreWindowTitle = nil
            if let item = installedItem, let group = installedGroup,
               item.centerItemGroups.contains(where: { $0 === group }) {
                item.centerItemGroups = item.centerItemGroups.filter { $0 !== group }
                if item.style == .editor { item.style = previousStyle }
            }
            installedItem = nil
            installedGroup = nil
            hostedView = nil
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
