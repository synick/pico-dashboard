import SwiftUI

/// Reorder and show or hide the dashboard tiles, for the phone and for
/// CarPlay separately. CarPlay itself stays display-only, so its layout is
/// chosen here.
struct ArrangeTilesView: View {
    @Environment(DashStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var screen: LayoutStore.Screen = .phone
    @State private var rows: [Row] = []
    private var layouts: LayoutStore { .shared }

    struct Row: Identifiable {
        var tile: Tile
        var shown: Bool
        var id: String { tile.id }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Screen", selection: $screen) {
                        ForEach(LayoutStore.Screen.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    ForEach($rows) { $row in
                        Toggle(isOn: $row.shown) {
                            Label(row.tile.title, systemImage: row.tile.icon)
                                .foregroundStyle(row.shown ? .primary : .secondary)
                        }
                        .tint(.green)
                    }
                    .onMove { rows.move(fromOffsets: $0, toOffset: $1) }
                } header: {
                    Text(screen == .phone ? "Dashboard tiles" : "On the CarPlay screen")
                } footer: {
                    Text(screen == .phone
                         ? "Drag to reorder. Switch a tile off to hide it."
                         : "CarPlay shows these as tiles, in this order. Touch a tile in the car to see its last 24 hours. Current sensors and voltages show one tile per sensor.")
                }

                Section {
                    Button("Reset to default", role: .destructive) {
                        layouts.reset(screen)
                        load()
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Arrange tiles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save(); dismiss() }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onAppear(perform: load)
            .onChange(of: screen) { old, _ in
                save(old)
                load()
            }
        }
    }

    private func load() {
        rows = layouts.arranged(screen, store.snapshot).map { Row(tile: $0.tile, shown: $0.shown) }
    }

    private func save(_ which: LayoutStore.Screen? = nil) {
        layouts.save(which ?? screen, rows.map { ($0.tile, $0.shown) })
    }
}
