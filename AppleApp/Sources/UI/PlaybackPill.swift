import SwiftUI
import ImageIO
import BitChordShared
#if canImport(UIKit)
import UIKit
#endif

/// The now-playing bar, shared by both platforms (the type keeps its old
/// "pill" name because the shells mount it). Ports upstream's `MiniPlayer.kt`
/// and is **always visible**: with nothing playing it shows the empty state.
///
/// - macOS: a full-width 72pt bar on the black canvas. Left, the sleeve,
///   title, artist and heart; centre, shuffle / previous / round white play /
///   next / repeat over an always-visible seek bar with times; right, track
///   actions, lyrics, queue, Connect, listen together, volume and AirPlay.
/// - iOS: a floating 8pt card tinted by the sleeve colour (darkened for
///   white text), with a 2pt progress line on its bottom edge.
struct PlaybackPill: View {
    /// Squeezed between the tab button and Search after the iPhone's tab bar
    /// minimizes on scroll (iOS 26's inline bottom accessory, as in Music).
    var inline = false

    @Environment(PlaybackController.self) private var controller
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    #if os(macOS)
    @Environment(\.macInspectorSelection) private var inspector
    @State private var djPresented = false
    #endif

    /// Presenting the Connect devices UI, shared by the Mac popover and the
    /// iPad sheet so both pills drive the same flag.
    @State private var connectPresented = false

    var body: some View {
        #if os(macOS)
        macOSPill
        #else
        iOSPill
        #endif
    }

    // ---- iOS: mini-player above the tab bar --------------------------------
    #if os(iOS)
    private enum PillDragAxis: Equatable {
        case horizontal
        case vertical
    }

    private struct PillDragState: Equatable {
        var axis: PillDragAxis? = nil
        var translation = CGSize.zero

        mutating func track(_ translation: CGSize) {
            if axis == nil, max(abs(translation.width), abs(translation.height)) >= 10 {
                axis = abs(translation.height) > abs(translation.width) ? .vertical : .horizontal
            }
            self.translation = translation
        }
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @GestureState private var pillDrag = PillDragState()
    @State private var lockedPillDrag: (start: CGPoint, axis: PillDragAxis)?
    private var isRegularWidth: Bool { horizontalSizeClass == .regular }
    private var pillPullLift: CGFloat {
        guard pillDrag.axis == .vertical, pillDrag.translation.height < 0 else { return 0 }
        return min(max(-pillDrag.translation.height * 0.5, 0), 72)
    }

    /// The card colour, sampled from the sleeve and darkened so white text
    /// always reads on it (audit: pale or yellow covers must not wash it out).
    @State private var miniTint: Color = PlaybackPill.restTint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// At accessibility text sizes on iPhone the title and artist get their
    /// own row (two lines each) and the controls sit below, all still there.
    private var stacksForLargeText: Bool {
        dynamicTypeSize.isAccessibilitySize && !isRegularWidth && !inline
    }

    private var iOSTrackColumn: some View {
        HStack(spacing: inline ? 8 : 10) {
            artwork(side: inline ? 30 : 40, radius: inline ? 6 : DS.Metrics.artRadius)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            info.modifier(TrackDissolve(track: controller.current?.id))
            Spacer(minLength: 4)
        }
        .frame(minHeight: 44)
        .background { openPlayerTarget }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var iOSPillContent: some View {
        if stacksForLargeText {
            VStack(alignment: .leading, spacing: 2) {
                iOSTrackColumn
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    buttons
                }
            }
        } else {
            HStack(spacing: isRegularWidth ? 8 : 4) {
                if isRegularWidth {
                    padLeadingTransport
                }
                iOSTrackColumn
                if isRegularWidth {
                    padTrailingControls
                } else {
                    buttons
                }
            }
        }
    }

    private var iOSPill: some View {
        iOSPillContent
        .padding(.leading, 8)
        .padding(.trailing, inline ? 4 : 2)
        .padding(.vertical, inline ? 0 : 6)
        .frame(minHeight: inline ? nil : DS.Metrics.miniPlayerHeight)
        .modifier(MiniPlayerChrome(
            inline: inline,
            tint: miniTint,
            fill: chromeFill,
            hasTrack: controller.current != nil
        ))
        .task(id: TintKey(
            id: controller.current?.id ?? "",
            bytes: controller.current?.artworkData?.count ?? 0
        )) {
            await updateMiniTint()
        }
        .contentShape(.rect)
        // Long press: what is coming next. Upstream's mini player answers a long
        // press with the queue, and on a phone the pill has no queue button beside
        // the transport — this is the way to reach the next few tracks without
        // opening the player first.
        .contextMenu { quickQueueMenu }
        .offset(y: -pillPullLift)
        // Direct gesture-state updates make the pill follow the finger at half
        // rate. Only the release back to rest springs; the pull itself does not lag.
        .animation(
            pillDrag == PillDragState()
                ? .spring(response: 0.38, dampingFraction: 0.86)
                : nil,
            value: pillDrag
        )
        .modifier(NowPlayingZoomSource())
        // One detector resolves the axis after the system's touch slop: an
        // upward pull opens Now Playing, while a 72 pt horizontal swipe skips.
        .gesture(
            DragGesture(minimumDistance: 10)
                .updating($pillDrag) { value, state, _ in
                    state.track(value.translation)
                }
                .onChanged { value in
                    if let lockedPillDrag, lockedPillDrag.start != value.startLocation {
                        self.lockedPillDrag = nil
                    }
                    if lockedPillDrag == nil,
                       max(abs(value.translation.width), abs(value.translation.height)) >= 10 {
                        lockedPillDrag = (
                            start: value.startLocation,
                            axis: abs(value.translation.height) > abs(value.translation.width)
                                ? .vertical
                                : .horizontal
                        )
                    }
                }
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let axis = lockedPillDrag?.axis
                        ?? (abs(dy) > abs(dx) ? PillDragAxis.vertical : .horizontal)
                    lockedPillDrag = nil
                    if axis == .vertical {
                        guard dy < -10 else { return }
                        let heldPull = min(max(-dy * 0.5, 0), 72)
                        let flickedUp = value.predictedEndTranslation.height < dy - 72
                        guard flickedUp || heldPull > 36 else { return }
                        Haptics.play(.tap)
                        appModel.nowPlayingPresented = true
                        return
                    }
                    guard abs(dx) >= 72 else { return }
                    guard !PartyStore.shared.state.controlsLocked else {
                        Haptics.play(.tap)
                        return
                    }
                    if dx < 0 {
                        guard controller.canPlayNext else { return }
                        Haptics.play(.skipNext)
                        controller.next()
                    } else {
                        guard controller.canPlayPrevious else { return }
                        Haptics.play(.skipPrevious)
                        controller.previous()
                    }
                }
        )
    }

