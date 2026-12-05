import Foundation
import CoreBluetooth
import CryptoKit
import Security

/// Wire protocol shared with the Ember Bridge firmware (EmberBridge.ino).
/// If you change anything here, change it there too.
enum EmberProtocol {
    static let service   = CBUUID(string: "e1ff55ff-6a97-433b-bea8-9ec4b34f384e")
    static let challenge = CBUUID(string: "19761279-973c-47a5-8d3d-08d03f22677c")
    static let command   = CBUUID(string: "6a4d6a66-0fe9-48ca-878e-238060417a9d")
    static let status    = CBUUID(string: "7bdb2e96-9fcf-4522-b098-7264afa1c44d")
    static let vehicle   = CBUUID(string: "c8877ecc-75f8-4914-a91b-f18cdebf0910")   // optional (newer bridges)
    static let diag      = CBUUID(string: "5d1f9f4a-3b8e-4c47-9a0e-2a6c1e7d8b31")   // optional: check-engine codes

    static let nonceLength = 16
    static let macLength = 16
    private static let domain = Data("EMBR".utf8)

    /// Command packet: [cmd][first 16 bytes of HMAC-SHA256(secret, "EMBR" || nonce || cmd)]
    /// A family key adds its slot: [cmd][slot][mac].
    static func commandPacket(_ command: CarCommand, nonce: Data, secret: SymmetricKey, slot: UInt8? = nil) -> Data {
        var message = domain
        message.append(nonce)
        message.append(command.rawValue)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: secret)
        var packet = Data([command.rawValue])
        if let slot { packet.append(slot) }
        packet.append(Data(mac).prefix(macLength))
        return packet
    }

    /// Family key add/remove, owner key only, bound to the challenge (see EmberBridge.ino):
    /// [op][slot][new key XOR HMAC(owner,"EMBX"||nonce)][HMAC(owner,"EMBK"||nonce||op||slot||those 32)[0..16]]
    static func keyPacket(_ op: KeyOperation, slot: UInt8, newKey: Data?, nonce: Data, owner: SymmetricKey) -> Data {
        let stream = Data(HMAC<SHA256>.authenticationCode(for: Data("EMBX".utf8) + nonce, using: owner))
        let plain = newKey ?? Data(count: 32)
        var packet = Data([op.rawValue, slot])
        packet.append(Data(zip(plain, stream).map { $0 ^ $1 }))
        let mac = HMAC<SHA256>.authenticationCode(for: Data("EMBK".utf8) + nonce + packet, using: owner)
        packet.append(Data(mac).prefix(macLength))
        return packet
    }
}

enum KeyOperation: UInt8 {
    case add = 0x10, remove = 0x11
}

enum CarCommand: UInt8, CaseIterable {
    case lock = 0x01
    case unlock = 0x02
    case start = 0x03
    case stop = 0x04
    case aux1 = 0x05   // rear defrost by default
    case hazardsOn = 0x06
    case hazardsOff = 0x07
    case panicOn = 0x08
    case panicOff = 0x09
    case alarmAck = 0x0A  // clear the "alarm went off" warning
    case walkAwayOn = 0x0B   // bridge locks the doors after the phone walks away
    case walkAwayOff = 0x0C
    case trunk = 0x0D        // pop the trunk / liftgate
    case dtcScan = 0x0E      // read check-engine codes
    case dtcClear = 0x0F     // clear them (owner only)

    /// Short name for the activity log.
    var title: String {
        switch self {
        case .lock: return "Lock"
        case .unlock: return "Unlock"
        case .start: return "Start"
        case .stop: return "Stop"
        case .aux1: return "Rear defrost"
        case .hazardsOn: return "Hazards on"
        case .hazardsOff: return "Hazards off"
        case .panicOn: return "Panic alarm"
        case .panicOff: return "Panic off"
        case .alarmAck: return "Clear alarm"
        case .walkAwayOn: return "Walk-away lock on"
        case .walkAwayOff: return "Walk-away lock off"
        case .trunk: return "Open trunk"
        case .dtcScan: return "Check engine codes"
        case .dtcClear: return "Clear engine codes"
        }
    }

