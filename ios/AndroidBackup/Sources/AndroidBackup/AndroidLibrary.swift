import CSQLite
import Foundation

public struct AndroidLibrary {
    public struct Feed {
        public let id: Int64
        public let url: String
        public let title: String
        public let customTitle: String?
        public let image: String?
        public let link: String?
        public let description: String?
        public let tags: [String]
        public let author: String?
        public let language: String?
    }

    public struct Chapter {
        public let title: String
        public let startSeconds: Double
        public let link: String?
        public let image: String?
    }

    public struct Item {
        public let id: Int64
        public let feedID: Int64
        public let identifier: String
        public let title: String
        public let link: String?
        public let description: String?
        public let published: Int64?
        public let mediaURL: String?
        public let mimeType: String?
        public let size: Int64
        public let duration: Double
        public let position: Double
        public let played: Bool
        public let dismissedFromInbox: Bool
        public let lastPlayed: Int64?
        public let listenedMediaSeconds: Double
        public let image: String?
        public let chapterURL: String?
        public let transcriptURL: String?
        public let transcriptType: String?
        public let chapters: [Chapter]
    }

    public let feeds: [Feed]
    public let items: [Item]
    public let queue: [Int64]
    public let favorites: Set<Int64>
    public let skippedFeeds: Int

    public enum ReadError: Error { case unreadable, unsupported, noSubscriptions }

    public init(contentsOf url: URL) throws {
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(handle) }
        guard status == SQLITE_OK, let db = handle else { throw ReadError.unreadable }
        guard sqlite3_exec(db, "PRAGMA trusted_schema = OFF; BEGIN", nil, nil, nil) == SQLITE_OK else {
            throw ReadError.unreadable
        }
        let feedColumns = try Self.columns("Feeds", db: db)
        let itemColumns = try Self.columns("FeedItems", db: db)
        let mediaColumns = try Self.columns("FeedMedia", db: db)
        guard Set(["id", "download_url", "title"]).isSubset(of: feedColumns),
              Set(["id", "feed", "title", "read"]).isSubset(of: itemColumns),
              Set(["feeditem", "download_url", "duration", "position"]).isSubset(of: mediaColumns)
        else { throw ReadError.unsupported }

