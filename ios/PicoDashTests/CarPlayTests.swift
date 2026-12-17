import CarPlay
import XCTest
@testable import PicoDash

/// Checks what each CarPlay tab would show, without a CarPlay screen: the
/// delegate fills real CarPlay templates, and the tests read them back.
@MainActor
final class CarPlayTests: XCTestCase {

    // A snapshot shaped like pico-dash's /api/stats (recorded demo values).
    static let demo = """
    {"online": true,
     "batteries": [{"key": "battery.28", "name": "Main", "soc_pct": 91.7, "voltage_v": 13.24,
                    "current_a": -5.66, "power_w": -75.0, "remaining_ah": 181.67, "capacity_ah": 198.0,
                    "time_remaining_s": 78773, "ttg_direction": "discharge", "ttg_reserve_pct": 20.0}],
     "tanks": [{"key": "tank.29", "name": "TANK 1", "fluid": "fresh_water",
                "level_pct": 86.6, "volume_l": 39.0, "capacity_l": 45.0}],
     "temperatures": [{"key": "temperature.30", "name": "Cabin", "temp_c": 30.3}],
     "currents": [{"key": "current.10", "name": "Fridge", "current_a": 0.0, "power_w": 0.0},
                  {"key": "current.11", "name": "SCQ25T [0000] 2", "current_a": 0.0, "power_w": 0.0},
                  {"key": "current.22", "name": "Main Power", "current_a": -10.1, "power_w": -134.0},
                  {"key": "current.12", "name": "Solar Input", "current_a": -0.02, "power_w": -0.3}],
     "barometers": [{"key": "barometer.5", "pressure_mbar": 991.06, "trend_mbar_h": 1.04}]}
    """

