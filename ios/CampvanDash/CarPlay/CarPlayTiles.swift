import SwiftUI
import Charts
import UIKit
import CarPlay

/// One tile on the CarPlay dashboard: a reading, the picture drawn for it,
/// and the history metric its detail screen charts.
struct CarTile: Equatable {
    var id: String
    var name: String
    var value: String
    var unit: String
    var detail: String
    var symbol: String
    var color: Color
    /// 0...1 for a bar under the value (charge, tank level), nil for none.
    var fraction: Double?
    /// History metric for the 24 h chart, e.g. "battery.28.soc_pct".
    var metric: String
    var chartUnit: String

    static func == (a: CarTile, b: CarTile) -> Bool {
        a.id == b.id && a.value == b.value && a.detail == b.detail && a.fraction == b.fraction && a.color == b.color
    }

    /// The tiles to show, in the order and selection made on the phone
    /// (Arrange tiles → CarPlay). Sensor sections become one tile per sensor.
    @MainActor
    static func build(_ s: Snapshot) -> [CarTile] {
        LayoutStore.shared.visible(.carPlay, s).flatMap { tiles(for: $0, in: s) }
    }

    /// Colour for a reading with no value: grey, so a gap never looks like an alarm.
    static let noData = Color.gray

    /// The detail line's parts, each kept on one line ("21 h 52 m left" never
    /// splits into "21 h" / "52 m left"); the line wraps only between parts.
    static func detailLine(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }
            .joined(separator: " · ")
    }

    static func tiles(for t: Tile, in s: Snapshot) -> [CarTile] {
        switch t.kind {
        case .battery:
            return s.batteries.filter { $0.key == t.id }.map { b in
                let time = b.timeRemainingS.flatMap { $0 > 0 ? $0 : nil }
                    .map { Fmt.duration($0) + (b.state == "charging" ? " to full" : " left") }
                let detail = detailLine([b.voltageV.map { Fmt.num($0, 2, "V") },
                                         b.currentA.map { Fmt.num($0, 1, "A") }, time])
                guard let soc = b.socPct else {
                    return CarTile(id: b.key, name: b.name, value: "–", unit: "%",
                                   detail: detail.isEmpty ? "No reading" : detail,
                                   symbol: "battery.0percent", color: noData, fraction: nil,
                                   metric: "\(b.key).soc_pct", chartUnit: "%")
                }
                return CarTile(id: b.key, name: b.name, value: Fmt.num(soc, 0), unit: "%",
                               detail: detail, symbol: "battery.100percent.bolt",
                               color: soc < 20 ? .red : soc < 40 ? .orange : .green,
                               fraction: soc / 100, metric: "\(b.key).soc_pct", chartUnit: "%")
            }
        case .bms:
            return s.bms.filter { $0.key == t.id }.map { b in
                let soc = b.socPct
                let detail: String
                let color: Color
                if !b.online {
                    // The server keeps the last reading: show it, greyed, with its age.
                    let age = b.ageS.flatMap { $0 > 0 ? Fmt.duration($0) : nil }
                    detail = age.map { "No Bluetooth reading for \($0)" } ?? "No Bluetooth reading"
                    color = noData
                } else if !b.problems.isEmpty {
                    detail = "⚠︎ " + b.problems.joined(separator: ", ")
                    color = .red
                } else {
                    detail = detailLine([b.voltageV.map { Fmt.num($0, 2, "V") },
                                         b.currentA.map { Fmt.num($0, 1, "A") },
                                         b.cellDeltaMv.map { "cells ±\(Fmt.num($0, 0)) mV" }])
                    color = soc.map { $0 < 20 ? .red : $0 < 40 ? .orange : .green } ?? noData
                }
                return CarTile(id: b.key, name: b.name, value: Fmt.num(soc, 0), unit: "%",
                               detail: detail, symbol: "battery.100percent.bolt", color: color,
                               fraction: soc.map { $0 / 100 }, metric: "\(b.key).soc_pct", chartUnit: "%")
            }
        case .tank:
            return s.tanks.filter { $0.key == t.id }.map { tk in
                let volume = tk.volumeL != nil && tk.capacityL != nil
                    ? "\(Fmt.num(tk.volumeL, 0)) of \(Fmt.num(tk.capacityL, 0)) L" : nil
                let detail = detailLine([tk.fluidLabel, volume])
                guard let v = tk.levelPct else {
                    return CarTile(id: tk.key, name: tk.name, value: "–", unit: "%", detail: detail,
                                   symbol: tk.fillsUp ? "drop.triangle" : "drop.fill", color: noData,
                                   fraction: nil, metric: "\(tk.key).level_pct", chartUnit: "%")
                }
                let warn = tk.fillsUp ? v > 85 : v < 15
                return CarTile(id: tk.key, name: tk.name, value: Fmt.num(v, 0), unit: "%", detail: detail,
                               symbol: tk.fillsUp ? "drop.triangle" : "drop.fill",
                               color: warn ? .red : .blue, fraction: v / 100,
                               metric: "\(tk.key).level_pct", chartUnit: "%")
            }
        case .temperature:
            return s.temperatures.filter { $0.key == t.id }.map {
                CarTile(id: $0.key, name: $0.name, value: Fmt.num($0.tempC, 1), unit: "°C",
                        detail: $0.tempC == nil ? "No reading" : "Temperature",
                        symbol: "thermometer.medium", color: $0.tempC == nil ? noData : .orange, fraction: nil,
                        metric: "\($0.key).temp_c", chartUnit: "°C")
            }
        case .barometer:
            return s.barometers.filter { $0.key == t.id }.map {
                CarTile(id: $0.key, name: $0.name, value: Fmt.num($0.pressureMbar, 0), unit: "mbar",
                        detail: $0.pressureMbar == nil ? "No reading" : detailLine([Fmt.trend($0.trendMbarH)]),
                        symbol: "barometer", color: $0.pressureMbar == nil ? noData : .teal, fraction: nil,
                        metric: "\($0.key).pressure_mbar", chartUnit: "mbar")
            }
        case .currents:
            return s.currents.map { c in
                CarTile(id: c.key, name: c.name, value: Fmt.num(c.currentA, 1), unit: "A",
                        detail: c.currentA == nil ? "No reading" : c.powerW.map { Fmt.num($0, 0, "W") } ?? "Current",
                        symbol: "bolt.horizontal", color: c.currentA == nil ? noData : .yellow, fraction: nil,
                        metric: "\(c.key).current_a", chartUnit: "A")
            }
        case .voltages:
            return s.voltages.filter { $0.connected != false && $0.voltageV != nil }.map { v in
                CarTile(id: v.key, name: v.name, value: Fmt.num(v.voltageV, 2), unit: "V", detail: "Voltage",
                        symbol: "powerplug", color: .purple, fraction: nil,
                        metric: "\(v.key).voltage_v", chartUnit: "V")
            }
        }
    }
}

