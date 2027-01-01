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

// Credits, the action row, and the output/party and queue-mode pills.
extension NowPlayingView {
    /// Title and artist, with the like and the overflow menu beside them.
    var creditsRow: some View { creditsRow(showsMore: true) }

    /// Apple Music on the Mac sets a larger title than the phone.
    static var creditsTitleSize: CGFloat {
        #if os(macOS)
        25
        #else
        22
        #endif
    }

    /// `showsMore` drops the overflow menu where the player header already
    /// carries it (the iOS portrait player), so it is never on screen twice.
    func creditsRow(showsMore: Bool) -> some View {
        // Streaming-app credits: the title 22 bold white, crawling when it
        // overflows, the artist below it in the subdued grey (a beat behind a
        // crawling title), and the like heart on the right.
        let current = controller.current
        let scrolls = pane == .main
        #if os(macOS)
        // Apple Music on the Mac tints the artist with the cover's accent.
        let artistColor = PlayerAccent.shared.artistTint
        #else
        let artistColor = DS.Palette.textSubdued
        #endif
        return HStack(alignment: .center, spacing: 0) {
            // Old and new credits share one slot while they roll past.
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Marquee(enabled: scrolls, onOverflowChange: { titleCrawls = $0 }) {
                            Text(current?.title ?? String(localized: "Nothing playing"))
                                .scaledFont(size: Self.creditsTitleSize, weight: .bold)
                                .tracking(-0.3)
                                .foregroundStyle(DS.Palette.textPrimary)
                                // Legibility shadow: white text over a bright sleeve.
                                .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                        }
                        // Only a track YouTube gave an album id for leads anywhere.
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard let albumId = current?.albumId else { return }
                            appModel.openPage(browseId: albumId, title: current?.albumName ?? String(localized: "Album"))
                        }
                        .accessibilityAddTraits(current?.albumId != nil ? .isButton : [])
                        // Explicit badge trails the title, matching Apple Music and
                        // Spotify. It stays outside the Marquee so a crawling title
                        // does not drag the badge with it.
                        if current?.isExplicit == true {
                            ExplicitMark(color: artistColor)
                                .layoutPriority(1)
                        }
                    }
                    ArtistCreditText(
                        credit: current?.artist ?? "",
                        artistId: current?.artistId,
                        font: .callout,
                        color: artistColor,
                        marquee: (scrolls, titleCrawls ? 0.6 : 0)
                    )
                    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(current?.id)
                .transition(motionReduced ? .opacity : .asymmetric(
                    insertion: .offset(y: 18).combined(with: .opacity),
                    removal: .offset(y: -18).combined(with: .opacity)
                ))
                .animation(motionReduced ? .easeInOut(duration: 0.3) : .spring(response: 0.45, dampingFraction: 0.78), value: current?.id)
            }
            Spacer(minLength: 10)
            if auth.signedIn, current?.videoId != nil {
                GlassCircleButton(
                    system: controller.isLiked ? "heart.fill" : "heart",
                    selected: controller.isLiked,
                    label: controller.isLiked ? String(localized: "Remove from Liked") : String(localized: "Like"),
                    glyphSize: 24
                ) {
                    Haptics.play(.tap)
                    controller.heartTapped(appModel: appModel)
                }
                .help(controller.isLiked ? "Remove from Liked Music" : "Like")
            }
            if auth.signedIn, let vid = current?.videoId {
                GlassCircleButton(system: "plus", label: String(localized: "Add to Playlist"), glyphSize: 24) {
                    Haptics.play(.tap)
                    appModel.playlistPicker = PlaylistPickerRequest(videoId: vid, title: current?.title ?? "")
                }
                .help("Add to Playlist")
            }
            if showsMore { moreMenu }
        }
        .padding(.horizontal, 24)
    }

    /// Below-volume pill, pane-reactive on every layout that carries one:
    /// the queue-modes pill (shuffle · repeat · AutoPlay · AutoMix) in the
    /// queue pane, output/party everywhere else. One definition so the
    /// portrait deck, compact landscape and desktop columns cannot disagree
    /// about which pill a pane shows — the desktop column used to hardcode
    /// the output pill, which is why pane toggles never changed anything on
    /// iPad landscape or macOS.
    var actionRowPill: some View {
        // The queue pane carries its own mode chips (UpNextPane), so it shows
        // output/party too instead of a second Shuffle/Smart/Repeat set.
        outputPartyPill
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
    }

    /// Which of the three panes is showing.
    ///
    /// The artwork toggle is here rather than implied by the artwork's size: a
    /// control that only exists while a panel is closed cannot be used to open
    /// the first one, and one that only exists while a panel is open cannot be
    /// used to leave it.
    /// Lyrics and Up Next stay at the two ends. The middle pill follows the
    /// pane through `actionRowPill`, the same definition every layout uses.
    var playerActionRow: some View {
        VStack(spacing: 6) {
            GeometryReader { geometry in
                let edgeInset = actionRowEdgeInset(width: geometry.size.width)
                HStack(spacing: 0) {
                    if pane == .queue {
                        // The queue pane swaps the output/party toggles for
                        // the queue modes (shuffle · repeat · AutoPlay ·
                        // AutoMix), between Lyrics and Up Next as before.
                        lyricsActionGlyph
                        Spacer(minLength: 0)
                        actionRowPill
                        Spacer(minLength: 0)
                        queueActionGlyph
                    } else {
                        // Streaming-app utility row: devices on the left,
                        // the rest as subdued glyphs on the right, ending
                        // with the queue.
                        outputButton
                        listenTogetherButton
                        Spacer(minLength: 0)
                        #if os(iOS)
                        if pane == .main { mixWithOthersButton }
                        #endif
                        if pane == .main { musicVideosButton }
                        // During a DJ set: switch to the next chapter.
                        DJSwitchButton(compact: true)
                        lyricsActionGlyph
                        queueActionGlyph
                    }
                }
                .padding(.horizontal, edgeInset)
            }
            .frame(height: 44)

            if !outputCaption.isEmpty {
                // The device in use, green once it is not this one.
                Text(outputCaption)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(outputCaption == String(localized: "Default Device")
                        ? DS.Palette.textSubdued
                        : DS.Palette.accent)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, actionRowCaptionInset)
                    .accessibilityLabel(outputCaption)
            }

            if let error = controller.lastError, !error.isEmpty {
                HStack(spacing: 10) {
                    Text(userFacingPlaybackError(error))
                        .font(.caption)
                        .lineLimit(2)
                        .foregroundStyle(DS.Palette.textSubdued)
                    if !controller.isBuffering {
                        Button { controller.togglePlayPause() } label: {
                            PlayerCapsuleLabel(title: "Retry", size: 13)
                        }
                        .buttonStyle(PlayerPressStyle(halo: false))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 2)
                .accessibilityElement(children: .contain)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func userFacingPlaybackError(_ error: String) -> String {
        // The shared module's message doubles as its catalogue key.
        if error.localizedCaseInsensitiveContains("offline playback is on") { return String(localized: String.LocalizationValue(error)) }
        if error.localizedCaseInsensitiveContains("waiting for the network")
            || error.localizedCaseInsensitiveContains("notconnected")
            || error.localizedCaseInsensitiveContains("network") { return String(localized: "Waiting for a connection.") }
        return String(localized: "Playback couldn't continue.")
    }

    /// Where the action row's two 44pt glyph buttons start in from either edge.
    func actionRowEdgeInset(width: CGFloat) -> CGFloat {
        14
    }

    /// The output caption lines up with the devices glyph's ink.
    private var actionRowCaptionInset: CGFloat { 14 + 10 }

    /// Lyrics, with the selected-state dot like every other toggle here.
    var lyricsActionGlyph: some View {
        actionGlyph(.bchLyrics, selected: pane == .lyrics, label: String(localized: "Lyrics")) {
            Haptics.play(.expand)
            pane = pane == .lyrics ? .main : .lyrics
        }
    }

    /// Where the Lyrics and Up Next glyphs' ink starts in from either edge:
    /// the button inset, the 26pt image's place in its 44pt button, and the
    /// 2 of 24 units each drawing leaves clear at its outer side.
    func actionGlyphInkInset(width: CGFloat) -> CGFloat {
        actionRowEdgeInset(width: width) + (44 - 26) / 2 + 26 * 2 / 24
    }

    func actionGlyph(
        _ image: ImageResource,
        selected: Bool,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(image)
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
                .foregroundStyle(selected ? DS.Palette.accent : DS.Palette.textSubdued)
                .frame(width: 44, height: 44)
                .overlay(alignment: .bottom) { PlayerActiveDot(visible: selected) }
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// The Up Next glyph, carrying the queue-state badges upstream draws on
    /// it: a repeat mark in the upper corner while shuffle or repeat is on,
    /// and an infinity mark in the lower corner while AutoPlay is on. Both
    /// stay hidden while the queue pane itself is open — the modes pill right
    /// beside the glyph already shows the same state, and a badge on the button
    /// that opens the pane would only repeat what the pane is about to show.
    var queueActionGlyph: some View {
        let queueOpen = pane == .queue
        let repeatOn = controller.repeatMode != .off
        let modeActive = controller.shuffleEnabled || repeatOn
        let autoplayActive = controller.autoplayEnabled
        // The badge names the mode that is on: repeat (or repeat-one) when
        // repeating, the shuffle mark when only shuffling.
        let modeSymbol = repeatOn
            ? (controller.repeatMode == .one ? "repeat.1" : "repeat")
            : controller.shuffleSymbol
        return actionGlyph(.bchQueue, selected: queueOpen, label: String(localized: "Up Next")) {
            Haptics.play(.expand)
            pane = queueOpen ? .main : .queue
        }
        .overlay(alignment: .topTrailing) {
            if modeActive && !queueOpen {
                queueStateBadge(systemName: modeSymbol)
                    .offset(x: 2, y: -2)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if autoplayActive && !queueOpen {
                queueStateBadge(systemName: "infinity")
                    .offset(x: 2, y: 2)
            }
        }
        // The spoken state always reflects the real modes, whether or not
        // the badges are drawn.
        .accessibilityValue(queueStateAccessibilityValue)
    }

    /// One small disc badge on the queue glyph's corner: a filled circle in
    /// the accent colour with a mini glyph, scaled in with a spring so the
    /// badge pops rather than snaps. Reduce Motion skips the animation.
    @ViewBuilder
    private func queueStateBadge(systemName: String) -> some View {
        let badge = Image(systemName: systemName)
            .scaledFont(size: 8, weight: .bold)
            // Never white on green: the badge glyph is black on the accent.
            .foregroundStyle(DS.Palette.onAccent)
            .frame(width: 14, height: 14)
            .background(Circle().fill(DS.Palette.accent))
            .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
        if motionReduced {
            badge
        } else {
            badge
                .transition(.scale(scale: 0.5).combined(with: .opacity))
                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: systemName)
        }
    }

    private var queueStateAccessibilityValue: String {
        var parts: [String] = []
        if controller.shuffleEnabled { parts.append(controller.shuffleLabel) }
        if controller.repeatMode != .off { parts.append(String(localized: String.LocalizationValue(repeatLabel))) }
        if controller.autoplayEnabled { parts.append(String(localized: "AutoPlay on")) }
        if controller.automixEnabled { parts.append(String(localized: "AutoMix on")) }
        return parts.isEmpty ? String(localized: "No queue modes active") : parts.joined(separator: ", ")
    }

    /// The output and party toggles as one flat group, for the layouts that
    /// carry them as a unit (the wide and compact landscape columns). The
    /// portrait row places the same buttons individually.
    private var outputPartyPill: some View {
        HStack(spacing: 4) {
            outputButton
#if os(iOS)
            if pane == .main { mixWithOthersButton }
#endif
            if pane == .main { musicVideosButton }
            listenTogetherButton
        }
        .accessibilityElement(children: .contain)
    }

    /// Devices: opens the output picker. Long-press keeps the earbud-icon
    /// picker when earbuds are connected.
    var outputButton: some View {
        Button {
            Haptics.play(.tap)
            showOutputDevice = true
        } label: {
            Image(systemName: AudioRouteState.shared.routeSymbol)
                .scaledFont(size: 20, weight: .regular)
                .foregroundStyle(outputCaption == String(localized: "Default Device")
                    ? DS.Palette.textSubdued
                    : DS.Palette.accent)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityLabel("Audio output")
        .help("Audio output")
        .contextMenu {
            if AudioRouteState.shared.earbuds != nil {
                @Bindable var route = AudioRouteState.shared
                Picker("Earbud icon", selection: $route.earbudSide) {
                    Text("Automatic").tag(EarbudIcon.Side.automatic)
                    Text("Left only").tag(EarbudIcon.Side.left)
                    Text("Right only").tag(EarbudIcon.Side.right)
                    Text("Both").tag(EarbudIcon.Side.both)
                }
                .pickerStyle(.inline)
            }
        }
    }

#if os(iOS)
    var mixWithOthersButton: some View {
        Button {
            let enabled = !controller.mixWithOtherAudio
            Haptics.play(enabled ? .toggleOn : .toggleOff)
            controller.setMixWithOtherAudio(enabled)
        } label: {
            PlayerToggleGlyph(active: controller.mixWithOtherAudio) {
                Image(systemName: "waveform").scaledFont(size: 20, weight: .regular)
            }
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityIdentifier("player.audioMixing")
        .accessibilityLabel("Mix with Other Apps")
        .accessibilityValue(controller.mixWithOtherAudio ? "On" : "Off")
        .accessibilityHint(controller.mixWithOtherAudio
            ? "Turn off to give BitChord audio priority. Other apps may pause."
            : "Turn on to keep other apps audible.")
        .accessibilityAddTraits(controller.mixWithOtherAudio ? .isSelected : [])
        .help(controller.mixWithOtherAudio ? "Mixing on" : "BitChord audio priority")
    }
#endif

    var musicVideosButton: some View {
        Button {
            let enabled = !videoRequested
            Haptics.play(enabled ? .toggleOn : .toggleOff)
            if !enabled && !showMusicVideos {
                VideoPlayback.shared.requestAutoVideo(for: nil)
            } else {
                showMusicVideos = enabled
            }
        } label: {
            PlayerToggleGlyph(active: videoRequested) {
                Image(systemName: videoRequested ? "play.rectangle.fill" : "play.rectangle")
                    .scaledFont(size: 20, weight: .regular)
            }
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityIdentifier("player.musicVideos")
        .accessibilityLabel("Music Videos")
        .accessibilityValue(videoRequested ? "On" : "Off")
        .accessibilityAddTraits(videoRequested ? .isSelected : [])
        .help(videoRequested ? "Music videos on" : "Music videos off")
    }

    var listenTogetherButton: some View {
        Button {
            Haptics.play(.tap)
            // Presented from the player itself: the root-hosted sheet
            // cannot rise over Now Playing on iPhone, so the root's flag
            // only surfaced after minimizing the player.
            showListenTogether = true
        } label: {
            PlayerToggleGlyph(active: party.inParty) {
                Image(systemName: "person.2.fill").scaledFont(size: 18, weight: .regular)
            }
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityLabel(party.inParty ? "People listening" : "Listen Together")
        .help(party.inParty ? "People listening" : "Listen Together")
    }

    /// The queue modes as flat glyphs: green with a dot when on, the
    /// streaming-app way, in the same order as before.
    var queueModesPill: some View {
        HStack(spacing: 4) {
            PlaybackModeButton(kind: .shuffle) { active, symbol in
                PlayerToggleGlyph(active: active) {
                    Image(systemName: symbol).scaledFont(size: 19, weight: .regular)
                }
            }
            .buttonStyle(PlayerPressStyle())

            Button {
                Haptics.play(.select)
                // Inside a spring animation so the repeat glyph's replace
                // transition plays smoothly as the mode cycles off → all → one.
                withAnimation(motionReduced ? nil : .spring(response: 0.28, dampingFraction: 0.8)) { controller.cycleRepeat() }
            } label: {
                PlayerToggleGlyph(active: controller.repeatMode != .off) {
                    Image(systemName: controller.repeatMode == .one ? "repeat.1" : "repeat")
                        .scaledFont(size: 19, weight: .regular)
                        .contentTransition(motionReduced ? .identity : .symbolEffect(.replace))
                }
            }
            .buttonStyle(PlayerPressStyle())
            .accessibilityLabel(repeatLabel)
            .accessibilityAddTraits(controller.repeatMode != .off ? .isSelected : [])

            Button {
                Haptics.play(controller.autoplayEnabled ? .toggleOff : .toggleOn)
                controller.toggleAutoplay()
            } label: {
                PlayerToggleGlyph(active: controller.autoplayEnabled) {
                    Image(systemName: "infinity").scaledFont(size: 19, weight: .regular)
                }
            }
            .buttonStyle(PlayerPressStyle())
            .accessibilityLabel(controller.autoplayEnabled ? "AutoPlay on" : "AutoPlay off")
            .accessibilityAddTraits(controller.autoplayEnabled ? .isSelected : [])

            // AutoMix is the fourth and last slot.
            Button {
                Haptics.play(controller.automixEnabled ? .toggleOff : .toggleOn)
                withAnimation(motionReduced ? nil : .spring(response: 0.28, dampingFraction: 0.8)) { controller.toggleAutomix() }
            } label: {
                PlayerToggleGlyph(active: controller.automixEnabled) {
                    AutomixGlyph(size: 19)
                }
            }
            .buttonStyle(PlayerPressStyle())
            .accessibilityLabel(controller.automixEnabled ? "AutoMix on" : "AutoMix off")
            .accessibilityAddTraits(controller.automixEnabled ? .isSelected : [])
            .help(controller.automixEnabled
                ? "AutoMix blends the end of one track into the next"
                : "AutoMix off, tracks change at the end")
        }
        .accessibilityElement(children: .contain)
    }

    var outputCaption: String {
        // The live route as AudioRouteState last refreshed it — refresh runs on
        // every route-change notification (PlaybackController's route
        // observers), so the caption names the output actually playing. The
        // built-in speaker reads "iPhone Speaker" / "iPad Speaker" / "Mac
        // Speaker" through displayName rather than the generic port name.
        let routeName = AudioRouteState.shared.displayName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = routeName.lowercased()
        if controller.outputDevice.started, !routeName.isEmpty,
           !lowered.contains("default output") {
            return routeName
        }
        if party.inParty { return party.state.you?.name ?? String(localized: "Playing together") }
        return String(localized: "Default Device")
    }
}

/// The small accent dot under an active player toggle (shuffle, repeat,
/// lyrics, a mode that is on) — the streaming-app "this is on" mark.
struct PlayerActiveDot: View {
    var visible: Bool
    var body: some View {
        Circle()
            .fill(DS.Palette.accent)
            .frame(width: 4, height: 4)
            .padding(.bottom, 4)
            .opacity(visible ? 1 : 0)
            .accessibilityHidden(true)
    }
}

/// A 44pt flat player toggle: subdued grey at rest, accent green with a dot
/// when on. Green only ever sits on the dark player surface here.
struct PlayerToggleGlyph<Glyph: View>: View {
    var active: Bool
    var rest: Color = DS.Palette.textSubdued
    @ViewBuilder var glyph: () -> Glyph
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        glyph()
            .foregroundStyle(active ? DS.Palette.accent : rest)
            .frame(width: 44, height: 44)
            .overlay(alignment: .bottom) { PlayerActiveDot(visible: active) }
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: active)
    }
}
