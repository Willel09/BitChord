import SwiftUI
import Combine
import ImageIO
import BitChordShared
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The current cover's accent, set once per track by the backdrop's palette
/// pass: the play button's glow and the Mac's artist tint read it.
@MainActor @Observable
final class PlayerAccent {
    static let shared = PlayerAccent()
    private(set) var glow: Color = .white.opacity(0)
    private(set) var artistTint: Color = DS.Palette.textSubdued

    func update(from palette: [Color], animated: Bool) {
        guard let accent = FluidPalette.mostVivid(palette) else { return }
        let apply = {
            self.glow = accent
            self.artistTint = FluidPalette.tint(accent)
        }
        if animated { withAnimation(.easeInOut(duration: PlayerArtMotion.Backdrop.colorFade), apply) } else { apply() }
    }
}

/// The player's backdrop: the legacy single wash when that switch is on,
/// otherwise the fluid artwork mesh.
struct PlayerBackdrop: View {
    let entry: QueueEntry?
    let isPlaying: Bool

    var body: some View {
        if PlatformSettings.shared.getBoolean(key: "legacy_mesh_gradient", default: false) {
            MeshBackdrop(seed: entry?.id.hashValue ?? 0, artwork: entry?.artworkData, style: .player)
        } else {
            FluidArtworkBackdrop(entry: entry, isPlaying: isPlaying)
        }
    }
}

/// Apple Music-style backdrop: five vivid blobs sampled from the cover,
/// drifting on their own slow periods under a heavy blur, with a soft
/// vignette and a readability foot.
///
/// Cost: the blobs are drawn at 1/8 of the screen and blurred there, then
/// scaled up — 64× fewer pixels through the blur than a full-size pass — and
/// the timeline ticks at 15 fps. It ticks only while playing (or paused for
/// under 2 s), the scene is active, the Mac window is visible, Low Power
/// Mode is off and motion is allowed; otherwise the blobs freeze where they
/// are into a static gradient and nothing is evaluated at all.
struct FluidArtworkBackdrop: View {
    let entry: QueueEntry?
    let isPlaying: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerArtMotion.enabledKey) private var motionOn = true
    @State private var palette: [Color] = FluidPalette.fallback
    @State private var windowVisible = true
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    /// Paused for longer than the grace period.
    @State private var settled = false
    /// The drift clock: effective time = now − offset, or the frozen value.
    @State private var clockOffset: Double = 0
    @State private var frozenAt: Double? = 0

    private typealias Tuning = PlayerArtMotion.Backdrop

    private var running: Bool {
        !settled && windowVisible && !lowPower && scenePhase == .active
            && !PlayerArtMotion.reduced(reduceMotion, enabled: motionOn)
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let small = CGSize(width: max(1, size.width / Tuning.downscale),
                               height: max(1, size.height / Tuning.downscale))
            ZStack {
                Color(hex: 0x0A0A0A)
                TimelineView(.animation(minimumInterval: 1 / Tuning.fps, paused: !running)) { context in
                    let now = context.date.timeIntervalSinceReferenceDate
                    FluidBlobs(palette: palette, time: frozenAt ?? (now - clockOffset), size: small)
                }
                .frame(width: small.width, height: small.height)
                .blur(radius: Tuning.blur / Tuning.downscale)
                .scaleEffect(Tuning.downscale, anchor: .topLeading)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipped()
                // Readability: a soft vignette and a darker foot under the deck.
                RadialGradient(
                    colors: [.clear, .black.opacity(Tuning.vignette)],
                    center: .center,
                    startRadius: min(size.width, size.height) * 0.25,
                    endRadius: max(size.width, size.height) * 0.75
                )
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.35),
                        .init(color: .black.opacity(Tuning.footDim), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                // Apple Music dims the backdrop a little on pause.
                Color.black.opacity(isPlaying ? 0 : Tuning.pausedDim)
                    .animation(.easeInOut(duration: 0.6), value: isPlaying)
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onWindowVisibilityChange { windowVisible = $0 }
        .onReceive(
            NotificationCenter.default
                .publisher(for: .NSProcessInfoPowerStateDidChange)
                .receive(on: RunLoop.main)
        ) { _ in
            let now = ProcessInfo.processInfo.isLowPowerModeEnabled
            if now != lowPower { lowPower = now }
        }
        .onAppear { setClock(running: running) }
        .onChange(of: running) { _, now in setClock(running: now) }
        .task(id: isPlaying) {
            if isPlaying {
                settled = false
            } else {
                try? await Task.sleep(for: .seconds(Tuning.pauseGrace))
                guard !Task.isCancelled else { return }
                settled = true
            }
        }
        .task(id: paletteKey) { await loadPalette() }
    }

    private var paletteKey: String {
        guard let entry else { return "none" }
        return "\(entry.id)|\(entry.thumbnailUrl ?? "")|\(entry.artworkData?.count ?? 0)"
    }

    private func setClock(running: Bool) {
        let now = Date().timeIntervalSinceReferenceDate
        if running {
            if let frozenAt { clockOffset = now - frozenAt }
            frozenAt = nil
        } else if frozenAt == nil {
            frozenAt = now - clockOffset
        }
    }

    private func loadPalette() async {
        guard let entry else { return }
        var data = entry.artworkData
        if data == nil, let url = entry.thumbnailUrl,
           let image = await ArtworkCache.shared.load(SharedArtwork.sized(url, 120) ?? url) {
            data = FluidPalette.encoded(image)
        }
        let seed = entry.id.hashValue
        let source = data
        let colors = await Task.detached(priority: .utility) {
            FluidPalette.vivid(from: source, seed: seed)
        }.value
        guard !Task.isCancelled else { return }
        // A colour cross-fade, not motion: it runs under Reduce Motion too.
        withAnimation(.easeInOut(duration: Tuning.colorFade)) { palette = colors }
        PlayerAccent.shared.update(from: colors, animated: true)
    }
}

