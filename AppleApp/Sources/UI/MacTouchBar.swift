#if os(macOS)
import AppKit
import BitChordShared
import Observation

/// Touch Bar for the Mac: now playing, transport, scrubber, like and volume.
///
/// One `NSTouchBar` owned here, set on `NSApp.touchBar` and on each main-capable
/// window. State follows `PlaybackController` through
/// Observation; the position and the synced lyric line, which change with the
/// clock, are polled at 4 Hz only while playing and while the bar is visible.
/// The label shows the current synced lyric line (the same `PreparedLyrics`
/// timeline the Now Playing lyric strip uses), else "Title — Artist". Macs
/// without a Touch Bar never ask for the bar, so nothing here runs a UI path.
/// A one-line label that clips to its width and, when the text is longer,
/// glides back and forth so the whole line can be read.
private final class MarqueeLabel: NSView {
    private final class CenteredTextCell: NSTextFieldCell {
        override func drawingRect(forBounds rect: NSRect) -> NSRect {
            guard let font else { return super.drawingRect(forBounds: rect) }
            // Center the font's line box inside the full-height field.
            let lineHeight = ceil(font.ascender - font.descender + font.leading)
            return super.drawingRect(forBounds: rect.insetBy(dx: 0, dy: (rect.height - lineHeight) / 2))
        }
    }

