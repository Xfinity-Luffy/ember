import SwiftUI
import MapKit

// MARK: - Location tab card

struct ParkingTimerCard: View {
    @EnvironmentObject private var car: CarController
    let spot: CLLocationCoordinate2D?
    let place: String?
    @State private var setting = false

    var body: some View {
        Group {
            if let t = car.parkingTimer { running(t) } else { idle }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(24)
        .sheet(isPresented: $setting) {
            ParkingTimerSetup(spot: spot, place: place).environmentObject(car)
                .presentationDetents([.large])
        }
    }

    private var idle: some View {
        Button { setting = true } label: {
            HStack(spacing: 16) {
                ZStack {
                    Circle().fill(Palette.cool.opacity(0.15))
                    Image(systemName: "parkingsign.circle.fill").font(.system(size: 24, weight: .semibold)).foregroundStyle(Palette.cool)
                }
                .frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Parking timer").font(.headline)
                    Text("For a meter or a time-limited spot. Pick when you want to be reminded.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(Palette.accent)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func running(_ t: ParkingTimer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("Parking timer", systemImage: "parkingsign.circle.fill").font(.headline)
                Spacer()
                if t.ends > Date() {
                    Text(timerInterval: Date()...t.ends, countsDown: true)
                        .font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(t.remaining < 600 ? .orange : Palette.accent)
                } else {
                    Text("Time's up").font(.headline).foregroundStyle(.red)
                }
            }
            if t.ends > Date() {
                ProgressView(timerInterval: t.started...t.ends, countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                    .tint(Palette.accent)
            }
            Text("Ends at \(t.ends.formatted(date: .omitted, time: .shortened))\(t.place.map { " · \($0)" } ?? "")")
                .font(.footnote).foregroundStyle(.secondary)
            Text("Reminders: " + t.remindMinutesBefore.sorted(by: >).map { ParkingTimer.label($0).lowercased() }.joined(separator: ", "))
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button { car.addParkingTime(minutes: 15) } label: {
                    Label("15 min", systemImage: "plus").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain).glass(Capsule(), tint: Palette.accent.opacity(0.35), interactive: true)
                Button { car.stopParking() } label: {
                    Label("End", systemImage: "stop.fill").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain).glass(Capsule(), tint: nil, interactive: true)
            }
        }
    }
}

// MARK: - Setting a timer

struct ParkingTimerSetup: View {
    @EnvironmentObject private var car: CarController
    @Environment(\.dismiss) private var dismiss
    let spot: CLLocationCoordinate2D?
    let place: String?

    enum Mode: String, CaseIterable { case length = "For how long", until = "Until a time" }
    @State private var mode: Mode = .length
    @State private var minutes = 60
    @State private var until = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
    @State private var remind: Set<Int> = ParkingTimer.lastChoice

    private let presets = [15, 30, 60, 120, 180]

    private var ends: Date {
        mode == .length ? Date().addingTimeInterval(TimeInterval(minutes * 60)) : until
    }
    private var totalMinutes: Int { max(0, Int(ends.timeIntervalSinceNow / 60)) }

    private func presetLabel(_ m: Int) -> String { m < 60 ? "\(m) min" : "\(m / 60) hr" }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Timer", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    if mode == .length {
                        HStack(spacing: 8) {
                            ForEach(presets, id: \.self) { m in
                                Button { minutes = m } label: {
                                    Text(presetLabel(m)).font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity, minHeight: 36)
                                        .background(minutes == m ? Palette.accent.opacity(0.3) : Color.secondary.opacity(0.12),
                                                    in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Stepper("\(minutes / 60 > 0 ? "\(minutes / 60) hr " : "")\(minutes % 60 > 0 || minutes < 60 ? "\(minutes % 60) min" : "")",
                                value: $minutes, in: 5...(12 * 60), step: 5)
                    } else {
                        DatePicker("Ends at", selection: $until, in: Date().addingTimeInterval(5 * 60)..., displayedComponents: [.hourAndMinute])
                    }
                } footer: {
                    Text("Ends at \(ends.formatted(date: .omitted, time: .shortened)).")
                }

                Section {
                    ForEach(ParkingTimer.choices, id: \.self) { m in
                        let fits = m == 0 || m < totalMinutes
                        Button {
                            if remind.contains(m) { remind.remove(m) } else { remind.insert(m) }
                        } label: {
                            HStack {
                                Image(systemName: m == 0 ? "bell.badge.fill" : "bell.fill")
                                    .foregroundStyle(fits ? Palette.accent : .secondary)
                                    .frame(width: 26)
                                Text(ParkingTimer.label(m)).foregroundStyle(fits ? .primary : .secondary)
                                Spacer()
                                if remind.contains(m) && fits {
                                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Palette.accent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!fits)
                    }
                } header: {
                    Text("Remind me")
                } footer: {
                    Text(remindFooter)
                }

                if let place {
                    Section { Label(place, systemImage: "mappin.and.ellipse").font(.footnote) } footer: {
                        Text("Tapping a reminder opens directions back to the car.")
                    }
                }
            }
            .navigationTitle("Parking timer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") {
                        let chosen = remind.filter { $0 == 0 || $0 < totalMinutes }
                        car.startParking(ends: ends, remind: chosen, spot: spot, place: place)
                        dismiss()
                    }
                    .disabled(totalMinutes < 1)
                }
            }
        }
    }

    private var remindFooter: String {
        let chosen = remind.filter { $0 == 0 || $0 < totalMinutes }
        if chosen.isEmpty { return "No reminders picked. The timer still shows on this screen." }
        return "Pick as many as you like. Ember remembers your picks for next time. Greyed-out times are longer than the timer."
    }
}
