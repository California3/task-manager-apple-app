import SwiftUI
import UIKit

// One Apple semantic surface palette for every screen and presentation.
// Layout size changes geometry, never the color scheme.
struct WorkspacePanePalette: Equatable {
    let directory: Color
    let grouped: Color
    let detail: Color
    let card: Color

    static var native: WorkspacePanePalette {
        .init(directory: Color(uiColor: .secondarySystemBackground),
              grouped: Color(uiColor: .systemGroupedBackground),
              detail: Color(uiColor: .systemBackground),
              card: Color(uiColor: .secondarySystemGroupedBackground))
    }


}

private struct WorkspacePanePaletteKey: EnvironmentKey {
    static var defaultValue: WorkspacePanePalette { .native }
}

extension EnvironmentValues {
    var workspacePanePalette: WorkspacePanePalette {
        get { self[WorkspacePanePaletteKey.self] }
        set { self[WorkspacePanePaletteKey.self] = newValue }
    }
}

/// Desktop background materials unify the gray directory and grouped canvases.
/// Preserve semantic solid colors for content cards, reading panes, iOS, and
/// Reduce Transparency. Standard materials are for content layers; Liquid
/// Glass remains reserved for interactive controls.
struct WorkspacePaneSurface: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.workspacePanePalette) private var palette
    let color: Color

    init(_ color: Color) { self.color = color }

    var body: some View {
        #if targetEnvironment(macCatalyst)
        surface.background(CatalystScrollStyleProbe().allowsHitTesting(false).accessibilityHidden(true))
        #else
        surface
        #endif
    }

    @ViewBuilder private var surface: some View {
        if WorkspaceDesktopHost.isCatalyst && !reduceTransparency &&
            (color == palette.directory || color == palette.grouped) {
            // A neutral system-gray wash tempers saturated desktop colors
            // without discarding the system blur or switching to solid paint.
            Rectangle().fill(.regularMaterial)
                .overlay { color.opacity(0.52) }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        } else {
            color
        }
    }
}

/// A native focused selection provides increased background prominence.
/// Resolve the glyph against that foreground rather than merely overriding
/// it with white in every selected-but-unfocused state.
struct WorkspaceSidebarSymbolStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
        if WorkspaceDesktopHost.isCatalyst && environment.backgroundProminence == .increased {
            return AnyShapeStyle(Color.white)
        }
        return AnyShapeStyle(Color.accentColor)
    }
}

// Initial loads belong to the pane itself, not a scrollable row. Match
// Wiki's loading treatment without changing inline operation indicators.
extension View {
    /// One canvas behind a page's controls and its scrolling content. Only
    /// the paint extends into the safe area; the native toolbar and picker
    /// keep their own material, sizing, and hit regions.
    func workspacePaneCanvas(_ surface: Color) -> some View {
        background { WorkspacePaneSurface(surface).ignoresSafeArea(.container) }
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
    }

    // InsetGrouped delegates its section/card edges to the OS. On a split
    // inner screen it can give the outside edge a safe area but none at the
    // divider. Use a plain pane with explicit, symmetric row gutters instead.
    @ViewBuilder func workspaceSplitDirectoryStyle(_ split: Bool, groupedInCompact: Bool = true) -> some View {
        if split {
            listStyle(.plain).scrollContentBackground(.hidden)
        } else if groupedInCompact {
            listStyle(.insetGrouped)
        } else {
            self
        }
    }

    @ViewBuilder func workspaceSplitDirectoryRow(_ split: Bool = true) -> some View {
        if split {
            listRowInsets(EdgeInsets(top: 3, leading: 14, bottom: 3, trailing: 14))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } else {
            self
        }
    }

    func workspaceDirectorySelection(_ active: Bool) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(active ? Color.accentColor.opacity(0.13) : .clear,
                        in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
    }

    /// The same native search input and floating placement as Mail. Attach
    /// it to the directory, not the outer split shell or the detail pane.
    func workspaceBottomSearch(query: Binding<String>, prompt: String, id: String,
                               enabled: Bool = true, dockEnabled: Bool = true, onSubmit: (() -> Void)? = nil) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if enabled {
                WorkspaceDockableSearch(text: query, prompt: prompt, identifier: id, onSubmit: onSubmit, dockEnabled: dockEnabled)
                    .frame(height: 46)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
            }
        }
    }

    func workspacePaneLoading(_ visible: Bool, _ title: LocalizedStringKey, id: String) -> some View {
        overlay(alignment: .center) {
            if visible {
                VStack(spacing: 8) {
                    ProgressView().accessibilityHidden(true)
                    Text(title).font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier(id)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .allowsHitTesting(false)
            }
        }
    }
}

