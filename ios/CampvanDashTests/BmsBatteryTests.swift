import XCTest
@testable import CampvanDash

@MainActor
final class BmsBatteryTests: XCTestCase {
    /// Shaped like the server's /api/stats "bms" entry (address made up).
    let json = """
    {"online": true, "bms": [{"id": "enerdrive", "key": "bms.enerdrive", "name": "Enerdrive",
      "address": "00:11:22:33:44:55", "online": true, "age_s": 8.8, "error": null, "rated_ah": 200,
      "voltage_v": 13.2, "current_a": -2.95, "full_ah": 196.9, "remaining_ah": 120.11, "cycles": 155,
      "soc_pct": 61, "temp_c": 23.0, "problems": [], "cells_v": [3.313, 3.315, 3.315, 3.312],
      "cell_delta_mv": 3, "power_w": -38.9}]}
    """

    func testDecodesTheServersBatteryEntry() throws {
        let s = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        let b = try XCTUnwrap(s.bms.first)
        XCTAssertEqual(b.key, "bms.enerdrive")
        XCTAssertEqual(b.socPct, 61)
        XCTAssertEqual(b.cycles, 155)
        XCTAssertEqual(b.cellsV.count, 4)
        XCTAssertEqual(b.healthPct ?? 0, 98.45, accuracy: 0.01)
        // 120.11 Ah at 2.95 A: about 40.7 hours to empty.
        XCTAssertEqual((b.timeRemainingS ?? 0) / 3600, 40.7, accuracy: 0.1)
    }

    func testBrokenEntryDoesNotBreakTheSnapshot() throws {
        let s = try JSONDecoder().decode(Snapshot.self, from: Data(#"{"online": true, "bms": [{"name": "no key"}]}"#.utf8))
        XCTAssertTrue(s.online)
        XCTAssertTrue(s.bms.isEmpty)
    }

    func testBatteryIsATileOnThePhoneAndInCarPlay() throws {
        let s = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
        let tiles = Tile.available(in: s)
        let t = try XCTUnwrap(tiles.first { $0.kind == .bms })
        XCTAssertTrue(t.isWide)
        let car = try XCTUnwrap(CarTile.tiles(for: t, in: s).first)
        XCTAssertEqual(car.value, "61")
        XCTAssertEqual(car.metric, "bms.enerdrive.soc_pct")
        XCTAssertTrue(car.detail.contains("mV"))
    }
}
