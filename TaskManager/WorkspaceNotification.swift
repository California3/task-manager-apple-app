import Foundation

struct WorkspaceNotification: Decodable, Identifiable, Hashable {
    let id: Int
    let ts: Double
    let event: String
    let heading: String
    let body: String?
    let bark: Int?
    let webhook: Int?

    var date: Date { Date(timeIntervalSince1970: ts) }
    var title: String { heading.isEmpty ? "Untitled notification" : heading }
    var kind: String { event.replacingOccurrences(of: "_", with: " ").capitalized }
}

/// Tracks only notifications arriving during a foreground observation period.
/// The first successful snapshot is a silent baseline, even if it contains
/// unread historical rows. ID dedup also handles cache replays and reorderings.
struct WorkspaceNotificationArrivals {
    private var observed = false
    private var seen: [Int: Double] = [:]
    private var newest: Double?
    private let startedAt: Double

    init(startedAt: Date = Date()) {
        self.startedAt = startedAt.timeIntervalSince1970
    }

    mutating func receive(_ snapshot: [WorkspaceNotification], now: Date = Date()) -> [WorkspaceNotification] {
        let rows = snapshot.filter { $0.ts.isFinite && $0.ts > 0 }
            .sorted { ($0.ts, $0.id) < ($1.ts, $1.id) }
        // A delayed Bridge snapshot, dropped response, or out-of-order poll
        // must not resurrect stale rows. A short grace also tolerates small
        // clock differences and ordinary asynchronous Bridge publication.
        let cutoff = max(startedAt - 30, now.timeIntervalSince1970 - 180, (newest ?? 0) - 10)
        var fresh: [WorkspaceNotification] = []
        for item in rows {
            if observed, seen[item.id] == nil, item.ts >= cutoff {
                fresh.append(item)
            }
            if seen[item.id] == nil { seen[item.id] = item.ts }
            newest = max(newest ?? item.ts, item.ts)
        }
        observed = true
        // Keep a bounded, recent receipt ledger. Older removed entries are
        // also excluded by the freshness boundary.
        if seen.count > 8_192 {
            seen = Dictionary(uniqueKeysWithValues: seen.sorted { $0.value > $1.value }
                .prefix(8_192).map { ($0.key, $0.value) })
        }
        return fresh
    }
}
