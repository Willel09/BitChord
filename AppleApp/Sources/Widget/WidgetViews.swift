import Foundation
import SwiftUI
import WidgetKit
import AppIntents
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Views for the BitChord media widget. Kept free of `@main` so a DEBUG
// snapshot harness can compile them on their own. The extension cannot import
// app code, so the few design tokens it needs are copied here (`WP`).

// MARK: - Model

struct MediaWidgetEntry: TimelineEntry {
    var date: Date
    var title: String
    var artist: String
    var playing: Bool
    var canNext: Bool
    var canPrevious: Bool
    var artwork: Data?
    var hasSession: Bool
    var isExplicit: Bool = false
    /// Dominant artwork colour 0xRRGGBB from the app (nil: derive from art).
    var tintRGB: Int? = nil
    var position: Double = 0
    var positionAt: Date = .now
    var duration: Double = 0
    var upNextTitle: String? = nil
    var upNextArtist: String? = nil

    /// No session yet: the "Play something in BitChord" empty state.
    static let empty = MediaWidgetEntry(
        date: .now, title: "BitChord", artist: "",
        playing: false, canNext: false, canPrevious: false,
        artwork: nil, hasSession: false
    )

    /// Gallery / placeholder content (the system redacts it while loading).
    static let sample = MediaWidgetEntry(
        date: .now, title: String(localized: "Song Title"), artist: String(localized: "Artist"),
        playing: true, canNext: true, canPrevious: true,
        artwork: nil, hasSession: true, tintRGB: 0x3A6B8C,
        position: 64, positionAt: .now, duration: 212,
        upNextTitle: String(localized: "Next Song"), upNextArtist: String(localized: "Artist")
    )

    /// Wall-clock span of the current track, for self-animating progress.
    var progressRange: ClosedRange<Date>? {
        guard duration > 0 else { return nil }
        let start = positionAt.addingTimeInterval(-position)
        return start...start.addingTimeInterval(duration)
    }

    var progressFraction: Double {
        guard duration > 0 else { return 0 }
        let p = playing ? position + Date().timeIntervalSince(positionAt) : position
        return min(max(p / duration, 0), 1)
    }

    var resolvedTint: Int? {
        if let tintRGB { return tintRGB }
        guard let artwork else { return nil }
        return WidgetArtworkTint.rgb(fromImageData: artwork)
    }
}

// MARK: - Tokens

enum WP {
    static let page = Color(rgb: 0x121212)
    static let elevated = Color(rgb: 0x1F1F1F)
    static let highlight = Color(rgb: 0x2A2A2A)
    static let green = Color(rgb: 0x1ED760)
    static let greenOnLight = Color(rgb: 0x117A37)
    static let subdued = Color(rgb: 0xB3B3B3)
    static let subduedLight = Color(rgb: 0x6A6A6A)
    static let lightPage = Color(rgb: 0xF6F6F6)
    static let artRadius: CGFloat = 8
}

extension Color {
    init(rgb: Int) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255,
                  green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }
}

// MARK: - Root

struct MediaWidgetView: View {
    var entry: MediaWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        MediaWidgetContent(entry: entry, family: family, renderingMode: renderingMode,
                           showsBackground: showsBackground, colorScheme: colorScheme)
            .widgetURL(URL(string: "bitchord://open-player"))
    }
}

/// The widget body with its environment passed in explicitly, so it can be
/// rendered outside WidgetKit. `inlineBackground` draws the container
/// background with `.background` instead of `containerBackground` (harness only).
struct MediaWidgetContent: View {
    var entry: MediaWidgetEntry
    var family: WidgetFamily
    var renderingMode: WidgetRenderingMode
    var showsBackground: Bool
    var colorScheme: ColorScheme
    var inlineBackground = false

    private var fullColor: Bool { renderingMode == .fullColor }
    private var tint: Int? { entry.hasSession ? entry.resolvedTint : nil }
    /// Text sits on a dark surface: any artwork tint (always darkened), or dark mode.
    private var darkSurface: Bool { tint != nil || colorScheme == .dark || !fullColor }
    private var fg: Color { darkSurface ? .white : .black }
    private var fg2: Color { darkSurface ? WP.subdued : WP.subduedLight }
    private var accent: Color { darkSurface ? WP.green : WP.greenOnLight }

    var body: some View {
        switch family {
        #if os(iOS)
        case .accessoryCircular: accessory(AccessoryCircularView(entry: entry))
        case .accessoryRectangular: accessory(AccessoryRectangularView(entry: entry))
        case .accessoryInline: accessory(AccessoryInlineView(entry: entry))
        #endif
        case .systemSmall: home(small)
        case .systemLarge, .systemExtraLarge: home(large)
        default: home(medium)
        }
    }

