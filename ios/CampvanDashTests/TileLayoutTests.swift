import XCTest
@testable import CampvanDash

final class TileLayoutTests: XCTestCase {
    private func tile(_ id: String, _ kind: Tile.Kind = .tank) -> Tile {
        Tile(id: id, kind: kind, title: id, icon: "x")
    }
    private let none: (Tile) -> Bool = { _ in false }

    func testDefaultOrderWhenNothingSaved() {
        let tiles = [tile("a"), tile("b"), tile("c")]
        let r = TileLayout().arranged(tiles, defaultHidden: none)
        XCTAssertEqual(r.map(\.tile.id), ["a", "b", "c"])
        XCTAssertTrue(r.allSatisfy(\.shown))
    }

    func testSavedOrderAndHiddenAreKept() {
        let tiles = [tile("a"), tile("b"), tile("c")]
        var l = TileLayout()
        l.save([(tiles[2], true), (tiles[0], false), (tiles[1], true)])
        let r = l.arranged(tiles, defaultHidden: none)
        XCTAssertEqual(r.map(\.tile.id), ["c", "a", "b"])
        XCTAssertEqual(r.map(\.shown), [true, false, true])
    }

    func testNewTileGoesLastWithDefaultVisibility() {
        var l = TileLayout()
        l.save([(tile("a"), true)])
        let r = l.arranged([tile("new", .currents), tile("a")], defaultHidden: { $0.kind == .currents })
        XCTAssertEqual(r.map(\.tile.id), ["a", "new"])
        XCTAssertEqual(r.map(\.shown), [true, false])
    }

    func testMissingTileKeepsItsPlace() {
        var l = TileLayout()
        l.save([(tile("a"), true), (tile("b"), true), (tile("c"), true)])
        // "b" is offline while the user moves "c" up.
        l.save([(tile("c"), true), (tile("a"), true)])
        XCTAssertEqual(l.arranged([tile("a"), tile("b"), tile("c")], defaultHidden: none).map(\.tile.id),
                       ["c", "a", "b"])
    }

    func testRoundTripsThroughJSON() throws {
        var l = TileLayout()
        l.save([(tile("a"), false)])
        let back = try JSONDecoder().decode(TileLayout.self, from: JSONEncoder().encode(l))
        XCTAssertEqual(back, l)
    }
}
