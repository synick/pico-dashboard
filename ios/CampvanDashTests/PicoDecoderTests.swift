import XCTest
@testable import CampvanDash

/// Checks the Swift port of the monitor protocol against the Python one:
/// both decode tests/fixtures/pico_capture.json (a real, scrubbed capture),
/// and expected_decode.json holds what the Python decoder produced.
/// Regenerate it with ios/CampvanDashTests/make_expected.py.
final class PicoDecoderTests: XCTestCase {
    struct Capture: Decodable {
        var device_count_response: String
        var device_info_responses: [String]
        var sensor_state_packets: [String]
    }

    struct Expected: Decodable {
        var device_count: Int
        var slots_used: Int
        var devices: [String: [String: AnyValue]]
    }

    enum AnyValue: Decodable {
        case number(Double), text(String)
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            if let n = try? c.decode(Double.self) { self = .number(n) } else { self = .text(try c.decode(String.self)) }
        }
        var number: Double? { if case .number(let n) = self { n } else { nil } }
        var text: String? { if case .text(let t) = self { t } else { nil } }
    }

    private func load<T: Decodable>(_ name: String) throws -> T {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }

    private func bytes(_ hex: String) -> [UInt8] {
        var out: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            out.append(UInt8(hex[i..<j], radix: 16)!)
            i = j
        }
        return out
    }

    func testRequestsMatchTheWireFormat() throws {
        // A request must parse back as a valid frame (prefix, length, CRC).
        let f = try PicoProtocol.parseFrame(PicoProtocol.deviceInfoRequest(7))
        XCTAssertEqual(f.msgType, PicoProtocol.msgDeviceInfo)
        XCTAssertEqual(f.payload[5], 7)
    }

    func testCorruptFrameIsRejected() throws {
        let cap: Capture = try load("pico_capture")
        var raw = bytes(cap.sensor_state_packets[0])
        raw[20] ^= 0xFF
        XCTAssertThrowsError(try PicoProtocol.parseFrame(raw))
    }

    func testDecodeMatchesPython() throws {
        let cap: Capture = try load("pico_capture")
        let exp: Expected = try load("expected_decode")

        XCTAssertEqual(try PicoProtocol.parseDeviceCount(PicoProtocol.parseFrame(bytes(cap.device_count_response))),
                       exp.device_count)
        var devices = try cap.device_info_responses.enumerated().map { i, hex in
            PicoDevice(id: i, props: try PicoProtocol.parseProperties(PicoProtocol.parseFrame(bytes(hex)).payload))
        }
        XCTAssertEqual(PicoDevice.assignSlots(&devices), exp.slots_used)
        let state = try PicoProtocol.parseProperties(PicoProtocol.parseFrame(bytes(cap.sensor_state_packets[0])).payload).values
        let s = PicoDecoder.snapshot(devices: devices, state: state, online: true, lastSeenAgo: 0)

        var seen: [String: [String: Double?]] = [:]
        var names: [String: String] = [:]
        var texts: [String: [String: String?]] = [:]
        for b in s.batteries {
            names[b.key] = b.name
            seen[b.key] = ["soc_pct": b.socPct, "remaining_ah": b.remainingAh, "current_a": b.currentA,
                           "voltage_v": b.voltageV, "power_w": b.powerW, "time_remaining_s": b.timeRemainingS,
                           "capacity_ah": b.capacityAh]
            texts[b.key] = ["chemistry": b.chemistry]
        }
        for t in s.tanks {
            names[t.key] = t.name
            seen[t.key] = ["level_pct": t.levelPct, "volume_l": t.volumeL, "capacity_l": t.capacityL]
            texts[t.key] = ["fluid": t.fluid]
        }
        for t in s.temperatures { names[t.key] = t.name; seen[t.key] = ["temp_c": t.tempC] }
        for b in s.barometers {
            names[b.key] = b.name
            seen[b.key] = ["pressure_mbar": b.pressureMbar, "trend_mbar_h": b.trendMbarH]
        }
        for c in s.currents {
            names[c.key] = c.name
            seen[c.key] = ["current_a": c.currentA, "charge_ah": c.chargeAh]
        }
        for v in s.voltages { names[v.key] = v.name; seen[v.key] = ["voltage_v": v.voltageV] }

        XCTAssertEqual(Set(names.keys), Set(exp.devices.keys), "same devices")
        for (key, fields) in exp.devices {
            for (field, value) in fields {
                if field == "name" {
                    XCTAssertEqual(names[key], value.text, "\(key).name")
                } else if let n = value.number {
                    let got = try XCTUnwrap(seen[key]?[field] ?? nil, "\(key).\(field) missing")
                    XCTAssertEqual(got, n, accuracy: 0.0011, "\(key).\(field)")
                } else {
                    XCTAssertEqual(texts[key]?[field] ?? nil, value.text, "\(key).\(field)")
                }
            }
        }
        XCTAssertGreaterThan(s.batteries.first?.socPct ?? 0, 0)
    }
}
