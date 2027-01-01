import SwiftUI
import BitChordShared
import UniformTypeIdentifiers
import AVKit
import CoreImage
import CoreImage.CIFilterBuiltins
#if os(iOS)
import UIKit
import AVFAudio
#else
import AppKit
#endif

// The iPhone and iPad layouts: portrait, two-column and compact landscape.
extension NowPlayingView {
    // ---- The player's arrangements -----------------------------------------
    //
    // Upstream's portrait player is two things, and the port had them the wrong
    // way up. A *pinned bottom deck* — credits, scrubber, transport, toggles —
    // measured at its natural height and fixed to the foot of the screen, and the
    // space above it, which is whatever the artwork or an open panel needs.
    //
    // What this had instead was one `VStack`: the artwork at full size, then
    // everything else crammed beneath it, then lyrics and queue in a fixed
    // 220-point strip. That put the artwork's size in charge of the layout, left
    // the lyrics with a strip too short to read, and moved the transport
    // depending on what was on screen. Pinned to the foot instead, the deck is
    // in the same place on every screen, and all that is left above it is the
    // stage.
    //
    // There are three arrangements, and they are one set of slots arranged
    // differently: the portrait player, the compact two-column player (a short
    // landscape window), and the wide two-column player (the sleeve and the deck
    // beside an open pane — a landscape window, or a regular-width tablet held
    // upright, which is N1).
    //
    // Everything below this comment is shared by both platforms. Only the two
    // bodies and the two toolbars are platform-specific, and they are the
    // arrangement — which is the only thing that should differ.
    #if os(iOS)
    var iOSBody: some View {
        NavigationStack {
            // The arrangement is the only thing that differs between the
            // shapes, so the arrangement is the only thing decided here. Every
            // slot below — the sleeve, the panes, the deck — is built once and
            // used by all of them, which is upstream's arrangement and the
            // reason rotating mid-song carries the open pane, the scrub and the
            // translation mode across instead of resetting them.
            GeometryReader { geo in
                let topBar = showsPlayerTopBar(size: geo.size)
                let heroMain = topBar && heroShowing(size: geo.size)
                ZStack {
                    PlayerBackdrop(entry: controller.current, isPlaying: controller.isPlaying)
                        .ignoresSafeArea()
                    if !isIPad && pane == .main && !PlayerLayout.takesLandscapeShape(width: geo.size.width, height: geo.size.height) && fullBleedOn && !videoShowing {
                        ArtworkContinuation(entry: controller.current, seam: geo.size.width)
                            .ignoresSafeArea(edges: .bottom)
                    }
                    if usesBlurredArtworkBackdrop(width: geo.size.width, height: geo.size.height) {
                        // The lyrics pane gets the fullscreen Canvas backdrop
                        // when a clip is available; every other surface keeps
                        // the static blurred cover. CanvasBackdrop falls back
                        // to FullArtworkBlurBackdrop internally when the canvas
                        // is missing or disabled.
                        if pane == .lyrics {
                            CanvasBackdrop(
                                entry: controller.current,
                                canvasURL: controller.canvasBackdropURL,
                                fallbackURL: controller.canvasFallbackURL,
                                isPlaying: controller.isPlaying,
                                blurRadius: canvasBackdropBlur,
                                enabled: canvasBackdropEnabled
                            )
                            .ignoresSafeArea()
                            .transition(.opacity)
                            // The lyrics surface is a solid artwork colour;
                            // an animated canvas still shows through it.
                            if topBar {
                                lyricsTintLayer
                                    .ignoresSafeArea()
                                    .transition(.opacity)
                            }
                        } else {
                            // The fluid backdrop already carries the cover's
                            // colours; the static blurred cover stays for a
                            // music video (contrast) and the legacy wash.
                            if !fluidBackdropOn || videoShowing {
                                FullArtworkBlurBackdrop(entry: controller.current)
                                    .ignoresSafeArea()
                                    .transition(.opacity)
                            }
                            // The queue is a dark list, as in the streaming
                            // apps; the cover only tints it faintly.
                            if pane == .queue && topBar {
                                DS.Palette.base.opacity(0.86)
                                    .ignoresSafeArea()
                                    .allowsHitTesting(false)
                                    .transition(.opacity)
                            }
                        }
                    }

                    // One decision, then one of two arrangements. The
                    // cross-fade is bound to `pane` rather than to the shape,
                    // so rotating still hard-cuts the way it always has.
                    ZStack {
                        if showsTwoColumns(size: geo.size) {
                            twoColumnPlayer(size: geo.size)
                                .transition(.opacity)
                        } else {
                            portraitPlayer
                                .transition(.opacity)
                        }
                    }
                    .padding(.top, topBar
                        ? (heroMain ? 0 : PlayerTopBarMetrics.height + (isIPad ? 8 : 0))
                        : (isIPad ? 16 : (pane == .main ? 0 : 14)))
                    #if os(iOS)
                    .overlay(alignment: .top) {
                        if !isIPad, pane == .main, fullBleedOn, !videoShowing,
                           geo.safeAreaInsets.top > 0,
                           !PlayerLayout.takesLandscapeShape(width: geo.size.width, height: geo.size.height) {
                            HeroCrown(entry: controller.current, width: geo.size.width, inset: geo.safeAreaInsets.top)
                        }
                    }
                    #endif
                    .animation(isIPad ? .easeInOut(duration: 0.22) : nil, value: pane)
                }
                // Sideways is the full-screen mode: nothing but the player.
                .statusBarHidden(hideStatusBarInPlayer || PlayerLayout.takesLandscapeShape(width: geo.size.width, height: geo.size.height))
                .persistentSystemOverlays(
                    PlayerLayout.takesLandscapeShape(width: geo.size.width, height: geo.size.height) ? .hidden : .automatic
                )
                // Keep the grabber and the header outside the scrollable panes.
                .overlay(alignment: .top) {
                    if topBar {
                        playerTopBar(scrim: heroMain)
                    } else {
                        playerGrabber
                    }
                }
                // Swipe down to close. On the portrait main player it may
                // start anywhere over the header and the artwork — never over
                // the credits, scrubber, transport or volume below it. Over
                // lyrics, the queue and the landscape layouts it stays in the
                // header band so lists and sliders keep their own drags.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 24)
                        .onEnded { value in
                            guard value.translation.height > 100,
                                  abs(value.translation.width) < 80,
                                  value.startLocation.y < dismissZoneHeight(size: geo.size, topBar: topBar, hero: heroMain)
                            else { return }
                            dismiss()
                        }
                )
            }
            // The player is designed dark-on-artwork: keep it dark in Light
            // mode too, as the Mac player already does. Sheets presented from
            // the player attach outside this and keep the app's appearance.
            .environment(\.colorScheme, .dark)
            .toolbar(.hidden, for: .navigationBar)
            .toolbarTitleDisplayMode(.inline)
            // While the queue pane is up the keyboard overlays the player
            // instead of pushing it: the pinned deck keeps its original screen
            // position and the keyboard slides over the queue's foot. Scoped
            // to the queue pane — the only place in the player a field raises
            // the keyboard; every other surface keeps the system's avoidance.
            .ignoresSafeArea(.keyboard, edges: pane == .queue ? .all : [])
        }
    }

    /// The header strip rides on the portrait player only; the landscape
    /// arrangements keep the grabber and their own pane switcher.
    func showsPlayerTopBar(size: CGSize) -> Bool {
        !showsTwoColumns(size: size)
    }

    /// The full-bleed hero banner is up, so the header floats over its top
    /// edge instead of pushing it down.
    func heroShowing(size: CGSize) -> Bool {
        !PlayerLayout.takesLandscapeShape(width: size.width, height: size.height) &&
            usesHeroArtwork(width: size.width)
    }

    /// How far down a close-swipe may start: the header plus the artwork on
    /// the portrait main player, the header band everywhere else.
    private func dismissZoneHeight(size: CGSize, topBar: Bool, hero: Bool) -> CGFloat {
        guard topBar else { return isIPad ? 120 : 48 }
        let header = PlayerTopBarMetrics.height + (isIPad ? 8 : 0)
        guard pane == .main else { return header + 12 }
        if hero { return size.width }
        // The contained sleeve: the same measurement the stage makes, taken
        // conservatively (the stage is shorter than the window by the deck).
        let side = PlayerLayout.portraitArtworkSide(
            stageWidth: size.width,
            stageHeight: max(0, size.height * 0.55 - header),
            maximumSide: isIPad
                ? min(
                    PlayerLayout.ipadPortraitArtworkMaxSide,
                    size.width * PlayerLayout.ipadPortraitArtworkWidthFraction
                )
                : nil
        )
        return header + 12 + side
    }

    private var playerGrabber: some View {
        Button { dismiss() } label: {
            Capsule()
                .fill(.white.opacity(0.45))
                .frame(width: 42, height: 5)
                .frame(width: 80, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle(halo: false))
        .accessibilityLabel("Close")
    }

    /// The streaming-app player header: a 44pt chevron to close on the left,
    /// the two-line "PLAYING FROM" context in the middle and the More menu on
    /// the right. The grabber stays above it as the secondary close.
    private func playerTopBar(scrim: Bool) -> some View {
        VStack(spacing: 0) {
            // The grabber is still a close button of its own: a wide, short
            // target over the band above the chevron row.
            Button { dismiss() } label: {
                Capsule()
                    .fill(.white.opacity(0.45))
                    .frame(width: 36, height: 4)
                    .frame(width: 120, height: PlayerTopBarMetrics.grabber)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlayerPressStyle(halo: false))
            .accessibilityLabel("Close player")
            HStack(spacing: 8) {
                Button {
                    Haptics.play(.tap)
                    dismiss()
                } label: {
                    Image(systemName: "chevron.down")
                        .scaledFont(size: 20, weight: .semibold)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .playerGlyph()
                }
                .buttonStyle(PlayerPressStyle())
                .accessibilityLabel("Close")
                .accessibilityHint("Returns to the app")

                VStack(spacing: 1) {
                    if let origin = playbackOriginName {
                        Text("PLAYING FROM")
                            .scaledFont(size: 11, weight: .semibold)
                            .tracking(0.8)
                            .foregroundStyle(DS.Palette.textSubdued)
                        Text(origin)
                            .scaledFont(size: 13, weight: .bold)
                            .foregroundStyle(DS.Palette.textPrimary)
                    } else {
                        Text(pane == .queue
                            ? LocalizedStringKey("Queue")
                            : (pane == .lyrics ? LocalizedStringKey("Lyrics") : LocalizedStringKey("Now Playing")))
                            .scaledFont(size: 13, weight: .bold)
                            .foregroundStyle(DS.Palette.textPrimary)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                .accessibilityElement(children: .combine)

                moreMenu
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
        }
        .frame(minHeight: PlayerTopBarMetrics.height, alignment: .top)
        .background(alignment: .top) {
            // Over the full-bleed banner the header sits on the cover itself:
            // a dark scrim from the very top (status bar and grabber
            // included) keeps it readable on any artwork, white included.
            if scrim {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.6), location: 0),
                        .init(color: .black.opacity(0.4), location: 0.6),
                        .init(color: .black.opacity(0), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .padding(.bottom, -28)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
            }
        }
    }
    #endif

    /// The solid artwork colour the lyrics surface sits on. Over an animated
    /// canvas it is lighter so the clip still shows; otherwise it is the
    /// near-opaque streaming-app lyrics colour.
    var lyricsTintLayer: some View {
        let canvasLive = canvasBackdropEnabled && controller.canvasBackdropURL != nil
        return ArtworkTintFill(
            seed: controller.current?.id.hashValue ?? 0,
            artwork: controller.current?.artworkData,
            opacity: canvasLive ? 0.45 : 0.9
        )
    }

    /// The shape test lives in [PlayerLayout] with the rest of the window rules,
    /// so the thresholds have one definition and can be checked without a window.

    /// Whether the player is arranged as two columns: always in a landscape
    /// window, and in a regular-width window while the lyrics or the queue are
    /// open, where the pane sits beside the sleeve rather than over its stage
    /// (`PlayerLayout.putsPaneBesideStage`, N1).
    ///
    /// The main pane is deliberately not two columns on a tablet held upright:
    /// with neither pane open there is nothing to put in the second column, and
    /// an empty one is dead space beside a sleeve that could have used it. That
    /// leaves the portrait player's main pane — the large sleeve and the pinned
    /// deck — exactly as it is.
    private func showsTwoColumns(size: CGSize) -> Bool {
        if PlayerLayout.takesLandscapeShape(width: size.width, height: size.height) {
            return true
        }
        return pane != .main && PlayerLayout.putsPaneBesideStage(
            width: size.width,
            regularWidth: isIPad
        )
    }

    /// The portrait player: stage above, pinned deck below.
    var portraitPlayer: some View {
        VStack(spacing: 0) {
            stage
            if (pane != .lyrics || lyricsControlsOpen || keepsLyricsPlaybackDeckVisible),
               queuePlaybackDeckVisible {
                deck
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: lyricsControlsOpen)
        .animation(.easeInOut(duration: 0.22), value: queuePlaybackDeckVisible)
    }

    /// The two-column player: the sleeve and the deck on the left, the open pane
    /// on the right.
    ///
    /// A short landscape window takes the compact variant, where the pane's
    /// contents share the right column with the credits and the transport.
    /// Everything else — a landscape iPad or Mac window, and a regular-width iPad
    /// held upright with the lyrics or Up Next open — takes the wide variant:
    /// Apple Music's two-column player, transport always on the left and the pane
    /// on the right.
    func twoColumnPlayer(size: CGSize) -> some View {
        let compact = PlayerLayout.isCompactLandscape(width: size.width, height: size.height)
        let gutter = PlayerLayout.gutter(compact: compact)
        return Group {
            if compact {
                compactLandscapePlayer(size: size, gutter: gutter)
            } else {
                wideTwoColumnPlayer(size: size, gutter: gutter)
            }
        }
    }

    private func compactLandscapePlayer(size: CGSize, gutter: CGFloat) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 12) {
                GeometryReader { geo in
                    artworkStage(
                        side: max(80, min(geo.size.width, geo.size.height)),
                        collapsed: false
                    )
                }
                playerActionRow
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, gutter)

            Group {
                switch pane {
                case .main:
                    VStack(spacing: 14) {
                        creditsRow
                        currentLyricStrip
                        positionControls
                        playerTransport
                    }
                    .transition(.opacity)
                case .lyrics, .queue, .both:
                    // The transport stays reachable under the pane: the left
                    // column has no play/pause of its own.
                    VStack(spacing: 8) {
                        panel()
                            .frame(maxHeight: .infinity)
                        playerTransport
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity)
            .animation(.easeInOut(duration: 0.2), value: pane)
        }
        .frame(maxWidth: PlayerLayout.landscapeMaxWidth)
        .frame(maxWidth: .infinity)
    }

    private func wideTwoColumnPlayer(size: CGSize, gutter: CGFloat) -> some View {
#if os(macOS)
        // Full screen and other large windows grow the whole stage with them
        // instead of leaving a small player in the middle of a big display.
        let maximumWidth = min(max(PlayerLayout.macLandscapeMaxWidth, size.width), PlayerLayout.macFullScreenMaxWidth)
        let artworkMaximum: CGFloat = min(max(540, size.height * 0.56), 760)
        let artworkHeightFraction: CGFloat = 0.56
        let leftColumnMaximum: CGFloat = max(480, min(size.width * 0.42, artworkMaximum + 40))
#else
        let maximumWidth = PlayerLayout.ipadLandscapeMaxWidth
        let artworkMaximum: CGFloat = 560
        let artworkHeightFraction: CGFloat = 0.58
        let leftColumnMaximum: CGFloat = 600
#endif
        // What the right column shows: the open pane, or on a wide Mac
        // window lyrics (queue when the track has none) even in the main pane.
        let column = wideColumnPane(width: size.width)
        return HStack(spacing: 36) {
            // Left column: Large Album Artwork + Full Transport Deck
            VStack(spacing: 16) {
                Spacer(minLength: 0)

                GeometryReader { geo in
                    let side = min(geo.size.width, geo.size.height)
                    artworkStage(side: max(180, side), collapsed: false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
                .frame(maxHeight: min(size.height * artworkHeightFraction, artworkMaximum))

                VStack(spacing: 12) {
                    creditsRow

                    // The line being sung, as the phone shows it, while the
                    // lyrics column is closed. With the column open it would
                    // print the same line twice, side by side.
                    if column != .lyrics && column != .both {
                        currentLyricStrip
                            .padding(.horizontal, 12)
                    }

                    positionControls
                        .padding(.horizontal, 12)

                    playerTransport

                    #if os(iOS)
                    if !controller.hideVolumeBar {
                        deckVolumeRow
                            .padding(.horizontal, 12)
                    }
                    #endif
                    // The pane-reactive pill lives on every platform: queue
                    // modes in the queue pane, output/party elsewhere. It used
                    // to sit inside the iOS gate below, so macOS never showed
                    // it at all.
                    actionRowPill
                    #if os(iOS)
                    Text(outputCaption)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                        .accessibilityLabel(outputCaption)
                    #endif
                }
                .frame(maxWidth: leftColumnMaximum - 40)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: leftColumnMaximum)
            // No leading inset when the player stands alone: it centers in
            // the full width rather than sitting gutter-shifted.
            .padding(.leading, column == nil ? 0 : gutter)

            // Right column: Lyrics or Queue — and nothing in the main pane.
            // With neither panel selected the player takes the full width,
            // centered; an empty panel column would just leave dead space.
            if let column {
                Group {
                    if column == .both {
                        // Lyrics and Up Next together: side by side when the
                        // window is wide, stacked when it is not.
                        let layout = size.width >= PlayerLayout.sideBySidePanesMinWidth
                            ? AnyLayout(HStackLayout(spacing: 14))
                            : AnyLayout(VStackLayout(spacing: 14))
                        layout {
                            wideLyricsCard
                            wideQueueCard
                        }
                        .transition(.opacity)
                    } else if column == .queue {
                        wideQueueCard
                    } else {
                        wideLyricsCard
                    }
                }
                // A single pane keeps a readable measure on a wide display.
                .frame(maxWidth: column == .both ? .infinity : 860, maxHeight: .infinity)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .padding(.bottom, 72)
                .padding(.trailing, gutter)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: maximumWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if column == .lyrics {
                lyricsToolsButton
                    .padding(.trailing, gutter)
                    .padding(.top, 18)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            landscapePaneSwitcher(shown: column)
                .padding(.trailing, gutter)
                .padding(.bottom, 12)
        }
        .animation(.easeInOut(duration: 0.2), value: pane)
        .animation(.easeInOut(duration: 0.25), value: column)
    }

    /// The wide two-column player's right column. An open pane always shows;
    /// on a wide Mac window the column is never left empty: synced lyrics
    /// when the track has them (or they are loading), Up Next otherwise.
    func wideColumnPane(width: CGFloat) -> PlayerPane? {
        if pane != .main { return pane }
        #if os(macOS)
        guard width >= PlayerArtMotion.macAutoColumnMinWidth, controller.current != nil else { return nil }
        return macHasLyrics ? .lyrics : .queue
        // (`.both` is only ever set explicitly, through the switcher.)
        #else
        return nil
        #endif
    }

    private var wideQueueCard: some View {
        UpNextPane(
            onOpenLyrics: { pane = .lyrics }
        )
        .padding(.vertical, 12)
        .background(.black.opacity(0.34))
        .modifier(PlayerPaneCard())
        .transition(.opacity)
    }

    /// The desktop lyrics card: a solid artwork-coloured panel, the "Lyrics"
    /// heading and the lines on it.
    private var wideLyricsCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Lyrics")
                .font(DS.Typeface.cardTitle.weight(.bold))
                .foregroundStyle(DS.Palette.textPrimary)
                .padding(.horizontal, 22)
                .padding(.top, 16)
                .accessibilityAddTraits(.isHeader)
            desktopLyricsPane
                .padding(.horizontal, 10)
        }
        .background(lyricsTintLayer.opacity(0.6))
        .modifier(PlayerPaneCard())
        .transition(.opacity)
    }

    /// `shown` is what the right column really shows. It can differ from
    /// `pane`: a wide Mac window fills the column by itself while `pane` is
    /// still `.main`, so toggling from `pane` made the Lyrics button look dead.
    private func landscapePaneSwitcher(shown: PlayerPane?) -> some View {
        let lyricsOn = shown == .lyrics || shown == .both
        let queueOn = shown == .queue || shown == .both
        func apply(lyrics: Bool, queue: Bool) {
            Haptics.play(.expand)
            #if os(macOS)
            // A wide window always has a column, so the last open pane
            // stays; adding the other one is how both show at once.
            if !lyrics && !queue && shown != nil { return }
            if lyrics && queue { pane = .both; return }
            #endif
            pane = lyrics ? .lyrics : (queue ? .queue : .main)
        }
        // Two separate buttons with air between them, like Music. On the Mac
        // they combine: both lit means lyrics and Up Next side by side.
        return HStack(spacing: 18) {
            actionGlyph(.bchLyrics, selected: lyricsOn, label: String(localized: "Lyrics")) {
                #if os(macOS)
                apply(lyrics: !lyricsOn, queue: queueOn)
                #else
                apply(lyrics: !lyricsOn, queue: false)
                #endif
            }
            actionGlyph(.bchQueue, selected: queueOn, label: String(localized: "Up Next")) {
                #if os(macOS)
                apply(lyrics: lyricsOn, queue: !queueOn)
                #else
                apply(lyrics: false, queue: !queueOn)
                #endif
            }
        }
    }

    var lyricsToolsButton: some View {
        Button {
            showLyricsTools = true
        } label: {
            Image(systemName: "wand.and.stars")
                .scaledFont(size: 16, weight: .semibold)
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 42, height: 42)
                .chromeGlass(in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityLabel("Lyrics options")
    }

    var lyricsToolsSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Change Lyrics Source", systemImage: "text.magnifyingglass") {
                        lyricsToolDestination = .source
                        showLyricsTools = false
                    }
                    Button("Adjust Lyrics Timing", systemImage: "slider.horizontal.2.square") {
                        lyricsToolDestination = .timing
                        showLyricsTools = false
                    }
                }
                if controller.canvasBackdropURL != nil {
                    Section("Backdrop") {
                        Toggle("Animated Backdrop", isOn: $canvasBackdropEnabled)
                        LabeledContent("Backdrop Blur", value: String(localized: "\(Int(canvasBackdropBlur)) pt"))
                        Slider(value: $canvasBackdropBlur, in: 0...60, step: 5) {
                            Text("Backdrop Blur")
                        }
                    }
                }
            }
            .navigationTitle("Lyrics Options")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showLyricsTools = false }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 350, minHeight: 280)
        #endif
    }
}

/// The wide player's lyrics and queue panes: rounded sheets of tinted glass
/// with a hairline edge, floating on the backdrop.
private struct PlayerPaneCard: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        content
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.09)).allowsHitTesting(false) }
    }
}

/// The iOS player header's size: the grabber band plus a 44pt control row.
enum PlayerTopBarMetrics {
    static let grabber: CGFloat = 16
    static let height: CGFloat = grabber + 44
}