    private let label = NSTextField(labelWithString: "")
    private let horizontalMask = CALayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        horizontalMask.backgroundColor = NSColor.black.cgColor
        layer?.mask = horizontalMask
        label.cell = CenteredTextCell(textCell: "")
        label.isEditable = false
        label.isSelectable = false
        label.isBordered = false
        label.drawsBackground = false
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.cell?.usesSingleLineMode = true
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 1
        label.wantsLayer = true
        addSubview(label)
        lyricLine.font = label.font ?? lyricLine.font
        lyricLine.isHidden = true
        addSubview(lyricLine)
    }

    private let lyricLine = TouchBarLyricLine()

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 30) }
    private var marqueeKey: String?
    var scrolling = false {
        didSet {
            guard oldValue != scrolling else { return }
            motionPreferenceChanged()
        }
    }
    private var reduceMotion: Bool { !scrolling || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// A synced line with word timings: chunked to fit, current word lit.
    func setLyric(id: String, words: [TouchBarLyricWord], ms: Int64, rightToLeft: Bool) {
        if !label.isHidden {
            label.isHidden = true
            label.layer?.removeAnimation(forKey: "marquee")
            marqueeKey = nil
            // So the next plain `set` always redraws, even with the same text.
            label.stringValue = ""
            lyricLine.isHidden = false
        }
        lyricLine.motion = !reduceMotion
        lyricLine.update(id: id, words: words, ms: ms, rightToLeft: rightToLeft)
    }

    func set(_ text: String, dimmed: Bool) {
        if label.isHidden {
            lyricLine.isHidden = true
            lyricLine.clear()
            label.isHidden = false
            needsLayout = true
        }
        label.textColor = NSColor.white.withAlphaComponent(dimmed ? 0.7 : 1)
        let line = text.contains(where: \.isNewline)
            ? text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: " ")
            : text
        guard line != label.stringValue else { return }
        if !reduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.18
            label.layer?.add(fade, forKey: "fade")
        }
        label.stringValue = line
        needsLayout = true
    }

    /// Re-run layout when the Reduce Motion setting flips.
    func motionPreferenceChanged() {
        label.layer?.removeAnimation(forKey: "marquee")
        marqueeKey = nil
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // Clip the moving line at the sides without clipping glyphs vertically.
        horizontalMask.frame = bounds.insetBy(dx: 0, dy: -bounds.height)
        lyricLine.frame = bounds
        let height = bounds.height
        if reduceMotion {
            // Truncated text instead of a moving line.
            label.lineBreakMode = .byTruncatingTail
            label.layer?.removeAnimation(forKey: "marquee")
            marqueeKey = nil
            label.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
            return
        }
        label.lineBreakMode = .byClipping
        let size = label.intrinsicContentSize
        label.frame = NSRect(x: 0, y: 0, width: size.width, height: height)
        let overflow = size.width - bounds.width
        // The animation only restarts when the text or the overflow changes.
        let key = "\(label.stringValue)|\(Int(overflow.rounded()))"
        guard key != marqueeKey else { return }
        marqueeKey = key
        label.layer?.removeAnimation(forKey: "marquee")
        guard overflow > 1, bounds.width > 0 else { return }
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.values = [0, 0, -overflow, -overflow, 0]
        anim.keyTimes = [0, 0.15, 0.5, 0.65, 1]
        anim.duration = 2 * overflow / 28 + 3
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        label.layer?.add(anim, forKey: "marquee")
    }
}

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
    private static let modeIDs: [PlaybackModeKind: ID] = [
        .shuffle: ID("app.bitchord.tb.shuffle"),
        .repeatMode: ID("app.bitchord.tb.repeat"),
    ]
    private static let volumeID = ID("app.bitchord.tb.volume")
    private static let volumeSliderID = ID("app.bitchord.tb.volumeSlider")

    private static let green = NSColor(srgbRed: 0x1E / 255, green: 0xD7 / 255, blue: 0x60 / 255, alpha: 1)

    private weak var controller: PlaybackController?
    private weak var appModel: AppModel?
    private var installed = false
    private var bar: NSTouchBar?
    private var timer: Timer?

    private let artView = NSImageView()
    private let titleLabel = MarqueeLabel()
    private let scrubber = NSSliderTouchBarItem(identifier: MacTouchBarController.scrubberID)
    private let volumeSlider = NSSliderTouchBarItem(identifier: MacTouchBarController.volumeSliderID)
    private var buttons: [ID: NSButtonTouchBarItem] = [:]
    /// One item per identifier: the customisation palette asks the delegate
    /// again, and a second item would steal the shared views from the first.
    private var items: [ID: NSTouchBarItem] = [:]
    private var buttonLook: [ID: String] = [:]
    private let lyricCache = LyricsDocumentCache()
    private var lyricOffsetMs: Int32 = 0
    private var lyricWordsCache: (key: String, words: [TouchBarLyricWord])?
    /// Bumped per prepared document, so a line key never outlives its lyric
    /// (an object address can be reused by the next song's document).
    private weak var lyricDoc: PreparedLyrics?
    private var lyricDocSerial = 0
    private var wordTick: Timer?
    private var wordTickTarget: Int64?
    private var seekHold: (target: Double, until: Date)?
    private var observers: [NSObjectProtocol] = []
    private var visibilityObservation: NSKeyValueObservation?
    private var volumeDragging = false
    private var volumeIdle: Task<Void, Never>?
    private var barVisible: Bool { bar?.isVisible == true }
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
        let modes = PlaybackModeKind.allCases.compactMap { Self.modeIDs[$0] }
        bar.defaultItemIdentifiers = ids
        // Shuffle (with Smart Shuffle) and Repeat are offered in Customize Touch Bar.
        bar.customizationAllowedItemIdentifiers = ids + modes + [.flexibleSpace, .fixedSpaceSmall]
        self.bar = bar
        NSApplication.shared.touchBar = bar
        watchWindows()
        visibilityObservation = bar.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                // Catch up on everything that changed while hidden.
                self.refreshState()
            }
        }

        refreshState()
        observe()
    }

    // MARK: Items

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if let cached = items[identifier] { return cached }
        let item = makeStaticItem(identifier)
        items[identifier] = item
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
            artView.setContentCompressionResistancePriority(.required, for: .horizontal)
            // The text takes the free width: a preferred width it may give up
            // under pressure, so the lower-priority items collapse first.
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            let preferred = titleLabel.widthAnchor.constraint(equalToConstant: 250)
            preferred.priority = NSLayoutConstraint.Priority(750)
            preferred.isActive = true
            titleLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let stack = NSStackView(views: [artView, titleLabel])
            stack.orientation = .horizontal
            stack.alignment = .centerY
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
                container.heightAnchor.constraint(equalTo: artView.heightAnchor),
                stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                openButton.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                openButton.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                openButton.topAnchor.constraint(equalTo: container.topAnchor),
                openButton.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            item.visibilityPriority = .high
            item.view = container
            item.customizationLabel = String(localized: "Now Playing")
            updateOpenLabel()
            return item
        case Self.previousID:
            return button(identifier, symbol: "backward.fill", label: String(localized: "Previous"), action: #selector(previous))
        case Self.playPauseID:
            return button(identifier, symbol: "play.fill", label: String(localized: "Play or Pause"), action: #selector(playPause))
        case Self.nextID:
            return button(identifier, symbol: "forward.fill", label: String(localized: "Next"), action: #selector(next))
        case Self.likeID:
            return button(identifier, symbol: "heart", label: String(localized: "Like"), action: #selector(like))
        case Self.scrubberID:
            scrubber.slider.minValue = 0
            scrubber.slider.trackFillColor = Self.green
            scrubber.target = self
            scrubber.action = #selector(scrubbed)
            scrubber.customizationLabel = String(localized: "Scrubber")
            scrubber.maximumSliderWidth = 200
            scrubber.visibilityPriority = .normal
            scrubber.slider.setAccessibilityLabel(String(localized: "Playback position"))
            return scrubber
        case Self.volumeSliderID:
            volumeSlider.slider.minValue = 0
            volumeSlider.slider.maxValue = 1
            volumeSlider.slider.trackFillColor = Self.green
            volumeSlider.target = self
            volumeSlider.action = #selector(volumeChanged)
            volumeSlider.slider.setAccessibilityLabel(String(localized: "Volume"))
            return volumeSlider
        case Self.volumeID:
            let item = NSPopoverTouchBarItem(identifier: identifier)
            item.collapsedRepresentationImage = NSImage(systemSymbolName: "speaker.wave.2.fill",
                                                        accessibilityDescription: String(localized: "Volume"))
            let popBar = NSTouchBar()
            popBar.delegate = self
            popBar.defaultItemIdentifiers = [Self.volumeSliderID]
            item.popoverTouchBar = popBar
            item.showsCloseButton = true
            item.customizationLabel = String(localized: "Volume")
            item.visibilityPriority = .low
            volumePopover = item
            return item
        default:
            if let kind = Self.modeIDs.first(where: { $0.value == identifier })?.key, let c = controller {
                let item = button(identifier, symbol: c.modeSymbol(kind), label: Self.modeTitle(kind), action: #selector(toggleMode(_:)))
                item.visibilityPriority = .low
                return item
            }
            return nil
        }
    }

    private static func modeTitle(_ kind: PlaybackModeKind) -> String {
        switch kind {
        case .shuffle: String(localized: "Shuffle")
        case .repeatMode: String(localized: "Repeat")
        }
    }

    @objc private func toggleMode(_ sender: Any?) {
        guard let c = controller,
              let item = (sender as? NSButtonTouchBarItem) ?? buttons.values.first(where: { ($0.view as? NSButton) === (sender as? NSButton) }),
              let kind = Self.modeIDs.first(where: { $0.value == item.identifier })?.key else { return }
        c.toggleMode(kind)
    }

    private func button(_ id: ID, symbol: String, label: String, action: Selector) -> NSButtonTouchBarItem {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let item = NSButtonTouchBarItem(identifier: id, image: image, target: self, action: action)
        item.customizationLabel = label
        item.view?.setAccessibilityLabel(label)
        item.visibilityPriority = (id == Self.likeID) ? .low : (id == Self.playPauseID ? .high : .normal)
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
        // Hold external sync off for the length of the drag; touch events say
        // when it ends, an idle timeout covers a mouse (customisation).
        volumeDragging = true
        volumeIdle?.cancel()
        let released = NSApp.currentEvent.map { $0.type == .directTouch && $0.touches(matching: .touching, in: nil).isEmpty } ?? false
        controller?.volume = volumeSlider.slider.doubleValue
        if released {
            endVolumeDrag()
        } else {
            volumeIdle = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }
                self?.endVolumeDrag()
            }
        }
    }

    private func endVolumeDrag() {
        volumeIdle?.cancel()
        volumeDragging = false
        if let c = controller { volumeSlider.slider.doubleValue = c.volume }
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
        if sameTrack, isSeekable {
            controller?.seek(to: target)
            // The controller's position lags the engine; keep the thumb where
            // the finger left it until playback catches up.
            seekHold = (target, Date().addingTimeInterval(1.5))
        }
        refreshPosition()
    }

    private var isSeekable: Bool {
        guard let c = controller, let cur = c.current else { return false }
        let live = c.dolbyRenderer != nil && c.streamFormat?.codec == "Live HLS"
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
            _ = controller?.shuffleEnabled
            _ = controller?.smartShuffleEnabled
            _ = controller?.repeatMode
            _ = controller?.volume
            _ = controller?.engineLoadedId
            _ = controller?.displayedLyrics
            _ = controller?.lyricsLoading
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
        let look = "\(symbol)|\(color.hashValue)|\(enabled)"
        guard buttonLook[id] != look else { return }
        buttonLook[id] = look
        let config = NSImage.SymbolConfiguration(paletteColors: [color])
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.customizationLabel)?
            .withSymbolConfiguration(config)
        item.isEnabled = enabled
    }

    private func refreshState() {
        guard let c = controller else { return }
        let hasTrack = c.current != nil
        updateOpenLabel()
        if barVisible { loadArtwork(c.current) }
        else { artTask?.cancel(); artTask = nil; artKey = nil }
        updatePolling()
        if barVisible {
            lyricOffsetMs = LyricsOffsetBridge.offsetMs()
            refreshLabel()
        }
        tint(Self.previousID, symbol: "backward.fill", color: .white, enabled: c.canPlayPrevious)
        tint(Self.nextID, symbol: "forward.fill", color: .white, enabled: c.canPlayNext)
        tint(Self.playPauseID, symbol: (c.isPlaying || c.isBuffering) ? "pause.fill" : "play.fill",
             color: .white, enabled: hasTrack)
        for (kind, id) in Self.modeIDs {
            tint(id, symbol: kind == .shuffle && c.shuffleState == .smart ? "sparkles" : c.modeSymbol(kind), color: c.isModeActive(kind) ? Self.green : .white, enabled: true)
        }
        let liked = c.isLiked
        tint(Self.likeID, symbol: liked ? "heart.fill" : "heart",
             color: liked ? Self.green : .white, enabled: c.current?.videoId != nil)
        // Not during a drag on the volume slider, or it fights the finger.
        if !volumeDragging,
           abs(volumeSlider.slider.doubleValue - c.volume) > 0.004 {
            volumeSlider.slider.doubleValue = c.volume
        }
        if barVisible { refreshPosition() }
    }

    /// The synced lyric line being sung now, else "Title — Artist".
    private func refreshLabel() {
        guard let c = controller else { return }
        let lines = c.displayedLyrics
        if c.current != nil, !lines.isEmpty {
            let doc = lyricCache.document(for: lines)
            if doc.synced {
                let ms = max(0, Int64(c.livePosition(at: Date()) * 1000) - Int64(lyricOffsetMs))
                let focus = doc.timeline.focus(at: ms, document: nil)
                if focus.gap == nil, let i = focus.active.first, doc.rows.indices.contains(i),
                   !doc.rows[i].isGap, doc.rows[i].leadText != "♪" {
                    if lyricDoc !== doc {
                        lyricDoc = doc
                        lyricDocSerial &+= 1
                    }
                    let words = lyricWords(doc: doc, lines: lines, row: i)
                    if !words.isEmpty {
                        titleLabel.setLyric(id: "\(lyricDocSerial)|\(i)", words: words,
                                            ms: ms, rightToLeft: doc.rows[i].rightToLeft)
                        scheduleWordTick(after: ms, words: words)
                        return
                    }
                }
            }
        }
        cancelWordTick()
        if let cur = c.current {
            titleLabel.set(cur.artist.isEmpty ? cur.title : "\(cur.title) — \(cur.artist.shownArtist)", dimmed: true)
        } else {
            titleLabel.set("BitChord", dimmed: true)
        }
    }

    /// The row's words with timings, built once per line. Word-synced lyrics
    /// use their own timings (lead vocals only, as `PreparedLyrics` and the
    /// lyric strip split them); a line-synced line spreads its words over the
    /// line by character count, so the highlight still walks the line.
    private func lyricWords(doc: PreparedLyrics, lines: [LyricLineDto], row: Int) -> [TouchBarLyricWord] {
        let key = "\(lyricDocSerial)|\(row)"
        if let cached = lyricWordsCache, cached.key == key { return cached.words }
        var words: [TouchBarLyricWord] = []
        if lines.indices.contains(row) {
            let line = lines[row]
            let source: [LyricWordDto]
            if let background = line.background, !background.text.isEmpty {
                source = line.words
            } else {
                source = line.words.filter { word in
                    let trimmed = word.text.trimmingCharacters(in: .whitespaces)
                    return !trimmed.hasPrefix("(") && !trimmed.hasSuffix(")")
                }
            }
            words = source.compactMap { (dto: LyricWordDto) -> TouchBarLyricWord? in
                let text = dto.text
                    .replacingOccurrences(of: "(", with: "")
                    .replacingOccurrences(of: ")", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : TouchBarLyricWord(text: text, startMs: dto.startMs, endMs: dto.endMs)
            }
            // A word without an end is held until the next one starts.
            for k in words.indices where words[k].endMs <= words[k].startMs {
                let next = k + 1 < words.count ? words[k + 1].startMs : words[k].startMs + 600
                words[k] = TouchBarLyricWord(text: words[k].text, startMs: words[k].startMs,
                                             endMs: max(next, words[k].startMs + 1))
            }
            if words.isEmpty {
                let texts = doc.rows[row].leadText.split(whereSeparator: \.isWhitespace).map(String.init)
                let starts = LyricTimeline.startTimes(lines)
                let start = starts[row]
                var end = line.endMs > start ? line.endMs : (row + 1 < starts.count ? starts[row + 1] : start + 4_000)
                let chars = max(1, texts.reduce(0) { $0 + $1.count })
                // A line stamp often runs into the break after it; don't let
                // the words crawl across a long instrumental.
                end = min(max(end, start + 300), start + max(1_500, Int64(chars) * 140))
                let span = Double(end - start)
                var walked = 0
                for text in texts {
                    let s = start + Int64(span * Double(walked) / Double(chars))
                    walked += text.count
                    let e = start + Int64(span * Double(walked) / Double(chars))
                    words.append(TouchBarLyricWord(text: text, startMs: s, endMs: e))
                }
            }
        }
        lyricWordsCache = (key, words)
        return words
    }

    /// One wake-up at the next word boundary, so the highlight lands on time
    /// without a fast poll. At most 10 Hz, and only while the regular tick
    /// runs (playing, bar visible, motion allowed).
    private func scheduleWordTick(after ms: Int64, words: [TouchBarLyricWord]) {
        guard timer != nil, let boundary = TouchBarLyricLine.nextBoundary(after: ms, in: words) else {
            cancelWordTick()
            return
        }
        if wordTick != nil, wordTickTarget == boundary { return }
        wordTick?.invalidate()
        wordTickTarget = boundary
        let delay = max(0.1, Double(boundary - ms) / 1000 + 0.015)
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.wordTick = nil
                self.wordTickTarget = nil
                if self.timer != nil { self.refreshLabel() }
            }
        }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        wordTick = t
    }

    private func cancelWordTick() {
        wordTick?.invalidate()
        wordTick = nil
        wordTickTarget = nil
    }

    private func updateOpenLabel() {
        let text: String
        if let cur = controller?.current {
            text = cur.artist.isEmpty
                ? String(localized: "Now Playing: \(cur.title). Open player")
                : String(localized: "Now Playing: \(cur.title) by \(cur.artist.shownArtist). Open player")
        } else {
            text = String(localized: "Nothing playing")
        }
        openButton.setAccessibilityLabel(text)
    }

    /// The 4 Hz poll (position and lyric line) runs only while something is
    /// playing and the bar is on screen; visibility changes start and stop it.
    private func updatePolling() {
        let visible = barVisible && NSApp.isActive && NSApp.windows.contains {
            $0.canBecomeMain && $0.occlusionState.contains(.visible)
        }
        let running = visible && controller?.isPlaying == true && !ProcessInfo.processInfo.isLowPowerModeEnabled
            && !PlayerArtMotion.reduced(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, enabled: PlayerArtMotion.enabled)
        titleLabel.scrolling = running
        if running {
            guard timer == nil else { return }
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshPosition()
                    self?.refreshLabel()
                }
            }
            t.tolerance = 0.05
            // Common modes: a finger on the bar must not stall the ticks.
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else {
            timer?.invalidate()
            timer = nil
            cancelWordTick()
        }
    }

    private func refreshPosition() {
        guard let c = controller, !scrubbing else { return }
        let dur = max(c.duration, 0)
        var pos = c.livePosition(at: Date())
        if let hold = seekHold {
            if Date() < hold.until, abs(pos - hold.target) > 1.5 { pos = hold.target } else { seekHold = nil }
        }
        let max_ = max(dur, 1)
        if scrubber.slider.maxValue != max_ { scrubber.slider.maxValue = max_ }
        let value = min(max(pos, 0), max_)
        if abs(scrubber.slider.doubleValue - value) > 0.01 { scrubber.slider.doubleValue = value }
        let seekable = isSeekable
        if scrubber.slider.isEnabled != seekable { scrubber.slider.isEnabled = seekable }
    }

    // MARK: Windows and text editing

    /// `NSApp.touchBar` is only a fallback: also put the bar on each normal
    /// window. Text fields keep the system's own editing bar while typing.
    private func watchWindows() {
        let nc = NotificationCenter.default
        let attach: (Notification) -> Void = { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let bar = self.bar, let window = note.object as? NSWindow,
                      window.canBecomeMain, window.touchBar !== bar else { return }
                window.touchBar = bar
            }
        }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSApplication.didBecomeActiveNotification,
                     NSApplication.didResignActiveNotification, .NSProcessInfoPowerStateDidChange,
                     UserDefaults.didChangeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePolling() }
            })
        }
        observers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main, using: attach))
        observers.append(nc.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main, using: attach))
        observers.append(nc.addObserver(forName: .lyricsOffsetChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lyricOffsetMs = LyricsOffsetBridge.offsetMs()
                if self.barVisible { self.refreshLabel() }
            }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.titleLabel.motionPreferenceChanged(); self?.updatePolling() }
        })
        for window in NSApp.windows where window.canBecomeMain { window.touchBar = bar }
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
        artTask = Task { @MainActor [weak self] in
            var image: NSImage?
            if let data = entry.artworkData { image = await ArtworkView.thumbnail(data, pixels: 128) }
            if image == nil, let s = entry.thumbnailUrl {
                image = await ArtworkCache.shared.load(s)
            } else if image == nil, let id = EmbeddedArtwork.trackId(of: entry),
                      let data = await EmbeddedArtwork.embeddedCoverData(id: id) {
                image = await ArtworkView.thumbnail(data, pixels: 128)
            }
            guard !Task.isCancelled, let image, self?.artKey == key else { return }
            self?.artView.image = image
        }
    }
}

