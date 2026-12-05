import SwiftUI

// MARK: - Vehicle tab card

struct MaintenanceCard: View {
    @EnvironmentObject private var car: CarController
    @Binding var showList: Bool

    private var items: [MaintenanceItem] { car.selectedVehicle.maintenance }

    private var summary: (String, Color, String) {
        let overdue = items.filter { $0.urgency == .overdue }
        let soon = items.filter { $0.urgency == .soon }
        if let first = overdue.first {
            return (overdue.count == 1 ? "\(first.title) is overdue" : "\(overdue.count) things overdue", .red, first.dueText)
        }
        if let first = soon.sorted(by: { ($0.nextDue ?? .distantFuture) < ($1.nextDue ?? .distantFuture) }).first {
            return ("\(first.title) coming up", .orange, first.dueText)
        }
        if let next = items.filter({ $0.nextDue != nil }).min(by: { $0.nextDue! < $1.nextDue! }) {
            return ("All up to date", Palette.good, "Next: \(next.title.lowercased()), \(next.dueText.lowercased())")
        }
        return ("Set up reminders", .secondary, "Add when you last did each job, and Ember reminds you when it's due.")
    }

    var body: some View {
        let (title, tint, note) = summary
        Button { showList = true } label: {
            HStack(spacing: 16) {
                ZStack {
                    Circle().fill(tint.opacity(0.15))
                    Image(systemName: "wrench.and.screwdriver.fill")
                        .font(.system(size: 21, weight: .semibold)).foregroundStyle(tint)
                }
                .frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Maintenance").font(.headline)
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
                    Text(note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - The list

struct MaintenanceView: View {
    @EnvironmentObject private var car: CarController
    @Environment(\.dismiss) private var dismiss
    @State private var editing: MaintenanceItem?

    private var sorted: [MaintenanceItem] {
        car.selectedVehicle.maintenance.sorted {
            switch ($0.nextDue, $1.nextDue) {
            case let (a?, b?): return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return $0.title < $1.title
            }
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                EmberBackground(running: false)
                ScrollView {
                    VStack(spacing: 12) {
                        Text("Tap a job to set when it was last done and how often it repeats. Ember reminds you a week before and on the day.")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(sorted) { item in row(item) }
                        Button {
                            editing = MaintenanceItem(title: "", symbol: "wrench.adjustable.fill", intervalMonths: 6)
                        } label: {
                            Label("Add your own", systemImage: "plus")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.plain)
                        .glass(Capsule(), tint: nil, interactive: true)
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Maintenance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing) { item in MaintenanceEditView(item: item).environmentObject(car) }
        }
    }

    private func row(_ item: MaintenanceItem) -> some View {
        let tint: Color = switch item.urgency {
        case .overdue: .red
        case .soon: .orange
        case .ok: Palette.good
        case .unknown: .secondary
        }
        return HStack(spacing: 14) {
            Button { editing = item } label: {
                HStack(spacing: 14) {
                    RowIcon(item.symbol, tint == .secondary ? Palette.cool : tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.body.weight(.medium))
                        Text(item.dueText).font(.footnote).foregroundStyle(tint == .secondary ? .secondary : tint)
                        Text("Every \(item.intervalMonths) month\(item.intervalMonths == 1 ? "" : "s")\(item.note.isEmpty ? "" : " · \(item.note)")")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                var done = item
                done.lastDone = Date()
                car.updateMaintenance(done)
                Haptics.success()
                car.notify("\(item.title) marked done. Next due \(done.nextDue?.formatted(.dateTime.month(.abbreviated).day().year()) ?? "")", kind: .success)
            } label: {
                Text("Done").font(.footnote.weight(.semibold)).padding(.horizontal, 12).frame(minHeight: 34)
            }
            .buttonStyle(.plain)
            .glass(Capsule(), tint: Palette.good.opacity(0.3), interactive: true)
            .accessibilityLabel("Mark \(item.title) done today")
        }
        .padding(14)
        .glassCard(18)
    }
}

// MARK: - Edit one job

struct MaintenanceEditView: View {
    @EnvironmentObject private var car: CarController
    @Environment(\.dismiss) private var dismiss
    @State var item: MaintenanceItem
    @State private var neverDone: Bool
    @State private var confirmDelete = false

    init(item: MaintenanceItem) {
        _item = State(initialValue: item)
        _neverDone = State(initialValue: item.lastDone == nil)
    }

    private var isNew: Bool { !car.selectedVehicle.maintenance.contains { $0.id == item.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section("Job") {
                    TextField("Name, e.g. Coolant flush", text: $item.title)
                    TextField("Note, e.g. or every 7,500 miles", text: $item.note)
                }
                Section {
                    Toggle("Not done yet / don't know", isOn: $neverDone)
                    if !neverDone {
                        DatePicker("Last done", selection: Binding(get: { item.lastDone ?? Date() },
                                                                   set: { item.lastDone = $0 }),
                                   in: ...Date(), displayedComponents: .date)
                    }
                    Stepper("Every \(item.intervalMonths) month\(item.intervalMonths == 1 ? "" : "s")",
                            value: $item.intervalMonths, in: 1...60)
                } header: { Text("Schedule") } footer: {
                    if !neverDone, let due = MaintenanceItem(title: "", symbol: "", intervalMonths: item.intervalMonths,
                                                             lastDone: item.lastDone ?? Date()).nextDue {
                        Text("Next due \(due.formatted(.dateTime.month(.wide).day().year())).")
                    }
                }
                Section {
                    Toggle("Remind me", isOn: $item.remind)
                } footer: {
                    Text("A notification a week before and on the day it's due, at 9 AM.")
                }
                if !isNew {
                    Section {
                        Button("Delete this job", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "New job" : item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if neverDone { item.lastDone = nil } else if item.lastDone == nil { item.lastDone = Date() }
                        item.title = item.title.trimmingCharacters(in: .whitespaces)
                        car.updateMaintenance(item)
                        dismiss()
                    }
                    .disabled(item.title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .confirmationDialog("Delete \(item.title)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { car.deleteMaintenance(item); dismiss() }
            }
        }
    }
}
