import Foundation
import BitChordShared
import Observation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// BitChord Connect's coordinator: discovery, pairing, the live session, and
/// the binding to `PlaybackController` that lets a connected device drive this
/// one and hand playback back and forth.
///
/// The manager is the only object that touches both worlds. The session layer
/// (`ConnectSession.swift`) knows nothing about playback, and the controller
/// knows nothing about sockets; everything cross-device is translated here.
///
/// Wired up with one line from `PlaybackController.init`:
/// `ConnectManager.shared.attach(controller: self)`.
@MainActor
@Observable
final class ConnectManager {
    static let shared = ConnectManager()

    // MARK: UI state

    struct Device: Identifiable, Equatable {
        let id: String
        var name: String
        var platform: String
        var form: String
        var paired: Bool
        var connected: Bool
        /// A Bonjour service to resolve at dial time, when the device is nearby.
        var serviceName: String?
        var domain: String?
        /// A manual address, when the user typed one.
        var host: String?
        var port: UInt16?
        /// Plays by itself and is only ever controlled.
        var isTV: Bool { form == "tv" }

        init(id: String, name: String, platform: String = "", form: String = "",
             paired: Bool = false, connected: Bool = false,
             serviceName: String? = nil, domain: String? = nil,
             host: String? = nil, port: UInt16? = nil) {
            self.id = id
            self.name = name
            self.platform = platform
            self.form = form
            self.paired = paired
            self.connected = connected
            self.serviceName = serviceName
            self.domain = domain
            self.host = host
            self.port = port
        }
    }

    struct PendingPairing: Equatable {
        let peerId: String
        let peerName: String
        let code: String
        /// true: a dialler is waiting for this device's yes; false: this device
        /// dialled and is waiting for the peer's yes.
        let incoming: Bool
        var withTV = false
    }

    private(set) var discoveredDevices: [Device] = []
    private(set) var pairedDevices: [Device] = []
    private(set) var connectedDevice: Device?
    private(set) var pendingPairing: PendingPairing?
    /// What the connected peer last said it is playing.
    private(set) var remoteState: ConnectState?
    /// True while this device handed playback to the peer and holds the remote.
    private(set) var isControllingRemote = false
    private(set) var lastError: String?
    /// The peer has been heard playing during this session, so a paused track
    /// is still worth showing.
    private(set) var remoteHasPlayed = false
    /// A control was sent and nothing came back: the peer is asleep (iOS
    /// suspends a paused app in the background).
    private(set) var remoteUnresponsive = false
    /// When `remoteState` came; `remotePositionMs` counts on from there.
    private(set) var remoteStateAt = Date()
    /// The peer's queue around what it plays.
    private(set) var remoteQueue: ConnectQueue?

    /// Lets devices on this network find and control this one. Persisted;
    /// defaults on for iPhone and iPad so a Mac or PC finds them immediately.
    var isDiscoverable: Bool {
        didSet {
            PlatformSettings.shared.putBoolean(key: "connect_discoverable", value: isDiscoverable)
            if isDiscoverable { startListener() } else { stopListener() }
        }
    }

    // MARK: Internals

    @ObservationIgnored private weak var controller: PlaybackController?
    @ObservationIgnored private var browser: ConnectBrowser?
    @ObservationIgnored private var listener: ConnectListener?
    @ObservationIgnored private var link: ConnectLink?
    @ObservationIgnored private var pendingTransport: ConnectTransport?
    @ObservationIgnored private var stateTimer: Timer?
    @ObservationIgnored private var pairingTimer: Timer?
    @ObservationIgnored private var pairingDecision: ((Bool) -> Void)?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var lastQueueRevision: UInt64 = 0
    @ObservationIgnored private var expectingDisconnect = false
    @ObservationIgnored private let linkedPeer = LockedID()
    @ObservationIgnored private var sentState: ConnectState?
    @ObservationIgnored private var sentQueueIndex = -1
    @ObservationIgnored private var statesReceived = 0
    @ObservationIgnored private var discovered: [String: String] = [:]
    @ObservationIgnored private var autoConnectTask: Task<Void, Never>?
    /// Devices the listener disconnected from; left alone until they connect
    /// by hand again.
    @ObservationIgnored private var heldOff: Set<String> = []
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var wasPlaying = false
    /// The link came up by itself, so a TV that appears may take its place.
    @ObservationIgnored private var linkIsAutomatic = false
    /// The listener chose to play here although a TV is linked.
    @ObservationIgnored private var prefersLocal = false
    @ObservationIgnored private var volumeTask: Task<Void, Never>?

    private struct PairedRecord: Codable {
        let id: String
        let name: String
        let platform: String
        let form: String
        /// A TV's last address, for networks that block Bonjour.
        var host: String?
        var port: UInt16?
    }

