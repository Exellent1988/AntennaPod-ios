import Foundation

enum WatchLibrarySection: String, Codable, Hashable {
    case queue, downloads, episodes, subscriptions, feed
}

enum WatchLibraryRequest: Codable {
    case list(WatchLibrarySection, feed: UUID?, offset: Int)
    case play(WatchLibrarySection, feed: UUID?, episode: String)
}

struct WatchLibraryRow: Codable, Hashable, Identifiable {
    let feed: UUID?
    let episode: String?
    let title: String
    let subtitle: String?
    var id: String { "\(feed?.uuidString ?? "")|\(episode ?? "")" }
}

enum WatchLibraryReply: Codable {
    case page([WatchLibraryRow], next: Int?)
    case started
    case unavailable

    static func page(from rows: [WatchLibraryRow], offset: Int) -> Self {
        guard offset >= 0, offset < rows.count else { return .page([], next: nil) }
        let page = Array(rows.dropFirst(offset).prefix(15))
        let end = offset + page.count
        return .page(page, next: end < rows.count ? end : nil)
    }
}
