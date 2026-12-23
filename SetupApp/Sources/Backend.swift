import Foundation

// MARK: - Protocol events (see docs/self-sign/CONTRACT.md)

struct DeviceInfo: Equatable, Identifiable {
    var udid: String
    var name: String
    var ios: String
    var paired: Bool
    var developerMode: Bool
    var connection: String = "usb"
    var id: String { udid }
}

struct PhoneNumber: Identifiable, Equatable {
    var id: Int
    var number: String
}

struct CertInfo: Identifiable, Equatable {
    var serial: String
    var name: String
    var created: String
    var id: String { serial }
}

enum SetupEvent {
    case step(step: String, state: String, message: String)
    case device(DeviceInfo)
    case needCredentials
    case needTwoFactor(method: String, numbers: [PhoneNumber], lastError: String?)
    case savedAccount(String)
    case chooseDevice([DeviceInfo])
    case tooManyCertificates([CertInfo])
    case progress(fraction: Double, message: String)
    case error(code: String, message: String)
    case done(bundleID: String, expires: String)

    static func device(from o: [String: Any]) -> DeviceInfo {
        DeviceInfo(udid: o["udid"] as? String ?? "", name: o["name"] as? String ?? "",
                   ios: o["ios"] as? String ?? "", paired: (o["paired"] as? Bool) ?? false,
                   developerMode: (o["developer_mode"] as? Bool) ?? true,
                   connection: o["connection"] as? String ?? "usb")
    }

    static func parse(line: String) -> SetupEvent? {
        guard let data = line.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ev = o["event"] as? String else { return nil }
        func s(_ k: String) -> String { (o[k] as? String) ?? "" }
        switch ev {
        case "step": return .step(step: s("step"), state: s("state"), message: s("message"))
        case "device": return .device(device(from: o))
        case "need_credentials": return .needCredentials
        case "need_two_factor":
            let nums = ((o["numbers"] as? [[String: Any]]) ?? []).compactMap { n -> PhoneNumber? in
                guard let id = n["id"] as? Int, let num = n["number"] as? String else { return nil }
                return PhoneNumber(id: id, number: num)
            }
            return .needTwoFactor(method: s("method"), numbers: nums, lastError: o["last_error"] as? String)
        case "saved_account": return .savedAccount(s("apple_id"))
        case "choose_device":
            return .chooseDevice(((o["devices"] as? [[String: Any]]) ?? []).map { device(from: $0) })
        case "too_many_certificates":
            let arr = (o["certificates"] as? [[String: Any]]) ?? []
            return .tooManyCertificates(arr.map {
                CertInfo(serial: $0["serial"] as? String ?? "", name: $0["name"] as? String ?? "",
                         created: $0["created"] as? String ?? "")
            })
        case "progress": return .progress(fraction: (o["fraction"] as? Double) ?? 0, message: s("message"))
        case "error": return .error(code: s("code"), message: s("message"))
        case "done": return .done(bundleID: s("bundle_id"), expires: s("expires"))
        default: return nil
        }
    }
}

// MARK: - Backend abstraction

protocol SetupSession: AnyObject {
    /// Send one JSON object as a line on the CLI's stdin.
    func send(_ object: [String: Any])
    func cancel()
}

protocol SetupBackend {
    /// Runs `bitchord-setup <args> --json`. Callbacks arrive on the main queue.
    func start(args: [String],
               onEvent: @escaping (SetupEvent) -> Void,
               onExit: @escaping (Int32) -> Void) -> SetupSession
}

// MARK: - Real CLI backend

final class CLISession: SetupSession {
    let process = Process()
    let stdin = Pipe()
    let stdout = Pipe()
    let stderr = Pipe()
    private var buffer = Data()
    private var errText = ""

    init(binary: URL, args: [String], onEvent: @escaping (SetupEvent) -> Void, onExit: @escaping (Int32) -> Void) {
        process.executableURL = binary
        process.arguments = args
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self, !d.isEmpty else { return }
            DispatchQueue.main.async {
                self.buffer.append(d)
                while let nl = self.buffer.firstIndex(of: 0x0A) {
                    let line = String(decoding: self.buffer[..<nl], as: UTF8.self)
                    self.buffer.removeSubrange(...nl)
                    if let e = SetupEvent.parse(line: line) { onEvent(e) }
                }
            }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if !d.isEmpty { self?.errText += String(decoding: d, as: UTF8.self) }
        }
        process.terminationHandler = { [weak self] p in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self?.stdout.fileHandleForReading.readabilityHandler = nil
                self?.stderr.fileHandleForReading.readabilityHandler = nil
                if p.terminationStatus != 0, let t = self?.errText.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                    onEvent(.error(code: "other", message: String(t.suffix(400))))
                }
                onExit(p.terminationStatus)
            }
        }
    }

    func launch() throws { try process.run() }

    func send(_ object: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: object) else { return }
        try? stdin.fileHandleForWriting.write(contentsOf: d + [0x0A])
    }
    func cancel() { if process.isRunning { process.terminate() } }
}

