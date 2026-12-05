import SwiftUI
import UIKit
import CryptoKit
import LocalAuthentication
import CoreLocation
import WidgetKit

struct Banner: Identifiable, Equatable {
    enum Kind { case success, error, info }
    let id = UUID()
    let text: String
    let kind: Kind
}

enum AppTab: Hashable { case remote, vehicle, hazards, alarm, location }

/// How the app reaches the car.
enum ConnectionMode: String, CaseIterable, Identifiable, Codable {
    case bluetooth, cellular, automatic
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bluetooth: return "Bluetooth"
        case .cellular: return "Cellular"
        case .automatic: return "Automatic"
        }
    }
    var explanation: String {
        switch self {
        case .bluetooth: return "Works within about 30 feet of the car. No extra hardware or data plan."
        case .cellular: return "Works from anywhere through your relay server. Needs the bridge's LTE module and a data plan."
        case .automatic: return "Bluetooth when you're near the car, cellular when you're not. Recommended if you have LTE."
        }
    }
}

/// The app's single source of truth: link state, car status, and commands.
@MainActor
final class CarController: ObservableObject {
    /// One controller for the whole app, also used by Siri, Shortcuts and widgets.
    static let shared = CarController()

    @Published private(set) var link: LinkState = .searching
    @Published private(set) var status = CarStatus()
    @Published private(set) var vehicle = VehicleInfo()
    /// Latest cellular check-in from the car (location, time), if using cellular.
    @Published private(set) var cellular: CellularUpdate?
    /// When this phone first saw the "alarm went off" warning.
    @Published private(set) var alarmTriggeredAt: Date?
    @Published private(set) var pending: CarCommand?
    @Published private(set) var hasKey = false
    /// Your cars (1 to 4) and which one the app is controlling.
    @Published private(set) var vehicles: [Vehicle] = []
    @Published private(set) var selectedVehicleID = UUID()
    /// Shows the vehicle switcher sheet.
    @Published var showingVehicles = false
    @Published var banner: Banner?
    /// Outside temperature from the weather near the car, used when the car's own
    /// sensor isn't reporting (the car is off).
    @Published private(set) var weatherCelsius: Double?
    /// Weather is looked up near each vehicle's own spot, and remembered per vehicle.
    private var weatherCache: [UUID: (celsius: Double, at: Date)] = [:]

    /// Check-engine results from the last scan.
    @Published private(set) var diag = DiagReport()
    /// Home shows "Open the trunk?" when this is set (from the button, a widget or Control Center).
    @Published var confirmTrunk = false
    /// A link to open (from a tapped reminder or a Control Center button).
    @Published var pendingLink: URL?
    /// Running parking timers, one per vehicle at most.
    @Published private(set) var parkingTimers: [UUID: ParkingTimer] = ParkingTimer.loadAll()
    /// The timer for the vehicle on screen (another car's timer doesn't show here).
    var parkingTimer: ParkingTimer? { parkingTimers[selectedVehicle.id] }
    /// Shows the maintenance list (also from a tapped reminder).
    @Published var showingMaintenance = false
    /// Adding or removing a family key right now.
    @Published private(set) var familyBusy = false

    /// Set when a start was asked for while the battery is low; Home shows a confirmation.
    @Published var lowBatteryStartWarning: Double?
    @Published var selectedTab: AppTab = .remote

    @Published var demoMode: Bool {
        didSet {
            UserDefaults.standard.set(demoMode, forKey: Keys.demo)
            rebuildTransport()
        }
    }
    /// The vehicle the app is controlling.
    var selectedVehicle: Vehicle {
        vehicles.first { $0.id == selectedVehicleID } ?? vehicles.first ?? Vehicle(name: "My Car")
    }
    var canAddVehicle: Bool { vehicles.count < Vehicle.maxCount }
    /// False on first launch and after the last vehicle is removed (shows the welcome screen).
    var hasVehicles: Bool { !vehicles.isEmpty }

