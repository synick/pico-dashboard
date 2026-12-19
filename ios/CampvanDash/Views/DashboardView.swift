import SwiftUI

struct DashboardView: View {
    @Environment(DashStore.self) private var store
    @State private var arranging = false
    private var layouts: LayoutStore { .shared }

    private var s: Snapshot { store.snapshot }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                LinkBanner()
                ForEach(s.alarms) { AlarmRow(alarm: $0) }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    switch row {
                    case .wide(let t):
                        tileView(t)
                    case .pair(let tiles):
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(tiles) { tileView($0) }
                            if tiles.count == 1 { Color.clear.frame(maxWidth: .infinity) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Campvan")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    arranging = true
                } label: {
                    Label("Arrange tiles", systemImage: "square.grid.2x2")
                }
                .disabled(Tile.available(in: s).isEmpty)
            }
        }
        .sheet(isPresented: $arranging) { ArrangeTilesView() }
        .navigationDestination(for: HistoryTarget.self) { HistoryView(target: $0) }
        .refreshable { store.restart() }
    }

    private enum Row { case wide(Tile), pair([Tile]) }

    /// Wide tiles get a row each; the others go two to a row, in order.
    private var rows: [Row] {
        var out: [Row] = []
        var small: [Tile] = []
        func flush() {
            for i in stride(from: 0, to: small.count, by: 2) {
                out.append(.pair(Array(small[i..<min(i + 2, small.count)])))
            }
            small = []
        }
        for t in layouts.visible(.phone, s) {
            if t.isWide { flush(); out.append(.wide(t)) } else { small.append(t) }
        }
        flush()
        return out
    }

    @ViewBuilder private func tileView(_ t: Tile) -> some View {
        switch t.kind {
        case .battery:
            if let b = s.batteries.first(where: { $0.key == t.id }) { BatteryCard(battery: b) }
        case .bms:
            if let b = s.bms.first(where: { $0.key == t.id }) { BmsCard(battery: b) }
        case .tank:
            if let tank = s.tanks.first(where: { $0.key == t.id }) { TankTile(tank: tank) }
        case .temperature:
            if let tt = s.temperatures.first(where: { $0.key == t.id }) {
                MetricTile(title: tt.name, value: Fmt.num(tt.tempC, 1), unit: "°C",
                           icon: "thermometer.medium", metric: "\(tt.key).temp_c")
            }
        case .barometer:
            if let b = s.barometers.first(where: { $0.key == t.id }) {
                MetricTile(title: b.name, value: Fmt.num(b.pressureMbar, 1), unit: "mbar",
                           icon: "barometer", detail: Fmt.trend(b.trendMbarH),
                           metric: "\(b.key).pressure_mbar", defaultHours: 72)
            }
        case .currents:
            SectionCard(title: "Current sensors") {
                ForEach(s.currents) { c in
                    NavigationLink(value: HistoryTarget(metric: "\(c.key).current_a", title: c.name, unit: "A")) {
                        SensorLine(name: c.name, value: Fmt.num(c.currentA, 2, "A"),
                                   detail: c.powerW.map { Fmt.num($0, 0, "W") })
                    }
                }
            }
        case .voltages:
            SectionCard(title: "Voltages") {
                ForEach(s.voltages.filter { $0.connected != false && $0.voltageV != nil }) { v in
                    NavigationLink(value: HistoryTarget(metric: "\(v.key).voltage_v", title: v.name, unit: "V")) {
                        SensorLine(name: v.name, value: Fmt.num(v.voltageV, 2, "V"))
                    }
                }
            }
        }
    }
}

struct HistoryTarget: Hashable {
    var metric: String
    var title: String
    var unit: String
    var defaultHours: Double = 24
}

struct BatteryCard: View {
    let battery: Battery

    var body: some View {
        NavigationLink(value: HistoryTarget(metric: "\(battery.key).soc_pct", title: "\(battery.name) charge", unit: "%")) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Battery · \(battery.name)", systemImage: "battery.100percent.bolt")
                        .font(.headline)
                    Spacer()
                    Text(battery.chemistry?.uppercased() ?? "")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(Fmt.num(battery.socPct, 0)).font(.system(size: 56, weight: .semibold, design: .rounded))
                    Text("%").font(.title2).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Fmt.num(battery.remainingAh, 1)) / \(Fmt.num(battery.capacityAh, 0)) Ah")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ProgressView(value: min(max((battery.socPct ?? 0) / 100, 0), 1))
                    .tint(socColor)
                HStack {
                    stat("Voltage", Fmt.num(battery.voltageV, 2, "V"))
                    stat("Current", Fmt.num(battery.currentA, 2, "A"))
                    stat("Power", Fmt.num(battery.powerW, 0, "W"))
                    stat(battery.state == "charging" ? "To full" : "Time left",
                         Fmt.duration(battery.timeRemainingS))
                }
            }
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    private var socColor: Color {
        let v = battery.socPct ?? 0
        return v < 20 ? .red : v < 40 ? .orange : .green
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.callout.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TankTile: View {
    let tank: Tank

    var body: some View {
        NavigationLink(value: HistoryTarget(metric: "\(tank.key).level_pct", title: tank.name, unit: "%")) {
            VStack(alignment: .leading, spacing: 8) {
                Label(tank.name, systemImage: tank.fillsUp ? "drop.triangle" : "drop.fill")
                    .font(.subheadline).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(Fmt.num(tank.levelPct, 0)).font(.system(size: 34, weight: .semibold, design: .rounded))
                    Text("%").foregroundStyle(.secondary)
                }
                ProgressView(value: min(max((tank.levelPct ?? 0) / 100, 0), 1)).tint(color)
                Text("\(tank.fluidLabel) · \(Fmt.num(tank.volumeL, 0)) of \(Fmt.num(tank.capacityL, 0)) L")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    private var color: Color {
        let v = tank.levelPct ?? 0
        return tank.fillsUp ? (v > 85 ? .red : .blue) : (v < 15 ? .red : .blue)
    }
}

struct MetricTile: View {
    var title: String
    var value: String
    var unit: String
    var icon: String
    var detail: String = ""
    var metric: String
    var defaultHours: Double = 24

    var body: some View {
        NavigationLink(value: HistoryTarget(metric: metric, title: title, unit: unit, defaultHours: defaultHours)) {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: icon).font(.subheadline).lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(value).font(.system(size: 34, weight: .semibold, design: .rounded))
                    Text(unit).foregroundStyle(.secondary)
                }
                Text(detail.isEmpty ? " " : detail).font(.caption).foregroundStyle(.secondary)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}

struct SectionCard<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content
        }
        .buttonStyle(.plain)
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct SensorLine: View {
    var name: String
    var value: String
    var detail: String? = nil

    var body: some View {
        HStack {
            Text(name)
            Spacer()
            if let detail { Text(detail).foregroundStyle(.secondary).font(.callout.monospacedDigit()) }
            Text(value).font(.callout.monospacedDigit()).frame(minWidth: 70, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}
