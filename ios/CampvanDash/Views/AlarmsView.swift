import SwiftUI

struct AlarmsView: View {
    @Environment(DashStore.self) private var store
    @State private var rules: [AlarmRule] = []
    @State private var error: String?

    var body: some View {
        List {
            Section("Active") {
                if store.snapshot.alarms.isEmpty {
                    Label("No active alarms", systemImage: "checkmark.circle").foregroundStyle(.green)
                }
                ForEach(store.snapshot.alarms) { AlarmRow(alarm: $0) }
            }
            Section {
                ForEach($rules) { $rule in
                    RuleRow(rule: $rule) { await save() }
                }
            } header: {
                Text("Rules")
            } footer: {
                Text("Alarms run on the server, so they keep checking while the phone is away. The phone only notifies you while the app is open or was used recently.")
            }
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
        }
        .navigationTitle("Alarms")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { rules = try await store.alarmRules().rules; error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func save() async {
        do { try await store.saveAlarmRules(rules); error = nil }
        catch { self.error = error.localizedDescription; await load() }
    }
}

struct AlarmRow: View {
    let alarm: ActiveAlarm
    @Environment(DashStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(alarm.label, systemImage: "bell.badge.fill").font(.headline).foregroundStyle(.red)
            Text("Now \(Fmt.num(alarm.value, 1, alarm.unit ?? "")) · limit \(alarm.condition) \(Fmt.num(alarm.limit, 1, alarm.unit ?? ""))")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Button("Snooze 5 m") { Task { try? await store.snooze(alarm.id, minutes: 5) } }
                Button("Snooze 30 m") { Task { try? await store.snooze(alarm.id, minutes: 30) } }
                Spacer()
                Button("Dismiss", role: .destructive) { Task { try? await store.dismiss(alarm.id) } }
            }
            .buttonStyle(.bordered)
            .font(.caption)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct RuleRow: View {
    @Binding var rule: AlarmRule
    var onCommit: () async -> Void
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(rule.label.isEmpty ? rule.metric : rule.label)
                    Text("\(rule.condition) \(Fmt.num(rule.value, 1)) for \(Int(rule.delay_s)) s")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !rule.enabled { Text("Off").foregroundStyle(.secondary) }
                if rule.silent { Image(systemName: "speaker.slash").foregroundStyle(.secondary) }
            }
        }
        .foregroundStyle(.primary)
        .sheet(isPresented: $editing) {
            NavigationStack {
                Form {
                    Toggle("Enabled", isOn: $rule.enabled)
                    Toggle("Silent", isOn: $rule.silent)
                    Picker("When", selection: $rule.condition) {
                        Text("Below").tag("below"); Text("Above").tag("above")
                    }
                    LabeledContent("Limit") {
                        TextField("Limit", value: $rule.value, format: .number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Delay (s)") {
                        TextField("Delay", value: $rule.delay_s, format: .number)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Reading", value: rule.metric)
                }
                .navigationTitle(rule.label.isEmpty ? "Rule" : rule.label)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { editing = false; Task { await onCommit() } }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}
