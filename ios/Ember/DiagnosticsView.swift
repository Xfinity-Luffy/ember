import SwiftUI

// MARK: - What a code means, in plain words

struct CodeInfo {
    enum Level { case low, medium, high }
    let title: String
    let advice: String
    let level: Level
}

enum TroubleCodes {
    private static let evap = "Usually not urgent. First check that the gas cap is on tight (it should click)."
    private static let o2 = "Not urgent, but fuel economy can drop. Have it checked at your next service."
    private static let misfire = "Get it checked soon. If the check-engine light is flashing, drive gently: misfires can damage the catalytic converter."
    private static let trans = "Have the transmission checked soon, especially if shifting feels rough."
    private static let network = "Modules in the car aren't talking to each other. Often a weak battery or loose connector; have it checked."

    /// Common standard codes. Anything else gets a general description from its number.
    private static let known: [String: CodeInfo] = [
        "P0011": .init(title: "Camshaft timing too far advanced", advice: "Often low or old oil. Check the oil level and have it looked at.", level: .medium),
        "P0016": .init(title: "Crankshaft and camshaft out of step", advice: "Can point to timing chain wear. Have it checked soon.", level: .medium),
        "P0087": .init(title: "Fuel pressure too low", advice: "The engine may stall or hesitate. Have it checked soon.", level: .high),
        "P0101": .init(title: "Airflow sensor reading out of range", advice: "Often a dirty airflow sensor or air filter. Not urgent.", level: .low),
        "P0102": .init(title: "Airflow sensor signal low", advice: "Check the sensor's plug and the air filter.", level: .low),
        "P0113": .init(title: "Intake air temperature sensor signal high", advice: "Usually the sensor or its plug. Not urgent.", level: .low),
        "P0117": .init(title: "Coolant temperature sensor signal low", advice: "Watch the temperature gauge. Have the sensor checked.", level: .medium),
        "P0118": .init(title: "Coolant temperature sensor signal high", advice: "Watch the temperature gauge. Have the sensor checked.", level: .medium),
        "P0121": .init(title: "Throttle sensor reading doesn't make sense", advice: "The car may hesitate. Have it checked soon.", level: .medium),
        "P0125": .init(title: "Engine slow to warm up", advice: "Often a thermostat stuck open. Not urgent, but the heater may be weak.", level: .low),
        "P0128": .init(title: "Engine running cooler than it should", advice: "Usually a thermostat stuck open. Not urgent, but the heater may be weak and fuel economy drops.", level: .low),
        "P0171": .init(title: "Engine running lean (too much air)", advice: "Often a vacuum leak or dirty airflow sensor. Have it checked at your next service.", level: .medium),
        "P0172": .init(title: "Engine running rich (too much fuel)", advice: "Can hurt fuel economy. Have it checked at your next service.", level: .medium),
        "P0174": .init(title: "Engine running lean, bank 2", advice: "Often a vacuum leak. Have it checked at your next service.", level: .medium),
        "P0175": .init(title: "Engine running rich, bank 2", advice: "Can hurt fuel economy. Have it checked at your next service.", level: .medium),
        "P0217": .init(title: "Engine overheating", advice: "Stop driving as soon as it's safe and let the engine cool. Check the coolant when it's cold.", level: .high),
        "P0300": .init(title: "Engine misfiring (several cylinders)", advice: misfire, level: .high),
        "P0301": .init(title: "Cylinder 1 misfiring", advice: misfire, level: .high),
        "P0302": .init(title: "Cylinder 2 misfiring", advice: misfire, level: .high),
        "P0303": .init(title: "Cylinder 3 misfiring", advice: misfire, level: .high),
        "P0304": .init(title: "Cylinder 4 misfiring", advice: misfire, level: .high),
        "P0305": .init(title: "Cylinder 5 misfiring", advice: misfire, level: .high),
        "P0306": .init(title: "Cylinder 6 misfiring", advice: misfire, level: .high),
        "P0325": .init(title: "Knock sensor problem", advice: "The engine may feel a little weaker. Have it checked.", level: .medium),
        "P0335": .init(title: "Crankshaft position sensor problem", advice: "The engine may stall or not start. Have it checked soon.", level: .high),
        "P0340": .init(title: "Camshaft position sensor problem", advice: "The engine may run rough or be hard to start. Have it checked soon.", level: .medium),
        "P0401": .init(title: "Exhaust gas recirculation flow too low", advice: "Not urgent. Have it checked at your next service.", level: .low),
        "P0420": .init(title: "Catalytic converter not working as well as it should", advice: "Not an emergency, but it can fail an emissions test. Have it checked.", level: .medium),
        "P0430": .init(title: "Catalytic converter (bank 2) not working as well as it should", advice: "Not an emergency, but it can fail an emissions test.", level: .medium),
        "P0440": .init(title: "Fuel vapor system problem", advice: evap, level: .low),
        "P0441": .init(title: "Fuel vapor purge flow incorrect", advice: evap, level: .low),
        "P0442": .init(title: "Small leak in the fuel vapor system", advice: evap, level: .low),
        "P0446": .init(title: "Fuel vapor vent problem", advice: evap, level: .low),
        "P0455": .init(title: "Large leak in the fuel vapor system", advice: "Most often a loose or missing gas cap. Tighten it; the light can take a few drives to go out.", level: .low),
        "P0456": .init(title: "Very small leak in the fuel vapor system", advice: evap, level: .low),
        "P0457": .init(title: "Gas cap loose or missing", advice: "Tighten the gas cap until it clicks. The light can take a few drives to go out.", level: .low),
        "P0496": .init(title: "Fuel vapor purge flow too high", advice: "Can make the car hard to start right after filling up. Have it checked.", level: .low),
        "P0500": .init(title: "Vehicle speed sensor problem", advice: "The speedometer or shifting may act up. Have it checked.", level: .medium),
        "P0506": .init(title: "Idle speed lower than expected", advice: "Often a dirty throttle body. Not urgent.", level: .low),
        "P0507": .init(title: "Idle speed higher than expected", advice: "Often a vacuum leak or dirty throttle body. Not urgent.", level: .low),
        "P0562": .init(title: "Car's electrical voltage low", advice: "Check the battery and alternator soon, before the car won't start.", level: .medium),
        "P0563": .init(title: "Car's electrical voltage high", advice: "Can point to the alternator. Have it checked soon.", level: .medium),
        "P0571": .init(title: "Brake light switch problem", advice: "Check that the brake lights work. Cruise control may not work.", level: .medium),
        "P0600": .init(title: "Engine computer communication problem", advice: network, level: .medium),
        "P0606": .init(title: "Engine computer internal fault", advice: "Have it checked by a shop or dealer.", level: .medium),
        "P0700": .init(title: "Transmission computer reported a problem", advice: "There's usually a second transmission code too. " + trans, level: .medium),
        "P0715": .init(title: "Transmission input speed sensor problem", advice: trans, level: .medium),
        "P0720": .init(title: "Transmission output speed sensor problem", advice: trans, level: .medium),
        "P0730": .init(title: "Transmission gear ratio incorrect", advice: trans, level: .high),
        "P0740": .init(title: "Torque converter clutch problem", advice: trans, level: .medium),
        "P0841": .init(title: "Transmission fluid pressure sensor problem", advice: trans, level: .medium),
        "P2096": .init(title: "Engine running slightly lean after the catalytic converter", advice: "Not urgent. Have it checked at your next service.", level: .low),
        "P2097": .init(title: "Engine running slightly rich after the catalytic converter", advice: "Not urgent. Have it checked at your next service.", level: .low),
        "P2187": .init(title: "Engine running lean at idle", advice: "Often a vacuum leak. Have it checked at your next service.", level: .medium),
        "P2188": .init(title: "Engine running rich at idle", advice: "Have it checked at your next service.", level: .medium),
        "U0073": .init(title: "Car's data network not working", advice: network, level: .medium),
        "U0100": .init(title: "Lost contact with the engine computer", advice: network, level: .medium),
        "U0101": .init(title: "Lost contact with the transmission computer", advice: network, level: .medium),
        "U0121": .init(title: "Lost contact with the anti-lock brake module", advice: network, level: .medium),
    ]

