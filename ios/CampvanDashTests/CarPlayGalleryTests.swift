import XCTest
import CarPlay
import SwiftUI
@testable import CampvanDash

/// Draws every kind of CarPlay tile, and the 24-hour chart screens, at the
/// sizes CarPlay uses, so they can be looked at without a car.
///
/// Xcode 27's iOS Simulator has no CarPlay display (Device Hub needs a real
/// iPhone on USB), so this is how the CarPlay art gets checked. Set
/// CAMPVAN_PREVIEW_DIR to keep the PNGs, for example:
///
///     TEST_RUNNER_CAMPVAN_PREVIEW_DIR=/tmp/carplay xcodebuild test ... \
///         -only-testing:CampvanDashTests/CarPlayGalleryTests
///
/// It writes one PNG per tile, the charts, and gallery.png with them all.
@MainActor
final class CarPlayGalleryTests: XCTestCase {
    /// Normal readings and the cases that are easy to get wrong: low and
    /// charging batteries, a BMS with a problem or no reading, a full waste
    /// tank, a sub-zero temperature, long names and missing values.
    static let galleryJSON = """
    {
      "online": true,
      "batteries": [
        {"key": "battery.28", "name": "Main", "capacity_ah": 198, "soc_pct": 92, "voltage_v": 13.24,
         "current_a": -5.3, "state": "discharging", "time_remaining_s": 78720},
        {"key": "battery.29", "name": "Starter", "soc_pct": 12, "voltage_v": 12.01, "current_a": -0.4,
         "state": "discharging", "time_remaining_s": 3000},
        {"key": "battery.30", "name": "Auxiliary lithium bank (rear)", "soc_pct": 64, "voltage_v": 13.61,
         "current_a": 18.7, "state": "charging", "time_remaining_s": 14400},
        {"key": "battery.31", "name": "No data"}
      ],
      "bms": [
        {"key": "bms.house", "name": "B-TEC House", "online": true, "soc_pct": 77, "voltage_v": 13.2,
         "current_a": -6.1, "remaining_ah": 152, "full_ah": 198, "cell_delta_mv": 12, "problems": []},
        {"key": "bms.spare", "name": "B-TEC Spare", "online": true, "soc_pct": 35, "voltage_v": 12.9,
         "current_a": 0.0, "cell_delta_mv": 140, "problems": ["cell overvoltage", "high temperature"]},
        {"key": "bms.gone", "name": "B-TEC Garage", "online": false, "age_s": 720, "soc_pct": 81}
      ],
      "tanks": [
        {"key": "tank.1", "name": "TANK 1", "fluid": "fresh_water", "capacity_l": 45, "level_pct": 87, "volume_l": 39},
        {"key": "tank.2", "name": "Fresh rear", "fluid": "fresh_water", "capacity_l": 60, "level_pct": 8, "volume_l": 4.8},
        {"key": "tank.3", "name": "Grey", "fluid": "waste_water", "capacity_l": 40, "level_pct": 91, "volume_l": 36.4},
        {"key": "tank.4", "name": "Diesel heater", "fluid": "fuel", "capacity_l": 10, "level_pct": 55, "volume_l": 5.5}
      ],
      "temperatures": [
        {"key": "temperature.1", "name": "Cabin", "temp_c": 30.3},
        {"key": "temperature.2", "name": "Fridge", "temp_c": -18.4},
        {"key": "temperature.3", "name": "Outside", "temp_c": null}
      ],
      "barometers": [
        {"key": "barometer.1", "name": "Barometer", "pressure_mbar": 991.1, "trend_mbar_h": 1.04},
        {"key": "barometer.2", "name": "Barometer (steady)", "pressure_mbar": 1013.2, "trend_mbar_h": 0.05}
      ],
      "currents": [
        {"key": "current.1", "name": "Main Power", "current_a": -5.28, "power_w": -70},
        {"key": "current.2", "name": "SCQ25T [0000] 2", "current_a": 0.0}
      ],
      "voltages": [
        {"key": "voltage.1", "name": "Starter battery", "voltage_v": 12.61, "connected": true}
      ]
    }
    """

    private func gallerySnapshot() throws -> Snapshot {
        try JSONDecoder().decode(Snapshot.self, from: Data(Self.galleryJSON.utf8))
    }

    /// Every tile the snapshot can make, section by section.
    private func allTiles(_ s: Snapshot) -> [CarTile] {
        let sections = Tile.available(in: s)
        return sections.flatMap { CarTile.tiles(for: $0, in: s) }
    }

    /// The card size CarPlay gives a full-height tile. With no car attached
    /// CarPlay reports zero, so fall back to the size seen on a car screen.
    @available(iOS 26.0, *)
    private var cardSize: CGSize {
        let s = CPListImageRowItemCardElement.maximumFullHeightImageSize
        return s.width < 10 ? CGSize(width: 165, height: 220) : s
    }

    private func tile(_ id: String) throws -> CarTile {
        try XCTUnwrap(allTiles(try gallerySnapshot()).first { $0.id == id }, "no tile \(id)")
    }

