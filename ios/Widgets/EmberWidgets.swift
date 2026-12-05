import WidgetKit
import SwiftUI
import ActivityKit

// Home Screen and Lock Screen buttons, plus the "engine running" Live Activity.
// The buttons open Ember and run the action there (Face ID rules from Settings still apply).

private let ember = Color(red: 1.00, green: 0.42, blue: 0.21)

@main
struct EmberWidgetBundle: WidgetBundle {
    var body: some Widget {
        StartWidget()
        LockWidget()
        QuickActionsWidget()
        StatusWidget()
        RunningLiveActivity()
        if #available(iOS 18.0, *) {
            LockControl()
            UnlockControl()
            StartControl()
            TrunkControl()
        }
    }
}

// MARK: - Timeline (the buttons never change, so one entry is enough)

struct StaticEntry: TimelineEntry { let date: Date }

struct StaticProvider: TimelineProvider {
    func placeholder(in context: Context) -> StaticEntry { StaticEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (StaticEntry) -> Void) { completion(StaticEntry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<StaticEntry>) -> Void) {
        completion(Timeline(entries: [StaticEntry(date: .now)], policy: .never))
    }
}

// MARK: - Start (Lock Screen circle or small Home Screen square)

struct StartWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "EmberStart", provider: StaticProvider()) { _ in
            ActionWidgetView(title: "Start", symbol: "power", tint: ember, action: "start")
        }
        .configurationDisplayName("Start car")
        .description("Opens Ember and starts your car.")
        .supportedFamilies([.accessoryCircular, .systemSmall])
    }
}

struct LockWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "EmberLock", provider: StaticProvider()) { _ in
            ActionWidgetView(title: "Lock", symbol: "lock.fill", tint: .blue, action: "lock")
        }
        .configurationDisplayName("Lock car")
        .description("Opens Ember and locks your car.")
        .supportedFamilies([.accessoryCircular, .systemSmall])
    }
}

struct ActionWidgetView: View {
    let title: String
    let symbol: String
    let tint: Color
    let action: String
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if family == .accessoryCircular {
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 1) {
                        Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                        Text(title).font(.system(size: 10, weight: .semibold))
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "car.side.fill").foregroundStyle(.secondary)
                        Spacer()
                        Text("Ember").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: symbol)
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .background(tint.gradient, in: Circle())
                    Text("\(title) car").font(.headline)
                }
            }
        }
        .widgetURL(EmberLink.url(action))
        .containerBackground(for: .widget) {
            LinearGradient(colors: [Color(red: 0.10, green: 0.08, blue: 0.20), Color(red: 0.22, green: 0.09, blue: 0.10)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

// MARK: - Four buttons (medium Home Screen widget)

struct QuickActionsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "EmberQuickActions", provider: StaticProvider()) { _ in
            QuickActionsView()
        }
        .configurationDisplayName("Car controls")
        .description("Lock, unlock, start and find your car.")
        .supportedFamilies([.systemMedium])
    }
}