    var carName: String {
        get { selectedVehicle.name }
        set { updateSelected { $0.name = newValue } }
    }
    /// Ask for Face ID (or the passcode) before Unlock and Start.
    @Published var requireFaceID: Bool {
        didSet { UserDefaults.standard.set(requireFaceID, forKey: Keys.faceID) }
    }
    /// Button vibrations.
    @Published var hapticsOn: Bool {
        didSet { UserDefaults.standard.set(hapticsOn, forKey: Haptics.enabledKey) }
    }
    /// Bluetooth / Cellular / Automatic, per vehicle.
    var connectionMode: ConnectionMode {
        get { selectedVehicle.isFamilyKey ? .bluetooth : selectedVehicle.connection }
        set {
            guard newValue != selectedVehicle.connection else { return }
            updateSelected { $0.connection = newValue }
            rebuildTransport()
        }
    }
    /// Your relay server's address, e.g. ember-relay.yourname.workers.dev
    @Published var relayHost: String {
        didSet { UserDefaults.standard.set(relayHost, forKey: Keys.relay) }
    }
    /// Turn on rear defrost automatically after a remote start.
    @Published var defrostOnStart: Bool {
        didSet { UserDefaults.standard.set(defrostOnStart, forKey: Keys.defrost) }
    }
    /// Turn on rear defrost after a remote start when it's near freezing outside.
    @Published var defrostWhenCold: Bool {
        didSet { UserDefaults.standard.set(defrostWhenCold, forKey: Keys.coldDefrost) }
    }
    /// The bridge locks the doors after your phone walks away (it keeps the timer itself).
    @Published var walkAwayLock: Bool {
        didSet {
            UserDefaults.standard.set(walkAwayLock, forKey: Keys.walkAway)
            syncedWalkAway = nil
            syncWalkAwaySetting()
        }
    }
    /// What the connected bridge was last told, so it's only sent when needed.
    private var syncedWalkAway: Bool?

    private var transport: CarTransport?
    private var bannerTask: Task<Void, Never>?

    private enum Keys {
        static let demo = "ember.demoMode"
        static let name = "ember.carName"
        static let defrost = "ember.defrostOnStart"
        static let faceID = "ember.requireFaceID"
        static let mode = "ember.connectionMode"
        static let vehicles = "ember.vehicles"
        static let selected = "ember.selectedVehicle"
        static let relay = "ember.relayHost"
        static let coldDefrost = "ember.defrostWhenCold"
        static let walkAway = "ember.walkAwayLock"
    }

    init() {
        let defaults = UserDefaults.standard
        demoMode = defaults.object(forKey: Keys.demo) as? Bool ?? true
        defrostOnStart = defaults.bool(forKey: Keys.defrost)
        requireFaceID = defaults.bool(forKey: Keys.faceID)
        relayHost = defaults.string(forKey: Keys.relay) ?? ""
        hapticsOn = defaults.object(forKey: Haptics.enabledKey) as? Bool ?? true
        defrostWhenCold = defaults.bool(forKey: Keys.coldDefrost)
        walkAwayLock = defaults.bool(forKey: Keys.walkAway)
        loadVehicles()                      // after every stored property is set
        rebuildTransport()
    }

    // MARK: Commands

    func perform(_ command: CarCommand, source: ActivityEntry.Source = .app) {
        guard pending == nil else { return }
        pending = command   // block double taps until the command finishes
        Task {
            if requireFaceID, command == .unlock || command == .start {
                guard await authenticate(for: command) else { pending = nil; return }
            }
            let ok = await run(command, source: source)
            if ok, command == .start { await defrostAfterStartIfWanted() }
        }
    }

    /// Start, but ask first if the battery is low (the Home screen shows the question).
    func requestStart(source: ActivityEntry.Source = .app) {
        if !status.engineRunning, vehicle.batteryIsLow, let volts = vehicle.batteryVolts {
            lowBatteryStartWarning = volts
            return
        }
        perform(.start, source: source)
    }

    /// Rear defrost once the engine is actually running, if it's set to always,
    /// or if it's cold and "Defrost when it's cold" is on.
    private func defrostAfterStartIfWanted() async {
        var coldText: String?
        if !defrostOnStart {
            guard defrostWhenCold else { return }
            await refreshWeather()
            guard let c = outsideCelsius, c <= 1 else { return }
            coldText = OutsideTemperature.text(c)
        }
        var waited = 0
        while !status.engineRunning && waited < 40 {   // up to 20 s for the engine to catch
            try? await Task.sleep(nanoseconds: 500_000_000)
            waited += 1
        }
        guard status.engineRunning else { return }
        if await run(.aux1, source: .automatic), let coldText {
            show("It's \(coldText) outside, so rear defrost is on.", kind: .info)
        }
    }

    // MARK: Siri, Shortcuts and widgets

