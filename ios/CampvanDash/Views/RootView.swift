import SwiftUI

struct RootView: View {
    @Environment(DashStore.self) private var store
    @State private var showSetup = false

    var body: some View {
        TabView {
            NavigationStack { DashboardView() }
                .tabItem { Label("Dashboard", systemImage: "gauge.with.dots.needle.67percent") }
            NavigationStack { AlarmsView() }
                .tabItem { Label("Alarms", systemImage: "bell") }
                .badge(store.snapshot.alarms.count)
            NavigationStack { NetworkView() }
                .tabItem { Label("Internet", systemImage: "antenna.radiowaves.left.and.right") }
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .onAppear { showSetup = store.serverURLString.isEmpty }
        .fullScreenCover(isPresented: $showSetup) { SetupView(isFirstRun: true) }
    }
}

/// A small banner shown at the top of the dashboard when the link isn't live.
struct LinkBanner: View {
    @Environment(DashStore.self) private var store

    var body: some View {
        if store.isDirect { directBanner } else { serverBanner }
    }

    @ViewBuilder private var directBanner: some View {
        switch store.directStatus {
        case .live?:
            EmptyView()
        case .readingDevices?:
            banner("Heard the monitor, reading its sensors…", "arrow.triangle.2.circlepath", .secondary)
        case .failed(let why)?:
            withHelp(banner(why, "wifi.exclamationmark", .red))
        default:
            banner("Listening for the van's monitor on this Wi-Fi…", "dot.radiowaves.left.and.right", .secondary)
        }
    }

    @ViewBuilder private var serverBanner: some View {
        switch store.link {
        case .live where !store.snapshot.online:
            banner("Server is up, but it can't hear the van's monitor.", "exclamationmark.triangle", .orange)
        case .live:
            EmptyView()
        case .connecting:
            banner("Connecting…", "arrow.triangle.2.circlepath", .secondary)
        case .notConfigured:
            withHelp(banner("Set the server address in Settings.", "gearshape", .orange))
        case .failed(let why):
            withHelp(banner("Can't reach the server: \(why)", "wifi.exclamationmark", .red))
        }
    }

    private func withHelp(_ b: some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            b
            NavigationLink {
                CompanionServerView()
            } label: {
                Label("About the companion server", systemImage: "server.rack").font(.footnote)
            }
        }
    }

    private func banner(_ text: String, _ icon: String, _ color: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.footnote)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}