    /// A missing reading is grey with no bar, never a red alarm.
    func testMissingReadingsAreGreyNotRed() throws {
        let battery = try tile("battery.31")
        XCTAssertEqual(battery.value, "–")
        XCTAssertEqual(battery.detail, "No reading")
        XCTAssertEqual(battery.color, CarTile.noData)
        XCTAssertNil(battery.fraction)

        let temp = try tile("temperature.3")
        XCTAssertEqual(temp.color, CarTile.noData)
        XCTAssertEqual(temp.detail, "No reading")
    }

    /// An offline BMS keeps its last value, greyed, and says how old it is.
    func testOfflineBmsIsGreyedWithItsAge() throws {
        let t = try tile("bms.gone")
        XCTAssertEqual(t.value, "81")
        XCTAssertEqual(t.color, CarTile.noData)
        XCTAssertEqual(t.detail, "No Bluetooth reading for 12 m")

        let problem = try tile("bms.spare")
        XCTAssertEqual(problem.color, .red)
        XCTAssertTrue(problem.detail.hasPrefix("⚠︎ cell overvoltage"))
    }

    /// Detail lines wrap only between parts, never inside "21 h 52 m left".
    func testDetailPartsDoNotSplit() throws {
        let main = try tile("battery.28")
        let parts = main.detail.components(separatedBy: " · ")
        XCTAssertEqual(parts.count, 3)
        XCTAssertFalse(parts.contains { $0.contains(" ") }, "a plain space inside a part: \(parts)")
        XCTAssertEqual(parts[2], "21\u{00A0}h\u{00A0}52\u{00A0}m\u{00A0}left")

        let tank = try tile("tank.2")
        XCTAssertEqual(tank.detail, "Fresh\u{00A0}water · 5\u{00A0}of\u{00A0}60\u{00A0}L")
    }

    @available(iOS 26.0, *)
    func testGalleryOfEveryTile() throws {
        let s = try gallerySnapshot()
        let tiles = allTiles(s)
        XCTAssertEqual(tiles.count, 4 + 3 + 4 + 3 + 2 + 2 + 1)

        let size = cardSize
        var images: [(String, UIImage)] = []
        for t in tiles {
            let img = CarPlayArt.tileImage(t, size: size, scale: 3)
            XCTAssertEqual(img.size, size, "tile \(t.id) drawn at the wrong size")
            XCTAssertNotNil(img.cgImage, "tile \(t.id) drew nothing")
            images.append(("tile-\(t.id)", img))
        }

        let now = Date().timeIntervalSince1970
        let baro = (0..<240).map { i -> [Double] in [now - Double(240 - i) * 360, 1005 + 6 * sin(Double(i) / 30)] }
        let soc = (0..<240).map { i -> [Double] in [now - Double(240 - i) * 360, 40 + Double(i) / 4.8] }
        let header = CGSize(width: 396, height: 220)
        images.append(("chart-header-baro", CarPlayArt.chartImage(baro, unit: "mbar", color: .teal, size: header, scale: 3)))
        images.append(("chart-header-soc", CarPlayArt.chartImage(soc, unit: "%", color: .green, size: header, scale: 3)))
        let grid = CPListImageRowItemGridElement.maximumImageSize
        let gridSize = grid.width < 10 ? CGSize(width: 100, height: 100) : grid
        images.append(("chart-grid-baro", CarPlayArt.chartImage(baro, unit: "mbar", color: .teal, size: gridSize, scale: 3)))
        images.append(("message-loading", CarPlayArt.messageImage("Loading the last 24 hours…", size: header, scale: 3)))
        images.append(("message-error", CarPlayArt.messageImage(
            "Couldn't load history: The request timed out.", size: header, scale: 3)))

        let sheet = Self.contactSheet(images)
        let attachment = XCTAttachment(image: sheet)
        attachment.name = "CarPlay gallery"
        attachment.lifetime = .keepAlways
        add(attachment)

        if let dir = ProcessInfo.processInfo.environment["CAMPVAN_PREVIEW_DIR"] {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for (name, img) in images {
                try img.pngData()?.write(to: url.appendingPathComponent("\(name).png"))
            }
            try sheet.pngData()?.write(to: url.appendingPathComponent("gallery.png"))
            print("CarPlay gallery written to", url.path, "card size", size, "grid size", grid)
        }
    }

    /// All the images on one dark sheet, labelled, five to a row.
    private static func contactSheet(_ images: [(String, UIImage)]) -> UIImage {
        let pad: CGFloat = 16, label: CGFloat = 18, perRow = 5
        let cellW = images.map(\.1.size.width).max() ?? 100
        let cellH = (images.map(\.1.size.height).max() ?? 100) + label
        let rows = (images.count + perRow - 1) / perRow
        let size = CGSize(width: pad + CGFloat(perRow) * (cellW + pad), height: pad + CGFloat(rows) * (cellH + pad))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11),
                                                        .foregroundColor: UIColor.lightGray]
            for (i, (name, img)) in images.enumerated() {
                let x = pad + CGFloat(i % perRow) * (cellW + pad)
                let y = pad + CGFloat(i / perRow) * (cellH + pad)
                (name as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
                img.draw(in: CGRect(x: x, y: y + label, width: img.size.width, height: img.size.height))
            }
        }
    }
}