    /// Runs a command for Siri / Shortcuts / a widget and returns what to say.
    /// The system has already asked for Face ID or the passcode where needed.
    func runForShortcut(_ command: CarCommand, source: ActivityEntry.Source) async -> (ok: Bool, message: String) {
        guard hasVehicles else { return (false, "Add a vehicle in Ember first.") }
        if command == .start, !status.engineRunning, vehicle.batteryIsLow, let v = vehicle.batteryVolts {
            let text = "The battery is low (\(String(format: "%.1f", v)) V), so I didn't start \(carName). Open Ember to start it anyway."
            ActivityLog.shared.add(ActivityEntry(date: Date(), vehicle: carName, action: "Start",
                                                 succeeded: false, detail: "Battery low", source: source))
            return (false, text)
        }
        guard await waitUntilConnected(seconds: 20) else {
            let text = "Couldn't reach \(carName). \(link.label)."
            ActivityLog.shared.add(ActivityEntry(date: Date(), vehicle: carName, action: command.title,
                                                 succeeded: false, detail: link.label, source: source))
            return (false, text)
        }
        while pending != nil { try? await Task.sleep(nanoseconds: 200_000_000) }
        let ok = await run(command, source: source)
        if ok, command == .start { Task { await defrostAfterStartIfWanted() } }
        if ok { return (true, "\(successText(for: command)) on \(carName).") }
        return (false, banner?.text ?? "That didn't work. Open Ember for details.")
    }

    /// Best outside temperature: the car's sensor if it's reporting, else the weather.
    var outsideCelsius: Double? { vehicle.outsideCelsius ?? weatherCelsius }
    var outsideIsFromCar: Bool { vehicle.outsideCelsius != nil }

    /// Fetches the weather near the car at most every 15 minutes.
    func refreshWeather() async {
        let id = selectedVehicle.id
        if let cached = weatherCache[id] {
            weatherCelsius = cached.celsius
            if Date().timeIntervalSince(cached.at) < 15 * 60 { return }
        } else {
            weatherCelsius = nil   // never show another car's weather
        }
        guard let spot = savedSpot(of: selectedVehicle) ?? OutsideTemperature.phoneCoordinate,
              let c = await OutsideTemperature.celsius(at: spot) else { return }
        weatherCache[id] = (c, Date())
        if selectedVehicle.id == id { weatherCelsius = c }
    }

    /// Where this phone last saw a vehicle parked.
    func savedSpot(of v: Vehicle) -> CLLocationCoordinate2D? {
        guard let data = UserDefaults.standard.data(forKey: v.spotKey),
              let spot = try? JSONDecoder().decode(CarLocator.CarSpot.self, from: data) else { return nil }
        return spot.coordinate
    }

    /// A one-line summary for "What's my car's status?".
    var statusSummary: String {
        guard link.isUsable else { return "\(carName): \(link.label)." }
        var parts: [String] = []
        switch status.lock {
        case .locked: parts.append("locked")
        case .unlocked: parts.append("unlocked")
        case .unknown: break
        }
        if status.engineRunning {
            parts.append(status.secondsRemaining > 0 ? "running, \(status.secondsRemaining / 60) minutes left" : "running")
        } else {
            parts.append("engine off")
        }
        if let f = vehicle.fuelPercent { parts.append("\(f)% fuel") }
        if let v = vehicle.batteryVolts { parts.append(String(format: "battery %.1f V", v)) }
        if let c = vehicle.cabinCelsius { parts.append("\(OutsideTemperature.text(c)) inside") }
        if let o = outsideCelsius { parts.append("\(OutsideTemperature.text(o)) outside") }
        return "\(carName) is " + parts.joined(separator: ", ") + "."
    }

    /// Waits briefly for the car to report in, then summarizes it.
    func statusForShortcut() async -> String {
        guard hasVehicles else { return "You haven't added a vehicle in Ember yet." }
        guard await waitUntilConnected(seconds: 15) else { return "Couldn't reach \(carName). \(link.label)." }
        if status.lock == .unknown && !status.engineRunning {
            try? await Task.sleep(nanoseconds: 1_000_000_000)   // first status arrives right after connecting
        }
        return statusSummary
    }

