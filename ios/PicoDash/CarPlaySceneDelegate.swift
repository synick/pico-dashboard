import CarPlay

/// CarPlay "driving task" screens: Battery, Tanks and Power tabs, refreshed
/// with every update from pico-dash. Driving-task apps may only use the
/// standard templates (information, list, grid, tab bar), so the readings
/// are shown as labelled values rather than the web dashboard itself.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private var observer: UUID?

    let battery = CPInformationTemplate(title: "Battery", layout: .twoColumn, items: [], actions: [])
    let tanks = CPInformationTemplate(title: "Tanks", layout: .leading, items: [], actions: [])
    let power = CPListTemplate(title: "Power", sections: [])

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        battery.tabImage = UIImage(systemName: "battery.75percent")
        tanks.tabImage = UIImage(systemName: "drop.fill")
        power.tabImage = UIImage(systemName: "bolt.fill")
        power.emptyViewTitleVariants = ["No readings yet"]
        power.emptyViewSubtitleVariants = ["Open Pico Dash on your phone and enter your dashboard's address."]
        let tabs = CPTabBarTemplate(templates: [battery, tanks, power])
        interfaceController.setRootTemplate(tabs, animated: false, completion: nil)
        DashStore.shared.start()
        observer = DashStore.shared.observe { [weak self] snap in self?.update(snap, status: DashStore.shared.status) }
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        if let observer { DashStore.shared.stopObserving(observer) }
        observer = nil
        self.interfaceController = nil
    }

    /// Fills the three tabs. Called on every new reading and status change.
    func update(_ s: Snapshot, status: DashStore.Status) {
        let offline: [CPInformationItem]
        switch status {
        case .live:
            offline = s.online ? [] : [CPInformationItem(title: "Pico", detail: "offline: last known values")]
        case .connecting:
            offline = [CPInformationItem(title: "Connecting", detail: "to your dashboard…")]
        case .idle, .failed:
            offline = [CPInformationItem(title: "Not connected", detail: "Open Pico Dash on your phone")]
        }

        // Battery: the first battery in full, any others as one line each.
        var b: [CPInformationItem] = offline
        if let first = s.batteries.first {
            b += [
                CPInformationItem(title: first.name, detail: Fmt.num(first.soc_pct, 0) + " %"),
                CPInformationItem(title: Fmt.timeLabel(first), detail: Fmt.duration(first.time_remaining_s)),
                CPInformationItem(title: "Current", detail: Fmt.signed(first.current_a, 1) + " A"),
                CPInformationItem(title: "Power", detail: Fmt.signed(first.power_w, 0) + " W"),
                CPInformationItem(title: "Voltage", detail: Fmt.num(first.voltage_v, 2) + " V"),
            ]
            b += s.batteries.dropFirst().map {
                CPInformationItem(title: $0.name, detail: "\(Fmt.num($0.soc_pct, 0)) % · \(Fmt.num($0.voltage_v, 2)) V")
            }
        } else if status == .live {
            b.append(CPInformationItem(title: "No battery", detail: "set up on the Pico"))
        }
        battery.items = Array(b.prefix(CPInformationTemplate.maximumItems))

        var t: [CPInformationItem] = offline + s.tanks.map {
            CPInformationItem(title: "\($0.name) (\(Fmt.fluid($0.fluid)))",
                              detail: "\(Fmt.num($0.level_pct, 0)) % · \(Fmt.num($0.volume_l, 0)) of \(Fmt.num($0.capacity_l, 0)) L")
        }
        if s.tanks.isEmpty && status == .live { t.append(CPInformationItem(title: "No tanks", detail: "set up on the Pico")) }
        tanks.items = Array(t.prefix(CPInformationTemplate.maximumItems))

        let shunts = s.namedCurrents.map {
            CPListItem(text: $0.name, detailText: "\(Fmt.signed($0.current_a, 1)) A · \(Fmt.signed($0.power_w, 0)) W")
        }
        let weather = s.temperatures.map { CPListItem(text: $0.name, detailText: Fmt.num($0.temp_c, 1) + " °C") }
            + s.barometers.map { b in
                let trend = Fmt.trend(b)
                return CPListItem(text: "Air pressure", detailText: Fmt.num(b.pressure_mbar, 0) + " mbar" + (trend.isEmpty ? "" : ", " + trend))
            }
        var sections: [CPListSection] = []
        if !shunts.isEmpty { sections.append(CPListSection(items: shunts, header: "Current sensors", sectionIndexTitle: nil)) }
        if !weather.isEmpty { sections.append(CPListSection(items: weather, header: "Temperature and weather", sectionIndexTitle: nil)) }
        power.updateSections(sections)
    }
}

extension CPInformationTemplate {
    /// CarPlay shows at most this many items on an information template.
    static let maximumItems = 10
}
