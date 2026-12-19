import SwiftUI

struct SettingsView: View {
    @Environment(DashStore.self) private var store
    @State private var address = ""
    @State private var message: String?
    @State private var finding = false
    @AppStorage(Appearance.key) private var appearance: Appearance = .system
    @AppStorage(ScreenAwake.enabledKey) private var keepScreenOn = false
    @AppStorage(ScreenAwake.chargingOnlyKey) private var chargingOnly = true

    var body: some View {
        Form {
            Section {
                if store.isDirect {
                    Label("Reading the monitor directly, without a server", systemImage: "dot.radiowaves.left.and.right")
                } else {
                    TextField("http://192.168.1.10:8080", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(save)
                    Button("Save and connect", action: save)
                }
                Button {
                    finding = true
                } label: {
                    Label("Find on network", systemImage: "magnifyingglass")
                }
                NavigationLink {
                    CompanionServerView()
                } label: {
                    Label("About the companion server", systemImage: "server.rack")
                }
            } header: {
                Text("Dashboard server")
            } footer: {
                Text(store.isDirect
                     ? "Live readings only. Use Find on network to switch to a companion server for history, alarms and internet controls."
                     : "The address of the campvan-dash companion server on the van's network, the same one you open in a browser.")
            }
            Section("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(Appearance.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                Toggle(isOn: $keepScreenOn) {
                    Label("Keep screen on", systemImage: "sun.max")
                }
                if keepScreenOn {
                    Toggle(isOn: $chargingOnly) {
                        Label("Only while charging", systemImage: "bolt.batteryblock")
                    }
                }
            } header: {
                Text("Screen")
            } footer: {
                Text(keepScreenOn
                     ? (chargingOnly
                        ? "The screen stays on while Campvan is open and the phone is plugged in. Unplugged, it sleeps as usual."
                        : "The screen stays on whenever Campvan is open. This drains the battery quickly unless the phone is charging.")
                     : "For a phone on a dashboard mount: stop it going to sleep while Campvan is open.")
            }
            .tint(.green)
            .onChange(of: keepScreenOn) { ScreenAwake.shared.update() }
            .onChange(of: chargingOnly) { ScreenAwake.shared.update() }
            Section("Status") {
                LabeledContent("Link", value: linkText)
                LabeledContent("Monitor", value: store.snapshot.online ? "Online" : "Offline")
                if let ago = store.snapshot.lastSeenAgo {
                    LabeledContent("Last heard", value: "\(Fmt.num(ago, 1)) s ago")
                }
                if case .failed(let why) = store.link, store.isDirect {
                    Text(why).font(.footnote).foregroundStyle(.secondary)
                }
                if !store.isDirect {
                    LabeledContent("Server version", value: store.snapshot.version ?? "–")
                }
                LabeledContent("App version", value: Bundle.main.appVersion)
                if !store.isDirect {
                Button("Reconnect monitor") {
                    Task {
                        do { try await store.reconnectMonitor(); message = "Asked the server to reconnect." }
                        catch { message = error.localizedDescription }
                    }
                }
                }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Settings")
        .onAppear { address = store.isDirect ? "" : store.serverURLString }
        .onChange(of: store.serverURLString) { _, new in address = store.isDirect ? "" : new }
        .sheet(isPresented: $finding) { SetupView(isFirstRun: false) }
    }

    private var linkText: String {
        switch store.link {
        case .live: "Live"
        case .connecting: "Connecting"
        case .notConfigured: "Not set"
        case .failed: store.isDirect ? "Not hearing the monitor" : "Can't reach server"
        }
    }

    private func save() {
        store.serverURLString = address.trimmingCharacters(in: .whitespacesAndNewlines)
        message = store.baseURL == nil && !address.isEmpty ? "That doesn't look like an address." : nil
    }
}

extension Bundle {
    var appVersion: String {
        let v = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}