// MARK: - Lyric line
/// One word of the Touch Bar lyric line, with when it is sung.
private struct TouchBarLyricWord: Equatable {
    let text: String
    let startMs: Int64
    let endMs: Int64
}

/// The synced lyric line on the Touch Bar, one layer per word.
///
/// A line longer than the bar is split into balanced chunks that each fit, and
/// the chunk holding the word being sung is shown, so nothing is cut off. The
/// sung words are white, the ones ahead dimmed; the word being sung brightens
/// with a short swell and a soft glow while it is held.
///
/// Cheap by construction: `update` is called from the controller's ticks, but
/// layers are only touched when the line, the chunk, the current word or the
/// bar's width changes. All motion is Core Animation, run by the render
/// server, not by timers here.
private final class TouchBarLyricLine: NSView {
    private static let upcomingAlpha: Float = 0.45
    private static let glowOpacity: Float = 0.75
    private static let pulseScale = 1.06
    /// Room at the trailing edge so a swelling last word is not clipped.
    private static let edgeRoom: CGFloat = 4

    var font: NSFont = .systemFont(ofSize: 13, weight: .medium) {
        didSet { widths = []; stateKey = nil; needsLayout = true }
    }
    /// False under Reduce Motion or while paused: plain cross-fades only.
    var motion = true

