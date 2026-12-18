import Charts
import SwiftUI

struct HistoryView: View {
    let target: HistoryTarget
    @Environment(DashStore.self) private var store
    @State private var hours: Double = 24
    @State private var points: [(Date, Double)] = []
    @State private var error: String?
    @State private var loading = false

    private let ranges: [(String, Double)] = [("6 h", 6), ("24 h", 24), ("3 d", 72), ("7 d", 168), ("30 d", 720)]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Range", selection: $hours) {
                ForEach(ranges, id: \.1) { Text($0.0).tag($0.1) }
            }
            .pickerStyle(.segmented)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if points.isEmpty && !loading {
                ContentUnavailableView("No history yet", systemImage: "chart.xyaxis.line",
                                       description: Text("The server records a point every minute."))
            } else {
                Chart(points, id: \.0) { p in
                    LineMark(x: .value("Time", p.0), y: .value(target.unit, p.1))
                        .interpolationMethod(.monotone)
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartYAxisLabel(target.unit)
                .frame(minHeight: 260)
                if let last = points.last {
                    Text("Latest \(Fmt.num(last.1, 2, target.unit)) · min \(Fmt.num(points.map(\.1).min(), 2)) · max \(Fmt.num(points.map(\.1).max(), 2))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding()
        .navigationTitle(target.title)
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if loading && points.isEmpty { ProgressView() } }
        .task(id: hours) { await load() }
        .onAppear { hours = target.defaultHours }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let r = try await store.history(key: target.metric, hours: hours)
            points = r.points.compactMap { $0.count == 2 ? (Date(timeIntervalSince1970: $0[0]), $0[1]) : nil }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
