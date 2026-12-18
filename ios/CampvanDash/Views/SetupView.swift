import SwiftUI

/// Finds the van's server on the local network. Shown on first launch, and
/// from Settings → Find on network.
struct SetupView: View {
    var isFirstRun: Bool
    @Environment(DashStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var finder = ServerFinder()
    @State private var manual = ""

    var body: some View {
        NavigationStack {
            List {
                if isFirstRun {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.largeTitle).foregroundStyle(.tint)
                            Text("Find your van").font(.title2.bold())
                            Text("Campvan is looking for its companion server, campvan-dash, on this Wi-Fi network. Join the van's Wi-Fi if you haven't already.")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                        NavigationLink {
                            CompanionServerView()
                        } label: {
                            Label("What's the companion server?", systemImage: "questionmark.circle")
                        }
                    }
                }

                Section {
                    ForEach(finder.servers) { server in
                        Button { choose(server.url) } label: { ServerRow(server: server) }
                            .foregroundStyle(.primary)
                    }
                    if finder.scanning {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Searching the local network…", systemImage: "magnifyingglass")
                                .foregroundStyle(.secondary)
                            ProgressView(value: finder.progress)
                        }
                    } else if finder.servers.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("No server found", systemImage: "exclamationmark.magnifyingglass")
                                .font(.headline)
                            Text("Campvan needs the campvan-dash server running on a computer on the van's network. If it isn't installed yet, here's how.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            if let note = finder.note {
                                Text(note).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        NavigationLink {
                            CompanionServerView()
                        } label: {
                            Label("Set up the companion server", systemImage: "server.rack")
                        }
                    }
                } header: {
                    Text("Found")
                }

                Section {
                    TextField("http://192.168.1.10:8080", text: $manual)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(connectManually)
                    Button("Connect", action: connectManually)
                        .disabled(manual.trimmingCharacters(in: .whitespaces).isEmpty)
                } header: {
                    Text("Or enter the address")
                } footer: {
                    Text("The same address you open in a browser to see the dashboard.")
                }

                Section {
                    Button {
                        store.serverURLString = DashStore.directModeValue
                        dismiss()
                    } label: {
                        Label("Use without a server", systemImage: "dot.radiowaves.left.and.right")
                    }
                } header: {
                    Text("No server?")
                } footer: {
                    Text("Campvan can read the van's monitor itself while you're on the van's Wi-Fi. You get live readings only: no history, alarms or internet controls, and nothing updates while the app is closed.")
                }
            }
            .navigationTitle(isFirstRun ? "" : "Find on network")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isFirstRun {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Search again") { finder.start() }.disabled(finder.scanning)
                }
            }
        }
        .interactiveDismissDisabled(isFirstRun)
        .onAppear { finder.start() }
        .onDisappear { finder.stop() }
    }

    private func choose(_ url: URL) {
        store.serverURLString = url.absoluteString
        dismiss()
    }

    private func connectManually() {
        let s = manual.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        store.serverURLString = s
        dismiss()
    }
}

private struct ServerRow: View {
    let server: FoundServer

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(.title2).foregroundStyle(.tint).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(server.name).font(.headline)
                Text(server.url.absoluteString).font(.caption.monospaced()).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Label(server.monitorOnline ? "Monitor online" : "Monitor offline",
                          systemImage: server.monitorOnline ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(server.monitorOnline ? .green : .orange)
                    if let v = server.version { Text("· \(v)").foregroundStyle(.secondary) }
                }
                .font(.caption)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}