    func snapshot(_ json: String = demo) throws -> Snapshot {
        try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))
    }

    func filled(_ s: Snapshot, _ status: DashStore.Status = .live) -> CarPlaySceneDelegate {
        let cp = CarPlaySceneDelegate()
        cp.update(s, status: status)
        return cp
    }

    func rows(_ t: CPInformationTemplate) -> [String] { t.items.map { "\($0.title ?? ""): \($0.detail ?? "")" } }

    func sections(_ t: CPListTemplate) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: t.sections.map { sec in
            (sec.header ?? "", sec.items.compactMap { $0 as? CPListItem }.map { "\($0.text ?? ""): \($0.detailText ?? "")" })
        })
    }

    // MARK: - Normal, live readings

    func testBatteryTabShowsTheMainReadings() throws {
        let cp = filled(try snapshot())
        XCTAssertEqual(rows(cp.battery), [
            "Main: 92 %",
            "Time to 20 %: 21 h 52 m",
            "Current: -5.7 A",
            "Power: -75 W",
            "Voltage: 13.24 V",
        ])
    }

    func testTanksTabNamesTheFluidAndVolume() throws {
        XCTAssertEqual(rows(filled(try snapshot()).tanks), ["TANK 1 (Fresh water): 87 % · 39 of 45 L"])
    }

    func testPowerTabListsNamedSensorsAndWeather() throws {
        let power = sections(filled(try snapshot()).power)
        XCTAssertEqual(power["Current sensors"], [
            "Fridge: 0.0 A · 0 W",
            "Main Power: -10.1 A · -134 W",
            "Solar Input: 0.0 A · 0 W",          // -0.02 A shows as 0.0, not -0.0
        ])
        XCTAssertEqual(power["Temperature and weather"], [
            "Cabin: 30.3 °C",
            "Air pressure: 991 mbar, rising 1.0 mbar/h",
        ])
    }

    func testUnusedPortsAreLeftOut() throws {
        let all = sections(filled(try snapshot()).power).values.joined()
        XCTAssertFalse(all.contains { $0.contains("[0000]") }, "an unnamed, unused shunt port was shown")
    }

    func testChargingBatteryShowsTimeToFull() throws {
        let json = Self.demo
            .replacingOccurrences(of: "\"discharge\"", with: "\"charge\"")
            .replacingOccurrences(of: "\"current_a\": -5.66", with: "\"current_a\": 11.9")
            .replacingOccurrences(of: "\"time_remaining_s\": 78773", with: "\"time_remaining_s\": 5400")
        let r = rows(filled(try snapshot(json)).battery)
        XCTAssertTrue(r.contains("Time to full: 1 h 30 m"), "\(r)")
        XCTAssertTrue(r.contains("Current: +11.9 A"), "\(r)")
    }

    // MARK: - When something is wrong

    func testPicoOfflineIsSaidFirst() throws {
        let s = try snapshot(Self.demo.replacingOccurrences(of: "\"online\": true", with: "\"online\": false"))
        let cp = filled(s)
        XCTAssertEqual(rows(cp.battery).first, "Pico: offline: last known values")
        XCTAssertEqual(rows(cp.tanks).first, "Pico: offline: last known values")
    }

    func testDashboardUnreachableIsSaidFirst() throws {
        let cp = filled(try snapshot(), .failed("Can't reach the dashboard."))
        XCTAssertEqual(rows(cp.battery).first, "Not connected: Open Pico Dash on your phone")
        XCTAssertEqual(rows(cp.tanks).first, "Not connected: Open Pico Dash on your phone")
        XCTAssertEqual(rows(cp.battery).dropFirst().first, "Main: 92 %", "last readings should stay visible")
    }

    func testStartingUpSaysConnectingNotFailed() {
        let cp = filled(Snapshot(), .connecting)
        XCTAssertEqual(rows(cp.battery), ["Connecting: to your dashboard…"])
    }

    func testNoAddressYetSaysWhatToDo() {
        let cp = filled(Snapshot(), .idle)
        XCTAssertEqual(rows(cp.battery), ["Not connected: Open Pico Dash on your phone"])
        XCTAssertTrue(cp.power.sections.isEmpty)
    }

    func testNothingSetUpOnThePico() {
        var s = Snapshot(); s.online = true
        let cp = filled(s)
        XCTAssertEqual(rows(cp.battery), ["No battery: set up on the Pico"])
        XCTAssertEqual(rows(cp.tanks), ["No tanks: set up on the Pico"])
        XCTAssertTrue(cp.power.sections.isEmpty, "Power shows its empty-screen message instead")
    }

    func testMissingTrendLeavesNoDanglingComma() throws {
        let s = try snapshot(Self.demo.replacingOccurrences(of: ", \"trend_mbar_h\": 1.04", with: ""))
        XCTAssertEqual(sections(filled(s).power)["Temperature and weather"]?.last, "Air pressure: 991 mbar")
    }

    func testSmallTrendIsSteadyLikeTheDashboard() throws {
        let s = try snapshot(Self.demo.replacingOccurrences(of: "1.04", with: "0.32"))
        XCTAssertEqual(sections(filled(s).power)["Temperature and weather"]?.last, "Air pressure: 991 mbar, steady")
    }

    // MARK: - CarPlay's own limits

    func testManyTanksStayWithinCarPlaysLimit() throws {
        let tanks = (1...15).map {
            "{\"key\": \"tank.\($0)\", \"name\": \"Tank \($0)\", \"fluid\": \"fuel\", \"level_pct\": 50, \"volume_l\": 20, \"capacity_l\": 40}"
        }.joined(separator: ",")
        let s = try snapshot("{\"online\": false, \"tanks\": [\(tanks)]}")
        let cp = filled(s)
        XCTAssertEqual(cp.tanks.items.count, CPInformationTemplate.maximumItems)
        XCTAssertEqual(rows(cp.tanks).first, "Pico: offline: last known values", "the warning must not be cut off")
    }

    func testListStaysWithinCarPlaysLimit() throws {
        let cp = filled(try snapshot())
        let count = cp.power.sections.reduce(0) { $0 + $1.items.count }
        XCTAssertLessThanOrEqual(count, CPListTemplate.maximumItemCount)
        XCTAssertLessThanOrEqual(cp.power.sections.count, CPListTemplate.maximumSectionCount)
    }

    // MARK: - Updates reach CarPlay

    func testStatusChangesReachCarPlayWithoutNewReadings() {
        let store = DashStore.shared
        let before = store.status
        var seen: [DashStore.Status] = []
        let id = store.observe { _ in seen.append(store.status) }
        defer { store.stopObserving(id); store.status = before }
        store.status = .live
        store.status = .failed("Can't reach the dashboard.")
        XCTAssertEqual(seen.last, .failed("Can't reach the dashboard."),
                       "CarPlay would keep showing old readings as if connected")
    }
}
