import SwiftUI

struct PinnedMessagesView: View {
    let pins: SessionPins
    let api: TaskManagerAPI
    let session: String
    let reveal: (String) -> Void

    var body: some View {
        List {
            if let error = pins.error {
                Text(error)
                Button("Retry") { Task { await pins.reload(api, session: session) } }
            } else if !pins.loaded {
                ProgressView("Loading pinned messages")
            } else if pins.items.isEmpty {
                ContentUnavailableView("No pinned messages", systemImage: "pin",
                                       description: Text("Touch and hold a chat message to pin it here."))
            }
            ForEach(pins.items) { pin in
                VStack(alignment: .leading, spacing: 8) {
                    ChatMarkdown(source: ChatArtifactReference.plainDisplay(pin.text.isEmpty ? pin.preview : pin.text)).equatable()
                    Button("Show in conversation", systemImage: "text.bubble") { reveal(pin.id) }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("reveal-pin-" + pin.id)
                }
                .swipeActions {
                    Button("Unpin", systemImage: "pin.slash") {
                        Task { await pins.remove(pin.id, api: api, session: session) }
                    }.disabled(pins.pending.contains(pin.id))
                }
                .contextMenu {
                    Button("Unpin message", systemImage: "pin.slash") {
                        Task { await pins.remove(pin.id, api: api, session: session) }
                    }.disabled(pins.pending.contains(pin.id))
                }
            }
        }
        .navigationTitle("Pinned messages")
        .task { await pins.reload(api, session: session) }
        .refreshable { await pins.reload(api, session: session) }
    }
}