    private let content = CALayer()
    private var lineID: String?
    private var words: [TouchBarLyricWord] = []
    private var rightToLeft = false
    private var ms: Int64 = 0

    private var widths: [CGFloat] = []
    private var chunks: [Range<Int>] = []
    private var chunkWidth: CGFloat = -1
    private var shownChunk = -1
    private var layers: [CATextLayer] = []
    private var stateKey: String?
    private var lastCurrent: Int?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(content)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func clear() {
        lineID = nil
        words = []
        widths = []
        chunks = []
        shownChunk = -1
        stateKey = nil
        lastCurrent = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layers.forEach { $0.removeFromSuperlayer() }
        CATransaction.commit()
        layers = []
    }

    /// The line `id` (stable while the same line is sung) at lyric time `ms`.
    func update(id: String, words: [TouchBarLyricWord], ms: Int64, rightToLeft: Bool) {
        if id != lineID {
            lineID = id
            self.words = words
            self.rightToLeft = rightToLeft
            widths = []
            chunkWidth = -1
            shownChunk = -1
            lastCurrent = nil
        }
        self.ms = ms
        render()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.frame = bounds
        CATransaction.commit()
        render()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        layers.forEach { $0.contentsScale = scale }
    }

    // MARK: State

    /// The word being sung: the last one started, or nil before the first.
    private func currentIndex() -> Int? {
        var found: Int?
        for (i, w) in words.enumerated() where w.startMs <= ms { found = i }
        return found
    }