    static func info(_ code: String) -> CodeInfo {
        if let k = known[code] { return k }
        let c = Array(code)
        guard c.count == 5 else { return .init(title: "Unknown code", advice: "Look it up online or ask a shop.", level: .medium) }
        if c[0] == "P", c[1] == "0", ("0"..."4").contains(String(c[2])), let n = Int(String(c[2...4])),
           (130...167).contains(n) {
            return .init(title: "Oxygen sensor problem", advice: o2, level: .low)
        }
        if c[1] != "0" {
            return .init(title: "Manufacturer-specific code",
                         advice: "Its meaning depends on the carmaker. A dealer, or looking up the code with your car's make, will explain it.",
                         level: .medium)
        }
        let area: String
        switch (c[0], c[2]) {
        case ("P", "0"), ("P", "1"), ("P", "2"): area = "Fuel and air mixture"
        case ("P", "3"): area = "Ignition or misfire"
        case ("P", "4"): area = "Emissions equipment"
        case ("P", "5"): area = "Speed, idle or cruise control"
        case ("P", "6"): area = "Engine computer"
        case ("P", "7"), ("P", "8"), ("P", "9"): area = "Transmission"
        case ("P", "A"): area = "Hybrid system"
        case ("B", _): area = "Body (airbags, seats, lights)"
        case ("C", _): area = "Chassis (brakes, steering, suspension)"
        case ("U", _): area = "Communication between the car's computers"
        default: area = "Engine or transmission"
        }
        return .init(title: area + " problem", advice: "Look the code up online or ask a shop what it means for your car.", level: .medium)
    }