    // MARK: Containers

    @ViewBuilder
    private func accessory<V: View>(_ view: V) -> some View {
        if inlineBackground {
            view
        } else {
            view.containerBackground(for: .widget) { Color.clear }
        }
    }

    @ViewBuilder
    private func home<V: View>(_ view: V) -> some View {
        let sized = view
            .foregroundStyle(fg)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        if inlineBackground {
            sized.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { if showsBackground { background } }
        } else {
            sized.containerBackground(for: .widget) { background }
        }
    }

    @ViewBuilder
    private var background: some View {
        if family == .systemSmall, entry.hasSession, let image = artworkImage {
            // Full-bleed cover with a scrim so the title stays legible (>= 4.5:1).
            ZStack {
                tintGradient
                image.resizable().scaledToFill()
                LinearGradient(stops: [
                    .init(color: .black.opacity(0), location: 0.30),
                    .init(color: .black.opacity(0.55), location: 0.62),
                    .init(color: .black.opacity(0.88), location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
        } else {
            tintGradient
        }
    }

    @ViewBuilder
    private var tintGradient: some View {
        if let tint {
            let top = WidgetArtworkTint.darkened(tint, maxLuminance: 0.085, scale: 0.85)
            let bottom = WidgetArtworkTint.darkened(tint, maxLuminance: 0.022, scale: 0.45)
            LinearGradient(colors: [Color(red: top.0, green: top.1, blue: top.2),
                                    Color(red: bottom.0, green: bottom.1, blue: bottom.2)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        } else if colorScheme == .dark {
            LinearGradient(colors: [WP.highlight, WP.page], startPoint: .top, endPoint: .bottom)
        } else {
            LinearGradient(colors: [.white, WP.lightPage], startPoint: .top, endPoint: .bottom)
        }
    }

    // MARK: Small

    @ViewBuilder
    private var small: some View {
        if !entry.hasSession {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    placeholderTile(size: 44, glyph: 18)
                    Spacer(minLength: 0)
                    mark
                }
                Spacer(minLength: 8)
                Text("Play something in BitChord")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(3)
                    .minimumScaleFactor(0.85)
                    .widgetAccentable()
                Text("Tap to open")
                    .font(.caption)
                    .foregroundStyle(fg2)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if showsBackground && artworkImage != nil {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    mark.padding(5).background(.black.opacity(0.32), in: Circle())
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 6) {
                    titleStack(titleFont: .subheadline.weight(.bold), titleLines: 2, onArt: true)
                    Spacer(minLength: 0)
                    playButton(size: 36, onArt: true)
                }
            }
            .foregroundStyle(.white)
        } else {
            // No art, or tinted/clear Home Screen where the background is removed.
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    artwork
                        .frame(width: 52, height: 52)
                        .clipShape(.rect(cornerRadius: 6, style: .continuous))
                    Spacer(minLength: 0)
                    mark
                }
                Spacer(minLength: 6)
                HStack(alignment: .bottom, spacing: 6) {
                    titleStack(titleFont: .subheadline.weight(.bold), titleLines: 2)
                    Spacer(minLength: 0)
                    playButton(size: 36)
                }
            }
        }
    }

    // MARK: Medium

    @ViewBuilder
    private var medium: some View {
        if !entry.hasSession {
            HStack(spacing: 14) {
                placeholderTile(size: nil, glyph: 34)
                    .aspectRatio(1, contentMode: .fit)
                emptyCopy(titleFont: .headline)
            }
        } else {
            HStack(spacing: 14) {
                artwork
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: WP.artRadius, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                VStack(alignment: .leading, spacing: 0) {
                    statusRow
                    Spacer(minLength: 4)
                    titleStack(titleFont: .headline, titleLines: 1)
                    Spacer(minLength: 6)
                    progressBar
                    controls(playSize: 38, spread: true)
                        .padding(.top, 2)
                }
            }
        }
    }

    // MARK: Large

    @ViewBuilder
    private var large: some View {
        if !entry.hasSession {
            VStack(alignment: .leading, spacing: 16) {
                HStack { Spacer(minLength: 0); mark }
                placeholderTile(size: 150, glyph: 54)
                emptyCopy(titleFont: .title3.weight(.bold))
                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 14) {
                    artwork
                        .frame(width: 150, height: 150)
                        .clipShape(.rect(cornerRadius: WP.artRadius, style: .continuous))
                        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                    VStack(alignment: .leading, spacing: 0) {
                        statusRow
                        Spacer(minLength: 6)
                        titleStack(titleFont: .title3.weight(.bold), titleLines: 2)
                    }
                    .frame(height: 150)
                }
                Spacer(minLength: 12)
                progressBar
                timeRow.padding(.top, 5)
                controls(playSize: 54, spread: false)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                Spacer(minLength: 10)
                upNext
            }
        }
    }

    @ViewBuilder
    private var upNext: some View {
        if let title = entry.upNextTitle, !title.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Rectangle().fill(fg.opacity(0.12)).frame(height: 1)
                HStack(spacing: 10) {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(fg2)
                        .frame(width: 32, height: 32)
                        .background(fg.opacity(0.10), in: .rect(cornerRadius: 4, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Up next")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(fg2)
                        Text(entry.upNextArtist.map { $0.isEmpty ? title : "\(title) · \($0.shownArtist)" } ?? title)
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Pieces

    /// Brand-free mark: a plain glyph, no logo.
    private var mark: some View {
        Image(systemName: "music.note")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(darkSurface ? Color.white.opacity(0.9) : Color.black.opacity(0.8))
            .widgetAccentable()
            .accessibilityHidden(true)
    }

    private var statusRow: some View {
        HStack(spacing: 5) {
            Image(systemName: entry.playing ? "waveform" : "pause.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(entry.playing ? accent : fg2)
                .widgetAccentable()
            Text(entry.playing ? "Now playing" : "Paused")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(fg2)
                .lineLimit(1)
            Spacer(minLength: 0)
            mark
        }
    }

    private func titleStack(titleFont: Font, titleLines: Int, onArt: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.title)
                .font(titleFont)
                .lineLimit(titleLines)
                .minimumScaleFactor(0.85)
                .widgetAccentable()
            HStack(spacing: 4) {
                if entry.isExplicit {
                    Text(verbatim: "E")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(darkSurface || onArt ? .black : .white)
                        .frame(width: 13, height: 13)
                        .background(onArt ? .white.opacity(0.8) : fg2, in: .rect(cornerRadius: 2))
                        .accessibilityLabel("Explicit")
                }
                Text(entry.artist.shownArtist)
                    .font(.caption)
                    .foregroundStyle(onArt ? .white.opacity(0.78) : fg2)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var progressBar: some View {
        if entry.duration > 0 {
            Group {
                if entry.playing, let range = entry.progressRange, range.upperBound > .now {
                    // Self-animating while playing; no timeline entries needed.
                    ProgressView(timerInterval: range, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                        .progressViewStyle(.linear)
                        .tint(fg)
                        .labelsHidden()
                } else {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(fg.opacity(0.25))
                            Capsule().fill(fg).frame(width: max(4, geo.size.width * entry.progressFraction))
                                .widgetAccentable()
                        }
                    }
                    .frame(height: 4)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Playback progress")
            .accessibilityValue(Text(verbatim: "\(Int((entry.progressFraction * 100).rounded()))%"))
        }
    }

    @ViewBuilder
    private var timeRow: some View {
        if entry.duration > 0 {
            HStack {
                if entry.playing, let range = entry.progressRange, range.upperBound > .now {
                    Text(timerInterval: range, countsDown: false)
                } else {
                    Text(verbatim: Self.clock(entry.progressFraction * entry.duration))
                }
                Spacer(minLength: 8)
                Text(verbatim: Self.clock(entry.duration))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(fg2)
        }
    }

    private static func clock(_ seconds: Double) -> String {
        let s = Int(max(seconds, 0).rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func controls(playSize: CGFloat, spread: Bool) -> some View {
        HStack(spacing: spread ? 0 : 34) {
            Button(intent: WidgetTransportIntent(command: "previous")) {
                Image(systemName: "backward.fill")
                    .font(.system(size: playSize * 0.46, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Previous track")
            .disabled(!entry.canPrevious)
            .opacity(entry.canPrevious ? 1 : 0.35)
            if spread { Spacer(minLength: 0) }
            playButton(size: playSize)
            if spread { Spacer(minLength: 0) }
            Button(intent: WidgetTransportIntent(command: "next")) {
                Image(systemName: "forward.fill")
                    .font(.system(size: playSize * 0.46, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Next track")
            .disabled(!entry.canNext)
            .opacity(entry.canNext ? 1 : 0.35)
        }
        .buttonStyle(.plain)
        .foregroundStyle(fg)
    }

    /// Round play/pause: light disc, dark glyph (inverted on light surfaces).
    private func playButton(size: CGFloat, onArt: Bool = false) -> some View {
        let disc: Color = onArt || darkSurface ? .white : .black
        let glyph: Color = onArt || darkSurface ? .black : .white
        return Button(intent: WidgetTransportIntent(command: entry.playing ? "pause" : "play")) {
            ZStack {
                Circle().fill(disc).widgetAccentable()
                Image(systemName: entry.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(fullColor ? glyph : .black)
                    .offset(x: entry.playing ? 0 : size * 0.035)
            }
            .frame(width: size, height: size)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.playing ? "Pause" : "Play")
        .accessibilityValue(entry.title)
    }

    private func emptyCopy(titleFont: Font) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Spacer(minLength: 0); if family != .systemLarge { mark } }
            Spacer(minLength: 0)
            Text("Nothing playing")
                .font(titleFont)
                .lineLimit(1)
                .widgetAccentable()
            Text("Play something in BitChord")
                .font(.subheadline)
                .foregroundStyle(fg2)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func placeholderTile(size: CGFloat?, glyph: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size.map { $0 < 60 ? 6 : WP.artRadius } ?? WP.artRadius, style: .continuous)
                .fill(LinearGradient(colors: [fg.opacity(0.16), fg.opacity(0.06)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "music.note")
                .font(.system(size: glyph, weight: .semibold))
                .foregroundStyle(fg.opacity(0.6))
                .widgetAccentable()
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var artworkImage: Image? {
        guard let data = entry.artwork, let image = platformImage(data) else { return nil }
        return Image(platform: image)
    }

    @ViewBuilder
    private var artwork: some View {
        if let image = artworkImage {
            image
                .resizable()
                .widgetAccentedRenderingMode(.accentedDesaturated)
                .scaledToFill()
                .accessibilityHidden(true)
        } else {
            ZStack {
                LinearGradient(colors: [Color(rgb: 0x3E3E3E), Color(rgb: 0x1A1A1A)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .accessibilityHidden(true)
        }
    }
}

// MARK: - Lock Screen (iOS)

#if os(iOS)
struct AccessoryCircularView: View {
    var entry: MediaWidgetEntry

    var body: some View {
        if entry.hasSession {
            Button(intent: WidgetTransportIntent(command: entry.playing ? "pause" : "play")) {
                ZStack {
                    AccessoryWidgetBackground()
                    ring.padding(4)
                    Image(systemName: entry.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 20, weight: .bold))
                        .offset(x: entry.playing ? 0 : 1.5)
                        .widgetAccentable()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.playing ? "Pause" : "Play")
            .accessibilityValue(entry.title)
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "music.note")
                    .font(.system(size: 20, weight: .semibold))
                    .widgetAccentable()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("Open BitChord")
        }
    }

    @ViewBuilder
    private var ring: some View {
        if entry.duration > 0 {
            if entry.playing, let range = entry.progressRange, range.upperBound > .now {
                ProgressView(timerInterval: range, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.circular)
                    .widgetAccentable()
            } else {
                ZStack {
                    Circle().stroke(.white.opacity(0.25), lineWidth: 3.5)
                    Circle().trim(from: 0, to: entry.progressFraction)
                        .stroke(.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .widgetAccentable()
                }
            }
        }
    }
}

struct AccessoryRectangularView: View {
    var entry: MediaWidgetEntry

    var body: some View {
        if entry.hasSession {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Label {
                        Text(entry.playing ? "Now playing" : "Paused")
                    } icon: {
                        Image(systemName: entry.playing ? "waveform" : "pause.fill")
                    }
                    .font(.caption2.weight(.semibold))
                    .labelStyle(CompactLabelStyle())
                    .foregroundStyle(.secondary)
                    Text(entry.title)
                        .font(.headline)
                        .lineLimit(1)
                        .widgetAccentable()
                    Text(entry.artist.shownArtist)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(intent: WidgetTransportIntent(command: entry.playing ? "pause" : "play")) {
                    Image(systemName: entry.playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 28))
                        .widgetAccentable()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.playing ? "Pause" : "Play")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Label("BitChord", systemImage: "music.note")
                    .font(.headline)
                    .widgetAccentable()
                Text("Play something in BitChord")
                    .font(.caption)
                    .lineLimit(2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}

struct AccessoryInlineView: View {
    var entry: MediaWidgetEntry

    var body: some View {
        if entry.hasSession {
            Label {
                Text(entry.artist.isEmpty ? entry.title : "\(entry.title) · \(entry.artist.shownArtist)")
            } icon: {
                Image(systemName: entry.playing ? "waveform" : "music.note")
            }
        } else {
            Label("Play something in BitChord", systemImage: "music.note")
        }
    }
}
#endif

// MARK: - Platform image

#if os(macOS)
func platformImage(_ data: Data) -> NSImage? { NSImage(data: data) }
extension Image {
    init(platform image: NSImage) { self.init(nsImage: image) }
}
#else
func platformImage(_ data: Data) -> UIImage? { UIImage(data: data) }
extension Image {
    init(platform image: UIImage) { self.init(uiImage: image) }
}
#endif
