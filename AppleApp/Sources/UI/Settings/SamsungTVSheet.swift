// "Install on Samsung TV" guide: finds the TV, opens the installer, and runs
// the companion that serves this Mac's music to the TV app.
#if os(macOS)
import AppKit
import Network
import SwiftUI

nonisolated struct SamsungTVDevice: Identifiable, Hashable, Sendable {
    var ip: String
    var name: String
    var devMode: Bool
    var id: String { ip }
}

nonisolated enum SamsungTVNetwork {
    static func localIPs() -> [String] {
        var out: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.ifa_name).hasPrefix("en"),
                  entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            out.append(String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        return out
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func take() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if used { return false }
            used = true
            return true
        }
    }

    static func portOpen(_ ip: String, _ port: UInt16, timeout: Double) async -> Bool {
        await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(ip), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            let once = Once()
            let finish: @Sendable (Bool) -> Void = { open in
                if once.take() {
                    connection.cancel()
                    continuation.resume(returning: open)
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    /// Developer Mode opens Samsung's debug port.
    static func developerMode(_ ip: String) async -> Bool {
        guard ip.wholeMatch(of: /\d{1,3}(\.\d{1,3}){3}/) != nil else { return false }
        return await portOpen(ip, 26101, timeout: 1.5)
    }

    private static func name(_ ip: String) async -> String? {
        guard let url = URL(string: "http://\(ip):8001/api/v2/") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let device = object["device"] as? [String: Any] else { return nil }
        return (device["name"] as? String)?.replacingOccurrences(of: "[TV] ", with: "")
    }

    private static func probe(_ ip: String) async -> SamsungTVDevice? {
        guard await portOpen(ip, 8001, timeout: 0.8) else { return nil }
        return SamsungTVDevice(ip: ip, name: await name(ip) ?? "Samsung TV", devMode: await developerMode(ip))
    }

    /// Samsung TVs answer on port 8001; looks through this Mac's /24.
    static func discover() async -> [SamsungTVDevice] {
        var found: [SamsungTVDevice] = []
        for subnet in Set(localIPs().map { $0.split(separator: ".").dropLast().joined(separator: ".") }) {
            await withTaskGroup(of: SamsungTVDevice?.self) { group in
                for host in 1...254 {
                    if host > 64, let next = await group.next(), let tv = next { found.append(tv) }
                    group.addTask { await probe("\(subnet).\(host)") }
                }
                for await tv in group { if let tv { found.append(tv) } }
            }
        }
        return found
    }
}

/// The two helper processes. Shared so they outlive the sheet.
@MainActor @Observable
final class SamsungTVHelpers {
    static let shared = SamsungTVHelpers()

    private(set) var installerStatus = ""
    private(set) var installing = false
    private(set) var companionRunning = false
    private(set) var address = ""
    private(set) var pin = ""
    private(set) var companionError = ""

    private var installer: Process?
    private var companion: Process?

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SamsungTVHelpers.shared.stopCompanion() }
        }
    }

    private var folder: URL? { Bundle.main.resourceURL?.appendingPathComponent("SamsungTV") }

    private func run(_ executable: String, _ arguments: [String],
                     line: @escaping @MainActor (String) -> Void,
                     ended: @escaping @MainActor (Int32) -> Void) -> Process? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return nil }
        Task.detached {
            do {
                for try await text in pipe.fileHandleForReading.bytes.lines {
                    await line(text)
                }
            } catch {}
            process.waitUntilExit()
            await ended(process.terminationStatus)
        }
        return process
    }

    func openInstaller() {
        guard !installing, let script = folder?.appendingPathComponent("tools/tv_installer.sh") else { return }
        installing = true
        installerStatus = "Starting…"
        var last = ""
        installer = run("/bin/sh", [script.path], line: { text in
            last = text
            // Only the script's own progress lines; the installer logs a lot.
            if text.hasSuffix("…") { self.installerStatus = text }
        }, ended: { status in
            self.installing = false
            self.installerStatus = status == 0 ? "" : "Could not open the TV installer: \(last)"
        })
        if installer == nil {
            installing = false
            installerStatus = "Could not start the TV installer."
        }
    }

    func startCompanion(music: URL) {
        stopCompanion()
        companionError = ""
        // /usr/bin/python3 is a stub until Apple's command line tools are installed.
        let tools = Process()
        tools.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        tools.arguments = ["-p"]
        tools.standardOutput = FileHandle.nullDevice
        tools.standardError = FileHandle.nullDevice
        try? tools.run()
        tools.waitUntilExit()
        guard tools.terminationStatus == 0 else {
            companionError = "Python is missing. Open Terminal, run “xcode-select --install”, then try again."
            return
        }
        guard let script = folder?.appendingPathComponent("companion/bitchord_tv_server.py") else { return }
        var last = ""
        companion = run("/usr/bin/python3", ["-u", "-B", script.path, "--music", music.path], line: { text in
            last = text
            if let range = text.range(of: "enter server: "), self.address.isEmpty {
                self.address = String(text[range.upperBound...])
            }
            if let match = text.firstMatch(of: /Pairing PIN: (\d{6})/) { self.pin = String(match.1) }
        }, ended: { status in
            // A stopped companion was already cleared by `stopCompanion`.
            guard self.companion?.isRunning == false else { return }
            self.companionRunning = false
            self.address = ""
            self.pin = ""
            if status != 0 { self.companionError = last }
        })
        companionRunning = companion != nil
    }

    func stopCompanion() {
        let old = companion
        companion = nil
        old?.terminate()
        companionRunning = false
        address = ""
        pin = ""
    }
}