// MARK: - Drawing

/// Draws tile faces and charts as images, since CarPlay templates only take
/// images and text. Sizes come from CarPlay; `scale` from the car's screen.
@MainActor
enum CarPlayArt {
    static func tileImage(_ t: CarTile, size: CGSize, scale: CGFloat) -> UIImage {
        render(TileFace(tile: t).frame(width: size.width, height: size.height), scale: scale)
    }

    static func chartImage(_ points: [[Double]], unit: String, color: Color, size: CGSize, scale: CGFloat) -> UIImage {
        render(ChartFace(points: points, unit: unit, color: color).frame(width: size.width, height: size.height),
               scale: scale)
    }

    static func messageImage(_ text: String, size: CGSize, scale: CGFloat) -> UIImage {
        render(Text(text).font(.system(size: size.height * 0.09, weight: .medium))
                   .foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center).padding()
                   .frame(width: size.width, height: size.height).background(Color(white: 0.12)),
               scale: scale)
    }

    private static func render(_ view: some View, scale: CGFloat) -> UIImage {
        let r = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        r.scale = scale
        return r.uiImage ?? UIImage()
    }
}

/// A tile face, top to bottom: icon, big value and unit, name, detail line
/// and a bar for levels. Everything is drawn here, in its own band, because
/// CarPlay would lay its own title over the image.
private struct TileFace: View {
    let tile: CarTile

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: tile.symbol)
                    .font(.system(size: h * 0.13, weight: .semibold))
                    .foregroundStyle(tile.color)
                    .frame(height: h * 0.16, alignment: .topLeading)
                Spacer(minLength: h * 0.02)
                // Value and unit as one line that shrinks to fit ("20.1 °C", "991 mbar").
                (Text(tile.value)
                    .font(.system(size: h * 0.27, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                 + Text(" " + tile.unit)
                    .font(.system(size: h * 0.11, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.7)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .frame(height: h * 0.29, alignment: .bottomLeading)
                Text(tile.name)
                    .font(.system(size: h * 0.085, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .frame(height: h * 0.11, alignment: .leading)
                Text(tile.detail)
                    .font(.system(size: h * 0.06, weight: .medium))
                    .foregroundColor(.white.opacity(0.65))
                    .lineLimit(2).minimumScaleFactor(0.7)
                    .frame(height: h * 0.15, alignment: .topLeading)
                if let f = tile.fraction {
                    Capsule().fill(.white.opacity(0.15))
                        .overlay(alignment: .leading) {
                            Capsule().fill(tile.color)
                                .frame(width: max(h * 0.05, g.size.width * 0.84 * min(max(f, 0), 1)))
                        }
                        .frame(height: h * 0.045)
                        .padding(.top, h * 0.02)
                }
            }
            .padding(h * 0.07)
            .frame(width: g.size.width, height: h, alignment: .topLeading)
            .background(Color(white: 0.14))
        }
    }
}

@available(iOS 26.0, *)
extension CPListImageRowItemElement {
    /// What VoiceOver/Siri says for a tile whose text is inside its picture.
    func setLabel(_ t: CarTile) {
        if #available(iOS 26.4, *) { accessibilityLabel = "\(t.name), \(t.value) \(t.unit), \(t.detail)" }
    }
}

/// The last 24 hours as a line chart, with low and high marked.
private struct ChartFace: View {
    let points: [[Double]]
    let unit: String
    let color: Color

    var body: some View {
        let pts = points.compactMap { p -> (Date, Double)? in
            p.count >= 2 ? (Date(timeIntervalSince1970: p[0]), p[1]) : nil
        }
        let low = pts.map(\.1).min() ?? 0
        GeometryReader { g in
            let h = g.size.height
            Chart {
                ForEach(pts.indices, id: \.self) { i in
                    // Shade down to the lowest reading, not to zero (947 mbar...).
                    AreaMark(x: .value("Time", pts[i].0), yStart: .value(unit, low), yEnd: .value(unit, pts[i].1))
                        .foregroundStyle(color.opacity(0.18))
                    LineMark(x: .value("Time", pts[i].0), y: .value(unit, pts[i].1))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: max(2, h * 0.012)))
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: g.size.width > h * 1.3 ? 4 : 8)) { _ in
                    AxisGridLine().foregroundStyle(.white.opacity(0.12))
                    AxisValueLabel(format: .dateTime.hour()).font(.system(size: h * 0.08, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(.white.opacity(0.12))
                    AxisValueLabel().font(.system(size: h * 0.08, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                }
            }
            .padding(h * 0.06)
            .frame(width: g.size.width, height: h)
            .background(Color(white: 0.1))
        }
    }
}

/// Low, high and average over a history series.
struct SeriesStats {
    var low: Double, high: Double, average: Double

    init?(_ points: [[Double]]) {
        let v = points.compactMap { $0.count >= 2 ? $0[1] : nil }
        guard let lo = v.min(), let hi = v.max() else { return nil }
        low = lo; high = hi; average = v.reduce(0, +) / Double(v.count)
    }
}
