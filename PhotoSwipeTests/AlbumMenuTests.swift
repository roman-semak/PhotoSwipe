import XCTest

final class AlbumMenuTests: XCTestCase {
    private let albums = [
        AlbumMenu.Album(id: "s", title: "Сімʼя"),
        AlbumMenu.Album(id: "i", title: "Італія 2019"),
        AlbumMenu.Album(id: "d", title: "Дача"),
    ]

    func testRecentAlbumsGoFirstThenAlphabetical() {
        let ordered = AlbumMenu.ordered(albums, recent: ["s", "gone"])
        XCTAssertEqual(ordered.map(\.id), ["s", "d", "i"])
    }

    func testRememberMovesToFrontAndKeepsLimit() {
        XCTAssertEqual(AlbumMenu.remember("b", in: ["a", "b"]), ["b", "a"])
        let full = (1...AlbumMenu.recentLimit).map(String.init)
        let updated = AlbumMenu.remember("new", in: full)
        XCTAssertEqual(updated.count, AlbumMenu.recentLimit)
        XCTAssertEqual(updated.first, "new")
    }

    func testMatchingIgnoresCaseAndSurroundingSpaces() {
        XCTAssertEqual(AlbumMenu.matching(albums, query: " 2019").map(\.id), ["i"])
        XCTAssertEqual(AlbumMenu.matching(albums, query: "ДАЧ").map(\.id), ["d"])
        XCTAssertEqual(AlbumMenu.matching(albums, query: "  ").count, 3)
    }

    func testAdvanceKeepsOnlyUndecidedAndOldDeferred() {
        let roundStart = Date(timeIntervalSince1970: 1_000)
        func decision(_ kind: Decision.Kind, at time: TimeInterval) -> Decision {
            Decision(assetId: "x", kind: kind, decidedAt: Date(timeIntervalSince1970: time))
        }
        XCTAssertTrue(AlbumMenu.keepsOnAdvance(nil, roundStart: roundStart))
        XCTAssertTrue(AlbumMenu.keepsOnAdvance(decision(.skip, at: 500), roundStart: roundStart))
        XCTAssertFalse(AlbumMenu.keepsOnAdvance(decision(.skip, at: 1_500), roundStart: roundStart))
        for kind in [Decision.Kind.keep, .delete, .favorite] {
            XCTAssertFalse(AlbumMenu.keepsOnAdvance(decision(kind, at: 500), roundStart: roundStart))
        }
    }
}