    private func render() {
        guard !words.isEmpty, bounds.width > 0 else { return }
        let width = bounds.width
        if widths.isEmpty { measure() }
        if chunkWidth != width {
            chunkWidth = width
            chunks = Self.balancedChunks(widths: widths, space: spaceWidth, limit: max(1, width - Self.edgeRoom))
            shownChunk = -1
        }
        let current = currentIndex()
        let chunk = chunks.firstIndex { $0.contains(current ?? 0) } ?? 0
        let held = current.map { ms < words[$0].endMs } ?? false
        let key = "\(chunk)|\(current ?? -1)|\(held)|\(Int(width))"
        guard key != stateKey else { return }
        stateKey = key

        if chunk != shownChunk {
            let first = shownChunk < 0
            shownChunk = chunk
            build(chunk: chunk, transition: first ? .fade : .push)
        }
        apply(current: current, held: held)
    }

    private enum Transition { case fade, push }

    private var spaceWidth: CGFloat {
        (" " as NSString).size(withAttributes: [.font: font]).width
    }

    private func measure() {
        widths = words.map { ceil(($0.text as NSString).size(withAttributes: [.font: font]).width) }
    }

    /// Words packed into the fewest lines no wider than `limit`, then evened
    /// out so a long line splits into similar halves rather than full + stub.
    static func balancedChunks(widths: [CGFloat], space: CGFloat, limit: CGFloat) -> [Range<Int>] {
        func greedy(_ cap: CGFloat) -> [Range<Int>] {
            var result: [Range<Int>] = []
            var start = 0
            var run: CGFloat = 0
            for (i, w) in widths.enumerated() {
                let added = i == start ? w : run + space + w
                if i > start, added > cap {
                    result.append(start..<i)
                    start = i
                    run = w
                } else {
                    run = added
                }
            }
            if start < widths.count { result.append(start..<widths.count) }
            return result
        }
        let tight = greedy(limit)
        guard tight.count > 1 else { return tight }
        let total = widths.reduce(0, +) + space * CGFloat(max(0, widths.count - 1))
        var cap = max(widths.max() ?? 0, total / CGFloat(tight.count))
        while cap < limit {
            let attempt = greedy(cap)
            if attempt.count <= tight.count { return attempt }
            cap += 4
        }
        return tight
    }

