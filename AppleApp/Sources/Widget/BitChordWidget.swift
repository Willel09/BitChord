import Foundation
import SwiftUI
import WidgetKit
import AppIntents
import ImageIO

// The §9 widget, snapshot-driven per the parity contract: ready-to-play
// state with no position, prev/next availability dimmed not removed, dark
// gradient placeholder when there is no art, single-entry timeline pushed by
// WidgetStatePublisher. The extension never links native-core and never
// touches the network. Tapping opens the player (deep link §9).

private let groupDefaults = UserDefaults(suiteName: "group.app.bitchord.BitChord")

struct MediaWidgetEntry: TimelineEntry {
    let date: Date
    let title: String
    let artist: String
    let playing: Bool
    let canNext: Bool
    let canPrevious: Bool
    let artwork: Data?
    let hasSession: Bool

    /// Upstream's last-played fallback: the widget is never blank after a
    /// first play, so an empty snapshot renders the placeholder, not nothing.
    static let empty = MediaWidgetEntry(
        date: .now, title: "BitChord", artist: "Nothing queued",
        playing: false, canNext: false, canPrevious: false,
        artwork: nil, hasSession: false
    )
}

struct MediaWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> MediaWidgetEntry { snapshot() }

    func getSnapshot(in context: Context, completion: @escaping (MediaWidgetEntry) -> Void) {
        completion(snapshot())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MediaWidgetEntry>) -> Void) {
        // Single entry: freshness is push-driven by WidgetStatePublisher's
        // reloadTimelines, never polled (spec §9).
        completion(Timeline(entries: [snapshot()], policy: .never))
    }

    private func snapshot() -> MediaWidgetEntry {
        guard let defaults = groupDefaults, let title = defaults.string(forKey: "widget.title") else {
            return .empty
        }
        return MediaWidgetEntry(
            date: .now,
            title: title,
            artist: defaults.string(forKey: "widget.artist") ?? "",
            playing: defaults.bool(forKey: "widget.playing"),
            canNext: defaults.bool(forKey: "widget.canNext"),
            canPrevious: defaults.bool(forKey: "widget.canPrevious"),
            artwork: defaults.string(forKey: "widget.artworkPath").flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) },
            hasSession: true
        )
    }
}

private enum WP {
    static let page = Color(red: 0.07, green: 0.07, blue: 0.07)      // #121212
    static let green = Color(red: 0.118, green: 0.843, blue: 0.376)  // #1ED760
    static let subdued = Color(red: 0.70, green: 0.70, blue: 0.70)   // #B3B3B3
}

/// Average colour of the artwork via a 1x1 draw, darkened for white-text contrast.
private func tintColor(_ data: Data?) -> Color {
    guard let data, let cg = cgImage(data) else { return WP.page }
    var px = [UInt8](repeating: 0, count: 4)
    let ok = px.withUnsafeMutableBytes { buf -> Bool in
        guard let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return true
    }
    guard ok else { return WP.page }
    let k = 0.55
    return Color(red: Double(px[0]) / 255 * k, green: Double(px[1]) / 255 * k, blue: Double(px[2]) / 255 * k)
}

