import AndroidBackup
import CSQLite
import XCTest

final class AndroidLibraryTests: XCTestCase {
    private func read(_ schema: String) throws -> AndroidLibrary {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let result = sqlite3_exec(db, schema, nil, nil, nil)
        let message = String(cString: sqlite3_errmsg(db))
        sqlite3_close(db)
        XCTAssertEqual(result, SQLITE_OK, message)
        let bytes = try Data(contentsOf: url)
        defer { XCTAssertEqual(try? Data(contentsOf: url), bytes) }
        return try AndroidLibrary(contentsOf: url)
    }

    private let basic = """
        CREATE TABLE Feeds (id INTEGER PRIMARY KEY, title TEXT, download_url TEXT);
        CREATE TABLE FeedItems (id INTEGER PRIMARY KEY, feed INTEGER, title TEXT, read INTEGER);
        CREATE TABLE FeedMedia (id INTEGER PRIMARY KEY, feeditem INTEGER, download_url TEXT, duration INTEGER, position INTEGER);
        """

    func testOlderDatabaseWithoutOptionalColumns() throws {
        let lib = try read(basic + """
            INSERT INTO Feeds VALUES (5, 'title', 'https://example.com/feed');
            INSERT INTO FeedItems VALUES (1, 5, 'Episode', -1);
            INSERT INTO FeedMedia VALUES (13, 1, 'https://example.com/sample.mp3', 101001, 12345);
            """)
        let ep = try XCTUnwrap(lib.items.first)
        XCTAssertEqual(ep.duration, 101.001)
        XCTAssertEqual(ep.position, 12.345)
        XCTAssertEqual(ep.identifier, "https://example.com/sample.mp3")
        XCTAssertFalse(ep.played)
        XCTAssertNil(ep.lastPlayed)
        XCTAssertEqual(lib.queue, [])
    }

    func testSubscribedLibraryAndOrderedReferences() throws {
        let lib = try read(basic + """
            ALTER TABLE Feeds ADD state INTEGER DEFAULT 0;
            ALTER TABLE Feeds ADD tags TEXT;
            ALTER TABLE Feeds ADD custom_title TEXT;
            ALTER TABLE FeedItems ADD item_identifier TEXT;
            ALTER TABLE FeedMedia ADD playback_completion_date INTEGER;
            ALTER TABLE FeedMedia ADD played_duration INTEGER;
            INSERT INTO Feeds VALUES (12, 'Podcast', 'https://user:pw@example.com/Feed?A=b', 0, 'Science' || char(30) || '#root', 'My Podcast');
            INSERT INTO Feeds VALUES (13, 'Folder', 'content://folder', 0, NULL, NULL);
            INSERT INTO Feeds VALUES (14, 'Preview', 'https://other.example/feed', 1, NULL, NULL);
            INSERT INTO FeedItems VALUES (1,12,'First',1,'guid-1'),(4,12,'Second',0,'guid-2'),(6,13,'Local',0,NULL),(7,14,'Preview',1,NULL);
            INSERT INTO FeedMedia VALUES (22,1,'https://u:pw@example.com/one.mp3',60000,5000,4321000,2500);
            CREATE TABLE SimpleChapters (feeditem INTEGER, start INTEGER, title TEXT, link TEXT);
            INSERT INTO SimpleChapters VALUES (1, 35250, 'Second', NULL), (1, 0, 'First', NULL);
            CREATE TABLE Queue (id INTEGER PRIMARY KEY, feeditem INTEGER, feed INTEGER);
            INSERT INTO Queue VALUES (7,1,12),(2,4,12);
            CREATE TABLE Favorites (id INTEGER PRIMARY KEY, feeditem INTEGER, feed INTEGER);
            INSERT INTO Favorites VALUES (3,1,12);
            """)
        let feed = try XCTUnwrap(lib.feeds.first)
        XCTAssertEqual(lib.feeds.count, 1)
        XCTAssertEqual(lib.skippedFeeds, 1)
        XCTAssertEqual(feed.url, "https://example.com/Feed?A=b")
        XCTAssertEqual(feed.customTitle, "My Podcast")
        XCTAssertEqual(feed.tags, ["Science"])
        XCTAssertEqual(lib.items.map(\.id), [4, 1])
        let ep = try XCTUnwrap(lib.items.last)
        XCTAssertEqual(ep.identifier, "guid-1")
        XCTAssertEqual(ep.mediaURL, "https://example.com/one.mp3")
        XCTAssertEqual(ep.listenedMediaSeconds, 2.5)
        XCTAssertEqual(ep.lastPlayed, 4321000)
        XCTAssertTrue(ep.played)
        XCTAssertEqual(ep.chapters.map(\.startSeconds), [0, 35.25])
        XCTAssertEqual(ep.chapters.map(\.title), ["First", "Second"])
        XCTAssertEqual(lib.queue, [4, 1])
        XCTAssertEqual(lib.favorites, [1])
    }

    func testUnrelatedSQLiteFileIsRejected() {
        XCTAssertThrowsError(try read("CREATE TABLE unrelated (id INTEGER);")) {
            XCTAssertEqual($0 as? AndroidLibrary.ReadError, .unsupported)
        }
    }

    func testNoPortableSubscriptions() {
        XCTAssertThrowsError(try read(basic + "INSERT INTO Feeds VALUES (1,'folder','file:///folder');")) {
            XCTAssertEqual($0 as? AndroidLibrary.ReadError, .noSubscriptions)
        }
    }
}
