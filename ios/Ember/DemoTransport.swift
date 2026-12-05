import Foundation

/// A pretend car, so the app can be used before the bridge is installed
/// (and in the Xcode simulator, which has no Bluetooth).
@MainActor
final class DemoTransport: CarTransport {
    var onLinkChange: ((LinkState) -> Void)?
    var onStatus: ((CarStatus) -> Void)?
    var onError: ((String) -> Void)?
    var onVehicle: ((VehicleInfo) -> Void)?
    var onCellular: ((CellularUpdate) -> Void)?
    var onDiag: ((DiagReport) -> Void)?

    /// Sample check-engine codes until "cleared".
    private var demoCodes = ["P0456", "P0128"]

    private var status = CarStatus()
    private var ticker: Task<Void, Never>?
    private let runSeconds = 15 * 60
    private let hazardSeconds = 10 * 60
    private let panicSeconds = 30

    init() {
        status.runStatusWired = true
        status.lock = .locked
        status.alarmWired = true
    }

    func start() {
        onLinkChange?(.demo)
        onStatus?(status)
        // Sample readings so the Vehicle tab has something to show (one tire a bit low,
        // a cold morning: the cabin warms up while the engine runs).
        onVehicle?(info)
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.tick()
            }
        }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
    }

    func send(_ command: CarCommand) async throws {
        try await Task.sleep(nanoseconds: 700_000_000)   // feel like a real round trip
        let result: CommandResult
        switch command {
        case .lock:
            status.lock = .locked; result = .ok
        case .unlock:
            status.lock = .unlocked; result = .ok
        case .start:
            if status.engineRunning { result = .alreadyRunning }
            else { status.engineRunning = true; status.secondsRemaining = runSeconds; result = .ok }
        case .stop:
            if !status.engineRunning { result = .notRunning }
            else { status.engineRunning = false; status.secondsRemaining = 0; result = .ok }
        case .aux1:
            result = status.engineRunning ? .ok : .notRunning
        case .hazardsOn:
            status.hazardsOn = true; status.hazardSecondsRemaining = hazardSeconds; result = .ok
        case .hazardsOff:
            status.hazardsOn = false; status.hazardSecondsRemaining = 0; result = .ok
        case .panicOn:
            status.panicOn = true; status.panicSecondsRemaining = panicSeconds; result = .ok
        case .panicOff:
            status.panicOn = false; status.panicSecondsRemaining = 0; result = .ok
        case .alarmAck:
            status.alarmTriggered = false; result = .ok
        case .walkAwayOn, .walkAwayOff, .trunk:
            result = .ok
        case .dtcScan:
            var d = DiagReport()
            d.haveResults = true
            d.codes = demoCodes
            d.lightOn = !demoCodes.isEmpty
            d.checkedAt = Date()
            result = .ok
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)   // like a real scan
                self?.onDiag?(d)
            }
        case .dtcClear:
            demoCodes = []
            var d = DiagReport()
            d.haveResults = true
            d.checkedAt = Date()
            onDiag?(d)
            result = .ok
        }
        if command == .unlock { status.alarmTriggered = false }
        status.lastResult = result
        status.sequence &+= 1
        onStatus?(status)
        if result != .ok { throw CarError.rejected(result) }
    }

    func sendKey(_ op: KeyOperation, slot: UInt8, key: Data?) async throws {
        try await Task.sleep(nanoseconds: 700_000_000)
    }

    func simulateAlarm() {
        status.alarmTriggered = true
        onStatus?(status)
    }

    private var info = VehicleInfo(fuelPercent: 62, fuelAgeMinutes: 14,
                                   tiresPSI: [36.0, 35.5, 36.0, 29.5], tiresAgeMinutes: 14,
                                   batteryVolts: 12.6, outsideCelsius: -3, cabinCelsius: 1)
    private var ticks = 0

    private func tick() {
        guard status.engineRunning || status.hazardsOn || status.panicOn else { return }
        ticks += 1
        if status.engineRunning, ticks % 4 == 0, let cabin = info.cabinCelsius, cabin < 21 {
            info.cabinCelsius = min(21, cabin + 0.5)      // heater warming the cabin
            onVehicle?(info)
        }
        if status.engineRunning {
            status.secondsRemaining -= 1
            if status.secondsRemaining <= 0 { status.engineRunning = false; status.secondsRemaining = 0 }
        }
        if status.hazardsOn {
            status.hazardSecondsRemaining -= 1
            if status.hazardSecondsRemaining <= 0 { status.hazardsOn = false; status.hazardSecondsRemaining = 0 }
        }
        if status.panicOn {
            status.panicSecondsRemaining -= 1
            if status.panicSecondsRemaining <= 0 { status.panicOn = false; status.panicSecondsRemaining = 0 }
        }
        onStatus?(status)
    }
}
