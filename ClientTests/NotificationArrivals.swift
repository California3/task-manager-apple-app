import Foundation

@main struct NotificationArrivalsCheck {
    static func main() {
        let now = Date(timeIntervalSince1970: 10_000)
        func item(_ id: Int, _ seconds: Double) -> WorkspaceNotification {
            .init(id: id, ts: now.timeIntervalSince1970 + seconds, event: "probe",
                  heading: "Fixture", body: nil, bark: 0, webhook: 0)
        }
        var arrivals = WorkspaceNotificationArrivals(startedAt: now)
        precondition(arrivals.receive([item(2, -10), item(1, -600)], now: now).isEmpty)
        let new = arrivals.receive([item(4, 4), item(3, 3), item(2, -10)], now: now.addingTimeInterval(5))
        precondition(new.map(\.id) == [3, 4], "new events are chronological")
        precondition(arrivals.receive([item(2, -10), item(4, 4), item(3, 3)], now: now.addingTimeInterval(6)).isEmpty)
        precondition(arrivals.receive([item(0, -601), item(1, -600)], now: now.addingTimeInterval(7)).isEmpty)
        precondition(arrivals.receive([item(5, 6), item(5, 6)], now: now.addingTimeInterval(8)).map(\.id) == [5])
        precondition(arrivals.receive([item(7, 8), item(6, 7)], now: now.addingTimeInterval(9)).map(\.id) == [6, 7])
        // A new foreground session silently baselines the previously known log.
        var resumed = WorkspaceNotificationArrivals(startedAt: now.addingTimeInterval(12))
        precondition(resumed.receive([item(7, 8), item(6, 7)], now: now.addingTimeInterval(12)).isEmpty)
        precondition(resumed.receive([item(8, -300), item(7, 8)], now: now.addingTimeInterval(13)).isEmpty)
        precondition(resumed.receive([item(9, 15)], now: now.addingTimeInterval(16)).map(\.id) == [9])
        var empty = WorkspaceNotificationArrivals(startedAt: now)
        precondition(empty.receive([], now: now).isEmpty)
        precondition(empty.receive([item(1, -1000), item(2, 2)], now: now.addingTimeInterval(3)).map(\.id) == [2])
        print("Notification arrivals: foreground baseline, new event order/dedup, stale cache and resume checks passed")
    }
}
