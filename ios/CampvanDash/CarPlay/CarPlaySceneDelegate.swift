import CarPlay
import UIKit

/// CarPlay "driving task" scene: read-only lists of the van's readings, plus
/// an alert with Snooze / Dismiss when an alarm goes off.
///
/// Driving-task apps may only use Apple's templates, at most two levels deep,
/// and should not update the screen too often, so lists refresh every 3 s.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private let vanList = CPListTemplate(title: "Van", sections: [])
    private let alarmList = CPListTemplate(title: "Alarms", sections: [])
    private var lastRender = Date.distantPast
    private var pending: Task<Void, Never>?
    private var store: DashStore { .shared }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        vanList.tabImage = UIImage(systemName: "gauge.with.dots.needle.67percent")
        vanList.emptyViewTitleVariants = ["Connecting…"]
        alarmList.tabImage = UIImage(systemName: "bell")
        alarmList.emptyViewTitleVariants = ["No active alarms"]

        let tabs = CPTabBarTemplate(templates: [vanList, alarmList])
        interfaceController.setRootTemplate(tabs, animated: false, completion: nil)

        store.onSnapshot.append { [weak self] _ in self?.scheduleRender() }
        LayoutStore.shared.onChange.append { [weak self] in self?.render() }
        store.onNewAlarms.append { [weak self] alarms in self?.present(alarms) }
        store.start()
        render()
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        self.interfaceController = nil
        pending?.cancel()
    }

    // MARK: - Rendering

    private func scheduleRender() {
        guard interfaceController != nil, pending == nil else { return }
        let wait = max(0, 3 - Date().timeIntervalSince(lastRender))
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            self.render()
        }
    }

    private func render() {
        lastRender = Date()
        let s = store.snapshot
        var sections: [CPListSection] = []

        if store.link != .live {
            vanList.emptyViewTitleVariants = [store.link == .notConfigured
                ? "Set the server address in the app" : "Can't reach the van"]
        } else if !s.online {
            sections.append(CPListSection(items: [item("Monitor offline", "Server can't hear the van's monitor",
                                                       "exclamationmark.triangle")]))
        }

        // The order and choice of rows come from the phone (Arrange tiles).
        // Rows have no tap handlers: the van list is display-only.
        let rows: [CPListItem] = LayoutStore.shared.visible(.carPlay, s).flatMap { carPlayItems($0, s) }
        if !rows.isEmpty { sections.append(CPListSection(items: rows)) }

        vanList.updateSections(sections)

        let alarms = s.alarms.map { a -> CPListItem in
            let li = item(a.label, "Now \(Fmt.num(a.value, 1, a.unit ?? ""))", "bell.badge.fill")
            li.handler = { [weak self] _, done in
                self?.present([a])
                done()
            }
            return li
        }
        alarmList.updateSections(alarms.isEmpty ? [] : [CPListSection(items: alarms)])
        alarmList.tabTitle = alarms.isEmpty ? "Alarms" : "Alarms (\(alarms.count))"
    }

    private func carPlayItems(_ t: Tile, _ s: Snapshot) -> [CPListItem] {
        switch t.kind {
        case .battery:
            return s.batteries.filter { $0.key == t.id }.map { b in
                item("\(b.name) \(Fmt.num(b.socPct, 0))%",
                     "\(Fmt.num(b.voltageV, 2, "V")) · \(Fmt.num(b.currentA, 1, "A")) · \(Fmt.duration(b.timeRemainingS)) left",
                     batterySymbol(b.socPct))
            }
        case .tank:
            return s.tanks.filter { $0.key == t.id }.map { tk in
                item("\(tk.name) \(Fmt.num(tk.levelPct, 0))%",
                     "\(tk.fluidLabel) · \(Fmt.num(tk.volumeL, 0)) of \(Fmt.num(tk.capacityL, 0)) L",
                     tk.fillsUp ? "drop.triangle" : "drop.fill")
            }
        case .temperature:
            return s.temperatures.filter { $0.key == t.id }.map {
                item("\($0.name) \(Fmt.num($0.tempC, 1, "°C"))", nil, "thermometer.medium")
            }
        case .barometer:
            return s.barometers.filter { $0.key == t.id }.map {
                item(Fmt.num($0.pressureMbar, 0, "mbar"), Fmt.trend($0.trendMbarH), "barometer")
            }
        case .currents:
            return s.currents.map {
                item("\($0.name) \(Fmt.num($0.currentA, 1, "A"))", $0.powerW.map { Fmt.num($0, 0, "W") }, "bolt.horizontal")
            }
        case .voltages:
            return s.voltages.filter { $0.connected != false && $0.voltageV != nil }.map {
                item("\($0.name) \(Fmt.num($0.voltageV, 2, "V"))", nil, "powerplug")
            }
        }
    }

    private func item(_ text: String, _ detail: String?, _ symbol: String) -> CPListItem {
        CPListItem(text: text, detailText: detail, image: UIImage(systemName: symbol))
    }

    private func batterySymbol(_ soc: Double?) -> String {
        switch soc ?? 0 {
        case ..<15: "battery.0percent"
        case ..<40: "battery.25percent"
        case ..<65: "battery.50percent"
        case ..<90: "battery.75percent"
        default: "battery.100percent"
        }
    }

    // MARK: - Alarm alert

    private func present(_ alarms: [ActiveAlarm]) {
        guard let ic = interfaceController, let a = alarms.first else { return }
        let close: (CPAlertAction) -> Void = { _ in ic.dismissTemplate(animated: true, completion: nil) }
        let alert = CPAlertTemplate(
            titleVariants: [a.label, "Van alarm"],
            actions: [
                CPAlertAction(title: "Snooze 30 m", style: .default) { [weak self] act in
                    Task { try? await self?.store.snooze(a.id, minutes: 30) }
                    close(act)
                },
                CPAlertAction(title: "Dismiss", style: .destructive) { [weak self] act in
                    Task { try? await self?.store.dismiss(a.id) }
                    close(act)
                },
                CPAlertAction(title: "Close", style: .cancel, handler: close),
            ])
        if ic.presentedTemplate != nil {
            ic.dismissTemplate(animated: false) { _, _ in ic.presentTemplate(alert, animated: true, completion: nil) }
        } else {
            ic.presentTemplate(alert, animated: true, completion: nil)
        }
    }
}