struct MediaWidgetView: View {
    var entry: MediaWidgetEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            #if os(iOS)
            switch family {
            case .accessoryCircular: accessoryCircular
            case .accessoryRectangular: accessoryRectangular
            case .accessoryInline: accessoryInline
            default: homeContent
            }
            #else
            homeContent
            #endif
        }
        .widgetURL(URL(string: "bitchord://open-player"))
    }

    private var homeContent: some View {
        content
            .containerBackground(for: .widget) {
                LinearGradient(colors: [entry.hasSession ? tintColor(entry.artwork) : WP.page, WP.page],
                               startPoint: .top, endPoint: .bottom)
            }
    }

    #if os(iOS)
    private var accessoryCircular: some View {
        ZStack {
            AccessoryWidgetBackground()
            Image(systemName: entry.playing ? "pause.fill" : "play.fill")
                .font(.title3)
                .widgetAccentable()
        }
    }

    private var accessoryRectangular: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).font(.headline).lineLimit(1).widgetAccentable()
                Text(entry.artist).font(.caption).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: entry.playing ? "waveform" : "pause.fill")
        }
    }

    private var accessoryInline: some View {
        Text(entry.hasSession ? "\(entry.title) · \(entry.artist)" : "BitChord")
    }
    #endif

    @ViewBuilder
    private var content: some View {
        if !entry.hasSession {
            VStack(spacing: 6) {
                Image(systemName: "music.note").foregroundStyle(WP.subdued)
                Text("BitChord").font(.callout.weight(.bold)).foregroundStyle(.white)
            }
        } else if family == .systemLarge {
            VStack(alignment: .leading, spacing: 14) {
                artwork
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(.rect(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                HStack {
                    titleBlock(titleFont: .title3.weight(.bold))
                    Spacer(minLength: 0)
                }
                controls(spacing: 28, size: 44)
                    .frame(maxWidth: .infinity)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    artwork
                        .frame(width: 56, height: 56)
                        .clipShape(.rect(cornerRadius: 8, style: .continuous))
                    titleBlock(titleFont: .callout.weight(.bold))
                    Spacer(minLength: 0)
                    if family == .systemSmall {
                        EmptyView()
                    }
                }
                if family != .systemSmall {
                    controls(spacing: 22, size: 36)
                }
            }
            .padding(4)
        }
    }

    private func titleBlock(titleFont: Font) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.title)
                .font(titleFont)
                .foregroundStyle(.white)
                .lineLimit(family == .systemSmall ? 2 : 1)
            Text(entry.artist)
                .font(.caption)
                .foregroundStyle(WP.subdued)
                .lineLimit(1)
            if family != .systemLarge {
                HStack(spacing: 5) {
                    Image(systemName: entry.playing ? "waveform" : "play.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text(entry.playing ? "Playing" : "Ready to play")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(entry.playing ? WP.green : WP.subdued)
            }
        }
    }

    private func controls(spacing: CGFloat, size: CGFloat) -> some View {
        HStack(spacing: spacing) {
            Button(intent: WidgetTransportIntent(command: "previous")) {
                Image(systemName: "backward.fill").font(.title3)
            }
            .disabled(!entry.canPrevious)
            .opacity(entry.canPrevious ? 1 : 0.4)
            Button(intent: WidgetTransportIntent(command: "toggle")) {
                Image(systemName: entry.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: size * 0.45, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: size, height: size)
                    .background(Circle().fill(.white))
            }
            Button(intent: WidgetTransportIntent(command: "next")) {
                Image(systemName: "forward.fill").font(.title3)
            }
            .disabled(!entry.canNext)
            .opacity(entry.canNext ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private var artwork: some View {
        if let data = entry.artwork, let image = platformImage(data) {
            Image(platform: image)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.16, green: 0.16, blue: 0.16), WP.page],
                    startPoint: .top, endPoint: .bottom
                )
                Image(systemName: "music.note")
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }
}

private func cgImage(_ data: Data) -> CGImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(src, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 32,
        kCGImageSourceCreateThumbnailWithTransform: true,
    ] as CFDictionary)
}

#if os(macOS)
private func platformImage(_ data: Data) -> NSImage? { NSImage(data: data) }
private extension Image {
    init(platform image: NSImage) { self.init(nsImage: image) }
}
#else
private func platformImage(_ data: Data) -> UIImage? { UIImage(data: data) }
private extension Image {
    init(platform image: UIImage) { self.init(uiImage: image) }
}
#endif

struct BitChordMediaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BitChordMediaWidget", provider: MediaWidgetProvider()) { entry in
            MediaWidgetView(entry: entry)
        }
        .configurationDisplayName("BitChord")
        .description("Now-playing state, transport controls, and a tap back into the player.")
        // systemSmall ~= upstream square, systemMedium ~= upstream wide (spec §9).
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge,
                            .accessoryCircular, .accessoryRectangular, .accessoryInline])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        #endif
    }
}

@main
struct BitChordWidgetBundle: WidgetBundle {
    var body: some Widget {
        BitChordMediaWidget()
        #if os(iOS)
        BitChordPlayPauseControl()
        #endif
    }
}

struct WidgetTransportIntent: AppIntent {
    static var title: LocalizedStringResource = "BitChord Transport"
    static var isDiscoverable = false

    @Parameter(title: "Command")
    var command: String

    init() { command = "toggle" }
    init(command: String) { self.command = command }

    func perform() async throws -> some IntentResult {
        UserDefaults(suiteName: "group.app.bitchord.BitChord")?.set(command, forKey: "widget.command")
        return .result()
    }
}

#if os(iOS)
/// iOS 18 Control Center / Lock Screen control; reuses the same transport intent.
struct BitChordPlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "BitChordPlayPauseControl") {
            ControlWidgetButton(action: WidgetTransportIntent(command: "toggle")) {
                Label("Play/Pause", systemImage: "playpause.fill")
            }
        }
        .displayName("BitChord Play/Pause")
    }
}
#endif