/// Catalyst's plain List pins native section headers in an opaque, outlined
/// toolbar-like strip. A directory heading is instead a normal nonselectable
/// row in the same Section. It scrolls with its content and keeps the
/// directory canvas, row gutters, footers and accessibility semantics.
struct WorkspaceDirectorySection<Content: View, Header: View, Footer: View>: View {
    let plainOnCatalyst: Bool
    @ViewBuilder let content: () -> Content
    @ViewBuilder let header: () -> Header
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        if WorkspaceDesktopHost.isCatalyst && plainOnCatalyst {
            Section {
                header()
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityAddTraits(.isHeader)
                content()
            } footer: {
                footer()
            }
        } else {
            Section(content: content, header: header, footer: footer)
        }
    }
}

extension WorkspaceDirectorySection where Footer == EmptyView {
    init(plainOnCatalyst: Bool = true,
         @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder header: @escaping () -> Header) {
        self.init(plainOnCatalyst: plainOnCatalyst, content: content, header: header, footer: { EmptyView() })
    }
}

extension WorkspaceDirectorySection where Header == Text, Footer == EmptyView {
    init(_ title: LocalizedStringKey, plainOnCatalyst: Bool = true,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(plainOnCatalyst: plainOnCatalyst, content: content, header: { Text(title) })
    }
}

/// Non-scrolling title and summary for split directories. Keeping this outside
/// List prevents a pinned section header from sitting beneath the navigation glass.
struct WorkspaceDirectoryHeading<Actions: View>: View {
    @Environment(\.workspacePanePalette) private var palette
    let title: Text?
    let summary: Text
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    if let title {
                        title.font(.headline).accessibilityAddTraits(.isHeader)
                    }
                    summary.font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                actions()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
        }
        .background(WorkspacePaneSurface(palette.directory))
    }
}

extension WorkspaceDirectoryHeading where Actions == EmptyView {
    init(title: Text? = nil, summary: Text) {
        self.init(title: title, summary: summary, actions: { EmptyView() })
    }
}

struct ModuleSplitLayout {
    let split: Bool
    let book: Bool
    let sidebarWidth: CGFloat
    fileprivate let palette: WorkspacePanePalette
    fileprivate let resizeSidebar: (CGFloat) -> Void