    // MARK: Layers

    private func build(chunk: Int, transition: Transition) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layers.forEach { $0.removeFromSuperlayer() }
        layers = []
        let range = chunks.indices.contains(chunk) ? chunks[chunk] : 0..<words.count
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let y = ((bounds.height - lineHeight) / 2).rounded()
        let scale = window?.backingScaleFactor ?? 2
        let limit = max(1, bounds.width - Self.edgeRoom)
        let space = spaceWidth
        var x: CGFloat = 0
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        for i in range {
            let w = min(widths[i], limit)
            let layer = CATextLayer()
            layer.string = NSAttributedString(string: words[i].text, attributes: attributes)
            layer.contentsScale = scale
            layer.truncationMode = .end
            layer.isWrapped = false
            layer.alignmentMode = .left
            let originX = rightToLeft ? bounds.width - x - w : x
            // A word wider than the bar (rare) is ellipsized rather than spilling.
            layer.frame = CGRect(x: originX, y: y, width: w + 1, height: lineHeight)
            layer.opacity = Self.upcomingAlpha
            layer.shadowColor = NSColor.white.cgColor
            layer.shadowOffset = .zero
            layer.shadowRadius = 4
            layer.shadowOpacity = 0
            content.addSublayer(layer)
            layers.append(layer)
            x += w + space
        }
        CATransaction.commit()

