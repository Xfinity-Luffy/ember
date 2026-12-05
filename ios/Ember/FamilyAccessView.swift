import SwiftUI
import CoreImage.CIFilterBuiltins

// MARK: - Settings section

struct FamilySettingsSection: View {
    @EnvironmentObject private var car: CarController
    @State private var showFamily = false

    var body: some View {
        let v = car.selectedVehicle
        if v.isFamilyKey {
            SettingsSection("Family key",
                            footer: "You're using your own key for \(v.name), shared by its owner. It works over Bluetooth, and the owner can turn it off at any time.") {
                HStack(spacing: 14) {
                    RowIcon("person.2.fill", Palette.cool)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Shared with you").font(.body.weight(.medium))
                        if let p = v.bridgePasskey {
                            Text("Pairing passkey: \(p)").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
            }
        } else {
            SettingsSection("Family access",
                            footer: "Give someone their own key for \(v.name). You can turn any key off later without changing yours.") {
                Button { showFamily = true } label: {
                    HStack(spacing: 14) {
                        RowIcon("person.2.fill", Palette.cool)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Family access").font(.body.weight(.medium))
                            Text(v.family.isEmpty ? "Not shared with anyone"
                                                  : v.family.map(\.name).joined(separator: ", "))
                                .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .sheet(isPresented: $showFamily) { FamilyAccessView().environmentObject(car) }
        }
    }
}

// MARK: - Owner's list

struct FamilyAccessView: View {
    @EnvironmentObject private var car: CarController
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false
    @State private var name = ""
    @State private var passkey = ""
    @State private var problem: String?
    @State private var invite: FamilyInvite?
    @State private var removing: FamilyMember?

    private var members: [FamilyMember] { car.selectedVehicle.family }

    var body: some View {
        NavigationStack {
            ZStack {
                EmberBackground(running: false)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Each person gets their own key on their own iPhone. They can lock, unlock, start and open the trunk. They can't share access or clear check-engine codes. Up to 4 people.")
                            .font(.footnote).foregroundStyle(.secondary)

                        if !members.isEmpty {
                            VStack(spacing: 0) {
                                ForEach(members) { m in
                                    HStack(spacing: 14) {
                                        RowIcon("person.fill", Palette.cool)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(m.name).font(.body.weight(.medium))
                                            Text("Added \(m.added.formatted(date: .abbreviated, time: .omitted))")
                                                .font(.footnote).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("Remove", role: .destructive) { removing = m }
                                            .font(.subheadline.weight(.semibold))
                                            .disabled(car.familyBusy)
                                    }
                                    .padding(.vertical, 10)
                                    if m.id != members.last?.id { Divider().overlay(Palette.stroke) }
                                }
                            }
                            .padding(.horizontal, 16).padding(.vertical, 6)
                            .glassCard(20)
                        }

                        if adding { addForm } else if members.count < 4 {
                            Button { adding = true; passkey = car.selectedVehicle.bridgePasskey ?? "" } label: {
                                Label("Share with someone", systemImage: "person.badge.plus")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 48)
                            }
                            .buttonStyle(.plain)
                            .glass(Capsule(), tint: Palette.accent.opacity(0.4), interactive: true)
                        } else {
                            Text("All 4 family keys are in use. Remove one to share with someone else.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }

                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                        if !car.link.isUsable || car.link == .cellular {
                            Label("Adding or removing someone needs Bluetooth, next to the car.", systemImage: "dot.radiowaves.left.and.right")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Family access")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $invite) { InviteView(invite: $0) }
            .confirmationDialog("Turn off \(removing?.name ?? "")'s key?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible) {
                Button("Turn off key", role: .destructive) {
                    guard let m = removing else { return }
                    Task {
                        problem = await car.removeFamilyMember(m)
                        if problem == nil { car.notify("\(m.name) can no longer use \(car.carName)", kind: .success) }
                    }
                }
            } message: {
                Text("Their phone stops working with this car right away.")
            }
        }
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Who is it for?").font(.headline)
            TextField("Name, e.g. Mom", text: $name)
                .padding(12)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            Text("Bridge passkey (optional)").font(.subheadline.weight(.semibold))
            TextField("6 digits from config.h", text: $passkey)
                .keyboardType(.numberPad)
                .font(.body.monospacedDigit())
                .padding(12)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            Text("Their iPhone asks for it the first time it pairs with the car. Including it saves you telling them.")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Cancel") { adding = false; problem = nil }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .glass(Capsule(), tint: nil, interactive: true)
                Button {
                    problem = nil
                    Task {
                        switch await car.addFamilyMember(name: name.trimmingCharacters(in: .whitespaces), passkey: passkey) {
                        case .success(let inv):
                            Haptics.success()
                            adding = false
                            name = ""
                            invite = inv
                        case .failure(.message(let m)):
                            problem = m
                        }
                    }
                } label: {
                    Group {
                        if car.familyBusy { ProgressView() } else { Text("Make key").fontWeight(.semibold) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.plain)
                .glass(Capsule(), tint: Palette.accent.opacity(0.45), interactive: true)
                .disabled(car.familyBusy || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .glassCard(20)
    }
}

extension FamilyInvite: Identifiable {
    var id: String { keyHex }
}

// MARK: - The invite to hand over

struct InviteView: View {
    let invite: FamilyInvite
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Text("On their iPhone: install Ember, tap **I have an invite** (or Add vehicle, then Scan QR code), and scan this.")
                        .font(.subheadline).multilineTextAlignment(.center)
                    if let img = QRCode.image(invite.text) {
                        Image(uiImage: img)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 260)
                            .padding(14)
                            .background(.white, in: RoundedRectangle(cornerRadius: 20))
                    }
                    ShareLink(item: invite.text,
                              subject: Text("Ember key for \(invite.carName)"),
                              message: Text("Your key for \(invite.carName). In Ember, tap I have an invite and paste this.")) {
                        Label("Send as a message instead", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                    }
                    Label("This works like a car key. Only share it with the person it's for. Their key is not saved on your phone, so this is the only time it's shown; you can always make a new one.",
                          systemImage: "lock.shield")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(24)
            }
            .navigationTitle("Their key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

enum QRCode {
    static func image(_ text: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Receiving an invite

/// "I have an invite": scan the owner's QR code, or paste the message they sent.
struct ReceiveInviteView: View {
    @EnvironmentObject private var car: CarController
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var scanning = false
    @State private var pasting = false
    @State private var problem: String?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        NavigationStack {
            ZStack {
                EmberBackground(running: false)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: "person.2.fill").font(.system(size: 30)).foregroundStyle(Palette.cool)
                            Text("Add a car someone shared with you").font(.title3.weight(.bold))
                            Text("The car's owner makes the invite in Ember: Settings, Family access, Share with someone. Use either option below.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }

                        option(symbol: "qrcode.viewfinder", title: "Scan the QR code",
                               detail: "Point your camera at the code on the owner's phone.") {
                            problem = nil
                            scanning = true
                        }

                        option(symbol: "doc.on.clipboard", title: "Paste the invite message",
                               detail: "If they sent it as a text or email, copy it and paste it here.") {
                            problem = nil
                            withAnimation(.easeInOut(duration: 0.2)) { pasting = true }
                            fieldFocused = true
                        }

                        if pasting {
                            VStack(alignment: .leading, spacing: 10) {
                                TextField("EMBER-FAMILY:…", text: $text, axis: .vertical)
                                    .font(.system(.footnote, design: .monospaced))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .lineLimit(3...6)
                                    .focused($fieldFocused)
                                    .padding(12)
                                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                                HStack(spacing: 10) {
                                    PasteButton(payloadType: String.self) { strings in
                                        if let first = strings.first { text = first }
                                    }
                                    .buttonBorderShape(.capsule)
                                    .labelStyle(.titleAndIcon)
                                    Spacer()
                                    Button { use(text) } label: {
                                        Text("Add car").fontWeight(.semibold).padding(.horizontal, 22).frame(minHeight: 44)
                                    }
                                    .buttonStyle(.plain)
                                    .glass(Capsule(), tint: Palette.accent.opacity(0.45), interactive: true)
                                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                            .padding(16)
                            .glassCard(20)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote).foregroundStyle(.orange)
                        }

                        Label("After adding, go to the car. The first time, your iPhone asks for the bridge's 6-digit passkey; the owner can tell you, or it shows in Settings if they included it.",
                              systemImage: "dot.radiowaves.left.and.right")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(20)
                }
            }
            .navigationTitle("I have an invite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .sheet(isPresented: $scanning) {
                KeyScannerSheet(onKey: { _ in problem = "That's an owner key, not a family invite. Add it under Add a vehicle instead." },
                                onInvite: { use($0.text) })
            }
        }
    }

    private func option(symbol: String, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ZStack {
                    Circle().fill(Palette.accent.opacity(0.18))
                    Image(systemName: symbol).font(.system(size: 22, weight: .semibold)).foregroundStyle(Palette.accent)
                }
                .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(16)
            .glassCard(22, interactive: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func use(_ raw: String) {
        // A pasted message may have words around the code.
        let token = raw.split(whereSeparator: { $0.isWhitespace }).first { $0.uppercased().hasPrefix(FamilyInvite.prefix) }
        guard let token, let invite = FamilyInvite(text: String(token)) else {
            problem = "That doesn't look like an Ember invite. Ask the owner to send it again, or scan their QR code instead."
            return
        }
        if let error = car.addFamilyVehicle(invite) { problem = error } else { dismiss() }
    }
}
