import SwiftUI

struct NetworkView: View {
    @Environment(DashStore.self) private var store
    @State private var status: NetworkStatus?
    @State private var error: String?
    @State private var busy: String?

    var body: some View {
        List {
            Section {
                ForEach(status?.feeds ?? []) { feed in
                    HStack {
                        Image(systemName: feed.online == true ? "circle.fill" : "circle")
                            .foregroundStyle(feed.state == "in_use" ? .green : feed.online == true ? .blue : .secondary)
                            .font(.caption)
                        VStack(alignment: .leading) {
                            Text(feed.label)
                            Text(feed.text ?? feed.state ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if status?.primary == feed.id {
                            Text("Primary").font(.caption).foregroundStyle(.green)
                        } else if busy == feed.id {
                            ProgressView()
                        } else {
                            Button("Make primary") { Task { await makePrimary(feed.id) } }
                                .buttonStyle(.bordered).font(.caption)
                                .disabled(feed.enabled == false || busy != nil)
                        }
                    }
                }
            } header: {
                Text("Internet feeds")
            } footer: {
                Text("The primary feed is used first; the others stay as failover.")
            }
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
        }
        .navigationTitle("Internet")
        .task { await load() }
        .refreshable { await load() }
        .overlay { if status == nil && error == nil { ProgressView() } }
    }

    private func load() async {
        do { status = try await store.networkStatus(); error = status?.error }
        catch { self.error = error.localizedDescription }
    }

    private func makePrimary(_ id: String) async {
        busy = id
        defer { busy = nil }
        do { status = try await store.setPrimary(id); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
