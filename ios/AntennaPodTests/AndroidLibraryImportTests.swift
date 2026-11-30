import AndroidBackup
import SQLite3
import XCTest
@testable import AntennaPod

@MainActor
final class AndroidLibraryImportTests: XCTestCase {
    func testImportMergesExistingProgressAndIsRepeatable() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &database), SQLITE_OK)
        let sql = """
            CREATE TABLE Feeds(id INTEGER PRIMARY KEY, title TEXT, download_url TEXT);
            CREATE TABLE FeedItems(id INTEGER PRIMARY KEY, feed INTEGER, title TEXT, read INTEGER, item_identifier TEXT);
            CREATE TABLE FeedMedia(feeditem INTEGER, position INTEGER, duration INTEGER, download_url TEXT);
            CREATE TABLE Favorites(id INTEGER PRIMARY KEY, feeditem INTEGER);
            CREATE TABLE Queue(id INTEGER PRIMARY KEY, feeditem INTEGER);
            INSERT INTO Feeds VALUES (1,'One','http://one.example/feed'),(2,'Two','https://two.example/feed');
            INSERT INTO FeedItems VALUES (1,1,'Local','0','old-id'),(2,2,'New',1,'new-id'),
              (3,1,'Twin A',1,'shared'),(4,2,'Twin B',0,'shared'),
              (5,2,'Trailer A',0,'a'),(6,2,'Trailer B',0,'b');
            INSERT INTO FeedMedia VALUES (1,12000,50000,'https://cdn.example/local'),
              (2,22200,70200,'https://cdn.example/new'),
              (5,0,5000,'https://cdn.example/intro'),(6,0,5000,'https://cdn.example/intro');
            INSERT INTO Queue VALUES (3,1),(2,2),(4,3);
            INSERT INTO Favorites VALUES (0,2);
            """
        let result = sqlite3_exec(database, sql, nil, nil, nil)
        sqlite3_close(database)
        XCTAssertEqual(result, SQLITE_OK)
        let source = try AndroidLibrary(contentsOf: url)
        let store = PodcastStore()
        let saved = (store.feeds, store.queue, store.playbackStates, store.favoriteAtById, store.feedSettingsById, store.tagsByFeedId, store.archivedAtById)
        defer {
            (store.feeds, store.queue, store.playbackStates, store.favoriteAtById, store.feedSettingsById, store.tagsByFeedId, store.archivedAtById) = saved
            PodcastPersistence.flushPendingWrites()
        }
        let local = PodcastEpisode(id: "local", title: "Local title", downloadUrl: "https://cdn.example/local")
        let feed = PodcastFeed(id: UUID(), title: "One", feedUrl: "https://one.example/feed/", episodes: [local])
        store.feeds = [feed]
        store.playbackStates = ["local": EpisodePlaybackState(positionSeconds: 30, durationSeconds: 50, isPlayed: false, updatedAtEpochMs: 100, lastPlayedAtEpochMs: 100)]
        store.queue = []
        store.favoriteAtById = [:]
        store.archivedAtById = [:]
        let first = try store.importAndroidLibrary(source)
        XCTAssertEqual(first.feeds, 1)
        XCTAssertEqual(first.episodes, 5)
        XCTAssertEqual(first.ambiguous, 1)
        XCTAssertEqual(store.feeds.first?.id, feed.id)
        XCTAssertEqual(store.playbackStates["local"]?.positionSeconds, 30)
        XCTAssertEqual(store.playbackStates["new-id"]?.positionSeconds, 22.2)
        XCTAssertNil(store.playbackStates["shared"])
        XCTAssertTrue(store.isPlayed("new-id"))
        XCTAssertEqual(store.playbackStates["new-id"]?.belongsInHistory, false)
        XCTAssertTrue(store.isArchived("a"))
        XCTAssertFalse(store.isArchived("local"))
        XCTAssertNotNil(store.favoriteAtById["new-id"])
        XCTAssertEqual(store.queue.map(\.id), ["new-id", "local"])
        let again = try store.importAndroidLibrary(source)
        XCTAssertEqual(again.feeds, 0)
        XCTAssertEqual(again.episodes, 0)
        XCTAssertEqual(PodcastPersistence.loadQueue().map(\.id), ["new-id", "local"])
        XCTAssertEqual(PodcastPersistence.loadPlaybackStates(), store.playbackStates)
    }
}