    private init() {
        #if os(iOS)
        let defaultDiscoverable = true
        #else
        let defaultDiscoverable = false
        #endif
        isDiscoverable = PlatformSettings.shared.getBoolean(
            key: "connect_discoverable", default: defaultDiscoverable
        )
        pairedDevices = loadPairedRecords().map { record in
            Device(id: record.id, name: record.name, platform: record.platform,
                   form: record.form, paired: true, connected: false,
                   host: record.host, port: record.port)
        }
    }

    // MARK: Lifecycle

    /// Binds the manager to the app's playback controller and starts discovery.
    /// Called once, from `PlaybackController.init`.
    func attach(controller: PlaybackController) {
        guard self.controller == nil else { return }
        self.controller = controller
        // After the first content, not during launch: this runs from
        // `PlaybackController.init`, before the first frame, and starting the
        // Bonjour browser and listener there was the largest piece of app
        // work on the main thread ahead of it. Nothing nearby needs this
        // device in the first second (LaunchReadiness also falls back at 2 s).
        Task { @MainActor [weak self] in
            await LaunchReadiness.shared.waitForContent()
            guard let self else { return }
            self.startBrowser()
            if self.isDiscoverable { self.startListener() }
            self.observeSystem()
            self.observePlayback()
        }
        // The state timer runs only while a link is open (`didConnect`): its
        // push needs one, and an always-on 1 Hz timer woke an idle app.
    }

    // MARK: Discovery

    private func startBrowser() {
        guard browser == nil else { return }
        let browser = ConnectBrowser()
        browser.onDevicesChanged = { [weak self] devices in
            Task { @MainActor in self?.mergeDiscovered(devices) }
        }
        browser.start()
        self.browser = browser
    }

    private func mergeDiscovered(_ devices: [ConnectDiscoveredDevice]) {
        discoveredDevices = devices.map { discovered in
            let record = pairedDevices.first { $0.id == discovered.id }
            return Device(
                id: discovered.id,
                name: discovered.name,
                platform: record?.platform ?? "",
                form: record?.form ?? "",
                paired: record != nil,
                connected: connectedDevice?.id == discovered.id,
                serviceName: discovered.serviceName,
                domain: discovered.domain
            )
        }
        // Paired rows gain a dialable address when their device is nearby.
        refreshPairedDevices()
        // Only an appearance or a changed counter is a reason to try again.
        let now = Dictionary(devices.map { ($0.id, $0.sequence) }, uniquingKeysWith: { first, _ in first })
        let changed = now.contains { discovered[$0.key] != $0.value }
        discovered = now
        if changed { scheduleAutoConnect() }
    }

    // MARK: Auto connect

    /// Connects to a nearby paired device without being asked. Event driven
    /// (discovery, foreground, wake, a dropped link), with a short bounded
    /// retry; it never starts a pairing.
    private func scheduleAutoConnect() {
        autoConnectTask?.cancel()
        guard link == nil || mayMoveToTV else { return }
        autoConnectTask = Task { [weak self] in
            for delay in [0.3, 3.0, 15.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self, self.link == nil || self.mayMoveToTV else { return }
                await self.autoConnectOnce()
            }
        }
    }

    /// An idle link nobody asked for gives way to a paired TV with BitChord open.
    private var mayMoveToTV: Bool {
        guard link != nil, linkIsAutomatic, connectedDevice?.isTV == false, !isControllingRemote,
              remoteState?.playing != true, controller?.isPlaying != true else { return false }
        return pairedDevices.contains { $0.isTV && $0.serviceName != nil && !heldOff.contains($0.id) }
    }

    private func autoConnectOnce() async {
        #if os(iOS)
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        guard connectTask == nil, pendingPairing == nil else { return }
        let moving = link != nil
        // A TV first: BitChord is only there while it is open on the screen.
        let candidates = pairedDevices.sorted { $0.isTV && !$1.isTV }.filter {
            ($0.serviceName != nil || (!moving && $0.isTV && $0.host != nil)) && !heldOff.contains($0.id)
                && (!moving || $0.isTV)
                && ConnectAutoPolicy.shouldDial(myPlatform: ConnectIdentity.platform, myId: ConnectIdentity.id,
                                                peerPlatform: $0.platform, peerId: $0.id)
        }
        for device in candidates where (link == nil || mayMoveToTV) && connectTask == nil {
            let task = Task { [weak self] in
                await self?.performConnect(to: device, automatic: true)
                self?.connectTask = nil
            }
            connectTask = task
            await task.value
        }
    }

    // MARK: System events

