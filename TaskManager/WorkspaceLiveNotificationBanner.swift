import SwiftUI
import UIKit

/// The workspace's one authenticated, foreground-only notification observer.
/// Reuse the same read as the Notifications directory and Bridge warm snapshot.
struct WorkspaceLiveNotificationBanner: ViewModifier {
    let api: TaskManagerAPI
    let enabled: Bool
    let open: (WorkspaceNotification) -> Void

    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var queue: [WorkspaceNotification] = []

    private struct PollIdentity: Equatable {
        let active: Bool
        let address: URL
        let cacheID: UUID?
        let deferred: Bool
    }

    private var active: Bool { enabled && phase == .active }
    private var identity: PollIdentity {
        .init(active: active, address: api.baseURL, cacheID: api.bridgeCacheID,
              deferred: api.hasDeferredNormalRoute)
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if active, let item = queue.first {
                    WorkspaceNotificationBannerCard(item: item, hasDestination: item.destination(base: api.baseURL) != nil, open: {
                        dismiss(item.id)
                        open(item)
                    }, dismiss: { dismiss(item.id) })
                    .frame(maxWidth: 460)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .zIndex(1)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: queue.first?.id)
            .task(id: identity) {
                queue = []
                guard active else { return }
                var arrivals = WorkspaceNotificationArrivals()
                while !Task.isCancelled {
                    var delay = 5.0
                    do {
                        let history = try await api.notificationHistory()
                        try Task.checkCancellation()
                        let fresh = arrivals.receive(history)
                        // A burst is delivered serially, newest eight total.
                        // Avoid an unbounded banner backlog from a busy server.
                        if !fresh.isEmpty {
                            queue = Array((queue + fresh).suffix(8))
                        }
                    } catch {
                        guard !Task.isCancelled else { return }
                        delay = 15
                    }
                    let mode = await api.presentationRouteMode()
                    if mode == "bridged" || mode == "cached" || mode == "unavailable" {
                        delay = max(delay, 24)
                    }
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                }
            }
            .task(id: queue.first?.id) {
                guard let first = queue.first else { return }
                do { try await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning ? 10 : 6)) }
                catch { return }
                dismiss(first.id)
            }
    }

    private func dismiss(_ id: Int) {
        guard queue.first?.id == id else { return }
        queue.removeFirst()
    }
}

private struct WorkspaceNotificationBannerCard: View {
    let item: WorkspaceNotification
    let hasDestination: Bool
    let open: () -> Void
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        styled
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("workspace-notification-banner")
    }

    @ViewBuilder private var styled: some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            controls.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24))
        } else {
            controls.background(Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 24))
                .overlay {
                    RoundedRectangle(cornerRadius: 24)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.13), radius: 10, y: 3)
        }
    }

    private var controls: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: open) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "bell.badge.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .systemOrange))
                        .frame(width: 36, height: 36)
                        .background(Color(uiColor: .systemOrange).opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(item.kind.isEmpty ? "Notification" : item.kind)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(item.date, style: .time).lineLimit(1).monospacedDigit()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        Text(verbatim: item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        if let body = item.body, !body.isEmpty {
                            Text(verbatim: body)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        if hasDestination {
                            Label("Open", systemImage: "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(hasDestination ? "Open the linked item" : "Open notification details")
            .accessibilityIdentifier("workspace-notification-open")

            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss notification")
            .accessibilityIdentifier("workspace-notification-dismiss")
        }
        .padding(.leading, 13)
        .padding(.trailing, 4)
        .padding(.vertical, 10)
    }
}
