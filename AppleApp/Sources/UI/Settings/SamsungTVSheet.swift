// "Install on Samsung TV" guide: finds the TV, opens the installer, and runs
// the companion that serves this Mac's music to the TV app.
#if os(macOS)
import AppKit
import BitChordShared
import CommonCrypto
import CryptoKit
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
        return SamsungTVDevice(ip: ip, name: await name(ip) ?? String(localized: "Samsung TV"), devMode: await developerMode(ip))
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

/// BitChord's own library details that YouTube Music doesn't hold: pins, track
/// sorting, custom covers and imported playlists. The TV keeps a copy.
@MainActor
enum SamsungTVExtras {
    /// Base64 characters of covers the TV's storage has room for.
    private static let coverBudget = 2_500_000

    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BitChord/tv-extras.json")
    }

    static func current() -> [String: Any] {
        let pins = PlaylistPinning.pinnedIds()
        let homePins = HomePins.shared.pins.map { pin in
            ["id": pin.id, "kind": pin.kind.rawValue, "title": pin.title,
             "subtitle": pin.subtitle ?? "", "artworkUrl": pin.artworkUrl ?? ""]
        }
        var sorts: [String: String] = [:]
        for (key, value) in UserDefaults.standard.dictionaryRepresentation() where key.hasPrefix("playlistSort.") {
            if let value = value as? String { sorts[String(key.dropFirst("playlistSort.".count))] = value }
        }
        var covers: [String: String] = [:]
        var used = 0
        // Newest first, so the latest choices survive if they don't all fit.
        for (id, _) in PlaylistCovers.shared.revisions.sorted(by: { $0.value > $1.value }) {
            guard let data = PlaylistCovers.shared.data(for: id),
                  let image = PlaylistCovers.cgImage(from: data, maxPixels: 360),
                  let small = PlaylistCovers.jpeg(image)?.base64EncodedString(),
                  used + small.count <= coverBudget else { continue }
            used += small.count
            covers[id] = small
        }
        return ["pins": pins, "homePins": homePins, "sorts": sorts, "covers": covers]
    }

    /// For the companion, which serves it to the TV while the Mac is sharing.
    static func write() {
        guard let data = try? JSONSerialization.data(withJSONObject: current()) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic])
    }

    /// Imported playlists in the shape the companion serves them.
    static func importedPlaylists() -> [[String: Any]] {
        let url = file.deletingLastPathComponent().appendingPathComponent("imported-playlists.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.enumerated().compactMap { index, playlist in
            let tracks: [[String: Any]] = (playlist["tracks"] as? [[String: Any]] ?? []).compactMap { track in
                guard let video = track["videoId"] as? String, !video.isEmpty else { return nil }
                let seconds = PlaylistSort.seconds(track["durationText"] as? String)
                return ["kind": "song", "id": video, "title": track["title"] as? String ?? "",
                        "artist": track["artist"] as? String ?? "", "album": "",
                        "artUrl": track["thumbnailUrl"] as? String ?? "", "duration": seconds]
            }
            guard !tracks.isEmpty else { return nil }
            return ["id": playlist["id"] as? String ?? "\(index)",
                    "title": playlist["title"] as? String ?? "Playlist", "tracks": tracks]
        }
    }
}

/// Sends the sign-in to the TV, once, when the listener asks for it.
///
/// The TV shows a 12-character code; the key comes from that code (PBKDF2), so
/// only the TV showing it can read what is sent (AES-256-GCM). Matches
/// SamsungTV/app/service/service.js.
nonisolated enum SamsungTVLink {
    static let port = 8770

    enum Failure: LocalizedError {
        case code, address, unreachable, refused
        var errorDescription: String? {
            switch self {
            case .code: String(localized: "Type the 12-character code the TV shows.")
            case .address: String(localized: "Choose your TV in step 2 first.")
            case .unreachable: String(localized: "The TV did not answer. On the TV, choose Link with your Mac and keep the code on screen.")
            case .refused: String(localized: "The TV did not accept the code. Check it and try again.")
            }
        }
    }

    static func normalized(_ code: String) -> String {
        code.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    static func seal(_ payload: Data, code: String) throws -> Data {
        var salt = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt) == errSecSuccess else { throw Failure.refused }
        var key = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), code, code.utf8.count, salt, salt.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 150_000, &key, key.count)
        guard status == kCCSuccess else { throw Failure.refused }
        let box = try AES.GCM.seal(payload, using: SymmetricKey(data: key))
        return try JSONSerialization.data(withJSONObject: [
            "salt": Data(salt).base64EncodedString(),
            "iv": Data(box.nonce).base64EncodedString(),
            "tag": box.tag.base64EncodedString(),
            "data": box.ciphertext.base64EncodedString(),
        ])
    }

    static func send(_ payload: Data, code: String, to ip: String) async throws {
        let code = normalized(code)
        guard code.count == 12 else { throw Failure.code }
        // Only ever to an address on the home network.
        guard ip.wholeMatch(of: /(10|127|192\.168|172\.(1[6-9]|2\d|3[01])|169\.254)(\.\d{1,3}){2,3}/) != nil,
              let url = URL(string: "http://\(ip):\(port)/bitchord-link") else { throw Failure.address }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try seal(payload, code: code)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request) else { throw Failure.unreachable }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.refused }
    }
}

