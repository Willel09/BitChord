#if os(macOS)
import AppKit
import Observation

/// Touch Bar for the Mac: now playing, transport, scrubber, like and volume.
///
/// One `NSTouchBar` owned here and set on `NSApp.touchBar`, so every window
/// that doesn't provide its own bar (a focused text field does) shows it.
/// State follows `PlaybackController` through Observation; the position, which
/// changes every tick, is polled twice a second instead. Macs without a Touch
/// Bar never ask for the bar, so nothing here runs a UI path for them.
@MainActor
final class MacTouchBarController: NSObject, NSTouchBarDelegate {
    static let shared = MacTouchBarController()

    private typealias ID = NSTouchBarItem.Identifier
    private static let nowPlayingID = ID("app.bitchord.tb.nowPlaying")
    private static let previousID = ID("app.bitchord.tb.previous")
    private static let playPauseID = ID("app.bitchord.tb.playPause")
    private static let nextID = ID("app.bitchord.tb.next")
    private static let scrubberID = ID("app.bitchord.tb.scrubber")
    private static let likeID = ID("app.bitchord.tb.like")
    private static let volumeID = ID("app.bitchord.tb.volume")
    private static let volumeSliderID = ID("app.bitchord.tb.volumeSlider")

    private static let green = NSColor(srgbRed: 0x1E / 255, green: 0xD7 / 255, blue: 0x60 / 255, alpha: 1)

    private weak var controller: PlaybackController?
    private weak var appModel: AppModel?
    private var installed = false
    private var bar: NSTouchBar?
    private var timer: Timer?

