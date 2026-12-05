import Foundation
import AppIntents

/// What the status widget shows: the car as of the last time the app heard from it.
/// The app writes it to a shared App Group; the widget reads it.
struct StatusSnapshot: Codable, Equatable {
    var name: String
    /// "car", "hatchback", "suv" or "truck"
    var type: String
    var locked: Bool?
    var running: Bool
    var fuelPercent: Int?
    var cabinCelsius: Double?
    var outsideCelsius: Double?
    var batteryVolts: Double?
    var checkEngine: Bool
    var updated: Date
}

enum StatusStore {
    static let group = "group.app.ember.remote"
    static let widgetKind = "EmberStatus"
    private static let key = "ember.statusSnapshot"

    /// False if the installed copy wasn't given the shared App Group (then the widget
    /// can only say "open Ember").
    static var isAvailable: Bool {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil
    }

    private static var defaults: UserDefaults? { isAvailable ? UserDefaults(suiteName: group) : nil }

    static func save(_ s: StatusSnapshot?) {
        guard let d = defaults else { return }
        if let s, let data = try? JSONEncoder().encode(s) { d.set(data, forKey: key) } else { d.removeObject(forKey: key) }
    }

    static func load() -> StatusSnapshot? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(StatusSnapshot.self, from: data)
    }
}

/// Run by the Control Center / Lock Screen buttons. It opens Ember, and the app
/// does the action (with the same Face ID rules as the app's own buttons).
struct EmberControlIntent: AppIntent {
    static var title: LocalizedStringResource = "Ember action"
    static var openAppWhenRun = true
    static var isDiscoverable = false

    @Parameter(title: "Action")
    var action: String

    init() { action = "home" }
    init(action: String) { self.action = action }

    /// Set by the app at launch. (Inside the widget extension it stays nil.)
    @MainActor static var handler: ((String) -> Void)?

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.handler?(action)
        return .result()
    }
}