    static func color(_ level: CodeInfo.Level) -> Color {
        switch level {
        case .low: return Palette.cool
        case .medium: return .orange
        case .high: return .red
        }
    }

    static func lookUpURL(_ code: String, make: String) -> URL? {
        let q = ([make, code, "code meaning"].filter { !$0.isEmpty }).joined(separator: " ")
        var parts = URLComponents(string: "https://duckduckgo.com/")
        parts?.queryItems = [URLQueryItem(name: "q", value: q)]
        return parts?.url
    }
}

// MARK: - Vehicle tab card

struct DiagnosticsCard: View {
    @EnvironmentObject private var car: CarController
    @State private var confirmClear = false
    @State private var expanded: String?

    private var d: DiagReport { car.diag }
    private var isOwner: Bool { !car.selectedVehicle.isFamilyKey }

    private var headline: (String, Color, String) {
        if d.scanning { return ("Checking…", .secondary, "Asking the car's computers. This takes a couple of seconds.") }
        if !d.haveResults {
            return ("Not checked yet", .secondary, "Turn the car on (engine or just the ignition), then tap Check now. Needs the fuel reader and Bluetooth.")
        }
        if d.codes.isEmpty { return ("All clear", Palette.good, "No stored trouble codes.") }
        let worst = d.codes.map { TroubleCodes.info($0).level }
        let tint: Color = worst.contains(.high) ? .red : worst.contains(.medium) ? .orange : Palette.cool
        return ("\(d.codes.count) code\(d.codes.count == 1 ? "" : "s") found", tint,
                d.lightOn ? "The check-engine light is on." : "Stored codes, but the light is off right now.")
    }

    var body: some View {
        let (title, tint, note) = headline
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                ZStack {
                    Circle().fill(tint.opacity(0.15))
                    if d.scanning { ProgressView() } else {
                        Image(systemName: d.codes.isEmpty ? "engine.combustion" : "engine.combustion.fill")
                            .font(.system(size: 22, weight: .semibold)).foregroundStyle(tint)
                    }
                }
                .frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Check engine").font(.headline)
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                    if let at = d.checkedAt, !d.scanning {
                        Text("Checked \(at, style: .relative) ago").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 0)
            }

            if !d.codes.isEmpty {
                VStack(spacing: 8) {
                    ForEach(d.codes, id: \.self) { code in codeRow(code) }
                    if d.moreThanShown {
                        Text("The car has more codes than Ember can show at once. Clear these after repairs to see the rest.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 10) {
                Button { car.scanCodes() } label: {
                    Label(d.haveResults ? "Check again" : "Check now", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .glass(Capsule(), tint: Palette.accent.opacity(0.35), interactive: true)
                .disabled(d.scanning || car.pending != nil || !car.link.isUsable)

                if isOwner, !d.codes.isEmpty {
                    Button { confirmClear = true } label: {
                        Label("Clear codes", systemImage: "xmark.circle")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .glass(Capsule(), tint: nil, interactive: true)
                    .disabled(car.pending != nil || !car.link.isUsable)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(24)
        .confirmationDialog("Clear the check-engine codes?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear codes", role: .destructive) { car.clearCodes() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only do this after the problem is fixed. The light comes back if it isn't. Clearing also resets the car's emissions self-checks, so don't clear right before an inspection.")
        }
    }

    private func codeRow(_ code: String) -> some View {
        let info = TroubleCodes.info(code)
        let open = expanded == code
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded = open ? nil : code }
            } label: {
                HStack(spacing: 12) {
                    Text(code)
                        .font(.system(.subheadline, design: .monospaced).weight(.bold))
                        .foregroundStyle(TroubleCodes.color(info.level))
                        .frame(width: 64, alignment: .leading)
                    Text(info.title).font(.subheadline).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(info.advice).font(.footnote).foregroundStyle(.secondary)
                if let url = TroubleCodes.lookUpURL(code, make: car.selectedVehicle.make) {
                    Link(destination: url) {
                        Label("Look up \(code) online", systemImage: "safari").font(.footnote.weight(.semibold))
                    }
                }
            }
        }
        .padding(12)
        .background(TroubleCodes.color(info.level).opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