/// The Settings row that opens the guide.
struct SamsungTVSettingsRow: View {
    @State private var presented = false

    var body: some View {
        Button {
            presented = true
        } label: {
            Label("Install on Samsung TV…", systemImage: "tv")
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $presented) { SamsungTVSheet() }
    }
}

struct SamsungTVSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("samsung_tv_music_folder") private var musicPath = ""
    @State private var ips: [String] = []
    @State private var tvs: [SamsungTVDevice] = []
    @State private var scanning = false
    @State private var ip = ""
    @State private var developerMode: Bool?

    private var helpers: SamsungTVHelpers { .shared }
    private var music: URL {
        musicPath.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music")
            : URL(fileURLWithPath: musicPath)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("BitChord on your Samsung TV").font(.title2.bold())
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Form {
                Section("1. Turn on Developer Mode on the TV") {
                    Text("On the TV open **Apps** and press **1 2 3 4 5** on the remote. Switch **Developer mode** on and type this Mac's address as **Host PC IP**. Then turn the TV off and on again (hold the power button until the logo shows).")
                    if ips.isEmpty { Text("This Mac has no network connection.").foregroundStyle(.secondary) }
                    ForEach(ips, id: \.self) { address in
                        copyRow("Host PC IP", address).font(.title3.bold())
                    }
                }
                Section("2. Find your TV") {
                    ForEach(tvs) { tv in
                        Button {
                            ip = tv.ip
                            developerMode = tv.devMode
                        } label: {
                            LabeledContent("\(tv.name) (\(tv.ip))", value: tv.devMode ? "Ready ✓" : "Developer Mode off")
                        }
                    }
                    HStack {
                        TextField("TV IP address", text: $ip)
                        Button("Check") { Task { developerMode = await SamsungTVNetwork.developerMode(ip) } }
                            .disabled(ip.isEmpty)
                        Button(scanning ? "Searching…" : "Search again") { Task { await scan() } }
                            .disabled(scanning)
                    }
                    if developerMode == true { Text("Ready: the TV accepts installs.").foregroundStyle(.green) }
                    if developerMode == false { Text("The TV does not accept installs yet. Check step 1.").foregroundStyle(.orange) }
                }
                Section("3. Install") {
                    Text("Open the TV installer. Choose **Samsung**, type the TV's IP, pick the file **BitChord.wgt** in Downloads and press **Install**. The first time, your browser asks you to sign in to a free Samsung account.")
                    if !ip.isEmpty { copyRow("TV address", ip) }
                    Button(helpers.installing ? "Installer running…" : "Open TV Installer") { helpers.openInstaller() }
                        .disabled(helpers.installing)
                    if !helpers.installerStatus.isEmpty {
                        Text(helpers.installerStatus).foregroundStyle(.secondary)
                    }
                }
                Section("4. Play your music") {
                    Text("**YouTube Music** needs no Mac: choose **Sign in with YouTube** on the TV. To play this Mac's files instead, type this address and PIN on the TV. Keep BitChord open on the Mac while you listen.")
                    LabeledContent("Music folder") {
                        Text(music.path).lineLimit(1).truncationMode(.middle)
                        Button("Choose…", action: chooseFolder)
                    }
                    if helpers.companionRunning {
                        copyRow("Address", helpers.address.isEmpty ? "…" : helpers.address)
                        copyRow("PIN (10 minutes, one use)", helpers.pin.isEmpty ? "…" : helpers.pin)
                        HStack {
                            Button("New PIN") { helpers.startCompanion(music: music) }
                            Button("Stop sharing") { helpers.stopCompanion() }
                        }
                    } else {
                        Button("Start sharing with the TV") { helpers.startCompanion(music: music) }
                    }
                    if !helpers.companionError.isEmpty { Text(helpers.companionError).foregroundStyle(.orange) }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 600, height: 640)
        .task {
            ips = SamsungTVNetwork.localIPs()
            await scan()
        }
    }

    private func copyRow(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value).monospaced().textSelection(.enabled)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
            }
        }
    }

    private func scan() async {
        scanning = true
        tvs = await SamsungTVNetwork.discover()
        scanning = false
        if ip.isEmpty, let tv = tvs.first(where: \.devMode) ?? tvs.first {
            ip = tv.ip
            developerMode = tv.devMode
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url {
            musicPath = url.path
            if helpers.companionRunning { helpers.startCompanion(music: url) }
        }
    }
}
#endif
