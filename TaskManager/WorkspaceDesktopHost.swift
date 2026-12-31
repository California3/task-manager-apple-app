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

extension View {
    /// Custom labels already define their own visual affordance. On Catalyst
    /// an automatic in-content Menu adds a rectangular bezel and indicator,
    /// which can overlap a glass capsule or widen a fixed icon slot. Keep
    /// native Menu presentation and selection; adapt only its label chrome.
    @ViewBuilder func workspaceInlineMenuChrome(_ enabled: Bool = true, size: CGFloat? = nil) -> some View {
        #if targetEnvironment(macCatalyst)
        if enabled {
            menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden)
                .frame(width: size, height: size)
        } else { self }
        #else
        self
        #endif
    }

    /// The matching plain icon button for editor strips, not native toolbars
    /// or primary/destructive actions. Preserve the mobile style untouched.
    @ViewBuilder func workspaceInlineButtonChrome() -> some View {
        #if targetEnvironment(macCatalyst)
        buttonStyle(.borderless)
        #else
        self
        #endif
    }

    /// Catalyst uses a checkbox as the automatic Toggle style. For a form
    /// setting that behaves like a switch, retain the same native switch
    /// affordance as on iPhone and iPad. Do not change selection checkboxes.
    @ViewBuilder func workspaceFormToggleChrome() -> some View {
        #if targetEnvironment(macCatalyst)
        toggleStyle(.switch)
        #else
        self
        #endif
    }

    /// Form choices retain the platform menu and its native selected state.
    /// Suppress only the redundant desktop bezel when rendering a row.
    @ViewBuilder func workspaceFormPickerChrome() -> some View {
        #if targetEnvironment(macCatalyst)
        pickerStyle(.menu).buttonStyle(.borderless)
        #else
        self
        #endif
    }
}

#if targetEnvironment(macCatalyst)
/// Apply only to the scene hosting this view; native toolbar, title and
/// window controls are system-owned. The Chat split fills its own safe area.
struct CatalystWindowSizeProbe: UIViewRepresentable {
    let selection: String
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ uiView: Probe, context: Context) { uiView.applySize(selection: selection) }

    final class Probe: UIView {
        private weak var styledWindow: UIWindow?
        private var lastSelection: String?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window !== styledWindow { applySize(selection: lastSelection) }
        }
        func applySize(selection: String?) {
            guard let window else { styledWindow = nil; return }
            let minimum = CGSize(width: 720, height: 520)
            if let restrictions = window.windowScene?.sizeRestrictions, restrictions.minimumSize != minimum {
                restrictions.minimumSize = minimum
            }
            guard styledWindow !== window || lastSelection != selection else { return }
            styledWindow = window
            lastSelection = selection
            CatalystScrollAppearance.schedule(in: window)
        }
    }
}

/// Catalyst can restore the window's previous collapsed split after SwiftUI
/// initializes its visibility to .all. Apply the initial desktop preference
/// once, after the native split is attached, without overriding later toggles.
struct CatalystInitialChatGroups: UIViewControllerRepresentable {
    let active: Bool
    let claim: () -> Bool

    func makeUIViewController(context: Context) -> Probe { Probe() }
    func updateUIViewController(_ controller: Probe, context: Context) {
        controller.active = active
        controller.claim = claim
        controller.schedule()
    }

    final class Probe: UIViewController {
        var active = false
        var claim: (() -> Bool)?
        private var appeared = false
        private var pending = false
        private var finished = false

        override func loadView() {
            let anchor = UIView(frame: .zero)
            anchor.isUserInteractionEnabled = false
            view = anchor
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared = true
            schedule()
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            appeared = false
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            schedule()
        }
        func schedule() {
            guard active, appeared, !pending, !finished else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                guard self.active, self.appeared, self.viewIfLoaded?.window != nil,
                      let split = self.splitViewController, split.style == .tripleColumn,
                      !split.isCollapsed, self.claim?() == true else { return }
                self.finished = true
                if split.displayMode != .twoBesideSecondary {
                    split.show(.primary)
                }
            }
        }
    }
}

/// Custom UIBarButtonItem content is hosted by NSToolbar on Catalyst.
/// Unlike an overlay or UINavigationItem.titleView, it can receive mouse events.
struct CatalystSessionTitlePresentation: Equatable {
    let sessionID: String
    let title: String
    let phase: String
    let paused: Bool
    let colorScheme: ColorScheme
    let dynamicTypeSize: DynamicTypeSize
    let reduceTransparency: Bool
}

struct CatalystSessionTitleToolbarHost<Content: View>: UIViewControllerRepresentable {
    let active: Bool
    let presentation: CatalystSessionTitlePresentation
    let content: Content

    func makeUIViewController(context: Context) -> Probe { Probe() }
    func updateUIViewController(_ controller: Probe, context: Context) {
        controller.update(active: active, presentation: presentation, content: content)
    }
    static func dismantleUIViewController(_ controller: Probe, coordinator: ()) { controller.restore() }

    final class Probe: UIViewController {
        private var active = false
        private var appeared = false
        private var currentContent: Content?
        private var currentPresentation: CatalystSessionTitlePresentation?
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

        func update(active: Bool, presentation: CatalystSessionTitlePresentation, content: Content) {
            self.active = active
            currentContent = content
            let changed = currentPresentation != presentation
            currentPresentation = presentation
            guard active else { restore(); return }
            if changed, let hostedView {
                hostedView.configuration = UIHostingConfiguration { content }.margins(.all, 0)
                hostedView.invalidateIntrinsicContentSize()
            }
            schedule()
        }
        private func schedule() {
            guard active, appeared, !pending else { return }
            if let installedItem, let installedGroup,
               navigationController?.topViewController?.navigationItem === installedItem,
               installedItem.centerItemGroups.contains(where: { $0 === installedGroup }) { return }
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
                return
            }
            restore()
            let config = UIHostingConfiguration { content }.margins(.all, 0)
            let customView = config.makeContentView()
            let button = UIBarButtonItem(customView: customView)
            let group = button.creatingFixedGroup()
            previousStyle = item.style
            let previousGroups = item.centerItemGroups
            installedItem = item
            installedGroup = group
            hostedView = customView
            item.style = .editor
            item.centerItemGroups = previousGroups + [group]
        }
        func restore() {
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
    func updateUIView(_ view: Probe, context: Context) { view.refresh(scheme: colorScheme) }
    final class Probe: UIView {
        private weak var styledWindow: UIWindow?
        private var lastScheme: ColorScheme?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            refresh(scheme: lastScheme)
        }
        func refresh(scheme: ColorScheme?) {
            guard let window else { styledWindow = nil; return }
            guard styledWindow !== window || lastScheme != scheme else { return }
            styledWindow = window
            lastScheme = scheme
            CatalystScrollAppearance.schedule(in: window)
        }
    }
}
#endif