    private func observeSystem() {
        let center = NotificationCenter.default
        #if os(iOS)
        let active = UIApplication.didBecomeActiveNotification
        #else
        let active = NSApplication.didBecomeActiveNotification
        #endif
        observers.append(center.addObserver(forName: active, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if let listener = self.listener, !listener.isAlive, self.pendingPairing == nil {
                    self.stopListener()
                    self.startListener()
                } else {
                    self.listener?.readvertise()
                }
                self.listenToTV(true)
                self.scheduleAutoConnect()
            }
        })
        #if os(iOS)
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.listenToTV(false) }
        })
        #endif
        #if os(macOS)
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // A socket from before the sleep cannot be trusted.
                if self.link != nil { self.link?.close(reason: "") }
                self.scheduleAutoConnect()
            }
        })
        #endif
        observers.append(center.addObserver(forName: .playlistCoverChanged, object: nil, queue: .main) { [weak self] note in
            let id = note.userInfo?["playlistId"] as? String
            let remote = note.userInfo?["remote"] as? Bool ?? false
            Task { @MainActor in
                guard let id, !remote else { return }
                self?.sendCover(id)
            }
        })
    }

    /// Pushes a play, pause or track change at once (the peer must hear about a
    /// pause before iOS suspends this app), and tells unconnected paired
    /// devices when music starts here.
    private func observePlayback() {
        guard let controller else { return }
        withObservationTracking {
            _ = controller.isPlaying
            _ = controller.current?.id
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, let controller = self.controller else { return }
                let started = controller.isPlaying && !self.wasPlaying
                self.wasPlaying = controller.isPlaying
                if self.link != nil {
                    // Music started here: this device is no longer the remote.
                    if started { self.stopControlling() }
                    self.pushStateIfNeeded()
                } else if started {
                    self.listener?.readvertise()
                    self.scheduleAutoConnect()
                }
                self.observePlayback()
            }
        }
    }

    // MARK: Listening

    private func startListener() {
        guard listener == nil else { return }
        var configuration = ConnectListener.Configuration()
        configuration.keyForPeer = { [weak self] peerId in
            self?.pairingKey(for: peerId)
        }
        configuration.saveKey = { [weak self] hello, key in
            Task { @MainActor in self?.didPair(hello: hello, key: key) }
        }
        configuration.isBusy = { [linkedPeer] peerId in
            linkedPeer.get().map { $0 != peerId } ?? false
        }
        configuration.onPairingRequest = { [weak self] hello, code, decision in
            Task { @MainActor in self?.showIncomingPairing(hello: hello, code: code, decision: decision) }
        }
        configuration.onSession = { [weak self] link in
            Task { @MainActor in self?.didConnect(link: link) }
        }
        configuration.onError = { [weak self] message in
            Task { @MainActor in self?.lastError = message }
        }
        let listener = ConnectListener(configuration: configuration)
        listener.start()
        self.listener = listener
    }

    private func stopListener() {
        listener?.stop()
        listener = nil
    }

    // MARK: Connecting out

    func connect(to device: Device) {
        guard connectTask == nil else { return }
        autoConnectTask?.cancel()
        lastError = nil
        heldOff.remove(device.id)
        connectTask = Task { [weak self] in
            guard let self else { return }
            await self.performConnect(to: device)
            self.connectTask = nil
        }
    }

    func connectManual(host: String, port: UInt16) {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastError = String(localized: "Enter the device's address")
            return
        }
        connect(to: Device(
            id: "manual-\(trimmed)", name: trimmed, platform: "", form: "",
            paired: false, connected: false, host: trimmed, port: port
        ))
    }

    private func performConnect(to device: Device, automatic: Bool = false) async {
        var host = device.host
        var port = device.port ?? ConnectProtocol.defaultPort
        if let serviceName = device.serviceName {
            let resolved = await ConnectServiceResolver.resolve(
                name: serviceName,
                type: ConnectProtocol.service,
                domain: device.domain ?? "local"
            )
            host = resolved.host ?? host
            if let resolvedPort = resolved.port { port = resolvedPort }
        }
        guard let host else {
            if automatic { return }
            lastError = device.serviceName != nil
                ? String(localized: "Could not find \(device.name) on this network")
                : String(localized: "\(device.name) is not nearby; enter its address manually")
            return
        }

        do {
            let greeting = try await ConnectDialer.greet(host: host, port: port)
            if automatic, greeting.peerHello.id != device.id || greeting.peerHello.known != true
                || pairingKey(for: greeting.peerHello.id) == nil {
                greeting.transport.close(reason: "bye")
                return
            }
            pendingTransport = greeting.transport
            let link: ConnectLink
            if let key = pairingKey(for: greeting.peerHello.id), greeting.peerHello.known == true {
                do {
                    link = try await ConnectLink.resume(greeting: greeting, key: key)
                } catch ConnectHandshakeError.unpaired where !automatic {
                    // The peer lost our key; pair again from scratch.
                    link = try await pairFlow(greeting: greeting)
                }
            } else {
                link = try await pairFlow(greeting: greeting)
            }
            pendingTransport = nil
            pendingPairing = nil
            // The peer may have dialled us while this handshake ran.
            if automatic, self.link != nil, !(device.isTV && mayMoveToTV) {
                link.close(reason: "bye")
                return
            }
            didConnect(link: link, host: host, port: port, automatic: automatic)
        } catch {
            pendingTransport = nil
            pendingPairing = nil
            if !automatic { lastError = String(describing: error) }
        }
    }

    /// The dialler's pairing flow: show the code, wait for the peer's yes.
    private func pairFlow(greeting: ConnectGreeting) async throws -> ConnectLink {
        try await ConnectLink.pair(
            greeting: greeting,
            onCode: { [weak self] code in
                Task { @MainActor in
                    self?.pendingPairing = PendingPairing(
                        peerId: greeting.peerHello.id,
                        peerName: greeting.peerHello.name,
                        code: code,
                        incoming: false,
                        withTV: greeting.peerHello.form == "tv"
                    )
                }
            },
            onPaired: { [weak self] key in
                Task { @MainActor in self?.didPair(hello: greeting.peerHello, key: key) }
            }
        )
    }

    func cancelPairing() {
        if pendingPairing?.incoming == true {
            finishPairing(accepted: false)
        }
        pendingPairing = nil
        pendingTransport?.close(reason: "cancelled")
        pendingTransport = nil
    }

    // MARK: Pairing decisions (incoming)

    private func showIncomingPairing(hello: ConnectHello, code: String,
                                     decision: @escaping (Bool) -> Void) {
        pendingPairing = PendingPairing(
            peerId: hello.id, peerName: hello.name, code: code, incoming: true
        )
        pairingDecision = decision
        pairingTimer?.invalidate()
        // The dialler gives up after 95 seconds; answer false a little sooner.
        pairingTimer = Timer.scheduledTimer(withTimeInterval: 90, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finishPairing(accepted: false) }
        }
    }

    func acceptPairing() {
        finishPairing(accepted: true)
    }

    func declinePairing() {
        finishPairing(accepted: false)
    }

    private func finishPairing(accepted: Bool) {
        pairingTimer?.invalidate()
        pairingTimer = nil
        pendingPairing = nil
        let decision = pairingDecision
        pairingDecision = nil
        decision?(accepted)
    }

    // MARK: Session up and down

    private func didPair(hello: ConnectHello, key: Data) {
        savePairingKey(key, for: hello.id)
        var records = loadPairedRecords()
        records.removeAll { $0.id == hello.id }
        records.append(PairedRecord(
            id: hello.id, name: hello.name, platform: hello.platform, form: hello.form
        ))
        storePairedRecords(records)
        refreshPairedDevices()
    }

    private func didConnect(link newLink: ConnectLink, host: String? = nil, port: UInt16? = nil,
                            automatic: Bool = true) {
        link?.close(reason: "replaced")
        link = newLink
        linkedPeer.set(newLink.peerHello.id)
        autoConnectTask?.cancel()
        sentState = nil
        sentQueueIndex = -1
        remoteHasPlayed = false
        remoteUnresponsive = false
        linkIsAutomatic = automatic
        prefersLocal = false
        let hello = newLink.peerHello
        connectedDevice = Device(
            id: hello.id, name: hello.name, platform: hello.platform, form: hello.form,
            paired: pairingKey(for: hello.id) != nil, connected: true,
            host: host, port: port
        )
        // A TV is never told what plays here, so nothing ticks for it.
        if connectedDevice?.isTV == true { stopStateTimer() } else { startStateTimer() }
        remoteState = nil
        remoteQueue = nil
        isControllingRemote = false
        pendingPairing = nil
        lastError = nil

        newLink.onMessage = { [weak self] message in
            Task { @MainActor in self?.handle(message: message) }
        }
        // Only the active link may tear the session down: a replaced link's
        // close lands on the main actor after its successor is installed, and
        // used to clear the successor and stop its state timer.
        newLink.onClosed = { [weak self, weak newLink] reason in
            Task { @MainActor in
                guard let self, let closing = newLink, closing === self.link else { return }
                self.didDisconnect(reason: reason)
            }
        }
        newLink.startReading()
        newLink.send(ConnectDeviceInfo(name: ConnectIdentity.name))
        pushQueue()
        if newLink.peerHello.app == ConnectIdentity.app {
            newLink.send(ConnectCoverIndex(entries: PlaylistCovers.shared.stamps()))
        }
        refreshConnectedFlags()
        refreshPairedDevices()
    }

    private func didDisconnect(reason: String) {
        guard link != nil || connectedDevice != nil else { return }
        link = nil
        stopStateTimer()
        linkedPeer.set(nil)
        connectedDevice = nil
        remoteState = nil
        remoteQueue = nil
        isControllingRemote = false
        if expectingDisconnect {
            expectingDisconnect = false
        } else if !reason.isEmpty {
            lastError = String(localized: "Disconnected: \(ConnectHandshakeError.shown(reason))")
        }
        refreshConnectedFlags()
        refreshPairedDevices()
        scheduleAutoConnect()
    }

    func disconnect() {
        if let id = connectedDevice?.id { heldOff.insert(id) }
        autoConnectTask?.cancel()
        // Tells an Apple peer this was on purpose, so it does not dial back.
        if link?.peerHello.app == ConnectIdentity.app {
            link?.send(ConnectError(code: "disconnect"))
        }
        link?.close(reason: "bye")
        link = nil
        stopStateTimer()
        linkedPeer.set(nil)
        connectedDevice = nil
        remoteState = nil
        remoteQueue = nil
        isControllingRemote = false
        refreshConnectedFlags()
        refreshPairedDevices()
    }

    // MARK: Incoming messages

    private func handle(message: ConnectMessage) {
        switch message {
        case .state(let state):
            remoteState = state
            remoteStateAt = Date()
            statesReceived += 1
            remoteUnresponsive = false
            if connectedDevice?.isTV == true { lastError = nil }
            if state.playing { remoteHasPlayed = true }
            // Music is on the TV and not here: this device is its remote.
            if state.playing, connectedDevice?.isTV == true, !prefersLocal, controller?.isPlaying != true {
                isControllingRemote = true
            }
        case .queue(let queue):
            remoteQueue = queue
        case .control(let control):
            apply(control: control)
        case .load(let load):
            apply(load: load)
        case .release(let release):
            apply(release: release)
        case .deviceInfo(let info):
            connectedDevice?.name = info.name
            if connectedDevice?.isTV == true, let host = info.host, let port = info.port.flatMap(UInt16.init(exactly:)) {
                rememberAddress(host: host, port: port)
            }
            refreshConnectedFlags()
        case .error(let error) where error.code == "disconnect":
            if let id = connectedDevice?.id { heldOff.insert(id) }
            expectingDisconnect = true
        case .error(let error):
            statesReceived += 1
            lastError = ConnectHandshakeError.shown(error.message ?? error.code)
        case .coverIndex(let index):
            let plan = ConnectCoverPlan.make(mine: PlaylistCovers.shared.stamps(), theirs: index.entries)
            for removal in plan.removals {
                PlaylistCovers.shared.applyRemote(nil, for: removal.id, at: removal.at)
            }
            if !plan.wanted.isEmpty { link?.send(ConnectCoverRequest(ids: plan.wanted)) }
        case .coverRequest(let request):
            request.ids.forEach(sendCover)
        case .cover(let cover):
            var data: Data?
            if let encoded = cover.data {
                guard let decoded = Data(base64Encoded: encoded) else { break }
                data = decoded
            }
            PlaylistCovers.shared.applyRemote(data, for: cover.id, at: cover.at)
        case .ping, .pong, .hello, .pairOffer, .ready:
            break
        }
    }

    /// A remote Control drives this device's transport directly.
    private func apply(control: ConnectControl) {
        guard let controller else { return }
        switch ConnectControlAction(rawValue: control.action) {
        case .play:
            if !controller.isPlaying { controller.togglePlayPause() }
        case .pause:
            if controller.isPlaying || controller.isBuffering { controller.pausePlayback() }
        case .seek:
            if let positionMs = control.positionMs {
                controller.seek(to: Double(positionMs) / 1000)
            }
        case .next:
            controller.next()
        case .previous:
            controller.previous()
        case .jump:
            if let index = control.index, controller.queue.indices.contains(index),
               control.id == nil || controller.queue[index].id == control.id {
                controller.play(controller.queue, at: index)
            } else if let id = control.id,
                      let index = controller.queue.firstIndex(where: { $0.id == id }) {
                controller.play(controller.queue, at: index)
            }
        case .volume:
            if let volume = control.volume {
                controller.volume = min(max(volume, 0), 1)
            }
        case .repeatMode:
            if let repeatMode = control.repeatMode {
                controller.repeatMode = playRepeatMode(repeatMode)
            }
        case .shuffle:
            if let shuffle = control.shuffle, controller.shuffleEnabled != shuffle {
                controller.toggleShuffle()
            }
        case .autoplay:
            if let autoplay = control.autoplay, controller.autoplayEnabled != autoplay {
                controller.autoplayEnabled = autoplay
                AppSettings.shared.setAutoplay(value: autoplay)
            }
        case .stop:
            controller.pausePlayback()
        case .queueAdd, .queueRemove, .queueMove, nil:
            break
        }
        sentState = nil
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.pushStateIfNeeded()
        }
    }

    /// A Load handoff: the peer stops being the speaker and this device plays
    /// the handed-off queue at the handed-off position.
    private func apply(load: ConnectLoad) {
        guard let controller else { return }
        let entries = load.tracks.compactMap { track -> QueueEntry? in
            guard ConnectProtocol.isPortable(track.id) else { return nil }
            return QueueEntry.youtube(
                videoId: track.id,
                title: track.title,
                artist: track.artist ?? "",
                thumbnailUrl: track.thumbnail,
                durationText: track.durationMs.map { QueueEntry.formatDuration(Double($0) / 1000) },
                albumName: track.album,
                artistId: track.artistId,
                albumId: track.albumId,
                isExplicit: track.explicit
            )
        }
        guard !entries.isEmpty else {
            link?.send(ConnectError(code: "unplayable", message: "None of those tracks can play here"))
            return
        }
        let index = min(max(load.index, 0), entries.count - 1)
        isControllingRemote = false
        controller.play(entries, at: index, installSynchronously: true)
        if let repeatMode = load.repeatMode {
            controller.repeatMode = playRepeatMode(repeatMode)
        }
        if let shuffle = load.shuffle, controller.shuffleEnabled != shuffle {
            controller.toggleShuffle()
        }
        // play() starts the load from the top; re-issue it with the handed-off
        // position. loadCurrent supersedes the in-flight load by generation, and
        // preservePlaybackIntent sits the track paused once it finishes loading
        // when the handoff was paused. playingIndex is read back because play()
        // may have reordered the queue for shuffle.
        controller.loadCurrent(
            controller.playingIndex,
            startAt: Double(load.positionMs) / 1000,
            refreshAutoplay: false,
            preservePlaybackIntent: !load.playing
        )
        isControllingRemote = false
        remoteState = nil
        remoteQueue = nil
    }

    /// A Release: the peer took the music back; this device stops being the
    /// speaker.
    private func apply(release: ConnectRelease) {
        guard let controller else { return }
        if controller.isPlaying || controller.isBuffering {
            controller.pausePlayback()
        }
        if release.stop == true {
            controller.seek(to: 0)
        }
        isControllingRemote = false
    }

    // MARK: Outgoing control and handoff

    func sendControl(_ action: ConnectControlAction, positionMs: Int? = nil, id: String? = nil,
                     index: Int? = nil, volume: Double? = nil, repeatMode: ConnectRepeat? = nil,
                     shuffle: Bool? = nil, autoplay: Bool? = nil, to: Int? = nil,
                     tracks: [ConnectTrack]? = nil, next: Bool? = nil) {
        guard let link else { return }
        link.send(ConnectControl(
            action: action, positionMs: positionMs, id: id, index: index,
            volume: volume, repeatMode: repeatMode, shuffle: shuffle, autoplay: autoplay,
            to: to, tracks: tracks, next: next
        ))
        expectAnswer(from: link)
    }

    private func expectAnswer(from link: ConnectLink) {
        // One-shot check that somebody is listening.
        let before = statesReceived
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.link === link, self.statesReceived == before else { return }
            // A TV always answers; silence is a socket that died while this
            // device slept.
            if self.connectedDevice?.isTV == true { link.close(reason: "") } else { self.remoteUnresponsive = true }
        }
    }

    // MARK: A TV

    /// Tells a linked TV whether to send updates. Coming back also proves the
    /// link still works.
    private func listenToTV(_ on: Bool) {
        guard let link, connectedDevice?.isTV == true else { return }
        link.send(ConnectListen(on: on))
        if on { expectAnswer(from: link) }
    }

    /// The peer's playhead at `date`.
    func remotePositionMs(at date: Date = Date()) -> Int {
        remoteState.map { ConnectClock.positionMs($0, receivedAt: remoteStateAt, now: date) } ?? 0
    }

    /// Songs picked in the app play on the linked TV from now on. What plays
    /// here moves there.
    func startControllingTV(controller: PlaybackController) {
        guard connectedDevice?.isTV == true else { return }
        prefersLocal = false
        if controller.isPlaying || controller.isBuffering, controller.current.map({ ConnectProtocol.isPortable($0.id) }) == true {
            handoffToConnectedDevice(controller: controller)
        } else {
            isControllingRemote = true
        }
    }

    /// Songs play on this device again; the TV keeps what it has.
    func stopControlling() {
        prefersLocal = true
        isControllingRemote = false
    }

    /// Takes "play these" and "add to queue" presses while a TV is being
    /// controlled. False plays them here.
    func takes(_ press: PartyPress) -> Bool {
        guard isControllingRemote, let link, connectedDevice?.isTV == true else { return false }
        switch press {
        case .play(let entries, let index, let shuffled):
            guard let load = ConnectPick.load(entries.map(connectTrack), at: index,
                                              shuffled: shuffled || remoteState?.shuffle == true,
                                              anyStart: shuffled) else { return false }
            link.send(load)
            expectAnswer(from: link)
            return true
        case .add(let entries, let next):
            let tracks = entries.map(connectTrack).filter { ConnectProtocol.isPortable($0.id) }
            guard !tracks.isEmpty else { return false }
            sendControl(.queueAdd, tracks: Array(tracks.prefix(ConnectPick.limit)), next: next)
            return true
        case .transport, .seek, .next, .previous, .ended:
            return false
        }
    }

    /// The slider moves far more often than the peer needs to hear.
    func setRemoteVolume(_ volume: Double) {
        volumeTask?.cancel()
        volumeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.sendControl(.volume, volume: volume)
        }
    }

    private func rememberAddress(host: String, port: UInt16) {
        guard let id = connectedDevice?.id else { return }
        var records = loadPairedRecords()
        guard let index = records.firstIndex(where: { $0.id == id }),
              records[index].host != host || records[index].port != port else { return }
        records[index].host = host
        records[index].port = port
        storePairedRecords(records)
        refreshPairedDevices()
    }

    private func sendCover(_ id: String) {
        guard let link, link.peerHello.app == ConnectIdentity.app,
              let stamp = PlaylistCovers.shared.stamp(for: id) else { return }
        var encoded: String?
        if !stamp.removed {
            guard let data = PlaylistCovers.shared.data(for: id) else { return }
            encoded = data.base64EncodedString()
        }
        link.send(ConnectCover(id: stamp.id, at: stamp.at, data: encoded))
    }

    /// "Play this there": sends the current queue window and position to the
    /// connected device, then stops being the speaker.
    func handoffToConnectedDevice(controller: PlaybackController) {
        guard let link, let current = controller.current else { return }
        let queue = controller.queue
        let index = controller.playingIndex
        guard queue.indices.contains(index) else { return }
        let wasPlaying = controller.isPlaying
        let positionMs = Int(controller.playbackPosition * 1000)
        let lower = max(0, index - ConnectProtocol.queueBehind)
        let upper = min(queue.count, index + ConnectProtocol.queueAhead)
        let window = Array(queue[lower..<upper])
        link.send(ConnectLoad(
            tracks: window.map(connectTrack),
            index: index - lower,
            positionMs: positionMs,
            playing: wasPlaying,
            repeatMode: connectRepeat(controller.repeatMode),
            shuffle: controller.shuffleEnabled
        ))
        if controller.isPlaying || controller.isBuffering {
            controller.pausePlayback()
        }
        prefersLocal = false
        isControllingRemote = true
        remoteStateAt = Date()
        // Immediate banner content until the peer's own State frames arrive.
        remoteState = ConnectState(
            active: true,
            playing: wasPlaying,
            track: connectTrack(current),
            positionMs: positionMs,
            durationMs: Int(controller.duration * 1000),
            volume: controller.volume,
            repeatMode: connectRepeat(controller.repeatMode),
            shuffle: controller.shuffleEnabled
        )
    }

    /// "Play this here": takes the music back from the connected device. If the
    /// peer was playing something this device did not hand off, that queue is
    /// loaded here from the Queue frames the peer pushed; otherwise this
    /// device's own paused queue resumes where the peer left it.
    func takeBackPlayback(controller: PlaybackController) {
        guard let link else { return }
        // Before anything plays, or a linked TV would take the press.
        stopControlling()
        // An Apple peer just pauses and keeps its place.
        link.send(ConnectRelease(stop: link.peerHello.app == ConnectIdentity.app || connectedDevice?.isTV == true ? nil : true))
        let remotePosition = remotePositionMs()
        if let state = remoteState, let track = state.track,
           controller.current?.id != track.id {
            // The peer's track, wherever it has got to in the last queue sent.
            var tracks = remoteQueue?.tracks ?? []
            if !tracks.contains(where: { $0.id == track.id }) { tracks = [track] }
            let entries = tracks.compactMap { connectTrack -> QueueEntry? in
                guard ConnectProtocol.isPortable(connectTrack.id) else { return nil }
                return QueueEntry.youtube(
                    videoId: connectTrack.id,
                    title: connectTrack.title,
                    artist: connectTrack.artist ?? "",
                    thumbnailUrl: connectTrack.thumbnail,
                    durationText: connectTrack.durationMs.map {
                        QueueEntry.formatDuration(Double($0) / 1000)
                    },
                    albumName: connectTrack.album,
                    artistId: connectTrack.artistId,
                    albumId: connectTrack.albumId,
                    isExplicit: connectTrack.explicit
                )
            }
            if !entries.isEmpty {
                let index = entries.firstIndex { $0.id == track.id } ?? 0
                controller.play(entries, at: index, installSynchronously: true)
                controller.loadCurrent(
                    controller.playingIndex,
                    startAt: Double(remotePosition) / 1000,
                    refreshAutoplay: false,
                    preservePlaybackIntent: !state.playing
                )
                isControllingRemote = false
                remoteState = nil
                remoteQueue = nil
                return
            }
        }
        // Our own queue is still loaded from before the handoff: resume it where
        // the peer's State says the music got to.
        if let state = remoteState, let track = state.track,
           controller.current?.id == track.id {
            controller.restoredStart = (track.id, Double(remotePosition) / 1000)
            // Already loaded here: move the playhead instead.
            if controller.duration > 1 { controller.seek(to: Double(remotePosition) / 1000) }
        }
        if controller.current != nil, !controller.isPlaying {
            controller.togglePlayPause()
        }
        isControllingRemote = false
        remoteState = nil
        remoteQueue = nil
    }

    // MARK: State push

    private func stopStateTimer() {
        stateTimer?.invalidate()
        stateTimer = nil
    }

    private func startStateTimer() {
        stateTimer?.invalidate()
        stateTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pushStateIfNeeded() }
        }
        stateTimer?.tolerance = 0.2
    }

    /// The speaker pushes State every second and Queue when it changes, so the
    /// remote's playhead and list stay live.
    private func pushStateIfNeeded() {
        guard let link, let controller, let connectedDevice, !connectedDevice.isTV else { return }
        guard !isControllingRemote else { return }
        guard let current = controller.current else { return }
        let state = ConnectState(
            active: true,
            playing: controller.isPlaying,
            buffering: controller.isBuffering ? true : nil,
            track: connectTrack(current),
            positionMs: Int(controller.playbackPosition * 1000),
            durationMs: Int(controller.duration * 1000),
            volume: controller.volume,
            repeatMode: connectRepeat(controller.repeatMode),
            shuffle: controller.shuffleEnabled,
            rate: controller.playbackRate == 1 ? nil : controller.playbackRate
        )
        // A paused player sends nothing: no heartbeats while nothing moves.
        if controller.queueEditRevision != lastQueueRevision || controller.playingIndex != sentQueueIndex {
            pushQueue()
        }
        guard state.playing || state.buffering == true || state != sentState else { return }
        sentState = state
        link.send(state)
    }

    private func pushQueue() {
        guard let link, let controller, connectedDevice?.isTV != true else { return }
        let queue = controller.queue
        guard !queue.isEmpty else { return }
        let index = min(controller.playingIndex, queue.count - 1)
        let lower = max(0, index - ConnectProtocol.queueBehind)
        let upper = min(queue.count, index + ConnectProtocol.queueAhead)
        let window = Array(queue[lower..<upper])
        link.send(ConnectQueue(tracks: window.map(connectTrack), index: index - lower))
        lastQueueRevision = controller.queueEditRevision
        sentQueueIndex = controller.playingIndex
    }

    // MARK: Paired devices

    func unpair(_ device: Device) {
        clearPairingKey(for: device.id)
        var records = loadPairedRecords()
        records.removeAll { $0.id == device.id }
        storePairedRecords(records)
        if connectedDevice?.id == device.id {
            disconnect()
        }
        refreshPairedDevices()
        refreshConnectedFlags()
    }

    private func refreshPairedDevices() {
        pairedDevices = loadPairedRecords().map { record in
            let nearby = discoveredDevices.first { $0.id == record.id }
            return Device(
                id: record.id, name: record.name, platform: record.platform, form: record.form,
                paired: true, connected: connectedDevice?.id == record.id,
                serviceName: nearby?.serviceName, domain: nearby?.domain,
                host: record.host, port: record.port
            )
        }
    }

    private func refreshConnectedFlags() {
        let connectedID = connectedDevice?.id
        discoveredDevices = discoveredDevices.map { device in
            var device = device
            device.connected = device.id == connectedID
            return device
        }
        pairedDevices = pairedDevices.map { device in
            var device = device
            device.connected = device.id == connectedID
            return device
        }
    }

    // MARK: Persistence

    nonisolated private func pairingKey(for peerId: String) -> Data? {
        guard let base64 = Keychain.get(connectPairingKeychainPrefix + peerId) else { return nil }
        return Data(base64Encoded: base64)
    }

    nonisolated private func savePairingKey(_ key: Data, for peerId: String) {
        Keychain.put(connectPairingKeychainPrefix + peerId, key.base64EncodedString())
    }

    nonisolated private func clearPairingKey(for peerId: String) {
        Keychain.clear(connectPairingKeychainPrefix + peerId)
    }

    private func loadPairedRecords() -> [PairedRecord] {
        guard let data = UserDefaults.standard.data(forKey: connectPairedRecordsKey),
              let records = try? JSONDecoder().decode([PairedRecord].self, from: data) else {
            return []
        }
        return records
    }

    private func storePairedRecords(_ records: [PairedRecord]) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        UserDefaults.standard.set(data, forKey: connectPairedRecordsKey)
    }

    // MARK: Mapping

    private func connectTrack(_ entry: QueueEntry) -> ConnectTrack {
        ConnectTrack(
            id: entry.id,
            title: entry.title,
            artist: entry.artist.isEmpty ? nil : entry.artist,
            artistId: entry.artistId,
            album: entry.albumName,
            albumId: entry.albumId,
            durationMs: entry.durationText.flatMap(parseDurationMs),
            thumbnail: entry.thumbnailUrl,
            explicit: entry.isExplicit,
            video: entry.isVideo ? true : nil
        )
    }

    /// `QueueEntry` keeps durations as text; the wire wants milliseconds.
    private func parseDurationMs(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var seconds = 0
        for part in parts {
            guard let value = Int(part) else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds * 1000
    }

    private func playRepeatMode(_ repeatMode: ConnectRepeat) -> PlaybackController.RepeatMode {
        switch repeatMode {
        case .off: return .off
        case .all: return .all
        case .one: return .one
        }
    }

    private func connectRepeat(_ mode: PlaybackController.RepeatMode) -> ConnectRepeat {
        switch mode {
        case .off: return .off
        case .all: return .all
        case .one: return .one
        }
    }
}

/// The linked peer's id, lock-protected for the listener queue to read while
/// the manager lives on the main actor.
private final class LockedID: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func get() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: String?) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

// File-scope rather than static on the manager: the nonisolated Keychain
// helpers read these from the listener's queue, and a static property on a
// @MainActor class is main-actor-isolated.
private let connectPairedRecordsKey = "connect.pairedDevices"
private let connectPairingKeychainPrefix = "connect.pairing."
