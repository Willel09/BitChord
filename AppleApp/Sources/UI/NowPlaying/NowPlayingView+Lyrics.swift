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

// The lyrics header, the current-line strip, and showing their controls.
extension NowPlayingView {
    /// Compact credits row that stays at the head of the lyrics surface while
    /// the playback deck can independently slide away for focused reading.
    var lyricsHeader: some View {
        HStack(spacing: 0) {
            Button {
                Haptics.play(.tap)
                pane = .main
            } label: {
                ArtworkSwap(id: controller.current?.id) {
                    SleeveArt(
                        entry: controller.current,
                        canvasURL: controller.canvasURL,
                        squareCanvasURL: controller.canvasSquareURL,
                        fallbackURL: controller.canvasFallbackURL,
                        isPlaying: controller.isPlaying,
                        side: PlayerLayout.sleeveCollapsedSide
                    )
                }
                // The big card morphs into this header (and back).
                .playerArtMatch(playerArtNamespace)
            }
            .buttonStyle(PlayerPressStyle(halo: false))
            .accessibilityLabel("Back to player")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(controller.current?.title ?? String(localized: "Nothing playing"))
                        .scaledFont(size: 16, weight: .bold)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .lineLimit(1)
                    if controller.current?.isExplicit == true {
                        ExplicitMark(color: .white.opacity(0.65), size: 13)
                    }
                }
                ArtistCreditText(
                    credit: controller.current?.artist ?? "",
                    artistId: controller.current?.artistId,
                    font: .subheadline,
                    color: DS.Palette.textSubdued
                )
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            if auth.signedIn, controller.current?.videoId != nil {
                GlassCircleButton(
                    system: controller.isLiked ? "heart.fill" : "heart",
                    selected: controller.isLiked,
                    label: controller.isLiked ? String(localized: "Remove Like") : String(localized: "Like")
                ) { controller.heartTapped(appModel: appModel) }
            }
            GlassCircleButton(
                system: controller.singLevel > 0.001 ? "mic.slash.fill" : "mic",
                selected: controller.singLevel > 0.001,
                label: String(localized: "Sing")
            ) { showSing = true }
            .help("Adjust vocal reduction")
            .sheet(isPresented: $showSing) {
                SingControlSheet().environment(controller)
            }
            if controller.displayedLyrics.isEmpty {
                moreMenu
            } else {
                // Upstream 89912638/aa5ff748: with lyrics up the header's
                // three-dot becomes the share entry, since a card quotes *this*
                // lyric — and becomes the way out while lines are picked.
                GlassCircleButton(
                    system: sharePicking ? "xmark" : "square.and.arrow.up",
                    label: sharePicking ? String(localized: "Stop picking lyrics") : String(localized: "Share lyrics")
                ) {
                    Haptics.play(.tap)
                    sharePicking.toggle()
                }
                .help(sharePicking ? "Stop picking lyrics" : "Share lyrics")
            }
        }
        .padding(.leading, 24)
        .padding(.trailing, 14)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .foregroundStyle(DS.Palette.textPrimary)
    }

    /// One line of the lyric being sung now — or why there is not one.
    ///
    /// A button, because tapping it opens the lyrics. That is the whole
    /// interaction: the strip is a preview of a pane rather than a display of its
    /// own, and a line of text that looks like the lyrics but cannot be reached
    /// by tapping it is the one part of the player a listener would try and fail.
    @ViewBuilder
    var currentLyricStrip: some View {
        // Settings › Lyrics on Player. Hidden, nothing holds its place, so the
        // controls close up under the credits.
        // The Mac never shows a dead "Lyrics off" line: a track without
        // lyrics just closes the gap.
        #if os(macOS)
        if showsLyricLine && macHasLyrics { lyricStripButton }
        #else
        if showsLyricLine { lyricStripButton }
        #endif
    }

    #if os(macOS)
    var macHasLyrics: Bool {
        controller.lyricsLoading || !controller.displayedLyrics.isEmpty
    }
    #endif

    private var lyricStripButton: some View {
        // Its own view: the strip's label and direction follow the line at
        // the playhead, and reading the playhead here re-ran the whole player
        // body on every 0.25 s position tick.
        LyricStripButton(clock: lyricsClock, offsetMs: lyricsOffsetMs) {
            Haptics.play(.expand)
            pane = pane == .lyrics ? .main : .lyrics
        }
    }

    func revealLyricsControls() {
        lyricsControlsOpen = true
        lyricsControlActivity += 1
    }

    func hideLyricsControls() {
        lyricsControlsOpen = false
    }
}

/// The one-line lyric preview above the scrubber, as a button into the lyrics.
/// Reads the playhead itself (for the accessibility label and the line's
/// direction) so only this strip re-renders as the position moves.
private struct LyricStripButton: View {
    @Environment(PlaybackController.self) private var controller
    let clock: LyricsClock
    let offsetMs: Int32
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LyricStripView(
                lines: controller.displayedLyrics,
                clock: clock,
                offsetMs: offsetMs,
                loading: controller.lyricsLoading,
                unavailable: controller.lyricsUnavailable,
                hasTrack: controller.current != nil
            )
            // Full width, hugging the leading edge like the title and artist
            // above it. .leading follows the layout direction, so a
            // right-to-left lyric right-aligns itself.
            .environment(
                \.layoutDirection,
                currentLyricIsRightToLeft ? .rightToLeft : .leftToRight
            )
            .padding(.horizontal, 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle(scale: 0.96, halo: false))
        .disabled(currentLyric == nil)
        .accessibilityLabel(
            currentLyric.map { "Now singing: \($0)" }
                ?? (controller.lyricsLoading ? "Looking for lyrics" : "No lyrics")
        )
        .accessibilityHint("Opens the lyrics")
    }

    /// The line at the playhead, from the same set the lyrics pane shows and on
    /// the same adjusted clock — the offset applies to both, since they are
    /// showing the same thing in two sizes.
    private var currentLyric: String? {
        CurrentLyricLine.line(
            in: controller.displayedLyrics,
            at: controller.position,
            offsetMs: offsetMs
        )
    }

    /// Use the first strong letter's direction for the compact preview. Checking
    /// script ranges rather than the device locale keeps mixed-language songs
    /// readable when the app itself is set to another language.
    private var currentLyricIsRightToLeft: Bool {
        guard let currentLyric else { return false }
        for scalar in currentLyric.unicodeScalars {
            let value = scalar.value
            guard CharacterSet.letters.contains(scalar) else { continue }
            return (0x0590...0x08FF).contains(value) ||
                (0xFB1D...0xFDFF).contains(value) ||
                (0xFE70...0xFEFF).contains(value) ||
                (0x1EE00...0x1EEFF).contains(value)
        }
        return false
    }
}
