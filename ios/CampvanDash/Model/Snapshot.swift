import Foundation

/// The live snapshot the backend pushes on /ws and serves on /api/stats.
/// Every field is optional: the server only sends what the van's monitor knows.
struct Snapshot: Decodable, Equatable {
    var online: Bool = false
    var mode: String?
    var lastSeenAgo: Double?
    var error: String?
    var version: String?
    var batteries: [Battery] = []
    var tanks: [Tank] = []
    var temperatures: [Temperature] = []
    var barometers: [Barometer] = []
    var currents: [CurrentSensor] = []
    var voltages: [VoltageSensor] = []
    var alarms: [ActiveAlarm] = []
    /// Batteries read over Bluetooth from their own BMS (e.g. Enerdrive B-TEC).
    var bms: [BmsBattery] = []

    enum CodingKeys: String, CodingKey {
        case online, mode, error, version, batteries, tanks, temperatures, barometers,
             currents, voltages, alarms, bms
        case lastSeenAgo = "last_seen_ago"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        online = (try? c.decode(Bool.self, forKey: .online)) ?? false
        mode = try? c.decode(String.self, forKey: .mode)
        lastSeenAgo = try? c.decode(Double.self, forKey: .lastSeenAgo)
        error = try? c.decode(String.self, forKey: .error)
        version = try? c.decode(String.self, forKey: .version)
        batteries = c.lenientArray(.batteries)
        tanks = c.lenientArray(.tanks)
        temperatures = c.lenientArray(.temperatures)
        barometers = c.lenientArray(.barometers)
        currents = c.lenientArray(.currents)
        voltages = c.lenientArray(.voltages)
        alarms = c.lenientArray(.alarms)
        bms = c.lenientArray(.bms)
    }
}

/// A battery's own BMS, read over Bluetooth by the server's bridge.
struct BmsBattery: Decodable, Equatable, Identifiable {
    var key: String
    var name: String
    var online: Bool = false
    var ageS: Double?
    var error: String?
    var socPct: Double?
    var voltageV: Double?
    var currentA: Double?
    var powerW: Double?
    var remainingAh: Double?
    var fullAh: Double?
    var ratedAh: Double?
    var cycles: Int?
    var tempC: Double?
    var cellsV: [Double] = []
    var cellDeltaMv: Double?
    var problems: [String] = []
    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, name, online, error, cycles, problems
        case ageS = "age_s", socPct = "soc_pct", voltageV = "voltage_v", currentA = "current_a"
        case powerW = "power_w", remainingAh = "remaining_ah", fullAh = "full_ah", ratedAh = "rated_ah"
        case tempC = "temp_c", cellsV = "cells_v", cellDeltaMv = "cell_delta_mv"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        name = (try? c.decode(String.self, forKey: .name)) ?? "Battery"
        online = (try? c.decode(Bool.self, forKey: .online)) ?? false
        ageS = try? c.decode(Double.self, forKey: .ageS)
        error = try? c.decode(String.self, forKey: .error)
        socPct = try? c.decode(Double.self, forKey: .socPct)
        voltageV = try? c.decode(Double.self, forKey: .voltageV)
        currentA = try? c.decode(Double.self, forKey: .currentA)
        powerW = try? c.decode(Double.self, forKey: .powerW)
        remainingAh = try? c.decode(Double.self, forKey: .remainingAh)
        fullAh = try? c.decode(Double.self, forKey: .fullAh)
        ratedAh = try? c.decode(Double.self, forKey: .ratedAh)
        cycles = try? c.decode(Int.self, forKey: .cycles)
        tempC = try? c.decode(Double.self, forKey: .tempC)
        cellsV = (try? c.decode([Double].self, forKey: .cellsV)) ?? []
        cellDeltaMv = try? c.decode(Double.self, forKey: .cellDeltaMv)
        problems = (try? c.decode([String].self, forKey: .problems)) ?? []
    }

    /// Health: full capacity as a share of the rating, when the rating is set.
    var healthPct: Double? {
        guard let full = fullAh, let rated = ratedAh, rated > 0 else { return nil }
        return full / rated * 100
    }

    /// Hours to empty (discharging) or full (charging), from its own numbers.
    var timeRemainingS: Double? {
        guard let a = currentA, abs(a) >= 0.1, let rem = remainingAh else { return nil }
        if a < 0 { return rem / -a * 3600 }
        guard let full = fullAh else { return nil }
        return max(full - rem, 0) / a * 3600
    }
}

