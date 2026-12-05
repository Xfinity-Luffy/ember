import Foundation
import UserNotifications

// MARK: - Maintenance

/// Something to do every few months (oil change, tire rotation...). Reminders are
/// local notifications, so they work without a server or a paid Apple account.
struct MaintenanceItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var symbol: String
    /// Repeat every this many months.
    var intervalMonths: Int
    var lastDone: Date?
    var remind = true
    /// Free text, e.g. "or every 7,500 miles".
    var note = ""

    var nextDue: Date? {
        lastDone.flatMap { Calendar.current.date(byAdding: .month, value: intervalMonths, to: $0) }
    }

    /// Days until due (negative = overdue), or nil if it's never been done.
    func daysUntilDue(from now: Date = Date()) -> Int? {
        guard let due = nextDue else { return nil }
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: due)).day
    }

    enum Urgency { case unknown, ok, soon, overdue }
    var urgency: Urgency {
        guard let d = daysUntilDue() else { return .unknown }
        return d < 0 ? .overdue : d <= 14 ? .soon : .ok
    }

    var dueText: String {
        guard let d = daysUntilDue(), let due = nextDue else { return "Set when it was last done" }
        if d < 0 { return "Overdue by \(-d) day\(d == -1 ? "" : "s")" }
        if d == 0 { return "Due today" }
        if d <= 30 { return "Due in \(d) day\(d == 1 ? "" : "s")" }
        return "Due " + due.formatted(.dateTime.month(.abbreviated).day().year())
    }

    static let defaults: [MaintenanceItem] = [
        MaintenanceItem(title: "Oil change", symbol: "drop.fill", intervalMonths: 6, note: "or by the mileage on the sticker"),
        MaintenanceItem(title: "Tire rotation", symbol: "arrow.triangle.2.circlepath", intervalMonths: 6),
        MaintenanceItem(title: "Engine air filter", symbol: "wind", intervalMonths: 12),
        MaintenanceItem(title: "Cabin air filter", symbol: "aqi.medium", intervalMonths: 12),
        MaintenanceItem(title: "Wiper blades", symbol: "windshield.front.and.wiper", intervalMonths: 12),
        MaintenanceItem(title: "Brake check", symbol: "exclamationmark.brakesignal", intervalMonths: 12),
        MaintenanceItem(title: "Registration / inspection", symbol: "checkmark.seal", intervalMonths: 12),
    ]
}

// MARK: - Parking timer

/// A parking meter or time-limited spot. The person picks when to be reminded.
struct ParkingTimer: Codable, Equatable {
    /// Each vehicle has its own timer.
    var vehicleId: UUID
    var vehicleName: String
    var ends: Date
    var started = Date()
    /// Minutes before the end to remind (0 = when time is up).
    var remindMinutesBefore: [Int]
    var latitude: Double?
    var longitude: Double?
    var place: String?

    var remaining: TimeInterval { ends.timeIntervalSinceNow }
    var isOver: Bool { remaining <= 0 }
    var progress: Double {
        let total = ends.timeIntervalSince(started)
        return total > 0 ? min(1, max(0, 1 - remaining / total)) : 1
    }

    /// The reminder choices offered, in minutes before the end.
    static let choices = [0, 5, 10, 15, 30, 60]
    static func label(_ minutes: Int) -> String {
        if minutes == 0 { return "When time is up" }
        return duration(minutes) + " before"
    }
    /// 45 -> "45 min", 60 -> "1 hour", 90 -> "1 hr 30 min"
    static func duration(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min" }
        if m == 0 { return h == 1 ? "1 hour" : "\(h) hours" }
        return "\(h) hr \(m) min"
    }

    private static let storeKey = "ember.parkingTimers"
    private static let choiceKey = "ember.parkingReminderChoice"

