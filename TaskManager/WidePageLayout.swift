import SwiftUI

private struct WideWorkspaceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isWideWorkspace: Bool {
        get { self[WideWorkspaceKey.self] }
        set { self[WideWorkspaceKey.self] = newValue }
    }
}

// A window can be wide while its detail pane is narrow. Each rail uses the
// available pane width and leaves ordinary portrait and narrow panes unchanged.
enum WidePageRail {
    case settings, reading, directory, data

    var maxWidth: CGFloat {
        switch self {
        case .settings: 620
        case .reading: 746
        case .directory: 824
        case .data: 1080
        }
    }
}

private struct WidePageRailModifier: ViewModifier {
    @Environment(\.workspacePanePalette) private var palette
    let rail: WidePageRail
    let paneOwnsBackground: Bool
    @Environment(\.isWideWorkspace) private var isWide
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var paneWidth: CGFloat = 0

    private var gutter: CGFloat {
        guard isWide, paneWidth >= 540 else { return 0 }
        return paneWidth >= 880 ? 24 : 12
    }

    func body(content: Content) -> some View {
        content
            // Let one pane-wide background own the edges. A centered List's
            // default UIKit background otherwise shows up behind glass chrome
            // as a narrow, rectangular strip.
            .scrollContentBackground(paneOwnsBackground || (isWide && gutter > 0) ? .hidden : .automatic)
            .frame(maxWidth: isWide && !dynamicType.isAccessibilitySize ? rail.maxWidth : .infinity)
            .padding(.horizontal, gutter)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if !paneOwnsBackground && isWide && gutter > 0 { WorkspacePaneSurface(palette.grouped) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
    }
}

extension View {
    func widePageRail(_ rail: WidePageRail, paneOwnsBackground: Bool = false) -> some View {
        modifier(WidePageRailModifier(rail: rail, paneOwnsBackground: paneOwnsBackground))
    }
}