private final class SamsungTVIdentity: AuthBridgeIdentityCallback {
    let handler: @Sendable (String?, String?) -> Void
    init(_ handler: @escaping @Sendable (String?, String?) -> Void) { self.handler = handler }
    func onResult(pageId: String?, dataSyncId: String?, authUser: String?) { handler(pageId, authUser) }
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
        NotificationCenter.default.addObserver(forName: .playlistCoverChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if SamsungTVHelpers.shared.companionRunning { SamsungTVExtras.write() }
            }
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
        installerStatus = String(localized: "Starting…")
        var last = ""
        installer = run("/bin/sh", [script.path], line: { text in
            last = text
            // Only the script's own progress lines; the installer logs a lot.
            if text.hasSuffix("…") { self.installerStatus = text }
        }, ended: { status in
            self.installing = false
            self.installerStatus = status == 0 ? "" : String(localized: "Could not open the TV installer: \(last)")
        })
        if installer == nil {
            installing = false
            installerStatus = String(localized: "Could not start the TV installer.")
        }
    }

    func startCompanion(music: URL) {
        stopCompanion()
        companionError = ""
        SamsungTVExtras.write()
        // /usr/bin/python3 is a stub until Apple's command line tools are installed.
        let tools = Process()
        tools.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        tools.arguments = ["-p"]
        tools.standardOutput = FileHandle.nullDevice
        tools.standardError = FileHandle.nullDevice
        try? tools.run()
        tools.waitUntilExit()
        guard tools.terminationStatus == 0 else {
            companionError = String(localized: "Python is missing. Open Terminal, run “xcode-select --install”, then try again.")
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
    @State private var code = ""
    @State private var confirmingSignIn = false
    @State private var sending = false
    @State private var linkResult: (ok: Bool, text: String)?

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
                        copyRow(String(localized: "Host PC IP"), address).font(.title3.bold())
                    }
                }
                Section("2. Find your TV") {
                    ForEach(tvs) { tv in
                        Button {
                            ip = tv.ip
                            developerMode = tv.devMode
                        } label: {
                            LabeledContent("\(tv.name) (\(tv.ip))", value: tv.devMode ? String(localized: "Ready ✓") : String(localized: "Developer Mode off"))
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
                    if !ip.isEmpty { copyRow(String(localized: "TV address"), ip) }
                    Button(helpers.installing ? "Installer running…" : "Open TV Installer") { helpers.openInstaller() }
                        .disabled(helpers.installing)
                    if !helpers.installerStatus.isEmpty {
                        Text(helpers.installerStatus).foregroundStyle(.secondary)
                    }
                }
                Section("4. YouTube Music on the TV") {
                    Text("On the TV choose **Link with your Mac**. It shows a code. Type it here and send. After that the TV shows your YouTube Music library by itself, with the Mac off.")
                    TextField("Code on the TV", text: $code)
                        .font(.title3.monospaced())
                        .autocorrectionDisabled()
                    Button("Send my sign-in to the TV…") { confirmingSignIn = true }
                        .disabled(sending || ip.isEmpty || SamsungTVLink.normalized(code).count != 12 || !AuthBridge.shared.isSignedIn())
                    Button("Send only pins and covers") { Task { await link(signIn: false) } }
                        .disabled(sending || ip.isEmpty || SamsungTVLink.normalized(code).count != 12)
                    if !AuthBridge.shared.isSignedIn() {
                        Text("Sign in to YouTube Music in BitChord first.").foregroundStyle(.secondary)
                    }
                    if let linkResult {
                        Text(linkResult.text).foregroundStyle(linkResult.ok ? .green : .orange)
                    }
                }
                Section("5. Play this Mac's files (optional)") {
                    Text("To play this Mac's files, type this address and PIN on the TV under **Your computer**. Keep BitChord open on the Mac while you listen. A paired TV also picks up new pins and covers while this is on.")
                    LabeledContent("Music folder") {
                        Text(music.path).lineLimit(1).truncationMode(.middle)
                        Button("Choose…", action: chooseFolder)
                    }
                    if helpers.companionRunning {
                        copyRow(String(localized: "Address"), helpers.address.isEmpty ? "…" : helpers.address)
                        copyRow(String(localized: "PIN (10 minutes, one use)"), helpers.pin.isEmpty ? "…" : helpers.pin)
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
        .confirmationDialog("Send your YouTube Music sign-in to the TV?", isPresented: $confirmingSignIn) {
            Button("Send to \(ip)") { Task { await link(signIn: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The TV gets the same access to your YouTube account as this Mac, and keeps it until you choose Remove sign-in in the TV's Settings. Only do this for a TV you own.")
        }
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

    private func link(signIn: Bool) async {
        sending = true
        defer { sending = false }
        var extras = SamsungTVExtras.current()
        extras["playlists"] = SamsungTVExtras.importedPlaylists()
        var payload: [String: Any] = ["extras": extras]
        if signIn {
            guard let cookie = AccountStore.shared.activeAccount()?.cookie ?? AuthStore.cookie else {
                linkResult = (false, String(localized: "Sign in to YouTube Music in BitChord first."))
                return
            }
            let identity: (String?, String?) = await withCheckedContinuation { continuation in
                AuthBridge.shared.currentIdentity(callback: SamsungTVIdentity { continuation.resume(returning: ($0, $1)) })
            }
            var session = ["cookie": cookie, "authUser": identity.1 ?? "0"]
            if let pageId = identity.0 { session["pageId"] = pageId }
            payload["session"] = session
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: payload)
            try await SamsungTVLink.send(data, code: code, to: ip)
            code = ""
            linkResult = (true, signIn ? String(localized: "Done. The TV is linked.") : String(localized: "Done. Pins and covers are on the TV."))
        } catch {
            linkResult = (false, error.localizedDescription)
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
