import SwiftUI
import WatchConnectivity

struct WatchLibraryView: View {
    let section: WatchLibrarySection
    let feed: UUID?
    let title: String
    @State private var rows: [WatchLibraryRow] = []
    @State private var next: Int?
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        List {
            ForEach(rows) { row in
                if let episode = row.episode {
                    Button { Task { await play(episode, feed: row.feed) } } label: { label(row) }
                } else if let id = row.feed {
                    NavigationLink { WatchLibraryView(section: .feed, feed: id, title: row.title) } label: { label(row) }
                }
            }
            if let next { Button("More episodes or podcasts") { Task { await load(offset: next) } } }
            if busy { ProgressView() }
            if let message { Text(message).font(.footnote) }
            if !busy { Button("Refresh") { Task { await load(offset: 0) } } }
        }
        .disabled(busy)
        .navigationTitle(title)
        .task { await load(offset: 0) }
    }

    private func label(_ row: WatchLibraryRow) -> some View {
        VStack(alignment: .leading) {
            Text(row.title)
            if let subtitle = row.subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func load(offset: Int) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let reply = await send(.list(section, feed: feed, offset: offset))
        guard case .page(let items, let more) = reply else {
            message = String(localized: "Open AntennaPod on the paired iPhone and try again.")
            return
        }
        if offset == 0 { rows.removeAll() }
        var seen = Set(rows.map(\.id))
        rows += items.filter { seen.insert($0.id).inserted }
        next = more
        message = rows.isEmpty ? String(localized: "No items") : nil
    }

    private func play(_ id: String, feed: UUID?) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        if case .started = await send(.play(section, feed: feed, episode: id)) {
            message = String(localized: "Playing on iPhone")
        } else {
            message = String(localized: "Could not start this episode on iPhone.")
        }
    }

    private func send(_ request: WatchLibraryRequest) async -> WatchLibraryReply {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isReachable, let data = try? JSONEncoder().encode(request) else { return .unavailable }
        return await withCheckedContinuation { continuation in
            WCSession.default.sendMessageData(data) { reply in
                continuation.resume(returning: (try? JSONDecoder().decode(WatchLibraryReply.self, from: reply)) ?? .unavailable)
            } errorHandler: { _ in
                continuation.resume(returning: .unavailable)
            }
        }
    }
}

struct WatchLibraryMenu: View {
    var body: some View {
        List {
            link(.queue, String(localized: "Queue"), "list.bullet")
            link(.downloads, String(localized: "Downloads"), "arrow.down.circle")
            link(.episodes, String(localized: "Episodes"), "rectangle.stack")
            link(.subscriptions, String(localized: "Subscriptions"), "square.stack")
        }
        .navigationTitle("Browse iPhone")
    }

    private func link(_ section: WatchLibrarySection, _ title: String, _ symbol: String) -> some View {
        NavigationLink {
            WatchLibraryView(section: section, feed: nil, title: title)
        } label: {
            Label(title, systemImage: symbol)
        }
    }
}
