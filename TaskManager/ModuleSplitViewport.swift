import SwiftUI
import UIKit

// Shared Apple semantic surfaces. The management scope opts in only
// for desktop and roomy landscape/inner-screen presentations.
struct WorkspacePanePalette: Equatable {
    let directory: Color
    let grouped: Color
    let detail: Color
    let card: Color

    // Scoped settings-style surfaces for the management modules. Use the
    // platform semantic colors: a primary canvas, subtle grouped cards,
    // and a secondary sidebar surface. Compact/portrait keeps native.
    static var management: WorkspacePanePalette {
        .init(directory: Color(uiColor: .secondarySystemBackground),
              grouped: Color(uiColor: .systemBackground),
              detail: Color(uiColor: .systemBackground),
              card: Color(uiColor: .secondarySystemBackground))
    }

    static var native: WorkspacePanePalette {
        .init(directory: Color(uiColor: .secondarySystemBackground),
              grouped: Color(uiColor: .systemGroupedBackground),
              detail: Color(uiColor: .systemBackground),
              card: Color(uiColor: .secondarySystemGroupedBackground))
    }


}

private struct WorkspaceManagementSurfaceKey: EnvironmentKey {
    static let defaultValue = false
}

private struct WorkspaceManagementSurfaceModifier: ViewModifier {
    @Environment(\.workspaceManagementSurfaceEnabled) private var enabled
    @Environment(\.workspacePanePalette) private var inherited

    func body(content: Content) -> some View {
        // Keep the same view identity through rotations and fold changes;
        // only semantic paint changes, not navigation or selection state.
        content.environment(\.workspacePanePalette, enabled ? .management : inherited)
            .background {
                if enabled { WorkspacePanePalette.management.grouped.ignoresSafeArea(.container) }
            }
    }
}

private struct WorkspacePanePaletteKey: EnvironmentKey {
    static var defaultValue: WorkspacePanePalette { .native }
}

extension EnvironmentValues {
    var workspaceManagementSurfaceEnabled: Bool {
        get { self[WorkspaceManagementSurfaceKey.self] }
        set { self[WorkspaceManagementSurfaceKey.self] = newValue }
    }

    var workspacePanePalette: WorkspacePanePalette {
        get { self[WorkspacePanePaletteKey.self] }
        set { self[WorkspacePanePaletteKey.self] = newValue }
    }
}

// Initial loads belong to the pane itself, not a scrollable row. Match
// Wiki's loading treatment without changing inline operation indicators.
extension View {
    func workspaceManagementSurface() -> some View {
        modifier(WorkspaceManagementSurfaceModifier())
    }

    /// One canvas behind a page's controls and its scrolling content. Only
    /// the paint extends into the safe area; the native toolbar and picker
    /// keep their own material, sizing, and hit regions.
    func workspacePaneCanvas(_ surface: Color) -> some View {
        background { surface.ignoresSafeArea(.container) }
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
        .background(palette.directory)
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
                palette.directory.frame(width: sidebarWidth)
                Rectangle().fill(.separator).frame(width: 1)
                detailCanvas
            }
            .ignoresSafeArea(.container, edges: [.top, .bottom])
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        // Fill the outer system rail area without changing either pane's
        // width or the position of the hinge. Only glass controls are opaque.
        .background { detailCanvas.ignoresSafeArea(.container) }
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
