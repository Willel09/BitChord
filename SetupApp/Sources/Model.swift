import Foundation
import SwiftUI
import AppKit

enum Phase { case idle, installing, done }

final class SetupModel: ObservableObject {
    let backend: SetupBackend
    @Published var devices: [DeviceInfo] = []
    @Published var selectedUDID: String?
    @Published var twoFactorNumbers: [PhoneNumber] = []
    @Published var twoFactorError: String?
    var device: DeviceInfo? { devices.first { $0.udid == selectedUDID } ?? devices.first }
    @Published var email = ""
    @Published var password = ""
    @Published var remember = true
    @Published var rememberedID: String?
    @Published var ipaURL: URL?
    @Published var phase: Phase = .idle
    @Published var fraction = 0.0
    @Published var message = ""
    @Published var errorText: String?
    @Published var twoFactorMethod: String?
    @Published var twoFactorCode = ""
    @Published var certs: [CertInfo]?
    @Published var refreshNote: String?

    private var session: SetupSession?
    private var pollSession: SetupSession?
    private var timer: Timer?

    init(backend: SetupBackend) {
        self.backend = backend
        ipaURL = Self.findIPA()
        pollDevices()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.pollDevices() }
    }

    // MARK: derived state
    var deviceReady: Bool { device != nil }
    var signinReady: Bool {
        !email.trimmingCharacters(in: .whitespaces).isEmpty && (!password.isEmpty || (rememberedID != nil && rememberedID == email.trimmingCharacters(in: .whitespaces)))
    }
    var canInstall: Bool { deviceReady && signinReady && ipaURL != nil && phase != .installing }
    /// 1-based active step.
    var activeStep: Int {
        if phase == .done { return 5 }
        if !deviceReady { return 2 }
        if !signinReady { return 3 }
        return 4
    }
    var installBlockedHint: String? {
        if phase == .installing { return nil }
        if !deviceReady || !signinReady { return "Finish steps 1 to 3 first." }
        if ipaURL == nil { return Self.allowCustomIPA ? "BitChord.ipa wasn't found. Choose it below." : "This copy of the setup app has no BitChord.ipa. Download it again." }
        return nil
    }

    // MARK: IPA discovery
    static func bundledSHA256() -> String? {
        guard let u = Bundle.main.resourceURL?.appendingPathComponent("BitChord.ipa.sha256"),
              let t = try? String(contentsOf: u, encoding: .utf8) else { return nil }
        return t.split(whereSeparator: { $0.isWhitespace }).first.map(String.init)
    }
    var ipaIsBundled: Bool { ipaURL == Bundle.main.resourceURL?.appendingPathComponent("BitChord.ipa") }
    var ipaSHA256: String? { ipaIsBundled ? Self.bundledSHA256() : nil }
    #if DEBUG
    static let allowCustomIPA = true
    #else
    static let allowCustomIPA = false
    #endif

    static func findIPA() -> URL? {
        let fm = FileManager.default
        if let b = Bundle.main.resourceURL?.appendingPathComponent("BitChord.ipa"), fm.fileExists(atPath: b.path) { return b }
        // Release builds only ever use the bundled, hash-pinned IPA.
        guard allowCustomIPA else { return nil }
        var starts = [Bundle.main.bundleURL, URL(fileURLWithPath: fm.currentDirectoryPath)]
        if let r = ProcessInfo.processInfo.environment["BITCHORD_REPO"] { starts.append(URL(fileURLWithPath: r)) }
        for start in starts {
            var dir = start
            for _ in 0..<8 {
                let rel = dir.appendingPathComponent("build/release")
                if let items = try? fm.contentsOfDirectory(at: rel, includingPropertiesForKeys: [.contentModificationDateKey]) {
                    let ipas = items.filter { $0.pathExtension == "ipa" }.sorted {
                        let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                        let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                        return a > b
                    }
                    if let f = ipas.first { return f }
                }
                dir = dir.deletingLastPathComponent()
            }
        }
        return nil
    }

    func chooseIPA() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.init(filenameExtension: "ipa")!]
        p.canChooseDirectories = false
        if p.runModal() == .OK { ipaURL = p.url }
    }

    // MARK: device polling
    func pollDevices() {
        guard phase != .installing, pollSession == nil else { return }
        var found: [DeviceInfo] = []
        pollSession = backend.start(args: ["devices"], onEvent: { [weak self] e in
            switch e {
            case .device(let d): if !found.contains(where: { $0.udid == d.udid }) { found.append(d) }
            case .chooseDevice(let ds): found = ds
            case .savedAccount(let a): self?.setSaved(a)
            default: break
            }
        }, onExit: { [weak self] _ in
            guard let self else { return }
            self.devices = found.sorted { ($0.connection == "usb" ? 0 : 1) < ($1.connection == "usb" ? 0 : 1) }
            if self.selectedUDID == nil || !found.contains(where: { $0.udid == self.selectedUDID }) {
                self.selectedUDID = self.devices.first?.udid
            }
            self.pollSession = nil
        })
    }

    // MARK: install
    func install(refreshOnly: Bool = false) {
        guard let ipa = ipaURL, let dev = device, phase != .installing else { return }
        if !Self.allowCustomIPA && ipaSHA256 == nil {
            errorText = "This copy of the setup app is damaged (missing BitChord.ipa.sha256). Download it again."
            return
        }
        errorText = nil; refreshNote = nil; fraction = 0; message = "Starting…"
        phase = .installing
        var args = [refreshOnly ? "refresh-usb" : "install", "--ipa", ipa.path, "--udid", dev.udid]
        if let h = ipaSHA256 { args += ["--ipa-sha256", h] }
        var finished = false
        session = backend.start(args: args, onEvent: { [weak self] e in
            guard let self else { return }
            switch e {
            case .step(_, let state, let msg):
                if !msg.isEmpty { self.message = msg }
                _ = state
            case .device(let d): if !self.devices.contains(where: { $0.udid == d.udid }) { self.devices.append(d) }
            case .needCredentials:
                self.session?.send(["apple_id": self.email, "password": self.password, "remember": self.remember])
            case .needTwoFactor(let m, let nums, let err):
                self.twoFactorCode = ""; self.twoFactorNumbers = nums; self.twoFactorError = err; self.twoFactorMethod = m
            case .savedAccount(let a): self.setSaved(a)
            case .chooseDevice(let ds): if !ds.isEmpty { self.devices = ds }
            case .tooManyCertificates(let c): self.certs = c
            case .progress(let f, let m): self.fraction = f; if !m.isEmpty { self.message = m }
            case .error(let code, let m):
                self.errorText = Self.guidance(code: code, message: m)
                finished = true
                self.phase = .idle
            case .done:
                finished = true
                self.fraction = 1
                if refreshOnly { self.phase = .idle; self.refreshNote = "Refreshed. BitChord is signed for another 7 days." }
                else { self.phase = .done }
                self.password = ""
            default: break
            }
        }, onExit: { [weak self] code in
            guard let self else { return }
            if !finished && self.phase == .installing {
                self.errorText = "The installer stopped unexpectedly (code \(code)). Try again."
                self.phase = .idle
            }
            self.session = nil
        })
    }

    func setSaved(_ a: String) {
        guard !a.isEmpty else { return }
        let first = rememberedID == nil
        rememberedID = a
        if first && email.isEmpty { email = a }
    }
    func twoFactorAction(_ obj: [String: Any]) { session?.send(obj) }

    func submitTwoFactor() {
        session?.send(["two_factor": twoFactorCode.trimmingCharacters(in: .whitespaces)])
        twoFactorMethod = nil
    }
    func revoke(_ c: CertInfo) { session?.send(["revoke": c.serial]); certs = nil }
    func cancelInstall() {
        session?.send(["cancel": true]); session?.cancel(); session = nil
        twoFactorMethod = nil; certs = nil; phase = .idle
        errorText = "Install cancelled."
    }

    func forgetAppleID() {
        _ = backend.start(args: ["forget"], onEvent: { _ in }, onExit: { [weak self] _ in
            self?.rememberedID = nil; self?.email = ""; self?.password = ""
            _ = self
        })
    }

    static func guidance(code: String, message: String) -> String {
        switch code {
        case "wrong_password": return "Apple didn't accept that Apple ID or password. Check them and try again. \(message)"
        case "locked": return "Apple has locked this account. Unlock it at iforgot.apple.com, then try again. \(message)"
        case "2fa_wrong": return "That code wasn't right. Press Install BitChord to try again with a fresh code."
        case "app_limit", "app_id_limit": return "This free Apple ID has hit Apple's limit of 10 app IDs per week. Wait a few days, or use another Apple ID."
        case "no_device": return "No iPhone found. Plug it in with a cable and unlock it."
        case "untrusted": return "The iPhone doesn't trust this computer yet. Unlock it, tap Trust, enter your passcode, then try again."
        case "developer_mode_off": return "Turn on Developer Mode on the iPhone (Settings → Privacy & Security → Developer Mode), let it restart, then try again."
        // The CLI's message carries Apple's own code and words ("Details: …"),
        // which is what tells one refusal from another, so it is always shown.
        case "anisette": return "Couldn't reach Apple's sign-in helper. Check your internet connection and try again in a minute. \(message)"
        case "network": return "Network problem. Check your internet connection and try again. \(message)"
        default: return message.isEmpty ? "Something went wrong. Try again." : message
        }
    }
}