    /// The swipe's own guards, so a VoiceOver skip and a swiped skip agree.
    private func accessibilitySkip(forward: Bool) {
        guard !PartyStore.shared.state.controlsLocked else { return }
        if forward {
            guard controller.canPlayNext else { return }
            Haptics.play(.skipNext)
            controller.next()
        } else {
            guard controller.canPlayPrevious else { return }
            Haptics.play(.skipPrevious)
            controller.previous()
        }
    }

    private struct TintKey: Hashable {
        var id: String
        var bytes: Int
    }

    /// Neutral card colour with nothing playing or before the sleeve loads.
    static let restTint = Color(hex: 0x2A2A2A)

    /// Decodes and samples the sleeve off the main actor: ImageIO shrinks
    /// it to a 24pt thumbnail first, so the palette never decodes full size.
    private func updateMiniTint() async {
        guard let current = controller.current else {
            miniTint = Self.restTint
            return
        }
        let data = current.artworkData
        let seed = current.id.hashValue
        let tint = await Task.detached(priority: .utility) {
            let small = data.flatMap(Self.thumbnailPNG)
            let sampled = ArtworkPalette.pageTint(from: small, seed: seed, dark: true).accent
            return Self.darkened(sampled)
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
            miniTint = tint
        }
    }

    private nonisolated static func thumbnailPNG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 24,
              ] as CFDictionary)
        else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, thumb, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// Caps lightness and saturation so white text keeps ≥ 4.5:1 on any sleeve.
    private nonisolated static func darkened(_ color: Color) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(
            hue: Double(h),
            saturation: Double(min(s, 0.6)),
            brightness: Double(min(b, 0.32))
        )
    }
    #endif

    // ---- macOS: the full-width now-playing bar ----------------------------
    #if os(macOS)
    /// The bar's own width, read back from the layout pass so the right
    /// cluster can shed its least critical pieces before anything clips.
    @State private var pillWidth: CGFloat = 1200
    @State private var extrasWidth: CGFloat = 0
    @State private var volumePopoverPresented = false
    @State private var volumePinned = false
    @State private var volumeButtonHovering = false
    @State private var volumeContentHovering = false
    @State private var volumeDismissTask: Task<Void, Never>?

    /// Three columns on the black canvas: the track on the left, transport
    /// and seek bar centred, every extra control on the right.
    private var macOSPill: some View {
        // Below these widths the bar drops the heart (still in the … menu),
        // then the Connect glyph; the inline volume slider folds back into
        // its hover popover first.
        let tight = pillWidth < 760
        let compact = pillWidth < 900
        let inner = max(pillWidth - 32, 0)
        let centre = min(722, max(220, inner * 0.4))
        let side = max((inner - centre) / 2, 0)
        return HStack(spacing: 0) {
            macTrackColumn(showsLike: !tight, showsDJ: inner - centre - max(side, extrasWidth) >= 240)
                .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 2) {
                macTransport
                MacBarSeekBar()
            }
            .frame(width: centre)

            macExtras(tight: tight, compact: compact)
                .fixedSize()
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { extrasWidth = $0 })
                .frame(width: max(side, extrasWidth), alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: DS.Metrics.nowPlayingBarHeight)
        .frame(maxWidth: .infinity)
        .background(DS.Palette.canvas)
        // The bar is always the dark design, as is the right panel.
        .environment(\.colorScheme, .dark)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { pillWidth = $0 })
    }

    /// Sleeve and title open the player; the byline opens the artist.
    private func macTrackColumn(showsLike: Bool, showsDJ: Bool) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 12) {
                artwork(side: 56, radius: DS.Metrics.artRadius)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                macInfo.modifier(TrackDissolve(track: controller.current?.id))
            }
            .background { openPlayerTarget }
            .accessibilityElement(children: .contain)

            if showsLike {
                likeButton(hit: 32)
            }
            if showsDJ {
                Button { djPresented = true } label: {
                    DJOrb(vibe: controller.djCurrentChapter?.vibe,
                          visible: !appModel.nowPlayingPresented && !djPresented,
                          active: !controller.djChapters.isEmpty && (controller.isPlaying || controller.state == .buffering),
                           // The bar is always there: move only while the DJ plays.
                           idles: false)
                        .frame(width: 56, height: 56)
                        .overlay {
                            Text("DJ").font(.system(size: 11, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                                .frame(width: 23, height: 23)
                                .background(.black.opacity(0.8), in: Circle())
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(PlayerPressStyle())
                .help("Personal DJ")
                .accessibilityLabel("Open Personal DJ")
                .popover(isPresented: $djPresented, arrowEdge: .bottom) {
                    DJLaunchCard(inPopover: true).frame(width: 364)
                }
            }
        }
    }

    private var macInfo: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if controller.current?.smartSuggestion == true { SmartShuffleMark() }
                Text(controller.current?.title ?? String(localized: "Not Playing"))
                    .scaledFont(size: 14, weight: .semibold)
                    .foregroundStyle(controller.current == nil ? DS.Palette.textSubdued : DS.Palette.textPrimary)
                    .lineLimit(1)
                if controller.current?.isExplicit == true {
                    ExplicitMark(color: DS.Palette.textSubdued, size: 11)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            miniArtist(color: DS.Palette.textSubdued)
                .scaledFont(size: 12)
        }
    }

    /// Shuffle · previous · round white play · next · repeat.
    private var macTransport: some View {
        let locked = PartyStore.shared.state.controlsLocked
        return HStack(spacing: 8) {
            barMode(.shuffle)

            barButton(String(localized: "Previous"), system: "backward.end.fill") {
                controller.previous()
            }
            .disabled(!controller.canPlayPrevious || locked)

            macPlayButton

            barButton(String(localized: "Next"), system: "forward.end.fill") {
                controller.next()
            }
            .disabled(!controller.canPlayNext || locked)

            barMode(.repeatMode)
        }
    }

    /// A playback mode in the bar's icon style (see `PlaybackModeButton`).
    private func barMode(_ kind: PlaybackModeKind) -> some View {
        PlaybackModeButton(kind: kind) { _, symbol in
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 32, height: 32)
                .contentShape(.rect)
        }
        .buttonStyle(BarIconStyle(active: controller.isModeActive(kind), showsDot: true))
    }

    /// White circle, black glyph; a spinner inside while loading, which
    /// still pauses on click.
    private var macPlayButton: some View {
        let buffering = controller.isBuffering
        let label = buffering
            ? String(localized: "Pause playback while loading")
            : (controller.isPlaying ? String(localized: "Pause") : String(localized: "Play"))
        return Button {
            controller.togglePlayPause()
        } label: {
            ZStack {
                Circle().fill(DS.Palette.textPrimary)
                if buffering {
                    ProgressView()
                        .controlSize(.small)
                        .environment(\.colorScheme, .light)
                } else {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(DS.Palette.base)
                        .offset(x: controller.isPlaying ? 0 : 1)
                }
            }
            .frame(width: 32, height: 32)
            .frame(width: 40, height: 40)
            .contentShape(Circle())
        }
        .buttonStyle(BarPlayStyle())
        .disabled(!buffering && controller.current == nil)
        .help(label)
        .accessibilityLabel(label)
    }

    /// Right cluster: track actions, lyrics, queue, Connect, listen together,
    /// volume, AirPlay. Small subdued icons; open panels and active modes go
    /// green with a dot.
    private func macExtras(tight: Bool, compact: Bool) -> some View {
        HStack(spacing: 2) {
            playerActionsButton
            // Lyrics and the queue open the panel beside the library, so
            // the list stays where it is; a second click closes it.
            inspectorToggle(.lyrics, icon: .bchLyrics)
            inspectorToggle(.queue, icon: .bchQueue)
            if !tight {
                connectButton(hit: 32)
                    .popover(isPresented: $connectPresented, arrowEdge: .bottom) {
                        ConnectDevicesSheet()
                    }
            }
            partyButton(hit: 32)
            if !controller.hideVolumeBar {
                if compact {
                    volumeButton
                } else {
                    inlineVolume
                }
            }
            AirPlayRouteButton()
                .frame(width: 32, height: 32)
                .help("AirPlay")
                .accessibilityLabel("AirPlay")
        }
    }

    private func inspectorToggle(_ kind: MacInspectorKind, icon: ImageResource) -> some View {
        let active = inspector.wrappedValue == kind
        return Button {
            inspector.wrappedValue = active ? nil : kind
        } label: {
            Image(icon)
                .resizable()
                .scaledToFit()
                .frame(width: 15, height: 15)
                .frame(width: 32, height: 32)
                .contentShape(.rect)
        }
        .buttonStyle(BarIconStyle(active: active, showsDot: true))
        .help(active ? "Hide \(kind.label)" : "Show \(kind.label)")
        .accessibilityLabel(kind.label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Shared 32pt hit target with a 15pt glyph.
    private func barButton(
        _ label: String,
        system: String,
        glyph: CGFloat = 15,
        active: Bool? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: glyph, weight: .semibold))
                .frame(width: 32, height: 32)
                .contentShape(.rect)
        }
        .buttonStyle(BarIconStyle(active: active ?? false, showsDot: active != nil))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active == true ? .isSelected : [])
    }

    /// The speaker glyph for the current volume: slash at zero, one wave
    /// below half, two waves above.
    private var speakerIcon: String {
        guard controller.volume > 0 else { return "speaker.slash.fill" }
        return controller.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"
    }

    /// Wide bars add an always-visible slider beside the speaker. The speaker
    /// keeps its own hover / click-to-pin popover (with the mute toggle); the
    /// slider carries mute as a named action of its own.
    private var inlineVolume: some View {
        HStack(spacing: 2) {
            volumeButton

            PillSlider(
                volume: Binding(
                    get: { controller.volume },
                    set: { controller.volume = $0 }
                ),
                showsLeadingIcon: false
            )
            .frame(width: 93)
            .accessibilityAction(named: controller.volume == 0 ? Text("Unmute") : Text("Mute")) {
                toggleMute()
            }
        }
    }

    /// Speaker button carrying the volume popover. Hover reveals the popover
    /// and leaving starts a short grace timer so the pointer can travel onto
    /// the slider; a click pins the popover open until clicked again or
    /// dismissed, and the slider inside toggles mute on its icon.
    private var volumeButton: some View {
        Button {
            if volumePinned {
                volumePinned = false
                volumePopoverPresented = false
            } else {
                volumePinned = true
                volumePopoverPresented = true
            }
        } label: {
            Image(systemName: speakerIcon)
                .scaledFont(size: 14, weight: .semibold)
                .frame(width: 32, height: 32)
                .contentShape(.rect)
        }
        .buttonStyle(BarIconStyle(active: false))
        .help("Volume")
        .accessibilityLabel("Volume")
        .accessibilityValue(String(localized: "\(Int(controller.volume * 100)) percent"))
        .onHover { hovering in
            volumeButtonHovering = hovering
            if hovering {
                volumeDismissTask?.cancel()
                volumePopoverPresented = true
            } else if !volumeContentHovering {
                scheduleVolumeDismiss()
            }
        }
        .popover(isPresented: $volumePopoverPresented, arrowEdge: .bottom) {
            volumePopoverContent
        }
        .onChange(of: volumePopoverPresented) { _, presented in
            // An outside click dismisses the native popover on its own; drop
            // the pin so the next hover behaves like a fresh reveal.
            if !presented { volumePinned = false }
        }
        .onDisappear { volumeDismissTask?.cancel() }
    }

    private var volumePopoverContent: some View {
        HStack(spacing: 10) {
            Button { toggleMute() } label: {
                Image(systemName: speakerIcon)
                    .scaledFont(size: 13, weight: .semibold)
                    .frame(width: 32, height: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(PlayerPressStyle())
            .foregroundStyle(DS.Palette.textSubdued)
            .help(controller.volume == 0 ? "Unmute" : "Mute")
            .accessibilityLabel(controller.volume == 0 ? "Unmute" : "Mute")

            PillSlider(
                volume: Binding(
                    get: { controller.volume },
                    set: { controller.volume = $0 }
                ),
                showsLeadingIcon: false
            )
            .frame(width: 120)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .onHover { hovering in
            volumeContentHovering = hovering
            if hovering {
                volumeDismissTask?.cancel()
            } else if !volumeButtonHovering {
                scheduleVolumeDismiss()
            }
        }
    }

    private func toggleMute() { MacMute.toggle(controller) }

    /// Keeps the popover up briefly after the pointer departs so it can be
    /// caught on the way to the slider, then dismisses unless it was pinned
    /// open by a click.
    private func scheduleVolumeDismiss() {
        volumeDismissTask?.cancel()
        guard !volumePinned else { return }
        volumeDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            volumePopoverPresented = false
        }
    }
    #endif

    // ---- Shared pieces ------------------------------------------------------

    @ViewBuilder
    private func artwork(side: CGFloat, radius: CGFloat) -> some View {
        if controller.current != nil {
            VideoSurface(cornerRadius: radius) {
                ArtworkView(entry: controller.current, side: side)
            }
            .frame(width: side, height: side)
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .modifier(TrackDissolve(track: controller.current?.id))
        } else {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(DS.Palette.highlight)
                .frame(width: side, height: side)
                .overlay {
                    Image(.bchMusicNote)
                        .resizable()
                        .scaledToFit()
                        .frame(width: side * 0.4)
                        .foregroundStyle(DS.Palette.textSubdued)
                }
        }
    }

    /// Title over artist. On the tinted card the text is always white; in
    /// the minimized system accessory it follows the system glass.
    private var info: some View {
        let primary: Color = inline ? .primary : .white
        let secondary: Color = inline ? .secondary : .white.opacity(0.8)
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(controller.current?.title ?? String(localized: "Not Playing"))
                    .scaledFont(size: 14, weight: .bold, relativeTo: .subheadline)
                    .foregroundStyle(controller.current == nil ? secondary : primary)
                    .lineLimit(1)
                if controller.current?.isExplicit == true {
                    ExplicitMark(color: secondary, size: inline ? 11 : 12)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            // Inline there is room for the title alone, as in Music.
            if !inline {
                miniArtist(color: secondary)
                    .scaledFont(size: 13, relativeTo: .footnote)
            }
        }
    }

    @ViewBuilder
    private func miniArtist(color: Color) -> some View {
        if let track = controller.current {
            ArtistCreditText(credit: track.artist, artistId: track.artistId, color: color)
        } else {
            Text("Music you start appears here")
                .foregroundStyle(color)
                .lineLimit(1)
                .allowsHitTesting(false)
        }
    }

    private var openPlayerTarget: some View {
        Button {
            appModel.nowPlayingPresented = true
        } label: {
            Color.clear.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(miniPlayerAccessibilityLabel)
        .accessibilityHint("Opens Now Playing")
        .accessibilitySortPriority(1)
        #if os(macOS)
        .help("Open Now Playing")
        #else
        .accessibilityAction(named: "Previous") { accessibilitySkip(forward: false) }
        .accessibilityAction(named: "Next") { accessibilitySkip(forward: true) }
        #endif
    }

    private var miniPlayerAccessibilityLabel: String {
        var parts = [controller.current?.title ?? String(localized: "Not Playing"), controller.current?.artist ?? ""]
        if controller.current?.videoId != nil { parts.append(controller.isLiked ? String(localized: "Liked") : String(localized: "Not liked")) }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Resting icon colour: subdued on the Mac bar, white on the tinted card.
    private var iconRest: Color {
        #if os(macOS)
        DS.Palette.textSubdued
        #else
        inline ? Color.primary : Color.white
        #endif
    }

    // MARK: - The party

    /**
     * Who is listening, and the way in when nobody is.
     *
     * A person glyph and nothing else: the *count* belongs here, because this is
     * where a listener looks to find out whether anybody else is listening at all,
     * and opening the player to discover it is a step for a fact. Green when in a
     * party, so the bar says "you are not playing this on your own" at a glance.
     */
    private func partyButton(hit: CGFloat) -> some View {
        let party = PartyStore.shared
        return Button {
            if party.inParty {
                // Who is here, rather than the screen that manages it.
                appModel.partyMembersPresented = true
            } else {
                appModel.listenTogetherPresented = true
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "person.2.fill")
                    .scaledFont(size: 14, weight: .semibold)
                    .frame(width: hit, height: hit)
                    .contentShape(.rect)
                if party.inParty, party.state.members.count > 1 {
                    // Black on green: white on the accent fails contrast.
                    Text("\(party.state.members.count)")
                        .scaledFont(size: 9, weight: .bold)
                        .monospacedDigit()
                        .foregroundStyle(DS.Palette.onAccent)
                        .padding(.horizontal, 3)
                        .background(DS.Palette.accent, in: Capsule())
                        .offset(x: hit > 40 ? -6 : 2, y: hit > 40 ? 6 : 0)
                }
            }
        }
        .buttonStyle(BarIconStyle(active: party.inParty, rest: iconRest))
        .help(partyHelp(party))
        .accessibilityLabel(partyHelp(party))
    }

    /// Spoken, the count is the whole point of the control.
    private func partyHelp(_ party: PartyStore) -> String {
        guard party.inParty else { return String(localized: "Listen together") }
        let count = party.state.members.count
        return count > 1 ? String(localized: "Listening together · \(count)") : String(localized: "Listening together")
    }

    /// Track actions open as a native menu anchored to this button. It stays tied
    /// to the bar instead of becoming a detached player-sized overlay.
    @ViewBuilder
    private var playerActionsButton: some View {
        #if os(macOS)
        Menu { playerActionItems } label: { playerActionLabel }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 32, height: 32)
            .help("More actions")
            .accessibilityLabel("More actions")
            .disabled(controller.current == nil)
        #else
        Menu { playerActionItems } label: { playerActionLabel }
            .accessibilityLabel("More actions")
            .disabled(controller.current == nil)
        #endif
    }

    @ViewBuilder
    private var playerActionItems: some View {
        if let current = controller.current {
            SongActionButtons(entry: current, showSleepTimer: false)
        }
    }

    private var playerActionLabel: some View {
        Image(systemName: "ellipsis")
            .scaledFont(size: 15, weight: .semibold)
            #if os(macOS)
            .frame(width: 32, height: 32)
            #else
            .frame(width: 44, height: 44)
            #endif
            .contentShape(.rect)
            .foregroundStyle(iconRest)
    }

    /// Heart for the current track, green once liked.
    private func likeButton(hit: CGFloat) -> some View {
        Button { controller.heartTapped(appModel: appModel) } label: {
            Image(systemName: controller.isLiked ? "heart.fill" : "heart")
                .scaledFont(size: 15, weight: .semibold)
                .frame(width: hit, height: hit)
                .contentShape(.rect)
        }
        .buttonStyle(BarIconStyle(active: controller.isLiked, rest: iconRest))
        .help(controller.isLiked ? "Remove from Liked" : "Like")
        .accessibilityLabel(controller.isLiked ? "Remove from Liked" : "Like")
        .accessibilityAddTraits(controller.isLiked ? .isSelected : [])
        .disabled(controller.current?.videoId == nil)
    }

    /// Cross-device Connect: a speaker-and-phone glyph at rest, green once a
    /// remote device is connected. The caller presents the sheet (popover on
    /// Mac, sheet on iOS) off this button.
    private func connectButton(hit: CGFloat) -> some View {
        let connected = ConnectManager.shared.connectedDevice != nil
        return Button { connectPresented = true } label: {
            Image(systemName: connected ? "iphone.radiowaves.left.and.right" : "hifispeaker.and.iphone")
                .scaledFont(size: 14, weight: .semibold)
                .frame(width: hit, height: hit)
                .contentShape(.rect)
        }
        .buttonStyle(BarIconStyle(active: connected, rest: iconRest))
        .help(connected ? "Connected device" : "Connect devices")
        .accessibilityLabel("Connect devices")
        .accessibilityAddTraits(connected ? .isSelected : [])
    }

    private var queueButton: some View {
        Button {
            PlatformSettings.shared.putString(key: "last_player_screen", value: "QUEUE")
            appModel.nowPlayingPresented = true
        } label: {
            Image(.bchQueue)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(BarIconStyle(active: false, rest: iconRest))
        .help("Queue")
        .accessibilityLabel("Queue")
    }

    private var reduceBlur: Bool {
        PlatformSettings.shared.getBoolean(key: "reduce_dynamic_blur", default: false)
    }

    /// The minimized accessory's fill, honouring both the app's own
    /// preference and the system's Reduce Transparency. (The full card is an
    /// opaque artwork tint, so neither setting has anything to remove there.)
    private var chromeFill: AnyShapeStyle {
        if reduceTransparency || reduceBlur {
            return AnyShapeStyle(Color.primary.opacity(0.12))
        }
        #if os(iOS)
        if #available(iOS 26.0, *), horizontalSizeClass == .compact {
            // The system bottom accessory draws its own glass shell; a
            // material inside it would be a second surface inside the first.
            return AnyShapeStyle(.clear)
        }
        #endif
        return AnyShapeStyle(.ultraThinMaterial)
    }

    #if os(iOS)
    /// The mini player's shell. Full size: a rounded 8pt card filled with
    /// the darkened artwork colour, white text, a 2pt progress line along its
    /// bottom edge. Inline (iOS 26's minimized accessory): the system glass,
    /// which iOS 27 draws itself, with the old hairline.
    private struct MiniPlayerChrome: ViewModifier {
        var inline: Bool
        var tint: Color
        var fill: AnyShapeStyle
        var hasTrack: Bool
        @Environment(\.horizontalSizeClass) private var sizeClass

        func body(content: Content) -> some View {
            if inline {
                if #available(iOS 27.0, *) {
                    content
                        .overlay(alignment: .bottom) { hairline.clipShape(Capsule()) }
                } else {
                    content
                        .background { Capsule().fill(fill) }
                        .overlay { Capsule().stroke(.white.opacity(0.10), lineWidth: 0.5) }
                        .overlay(alignment: .bottom) { hairline }
                        .clipShape(Capsule())
                }
            } else {
                let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                content
                    .background { shape.fill(tint) }
                    .overlay(alignment: .bottom) {
                        if hasTrack { progressLine }
                    }
                    .clipShape(shape)
                    .shadow(color: .black.opacity(sizeClass == .regular ? 0.3 : 0.2), radius: 10, y: 4)
                    // White text and glyphs on the tint, menus to match.
                    .environment(\.colorScheme, .dark)
            }
        }

        private var progressLine: some View {
            PillProgress(hairline: false)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }

        private var hairline: some View {
            PillProgress(hairline: true)
                .allowsHitTesting(false)
        }
    }

    /// The pill's progress line. It reads the playhead itself: read in the
    /// pill's body, every 0.25 s position tick re-ran the whole pill — its
    /// buttons, gestures and long-press menu — to move a 2 pt line.
    private struct PillProgress: View {
        @Environment(PlaybackController.self) private var controller
        let hairline: Bool

        private var fraction: Double {
            guard controller.duration > 0 else { return 0 }
            return min(max(controller.position / controller.duration, 0), 1)
        }

        var body: some View {
            GeometryReader { geo in
                if hairline {
                    Capsule()
                        .fill(.tertiary)
                        .frame(width: geo.size.width * fraction, height: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                } else {
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.3))
                        Rectangle().fill(.white).frame(width: geo.size.width * fraction)
                    }
                    .frame(height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
    }
    #endif

    #if os(iOS)
    /// The pill's long-press menu: up next, then the two panes the pill does not
    /// otherwise reach.
    ///
    /// Only a handful of rows: a menu is a glance, and the queue pane is one
    /// button away at the bottom of it. Jumps go through `playQueueItem`, which is
    /// what the queue pane's own rows use, so a jump from here and a jump from
    /// there cannot mean different things.
    @ViewBuilder
    private var quickQueueMenu: some View {
        let start = controller.playingIndex + 1
        let upcoming: [(offset: Int, entry: QueueEntry)] = controller.queue.indices.contains(start)
            ? Array(controller.queue[start...].prefix(4).enumerated()).map { (offset: $0.offset, entry: $0.element) }
            : []

        if upcoming.isEmpty {
            Button("Nothing Queued") {}.disabled(true)
        } else {
            // Keyed by position, not by track id: the same song may sit in the
            // queue twice, and two rows sharing an id would collapse into one.
            ForEach(upcoming, id: \.offset) { item in
                Button {
                    Haptics.play(.tap)
                    controller.playQueueItem(at: start + item.offset)
                } label: {
                    Text(item.entry.artist.isEmpty
                         ? item.entry.title
                         : "\(item.entry.title) — \(item.entry.artist.shownArtist)")
                }
            }
            Button("Clear Up Next", role: .destructive) {
                Haptics.play(.tap)
                controller.clearUpcoming()
            }
        }

        Divider()

        if controller.showsBestPartPill {
            Button {
                controller.skipToBestPart()
            } label: {
                Label("Skip to Best Part", systemImage: "flame.fill")
            }

            Divider()
        }

        Button {
            PlatformSettings.shared.putString(key: "last_player_screen", value: "QUEUE")
            appModel.nowPlayingPresented = true
        } label: {
            Label("Queue", systemImage: "list.bullet")
        }

        Button {
            PlatformSettings.shared.putString(key: "last_player_screen", value: "LYRICS")
            appModel.nowPlayingPresented = true
        } label: {
            Label("Lyrics", systemImage: "quote.bubble")
        }

        Button {
            appModel.nowPlayingPresented = true
        } label: {
            Label("Open Player", systemImage: "arrow.up.left.and.arrow.down.right")
        }
    }

    /// iPhone trailing controls: Connect, play / pause, next, listen
    /// together, each a 44pt target. The inline accessory keeps play and next.
    private var buttons: some View {
        let locked = PartyStore.shared.state.controlsLocked
        let glyph: Color = inline ? .primary : .white
        return HStack(spacing: 0) {
            if !inline {
                connectButton(hit: 44)
                    .sheet(isPresented: $connectPresented) {
                        ConnectDevicesSheet()
                    }
            }

            Button {
                Haptics.play(controller.isPlaying ? .pause : .resume)
                controller.togglePlayPause()
            } label: {
                Group {
                    if controller.isBuffering {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .scaledFont(size: 22, weight: .semibold)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(.rect)
            }
            .buttonStyle(PlayerPressStyle())
            .foregroundStyle(glyph)
            .disabled(controller.current == nil && !controller.isBuffering)
            .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")

            Button {
                Haptics.play(.skipNext)
                controller.next()
            } label: {
                Image(systemName: "forward.fill")
                    .scaledFont(size: 19, weight: .semibold)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(PlayerPressStyle())
            .foregroundStyle(locked ? glyph.opacity(0.3) : glyph)
            .disabled(!controller.canPlayNext || locked)
            .accessibilityLabel("Next")

            if !inline {
                partyButton(hit: 44)
            }
        }
    }

    private var padLeadingTransport: some View {
        let locked = PartyStore.shared.state.controlsLocked
        return HStack(spacing: 0) {
            Button {
                guard controller.canPlayPrevious else { return }
                Haptics.play(.skipPrevious)
                controller.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .scaledFont(size: 15, weight: .semibold)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(PlayerPressStyle())
            .opacity(locked ? 0.3 : 1)
            .disabled(!controller.canPlayPrevious || locked)
            .accessibilityLabel("Previous")

            if controller.isBuffering {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 44, height: 44)
            } else {
                Button {
                    Haptics.play(controller.isPlaying ? .pause : .resume)
                    controller.togglePlayPause()
                } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .scaledFont(size: 20, weight: .semibold)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(PlayerPressStyle())
                .disabled(controller.current == nil && !controller.isBuffering)
                .accessibilityLabel(controller.isPlaying ? "Pause" : "Play")
            }

            Button {
                guard controller.canPlayNext else { return }
                Haptics.play(.skipNext)
                controller.next()
            } label: {
                Image(systemName: "forward.fill")
                    .scaledFont(size: 15, weight: .semibold)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(PlayerPressStyle())
            .opacity(locked ? 0.3 : 1)
            .disabled(!controller.canPlayNext || locked)
            .accessibilityLabel("Next")
        }
        .foregroundStyle(.white)
    }

    private var padTrailingControls: some View {
        HStack(spacing: 0) {
            likeButton(hit: 44)

            playerActionsButton

            Button {
                appModel.nowPlayingPresented = true
                PlatformSettings.shared.putString(key: "last_player_screen", value: "LYRICS")
            } label: {
                Image(.bchLyrics)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 15, height: 15)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(BarIconStyle(active: false, rest: iconRest))
            .accessibilityLabel("Lyrics")

            queueButton

            connectButton(hit: 44)
                .sheet(isPresented: $connectPresented) {
                    ConnectDevicesSheet()
                }

            AirPlayRouteButton()
                .frame(width: 44, height: 44)
                .accessibilityLabel("AirPlay")

            partyButton(hit: 44)
        }
    }
    #endif
}

// MARK: - Bar button styles

/// Icon button on the bar: subdued at rest, brighter on hover, green when
/// active, with a 4pt green dot underneath for modes and open panels.
private struct BarIconStyle: ButtonStyle {
    var active: Bool
    var showsDot = false
    var rest: Color = DS.Palette.textSubdued

    func makeBody(configuration: Configuration) -> some View {
        BarIconBody(configuration: configuration, active: active, showsDot: showsDot, rest: rest)
    }

    private struct BarIconBody: View {
        let configuration: ButtonStyle.Configuration
        let active: Bool
        let showsDot: Bool
        let rest: Color
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(active ? DS.Palette.accent : (hovering ? DS.Palette.textPrimary : rest))
                .overlay(alignment: .bottom) {
                    if showsDot && active {
                        Circle()
                            .fill(DS.Palette.accent)
                            .frame(width: 4, height: 4)
                            .offset(y: -1)
                            .accessibilityHidden(true)
                    }
                }
                .opacity(isEnabled ? 1 : 0.35)
                .playerPress(configuration.isPressed)
                .onHover { hovering = $0 && isEnabled }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

#if os(macOS)
/// The round play button grows a touch on hover and shrinks on press.
private struct BarPlayStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PlayBody(configuration: configuration)
    }

    private struct PlayBody: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            configuration.label
                .scaleEffect(hovering && !reduceMotion ? 1.06 : 1)
                .opacity(isEnabled ? 1 : 0.4)
                .playerPress(configuration.isPressed)
                .onHover { hovering = $0 && isEnabled }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// Mute restores the volume from before it was muted, so unmuting never blasts
/// full scale. Shared by the bar's speaker and the Controls menu.
@MainActor
enum MacMute {
    private static var lastAudible = 0.9

    static func toggle(_ controller: PlaybackController) {
        if controller.volume > 0 {
            lastAudible = controller.volume
            controller.volume = 0
        } else {
            controller.volume = lastAudible
        }
    }
}

/// Elapsed time · seek track · remaining time, always visible. While the
/// thumb is dragged the times follow it locally; the seek lands on release.
///
/// The playhead is read only in `SeekTimeText` and `SeekTrack`, so a position
/// tick does not re-run the whole bar.
private struct MacBarSeekBar: View {
    @State private var dragFraction: Double?

    var body: some View {
        HStack(spacing: 8) {
            SeekTimeText(dragFraction: dragFraction, remaining: false)
                .frame(width: 40, alignment: .trailing)
            SeekTrack(dragFraction: $dragFraction)
            SeekTimeText(dragFraction: dragFraction, remaining: true)
                .frame(width: 40, alignment: .leading)
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(DS.Palette.textSubdued)
    }
}

/// Reads the playhead, but hands on whole seconds: the label below is only
/// rewritten when the second it shows changes.
private struct SeekTimeText: View {
    @Environment(PlaybackController.self) private var controller
    let dragFraction: Double?
    let remaining: Bool

    var body: some View {
        let duration = controller.duration
        let played = min(max(controller.position, 0), max(duration, 0))
        let position = dragFraction.map { $0 * duration } ?? played
        let seconds = remaining ? max(duration - position, 0) : position
        SecondsLabel(
            seconds: duration > 0 && seconds.isFinite ? Int(seconds) : nil,
            remaining: remaining
        )
    }
}

private struct SecondsLabel: View {
    let seconds: Int?
    let remaining: Bool

    var body: some View {
        Text(seconds.map { (remaining ? "-" : "") + seekClock(Double($0)) } ?? "-:--")
    }
}

private struct SeekTrack: View {
    @Environment(PlaybackController.self) private var controller
    @Binding var dragFraction: Double?

    var body: some View {
        let duration = controller.duration
        let hasDuration = duration > 0
        let locked = PartyStore.shared.state.controlsLocked
        let played = min(max(controller.position, 0), max(duration, 0))
        let position = dragFraction.map { $0 * duration } ?? played
        BarTrack(
            fraction: hasDuration ? played / duration : 0,
            window: transitionFractions,
            mixing: controller.smartMixInProgress,
            commitsOnRelease: true,
            onScrub: { fraction in controller.seek(to: fraction * duration) },
            onDragChanged: { dragFraction = $0 }
        )
        .disabled(!hasDuration || locked)
        .accessibilityElement()
        .accessibilityLabel(String(localized: "Playback position"))
        .accessibilityValue(hasDuration
            ? String(localized: "\(seekClock(position)) of \(seekClock(duration))")
            : String(localized: "Not available"))
        .accessibilityAdjustableAction { direction in
            guard hasDuration, !PartyStore.shared.state.controlsLocked else { return }
            switch direction {
            case .increment: controller.seek(to: min(duration, played + 5))
            case .decrement: controller.seek(to: max(0, played - 5))
            default: break
            }
        }
    }

    /// The planned Automix transition, as fractions of the track.
    private var transitionFractions: ClosedRange<Double>? {
        let duration = controller.duration
        // Already normalised to 0…1 by the controller (see Common.swift).
        guard duration > 0, let w = controller.smartTransitionWindow, w.end > w.start else { return nil }
        return w.start...w.end
    }
}

private func seekClock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    return "\(total / 60):\(String(format: "%02d", total % 60))"
}
#endif

/// The bar's thin slider: a 4pt #4D4D4D track with a white fill that turns
/// green and grows a white knob on hover or drag. Shows the Automix
/// transition window as a faint band and a green sheen while a mix runs.
private struct BarTrack: View {
    var fraction: Double
    var window: ClosedRange<Double>? = nil
    var mixing = false
    /// Seek bars commit once on release; the volume slider follows live.
    var commitsOnRelease = false
    var onScrub: (Double) -> Void
    var onDragChanged: (Double?) -> Void = { _ in }

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    @State private var dragFraction: Double?
    private var dragging: Bool { dragFraction != nil }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let f = min(max(dragFraction ?? fraction, 0), 1)
            let lit = (hovering || dragging) && isEnabled
            ZStack(alignment: .leading) {
                Capsule().fill(DS.Palette.textPrimary.opacity(0.3))
                    .frame(height: 4)
                if !dragging, let window, window.upperBound > window.lowerBound {
                    let from = w * min(max(window.lowerBound, 0), 1)
                    let to = w * min(max(window.upperBound, 0), 1)
                    Capsule()
                        .fill(DS.Palette.textPrimary.opacity(0.22))
                        .frame(width: max(0, to - from), height: 4)
                        .offset(x: from)
                }
                Capsule()
                    .fill(lit ? DS.Palette.accent : DS.Palette.textPrimary)
                    .frame(width: max(0, w * f), height: 4)
                if mixing && !dragging {
                    Capsule()
                        .fill(LinearGradient(
                            colors: [DS.Palette.accent.opacity(0.0), DS.Palette.accent.opacity(0.45), DS.Palette.accent.opacity(0.0)],
                            startPoint: .leading,
                            endPoint: .trailing
                        ))
                        .frame(height: 4)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
                if lit {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 12, height: 12)
                        .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                        .offset(x: min(max(0, w * f - 6), w - 12))
                }
            }
            .frame(height: geo.size.height)
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        guard isEnabled else { return }
                        let x = min(max(g.location.x / w, 0), 1)
                        dragFraction = x
                        onDragChanged(x)
                        if !commitsOnRelease { onScrub(x) }
                    }
                    .onEnded { _ in
                        if commitsOnRelease, let x = dragFraction { onScrub(x) }
                        dragFraction = nil
                        onDragChanged(nil)
                    }
            )
            .animation(.easeOut(duration: 0.12), value: lit)
            .animation(.easeInOut(duration: 0.45), value: mixing)
        }
        .frame(height: 16)
    }
}

/// Slim volume slider, styled like the seek bar. Used inline in the wide Mac
/// bar and inside the volume popover.
struct PillSlider: View {
    @Binding var volume: Double
    /// The popover supplies its own mute button, so it can drop the icon.
    var showsLeadingIcon = true

    var body: some View {
        HStack(spacing: 6) {
            if showsLeadingIcon {
                Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.fill")
                    .scaledFont(size: 12, weight: .semibold)
                    .foregroundStyle(DS.Palette.textSubdued)
                    .frame(width: 16, height: 16)
            }
            BarTrack(fraction: volume, onScrub: { volume = $0 })
        }
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue(String(localized: "\(Int(volume * 100)) percent"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: volume = min(1, volume + 0.1)
            case .decrement: volume = max(0, volume - 0.1)
            default: break
            }
        }
    }
}

#if os(iOS)
/// WWDC 323: the mini player is the zoom source for the Now Playing sheet.
private struct NowPlayingZoomSource: ViewModifier {
    @Environment(\.nowPlayingZoomNamespace) private var zoomNamespace

    func body(content: Content) -> some View {
        if let zoomNamespace {
            content.matchedTransitionSource(id: NowPlayingZoom.sourceID, in: zoomNamespace)
        } else {
            content
        }
    }
}
#endif
