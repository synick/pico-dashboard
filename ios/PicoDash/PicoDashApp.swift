import SwiftUI

@main
struct PicoDashApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView().preferredColorScheme(.dark)
                .task { DashStore.shared.start() }
        }
    }
}

struct ContentView: View {
    @State private var store = DashStore.shared
    @State private var editing = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    statusRow
                } footer: {
                    Text("Shows the same readings on CarPlay: plug your phone into the car and open Pico Dash there.")
                }
                ForEach(store.snapshot.batteries) { b in
                    Section("Battery · \(b.name)") {
                        row("Charge", Fmt.num(b.soc_pct, 0) + " %", big: true)
                        row("Voltage", Fmt.num(b.voltage_v, 2) + " V")
                        row("Current", Fmt.signed(b.current_a, 1) + " A")
                        row("Power", Fmt.signed(b.power_w, 0) + " W")
                        row(Fmt.timeLabel(b), Fmt.duration(b.time_remaining_s))
                    }
                }
                if !store.snapshot.tanks.isEmpty {
                    Section("Tanks") {
                        ForEach(store.snapshot.tanks) { t in
                            row(t.name, "\(Fmt.num(t.level_pct, 0)) % · \(Fmt.num(t.volume_l, 0)) L")
                        }
                    }
                }
                if !store.snapshot.namedCurrents.isEmpty {
                    Section("Power") {
                        ForEach(store.snapshot.namedCurrents) { c in
                            row(c.name, "\(Fmt.signed(c.current_a, 1)) A · \(Fmt.signed(c.power_w, 0)) W")
                        }
                    }
                }
                if !store.snapshot.temperatures.isEmpty || !store.snapshot.barometers.isEmpty {
                    Section("Weather") {
                        ForEach(store.snapshot.temperatures) { t in row(t.name, Fmt.num(t.temp_c, 1) + " °C") }
                        ForEach(store.snapshot.barometers) { b in
                            row("Air pressure", "\(Fmt.num(b.pressure_mbar, 0)) mbar \(Fmt.trend(b))")
                        }
                    }
                }
                Section {
                    TextField("http://raspberrypi.local:8080", text: $editing)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focused)
                        .onSubmit { store.server = editing }
                    Button("Connect") { focused = false; store.server = editing }
                } header: {
                    Text("Dashboard address")
                } footer: {
                    Text(verbatim: "The address you open pico-dash at in a browser, for example http://raspberrypi.local:8080 or http://192.168.1.20:8080.")
                }
            }
            .navigationTitle("Pico Dash")
            .onAppear { editing = store.server }
        }
    }

    @ViewBuilder private var statusRow: some View {
        switch store.status {
        case .live:
            Label(store.snapshot.online ? "Connected" : "Connected, but the Pico is offline",
                  systemImage: store.snapshot.online ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(store.snapshot.online ? .green : .orange)
        case .connecting: Label("Connecting…", systemImage: "antenna.radiowaves.left.and.right")
        case .idle: Label("Enter your dashboard's address below", systemImage: "info.circle")
        case .failed(let why): Label(why, systemImage: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    private func row(_ label: String, _ value: String, big: Bool = false) -> some View {
        LabeledContent(label) {
            Text(value).font(big ? .title2.bold() : .body).monospacedDigit()
        }
    }
}