/// The blobs at one instant. Plain circles, no Canvas: five fills, five
/// positions, evaluated only on the 15 fps ticks.
private struct FluidBlobs: View {
    let palette: [Color]
    let time: Double
    let size: CGSize

    // Anchor, drift amplitude (fractions of the size), periods (s), phase.
    private static let blobs: [(ax: CGFloat, ay: CGFloat, dx: CGFloat, dy: CGFloat, px: Double, py: Double, phase: Double, r: CGFloat)] = [
        (0.22, 0.18, 0.18, 0.12, 23, 29, 0.0, 0.95),
        (0.80, 0.22, 0.16, 0.14, 27, 21, 1.3, 0.85),
        (0.70, 0.70, 0.20, 0.16, 25, 30, 2.6, 1.0),
        (0.25, 0.78, 0.17, 0.13, 29, 24, 3.9, 0.9),
        (0.50, 0.45, 0.22, 0.18, 21, 26, 5.2, 0.75),
    ]

    var body: some View {
        let unit = max(size.width, size.height)
        ZStack(alignment: .topLeading) {
            ForEach(0..<Self.blobs.count, id: \.self) { i in
                let b = Self.blobs[i]
                let x = (b.ax + b.dx * CGFloat(sin(2 * .pi * time / b.px + b.phase))) * size.width
                let y = (b.ay + b.dy * CGFloat(cos(2 * .pi * time / b.py + b.phase * 0.7))) * size.height
                let d = unit * b.r
                Circle()
                    .fill(palette[i % palette.count])
                    .frame(width: d, height: d)
                    .position(x: x, y: y)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

enum FluidPalette {
    static let fallback: [Color] = [
        Color(hue: 0.72, saturation: 0.6, brightness: 0.45),
        Color(hue: 0.97, saturation: 0.55, brightness: 0.7),
        Color(hue: 0.56, saturation: 0.6, brightness: 0.5),
        Color(hue: 0.07, saturation: 0.6, brightness: 0.75),
        Color(hue: 0.82, saturation: 0.5, brightness: 0.55),
    ]

    /// Five distinct cover colours, saturation boosted and brights lifted so
    /// the mesh reads vivid rather than grey; a flat cover is spread by hue.
    nonisolated static func vivid(from data: Data?, seed: Int) -> [Color] {
        let tuning = PlayerArtMotion.Backdrop.self
        var hsb: [(h: CGFloat, s: CGFloat, b: CGFloat)] = []
        for color in ArtworkPalette.from(data: data, seed: seed) {
            let c = components(color)
            let close = hsb.contains { abs($0.h - c.h) < 0.04 && abs($0.b - c.b) < 0.1 }
            if !close { hsb.append(c) }
            if hsb.count == 5 { break }
        }
        if hsb.isEmpty { return fallback }
        var step: CGFloat = 1
        while hsb.count < 5 {
            let base = hsb[Int(step - 1) % hsb.count]
            hsb.append(((base.h + 0.06 * step).truncatingRemainder(dividingBy: 1), base.s, min(0.9, base.b + 0.12)))
            step += 1
        }
        return hsb.map { c in
            Color(
                hue: Double(c.h),
                saturation: Double(min(0.95, max(0.35, c.s * tuning.saturationBoost))),
                brightness: Double(min(tuning.maxBrightness, max(tuning.minBrightness, c.b * 1.15 + 0.06)))
            )
        }
    }

    /// The most saturated (then brightest) colour of a palette.
    static func mostVivid(_ palette: [Color]) -> Color? {
        palette.max { a, b in
            let x = components(a), y = components(b)
            return x.s * x.b < y.s * y.b
        }
    }

    /// A readable secondary-text tint: the accent's hue, light and gently
    /// saturated so it reads on any backdrop.
    static func tint(_ color: Color) -> Color {
        let c = components(color)
        return Color(hue: Double(c.h), saturation: Double(min(0.45, c.s * 0.5)), brightness: 0.92)
    }

    nonisolated static func encoded(_ image: PlatformImage) -> Data? {
        #if os(iOS)
        image.pngData()
        #else
        image.tiffRepresentation
        #endif
    }

    private nonisolated static func components(_ color: Color) -> (h: CGFloat, s: CGFloat, b: CGFloat) {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if os(macOS)
        NSColor(color).usingColorSpace(.deviceRGB)?.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        #else
        UIColor(color).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        #endif
        return (h, s, b)
    }
}
