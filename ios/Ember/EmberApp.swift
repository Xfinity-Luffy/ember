import SwiftUI
import UserNotifications

@main
struct EmberApp: App {
    @StateObject private var car = CarController.shared
    @StateObject private var locator = CarLocator()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Tapped reminders open the right screen.
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        // Control Center / Lock Screen buttons hand their action to the app.
        EmberControlIntent.handler = { action in CarController.shared.pendingLink = EmberLink.url(action) }
    }

    var body: some Scene {
        WindowGroup {
            AppearanceRoot {
                ContentView()
                    .environmentObject(car)
                    .environmentObject(locator)
                    .tint(Palette.accent)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                car.appBecameActive()
                locator.start()
            } else if phase == .background {
                locator.stop()
            }
        }
    }
}