        func optional(_ names: [String], in columns: Set<String>, prefix: String) -> String {
            names.map { columns.contains($0.lowercased()) ? "\(prefix).\"\($0)\"" : "NULL" }.joined(separator: ", ")
        }
        let metadata = optional(["custom_title", "image_url", "link", "description", "tags", "author", "language"], in: feedColumns, prefix: "f")
        let subscribed = feedColumns.contains("state") ? "WHERE IFNULL(f.state, 0) = 0" : ""
        var subscriptions: [Feed] = []
        var skipped = 0
        try Self.rows("SELECT id, download_url, title, \(metadata) FROM Feeds f \(subscribed) ORDER BY id", db: db) { row in
            guard let url = row.webURL(1) else { skipped += 1; return }
            let tags = (row.text(7) ?? "").split(separator: "\u{1e}").map(String.init).filter { $0 != "#root" && $0 != "#untagged" }
            subscriptions.append(Feed(id: row.int(0), url: url, title: row.text(2) ?? url, customTitle: row.text(3),
                                      image: row.webURL(4), link: row.webURL(5), description: row.text(6), tags: tags,
                                      author: row.text(8), language: row.text(9)))
        }
        guard !subscriptions.isEmpty else { throw ReadError.noSubscriptions }
        let included = Set(subscriptions.map(\.id))
        let itemMetadata = optional(["item_identifier", "link", "description", "pubDate"], in: itemColumns, prefix: "i")
        let mediaMetadata = optional(["mime_type", "filesize", "playback_completion_date", "played_duration"], in: mediaColumns, prefix: "m")
        let additional = optional(["image_url", "podcastindex_chapter_url", "podcastindex_transcript_url", "podcastindex_transcript_type"],
                                  in: itemColumns, prefix: "i")
        var chapters: [Int64: [Chapter]] = [:]
        let chapterColumns = try Self.columns("SimpleChapters", db: db)
        if Set(["feeditem", "title", "start"]).isSubset(of: chapterColumns) {
            let links = optional(["link", "image_url"], in: chapterColumns, prefix: "c")
            try Self.rows("SELECT feeditem, title, start, \(links) FROM SimpleChapters c ORDER BY feeditem, start", db: db) { row in
                chapters[row.int(0), default: []].append(Chapter(title: row.text(1) ?? "", startSeconds: row.seconds(2),
                                                                 link: row.webURL(3), image: row.webURL(4)))
            }
        }
        var episodes: [Item] = []
        let query = """
            SELECT i.id, i.feed, i.title, i.read, \(itemMetadata), m.download_url, m.duration, m.position, \(mediaMetadata), \(additional)
            FROM FeedItems i LEFT JOIN FeedMedia m ON m.feeditem = i.id ORDER BY i.feed, i.id DESC
            """
        try Self.rows(query, db: db) { row in
            let feed = row.int(1)
            guard included.contains(feed) else { return }
            let link = row.webURL(5)
            let media = row.webURL(8)
            let id = row.text(4).map { Self.stripUserInfo($0) } ?? link ?? media ?? "android-item:\(feed):\(row.int(0))"
            episodes.append(Item(id: row.int(0), feedID: feed, identifier: id, title: row.text(2) ?? id, link: link,
                                 description: row.text(6), published: row.positive(7), mediaURL: media, mimeType: row.text(11),
                                 size: max(0, row.int(12)), duration: row.seconds(9), position: row.seconds(10),
                                 played: row.int(3) == 1, dismissedFromInbox: row.int(3) == 0, lastPlayed: row.positive(13), listenedMediaSeconds: row.seconds(14),
                                 image: row.webURL(15), chapterURL: row.webURL(16), transcriptURL: row.webURL(17),
                                 transcriptType: row.text(18), chapters: chapters.removeValue(forKey: row.int(0)) ?? []))
        }
        func references(_ table: String) throws -> [Int64] {
            var ids: [Int64] = []
            let columns = try Self.columns(table, db: db)
            if columns.isEmpty { return ids }
            guard Set(["id", "feeditem"]).isSubset(of: columns) else { throw ReadError.unsupported }
            try Self.rows("SELECT feeditem FROM \(table) ORDER BY id", db: db) { ids.append($0.int(0)) }
            return ids
        }
        feeds = subscriptions
        items = episodes
        queue = try references("Queue")
        favorites = Set(try references("Favorites"))
        skippedFeeds = skipped
    }

    private struct Row {
        let statement: OpaquePointer
        func text(_ index: Int32) -> String? {
            guard let value = sqlite3_column_text(statement, index) else { return nil }
            let text = String(cString: value).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        func int(_ index: Int32) -> Int64 { sqlite3_column_int64(statement, index) }
        func positive(_ index: Int32) -> Int64? { int(index) > 0 ? int(index) : nil }
        func seconds(_ index: Int32) -> Double { Double(max(0, int(index))) / 1000 }
        func webURL(_ index: Int32) -> String? {
            guard let value = text(index), let url = URLComponents(string: value),
                  ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else { return nil }
            return AndroidLibrary.stripUserInfo(value)
        }
    }

    private static func stripUserInfo(_ value: String) -> String {
        guard var url = URLComponents(string: value), url.user != nil || url.password != nil else { return value }
        url.user = nil
        url.password = nil
        return url.string ?? ""
    }

    private static func columns(_ table: String, db: OpaquePointer) throws -> Set<String> {
        var names = Set<String>()
        try rows("PRAGMA table_info(\(table))", db: db) { row in
            if let name = row.text(1) { names.insert(name.lowercased()) }
        }
        return names
    }

    private static func rows(_ sql: String, db: OpaquePointer, read: (Row) -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ReadError.unsupported
        }
        defer { sqlite3_finalize(statement) }
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            read(Row(statement: statement))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw ReadError.unreadable }
    }
}