    var verb: String {
        switch self {
        case .lock: return "Locking"
        case .unlock: return "Unlocking"
        case .start: return "Starting"
        case .stop: return "Stopping"
        case .aux1: return "Defrost"
        case .hazardsOn: return "Hazards on"
        case .hazardsOff: return "Hazards off"
        case .panicOn: return "Panic"
        case .panicOff: return "Stopping panic"
        case .alarmAck: return "Clearing alarm"
        case .walkAwayOn, .walkAwayOff: return "Updating walk-away lock"
        case .trunk: return "Opening trunk"
        case .dtcScan: return "Checking"
        case .dtcClear: return "Clearing codes"
        }
    }
}

enum CommandResult: UInt8 {
    case none = 0, ok, badAuth, alreadyRunning, notRunning, lockedOut, badFormat, unsupported, carOff, ownerOnly

    var errorMessage: String? {
        switch self {
        case .none, .ok: return nil
        case .badAuth: return "The bridge rejected the key. Check the bridge key in Settings."
        case .alreadyRunning: return "The engine is already running or starting."
        case .notRunning: return "The engine isn't running."
        case .lockedOut: return "Too many bad attempts. The bridge is locked for a minute."
        case .badFormat: return "The bridge didn't understand that command."
        case .unsupported: return "That output isn't wired on the bridge."
        case .carOff: return "Turn the car on first (the engine, or just the ignition)."
        case .ownerOnly: return "Only the car's owner can do that."
        }
    }
}

enum LockState: Equatable { case unknown, locked, unlocked }

struct CarStatus: Equatable {
    var engineRunning = false
    var runStatusWired = false
    var lock: LockState = .unknown
    var secondsRemaining = 0
    var lastResult: CommandResult = .none
    var sequence: UInt8 = 0
    var hazardsOn = false
    var hazardSecondsRemaining = 0
    var panicOn = false
    var panicSecondsRemaining = 0
    /// The alarm went off and nobody has acknowledged it yet.
    var alarmTriggered = false
    /// The bridge has the "alarm triggered" input wired.
    var alarmWired = false

    /// Status packet: [ver=1][flags][secs LE16][lastResult][seq][hazard secs LE16][panic secs LE16]
    /// (older bridges send only the first 6 bytes)
    init() {}
    init?(packet d: Data) {
        let b = [UInt8](d)
        guard b.count >= 6, b[0] == 1 else { return nil }
        let flags = b[1]
        engineRunning = flags & 0x01 != 0
        runStatusWired = flags & 0x02 != 0
        if flags & 0x04 != 0 { lock = (flags & 0x08 != 0) ? .locked : .unlocked }
        secondsRemaining = Int(b[2]) | (Int(b[3]) << 8)
        lastResult = CommandResult(rawValue: b[4]) ?? .none
        sequence = b[5]
        hazardsOn = flags & 0x10 != 0
        panicOn = flags & 0x20 != 0
        alarmTriggered = flags & 0x40 != 0
        alarmWired = flags & 0x80 != 0
        if b.count >= 10 {
            hazardSecondsRemaining = Int(b[6]) | (Int(b[7]) << 8)
            panicSecondsRemaining = Int(b[8]) | (Int(b[9]) << 8)
        }
    }
}

/// Fuel and tire readings from the car (Vehicle tab).
struct VehicleInfo: Equatable {
    var fuelPercent: Int?
    var fuelAgeMinutes: Int?
    /// Front-left, front-right, rear-left, rear-right, in psi.
    var tiresPSI: [Double]?
    var tiresAgeMinutes: Int?
    /// 12 V battery, from the bridge (resistor divider, or OBD-II while the car is on).
    var batteryVolts: Double?

    /// The car's own outside-air sensor (from OBD-II while the car is on).
    var outsideCelsius: Double?
    /// Cabin temperature from the bridge's under-dash sensor, if fitted.
    var cabinCelsius: Double?

    /// Below this, a remote start may not crank the engine.
    static let lowBatteryVolts = 11.8
    var batteryIsLow: Bool { (batteryVolts ?? 99) < Self.lowBatteryVolts }

