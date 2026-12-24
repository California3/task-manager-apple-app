import Foundation
import Observation

/// Per-note refresh identity. A reconnect/folder change reconciles the current
/// note; individual note events do not invalidate another open document.
struct NotebookRefreshStamp: Hashable {
    let global: UUID
    let specific: UUID?
}

@MainActor
@Observable
final class NotebookLiveSync {
    enum Status: Equatable {
        case connecting, live, retrying, directRequired
    }
    private(set) var status: Status = .connecting
    private(set) var indexRevision = UUID()
    private var globalRevision = UUID()
    private var noteRevisions: [String: UUID] = [:]
    private var assetRevisions: [String: UUID] = [:]

    @ObservationIgnored private var leases: Set<UUID> = []
    @ObservationIgnored private var driver: Task<Void, Never>?
    @ObservationIgnored private var lifetime = UUID()
    @ObservationIgnored private var pendingAll = false
    @ObservationIgnored private var pendingNotes: [String: Bool] = [:]
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    func revision(for id: String) -> NotebookRefreshStamp {
        .init(global: globalRevision, specific: noteRevisions[id])
    }

    func assetRevision(for id: String) -> NotebookRefreshStamp {
        .init(global: globalRevision, specific: assetRevisions[id])
    }

    /// Both the library and its independent editor may be visible/active in
    /// SwiftUI at once. A lease keeps one stream alive until the last consumer
    /// disappears; foreground task cancellation closes the transport.
    func observe(api: TaskManagerAPI) async {
        let lease = UUID()
        leases.insert(lease)
        if driver == nil {
            let generation = UUID()
            lifetime = generation
            driver = Task { [weak self] in await self?.run(api: api, generation: generation) }
        }
        defer {
            leases.remove(lease)
            if leases.isEmpty {
                lifetime = UUID()
                driver?.cancel(); driver = nil
                flushTask?.cancel(); flushTask = nil
                pendingAll = false; pendingNotes.removeAll()
                status = .connecting
            }
        }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(3600)) } catch { break }
        }
    }

    private func valid(_ generation: UUID) -> Bool { !Task.isCancelled && lifetime == generation && !leases.isEmpty }

    private func enqueue(_ event: NotebookRemoteEvent?, generation: UUID) {
        guard valid(generation) else { return }
        if let event {
            switch event {
            case .folder: pendingAll = true
            case .note(let id, let op, _):
                // Metadata-only move/asset operations still need a snapshot.
                pendingNotes[id] = pendingNotes[id] == true || op == "asset"
                if pendingNotes.count > 256 { pendingNotes.removeAll(); pendingAll = true }
            }
        } else { pendingAll = true }
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self, self.valid(generation) else { return }
            self.flushTask = nil
            self.indexRevision = UUID()
            if self.pendingAll { self.globalRevision = UUID() }
            for (id, asset) in self.pendingNotes {
                self.noteRevisions[id] = UUID()
                if asset { self.assetRevisions[id] = UUID() }
            }
            if self.noteRevisions.count > 256 || self.assetRevisions.count > 256 {
                self.noteRevisions.removeAll(); self.assetRevisions.removeAll()
                self.globalRevision = UUID()
            }
            self.pendingAll = false; self.pendingNotes.removeAll()
        }
    }

    private func run(api: TaskManagerAPI, generation: UUID) async {
        #if canImport(Darwin)
        var retry: Double = 2
        while valid(generation) {
            let route = await api.currentRouteMode()
            guard valid(generation) else { return }
            guard route == "connected" else {
                // Notebook streaming and record operations are direct-only.
                // Do not manufacture a stream or queue repeated Bridge reads.
                status = .directRequired
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                continue
            }
            status = .connecting
            var opened: Date?
            var minimumRetry: Double = 2
            do {
                let lines = try await api.notebookEventLines()
                guard valid(generation) else { return }
                status = .live
                opened = Date()
                // SSE has no replay cursor. Reconcile after EVERY handshake.
                enqueue(nil, generation: generation)
                var decoder = NotebookEventDecoder()
                for try await line in lines {
                    guard valid(generation) else { return }
                    guard await api.currentRouteMode() == "connected" else { break }
                    guard valid(generation) else { return }
                    if let event = decoder.consume(line) {
                        enqueue(event, generation: generation)
                    }
                }
            } catch TaskManagerAPI.Failure.http(let code) where code == 404 || code == 405 {
                // Older plugins without the feed still get bounded direct
                // snapshot reconciliation, not a permanent blacklist.
                minimumRetry = 15
            } catch { /* bounded reconnect below */ }
            guard valid(generation) else { return }
            let connected = await api.currentRouteMode() == "connected"
            guard valid(generation) else { return }
            if connected {
                status = .retrying
                // While the feed is unavailable, a direct GET reconciles
                // missed events at the same backoff cadence.
                enqueue(nil, generation: generation)
            } else { status = .directRequired }
            if let opened, Date().timeIntervalSince(opened) > 10 { retry = 2 }
            let delay = connected ? max(retry, minimumRetry) : 15
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            retry = min(max(retry * 2, minimumRetry), 60)
        }
        #else
        status = .directRequired
        #endif
    }
}