    private let artView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "BitChord")
    private let scrubber = NSSliderTouchBarItem(identifier: MacTouchBarController.scrubberID)
    private let volumeSlider = NSSliderTouchBarItem(identifier: MacTouchBarController.volumeSliderID)
    private var buttons: [ID: NSButtonTouchBarItem] = [:]
    private var volumePopover: NSPopoverTouchBarItem?

    private var artKey: String?
    private var artTask: Task<Void, Never>?
    private var seekWork: Task<Void, Never>?
    private var scrubbing = false
    private var scrubTrackID: String?
    private var sawTouchEvents = false
    private let openButton = NSButton(title: "", target: nil, action: nil)

    func install(controller: PlaybackController, appModel: AppModel) {
        guard !installed else { return }
        installed = true
        self.controller = controller
        self.appModel = appModel
        NSApplication.shared.isAutomaticCustomizeTouchBarMenuItemEnabled = true

        let bar = NSTouchBar()
        bar.delegate = self
        bar.customizationIdentifier = NSTouchBar.CustomizationIdentifier("app.bitchord.touchbar")
        let ids: [ID] = [Self.nowPlayingID, Self.previousID, Self.playPauseID, Self.nextID,
                         Self.scrubberID, Self.likeID, Self.volumeID]
        bar.defaultItemIdentifiers = ids
        bar.customizationAllowedItemIdentifiers = ids + [.flexibleSpace, .fixedSpaceSmall]
        self.bar = bar
        NSApplication.shared.touchBar = bar

        refreshState()
        observe()
    }

    // MARK: Items

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        let item = makeStaticItem(identifier)
        // Items are created lazily (the popover's slider only when opened), so
        // each starts from the current state rather than waiting for a change.
        if item != nil { refreshState() }
        return item
    }

    private func makeStaticItem(_ identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        switch identifier {
        case Self.nowPlayingID:
            let item = NSCustomTouchBarItem(identifier: identifier)
            artView.imageScaling = .scaleProportionallyUpOrDown
            artView.wantsLayer = true
            artView.layer?.cornerRadius = 4
            artView.layer?.masksToBounds = true
            artView.translatesAutoresizingMaskIntoConstraints = false
            artView.widthAnchor.constraint(equalToConstant: 30).isActive = true
            artView.heightAnchor.constraint(equalToConstant: 30).isActive = true
            titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
            titleLabel.textColor = .white
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true
            let stack = NSStackView(views: [artView, titleLabel])
            stack.orientation = .horizontal
            stack.spacing = 8
            // A transparent button over the stack: a real control, so VoiceOver
            // and the Touch Bar's own accessibility can press it.
            openButton.isTransparent = true
            openButton.target = self
            openButton.action = #selector(openPlayer)
            let container = NSView()
            stack.translatesAutoresizingMaskIntoConstraints = false
            openButton.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(stack)
            container.addSubview(openButton)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                openButton.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                openButton.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                openButton.topAnchor.constraint(equalTo: container.topAnchor),
                openButton.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            item.view = container
            item.customizationLabel = "Now Playing"
            updateOpenLabel()
            return item
        case Self.previousID:
            return button(identifier, symbol: "backward.fill", label: "Previous", action: #selector(previous))
        case Self.playPauseID:
            return button(identifier, symbol: "play.fill", label: "Play or Pause", action: #selector(playPause))
        case Self.nextID:
            return button(identifier, symbol: "forward.fill", label: "Next", action: #selector(next))
        case Self.likeID:
            return button(identifier, symbol: "heart", label: "Like", action: #selector(like))
        case Self.scrubberID:
            scrubber.slider.minValue = 0
            scrubber.slider.trackFillColor = Self.green
            scrubber.target = self
            scrubber.action = #selector(scrubbed)
            scrubber.customizationLabel = "Scrubber"
            scrubber.slider.setAccessibilityLabel("Playback position")
            return scrubber
        case Self.volumeSliderID:
            volumeSlider.slider.minValue = 0
            volumeSlider.slider.maxValue = 1
            volumeSlider.slider.trackFillColor = Self.green
            volumeSlider.target = self
            volumeSlider.action = #selector(volumeChanged)
            volumeSlider.slider.setAccessibilityLabel("Volume")
            return volumeSlider
        case Self.volumeID:
            let item = NSPopoverTouchBarItem(identifier: identifier)
            item.collapsedRepresentationImage = NSImage(systemSymbolName: "speaker.wave.2.fill",
                                                        accessibilityDescription: "Volume")
            let popBar = NSTouchBar()
            popBar.delegate = self
            popBar.defaultItemIdentifiers = [Self.volumeSliderID]
            item.popoverTouchBar = popBar
            item.showsCloseButton = true
            item.customizationLabel = "Volume"
            volumePopover = item
            return item
        default:
            return nil
        }
    }

    private func button(_ id: ID, symbol: String, label: String, action: Selector) -> NSButtonTouchBarItem {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let item = NSButtonTouchBarItem(identifier: id, image: image, target: self, action: action)
        item.customizationLabel = label
        item.view?.setAccessibilityLabel(label)
        buttons[id] = item
        return item
    }

    // MARK: Actions (same calls the menu commands and buttons use)

    @objc private func previous() { controller?.previous() }
    @objc private func next() { controller?.next() }
    @objc private func playPause() { controller?.togglePlayPause() }
    @objc private func like() { controller?.toggleLike() }

    @objc private func openPlayer() {
        NSApp.activate(ignoringOtherApps: true)
        appModel?.nowPlayingPresented = true
    }

    @objc private func volumeChanged() {
        controller?.volume = volumeSlider.slider.doubleValue
    }

    /// The slider fires continuously while a finger is down. Touch events say
    /// when it lifts; the seek is committed once, on release, and only if the
    /// track is still the one the drag started on. Without touch information
    /// (a mouse during customisation) a short idle debounce stands in.
    @objc private func scrubbed() {
        let target = scrubber.slider.doubleValue
        if !scrubbing {
            scrubbing = true
            scrubTrackID = controller?.current?.id
        }
        seekWork?.cancel()
        if let event = NSApp.currentEvent, event.type == .directTouch {
            sawTouchEvents = true
            if event.touches(matching: .touching, in: nil).isEmpty {
                commitSeek(target)
                return
            }
        }
        if !sawTouchEvents {
            seekWork = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                self?.commitSeek(target)
            }
        } else {
            // Safety net for a lost release: never leave the thumb frozen.
            seekWork = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                self?.scrubbing = false
                self?.scrubTrackID = nil
                self?.refreshPosition()
            }
        }
    }

    private func commitSeek(_ target: Double) {
        seekWork?.cancel()
        let sameTrack = scrubTrackID != nil && scrubTrackID == controller?.current?.id
        scrubbing = false
        scrubTrackID = nil
        if sameTrack, isSeekable { controller?.seek(to: target) }
        refreshPosition()
    }

    private var isSeekable: Bool {
        guard let c = controller, let cur = c.current else { return false }
        let live = c.dolbyRenderer != nil && c.nerd?.codec == "Live HLS"
        return c.duration > 0 && c.engineLoadedId == cur.id && !live
    }

    // MARK: State

    private func observe() {
        withObservationTracking {
            _ = controller?.current
            _ = controller?.isPlaying
            _ = controller?.isBuffering
            _ = controller?.canPlayNext
            _ = controller?.canPlayPrevious
            _ = controller?.isLiked
            _ = controller?.volume
            _ = controller?.engineLoadedId
            _ = controller?.duration
            // Position is polled while playing; while paused, observe it so an
            // outside seek still moves the thumb.
            if controller?.isPlaying != true { _ = controller?.position }
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refreshState()
                self?.observe()
            }
        }
    }

    private func tint(_ id: ID, symbol: String, color: NSColor, enabled: Bool) {
        guard let item = buttons[id] else { return }
        let config = NSImage.SymbolConfiguration(paletteColors: [color])
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.customizationLabel)?
            .withSymbolConfiguration(config)
        item.isEnabled = enabled
    }

    private func refreshState() {
        guard let c = controller else { return }
        let hasTrack = c.current != nil
        if let cur = c.current {
            titleLabel.stringValue = cur.artist.isEmpty ? cur.title : "\(cur.title) — \(cur.artist)"
        } else {
            titleLabel.stringValue = "BitChord"
        }
        updateOpenLabel()
        loadArtwork(c.current)
        updatePolling(playing: c.isPlaying || c.isBuffering)
        tint(Self.previousID, symbol: "backward.fill", color: .white, enabled: c.canPlayPrevious)
        tint(Self.nextID, symbol: "forward.fill", color: .white, enabled: c.canPlayNext)
        tint(Self.playPauseID, symbol: (c.isPlaying || c.isBuffering) ? "pause.fill" : "play.fill",
             color: .white, enabled: hasTrack)
        let liked = c.isLiked
        tint(Self.likeID, symbol: liked ? "heart.fill" : "heart",
             color: liked ? Self.green : .white, enabled: c.current?.videoId != nil)
        volumeSlider.slider.doubleValue = c.volume
        refreshPosition()
    }

    private func updateOpenLabel() {
        openButton.setAccessibilityLabel("Now Playing: \(titleLabel.stringValue). Open player")
    }

    /// The 0.5 s poll exists only while something is playing.
    private func updatePolling(playing: Bool) {
        if playing {
            guard timer == nil else { return }
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.bar?.isVisible != false else { return }
                    self.refreshPosition()
                }
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func refreshPosition() {
        guard let c = controller, !scrubbing else { return }
        let dur = max(c.duration, 0)
        scrubber.slider.maxValue = max(dur, 1)
        scrubber.slider.doubleValue = min(max(c.position, 0), max(dur, 1))
        scrubber.slider.isEnabled = isSeekable
    }

    private func loadArtwork(_ entry: QueueEntry?) {
        // Art can arrive after the track does (embedded covers fill in
        // asynchronously), so the key includes what art is present.
        let key = entry.map { "\($0.id)|\($0.artworkData?.count ?? -1)|\($0.thumbnailUrl ?? "")" } ?? ""
        guard key != artKey else { return }
        artKey = key
        artTask?.cancel()
        artView.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
        guard let entry else { return }
        if let data = entry.artworkData, let img = NSImage(data: data) {
            artView.image = img
            return
        }
        artTask = Task { @MainActor [weak self] in
            var image: NSImage?
            if let s = entry.thumbnailUrl {
                image = await ArtworkCache.shared.load(s)
            } else if let id = EmbeddedArtwork.trackId(of: entry),
                      let data = await EmbeddedArtwork.embeddedCoverData(id: id) {
                image = NSImage(data: data)
            }
            guard !Task.isCancelled, let image, self?.artKey == key else { return }
            self?.artView.image = image
        }
    }
}
#endif