    init() {}
    init(fuelPercent: Int?, fuelAgeMinutes: Int?, tiresPSI: [Double]?, tiresAgeMinutes: Int?,
         batteryVolts: Double? = nil, outsideCelsius: Double? = nil, cabinCelsius: Double? = nil) {
        self.batteryVolts = batteryVolts
        self.outsideCelsius = outsideCelsius
        self.cabinCelsius = cabinCelsius
        self.fuelPercent = fuelPercent
        self.fuelAgeMinutes = fuelAgeMinutes
        self.tiresPSI = tiresPSI
        self.tiresAgeMinutes = tiresAgeMinutes
    }

    /// Vehicle packet: [ver=1][flags][fuel %][fuel age min LE16][FL FR RL RR psi*10 LE16][tire age min LE16]
    /// flags: bit0 fuel known, bit1 tires known. 0xFFFF = unknown.
    init?(packet d: Data) {
        let b = [UInt8](d)
        guard b.count >= 15, b[0] == 1 else { return nil }
        func u16(_ i: Int) -> Int { Int(b[i]) | (Int(b[i + 1]) << 8) }
        if b[1] & 0x01 != 0 {
            fuelPercent = min(100, Int(b[2]))
            fuelAgeMinutes = u16(3) == 0xFFFF ? nil : u16(3)
        }
        if b[1] & 0x02 != 0 {
            let raw = [u16(5), u16(7), u16(9), u16(11)]
            if !raw.contains(0xFFFF) { tiresPSI = raw.map { Double($0) / 10 } }
            tiresAgeMinutes = u16(13) == 0xFFFF ? nil : u16(13)
        }
        // Newer bridges add [battery mV LE16] with flag bit2.
        if b.count >= 17, b[1] & 0x04 != 0, u16(15) != 0xFFFF {
            batteryVolts = Double(u16(15)) / 1000
        }
        // ... then [outside °C×10][cabin °C×10], signed, with flags bit3 / bit4.
        if b.count >= 21 {
            if b[1] & 0x08 != 0 { outsideCelsius = Double(Int16(bitPattern: UInt16(u16(17)))) / 10 }
            if b[1] & 0x10 != 0 { cabinCelsius = Double(Int16(bitPattern: UInt16(u16(19)))) / 10 }
        }
    }
}

enum LinkState: Equatable {
    case bluetoothOff
    case unauthorized
    case searching
    case connecting
    case ready
    case demo
    /// Talking to the car through the relay server over cellular.
    case cellular
    /// Cellular is set up but the car hasn't checked in recently.
    case cellularWaiting

    var label: String {
        switch self {
        case .bluetoothOff: return "Bluetooth off"
        case .unauthorized: return "Bluetooth not allowed"
        case .searching: return "Looking for car"
        case .connecting: return "Connecting"
        case .ready: return "Connected"
        case .demo: return "Demo mode"
        case .cellular: return "Connected via cellular"
        case .cellularWaiting: return "Waiting for the car"
        }
    }
    var isUsable: Bool { self == .ready || self == .demo || self == .cellular }
}

enum CarError: LocalizedError {
    case notConnected, noSecret, timeout, badChallenge, rejected(CommandResult), bluetooth(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected to the car."
        case .noSecret: return "Add your bridge key in Settings first."
        case .timeout: return "The car didn't answer in time."
        case .badChallenge: return "Unexpected reply from the bridge."
        case .rejected(let r): return r.errorMessage ?? "Command rejected."
        case .bluetooth(let m): return m
        }
    }
}

/// Anything that can carry commands to the car: the real Bluetooth bridge or the demo.
@MainActor
protocol CarTransport: AnyObject {
    var onLinkChange: ((LinkState) -> Void)? { get set }
    var onStatus: ((CarStatus) -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    var onVehicle: ((VehicleInfo) -> Void)? { get set }
    var onCellular: ((CellularUpdate) -> Void)? { get set }
    var onDiag: ((DiagReport) -> Void)? { get set }
    func start()
    func stop()
    /// Sends a command and returns once the bridge reports a result.
    func send(_ command: CarCommand) async throws
    /// Adds or removes a family key (owner key, Bluetooth only).
    func sendKey(_ op: KeyOperation, slot: UInt8, key: Data?) async throws
}

extension CarTransport {
    func sendKey(_ op: KeyOperation, slot: UInt8, key: Data?) async throws {
        throw CarError.bluetooth("Be next to the car with Bluetooth on to change family access.")
    }
}

/// Check-engine results from the bridge (DIAG characteristic, see EmberBridge.ino):
/// [ver][flags][count][light count][count × 2-byte code]
struct DiagReport: Equatable {
    var haveResults = false
    var lightOn = false
    var moreThanShown = false
    var scanning = false
    var codes: [String] = []
    var checkedAt: Date?

