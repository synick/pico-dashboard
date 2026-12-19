import CarPlay
import UIKit

/// CarPlay "driving task" scene: the van's readings as tiles (iOS 26+; a
/// list before that), chosen and ordered on the phone. Touching a tile opens
/// its last 24 hours. An alert offers Snooze / Dismiss when an alarm goes off.
///
/// Driving-task apps may only use Apple's templates, at most two levels deep,
/// and should not update the screen too often, so lists refresh every 3 s.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?
    private let vanList = CPListTemplate(title: "Van", sections: [])
    private let alarmList = CPListTemplate(title: "Alarms", sections: [])
    private var lastRender = Date.distantPast
    private var currentTiles: [CarTile] = []
    private var tileRows: [CPListImageRowItem] = []
    /// The cards shown, in tile order (CPListImageRowItemCardElement, iOS 26+).
    private var tileCards: [NSObject] = []
    private var lastStatus: String?
    private var detailTile: CarTile?
    private var detailTemplate: CPListTemplate?
    private var detailPoints: [[Double]]?
    private var detailMessage: String?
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
        var status: String?

        if store.link != .live {
            vanList.emptyViewTitleVariants = [store.link == .notConfigured
                ? "Set the server address in the app" : "Can't reach the van"]
        } else if !s.online {
            status = "offline"
            sections.append(CPListSection(items: [item("Monitor offline", "Server can't hear the van's monitor",
                                                       "exclamationmark.triangle")]))
        }

        // The order and choice of tiles come from the phone (Arrange tiles).
        if #available(iOS 26.0, *) {
            let before = tileRows
            sections += tileSections(s)
            // Same rows and status: the pictures were swapped in place, so
            // leave the list alone rather than reload it under a touch.
            let same = status == lastStatus && before.count == tileRows.count
                && zip(before, tileRows).allSatisfy { $0 === $1 }
            lastStatus = status
            if !same || tileRows.isEmpty { vanList.updateSections(sections) }
        } else {
            let rows: [CPListItem] = LayoutStore.shared.visible(.carPlay, s).flatMap { carPlayItems($0, s) }
            if !rows.isEmpty { sections.append(CPListSection(items: rows)) }
            vanList.updateSections(sections)
        }
        refreshDetail()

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

    // MARK: - Tiles (iOS 26+)

    /// Card tiles, up to CPMaximumNumberOfGridImages per row, wrapping onto
    /// more lines. Touching one opens its detail screen.
    ///
    /// The name and detail line are drawn into the picture: in full-height
    /// cards CarPlay lays its own title over the image, on top of the value.
    /// While the same tiles are showing, only the pictures that changed are
    /// swapped, so the rows (and a touch on them) are never rebuilt under you.
    @available(iOS 26.0, *)
    private func tileSections(_ s: Snapshot) -> [CPListSection] {
        let old = currentTiles
        let tiles = CarTile.build(s)
        currentTiles = tiles
        guard !tiles.isEmpty else { tileRows = []; tileCards = []; return [] }
        let size = CPListImageRowItemCardElement.maximumFullHeightImageSize
        let scale = carScale

        if tiles.map(\.id) == old.map(\.id), let shown = tileCards as? [CPListImageRowItemCardElement],
           shown.count == tiles.count, !tileRows.isEmpty {
            for (i, t) in tiles.enumerated() where t != old[i] {
                shown[i].image = CarPlayArt.tileImage(t, size: size, scale: scale)
                shown[i].setLabel(t)
            }
            return tileRowsSections
        }

        let perRow = max(1, Int(CPMaximumNumberOfGridImages))
        var rows: [CPListImageRowItem] = []
        var cards: [CPListImageRowItemCardElement] = []
        for start in stride(from: 0, to: tiles.count, by: perRow) {
            let range = start..<min(start + perRow, tiles.count)
            let chunk = range.map { i -> CPListImageRowItemCardElement in
                let t = tiles[i]
                let card = CPListImageRowItemCardElement(image: CarPlayArt.tileImage(t, size: size, scale: scale),
                                                         showsImageFullHeight: true, title: nil,
                                                         subtitle: nil, tintColor: nil)
                card.setLabel(t)
                return card
            }
            cards += chunk
            let row = CPListImageRowItem(text: nil, cardElements: chunk, allowsMultipleLines: true)
            // Look the tile up when touched, so it is the current one.
            row.listImageRowHandler = { [weak self] _, index, done in
                guard let self else { return done() }
                let i = start + index
                if range.contains(i), self.currentTiles.indices.contains(i) {
                    self.showDetail(self.currentTiles[i])
                }
                done()
            }
            rows.append(row)
        }
        tileRows = rows
        tileCards = cards
        return tileRowsSections
    }

    private var tileRowsSections: [CPListSection] { [CPListSection(items: tileRows)] }

    /// A wide chart for the detail header, as big as CarPlay allows.
    @available(iOS 26.4, *)
    private static var headerChartSize: CGSize {
        let aspect: CGFloat = 1.8   // the widest a thumbnail keeps
        if #available(iOS 27.0, *) {
            let s = CPThumbnailImage.maximumImageSize(forAspectRatio: aspect)
            if s.width > 50 { return s }
        }
        return CGSize(width: 396, height: 220)
    }

    private var carScale: CGFloat {
        let s = interfaceController?.carTraitCollection.displayScale ?? 2
        return s > 0 ? s : 2
    }

    // MARK: - Tile detail: the last 24 hours

    @available(iOS 26.0, *)
    private func showDetail(_ t: CarTile) {
        guard let ic = interfaceController else { return }
        let detail = CPListTemplate(title: t.name, sections: [])
        detailTile = t
        detailTemplate = detail
        detailPoints = nil
        detailMessage = "Loading the last 24 hours…"
        // Push first: updateDetail drops a screen that isn't on the stack.
        ic.pushTemplate(detail, animated: true) { [weak self] _, _ in self?.updateDetail() }
        updateDetail(pushing: true)
        let metric = t.metric
        Task { [weak self] in
            do {
                let h = try await DashStore.shared.history(key: metric, hours: 24, points: 240)
                guard let self, self.detailTile?.id == t.id else { return }
                self.detailPoints = h.points
                self.detailMessage = h.points.count < 2 ? "No history yet for the last 24 hours." : nil
            } catch {
                guard let self, self.detailTile?.id == t.id else { return }
                self.detailMessage = DashStore.shared.isDirect
                    ? "History needs the companion server."
                    : "Couldn't load history: \(error.localizedDescription)"
            }
            self?.updateDetail()
        }
    }

    /// Keep the open detail screen's "Now" value current.
    private func refreshDetail() {
        guard #available(iOS 26.0, *), let t = detailTile,
              let fresh = currentTiles.first(where: { $0.id == t.id }), fresh != t else { return }
        detailTile = fresh
        updateDetail()
    }

    @available(iOS 26.0, *)
    private func updateDetail(pushing: Bool = false) {
        guard let t = detailTile, let detail = detailTemplate,
              pushing || interfaceController?.templates.contains(where: { $0 === detail }) ?? true else {
            detailTile = nil; detailTemplate = nil
            return
        }
        var caption = "Last 24 hours"
        var range: String?
        if let pts = detailPoints, let st = SeriesStats(pts) {
            range = "Low \(Fmt.num(st.low, 1)), high \(Fmt.num(st.high, 1)) \(t.chartUnit)"
            caption += " · " + range!.lowercased()
        }
        func art(_ size: CGSize) -> UIImage {
            if let pts = detailPoints, pts.count >= 2 {
                return CarPlayArt.chartImage(pts, unit: t.chartUnit, color: t.color, size: size, scale: carScale)
            }
            return CarPlayArt.messageImage(detailMessage ?? "", size: size, scale: carScale)
        }
        var top: [CPListSection] = []
        if #available(iOS 26.4, *) {
            // The biggest picture CarPlay lets a driving app show: a wide
            // header above the list (no app may draw the whole screen).
            let thumb = CPThumbnailImage(image: art(Self.headerChartSize))
            detail.listHeader = CPListTemplateDetailsHeader(thumbnail: thumb, title: "Last 24 hours",
                                                            subtitle: range, actionButtons: [])
        } else {
            // Before that, the largest is a square grid element.
            let image = art(CPListImageRowItemGridElement.maximumImageSize)
            top = [CPListSection(items: [CPListImageRowItem(text: caption,
                gridElements: [CPListImageRowItemGridElement(image: image)], allowsMultipleLines: false)])]
        }
        var rows: [CPListItem] = [CPListItem(text: "Now: \(t.value) \(t.unit)", detailText: t.detail,
                                             image: UIImage(systemName: t.symbol))]
        if let pts = detailPoints, let st = SeriesStats(pts) {
            rows.append(CPListItem(text: "24 h low: \(Fmt.num(st.low, 1)) \(t.chartUnit)", detailText: nil,
                                   image: UIImage(systemName: "arrow.down")))
            rows.append(CPListItem(text: "24 h high: \(Fmt.num(st.high, 1)) \(t.chartUnit)", detailText: nil,
                                   image: UIImage(systemName: "arrow.up")))
            rows.append(CPListItem(text: "Average: \(Fmt.num(st.average, 1)) \(t.chartUnit)", detailText: nil,
                                   image: UIImage(systemName: "equal")))
        }
        detail.updateSections(top + [CPListSection(items: rows)])
    }

    private func carPlayItems(_ t: Tile, _ s: Snapshot) -> [CPListItem] {
        switch t.kind {
        case .battery:
            return s.batteries.filter { $0.key == t.id }.map { b in
                item("\(b.name) \(Fmt.num(b.socPct, 0))%",
                     "\(Fmt.num(b.voltageV, 2, "V")) · \(Fmt.num(b.currentA, 1, "A")) · \(Fmt.duration(b.timeRemainingS)) left",
                     batterySymbol(b.socPct))
            }
        case .bms:
            return s.bms.filter { $0.key == t.id }.map { b in
                item("\(b.name) \(Fmt.num(b.socPct, 0))%",
                     b.online ? "\(Fmt.num(b.voltageV, 2, "V")) · \(Fmt.num(b.currentA, 1, "A"))"
                              : "No Bluetooth reading",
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