final class FailedSession: SetupSession {
    func send(_ object: [String: Any]) {}
    func cancel() {}
}

struct CLIBackend: SetupBackend {
    static func locateBinary() -> URL? {
        let fm = FileManager.default
        if let p = ProcessInfo.processInfo.environment["BITCHORD_SETUP_CLI"], fm.isExecutableFile(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        if let u = Bundle.main.resourceURL?.appendingPathComponent("bitchord-setup"), fm.isExecutableFile(atPath: u.path) {
            return u
        }
        return nil
    }

    func start(args: [String], onEvent: @escaping (SetupEvent) -> Void, onExit: @escaping (Int32) -> Void) -> SetupSession {
        guard let bin = CLIBackend.locateBinary() else {
            DispatchQueue.main.async {
                onEvent(.error(code: "other", message: "The setup helper (bitchord-setup) is missing from this app."))
                onExit(127)
            }
            return FailedSession()
        }
        let s = CLISession(binary: bin, args: args + ["--json"], onEvent: onEvent, onExit: onExit)
        do { try s.launch() } catch {
            DispatchQueue.main.async {
                onEvent(.error(code: "other", message: "Could not start the setup helper: \(error.localizedDescription)"))
                onExit(126)
            }
        }
        return s
    }
}

// MARK: - Mock backend (launch arg -mock)

final class MockSession: SetupSession {
    var cancelled = false
    var inbox: [[String: Any]] = []
    func send(_ object: [String: Any]) { inbox.append(object) }
    func cancel() { cancelled = true }
}

struct MockBackend: SetupBackend {
    func start(args: [String], onEvent: @escaping (SetupEvent) -> Void, onExit: @escaping (Int32) -> Void) -> SetupSession {
        let s = MockSession()
        let q = DispatchQueue.main
        func after(_ t: Double, _ f: @escaping () -> Void) {
            q.asyncAfter(deadline: .now() + t) { if !s.cancelled { f() } }
        }
        func waitFor(_ key: String, _ f: @escaping ([String: Any]) -> Void) {
            func poll() {
                if let i = s.inbox.firstIndex(where: { $0[key] != nil }) { f(s.inbox.remove(at: i)); return }
                after(0.2, poll)
            }
            poll()
        }
        switch args.first ?? "" {
        case "devices":
            after(0.3) {
                onEvent(.device(DeviceInfo(udid: "00008110-MOCK", name: "William's iPhone", ios: "18.2",
                                           paired: !CommandLine.arguments.contains("-mock-untrusted"), developerMode: false)))
                if CommandLine.arguments.contains("-mock-two") {
                    onEvent(.device(DeviceInfo(udid: "00008101-MOCK2", name: "Work iPhone", ios: "17.6",
                                               paired: true, developerMode: true)))
                }
                if CommandLine.arguments.contains("-mock-saved") { onEvent(.savedAccount("me@example.com")) }
                onExit(0)
            }
        case "install", "refresh-usb":
            var apple = ""
            onEvent(.step(step: "install", state: "active", message: "Starting"))
            onEvent(.needCredentials)
            waitFor("apple_id") { c in
                apple = c["apple_id"] as? String ?? ""
                onEvent(.progress(fraction: 0.1, message: "Signing in to Apple…"))
                after(0.8) {
                    onEvent(.needTwoFactor(method: "device", numbers: [PhoneNumber(id: 1, number: "•• •• •• 42")], lastError: nil))
                    waitFor("two_factor") { _ in
                        onEvent(.progress(fraction: 0.3, message: "Preparing your signing certificate…"))
                        func finish() {
                            onEvent(.progress(fraction: 0.55, message: "Registering App Groups…"))
                            after(0.8) { onEvent(.progress(fraction: 0.8, message: "Installing on your iPhone…")) }
                            after(1.8) {
                                onEvent(.done(bundleID: "app.bitchord.BitChord.mock", expires: "2027-01-01T00:00:00Z"))
                                onExit(0)
                            }
                        }
                        if apple.contains("many") {
                            onEvent(.tooManyCertificates([
                                CertInfo(serial: "1A2B3C", name: "Apple Development: Old Mac", created: "2026-09-01"),
                                CertInfo(serial: "4D5E6F", name: "Apple Development: Other app", created: "2026-10-12")]))
                            waitFor("revoke") { _ in finish() }
                        } else { after(0.8, finish) }
                    }
                }
            }
        default:
            after(0.2) { onExit(0) }
        }
        return s
    }
}
