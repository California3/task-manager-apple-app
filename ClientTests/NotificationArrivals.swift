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
        let base = URL(string: "https://saved.example/api/proxy/executor/7729/")!
        func target(_ link: String?, event: String = "session_done") -> WorkspaceNotificationDestination? {
            var notice = item(1, 0)
            notice = .init(id: notice.id, ts: notice.ts, event: event, heading: notice.heading,
                           body: nil, bark: 0, webhook: 0, link: link)
            return notice.destination(base: base)
        }
        precondition(target(nil) == nil && target("") == nil)
        precondition(target("https://old-web-origin.example/#tab=claudes&claude=session-17") == .session("session-17", event: nil))
        precondition(target("#tab=claudes&claude=session%2B17&event=message%201") == .session("session+17", event: "message 1"))
        precondition(target("#tab=tasks&task=task-1") == .task("task-1"))
        precondition(target("#tab=wiki&page=page-1") == .wiki("page-1"))
        precondition(target("javascript:alert(1)") == nil && target("//other.example/") == nil)
        precondition(target("https://user:password@other.example/") == nil)
        precondition(target("https://other.example/#tab=claudes&claude=foreign", event: "webhook") == .web(URL(string: "https://other.example/#tab=claudes&claude=foreign")!))
        precondition(target("#tab=claudes&claude=first&claude=second") == .web(URL(string: "#tab=claudes&claude=first&claude=second", relativeTo: base)!.absoluteURL))
        precondition(target("#tab=claudes&claude=%2F") == .web(URL(string: "#tab=claudes&claude=%2F", relativeTo: base)!.absoluteURL))
        // Loopback aliases are recognized regardless of event name.
        precondition(target("http://127.0.0.1:7729/#tab=claudes&claude=paused", event: "webhook") == .session("paused", event: nil))
        precondition(target("127.0.0.1:7729/#tab=tasks&task=job-1", event: "webhook") == .task("job-1"))
        precondition(target("http://localhost:7729/#tab=wiki&page=docs") == .wiki("docs"))
        precondition(target("http://[::1]:7729/#tab=claudes&claude=abc", event: "webhook") == .session("abc", event: nil))
        let original = "http://127.0.0.1:7729/plugins/notebook/view?ref=a%2Bb#part%201"
        let mapped = URL(string: base.absoluteString + "plugins/notebook/view?ref=a%2Bb#part%201")!
        precondition(target(original) == .web(mapped))
        precondition(WorkspaceServerLink.resolve(original, base: URL(string:"https://saved.example/api/proxy/executor/7729")!) == mapped)
        precondition(WorkspaceServerLink.resolve(original, base: URL(string:"http://10.0.0.1:7729")!)?.absoluteString == "http://10.0.0.1:7729/plugins/notebook/view?ref=a%2Bb#part%201")
        let localMount = URL(string:"http://127.0.0.1:7729/nested")!
        let mappedLocal = WorkspaceServerLink.resolve(original, base: localMount)!
        precondition(WorkspaceServerLink.resolve(mappedLocal.absoluteString, base: localMount) == mappedLocal)
        for unchanged in ["http://127.0.0.1:8080/", "http://localhost.example:7729/", "https://example.org:7729/"] {
            precondition(WorkspaceServerLink.resolve(unchanged, base: base)?.absoluteString == unchanged)
        }
        precondition(target("http://127.0.0.1:7729/%2e%2e/admin") == nil)
        precondition(target("http://127.0.0.1:7729/foo%2fbar") == nil)
        precondition(target("http://127.0.0.1:7729@host.invalid/") == nil)
        precondition(target("http://127.0.0.1:7729/%252e%252e") == nil)
        let wire = Data(#"{"id":12,"ts":10000,"event":"claude-awaiting-user","heading":"Waiting","link":"https://old-web-origin.example/#tab=claudes&claude=abc"}"#.utf8)
        let decoded = try! JSONDecoder().decode(WorkspaceNotification.self, from: wire)
        precondition(decoded.destination(base: base) == .session("abc", event: nil))
        print("Notification links: webhook parity, alias, mount, exact entities and unsafe inputs passed")
        print("Notification arrivals: foreground baseline, new event order/dedup, stale cache and resume checks passed")
    }
}
