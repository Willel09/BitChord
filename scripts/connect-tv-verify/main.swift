import Foundation
import Network

// The phone's half of scripts/check-connect-tv.sh: the app's own session layer
// dials the TV service that tv.js runs. "@command" lines ask the TV side.

setvbuf(stdout, nil, _IOLBF, 0)
var failures = 0
func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    if !ok { failures += 1 }
    print("  \(ok ? "ok  " : "FAIL") \(label)\(ok ? "" : " " + detail)")
}

func tv(_ command: String) -> Any? {
    print("@\(command)")
    guard let line = readLine() else { return nil }
    return try? JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed)
}

final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [ConnectMessage] = []
    private var closedFlag = false
    func add(_ message: ConnectMessage) { lock.lock(); all.append(message); lock.unlock() }
    func close() { lock.lock(); closedFlag = true; lock.unlock() }
    var closed: Bool { lock.lock(); defer { lock.unlock() }; return closedFlag }
    var messages: [ConnectMessage] { lock.lock(); defer { lock.unlock() }; return all }
    var states: [ConnectState] { messages.compactMap { if case .state(let s) = $0 { return s } else { return nil } } }
    var queue: ConnectQueue? { messages.reversed().lazy.compactMap { if case .queue(let q) = $0 { return q } else { return nil } }.first }
    var errors: [String] { messages.compactMap { if case .error(let e) = $0 { return e.code } else { return nil } } }
    func attach(_ link: ConnectLink) {
        link.onMessage = { self.add($0) }
        link.onClosed = { _ in self.close() }
        link.startReading()
    }
}

func wait(_ seconds: Double = 5, until condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > end { return false }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return true
}

func song(_ n: Int) -> ConnectTrack {
    ConnectTrack(id: String(format: "song%07d", n), title: "Song \(n)", artist: "Artist \(n)", artistId: nil, album: nil,
                 albumId: nil, durationMs: 200_000, thumbnail: "https://i.ytimg.com/vi/x/\(n).jpg", explicit: nil, video: nil)
}

