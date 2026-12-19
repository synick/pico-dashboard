import Foundation
import Observation

/// One thing the dashboard can show: a battery, tank, temperature or
/// barometer, or a whole section (current sensors, voltages).
struct Tile: Identifiable, Hashable {
    enum Kind { case battery, bms, tank, temperature, barometer, currents, voltages }
    var id: String          // device key, or "section.currents" / "section.voltages"
    var kind: Kind
    var title: String
    var icon: String

    /// Wide tiles take a full row on the phone; the rest sit two to a row.
    var isWide: Bool { kind == .battery || kind == .bms || kind == .currents || kind == .voltages }

    static let currentsID = "section.currents"
    static let voltagesID = "section.voltages"

    /// Every tile the current readings can fill, in the default order.
    static func available(in s: Snapshot) -> [Tile] {
        var out: [Tile] = []
        out += s.batteries.map { Tile(id: $0.key, kind: .battery, title: "Battery · \($0.name)", icon: "battery.100percent.bolt") }
        out += s.bms.map { Tile(id: $0.key, kind: .bms, title: "\($0.name) · Bluetooth", icon: "dot.radiowaves.left.and.right") }
        out += s.tanks.map { Tile(id: $0.key, kind: .tank, title: $0.name, icon: "drop.fill") }
        out += s.temperatures.map { Tile(id: $0.key, kind: .temperature, title: $0.name, icon: "thermometer.medium") }
        out += s.barometers.map { Tile(id: $0.key, kind: .barometer, title: $0.name, icon: "barometer") }
        if !s.currents.isEmpty {
            out.append(Tile(id: currentsID, kind: .currents, title: "Current sensors", icon: "bolt.horizontal"))
        }
        if s.voltages.contains(where: { $0.connected != false && $0.voltageV != nil }) {
            out.append(Tile(id: voltagesID, kind: .voltages, title: "Voltages", icon: "powerplug"))
        }
        return out
    }
}

/// The user's order and hidden tiles for one screen (phone or CarPlay).
struct TileLayout: Codable, Equatable {
    var order: [String] = []
    var hidden: Set<String> = []
    /// Tiles seen before. A tile not in here is new and gets the default
    /// visibility; one in here keeps whatever the user chose.
    var known: Set<String> = []

    /// The tiles in the user's order (new ones at the end), with whether
    /// each is shown.
    func arranged(_ tiles: [Tile], defaultHidden: (Tile) -> Bool) -> [(tile: Tile, shown: Bool)] {
        let byID = Dictionary(tiles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        var out: [(Tile, Bool)] = []
        for id in order {
            if let t = byID[id], seen.insert(id).inserted { out.append((t, isShown(t, defaultHidden))) }
        }
        for t in tiles where seen.insert(t.id).inserted { out.append((t, isShown(t, defaultHidden))) }
        return out
    }

    private func isShown(_ t: Tile, _ defaultHidden: (Tile) -> Bool) -> Bool {
        known.contains(t.id) ? !hidden.contains(t.id) : !defaultHidden(t)
    }

    /// Store a full arrangement chosen in the editor.
    mutating func save(_ rows: [(tile: Tile, shown: Bool)]) {
        // Keep tiles that aren't present right now (e.g. the monitor is
        // offline) after the ones being arranged, so their place isn't lost.
        let ids = rows.map(\.tile.id)
        order = ids + order.filter { !ids.contains($0) }
        for r in rows {
            known.insert(r.tile.id)
            if r.shown { hidden.remove(r.tile.id) } else { hidden.insert(r.tile.id) }
        }
    }
}

/// Saved layouts for the phone dashboard and the CarPlay screen.
@MainActor
@Observable
final class LayoutStore {
    static let shared = LayoutStore()

    enum Screen: String, CaseIterable, Identifiable {
        case phone, carPlay
        var id: String { rawValue }
        var label: String { self == .phone ? "iPhone" : "CarPlay" }
    }

    private(set) var phone: TileLayout
    private(set) var carPlay: TileLayout
    /// Called when a layout changes (CarPlay redraws).
    var onChange: [() -> Void] = []

    private init() {
        phone = Self.load("layout.phone")
        carPlay = Self.load("layout.carplay")
    }

    func layout(_ screen: Screen) -> TileLayout { screen == .phone ? phone : carPlay }

    /// Phone: everything shown at first. CarPlay: only the glanceable tiles,
    /// not the sensor lists.
    func defaultHidden(_ screen: Screen) -> (Tile) -> Bool {
        screen == .phone ? { _ in false } : { $0.kind == .currents || $0.kind == .voltages }
    }

    func arranged(_ screen: Screen, _ s: Snapshot) -> [(tile: Tile, shown: Bool)] {
        layout(screen).arranged(Tile.available(in: s), defaultHidden: defaultHidden(screen))
    }

    func visible(_ screen: Screen, _ s: Snapshot) -> [Tile] {
        arranged(screen, s).filter(\.shown).map(\.tile)
    }

    func save(_ screen: Screen, _ rows: [(tile: Tile, shown: Bool)]) {
        var l = layout(screen)
        l.save(rows)
        set(screen, l)
    }

    func reset(_ screen: Screen) { set(screen, TileLayout()) }

    private func set(_ screen: Screen, _ l: TileLayout) {
        if screen == .phone { phone = l } else { carPlay = l }
        let key = screen == .phone ? "layout.phone" : "layout.carplay"
        UserDefaults.standard.set(try? JSONEncoder().encode(l), forKey: key)
        onChange.forEach { $0() }
    }

    private static func load(_ key: String) -> TileLayout {
        guard let d = UserDefaults.standard.data(forKey: key),
              let l = try? JSONDecoder().decode(TileLayout.self, from: d) else { return TileLayout() }
        return l
    }
}