    private func waitUntilConnected(seconds: Double) async -> Bool {
        transport?.start()
        let deadline = Date().addingTimeInterval(seconds)
        while !link.isUsable && Date() < deadline {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return link.isUsable
    }

    /// Tells the bridge whether to lock after the phone walks away. Sent quietly
    /// each time the app connects, since the bridge doesn't remember it after a power cut.
    private func syncWalkAwaySetting() {
        guard link.isUsable, !demoMode, syncedWalkAway != walkAwayLock, pending == nil, let transport else { return }
        let want = walkAwayLock
        syncedWalkAway = want
        Task {
            do { try await transport.send(want ? .walkAwayOn : .walkAwayOff) }
            catch { if syncedWalkAway == want { syncedWalkAway = nil } }
        }
    }

    private func authenticate(for command: CarCommand) async -> Bool {
        let context = LAContext()
        var problem: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            show("Set up Face ID or a passcode on this iPhone, or turn off Face ID protection in Settings.", kind: .error)
            return false
        }
        let reason = command == .start ? "Confirm it's you before starting the car." : "Confirm it's you before unlocking the car."
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            show("Cancelled. Nothing was sent to the car.", kind: .info)
            return false
        }
    }

    /// Forgets the remembered bridge so the app searches for one again
    /// (use after replacing the ESP32 board).
    func forgetBridge() {
        UserDefaults.standard.removeObject(forKey: selectedVehicle.peripheralKey)
        rebuildTransport()
        show("Searching for a bridge nearby.", kind: .info)
    }

    var appVersion: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = info?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }

    /// Demo mode only: pretend the alarm went off so the Alarm tab can be tried out.
    func simulateAlarm() {
        (transport as? DemoTransport)?.simulateAlarm()
    }

    /// Explains the hold gesture when someone just taps the power button.
    func holdHint(panic: Bool = false) {
        Haptics.tap()
        if panic {
            show("Press and hold for one second to sound the panic alarm. This prevents accidental alarms.", kind: .info)
            return
        }
        show(status.engineRunning
             ? "Slide the button all the way across to stop the engine."
             : "Slide the button all the way across to start. This prevents accidental starts.",
             kind: .info)
    }

    /// Shows a short message above the tab bar.
    func notify(_ text: String, kind: Banner.Kind) { show(text, kind: kind) }

    /// Where to show the selected car on a map: a pretend spot in demo mode, the car's
    /// own cellular GPS when that's newer, otherwise the spot this phone saved.
    func mapSpot(locator: CarLocator) -> CLLocationCoordinate2D? {
        if demoMode {
            let base = locator.me?.coordinate ?? CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194)
            return CLLocationCoordinate2D(latitude: base.latitude + 0.0011, longitude: base.longitude + 0.0009)
        }
        if let c = cellular, let lat = c.latitude, let lon = c.longitude {
            let time = c.fixTime ?? c.checkIn
            if let saved = locator.carSpot, link == .ready || saved.time > time { return saved.coordinate }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        return locator.carSpot?.coordinate
    }

    private func run(_ command: CarCommand, source: ActivityEntry.Source = .app) async -> Bool {
        guard let transport else { return false }
        pending = command
        defer { pending = nil }
        let name = carName
        do {
            try await transport.send(command)
            Haptics.success()
            show(successText(for: command), kind: .success)
            ActivityLog.shared.add(ActivityEntry(date: Date(), vehicle: name, action: command.title,
                                                 succeeded: true, detail: nil, source: source))
            return true
        } catch {
            Haptics.error()
            show(error.localizedDescription, kind: .error)
            ActivityLog.shared.add(ActivityEntry(date: Date(), vehicle: name, action: command.title,
                                                 succeeded: false, detail: error.localizedDescription, source: source))
            return false
        }
    }

    private func successText(for command: CarCommand) -> String {
        switch command {
        case .lock: return "Doors locked"
        case .unlock: return "Doors unlocked"
        case .start: return status.runStatusWired ? "Start sent to the car" : "Engine started"
        case .stop: return "Engine off"
        case .aux1: return "Rear defrost turned on"
        case .hazardsOn: return "Hazard lights on"
        case .hazardsOff: return "Hazard lights off"
        case .panicOn: return "Panic alarm on"
        case .panicOff: return "Panic alarm stopped"
        case .alarmAck: return "Alarm warning cleared"
        case .walkAwayOn: return "Walk-away lock is on"
        case .walkAwayOff: return "Walk-away lock is off"
        case .trunk: return "Trunk opened"
        case .dtcScan: return "Checking for codes"
        case .dtcClear: return "Check-engine codes cleared"
        }
    }


    // MARK: Check-engine codes

    /// Asks the bridge to read the codes; results arrive a couple of seconds later.
    func scanCodes() {
        guard pending == nil else { return }
        guard link != .cellular else {
            show("Checking codes needs Bluetooth. Be next to the car with it turned on.", kind: .info)
            return
        }
        diag.scanning = true
        Task {
            let ok = await run(.dtcScan)
            if !ok { diag.scanning = false }   // e.g. the car is off
            // Safety net if the results never arrive.
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if diag.scanning { diag.scanning = false }
        }
    }

    /// Clears the codes and turns off the check-engine light (owner only).
    func clearCodes() {
        guard pending == nil else { return }
        Task {
            guard await run(.dtcClear) else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)   // then check that they stayed cleared
            if pending == nil { scanCodes() }
        }
    }

    // MARK: Family access

    /// Gives someone their own key for this car. Returns the invite to share, or an error.
    func addFamilyMember(name: String, passkey: String) async -> Result<FamilyInvite, FamilyError> {
        let v = selectedVehicle
        guard !v.isFamilyKey else { return .failure(.message("Only the car's owner can share access.")) }
        guard let transport, link.isUsable else { return .failure(.message("Be next to the car with Bluetooth on, then try again.")) }
        let used = Set(v.family.map(\.slot))
        guard let slot = (0..<4).first(where: { !used.contains($0) }) else {
            return .failure(.message("All 4 family keys are in use. Remove one first."))
        }
        var newKey = Data(count: 32)
        guard newKey.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }) == errSecSuccess else {
            return .failure(.message("Couldn't make a new key. Try again."))
        }
        let owner = SecretStore.load(account: v.keychainAccount).map { SymmetricKey(data: $0) }
        let bridgeId = owner.map { EmberCloud.ids(key: $0).carId } ?? String(repeating: "0", count: 16)
        familyBusy = true
        defer { familyBusy = false }
        do {
            try await transport.sendKey(.add, slot: UInt8(slot), key: newKey)
        } catch {
            return .failure(.message(error.localizedDescription))
        }
        let digits = passkey.filter(\.isNumber)
        updateSelected {
            $0.family.append(FamilyMember(name: name.isEmpty ? "Family member" : name, slot: slot))
            if !digits.isEmpty { $0.bridgePasskey = digits }
        }
        ActivityLog.shared.add(ActivityEntry(date: Date(), vehicle: v.name, action: "Shared access",
                                             succeeded: true, detail: name, source: .app))
        return .success(FamilyInvite(slot: slot, bridgeIdHex: bridgeId, keyHex: newKey.hex,
                                     passkey: digits, carName: v.name))
    }

    /// Turns off someone's key. Their phone stops working with this car right away.
    func removeFamilyMember(_ member: FamilyMember) async -> String? {
        guard let transport, link.isUsable else { return "Be next to the car with Bluetooth on, then try again." }
        familyBusy = true
        defer { familyBusy = false }
        do {
            try await transport.sendKey(.remove, slot: UInt8(member.slot), key: nil)
        } catch {
            return error.localizedDescription
        }
        updateSelected { $0.family.removeAll { $0.id == member.id } }
        ActivityLog.shared.add(ActivityEntry(date: Date(), vehicle: carName, action: "Removed access",
                                             succeeded: true, detail: member.name, source: .app))
        return nil
    }

    /// Adds a car from a family invite (someone else's car, using your own key).
    func addFamilyVehicle(_ invite: FamilyInvite) -> String? {
        guard canAddVehicle else { return "You can add up to \(Vehicle.maxCount) vehicles." }
        var v = Vehicle(name: invite.carName.isEmpty ? "Family car" : invite.carName)
        v.familySlot = invite.slot
        v.bridgeIdHex = invite.bridgeIdHex
        v.bridgePasskey = invite.passkey.isEmpty ? nil : invite.passkey
        v.connection = .bluetooth
        if demoMode { demoMode = false }   // a real key: talk to the real car
        let error = addVehicle(v, keyHex: invite.keyHex)
        if error == nil {
            show(invite.passkey.isEmpty ? "Added. Go to the car to pair."
                                        : "Added. At the car, enter passkey \(invite.passkey) when your iPhone asks.",
                 kind: .success)
        }
        return error
    }

    /// Puts a family invite's key on the vehicle being edited in Settings.
    func applyFamilyInvite(_ invite: FamilyInvite) {
        guard let data = SecretStore.parseHex(invite.keyHex),
              SecretStore.save(data, account: selectedVehicle.keychainAccount) else { return }
        updateSelected {
            $0.familySlot = invite.slot
            $0.bridgeIdHex = invite.bridgeIdHex
            $0.bridgePasskey = invite.passkey.isEmpty ? nil : invite.passkey
            $0.connection = .bluetooth
        }
        hasKey = true
        rebuildTransport()
    }

    enum FamilyError: Error { case message(String) }

    // MARK: Maintenance

    func updateMaintenance(_ item: MaintenanceItem) {
        updateSelected { v in
            if let i = v.maintenance.firstIndex(where: { $0.id == item.id }) { v.maintenance[i] = item } else { v.maintenance.append(item) }
        }
        rescheduleMaintenance()
    }

    func deleteMaintenance(_ item: MaintenanceItem) {
        updateSelected { $0.maintenance.removeAll { $0.id == item.id } }
        rescheduleMaintenance()
    }

    func rescheduleMaintenance() {
        let all = vehicles
        Task { await Reminders.scheduleMaintenance(for: all) }
    }

    // MARK: Parking timer

    func startParking(ends: Date, remind: Set<Int>, spot: CLLocationCoordinate2D?, place: String?) {
        let t = ParkingTimer(vehicleId: selectedVehicle.id, vehicleName: carName, ends: ends, remindMinutesBefore: remind.sorted(),
                             latitude: spot?.latitude, longitude: spot?.longitude, place: place)
        parkingTimers[t.vehicleId] = t
        ParkingTimer.saveAll(parkingTimers)
        ParkingTimer.rememberChoice(t.remindMinutesBefore)
        Task {
            if await Reminders.ensureAllowed() {
                await Reminders.schedule(t)
            } else {
                show("Turn on notifications for Ember in iPhone Settings to get parking reminders.", kind: .info)
            }
        }
    }

    func addParkingTime(minutes: Int) {
        guard var t = parkingTimer else { return }
        t.ends = max(t.ends, Date()).addingTimeInterval(TimeInterval(minutes * 60))
        parkingTimers[t.vehicleId] = t
        ParkingTimer.saveAll(parkingTimers)
        Task { await Reminders.schedule(t) }
    }

    func stopParking() {
        stopParking(for: selectedVehicle.id)
    }

    func stopParking(for vehicle: UUID) {
        guard parkingTimers.removeValue(forKey: vehicle) != nil else { return }
        ParkingTimer.saveAll(parkingTimers)
        Task { await Reminders.cancelParking(for: vehicle) }
    }

    // MARK: Status widget

    private var lastSnapshot: StatusSnapshot?

    /// Shares the latest status with the Home Screen widget. Only reloads the widget
    /// when something it shows has changed (not on every countdown tick).
    private func publishStatusSnapshot() {
        guard hasVehicles, !demoMode, link.isUsable else { return }
        let s = StatusSnapshot(name: carName, type: selectedVehicle.type.rawValue,
                               locked: status.lock == .unknown ? nil : status.lock == .locked,
                               running: status.engineRunning, fuelPercent: vehicle.fuelPercent,
                               cabinCelsius: vehicle.cabinCelsius.map { ($0 * 2).rounded() / 2 },
                               outsideCelsius: outsideCelsius.map { $0.rounded() },
                               batteryVolts: vehicle.batteryVolts.map { ($0 * 10).rounded() / 10 },
                               checkEngine: diag.lightOn || !diag.codes.isEmpty, updated: Date())
        var same = s
        same.updated = lastSnapshot?.updated ?? s.updated
        if let last = lastSnapshot, last == same, Date().timeIntervalSince(last.updated) < 15 * 60 { return }
        lastSnapshot = s
        StatusStore.save(s)
        WidgetCenter.shared.reloadTimelines(ofKind: StatusStore.widgetKind)
    }

    // MARK: Bridge key

    /// Returns false if the text isn't a valid 64-character hex key.
    func saveKey(hex: String) -> Bool {
        guard let data = SecretStore.parseHex(hex),
              SecretStore.save(data, account: selectedVehicle.keychainAccount) else { return false }
        hasKey = true
        rebuildTransport()
        return true
    }

    func removeKey() {
        SecretStore.delete(account: selectedVehicle.keychainAccount)
        hasKey = false
    }

    // MARK: Vehicles

    /// Loads saved vehicles, or turns the single-car setup into vehicle #1.
    private func loadVehicles() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Keys.vehicles),
           let saved = try? JSONDecoder().decode([Vehicle].self, from: data) {
            vehicles = saved
            if let idString = defaults.string(forKey: Keys.selected), let id = UUID(uuidString: idString),
               saved.contains(where: { $0.id == id }) {
                selectedVehicleID = id
            } else if let first = saved.first {
                selectedVehicleID = first.id
            }
        } else if defaults.string(forKey: Keys.name) == nil,
                  SecretStore.load(account: SecretStore.legacyAccount) == nil,
                  defaults.string(forKey: "ember.bridgePeripheralID") == nil {
            // Brand-new install: start with no vehicles (the welcome screen).
            vehicles = []
            saveVehicles()
        } else {
            // First run of the multi-car version: keep everything about the existing car.
            var first = Vehicle(name: defaults.string(forKey: Keys.name) ?? "My Car")
            first.connection = ConnectionMode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .bluetooth
            if let key = SecretStore.load(account: SecretStore.legacyAccount) {
                SecretStore.save(key, account: first.keychainAccount)
                SecretStore.delete(account: SecretStore.legacyAccount)
            }
            if let bridge = defaults.string(forKey: "ember.bridgePeripheralID") {
                defaults.set(bridge, forKey: first.peripheralKey)
                defaults.removeObject(forKey: "ember.bridgePeripheralID")
            }
            if let spot = defaults.data(forKey: "ember.carSpot") {
                defaults.set(spot, forKey: first.spotKey)
                defaults.removeObject(forKey: "ember.carSpot")
            }
            vehicles = [first]
            selectedVehicleID = first.id
            defaults.removeObject(forKey: Keys.name)
            saveVehicles()
        }
        hasKey = SecretStore.load(account: selectedVehicle.keychainAccount) != nil
    }

    private func saveVehicles() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(vehicles) { defaults.set(data, forKey: Keys.vehicles) }
        defaults.set(selectedVehicleID.uuidString, forKey: Keys.selected)
    }

    private func updateSelected(_ change: (inout Vehicle) -> Void) {
        guard let i = vehicles.firstIndex(where: { $0.id == selectedVehicleID }) else { return }
        change(&vehicles[i])
        saveVehicles()
    }

    /// Switch which car the app controls.
    func selectVehicle(_ id: UUID) {
        guard id != selectedVehicleID, vehicles.contains(where: { $0.id == id }) else { return }
        selectedVehicleID = id
        saveVehicles()
        hasKey = SecretStore.load(account: selectedVehicle.keychainAccount) != nil
        alarmTriggeredAt = nil
        lowBatteryStartWarning = nil   // a question about the other car
        confirmTrunk = false
        rebuildTransport()
        Haptics.tap()
        show("Now controlling \(selectedVehicle.name)", kind: .info)
    }

    /// Adds a car (max 4). `keyHex` is optional; it can be added later in Settings.
    /// Returns an error message, or nil on success.
    func addVehicle(_ vehicle: Vehicle, keyHex: String) -> String? {
        guard canAddVehicle else { return "You can add up to \(Vehicle.maxCount) vehicles." }
        let trimmed = keyHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            guard let key = SecretStore.parseHex(trimmed) else {
                return "That isn't a 64-character key. Copy the exact EMBER_SECRET_HEX value from that car's config.h."
            }
            SecretStore.save(key, account: vehicle.keychainAccount)
        }
        vehicles.append(vehicle)
        saveVehicles()
        selectVehicle(vehicle.id)
        return nil
    }

    /// Saves edits to a car. A non-empty `keyHex` replaces its bridge key.
    func updateVehicle(_ vehicle: Vehicle, keyHex: String) -> String? {
        guard let i = vehicles.firstIndex(where: { $0.id == vehicle.id }) else { return nil }
        let trimmed = keyHex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            guard let key = SecretStore.parseHex(trimmed) else {
                return "That isn't a 64-character key. Copy the exact EMBER_SECRET_HEX value from that car's config.h."
            }
            SecretStore.save(key, account: vehicle.keychainAccount)
        }
        let connectionChanged = vehicles[i].connection != vehicle.connection
        vehicles[i] = vehicle
        saveVehicles()
        if vehicle.id == selectedVehicleID {
            hasKey = SecretStore.load(account: vehicle.keychainAccount) != nil
            if connectionChanged || !trimmed.isEmpty { rebuildTransport() }
        }
        return nil
    }

    func hasKey(for vehicle: Vehicle) -> Bool {
        SecretStore.load(account: vehicle.keychainAccount) != nil
    }

    /// Removes a car and everything stored for it, including its reminders.
    func deleteVehicle(_ id: UUID) {
        guard let v = vehicles.first(where: { $0.id == id }) else { return }
        stopParking(for: id)
        weatherCache[id] = nil
        SecretStore.delete(account: v.keychainAccount)
        UserDefaults.standard.removeObject(forKey: v.peripheralKey)
        UserDefaults.standard.removeObject(forKey: v.spotKey)
        vehicles.removeAll { $0.id == id }
        if let next = vehicles.first, id == selectedVehicleID {
            selectedVehicleID = next.id
            hasKey = SecretStore.load(account: selectedVehicle.keychainAccount) != nil
            rebuildTransport()
        } else if vehicles.isEmpty {
            hasKey = false
            alarmTriggeredAt = nil
            rebuildTransport()     // stops talking to any bridge
        }
        saveVehicles()
        rescheduleMaintenance()    // drops the removed car's maintenance reminders
    }

    /// "Try the demo car" on the welcome screen: a pretend car to explore with.
    func addDemoVehicle() {
        var demo = Vehicle(name: "Demo car")
        demo.type = .hatchback
        demo.color = .red
        demo.year = "2021"
        if !demoMode { demoMode = true }
        _ = addVehicle(demo, keyHex: "")
    }

    // MARK: Lifecycle

    /// Call after the relay address changes, so cellular uses the new one.
    func relayHostChanged() {
        if connectionMode != .bluetooth && !demoMode { rebuildTransport() }
    }

    func appBecameActive() {
        transport?.start()   // reconnects if the link dropped while in the background
    }

    private func rebuildTransport() {
        transport?.stop()
        guard hasVehicles else {
            transport = nil
            status = CarStatus()
            vehicle = VehicleInfo()
            cellular = nil
            link = .searching
            RunningActivity.end()
            return
        }
        let current = selectedVehicle
        let key = { SecretStore.load(account: current.keychainAccount).map { SymmetricKey(data: $0) } }
        // A family key works over Bluetooth only, and needs the owner's car ID to find the bridge.
        let slot = current.familySlot.map { UInt8($0) }
        let bridgeId = current.bridgeIdHex.flatMap { Data(hexString: $0) }
        let ble = { BLETransport(secret: key, peripheralKey: current.peripheralKey, familySlot: slot, bridgeId: bridgeId) }
        let t: CarTransport
        if demoMode {
            t = DemoTransport()
        } else {
            switch connectionMode {
            case .bluetooth: t = ble()
            case .cellular: t = CloudTransport(host: relayHost, key: key)
            case .automatic: t = AutoTransport(ble: ble(), cloud: CloudTransport(host: relayHost, key: key))
            }
        }
        // Every callback checks it still comes from the current vehicle's connection, so a
        // late message from the car you just switched away from can't land on this one.
        t.onLinkChange = { [weak self, weak t] new in
            guard let self, let t, self.transport === t else { return }
            self.link = new
            if new.isUsable { self.syncWalkAwaySetting() } else { self.syncedWalkAway = nil }
        }
        t.onStatus = { [weak self, weak t] new in
            guard let self, let t, self.transport === t else { return }
            if new.alarmTriggered && !self.status.alarmTriggered {
                self.alarmTriggeredAt = Date()
                Haptics.error()
                self.show("Your car alarm went off. Open the Alarm tab for details.", kind: .error)
            }
            if !new.alarmTriggered { self.alarmTriggeredAt = nil }
            if self.status.lock == .unlocked, new.lock == .locked, self.pending == nil, !self.demoMode {
                // Locked by the bridge itself (walk-away lock) rather than by a command.
                ActivityLog.shared.add(ActivityEntry(date: Date(), vehicle: self.carName, action: "Lock",
                                                     succeeded: true, detail: "Walk-away lock or another device",
                                                     source: .automatic))
            }
            self.status = new
            RunningActivity.update(vehicle: self.selectedVehicle.id, name: self.carName, type: self.selectedVehicle.type, status: new)
            self.publishStatusSnapshot()
        }
        t.onError = { [weak self, weak t] message in
            guard let self, let t, self.transport === t else { return }
            self.show(message, kind: .error)
        }
        t.onVehicle = { [weak self, weak t] new in
            guard let self, let t, self.transport === t else { return }
            self.vehicle = new
            self.publishStatusSnapshot()
        }
        t.onCellular = { [weak self, weak t] new in
            guard let self, let t, self.transport === t else { return }
            self.cellular = new
        }
        t.onDiag = { [weak self, weak t] new in
            guard let self, let t, self.transport === t else { return }
            var d = new
            // A re-read of the same results keeps its original time.
            if d.haveResults, !self.diag.scanning, self.diag.haveResults, d.codes == self.diag.codes {
                d.checkedAt = self.diag.checkedAt ?? d.checkedAt
            }
            if self.diag.scanning, !d.scanning, d.haveResults {
                self.show(d.codes.isEmpty ? "No check-engine codes. All clear."
                                          : "Found \(d.codes.count) code\(d.codes.count == 1 ? "" : "s"). See the Vehicle tab.",
                          kind: d.codes.isEmpty ? .success : .info)
            }
            self.diag = d
            self.publishStatusSnapshot()
        }
        transport = t
        status = CarStatus()
        vehicle = VehicleInfo()
        diag = DiagReport()
        cellular = nil
        link = demoMode ? .demo : (connectionMode == .cellular ? .cellularWaiting : .searching)
        t.start()
    }

    private func show(_ text: String, kind: Banner.Kind) {
        let b = Banner(text: text, kind: kind)
        banner = b
        bannerTask?.cancel()
        bannerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: kind == .success ? 2_500_000_000 : 5_000_000_000)
            guard !Task.isCancelled, self?.banner == b else { return }
            self?.banner = nil
        }
    }
}

enum Haptics {
    static let enabledKey = "ember.haptics"
    private static var on: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    // Made once and reused: creating a generator per tap adds a little delay.
    @MainActor private static let notifier = UINotificationFeedbackGenerator()
    @MainActor private static let impact = UIImpactFeedbackGenerator(style: .medium)
    @MainActor static func success() { if on { notifier.notificationOccurred(.success); notifier.prepare() } }
    @MainActor static func error() { if on { notifier.notificationOccurred(.error); notifier.prepare() } }
    @MainActor static func tap() { if on { impact.impactOccurred(); impact.prepare() } }
}