struct Battery: Decodable, Equatable, Identifiable {
    var key: String
    var name: String
    var capacityAh: Double?
    var chemistry: String?
    var socPct: Double?
    var remainingAh: Double?
    var currentA: Double?
    var voltageV: Double?
    var powerW: Double?
    var state: String?
    var timeRemainingS: Double?
    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, name, chemistry, state
        case capacityAh = "capacity_ah", socPct = "soc_pct", remainingAh = "remaining_ah"
        case currentA = "current_a", voltageV = "voltage_v", powerW = "power_w"
        case timeRemainingS = "time_remaining_s"
    }
}

struct Tank: Decodable, Equatable, Identifiable {
    var key: String
    var name: String
    var capacityL: Double?
    var fluid: String?
    var levelPct: Double?
    var volumeL: Double?
    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key, name, fluid
        case capacityL = "capacity_l", levelPct = "level_pct", volumeL = "volume_l"
    }

    var fluidLabel: String {
        switch fluid {
        case "fresh_water": "Fresh water"
        case "waste_water": "Waste water"
        case "fuel": "Fuel"
        case "lpg": "LPG"
        case let f?: f.replacingOccurrences(of: "_", with: " ").capitalized
        case nil: "Tank"
        }
    }

    /// Waste tanks are a problem when full, everything else when empty.
    var fillsUp: Bool { fluid == "waste_water" }
}

struct Temperature: Decodable, Equatable, Identifiable {
    var key: String
    var name: String
    var tempC: Double?
    var id: String { key }
    enum CodingKeys: String, CodingKey { case key, name; case tempC = "temp_c" }
}

struct Barometer: Decodable, Equatable, Identifiable {
    var key: String
    var name: String
    var pressureMbar: Double?
    var trendMbarH: Double?
    var id: String { key }
    enum CodingKeys: String, CodingKey {
        case key, name
        case pressureMbar = "pressure_mbar", trendMbarH = "trend_mbar_h"
    }
}

struct CurrentSensor: Decodable, Equatable, Identifiable {
    var key: String
    var name: String
    var currentA: Double?
    var powerW: Double?
    var chargeAh: Double?
    var id: String { key }
    enum CodingKeys: String, CodingKey {
        case key, name
        case currentA = "current_a", powerW = "power_w", chargeAh = "charge_ah"
    }
}

struct VoltageSensor: Decodable, Equatable, Identifiable {
    var key: String
    var name: String
    var voltageV: Double?
    var connected: Bool?
    var id: String { key }
    enum CodingKeys: String, CodingKey {
        case key, name, connected
        case voltageV = "voltage_v"
    }
}

struct ActiveAlarm: Decodable, Equatable, Identifiable {
    var id: String
    var label: String
    var metric: String
    var condition: String
    var limit: Double
    var value: Double?
    var unit: String?
    var since: Double?
    var silent: Bool?
}

struct AlarmRule: Codable, Equatable, Identifiable {
    var id: String
    var metric: String
    var condition: String
    var value: Double
    var label: String
    var delay_s: Double
    var enabled: Bool
    var silent: Bool
}

struct AlarmsResponse: Decodable {
    var rules: [AlarmRule]
    var active: [ActiveAlarm]
}

struct HistoryResponse: Decodable {
    var key: String
    var hours: Double
    var source: String?
    var points: [[Double]]
}

struct NetworkStatus: Decodable {
    var ok: Bool?
    var primary: String?
    var inUse: String?
    var priority: [String]?
    var feeds: [Feed]?
    var error: String?
    enum CodingKeys: String, CodingKey {
        case ok, primary, priority, feeds, error
        case inUse = "in_use"
    }
}

struct Feed: Decodable, Identifiable, Equatable {
    var id: String
    var label: String
    var enabled: Bool?
    var state: String?
    var online: Bool?
    var text: String?
}

extension KeyedDecodingContainer {
    /// Decode an array, skipping elements that don't parse instead of failing the lot.
    func lenientArray<T: Decodable>(_ key: Key) -> [T] {
        guard var arr = try? nestedUnkeyedContainer(forKey: key) else { return [] }
        var out: [T] = []
        while !arr.isAtEnd {
            if let v = try? arr.decode(T.self) { out.append(v) }
            else { _ = try? arr.decode(Skip.self) }
        }
        return out
    }
}

private struct Skip: Decodable { init(from decoder: Decoder) throws {} }
