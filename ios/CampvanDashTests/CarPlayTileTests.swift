import XCTest
import CarPlay
@testable import CampvanDash

@MainActor
final class CarPlayTileTests: XCTestCase {
    /// A snapshot decoded from the real (scrubbed) capture.
    private func snapshot() throws -> Snapshot {
        struct Capture: Decodable { var device_info_responses: [String]; var sensor_state_packets: [String] }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "pico_capture", withExtension: "json"))
        let cap = try JSONDecoder().decode(Capture.self, from: Data(contentsOf: url))
        func bytes(_ h: String) -> [UInt8] {
            stride(from: 0, to: h.count, by: 2).map {
                let i = h.index(h.startIndex, offsetBy: $0)
                return UInt8(h[i..<h.index(i, offsetBy: 2)], radix: 16)!
            }
        }
        var devs = try cap.device_info_responses.enumerated().map { i, h in
            PicoDevice(id: i, props: try PicoProtocol.parseProperties(PicoProtocol.parseFrame(bytes(h)).payload))
        }
        _ = PicoDevice.assignSlots(&devs)
        let state = try PicoProtocol.parseProperties(PicoProtocol.parseFrame(bytes(cap.sensor_state_packets[0])).payload).values
        return PicoDecoder.snapshot(devices: devs, state: state, online: true, lastSeenAgo: 0)
    }

    func testTilesFollowTheCarPlayLayout() throws {
        let s = try snapshot()
        LayoutStore.shared.reset(.carPlay)
        let tiles = CarTile.build(s)
        // Default CarPlay layout: battery, tank, temperature, barometer; no sensor lists.
        XCTAssertEqual(tiles.map(\.metric).map { $0.components(separatedBy: ".").first! },
                       ["battery", "tank", "temperature", "barometer"])
        XCTAssertTrue(tiles[0].metric.hasSuffix(".soc_pct"))
        XCTAssertNotNil(tiles[0].fraction)
    }

    func testCurrentSectionBecomesOneTilePerSensor() throws {
        let s = try snapshot()
        let section = Tile(id: Tile.currentsID, kind: .currents, title: "Current sensors", icon: "x")
        XCTAssertEqual(CarTile.tiles(for: section, in: s).count, s.currents.count)
    }

    @available(iOS 26.0, *)
    func testCardRowsBuildAndArtRenders() throws {
        let s = try snapshot()
        LayoutStore.shared.reset(.carPlay)
        let tiles = CarTile.build(s)
        var size = CPListImageRowItemCardElement.maximumFullHeightImageSize
        print("CarPlay card full-height image size:", size, "max per row:", CPMaximumNumberOfGridImages)
        if size.width < 10 { size = CGSize(width: 165, height: 220) }   // no car attached in tests
        let images = tiles.map { CarPlayArt.tileImage($0, size: size, scale: 2) }
        XCTAssertTrue(images.allSatisfy { $0.size.width > 0 })
        let cards = zip(tiles, images).map {
            CPListImageRowItemCardElement(image: $1, showsImageFullHeight: true, title: nil,
                                          subtitle: nil, tintColor: nil)
        }
        let row = CPListImageRowItem(text: nil, cardElements: cards, allowsMultipleLines: true)
        XCTAssertEqual(row.elements.count, min(cards.count, Int(CPMaximumNumberOfGridImages)))

        // 24 h of fake history, to draw the detail chart.
        let now = Date().timeIntervalSince1970
        let pts = (0..<96).map { i -> [Double] in [now - Double(96 - i) * 900, 1005 + 6 * sin(Double(i) / 12)] }
        let chart = CarPlayArt.chartImage(pts, unit: "mbar", color: .teal,
                                          size: CPListImageRowItemGridElement.maximumImageSize, scale: 2)
        XCTAssertGreaterThan(chart.size.width, 0)
        let stats = try XCTUnwrap(SeriesStats(pts))
        XCTAssertLessThan(stats.low, stats.high)

        // Save previews for a look (set CAMPVAN_PREVIEW_DIR to keep them).
        if let dir = ProcessInfo.processInfo.environment["CAMPVAN_PREVIEW_DIR"] {
            for (t, img) in zip(tiles, images) {
                try img.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("tile-\(t.id).png"))
            }
            try chart.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("chart.png"))
            let wide = CarPlayArt.chartImage(pts, unit: "mbar", color: .teal, size: CGSize(width: 396, height: 220), scale: 2)
            try wide.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("chart-wide.png"))
        }
    }
}
