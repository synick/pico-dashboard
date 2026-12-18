import SwiftUI

/// Explains the campvan-dash companion server and how to install it.
/// Linked from first run, from "nothing found", from Settings and from the
/// dashboard's "can't reach the server" banner.
struct CompanionServerView: View {
    static let projectURL = URL(string: "https://github.com/synick/pico-dashboard")!

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "server.rack")
                        .font(.largeTitle).foregroundStyle(.tint)
                    Text("Campvan needs its companion server")
                        .font(.title2.bold())
                    Text("The readings come from **campvan-dash**, a small program that runs on a computer on your van's network. The app talks to it; it can't read the van's monitor by itself.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }

            Section("What the server does") {
                Point(icon: "dot.radiowaves.left.and.right",
                      text: "Listens to the van's battery monitor all the time, over Wi-Fi.")
                Point(icon: "chart.xyaxis.line",
                      text: "Keeps 30 days of history for every reading.")
                Point(icon: "bell.badge",
                      text: "Checks alarms even when your phone is away or asleep.")
                Point(icon: "antenna.radiowaves.left.and.right",
                      text: "Can switch the van router's internet feeds, on supported routers.")
                Point(icon: "safari",
                      text: "Serves the same dashboard to any browser, e.g. a screen in the van.")
            }

            Section("What you need") {
                Point(icon: "cpu",
                      text: "A computer that stays on in the van and joins its Wi-Fi: a Raspberry Pi, a mini PC, or a Windows 11 PC.")
                Point(icon: "shippingbox",
                      text: "Docker on that computer. The server runs as a single container.")
            }

            Section {
                Link(destination: Self.projectURL) {
                    Label("Install guide on GitHub", systemImage: "arrow.up.right.square")
                        .font(.headline)
                }
            } header: {
                Text("Install it")
            } footer: {
                Text("The project page has the install steps for a Raspberry Pi, Linux or Windows 11. Once it's running, come back and use Find on network.")
            }

            Section("Good to know") {
                Point(icon: "wifi",
                      text: "Your phone has to be on the same Wi-Fi as the server.")
                Point(icon: "lock",
                      text: "Everything stays on the van's network. Nothing goes to the internet.")
            }
        }
        .navigationTitle("Companion server")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct Point: View {
    var icon: String
    var text: String

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: icon).foregroundStyle(.tint)
        }
    }
}
