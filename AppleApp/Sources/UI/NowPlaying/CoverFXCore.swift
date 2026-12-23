import SwiftUI
import CoreGraphics
import ImageIO

// "Living Cover": the drawing half of the still-cover effects. Pure SwiftUI,
// no app dependencies, so the same code renders in the player and in the
// offscreen check (scripts/cover-fx-render). Everything here is a function of
// one snapshot — the progress of whichever events are running — so the
// scheduler (LivingCover.swift) decides *when*, this decides *what*.
//
// Built from gradients, blend modes and copies of the (already decoded) art:
// the GPU composites it, nothing is processed on the CPU per frame.

/// The effects a still cover cycles through.
enum CoverFXKind: String, CaseIterable, Sendable {
    /// Anamorphic streak + ring/hex ghosts crossing the cover diagonally.
    case flare
    /// Glossy foil sheen with a faint rainbow fringe.
    case sheen
    /// Rings of light spreading from a point, with a slight bulge.
    case ripple
    /// Fake depth: the bright layer drifts against the rest on a Lissajous
    /// path, highlights bloom.
    case depth
    /// Track change: RGB channels split and grain shimmers, then settle.
    case aberration
    /// Rare accent: a punch-in zoom with a zoom-streak ghost.
    case punch
}

/// Everything the compositor needs for one frame.
struct CoverFXSnapshot: Equatable {
    /// 1 = Lively, ~0.55 = Subtle.
    var intensity: CGFloat = 1
    /// The slow zoom-in that every event nudges forward.
    var kenBurns: CGFloat = 1
    /// Colour of the cover's brightest region (flare/ghost tint).
    var accent: Color = Color(red: 1, green: 0.92, blue: 0.8)
    /// Progress 0…1 of each running event (nil = not running).
    var flare: CGFloat?
    var sheen: CGFloat?
    var ripple: CGFloat?
    /// Unit point the ripple spreads from.
    var ripplePoint: UnitPoint = .center
    /// 1 for the ambient ripple, 2 for the play/pause pulse.
    var rippleStrength: CGFloat = 1
    var depth: CGFloat?
    var aberration: CGFloat?
    var punch: CGFloat?
    /// Seed for the flare path and the grain jitter.
    var seed: UInt64 = 0
    var frame: Int = 0

    var isIdle: Bool {
        flare == nil && sheen == nil && ripple == nil && depth == nil && aberration == nil && punch == nil
    }
}

/// Tuning for the drawing. Timing lives with the scheduler.
enum CoverFXStyle {
    static let kenBurnsStep: CGFloat = 0.008
    static let kenBurnsMax: CGFloat = 1.06
    static let punchZoom: CGFloat = 0.05
    /// Ripple bulge at strength 1 (≈ 3 pt on a 300 pt card).
    static let rippleBulge: CGFloat = 0.01
    static let depthOffset: CGFloat = 3.5
    static let aberrationOffset: CGFloat = 5
}

/// Draws the art with the snapshot's effects, clipped to `side`.
struct CoverFXCompositor<Art: View>: View {
    let art: Art
    let side: CGFloat
    let snapshot: CoverFXSnapshot

    var body: some View {
        let s = snapshot
        let i = s.intensity
        ZStack {
            Color.black
            if let a = s.aberration, a < 1 {
                channelSplit(a, intensity: i)
            } else {
                art.scaleEffect(baseScale, anchor: s.ripple != nil ? s.ripplePoint : .center)
            }
            if let d = s.depth { depthLayers(d, intensity: i) }
            if let p = s.punch {
                // Zoom-streak ghost: a larger copy flashing over the art.
                ForEach(1...3, id: \.self) { k in
                    art.scaleEffect(baseScale * (1 + 0.03 * CGFloat(k) * env(p)))
                        .opacity(Double(0.12 * env(p) * i))
                }
            }
            if s.flare != nil || s.sheen != nil || s.ripple != nil { lightOverlays }
        }
        .frame(width: side, height: side)
        .clipped()
    }

    private func env(_ p: CGFloat) -> CGFloat { max(0, sin(.pi * min(1, max(0, p)))) }
    private func ease(_ p: CGFloat) -> CGFloat { p * p * (3 - 2 * p) }

