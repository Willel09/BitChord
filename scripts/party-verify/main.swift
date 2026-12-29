// End-to-end harness for Listen Together: the app's own server, socket, store and
// player binding over the real Kotlin client, one process per device. Driven on
// stdin by drive.py; see scripts/check-party-e2e.sh.

import BitChordShared
import Foundation

final class MemorySecrets: SecretStoreBridgeImpl {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func get(key: String) -> String? { lock.withLock { values[key] } }
    func put(key: String, value: String?) { lock.withLock { values[key] = value } }
    func read(key: String) -> SecretRead { SecretRead(value: get(key: key), available: true) }
    func write(key: String, value: String?) -> Bool { put(key: key, value: value); return true }
}

/// What the player binding drives. The press hooks mirror the real controller's.
@MainActor
final class PlaybackController {
    enum State { case stopped, buffering, playing, paused }
    var state: State = .stopped
    var queue: [QueueEntry] = []
    var playingIndex = 0
    var current: QueueEntry?
    var partyPress: ((PartyPress) -> Bool)?
    var onLocalIntent: (() -> Void)?
    private var suppression = 0
    private var basePosition: Double = 0
    private var since = Date()
    private var load = 0
    static let songSeconds: Double = 200

    var isPlaying: Bool { state == .playing }
    var position: Double { basePosition + (isPlaying ? Date().timeIntervalSince(since) : 0) }
    private func set(_ seconds: Double) { basePosition = seconds; since = Date() }

    func withLocalIntentSuppressed<T>(_ body: () -> T) -> T {
        suppression += 1
        defer { suppression -= 1 }
        return body()
    }
    private func intent() { if suppression == 0 { onLocalIntent?() } }
    private func takes(_ press: @autoclosure () -> PartyPress) -> Bool {
        guard suppression == 0, let partyPress else { return false }
        return partyPress(press())
    }
    func play(_ entries: [QueueEntry], at index: Int = 0, shuffleRequested: Bool? = nil) {
        intent()
        guard entries.indices.contains(index) else { return }
        if takes(.play(entries, at: index, shuffled: false)) { return }
        queue = entries
        start(index)
    }
    private func start(_ index: Int) {
        playingIndex = index
        current = queue[index]
        state = .buffering
        set(0)
        load += 1
        let mine = load
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard mine == self.load, self.state == .buffering else { return }
            self.state = .playing
            self.since = Date()
        }
    }
    func togglePlayPause() {
        intent()
        if takes(.transport(play: !(state == .playing || state == .buffering))) { return }
        if isPlaying || state == .buffering {
            set(position)
            state = .paused
        } else if current != nil {
            since = Date()
            state = .playing
        }
    }
    func seek(to seconds: Double) {
        intent()
        if takes(.seek(seconds: seconds)) { return }
        set(seconds)
    }
    func next() {
        intent()
        if takes(.next) { return }
        if playingIndex + 1 < queue.count { start(playingIndex + 1) }
    }
    func previous() {
        intent()
        if takes(.previous) { return }
        if playingIndex > 0 { start(playingIndex - 1) }
    }
    func addToQueue(_ entry: QueueEntry) {
        intent()
        if takes(.add([entry], next: false)) { return }
        queue.append(entry)
    }
    func playNext(_ entry: QueueEntry) {
        intent()
        if takes(.add([entry], next: true)) { return }
        queue.insert(entry, at: min(queue.count, playingIndex + 1))
    }
    func pauseForBackground() { if isPlaying { set(position); state = .paused } }
    func syncEngineQueueNext() {}
    func finish() {
        _ = partyPress?(.ended)
        state = .stopped
    }
}

struct QueueEntry: Identifiable, Hashable {
    let id: String
    var title: String
    var artist: String
    var source: String
    var thumbnailUrl: String?
    var durationText: String?
    var albumName: String?
    var artworkData: Data?
    var isLocal: Bool
    var fromAutoplay: Bool = false
    var videoId: String? { isLocal ? nil : id }
    var durationSeconds: Double { durationText.flatMap(Double.init) ?? 0 }
}

/// `s3` lasts 3 seconds, so auto-advance can be watched; `n…` has no duration.
func entry(_ id: String) -> QueueEntry {
    let duration: String? = id.hasPrefix("n") ? nil : (id.hasPrefix("s") ? String(id.dropFirst().prefix(1)) : "200")
    return QueueEntry(id: id, title: "Song \(id)", artist: "Artist", source: "yt:" + id,
                      thumbnailUrl: nil, durationText: duration, albumName: nil, artworkData: nil,
                      isLocal: id.hasPrefix("local"))
}

