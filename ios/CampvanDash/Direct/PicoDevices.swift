import Foundation

/// The monitor's devices and how their sensor slots decode into readings.
/// A Swift port of backend/simarine/devices.py (the parts the app shows).
struct PicoDevice {
    var id: Int
    var typeCode: Int
    var kind: String
    var name: String
    var slots: Int
    var start = 0
    var capacityL: Double?
    var fluid: String?
    var capacityAh: Double?
    var chemistry: String?
    var connectedTo: Int?

    var key: String { "\(kind).\(id)" }

    /// Type code -> (kind, number of sensor slots it owns).
    static let kinds: [Int: (String, Int)] = [
        0: ("null", 0), 1: ("voltage", 1), 2: ("current", 2), 3: ("temperature", 1),
        4: ("unknown", 1), 5: ("barometer", 2), 6: ("resistive", 1), 7: ("unknown", 1),
        8: ("tank", 1), 9: ("battery", 5), 10: ("system", 1), 13: ("inclinometer", 1),
        14: ("module", 1),
    ]
    static let picoInternalSlots = 6
    static let fluids = [1: "fresh_water", 2: "fuel", 3: "waste_water"]
    static let chemistries = [1: "wet_low_maintenance", 2: "wet_maintenance_free", 3: "agm",
                              4: "deep_cycle", 5: "gel", 6: "lifepo4"]

    init(id: Int, props: PicoProtocol.Properties) {
        let v = props.values
        let type = v[1]?.second ?? -1
        var (kind, slots) = Self.kinds[type] ?? ("unknown", 1)
        var name = (props.strings[3] ?? "").trimmingCharacters(in: .whitespaces)
        if type == 1 && name == "PICO INTERNAL" {
            kind = "pico_internal"; slots = Self.picoInternalSlots
        }
        self.id = id; self.typeCode = type; self.kind = kind; self.slots = slots
        switch kind {
        case "tank":
            capacityL = v[7].map { Double($0.second) / 10 }
            let f = v[6]?.second ?? -1
            fluid = Self.fluids[f] ?? "type_\(f)"
        case "battery":
            capacityAh = v[5].map { Double($0.second) / 100 }
            let c = v[8]?.second ?? -1
            chemistry = Self.chemistries[c] ?? "type_\(c)"
        case "voltage":
            connectedTo = v[6]?.second
        default:
            break
        }
        // The system device carries the Wi-Fi password: never show its name.
        if kind == "system" { name = "System" }
        self.name = name
    }

    /// Lay devices out over the sensor-state slots; returns slots used.
    static func assignSlots(_ devices: inout [PicoDevice]) -> Int {
        var start = 0
        for i in devices.indices.sorted(by: { devices[$0].id < devices[$1].id }) {
            devices[i].start = start
            start += devices[i].slots
        }
        return start
    }
}

enum PicoDecoder {
    typealias Value = PicoProtocol.Value

    /// Build the same Snapshot the server sends, from devices and one
    /// sensor-state property map.
    static func snapshot(devices: [PicoDevice], state: [Int: Value], online: Bool,
                         lastSeenAgo: Double?) -> Snapshot {
        var s = Snapshot()
        s.online = online
        s.mode = "direct"
        s.lastSeenAgo = lastSeenAgo
        for d in devices {
            let slot = (0..<d.slots).map { state[d.start + $0] }
            let s0 = slot.first ?? nil
            switch d.kind {
            case "battery":
                var b = Battery(key: d.key, name: d.name, capacityAh: d.capacityAh, chemistry: d.chemistry)
                if let s0 {
                    b.socPct = (Double(s0.first) / 160 * 10).rounded() / 10
                    b.remainingAh = Double(s0.second) / 100
                }
                if let c = slot[1] { b.currentA = Double(c.second) / 100 }
                if let v = slot[2] { b.voltageV = Double(v.second) / 1000 }
                if let v = b.voltageV, let c = b.currentA { b.powerW = (v * c * 10).rounded() / 10 }
                if let c = b.currentA {
                    b.state = abs(c) < 0.1 ? "idle" : (c < 0 ? "discharging" : "charging")
                }
                if let ttg = slot[4], ttg.available, ttg.signed != 0 {
                    b.timeRemainingS = Double(abs(ttg.signed))
                } else if let c = b.currentA, let rem = b.remainingAh, abs(c) >= 0.1 {
                    if c < 0 { b.timeRemainingS = rem / -c * 3600 }
                    else if let cap = d.capacityAh { b.timeRemainingS = max(cap - rem, 0) / c * 3600 }
                }
                s.batteries.append(b)
            case "tank":
                var t = Tank(key: d.key, name: d.name, capacityL: d.capacityL, fluid: d.fluid)
                if let s0 { t.levelPct = Double(s0.first) / 10; t.volumeL = Double(s0.second) / 10 }
                s.tanks.append(t)
            case "temperature":
                s.temperatures.append(Temperature(key: d.key, name: d.name,
                                                  tempC: s0.map { Double($0.second) / 10 }))
            case "barometer":
                var b = Barometer(key: d.key, name: d.name)
                if let s0 { b.pressureMbar = Double(s0.number) / 100 }
                if let s1 = slot[1], s1.available { b.trendMbarH = Double(s1.signed) / 100 }
                s.barometers.append(b)
            case "current":
                var c = CurrentSensor(key: d.key, name: d.name)
                if let s0 { c.currentA = Double(s0.second) / 100 }
                if let s1 = slot[1], s1.available { c.chargeAh = Double(s1.signed) / 1000 }
                s.currents.append(c)
            case "voltage":
                var v = VoltageSensor(key: d.key, name: d.name)
                if let s0 {
                    v.voltageV = Double(s0.second) / 1000
                    v.connected = v.voltageV! > 0.1
                }
                s.voltages.append(v)
            default:
                break
            }
        }
        // Shunt power, using the first battery's voltage as the bus voltage.
        if let bus = s.batteries.first(where: { $0.voltageV != nil })?.voltageV {
            for i in s.currents.indices {
                if let a = s.currents[i].currentA { s.currents[i].powerW = (a * bus * 10).rounded() / 10 }
            }
        }
        return s
    }
}