    private var baseScale: CGFloat {
        let s = snapshot
        var scale = s.kenBurns
        if let p = s.punch { scale *= 1 + CoverFXStyle.punchZoom * s.intensity * env(p) }
        if let p = s.ripple {
            scale *= 1 + CoverFXStyle.rippleBulge * s.rippleStrength * s.intensity * env(p) * (1 - p)
        }
        return scale
    }

    // MARK: Image layers

    /// R, G and B as three additive layers: aligned they add back up to the
    /// art exactly, so the split can open and close without a seam.
    private func channelSplit(_ a: CGFloat, intensity i: CGFloat) -> some View {
        let amount = CoverFXStyle.aberrationOffset * i * (1 - a) * (1 - a)
        // Slightly enlarged so the shifted channels never uncover an edge.
        let cover = baseScale * (1 + 2.4 * amount / max(1, side))
        return ZStack {
            art.scaleEffect(cover).colorMultiply(Color(red: 1, green: 0, blue: 0))
                .offset(x: amount, y: -amount * 0.3)
            art.scaleEffect(cover).colorMultiply(Color(red: 0, green: 1, blue: 0))
                .blendMode(.plusLighter)
            art.scaleEffect(cover).colorMultiply(Color(red: 0, green: 0, blue: 1))
                .offset(x: -amount, y: amount * 0.3)
                .blendMode(.plusLighter)
            CoverGrain.image
                .resizable(resizingMode: .tile)
                .frame(width: side + 128, height: side + 128)
                .offset(x: -CGFloat(snapshot.frame % 7) * 9, y: -CGFloat(snapshot.frame % 5) * 11)
                .frame(width: side, height: side)
                .opacity(Double(0.14 * i * (1 - a)))
                .blendMode(.overlay)
        }
        .compositingGroup()
    }

    /// The bright layer separated from the rest by a few points, plus a
    /// bloom on the highlights.
    private func depthLayers(_ d: CGFloat, intensity i: CGFloat) -> some View {
        let e = env(d)
        let amp = CoverFXStyle.depthOffset * i * e
        let dx = amp * sin(2 * .pi * d)
        let dy = amp * 0.7 * sin(4 * .pi * d + 0.6)
        return ZStack {
            art.scaleEffect(baseScale)
                .brightness(0.03)
                .mask { art.scaleEffect(baseScale).luminanceToAlpha() }
                .offset(x: dx, y: dy)
            art.scaleEffect(baseScale)
                .blur(radius: side * 0.035)
                .mask { art.scaleEffect(baseScale).luminanceToAlpha() }
                .opacity(Double(0.32 * e * i))
                .blendMode(.screen)
        }
    }

    // MARK: Light overlays

    @ViewBuilder
    private var lightOverlays: some View {
        let s = snapshot
        ZStack {
            if let p = s.flare { flare(p) }
            if let p = s.sheen { sheen(p) }
            if let p = s.ripple { rings(p) }
        }
        .frame(width: side, height: side)
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }

    private func flare(_ p: CGFloat) -> some View {
        let s = snapshot
        let e = pow(env(p), 1.2) * s.intensity
        // Diagonal path, mirrored per track by the seed.
        let flip = s.seed & 1 == 1
        let t = ease(p)
        let x0: CGFloat = flip ? 1.15 : -0.15, x1: CGFloat = flip ? -0.15 : 1.15
        let light = CGPoint(x: (x0 + (x1 - x0) * t) * side, y: (0.18 + 0.55 * t) * side)
        let center = CGPoint(x: side / 2, y: side / 2)
        func ghost(_ k: CGFloat) -> CGPoint {
            CGPoint(x: center.x + (center.x - light.x) * k, y: center.y + (center.y - light.y) * k)
        }
        return ZStack {
            // Anamorphic streak.
            Capsule()
                .fill(LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: s.accent.opacity(0.45), location: 0.32),
                        .init(color: .white.opacity(0.95), location: 0.5),
                        .init(color: s.accent.opacity(0.45), location: 0.68),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .leading, endPoint: .trailing
                ))
                .frame(width: side * 1.6, height: side * 0.03)
                .blur(radius: side * 0.006)
                .position(light)
            // Core glow.
            Circle()
                .fill(RadialGradient(
                    colors: [.white.opacity(0.95), s.accent.opacity(0.4), .clear],
                    center: .center, startRadius: 0, endRadius: side * 0.17
                ))
                .frame(width: side * 0.34, height: side * 0.34)
                .position(light)
            // Ghosts on the line through the centre.
            Hexagon()
                .fill(s.accent.opacity(0.28))
                .frame(width: side * 0.08, height: side * 0.08)
                .position(ghost(0.35))
            Circle()
                .stroke(s.accent.opacity(0.35), lineWidth: max(1, side * 0.006))
                .frame(width: side * 0.15, height: side * 0.15)
                .position(ghost(0.75))
            Circle()
                .fill(RadialGradient(colors: [s.accent.opacity(0.22), .clear], center: .center,
                                     startRadius: 0, endRadius: side * 0.12))
                .frame(width: side * 0.24, height: side * 0.24)
                .position(ghost(1.25))
            Hexagon()
                .stroke(Color.white.opacity(0.22), lineWidth: max(1, side * 0.004))
                .frame(width: side * 0.05, height: side * 0.05)
                .position(ghost(-0.45))
        }
        .opacity(Double(e))
    }

    private func sheen(_ p: CGFloat) -> some View {
        let s = snapshot
        let e = pow(env(p), 0.8) * s.intensity
        let x = (-1.1 + 2.2 * ease(p)) * side
        return Rectangle()
            .fill(LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: Color(red: 1, green: 0.4, blue: 0.7).opacity(0.12), location: 0.28),
                    .init(color: Color(red: 1, green: 0.9, blue: 0.4).opacity(0.18), location: 0.4),
                    .init(color: .white.opacity(0.5), location: 0.5),
                    .init(color: Color(red: 0.4, green: 1, blue: 0.95).opacity(0.18), location: 0.6),
                    .init(color: Color(red: 0.6, green: 0.5, blue: 1).opacity(0.12), location: 0.72),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .leading, endPoint: .trailing
            ))
            .frame(width: side * 0.45, height: side * 2.2)
            .rotationEffect(.degrees(22))
            .offset(x: x)
            .opacity(Double(e))
    }

    private func rings(_ p: CGFloat) -> some View {
        let s = snapshot
        let origin = CGPoint(x: s.ripplePoint.x * side, y: s.ripplePoint.y * side)
        let fade = (1 - p) * s.intensity * min(1.6, s.rippleStrength)
        return ZStack {
            ForEach(0..<3, id: \.self) { ring in
                let r = (p * 1.15 - CGFloat(ring) * 0.13) * side
                if r > 0 {
                    Circle()
                        .stroke(Color.white.opacity(Double(0.34 * fade)),
                                lineWidth: side * 0.012 * (1 - p) + 1)
                        .frame(width: r * 2, height: r * 2)
                        .blur(radius: 1.5)
                        .position(origin)
                }
            }
        }
    }
}

struct Hexagon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY), r = min(rect.width, rect.height) / 2
        for k in 0..<6 {
            let a = CGFloat(k) * .pi / 3 + .pi / 6
            let point = CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
            if k == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// A 128 px grain tile, made once.
enum CoverGrain {
    static let image: Image = {
        let n = 128
        var pixels = [UInt8](repeating: 0, count: n * n)
        var state: UInt64 = 0x9E3779B97F4A7C15
        for i in pixels.indices {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            pixels[i] = UInt8(truncatingIfNeeded: (state >> 33) % 256)
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let cg = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return Image(decorative: cg, scale: 1)
    }()
}

/// The colour of a cover's brightest region, for the flare tint.
enum CoverFXPalette {
    nonisolated static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated static func brightest(_ image: CGImage) -> Color {
        let n = 12
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: n, height: n, bitsPerComponent: 8,
                                      bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else { return CoverFXSnapshot().accent }
        var best = (lum: -1.0, r: 1.0, g: 1.0, b: 1.0)
        for k in 0..<(n * n) {
            let r = Double(pixels[k * 4]) / 255, g = Double(pixels[k * 4 + 1]) / 255, b = Double(pixels[k * 4 + 2]) / 255
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            if lum > best.lum { best = (lum, r, g, b) }
        }
        // Lifted toward white so a dark cover still gets a warm, visible flare.
        let lift = 0.55
        return Color(red: best.r + (1 - best.r) * lift, green: best.g + (1 - best.g) * lift,
                     blue: best.b + (1 - best.b) * lift)
    }
}
