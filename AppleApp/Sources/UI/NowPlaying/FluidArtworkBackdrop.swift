import SwiftUI
import CoreImage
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

/// The player's backdrop: the cover itself, mirrored over itself, pushed in
/// saturation and blurred into soft colour fields, under a vignette and a
/// darker foot for the controls.
///
/// Cost: rendered **once per track**, off the main actor, into a tiny bitmap
/// that is then only scaled up. No timer, no live blur and no shader, so a
/// player left open costs nothing per frame. A new track cross-fades once.
struct FluidArtworkBackdrop: View {
    let entry: QueueEntry?
    let isPlaying: Bool

    @State private var render: CGImage?
    @State private var renderID = 0
    @State private var loadedKey: String?
    @Environment(\.windowOnScreen) private var onScreen

    private typealias Tuning = PlayerArtMotion.Backdrop

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Color(hex: 0x0A0A0A)
                if let render {
                    Image(decorative: render, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .id(renderID)
                        .transition(.opacity)
                }
                // Readability: an even shade, a vignette and a darker foot.
                Color.black.opacity(Tuning.shade)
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
        .task(id: paletteKey) { if onScreen { await load() } }
    }

    private var paletteKey: String {
        guard onScreen else { return "hidden" }
        guard let entry else { return "none" }
        return "\(entry.id)|\(entry.thumbnailUrl ?? "")|\(entry.artworkData?.count ?? 0)"
    }

    private func load() async {
        guard let entry, loadedKey != paletteKey else { return }
        let key = paletteKey
        var data = entry.artworkData
        if data == nil, let url = entry.thumbnailUrl,
           let image = await ArtworkCache.shared.load(SharedArtwork.sized(url, 120) ?? url) {
            data = FluidPalette.encoded(image)
        }
        let seed = entry.id.hashValue
        let source = data
        let (colors, image) = await Task.detached(priority: .utility) {
            (FluidPalette.vivid(from: source, seed: seed), BackdropRender.image(from: source))
        }.value
        guard !Task.isCancelled else { return }
        if source != nil { loadedKey = key }
        // A colour cross-fade, not motion: it runs under Reduce Motion too.
        withAnimation(.easeInOut(duration: Tuning.colorFade)) {
            // A sleeve that could not be read falls back to its palette.
            render = image ?? BackdropRender.image(colors: colors)
            renderID &+= 1
        }
        PlayerAccent.shared.update(from: colors, animated: true)
    }
}

/// Draws the backdrop bitmap: once per cover, at `Tuning.renderSide` pixels.
private enum BackdropRender {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    nonisolated static func image(from data: Data?) -> CGImage? {
        guard let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: Int(PlayerArtMotion.Backdrop.renderSide),
              ] as CFDictionary)
        else { return nil }
        return draw { context, side in
            let full = CGRect(x: 0, y: 0, width: side, height: side)
            context.draw(thumb, in: full)
            // Two turned copies spread the sleeve's colours across the page,
            // so no single corner of the cover owns a whole side of it.
            for (rect, turns, alpha) in [
                (CGRect(x: -side * 0.15, y: side * 0.35, width: side * 0.9, height: side * 0.9), 2.0, 0.6),
                (CGRect(x: side * 0.4, y: -side * 0.2, width: side * 0.8, height: side * 0.8), 1.0, 0.55),
            ] {
                context.saveGState()
                context.translateBy(x: rect.midX, y: rect.midY)
                context.rotate(by: .pi / 2 * turns)
                context.setAlpha(alpha)
                context.addEllipse(in: CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height))
                context.clip()
                context.draw(thumb, in: CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height))
                context.restoreGState()
            }
        }
    }

    static func image(colors: [Color]) -> CGImage? {
        draw { context, side in
            let spots: [(CGFloat, CGFloat)] = [(0.2, 0.8), (0.85, 0.75), (0.7, 0.2), (0.2, 0.2), (0.5, 0.55)]
            for (i, spot) in spots.enumerated() where !colors.isEmpty {
                #if os(macOS)
                let color = NSColor(colors[i % colors.count]).cgColor
                #else
                let color = UIColor(colors[i % colors.count]).cgColor
                #endif
                context.setFillColor(color)
                context.fillEllipse(in: CGRect(x: side * (spot.0 - 0.45), y: side * (spot.1 - 0.45), width: side * 0.9, height: side * 0.9))
            }
        }
    }

    private nonisolated static func draw(_ body: (CGContext, CGFloat) -> Void) -> CGImage? {
        let side = PlayerArtMotion.Backdrop.renderSide
        guard let bitmap = CGContext(
            data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        bitmap.setFillColor(CGColor(gray: 0.05, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: side, height: side))
        body(bitmap, side)
        guard let flat = bitmap.makeImage() else { return nil }
        let input = CIImage(cgImage: flat)
        let graded = input.clampedToExtent()
            .applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: PlayerArtMotion.Backdrop.saturationBoost,
            ])
            // Pulls white and yellow sleeves down so white text stays readable.
            .applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0.03), "inputPoint1": CIVector(x: 0.25, y: 0.21),
                "inputPoint2": CIVector(x: 0.5, y: 0.35), "inputPoint3": CIVector(x: 0.75, y: 0.44),
                "inputPoint4": CIVector(x: 1, y: 0.5),
            ])
            .applyingGaussianBlur(sigma: PlayerArtMotion.Backdrop.blur)
            .cropped(to: input.extent)
        return context.createCGImage(graded, from: input.extent)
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