func emit(_ object: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: object)
    FileHandle.standardOutput.write(Data("JSON ".utf8) + data + Data("\n".utf8))
}

@MainActor
final class Device {
    let controller = PlaybackController()
    let store = PartyStore.shared
    var binding: PartySync?
    var refused: [String] = []

    func start() {
        PartySocket.register()
        PartyStore.install()
        let binding = PartySync(controller: controller)
        binding.onRefused = { [weak self] in self?.refused.append($0) }
        controller.onLocalIntent = { [weak binding] in binding?.onLocalIntent() }
        store.attach(player: binding)
        self.binding = binding
    }

    func snapshot() -> [String: Any] {
        let s = store.state
        let coordinator = PartyCoordinator.shared.session.current
        return [
            "inParty": s.inParty, "live": s.connection == PartyConnection.live,
            "isHost": s.isHost, "code": store.code, "invite": store.inviteLink ?? "",
            "members": coordinator.members.map { ["id": $0.memberId, "name": $0.displayName, "connected": $0.connected] },
            "max": Int(coordinator.maxMembers), "locked": coordinator.hostOnlyControl,
            "track": coordinator.playback.track?.videoId ?? "", "playing": coordinator.playback.isPlaying,
            "index": Int(coordinator.playback.queueIndex),
            "queue": coordinator.queue.items.map { $0.videoId },
            "partyPos": store.partyPositionMs ?? -1, "synced": coordinator.clockSynced,
            "localTrack": controller.current?.id ?? "", "localState": "\(controller.state)",
            "localPos": Int(controller.position * 1000),
            "failure": store.failure ?? coordinator.error?.message ?? "", "refused": refused,
            "configuredServer": store.configuredServer,
        ]
    }

    func run(_ line: String) async {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let command = parts.first ?? ""
        let argument = parts.count > 1 ? parts[1] : ""
        do {
            switch command {
            case "host": try await store.createLocal(nickname: argument, autoplay: true)
            case "join":
                let bits = argument.split(separator: " ").map(String.init)
                let invite = JamInviteLink.shared.parseInvite(value: bits[0])!
                store.useInviteServer(invite.serverUrl!)
                await store.resolveServer()
                try await store.join(code: invite.code, nickname: bits[1])
            case "joinlink":
                let bits = argument.split(separator: " ").map(String.init)
                try await store.joinInvite(link: bits[0], nickname: bits[1])
            case "preview":
                let invite = JamInviteLink.shared.parseInvite(value: argument)!
                store.useInviteServer(invite.serverUrl!)
                await store.resolveServer()
                let p = try await store.preview(code: invite.code)
                emit(["host": p.hostName, "count": Int(p.memberCount), "full": p.isFull,
                      "names": p.members.map { $0.displayName }])
                return
            case "state": break
            case "play": controller.play(argument.split(separator: ",").map { entry(String($0)) })
            case "toggle": controller.togglePlayPause()
            case "seek": controller.seek(to: Double(argument)!)
            case "next": controller.next()
            case "prev": controller.previous()
            case "add": controller.addToQueue(entry(argument))
            case "playnext": controller.playNext(entry(argument))
            case "end": controller.finish()
            case "uiplay": store.play()
            case "uipause": store.pause()
            case "uinext": store.next()
            case "remove": store.removeFromPartyQueue(argument)
            case "size": store.setMaxMembers(Int32(argument)!)
            case "lock": store.setHostOnlyControl(argument == "on")
            case "kick":
                let member = PartyCoordinator.shared.session.current.members.first { $0.displayName == argument }
                if let member { store.kick(member.memberId) }
            case "leave": await store.leave()
            case "quit":
                await store.leave()
                emit(["bye": true])
                exit(0)
            default: break
            }
        } catch {
            emit(["error": PartyStore.describe(error)])
            return
        }
        emit(snapshot())
    }
}

@main
struct PartyHarness {
    static func main() async {
        // Never the real Keychain.
        SecretStoreBridge.shared.setImpl(value: MemorySecrets())
        if CommandLine.arguments.dropFirst().first == "server" {
            // The bare server with short timeouts, to watch it prune.
            let server = LocalPartyServer()
            server.idleSocketMs = 4_000
            server.requestTimeoutMs = 2_000
            server.awayMemberMs = 4_000
            let address = try! await server.start()
            emit(["address": address])
            while readLine() != nil {}
            server.stop()
            try? await Task.sleep(for: .milliseconds(800))
            exit(0)
        }
        let device = await Device()
        await device.start()
        let lines = AsyncStream<String> { continuation in
            Thread.detachNewThread {
                while let line = readLine() { continuation.yield(line) }
                continuation.finish()
            }
        }
        for await line in lines { await device.run(line) }
        exit(0)
    }
}
