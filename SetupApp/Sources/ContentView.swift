import SwiftUI

let accent = Color(red: 0x1E/255, green: 0xD7/255, blue: 0x60/255)
let bg = Color(red: 0.07, green: 0.07, blue: 0.075)
let cardBG = Color(red: 0.115, green: 0.12, blue: 0.125)

enum StepState { case done, active, later }

struct StepCard<Content: View>: View {
    let number: Int
    let title: String
    let state: StepState
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                marker.frame(width: 18)
                Text("\(number). \(title)").font(.headline)
                Spacer()
            }
            if state != .later || number == 5 { content.padding(.leading, 26) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(cardBG))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(state == .active ? accent : Color.white.opacity(0.07), lineWidth: state == .active ? 1.5 : 1))
        .opacity(state == .later ? 0.5 : 1)
    }

    @ViewBuilder var marker: some View {
        switch state {
        case .done: Image(systemName: "checkmark").foregroundColor(accent).fontWeight(.bold)
        case .active: Image(systemName: "play.fill").foregroundColor(accent).font(.system(size: 11))
        case .later: Color.clear
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: SetupModel

    func state(_ n: Int) -> StepState {
        n < model.activeStep ? .done : (n == model.activeStep ? .active : .later)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("BitChord Setup").font(.system(size: 26, weight: .bold))
                Text("Puts BitChord on your iPhone and lets it keep itself signed and updated. Follow the steps in order.")
                    .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 4)

                StepCard(number: 1, title: "Nothing to install on a Mac", state: .done) {
                    Text("Everything BitChord needs is already inside this app.").foregroundColor(.secondary)
                }
                StepCard(number: 2, title: "Connect your iPhone", state: state(2)) { deviceStep }
                StepCard(number: 3, title: "Sign in with your Apple ID", state: state(3)) { signinStep }
                StepCard(number: 4, title: "Install BitChord", state: state(4)) { installStep }
                StepCard(number: 5, title: "Finish on your iPhone", state: state(5)) { finishStep }
            }
            .padding(22)
        }
        .background(bg)
        .sheet(isPresented: Binding(get: { model.twoFactorMethod != nil }, set: { _ in })) { twoFactorSheet }
        .sheet(isPresented: Binding(get: { model.certs != nil }, set: { _ in })) { certSheet }
    }

    // MARK: step 2
    var deviceStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Plug your iPhone into this computer with a cable and unlock it. If the iPhone asks \"Trust This Computer?\", tap Trust and enter your passcode.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Not showing up? Unplug it, plug it back in, and keep it unlocked.")
                .font(.caption).foregroundColor(.secondary)
            if model.devices.count > 1 {
                Picker("iPhone", selection: Binding(get: { model.device?.udid ?? "" }, set: { model.selectedUDID = $0 })) {
                    ForEach(model.devices) { d in
                        Text("\(d.name) · iOS \(d.ios)\(d.connection == "wifi" ? " · Wi-Fi" : "")").tag(d.udid)
                    }
                }.disabled(model.phase == .installing)
            }
            if let d = model.device {
                Label("\(d.name) · iOS \(d.ios)", systemImage: "iphone")
                    .foregroundColor(d.paired ? accent : .orange)
                if !d.paired {
                    Label("Tap Trust on the iPhone, then enter your passcode. Install BitChord will ask for it.",
                          systemImage: "hand.tap.fill").font(.caption).foregroundColor(.orange)
                }
                if !d.developerMode {
                    Label("Developer Mode is off. You'll turn it on in step 5, after the install.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundColor(.orange)
                }
            } else {
                Label("No iPhone found yet…", systemImage: "iphone.slash").foregroundColor(.secondary)
            }
        }
    }

    // MARK: step 3
    var signinStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Any Apple ID works, a free one too. It's used to sign BitChord for your iPhone.")
                .fixedSize(horizontal: false, vertical: true)
            TextField("Email", text: $model.email).textFieldStyle(.roundedBorder).textContentType(.username)
            SecureField(model.rememberedID != nil && model.rememberedID == model.email ? "Password (saved)" : "Password",
                        text: $model.password).textFieldStyle(.roundedBorder)
            Toggle("Remember my Apple ID on this computer", isOn: $model.remember)
            Text("Your password is sent only to Apple. Apple may ask for a code from your other devices.")
                .font(.caption).foregroundColor(.secondary)
            if model.rememberedID != nil {
                Button("Forget saved Apple ID") { model.forgetAppleID() }.buttonStyle(.link)
            }
        }
        .disabled(model.phase == .installing)
    }

    // MARK: step 4
    var installStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { model.install() } label: {
                    Text("Install BitChord").fontWeight(.semibold).padding(.horizontal, 10)
                }
                .buttonStyle(.borderedProminent).tint(accent).controlSize(.large)
                .disabled(!model.canInstall)
                if model.phase == .installing {
                    Button("Cancel") { model.cancelInstall() }
                }
            }
            if let h = model.installBlockedHint { Text(h).font(.caption).foregroundColor(.secondary) }
            if model.phase == .installing {
                ProgressView(value: model.fraction).tint(accent)
                Text(model.message).font(.caption).foregroundColor(.secondary)
            }
            if let e = model.errorText {
                Label(e, systemImage: "exclamationmark.circle.fill").foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Text(model.ipaURL.map { "App: \($0.lastPathComponent)" } ?? "No BitChord.ipa found")
                    .font(.caption).foregroundColor(.secondary)
                if SetupModel.allowCustomIPA {
                    Button("Choose IPA… (debug)") { model.chooseIPA() }.buttonStyle(.link).font(.caption)
                }
                Spacer()
                Button("Refresh over USB") { model.install(refreshOnly: true) }
                    .buttonStyle(.link).font(.caption)
                    .disabled(!model.canInstall || !model.signinReady)
            }
            if let n = model.refreshNote { Text(n).font(.caption).foregroundColor(accent) }
        }
    }

    // MARK: step 5
    var finishStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            item("a.", "On your iPhone: Settings → General → VPN & Device Management → tap your Apple ID → Trust.")
            item("b.", "Settings → Privacy & Security → Developer Mode → On (the iPhone restarts).")
            item("c.", "Get WireGuard from the App Store (free). Open BitChord, tap Add BitChord to WireGuard, pick WireGuard, then switch the BitChord tunnel on. Already have LocalDevVPN? Just switch it on instead.")
            item("d.", "Open BitChord.")
            Text("Done. Keep WireGuard (or LocalDevVPN) on and BitChord keeps itself signed and up to date. You won't need this computer again.")
                .fontWeight(.semibold).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
    }
    func item(_ k: String, _ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(k).foregroundColor(accent).fontWeight(.semibold)
            Text(t).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: sheets
    var twoFactorSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enter your Apple ID code").font(.headline)
            Text(model.twoFactorMethod == "sms" ? "Apple sent a 6-digit code by text message."
                 : "Apple sent a 6-digit code to your other devices.").foregroundColor(.secondary)
            if let e = model.twoFactorError {
                Label(e, systemImage: "exclamationmark.circle.fill").foregroundColor(.red).font(.caption)
            }
            TextField("123456", text: $model.twoFactorCode).textFieldStyle(.roundedBorder)
                .onSubmit { model.submitTwoFactor() }
            HStack {
                Button("Send to my devices") { model.twoFactorAction(["send_to_devices": true]) }
                ForEach(model.twoFactorNumbers) { n in
                    Button("Text \(n.number)") { model.twoFactorAction(["sms": n.id]) }
                }
                Button("Resend") { model.twoFactorAction(["resend": true]) }
            }.buttonStyle(.link).font(.caption)
            HStack {
                Button("Cancel") { model.cancelInstall() }
                Spacer()
                Button("Continue") { model.submitTwoFactor() }
                    .buttonStyle(.borderedProminent).tint(accent)
                    .disabled(model.twoFactorCode.trimmingCharacters(in: .whitespaces).count < 6)
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 360)
    }

    var certSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Too many signing certificates").font(.headline)
            Text("Apple allows only a couple of development certificates per Apple ID. Revoke one to continue. Apps signed with a revoked certificate stop opening until re-signed.")
                .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(model.certs ?? []) { c in
                HStack {
                    VStack(alignment: .leading) {
                        Text(c.name); Text("\(c.created) · \(c.serial)").font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Revoke and continue") { model.revoke(c) }
                }
                .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(cardBG))
            }
            HStack { Spacer(); Button("Cancel") { model.cancelInstall() } }
        }.padding(20).frame(width: 460)
    }
}
