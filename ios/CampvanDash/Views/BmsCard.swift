import SwiftUI

/// A battery read over Bluetooth from its own BMS (Enerdrive B-TEC and other
/// Topband batteries): charge, power, temperature, cycles and each cell.
struct BmsCard: View {
    let battery: BmsBattery

    var body: some View {
        NavigationLink(value: HistoryTarget(metric: "\(battery.key).soc_pct",
                                            title: "\(battery.name) charge", unit: "%")) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("\(battery.name) · Bluetooth", systemImage: "battery.100percent.bolt")
                        .font(.headline)
                    Spacer()
                    Text(battery.online ? "LIVE" : "NO READING")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(battery.online ? .green : .orange)
                }

                if !battery.problems.isEmpty {
                    Label(battery.problems.joined(separator: ", "), systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                }

                HStack(alignment: .firstTextBaseline) {
                    Text(Fmt.num(battery.socPct, 0)).font(.system(size: 56, weight: .semibold, design: .rounded))
                    Text("%").font(.title2).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Fmt.num(battery.remainingAh, 1)) / \(Fmt.num(battery.fullAh, 0)) Ah")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ProgressView(value: min(max((battery.socPct ?? 0) / 100, 0), 1)).tint(socColor)

                HStack {
                    stat("Voltage", Fmt.num(battery.voltageV, 2, "V"))
                    stat("Current", Fmt.num(battery.currentA, 2, "A"))
                    stat("Power", Fmt.num(battery.powerW, 0, "W"))
                    stat((battery.currentA ?? 0) > 0 ? "To full" : "Time left", Fmt.duration(battery.timeRemainingS))
                }
                HStack {
                    stat("Temperature", Fmt.num(battery.tempC, 0, "°C"))
                    stat("Cycles", battery.cycles.map(String.init) ?? "–")
                    stat("Cell spread", Fmt.num(battery.cellDeltaMv, 0, "mV"))
                    if let h = battery.healthPct { stat("Health", Fmt.num(h, 0, "%")) } else { Spacer() }
                }

                if !battery.cellsV.isEmpty { cells }

                if !battery.online {
                    Text(offlineText).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding()
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            .opacity(battery.online ? 1 : 0.7)
        }
        .buttonStyle(.plain)
    }

    /// One bar per cell. The lowest cell is orange and the highest blue when
    /// they differ by more than 20 mV, the point where balancing matters.
    private var cells: some View {
        let lo = battery.cellsV.min() ?? 0, hi = battery.cellsV.max() ?? 0
        let spread = (hi - lo) * 1000
        return VStack(alignment: .leading, spacing: 6) {
            Text("Cells").font(.caption2).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(Array(battery.cellsV.enumerated()), id: \.offset) { i, v in
                    VStack(spacing: 4) {
                        GeometryReader { g in
                            // LiFePO4 cells: 2.8 V empty to 3.65 V full.
                            let f = min(max((v - 2.8) / (3.65 - 2.8), 0.02), 1)
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 4).fill(Color(.tertiarySystemFill))
                                RoundedRectangle(cornerRadius: 4).fill(cellColor(v, lo: lo, hi: hi, spread: spread))
                                    .frame(height: g.size.height * f)
                            }
                        }
                        .frame(height: 36)
                        Text(Fmt.num(v, 3)).font(.caption2.monospacedDigit())
                        Text("\(i + 1)").font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func cellColor(_ v: Double, lo: Double, hi: Double, spread: Double) -> Color {
        guard spread > 20 else { return .green }
        return v == lo ? .orange : v == hi ? .blue : .green
    }

    private var offlineText: String {
        var t = battery.ageS.map { "Last reading \(Fmt.duration($0)) ago." } ?? "No reading yet."
        if let e = battery.error { t += " \(e)" }
        return t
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