struct QuickActionsView: View {
    private struct Item: Identifiable {
        let title: String, symbol: String, action: String, tint: Color
        var id: String { action }
    }
    private let items: [Item] = [
        Item(title: "Lock", symbol: "lock.fill", action: "lock", tint: .blue),
        Item(title: "Unlock", symbol: "lock.open.fill", action: "unlock", tint: .teal),
        Item(title: "Start", symbol: "power", action: "start", tint: ember),
        Item(title: "Find", symbol: "mappin.and.ellipse", action: "location", tint: .green),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "car.side.fill")
                Text("Ember").font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(.secondary)
            HStack(spacing: 0) {
                ForEach(items) { item in
                    Link(destination: EmberLink.url(item.action)) {
                        VStack(spacing: 6) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 52, height: 52)
                                .background(item.tint.gradient, in: Circle())
                            Text(item.title).font(.caption.weight(.medium))
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .containerBackground(for: .widget) {
            LinearGradient(colors: [Color(red: 0.10, green: 0.08, blue: 0.20), Color(red: 0.22, green: 0.09, blue: 0.10)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

// MARK: - Live Activity: engine running

struct RunningLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RunningActivityAttributes.self) { context in
            HStack(spacing: 14) {
                Image(systemName: "engine.combustion.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(ember)
                    .frame(width: 48, height: 48)
                    .background(ember.opacity(0.18), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.vehicleName).font(.headline)
                    Text(context.state.hazards ? "Engine running · hazards on" : "Engine running")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    countdown(context.state.endsAt)
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                    Text("left").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .activityBackgroundTint(Color(red: 0.08, green: 0.07, blue: 0.14))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(EmberLink.url("home"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "engine.combustion.fill")
                        .font(.title2)
                        .foregroundStyle(ember)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    countdown(context.state.endsAt)
                        .font(.title2.weight(.bold))
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.vehicleName).font(.headline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("Engine running. It turns off by itself when the timer ends.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } compactLeading: {
                Image(systemName: "engine.combustion.fill").foregroundStyle(ember)
            } compactTrailing: {
                countdown(context.state.endsAt)
                    .frame(maxWidth: 46)
            } minimal: {
                Image(systemName: "engine.combustion.fill").foregroundStyle(ember)
            }
            .widgetURL(EmberLink.url("home"))
        }
    }

    /// A countdown the system updates by itself; never builds an invalid range.
    private func countdown(_ end: Date) -> some View {
        let now = Date()
        return Text(timerInterval: now...max(now, end), countsDown: true)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
    }
}

// MARK: - Status widget (fuel, cabin temperature, locked or not)

struct StatusEntry: TimelineEntry {
    let date: Date
    let snapshot: StatusSnapshot?
    let available: Bool
}

struct StatusProvider: TimelineProvider {
    static let sample = StatusSnapshot(name: "Mazda3", type: "hatchback", locked: true, running: false,
                                       fuelPercent: 62, cabinCelsius: 4, outsideCelsius: -3, batteryVolts: 12.6,
                                       checkEngine: false, updated: .now.addingTimeInterval(-600))
    func placeholder(in context: Context) -> StatusEntry { StatusEntry(date: .now, snapshot: Self.sample, available: true) }
    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(StatusEntry(date: .now, snapshot: StatusStore.load() ?? (context.isPreview ? Self.sample : nil),
                               available: StatusStore.isAvailable))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        // The app reloads this whenever something changes; the half-hourly refresh just
        // keeps "updated N min ago" honest.
        let entry = StatusEntry(date: .now, snapshot: StatusStore.load(), available: StatusStore.isAvailable)
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}

struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: StatusStore.widgetKind, provider: StatusProvider()) { entry in
            StatusWidgetView(entry: entry)
                .widgetURL(EmberLink.url("home"))
        }
        .configurationDisplayName("Car status")
        .description("Fuel, inside temperature and whether the car is locked, as of the last update.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

struct StatusWidgetView: View {
    let entry: StatusEntry
    @Environment(\.widgetFamily) private var family

    private func temp(_ c: Double?) -> String {
        guard let c else { return "--" }
        return Measurement(value: c, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
    }
    private func lockText(_ s: StatusSnapshot) -> String {
        if s.running { return "Running" }
        switch s.locked { case true?: return "Locked"; case false?: return "Unlocked"; default: return "Unknown" }
    }
    private func lockSymbol(_ s: StatusSnapshot) -> String {
        s.running ? "engine.combustion.fill" : s.locked == false ? "lock.open.fill" : "lock.fill"
    }

    var body: some View {
        Group {
            if let s = entry.snapshot {
                switch family {
                case .accessoryRectangular: rectangular(s)
                case .systemMedium: medium(s)
                default: small(s)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "car.side.fill").font(.title3).foregroundStyle(ember)
                    Text(entry.available ? "Open Ember once to show your car here."
                                         : "This copy of Ember can't share status with widgets.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .containerBackground(for: .widget) { Color(.systemBackground) }
    }

    private func small(_ s: StatusSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(s.name).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer()
                if s.checkEngine { Image(systemName: "engine.combustion").foregroundStyle(.orange).font(.caption) }
            }
            Spacer(minLength: 0)
            Label(lockText(s), systemImage: lockSymbol(s))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(s.running ? ember : s.locked == false ? .orange : .green)
            HStack(spacing: 10) {
                if let f = s.fuelPercent { Label("\(f)%", systemImage: "fuelpump.fill") }
                if s.cabinCelsius != nil { Label(temp(s.cabinCelsius), systemImage: "thermometer.medium") }
            }
            .font(.caption.weight(.medium))
            .labelStyle(.titleAndIcon)
            Text("Updated \(s.updated, style: .relative) ago").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func medium(_ s: StatusSnapshot) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(s.name).font(.headline).lineLimit(1)
                Label(lockText(s), systemImage: lockSymbol(s))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(s.running ? ember : s.locked == false ? .orange : .green)
                if s.checkEngine {
                    Label("Check engine", systemImage: "engine.combustion").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                }
                Spacer(minLength: 0)
                Text("Updated \(s.updated, style: .relative) ago").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow { Image(systemName: "fuelpump.fill").foregroundStyle(ember); Text(s.fuelPercent.map { "\($0)%" } ?? "--") }
                GridRow { Image(systemName: "thermometer.medium").foregroundStyle(.blue); Text("\(temp(s.cabinCelsius)) in") }
                GridRow { Image(systemName: "cloud.sun.fill").foregroundStyle(.secondary); Text("\(temp(s.outsideCelsius)) out") }
                GridRow { Image(systemName: "minus.plus.batteryblock.fill").foregroundStyle(.green); Text(s.batteryVolts.map { String(format: "%.1f V", $0) } ?? "--") }
            }
            .font(.subheadline.weight(.medium).monospacedDigit())
        }
    }

    private func rectangular(_ s: StatusSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(s.name, systemImage: "car.side.fill").font(.caption.weight(.semibold)).lineLimit(1)
            Text(lockText(s) + (s.fuelPercent.map { " · \($0)% fuel" } ?? "")).font(.caption)
            if s.cabinCelsius != nil { Text("\(temp(s.cabinCelsius)) inside").font(.caption) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Control Center and Lock Screen buttons (iOS 18 and later)

@available(iOS 18.0, *)
struct LockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.ember.remote.control.lock") {
            ControlWidgetButton(action: EmberControlIntent(action: "lock")) { Label("Lock car", systemImage: "lock.fill") }
        }
        .displayName("Lock car")
        .description("Opens Ember and locks your car.")
    }
}

@available(iOS 18.0, *)
struct UnlockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.ember.remote.control.unlock") {
            ControlWidgetButton(action: EmberControlIntent(action: "unlock")) { Label("Unlock car", systemImage: "lock.open.fill") }
        }
        .displayName("Unlock car")
        .description("Opens Ember and unlocks your car.")
    }
}

@available(iOS 18.0, *)
struct StartControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.ember.remote.control.start") {
            ControlWidgetButton(action: EmberControlIntent(action: "start")) { Label("Start car", systemImage: "power") }
        }
        .displayName("Start car")
        .description("Opens Ember and starts your car.")
    }
}

@available(iOS 18.0, *)
struct TrunkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.ember.remote.control.trunk") {
            ControlWidgetButton(action: EmberControlIntent(action: "trunk")) { Label("Open trunk", systemImage: "car.side.rear.open") }
        }
        .displayName("Open trunk")
        .description("Opens Ember and asks before opening the trunk.")
    }
}