func run() async throws {
    let port = UInt16(CommandLine.arguments[1])!
    let tvId = CommandLine.arguments[2]

    // Found the way the app finds it.
    let live = CommandLine.arguments[3] == "live"
    let browser = ConnectBrowser()
    let seen = Inbox2()
    browser.onDevicesChanged = { seen.set($0) }
    if live { browser.start() }
    let found = live ? await wait(8) { seen.value.contains { $0.id == tvId } } : false
    if live { check("Bonjour finds the TV by name", found && seen.value.first { $0.id == tvId }?.name == "Test TV", "\(seen.value)") }
    if let device = seen.value.first(where: { $0.id == tvId }) {
        let resolved = await ConnectServiceResolver.resolve(name: device.serviceName, type: ConnectProtocol.service, domain: device.domain)
        check("and resolves to its port", resolved.port == port && resolved.host != nil, "\(resolved)")
        if let host = resolved.host, let real = resolved.port {
            let greeting = try? await ConnectDialer.greet(host: host, port: real)
            check("the resolved name answers as the TV", greeting?.peerHello.id == tvId)
            greeting?.transport.close(reason: "bye")
        }
    }

    // Pairing: "No" first, then "Yes".
    let refused = try await ConnectDialer.greet(host: "127.0.0.1", port: port)
    check("the TV says it is a TV", refused.peerHello.form == "tv" && refused.peerHello.platform == "Tizen" && refused.peerHello.known == false)
    var declined = false
    do {
        _ = try await ConnectLink.pair(greeting: refused, onCode: { code in
            check("the TV shows this device's code, with No in focus", tv("pair \(code) no") as? Bool == true)
        }, onPaired: { _ in })
    } catch ConnectHandshakeError.declined { declined = true } catch { print("       \(error)") }
    check("No on the TV refuses the device", declined)

    let greeting = try await ConnectDialer.greet(host: "127.0.0.1", port: port)
    let key = Box()
    let first = try await ConnectLink.pair(greeting: greeting, onCode: { code in
        check("the same code again on both screens", tv("pair \(code) yes") as? Bool == true)
    }, onPaired: { key.value = $0 })
    let old = Inbox()
    old.attach(first)
    check("a new link starts with what the TV has", await wait { !old.states.isEmpty } && old.states.last?.active == false)
    check("the TV tells its address", old.messages.contains { if case .deviceInfo(let i) = $0 { return i.port == Int(port) } else { return false } })

    // Pick a playlist on the phone.
    let list = (0..<60).map(song)
    first.send(ConnectPick.load(list, at: 30, shuffled: false, anyStart: false)!)
    check("a picked song plays on the TV", await wait { old.states.last?.playing == true && old.states.last?.buffering != true && old.states.last?.track?.id == list[30].id })
    let picked = old.states.last
    check("with title, artist, cover and length", picked?.track?.title == "Song 30" && picked?.track?.artist == "Artist 30"
          && picked?.track?.thumbnail != nil && picked?.durationMs == 200_000)
    check("the queue comes with it", await wait { old.queue.map { $0.tracks[$0.index].id == list[30].id && $0.tracks.last?.id == list[59].id } ?? false })

    // Reconnect with the stored key; the old link gives way.
    let again = try await ConnectDialer.greet(host: "127.0.0.1", port: port)
    check("a paired device is known", again.peerHello.known == true)
    let link = try await ConnectLink.resume(greeting: again, key: key.value!)
    let inbox = Inbox()
    inbox.attach(link)
    check("reconnecting needs no code and replaces the old link", await wait { old.closed && !inbox.states.isEmpty })
    check("and brings the song already playing", inbox.states.last?.track?.id == list[30].id)

    // Quiet while nothing changes, though music plays.
    try await Task.sleep(for: .milliseconds(500))
    let base = inbox.states.last!, before = inbox.messages.count
    try await Task.sleep(for: .seconds(6))
    check("six seconds of music send nothing", inbox.messages.count == before, "\(inbox.messages.count - before) messages")
    let actual = (tv("state") as? [String: Any])?["at"] as? Double ?? -1
    check("the TV played on by itself", actual > Double(base.positionMs) / 1000 + 5)

    // Controls.
    func act(_ control: ConnectControl, _ label: String, until test: @escaping () -> Bool) async {
        let count = inbox.states.count
        link.send(control)
        check(label, await wait { inbox.states.count > count && test() }, "\(String(describing: inbox.states.last))")
    }
    await act(ConnectControl(action: .pause), "pause") { inbox.states.last?.playing == false }
    await act(ConnectControl(action: .seek, positionMs: 90_000), "seek") { abs((inbox.states.last?.positionMs ?? 0) - 90_000) < 1500 }
    await act(ConnectControl(action: .play), "play") { inbox.states.last?.playing == true }
    await act(ConnectControl(action: .next), "next") { inbox.states.last?.track?.id == list[31].id }
    await act(ConnectControl(action: .previous), "previous") { inbox.states.last?.track?.id == list[30].id }
    await act(ConnectControl(action: .volume, volume: 0.42), "the TV's volume") { inbox.states.last?.volume == 0.42 }
    await act(ConnectControl(action: .repeatMode, repeatMode: .all), "repeat") { inbox.states.last?.repeatMode == .all }
    await act(ConnectControl(action: .shuffle, shuffle: true), "shuffle on") { inbox.states.last?.shuffle == true }
    await act(ConnectControl(action: .shuffle, shuffle: false), "shuffle off") { inbox.states.last?.shuffle == false }

    // The queue.
    func upNext() -> [String] { inbox.queue.map { $0.tracks[($0.index + 1)...].map(\.id) } ?? [] }
    _ = await wait { inbox.queue.map { $0.tracks[$0.index].id == list[30].id } ?? false && upNext().first == list[31].id }
    link.send(ConnectControl(action: .queueAdd, tracks: [song(100), song(101)], next: true))
    check("play next keeps the order", await wait { Array(upNext().prefix(3)) == [song(100).id, song(101).id, list[31].id] }, "\(upNext().prefix(4))")
    link.send(ConnectControl(action: .queueAdd, tracks: [song(102)], next: false))
    check("add to queue goes last", await wait { upNext().last == song(102).id })
    var q = inbox.queue!
    link.send(ConnectControl(action: .queueMove, id: song(101).id, index: q.index + 2, to: q.index + 1))
    check("move", await wait { Array(upNext().prefix(2)) == [song(101).id, song(100).id] })
    link.send(ConnectControl(action: .queueRemove, id: song(100).id, index: q.index + 2))
    check("remove", await wait { Array(upNext().prefix(2)) == [song(101).id, list[31].id] })
    q = inbox.queue!
    link.send(ConnectControl(action: .queueRemove, id: list[31].id, index: q.index + 9))
    check("an old place still removes the right song", await wait { Array(upNext().prefix(2)) == [song(101).id, list[32].id] })
    q = inbox.queue!
    await act(ConnectControl(action: .jump, id: list[40].id, index: q.tracks.firstIndex { $0.id == list[40].id }), "tap a song in the queue") {
        inbox.states.last?.track?.id == list[40].id
    }

    // "Play on TV": what plays on the phone moves there.
    link.send(ConnectLoad(tracks: (200..<210).map(song), index: 3, positionMs: 65_000, playing: true, repeatMode: .off, shuffle: true))
    check("moving playback keeps song and place", await wait { inbox.states.last.map {
        $0.track?.id == song(203).id && $0.playing && $0.buffering != true && abs($0.positionMs - 65_000) < 3000 } ?? false }, "\(String(describing: inbox.states.last))")
    let now = tv("state") as? [String: Any]
    check("in the phone's order, with sound back on", (now?["ids"] as? [String]) == (200..<210).map { song($0).id }
          && now?["muted"] as? Bool == false && now?["shuffled"] as? Bool == true)
    link.send(ConnectLoad(tracks: [song(300)], index: 0, positionMs: 30_000, playing: false))
    check("a paused song arrives paused", await wait { inbox.states.last.map { $0.track?.id == song(300).id && !$0.playing && $0.positionMs >= 29_000 } ?? false })
    link.send(ConnectLoad(tracks: [ConnectTrack(id: "local-file", title: "x", artist: nil, artistId: nil, album: nil, albumId: nil,
                                                durationMs: nil, thumbnail: nil, explicit: nil, video: nil)], index: 0, positionMs: 0, playing: true))
    check("a song the TV cannot play is refused", await wait { inbox.errors.contains("unplayable") })

    // The phone in a pocket.
    link.send(ConnectListen(on: false))
    try await Task.sleep(for: .milliseconds(300))
    let quiet = inbox.messages.count
    _ = tv("tvplay")
    try await Task.sleep(for: .milliseconds(700))
    _ = tv("tvpause")
    try await Task.sleep(for: .milliseconds(700))
    check("a phone in the background gets nothing", inbox.messages.count == quiet)
    link.send(ConnectListen(on: true))
    check("and the current state when it looks again", await wait { inbox.messages.count >= quiet + 2 })

    // The TV app hidden behind another one.
    _ = tv("hide")
    try await Task.sleep(for: .milliseconds(200))
    link.send(ConnectControl(action: .play))
    check("a hidden TV app says so", await wait { inbox.errors.contains("background") })
    _ = tv("unhide")

    // With what else the TV does by itself.
    func latest() -> ConnectState? { inbox.states.last }
    func shows(_ id: String, playing: Bool) -> Bool { latest().map { $0.track?.id == id && $0.playing == playing && $0.buffering != true } ?? false }
    link.send(ConnectLoad(tracks: (400..<410).map(song), index: 2, positionMs: 50_000, playing: true))
    _ = await wait { shows(song(402).id, playing: true) && (latest()?.positionMs ?? 0) >= 49_000 }

    check("the TV restarts with its saved queue", tv("restart") as? Bool == true)
    link.send(ConnectListen(on: true))
    check("a restored queue is shown paused at its place", await wait { shows(song(402).id, playing: false)
        && (latest()?.positionMs ?? 0) >= 49_000 && inbox.queue.map { $0.tracks[$0.index].id == song(402).id && $0.tracks.count == 10 } ?? false },
        "\(String(describing: latest()))")
    await act(ConnectControl(action: .play), "and plays on from there when the phone says so") {
        shows(song(402).id, playing: true) && (latest()?.positionMs ?? 0) >= 49_000 }

    _ = tv("offline")
    link.send(ConnectControl(action: .next))
    func retrying(_ id: String) -> Bool { latest().map { $0.track?.id == id && $0.playing && $0.buffering == true } ?? false }
    check("without network the TV says it is buffering", await wait { retrying(song(403).id) }, "\(String(describing: latest()))")
    await act(ConnectControl(action: .seek, positionMs: 40_000), "seek while it retries") { latest()?.positionMs == 40_000 }
    await act(ConnectControl(action: .pause), "pause stops the retrying") { shows(song(403).id, playing: false) }
    link.send(ConnectControl(action: .play))
    check("play tries again", await wait { retrying(song(403).id) })
    _ = tv("online")
    check("and it plays from the place once the network is back", await wait { shows(song(403).id, playing: true) && (latest()?.positionMs ?? 0) >= 39_000 },
          "\(String(describing: latest()))")

    check("the sleep timer runs out", tv("sleeptimer") as? Bool == true)
    check("and the phone sees the pause", await wait { shows(song(403).id, playing: false) })
    await act(ConnectControl(action: .play), "the phone can start it again") { shows(song(403).id, playing: true) }
    _ = tv("endofsong")
    check("sleep at the end of the song: next song, paused", await wait { shows(song(404).id, playing: false) && latest()?.positionMs == 0
        && inbox.queue.map { $0.tracks[$0.index].id == song(404).id } ?? false }, "\(String(describing: latest()))")

    _ = tv("offline")
    link.send(ConnectControl(action: .play))
    _ = await wait { retrying(song(404).id) }
    check("leaving the TV app while it retries tells the phone it is paused", tv("background") as? Bool == true)
    _ = tv("online")
    _ = tv("foreground")
    check("and it stays paused on return", await wait { shows(song(404).id, playing: false) })

    // Removed on the TV.
    _ = tv("forget")
    check("removing the device on the TV cuts it off", await wait { inbox.closed })
    let after = try await ConnectDialer.greet(host: "127.0.0.1", port: port)
    after.transport.close(reason: "bye")
    check("and its key no longer works", after.peerHello.known == false)
    browser.stop()

    // Decisions without a socket.
    check("every device dials a TV", ConnectAutoPolicy.shouldDial(myPlatform: "iOS", myId: "z", peerPlatform: "Tizen", peerId: "a")
          && ConnectAutoPolicy.shouldDial(myPlatform: "macOS", myId: "a", peerPlatform: "Tizen", peerId: "z"))
    let at = Date()
    let playing = ConnectState(active: true, playing: true, positionMs: 1000, durationMs: 9000, volume: 1, repeatMode: .off, shuffle: false)
    let paused = ConnectState(active: true, playing: false, positionMs: 1000, durationMs: 9000, volume: 1, repeatMode: .off, shuffle: false)
    check("the playhead counts on by itself, stops when paused and at the end",
          ConnectClock.positionMs(playing, receivedAt: at, now: at + 4) == 5000 && ConnectClock.positionMs(playing, receivedAt: at, now: at + 60) == 9000
          && ConnectClock.positionMs(paused, receivedAt: at, now: at + 4) == 1000)
    let long = (0..<2000).map(song)
    let load = ConnectPick.load(long, at: 1990, shuffled: false, anyStart: false)
    check("a long playlist is cut around the picked song", load.map { $0.tracks.count == 500 && $0.tracks[$0.index].id == long[1990].id } ?? false)
    let mixed = ConnectPick.load(long, at: 7, shuffled: true, anyStart: false)
    check("shuffle starts with the picked song", mixed?.tracks.first?.id == long[7].id && mixed?.index == 0 && mixed?.shuffle == true)
}

final class Inbox2: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ConnectDiscoveredDevice] = []
    func set(_ v: [ConnectDiscoveredDevice]) { lock.lock(); stored = v; lock.unlock() }
    var value: [ConnectDiscoveredDevice] { lock.lock(); defer { lock.unlock() }; return stored }
}
final class Box: @unchecked Sendable { var value: Data? }

Task.detached {
    do { try await run() } catch { print("  FAIL \(error)"); failures += 1 }
    exit(failures == 0 ? 0 : 1)
}
dispatchMain()
