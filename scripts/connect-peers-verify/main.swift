import Foundation
import Network

// Two Connect peers over loopback, from the app's own session layer:
// pairing, resume, the same peer replacing its dead link, a quiet link
// surviving, cover messages, and the Bonjour counter paired devices react to.

var failures = 0
func check(_ label: String, _ ok: Bool) {
    if !ok { failures += 1 }
    print("  \(ok ? "ok  " : "FAIL") \(label)")
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

func wait(_ seconds: Double = 5, until condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > end { return false }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return true
}

func run() async throws {
    let port: UInt16 = 47999
    let storedKey = Box<Data?>(nil)
    let linkedTo = Box<String?>(nil)
    let serverLinks = Box<[ConnectLink]>([])
    let serverGot = Box<[ConnectMessage]>([])

    var configuration = ConnectListener.Configuration()
    configuration.port = port
    configuration.keyForPeer = { _ in storedKey.value }
    configuration.saveKey = { _, key in storedKey.value = key }
    configuration.isBusy = { id in linkedTo.value.map { $0 != id } ?? false }
    configuration.onPairingRequest = { _, _, decide in decide(true) }
    configuration.onSession = { link in
        link.onMessage = { message in serverGot.value = serverGot.value + [message] }
        linkedTo.value = link.peerHello.id
        link.startReading()
        serverLinks.value = serverLinks.value + [link]
    }
    let listener = ConnectListener(configuration: configuration)
    listener.start()

    // The counter, seen the way the app's browser sees it.
    let counters = Box<Set<String>>([])
    let browser = NWBrowser(for: .bonjourWithTXTRecord(type: ConnectProtocol.service, domain: nil), using: .tcp)
    browser.browseResultsChangedHandler = { results, _ in
        for result in results {
            guard case let .bonjour(txt) = result.metadata, txt["id"] == ConnectIdentity.id else { continue }
            counters.value = counters.value.union([txt["s"] ?? ""])
        }
    }
    browser.start(queue: .global())

    try await Task.sleep(for: .seconds(1))

    let greeting = try await ConnectDialer.greet(host: "127.0.0.1", port: port)
    check("a new peer is not known", greeting.peerHello.known == false)
    let clientKey = Box<Data?>(nil)
    let first = try await ConnectLink.pair(greeting: greeting, onCode: { _ in }, onPaired: { clientKey.value = $0 })
    check("pairing gives both sides the same key", await wait { storedKey.value != nil } && storedKey.value == clientKey.value)
    check("the listener has a session", await wait { serverLinks.value.count == 1 })
    first.startReading()

    // A second dial from the same device while the first link is up.
    let again = try await ConnectDialer.greet(host: "127.0.0.1", port: port)
    let second = try await ConnectLink.resume(greeting: again, key: clientKey.value!)
    check("the linked peer may dial again", await wait { serverLinks.value.count == 2 })
    let got = Box<[ConnectMessage]>([])
    let closed = Box(false)
    second.onMessage = { message in got.value = got.value + [message] }
    second.onClosed = { _ in closed.value = true }
    second.startReading()

    // Another device's link makes this one busy.
    linkedTo.value = "somebody-else"
    var busy = false
    do {
        let other = try await ConnectDialer.greet(host: "127.0.0.1", port: port)
        _ = try await ConnectLink.resume(greeting: other, key: clientKey.value!)
    } catch ConnectHandshakeError.busy {
        busy = true
    } catch {
        print("       \(error)")
    }
    check("a different peer is told busy", busy)
    linkedTo.value = ConnectIdentity.id

    let image = Data(repeating: 7, count: 1_500_000).base64EncodedString()
    second.send(ConnectCover(id: "PLabc", at: 5, data: image))
    check("a large cover reaches the listener", await wait {
        serverGot.value.contains { if case .cover(let c) = $0 { return c.data == image } else { return false } }
    })
    serverLinks.value.last?.send(ConnectCover(id: "PLabc", at: 6, data: image))
    check("a large cover reaches the dialler", await wait {
        got.value.contains { if case .cover(let c) = $0 { return c.data == image } else { return false } }
    })

    let quiet = Double(ProcessInfo.processInfo.environment["QUIET_SECONDS"] ?? "75") ?? 75
    print("       quiet for \(Int(quiet)) s…")
    try await Task.sleep(for: .seconds(quiet))
    serverLinks.value.last?.send(ConnectState(active: true, playing: false, positionMs: 0, durationMs: 1,
                                              volume: 1, repeatMode: .off, shuffle: false))
    check("a quiet link is still up", await wait {
        got.value.contains { if case .state = $0 { return true } else { return false } }
    } && !closed.value)

    listener.readvertise()
    check("a re-advertisement changes the counter a browser sees", await wait(10) {
        counters.value.contains("1")
    })

    second.close()
    listener.stop()
    browser.cancel()

    // Cover and dialling decisions.
    let mine = [ConnectCoverStamp(id: "a", at: 10, removed: false), ConnectCoverStamp(id: "b", at: 10, removed: false),
                ConnectCoverStamp(id: "c", at: 10, removed: true)]
    let theirs = [ConnectCoverStamp(id: "a", at: 9, removed: false), ConnectCoverStamp(id: "b", at: 11, removed: true),
                  ConnectCoverStamp(id: "c", at: 12, removed: false), ConnectCoverStamp(id: "d", at: 1, removed: false),
                  ConnectCoverStamp(id: "../x", at: 99, removed: false)]
    let plan = ConnectCoverPlan.make(mine: mine, theirs: theirs)
    check("newest wins: older ignored, newer and unknown fetched", plan.wanted == ["c", "d"])
    check("a newer removal is applied", plan.removals.map(\.id) == ["b"])

    check("a Mac dials a phone, never the reverse",
          ConnectAutoPolicy.shouldDial(myPlatform: "macOS", myId: "z", peerPlatform: "iOS", peerId: "a")
          && !ConnectAutoPolicy.shouldDial(myPlatform: "iOS", myId: "a", peerPlatform: "macOS", peerId: "z"))
    check("between equals exactly one dials",
          ConnectAutoPolicy.shouldDial(myPlatform: "iOS", myId: "a", peerPlatform: "iPadOS", peerId: "b")
          != ConnectAutoPolicy.shouldDial(myPlatform: "iPadOS", myId: "b", peerPlatform: "iOS", peerId: "a"))
}

Task {
    do { try await run() } catch {
        print("  FAIL \(error)")
        failures += 1
    }
    exit(failures == 0 ? 0 : 1)
}
dispatchMain()