    func columns<Sidebar: View, Detail: View>(
        detailCanvas: Color? = nil,
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder detail: () -> Detail
    ) -> some View {
        let detailCanvas = detailCanvas ?? palette.grouped
        return HStack(spacing: 0) {
            sidebar()
                .frame(width: sidebarWidth, alignment: .topLeading)
                .frame(maxHeight: .infinity)
            Rectangle().fill(.separator).frame(width: 1)
            detail()
                .contentMargins(.top, 14, for: .scrollContent)
                .contentMargins(.bottom, 14, for: .scrollContent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Extend only the paint, not touch targets or scrolling content.
        // SwiftUI will still keep the toolbar, keyboard and Duo rail in
        // their native safe areas. Each column keeps its own surface tint.
        .background {
            HStack(spacing: 0) {
                WorkspacePaneSurface(palette.directory).frame(width: sidebarWidth)
                Rectangle().fill(.separator).frame(width: 1)
                WorkspacePaneSurface(detailCanvas)
            }
            .ignoresSafeArea(.container, edges: [.top, .bottom])
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        // Fill the outer system rail area without changing either pane's
        // width or the position of the hinge. Only glass controls are opaque.
        .background { WorkspacePaneSurface(detailCanvas).ignoresSafeArea(.container) }
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar, .tabBar)
        .overlay {
            if !book {
                ModuleSplitResizeOverlay(sidebarWidth: sidebarWidth, resizeSidebar: resizeSidebar)
            }
        }
    }
}

// Put the handle in a pane-wide overlay so its entire touch target is
// inside its parent's bounds, rather than inside the 1-point separator.
private struct ModuleSplitResizeOverlay: View {
    @Environment(\.layoutDirection) private var layoutDirection
    let sidebarWidth: CGFloat
    let resizeSidebar: (CGFloat) -> Void

    var body: some View {
        GeometryReader { proxy in
            let leading = sidebarWidth + 0.5
            let x = layoutDirection == .rightToLeft ? proxy.size.width - leading : leading
            ModuleSplitDivider(width: sidebarWidth, resizeSidebar: resizeSidebar)
                .frame(width: 28, height: 60)
                .position(x: x, y: proxy.size.height / 2)
        }
    }
}

// UIKit owns the entire 28×60 touch surface. A SwiftUI drag on the
// narrow overlay could lose to the underlying List's selection recognizers.
private struct ModuleSplitDivider: UIViewRepresentable {
    @Environment(\.layoutDirection) private var layoutDirection
    let width: CGFloat
    let resizeSidebar: (CGFloat) -> Void

    func makeUIView(context: Context) -> HitView { HitView() }

    func updateUIView(_ view: HitView, context: Context) {
        view.width = width
        view.resize = resizeSidebar
        view.sign = layoutDirection == .rightToLeft ? -1 : 1
        view.accessibilityValue = "\(Int(width.rounded())) points"
    }

    final class HitView: UIView {
        var width: CGFloat = 0
        var resize: ((CGFloat) -> Void)?
        var sign: CGFloat = 1
        private var dragStart: CGFloat?
        private let handle = UIView()

        init() {
            super.init(frame: .zero)
            isAccessibilityElement = true
            accessibilityTraits = .adjustable
            accessibilityLabel = "Column width"
            accessibilityIdentifier = "module-split-divider"
            handle.isUserInteractionEnabled = false
            handle.backgroundColor = .secondaryLabel
            handle.alpha = 0.45
            handle.layer.cornerRadius = 2
            addSubview(handle)
            addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            handle.frame = CGRect(x: bounds.midX - 2, y: bounds.midY - 18, width: 4, height: 36)
        }

        override func accessibilityIncrement() { resize?(width + 24) }
        override func accessibilityDecrement() { resize?(width - 24) }

        @objc private func pan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began:
                dragStart = width
                handle.alpha = 0.75
            case .changed, .ended:
                if let dragStart {
                    // Window coordinates stay fixed while the handle follows the finger.
                    resize?(dragStart + sign * gesture.translation(in: window).x)
                }
                if gesture.state == .ended { resetDrag() }
            case .cancelled, .failed:
                resetDrag()
            default: break
            }
        }

        private func resetDrag() {
            dragStart = nil
            handle.alpha = 0.45
        }
    }
}

struct ModuleSplitViewport<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.workspacePanePalette) private var palette
    @State private var partiallyOpen = false
    // Keep a relative width through rotations and return from book posture.
    @State private var sidebarShare: CGFloat?
    @ViewBuilder let content: (ModuleSplitLayout) -> Content

    var body: some View {
        if #available(iOS 27.1, *) {
            viewport.onHingeChange { _, context in
                partiallyOpen = context.hinge?.status == .partiallyOpen
            }
        } else {
            viewport
        }
    }

    private var viewport: some View {
        GeometryReader { proxy in
            #if DEBUG && targetEnvironment(simulator)
            let fixture = ProcessInfo.processInfo.environment["TM_UI_FIXTURE"] != nil
                && ProcessInfo.processInfo.environment["TM_UI_DUO_BOOK"] == "1"
            #else
            let fixture = false
            #endif
            let split = sizeClass == .regular && proxy.size.width >= 590
            let book = split && (partiallyOpen || fixture) && proxy.size.width > proxy.size.height
            let insets = proxy.safeAreaInsets
            // The fold bisects the physical window, not the asymmetric safe area
            // left by the system rail on Duo.
            let exact = ((proxy.size.width + insets.trailing - insets.leading - 1) / 2).rounded(.down)
            let width = max(1, proxy.size.width)
            let minSidebar: CGFloat = 218
            let maxSidebar = max(minSidebar, min(width * 0.60, width - 280))
            let conventional = min(352, max(254, (width * 0.29).rounded()))
            let chosen = sidebarShare.map { ($0 * width).rounded() } ?? conventional
            let sidebar = min(maxSidebar, max(minSidebar, chosen))
            content(ModuleSplitLayout(split: split, book: book, sidebarWidth: book ? max(0, exact) : sidebar, palette: palette) { suggested in
                guard split, !book else { return }
                sidebarShare = min(maxSidebar, max(minSidebar, suggested)) / width
            })
        }
    }
}