        let anim = CATransition()
        if transition == .push, motion {
            anim.type = .push
            anim.subtype = rightToLeft ? .fromLeft : .fromRight
            anim.duration = 0.28
            anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.41, 0, 0.12, 0.99)
        } else {
            anim.type = .fade
            anim.duration = 0.18
        }
        content.add(anim, forKey: "chunk")
    }

    private func apply(current: Int?, held: Bool) {
        let start = chunks.indices.contains(shownChunk) ? chunks[shownChunk].lowerBound : 0
        let changed = current != lastCurrent
        lastCurrent = current
        CATransaction.begin()
        CATransaction.setAnimationDuration(motion ? 0.16 : 0.1)
        for (k, layer) in layers.enumerated() {
            let index = start + k
            let isCurrent = index == current
            let sung = current.map { index <= $0 } ?? false
            let opacity: Float = sung ? 1 : Self.upcomingAlpha
            if layer.opacity != opacity { layer.opacity = opacity }
            let glow: Float = isCurrent && held && motion ? Self.glowOpacity : 0
            if layer.shadowOpacity != glow { layer.shadowOpacity = glow }
            if isCurrent, changed, motion {
                let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
                pulse.values = [1, Self.pulseScale, 1]
                pulse.keyTimes = [0, 0.35, 1]
                pulse.duration = 0.34
                pulse.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
                layer.add(pulse, forKey: "pulse")
            }
        }
        CATransaction.commit()
    }

    /// The next time the drawing changes (a word starts or a held word ends),
    /// so the controller can wake exactly then instead of polling fast.
    static func nextBoundary(after ms: Int64, in words: [TouchBarLyricWord]) -> Int64? {
        var best: Int64?
        for w in words {
            for t in [w.startMs, w.endMs] where t > ms {
                if best == nil || t < best! { best = t }
            }
        }
        return best
    }
}
#endif