    init() {}

    init?(packet b: Data) {
        let b = [UInt8](b)
        guard b.count >= 4, b[0] == 1 else { return nil }
        haveResults = b[1] & 0x01 != 0
        lightOn = b[1] & 0x02 != 0
        moreThanShown = b[1] & 0x04 != 0
        scanning = b[1] & 0x08 != 0
        let n = min(Int(b[2]), (b.count - 4) / 2)
        codes = (0..<n).map { DiagReport.code(UInt16(b[4 + 2 * $0]) << 8 | UInt16(b[5 + 2 * $0])) }
        checkedAt = haveResults ? Date() : nil
    }

    /// 0x0133 -> "P0133". Top 2 bits: P/C/B/U, then four hex digits.
    static func code(_ raw: UInt16) -> String {
        let letter = ["P", "C", "B", "U"][Int(raw >> 14)]
        return letter + String((raw >> 12) & 0x3) + String(format: "%03X", raw & 0x0FFF)
    }
}

// MARK: - Cellular (LTE) protocol, shared with EmberLTE.h and server/src/index.js

/// What the car last reported over cellular.
struct CellularUpdate: Equatable {
    /// When the relay received the report.
    var checkIn: Date
    var latitude: Double?
    var longitude: Double?
    var speedKmh: Double?
    /// When the GPS fix was taken.
    var fixTime: Date?
}

enum EmberCloud {
    private static func mac(_ label: String, _ parts: [Data], key: SymmetricKey) -> Data {
        var message = Data(label.utf8)
        for p in parts { message.append(p) }
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
    }

    /// carId = first 8 bytes of HMAC(key,"EMBR-ID"); token = first 16 of HMAC(key,"EMBR-API").
    static func ids(key: SymmetricKey) -> (carId: String, token: String) {
        (mac("EMBR-ID", [], key: key).prefix(8).hex, mac("EMBR-API", [], key: key).prefix(16).hex)
    }

    /// [cmd][unix time BE 4][nonce 8][HMAC(key,"EMBR-LTE"||first 13 bytes)[0..16]]
    static func commandPacket(_ command: CarCommand, key: SymmetricKey, now: Date = Date()) -> (hex: String, nonceHex: String) {
        let t = UInt32(now.timeIntervalSince1970)
        var head = Data([command.rawValue, UInt8(t >> 24), UInt8((t >> 16) & 0xFF), UInt8((t >> 8) & 0xFF), UInt8(t & 0xFF)])
        var nonce = Data(count: 8)
        _ = nonce.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
        head.append(nonce)
        let packet = head + mac("EMBR-LTE", [head], key: key).prefix(16)
        return (packet.hex, nonce.hex)
    }

    /// The car signs every report: X-Ember-Sig = HMAC(key,"EMBR-RPT"||body)[0..16].
    static func reportIsGenuine(_ body: String, sigHex: String, key: SymmetricKey) -> Bool {
        mac("EMBR-RPT", [Data(body.utf8)], key: key).prefix(16).hex == sigHex.lowercased()
    }
}

/// The car's report, as JSON (see buildReport in EmberLTE.h).
struct CloudReport: Decodable {
    struct Ack: Decodable { let id: String; let r: UInt8 }
    let v: Int
    let t: UInt32
    let st: String
    let fuel: Int?
    let lat: Double?
    let lon: Double?
    let spd: Double?
    let fix: UInt32?
    let ack: [Ack]?
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
    init?(hexString: String) {
        let chars = Array(hexString.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let b = UInt8(String(decoding: chars[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(b)
            i += 2
        }
        self.init(bytes)
    }
}
