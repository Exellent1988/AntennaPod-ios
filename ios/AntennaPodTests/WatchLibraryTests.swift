import XCTest
@testable import AntennaPod

final class WatchLibraryTests: XCTestCase {
    func testReplyCanBePagedToTheEnd() throws {
        let rows = (0..<32).map { WatchLibraryRow(feed: nil, episode: String($0), title: "Episode \($0)", subtitle: nil) }
        var all: [WatchLibraryRow] = []
        var offset: Int? = 0
        while let start = offset {
            let bytes = try JSONEncoder().encode(WatchLibraryReply.page(from: rows, offset: start))
            guard case .page(let items, let next) = try JSONDecoder().decode(WatchLibraryReply.self, from: bytes)
            else { return XCTFail("Expected page") }
            XCTAssertLessThanOrEqual(items.count, 15)
            all += items
            offset = next
        }
        XCTAssertEqual(all, rows)
        for start in [-1, Int.max] {
            guard case .page(let items, let next) = WatchLibraryReply.page(from: rows, offset: start) else {
                return XCTFail("Expected empty page")
            }
            XCTAssertTrue(items.isEmpty)
            XCTAssertNil(next)
        }
    }

    func testDuplicateGUIDsPreserveFeedIdentityOnTheWire() throws {
        let first = WatchLibraryRow(feed: UUID(), episode: "123", title: "Shared", subtitle: nil)
        let second = WatchLibraryRow(feed: UUID(), episode: "123", title: "Shared", subtitle: nil)
        XCTAssertNotEqual(first.id, second.id)
        let request = WatchLibraryRequest.play(.episodes, feed: second.feed, episode: "123")
        let bytes = try JSONEncoder().encode(request)
        guard case .play(.episodes, let feed, let episode) = try JSONDecoder().decode(WatchLibraryRequest.self, from: bytes)
        else { return XCTFail("Expected play request") }
        XCTAssertEqual(feed, second.feed)
        XCTAssertEqual(episode, "123")
    }
}
