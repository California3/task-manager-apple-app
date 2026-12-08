import Foundation
import Observation

@MainActor @Observable
final class SessionPins {
    private(set) var items: [ChatPin] = [] {
        didSet { ids = Set(items.map(\.id)) }
    }
    private(set) var ids: Set<String> = []
    private(set) var pending: Set<String> = []
    private(set) var loaded = false
    private(set) var error: String?
    private var revision = UUID()

    func reload(_ api: TaskManagerAPI, session: String) async {
        let request = UUID()
        revision = request
        do {
            let result = try await api.pins(session)
            guard !Task.isCancelled, revision == request else { return }
            items = result
            loaded = true
            error = nil
        } catch {
            guard !Task.isCancelled, revision == request else { return }
            self.error = error.localizedDescription
        }
    }

    func save(_ event: ChatEvent, api: TaskManagerAPI, session: String) async {
        guard let id = event.uuid, loaded, !ids.contains(id), pending.insert(id).inserted else { return }
        defer { pending.remove(id) }
        do {
            try await api.pin(event, in: session)
            revision = UUID()
            items.removeAll { $0.id == id }
            items.insert(ChatPin(uuid: id, preview: String(event.text.prefix(400)), text: event.text), at: 0)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func remove(_ id: String, api: TaskManagerAPI, session: String) async {
        guard ids.contains(id), pending.insert(id).inserted else { return }
        defer { pending.remove(id) }
        do {
            try await api.unpin(id, in: session)
            revision = UUID()
            items.removeAll { $0.id == id }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