    /// All running timers, one per vehicle at most.
    static func loadAll() -> [UUID: ParkingTimer] {
        guard let d = UserDefaults.standard.data(forKey: storeKey),
              let list = try? JSONDecoder().decode([ParkingTimer].self, from: d) else { return [:] }
        return Dictionary(list.map { ($0.vehicleId, $0) }, uniquingKeysWith: { a, _ in a })
    }
    static func saveAll(_ all: [UUID: ParkingTimer]) {
        if let d = try? JSONEncoder().encode(Array(all.values)) { UserDefaults.standard.set(d, forKey: storeKey) }
    }
    static func rememberChoice(_ minutes: [Int]) {
        UserDefaults.standard.set(minutes, forKey: choiceKey)   // next time starts the same
    }
    /// The reminder times picked last time (default: 10 minutes before and when time is up).
    static var lastChoice: Set<Int> {
        Set((UserDefaults.standard.array(forKey: choiceKey) as? [Int]) ?? [10, 0])
    }
}

// MARK: - Scheduling

/// Local notifications for maintenance and parking. Nothing leaves the phone.
enum Reminders {
    private static let center = UNUserNotificationCenter.current()

    /// Asks once; returns whether notifications are allowed.
    static func ensureAllowed() async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied: return false
        default:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    }

    // Parking

    private static let parkingPrefix = "ember.parking."

    private static func parkingPrefix(_ vehicle: UUID) -> String { parkingPrefix + vehicle.uuidString + "." }

    static func schedule(_ timer: ParkingTimer) async {
        await cancelParking(for: timer.vehicleId)
        guard await ensureAllowed() else { return }
        for minutes in timer.remindMinutesBefore.sorted(by: >) {
            let fire = timer.ends.addingTimeInterval(TimeInterval(-minutes * 60))
            guard fire.timeIntervalSinceNow > 1 else { continue }
            let content = UNMutableNotificationContent()
            let place = timer.place.map { " at \($0)" } ?? ""
            if minutes == 0 {
                content.title = "Parking time is up"
                content.body = "\(timer.vehicleName)\(place). Tap for directions back to the car."
            } else {
                content.title = "Parking ends in \(ParkingTimer.duration(minutes))"
                content.body = "\(timer.vehicleName)\(place). Tap for directions back to the car."
            }
            content.sound = .default
            content.interruptionLevel = minutes <= 5 ? .timeSensitive : .active
            content.userInfo = ["url": "ember://parking?vehicle=\(timer.vehicleId.uuidString)"]
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: fire.timeIntervalSinceNow, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: parkingPrefix(timer.vehicleId) + "\(minutes)",
                                                        content: content, trigger: trigger))
        }
    }

    /// Removes one vehicle's parking reminders (other vehicles' timers keep theirs).
    static func cancelParking(for vehicle: UUID) async {
        let prefix = parkingPrefix(vehicle)
        let ids = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    // Maintenance: a reminder a week before and on the due date, at 9 AM.

    static func scheduleMaintenance(for vehicles: [Vehicle]) async {
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix("ember.maint.") })
        let wanted = vehicles.flatMap { v in v.maintenance.filter { $0.remind && $0.nextDue != nil }.map { (v, $0) } }
        guard !wanted.isEmpty, await ensureAllowed() else { return }
        let cal = Calendar.current
        for (v, item) in wanted {
            guard let due = item.nextDue else { continue }
            for daysBefore in [7, 0] {
                guard let day = cal.date(byAdding: .day, value: -daysBefore, to: due),
                      let at = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day),
                      at > Date() else { continue }
                let content = UNMutableNotificationContent()
                content.title = daysBefore == 0 ? "\(item.title) is due today" : "\(item.title) is due in a week"
                content.body = "\(v.name). Mark it done in Ember when it's taken care of."
                content.sound = .default
                content.userInfo = ["url": "ember://maintenance?vehicle=\(v.id.uuidString)"]
                let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: at)
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                let id = "ember.maint.\(v.id.uuidString).\(item.id.uuidString).\(daysBefore)"
                try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
    }
}

/// Opens the right screen when a reminder is tapped, and shows reminders while Ember is open.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let s = response.notification.request.content.userInfo["url"] as? String, let url = URL(string: s) else { return }
        await MainActor.run { CarController.shared.pendingLink = url }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
