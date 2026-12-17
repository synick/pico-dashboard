import Foundation

/// The parts of pico-dash's /api/stats the app shows. Every reading is
/// optional: a sensor can be offline, and older servers lack newer fields.
struct Snapshot: Decodable, Sendable {
    var online: Bool = false
    var batteries: [Battery] = []
    var tanks: [Tank] = []
    var temperatures: [Temperature] = []
    var currents: [Current] = []
    var barometers: [Barometer] = []
    /// Current sensors worth showing: the ones someone gave a name.
    var namedCurrents: [Current] { currents.filter(\.named) }

    enum CodingKeys: String, CodingKey { case online, batteries, tanks, temperatures, currents, barometers }

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        batteries = try c.decodeIfPresent([Battery].self, forKey: .batteries) ?? []
        tanks = try c.decodeIfPresent([Tank].self, forKey: .tanks) ?? []
        temperatures = try c.decodeIfPresent([Temperature].self, forKey: .temperatures) ?? []
        currents = try c.decodeIfPresent([Current].self, forKey: .currents) ?? []
        barometers = try c.decodeIfPresent([Barometer].self, forKey: .barometers) ?? []
    }
}

struct Battery: Decodable, Sendable, Identifiable {
    let key: String
    let name: String
    let soc_pct: Double?
    let voltage_v: Double?
    let current_a: Double?
    let power_w: Double?
    let remaining_ah: Double?
    let capacity_ah: Double?
    let time_remaining_s: Double?
    let ttg_direction: String?
    let ttg_reserve_pct: Double?
    var id: String { key }
}

struct Tank: Decodable, Sendable, Identifiable {
    let key: String
    let name: String
    let fluid: String?
    let level_pct: Double?
    let volume_l: Double?
    let capacity_l: Double?
    var id: String { key }
}

struct Temperature: Decodable, Sendable, Identifiable {
    let key: String
    let name: String
    let temp_c: Double?
    var id: String { key }
}

struct Current: Decodable, Sendable, Identifiable {
    let key: String
    let name: String
    let current_a: Double?
    let power_w: Double?
    var id: String { key }
    /// Ports nobody named keep the Pico's default "SCQ25T [1234] 2": unused.
    var named: Bool { name.range(of: #"^\s*S[CT][A-Z0-9]*\s*\["#, options: .regularExpression) == nil }
}

struct Barometer: Decodable, Sendable, Identifiable {
    let key: String
    let pressure_mbar: Double?
    let trend_mbar_h: Double?
    var id: String { key }
}

// MARK: - Plain-language formatting, shared by the phone and CarPlay

enum Fmt {
    static func num(_ v: Double?, _ digits: Int = 1) -> String {
        guard let v else { return "—" }
        // No "-0.0": anything that rounds to zero is shown as zero.
        let r = (v * pow(10, Double(digits))).rounded() == 0 ? 0 : v
        return r.formatted(.number.precision(.fractionLength(digits)))
    }
    static func signed(_ v: Double?, _ digits: Int = 1) -> String {
        guard let v else { return "—" }
        let shown = num(v, digits)
        return (v > 0 && shown != num(0, digits) ? "+" : "") + shown
    }
    static func duration(_ seconds: Double?) -> String {
        guard let s = seconds, s > 0, s < 60 * 60 * 24 * 30 else { return "—" }
        let m = Int(s / 60), h = m / 60, d = h / 24
        if d >= 1 { return "\(d) d \(h % 24) h" }
        return h >= 1 ? "\(h) h \(String(format: "%02d", m % 60)) m" : "\(m) min"
    }
    static func fluid(_ f: String?) -> String {
        switch f {
        case "fresh_water": return "Fresh water"
        case "waste_water": return "Waste water"
        case "fuel": return "Fuel"
        default: return "Tank"
        }
    }
    /// "Time left" line: to the Pico's reserve when discharging, to full when charging.
    static func timeLabel(_ b: Battery) -> String {
        switch b.ttg_direction {
        case "charge": return "Time to full"
        case "discharge": return b.ttg_reserve_pct.map { "Time to \(Int($0)) %" } ?? "Time left"
        default: return "Time left"
        }
    }
    static func trend(_ b: Barometer) -> String {
        guard let t = b.trend_mbar_h else { return "" }
        // Same cut-off as the dashboard: under 1 mbar in 3 hours is steady.
        if abs(t) < 1.0 / 3 { return "steady" }
        return t > 0 ? "rising \(num(t, 1)) mbar/h" : "falling \(num(-t, 1)) mbar/h"
    }
}
