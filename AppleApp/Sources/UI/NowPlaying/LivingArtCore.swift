import SwiftUI
import CoreGraphics
import ImageIO
#if os(macOS)
import AppKit
#endif

// Core of the "living illustration" backdrop (no app dependencies; the
// player's LivingArtBackdrop.swift schedules it). The "living illustration" backdrop of the Mac lock-screen player: the
// cover enlarged to fill the window, softly blurred and a little more vivid,
// with a paper grain, and — for covers with no motion canvas — slow life:
// an organic warp of its shapes, a wandering pool of light, a gentle
// zoom/pan, and rare glints on the cover's own highlights. Shaders in
// LivingArt.metal; one `time` uniform from a TimelineView.

/// Every amplitude and timing of the living backdrop in one place.
enum LivingArtTuning {
    static let fps: Double = 24
    /// The backdrop renders at 1 / this of the window and is scaled up.
    static let downscale: CGFloat = 2
    /// How much larger than "fill" the cover is drawn (the video crops into
    /// the illustration rather than showing the whole sleeve).
    static let zoom: CGFloat = 1.1
    /// Blur of the enlarged cover, full-resolution points.
    static let blur: CGFloat = 9
    static let saturation: Double = 1.25
    static let contrast: Double = 1.08
    /// Organic warp: amplitude and feature size, full-resolution points.
    static let warpAmplitude: CGFloat = 6
    static let warpScale: CGFloat = 220
    /// Wandering light pool: brightness lift at its centre.
    static let light: CGFloat = 0.1
    /// Slow zoom (± this) and pan (points), periods in seconds.
    static let breathZoom: CGFloat = 0.025
    static let breathPeriod: Double = 26
    static let pan: CGFloat = 14
    static let panPeriod: Double = 37
    /// Glints: up to this many candidate points (those hidden behind the
    /// card are skipped), at most `maxVisibleGlints` flashing at once.
    static let maxGlints = 8
    static let maxVisibleGlints = 3
    /// Each glint flashes once every this many seconds (per point, random).
    static let glintPeriod: ClosedRange<Double> = 5...12
    /// Fade in (and out), seconds.
    static let glintFade: ClosedRange<Double> = 0.18...0.5
    /// Star size relative to the drawn cover.
    static let glintSize: CGFloat = 0.03
    static let glintIntensity: CGFloat = 0.5
    /// Paper grain opacity, vignette, readability dim.
    static let grain: Double = 0.07
    static let vignette: Double = 0.5
    static let dim: Double = 0.12
    /// No input for this long: the motion stops (the screen is idle).
    static let idleAfter: TimeInterval = 300
}

/// What the backdrop needs from one cover, computed once off the main thread.
struct LivingArtSource: @unchecked Sendable {
    let image: CGImage
    /// The same random sequence used to be replayed on every frame.
    struct Glint {
        let point: CGPoint
        let period, fade, phase: Double
    }
    let glints: [Glint]
    /// Clock tints: light, mid, deep.
    let tint: [Color]

    nonisolated static func analyse(_ image: CGImage, seed: String) -> LivingArtSource {
        let n = 128
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let ok = px.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: n, height: n, bitsPerComponent: 8,
                                      bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard ok else { return LivingArtSource(image: image, glints: [], tint: LockScreenPalette.fallback) }
        var lum = [Float](repeating: 0, count: n * n)
        var sum: (r: Double, g: Double, b: Double) = (0, 0, 0)
        for k in 0..<(n * n) {
            let r = Float(px[k * 4]) / 255, g = Float(px[k * 4 + 1]) / 255, b = Float(px[k * 4 + 2]) / 255
            lum[k] = 0.2126 * r + 0.7152 * g + 0.0722 * b
            sum.r += Double(r); sum.g += Double(g); sum.b += Double(b)
        }
        let count = Double(n * n)
        let average = (r: sum.r / count, g: sum.g / count, b: sum.b / count)

        // Specular points: local maxima that stand well above their
        // surroundings (a highlight, not just a bright area). Row 0 of the
        // bitmap is the image's top.
        let radius = 4, box = 9
        var found: [(x: Int, y: Int, score: Float)] = []
        for y in box..<(n - box) {
            for x in box..<(n - box) {
                let v = lum[y * n + x]
                guard v > 0.45 else { continue }
                var isMax = true, mean: Float = 0
                for dy in -box...box {
                    for dx in -box...box {
                        let u = lum[(y + dy) * n + x + dx]
                        mean += u
                        if abs(dx) <= radius, abs(dy) <= radius, u > v { isMax = false }
                    }
                }
                guard isMax else { continue }
                mean /= Float((2 * box + 1) * (2 * box + 1))
                let contrast = v - mean
                if contrast > 0.12 { found.append((x, y, contrast * v)) }
            }
        }
        found.sort { $0.score > $1.score }
        var picked: [CGPoint] = []
        for f in found where picked.count < LivingArtTuning.maxGlints {
            let p = CGPoint(x: (CGFloat(f.x) + 0.5) / CGFloat(n), y: (CGFloat(f.y) + 0.5) / CGFloat(n))
            if picked.allSatisfy({ hypot($0.x - p.x, $0.y - p.y) > 0.11 }) { picked.append(p) }
        }
        var rng = LivingArtRandom(seed: LivingArtRandom.seed(seed))
        let glints = picked.map { point in
            let period = Double.random(in: LivingArtTuning.glintPeriod, using: &rng)
            let fade = Double.random(in: LivingArtTuning.glintFade, using: &rng)
            return Glint(point: point, period: period, fade: fade, phase: Double.random(in: 0..<period, using: &rng))
        }
        return LivingArtSource(image: image, glints: glints, tint: LockScreenPalette.tints(average))
    }
}

/// The lock-screen clock's metallic tint, from the current cover.
@MainActor @Observable
final class LockScreenPalette {
    static let shared = LockScreenPalette()
    private(set) var tint: [Color] = fallback

    nonisolated static let fallback: [Color] = [
        Color(white: 0.97), Color(white: 0.82), Color(white: 0.62),
    ]

    func update(_ tint: [Color]) {
        withAnimation(.easeInOut(duration: 0.8)) { self.tint = tint }
    }

    /// Rose-gold from brown, silver from grey, a pale tint of anything else:
    /// the cover's hue, light and gently saturated, in three metal steps.
    nonisolated static func tints(_ c: (r: Double, g: Double, b: Double)) -> [Color] {
        let maxC = max(c.r, c.g, c.b), minC = min(c.r, c.g, c.b)
        let delta = maxC - minC
        var hue = 0.0
        if delta > 0.0001 {
            if maxC == c.r { hue = ((c.g - c.b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxC == c.g { hue = (c.b - c.r) / delta + 2 }
            else { hue = (c.r - c.g) / delta + 4 }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        let sat = maxC > 0 ? delta / maxC : 0
        // Near-black covers get silver: their hue is too dark to read as metal.
        let s = min(0.42, sat * 0.75) * min(1, maxC / 0.35)
        return [
            Color(hue: hue, saturation: s * 0.35, brightness: 0.99),
            Color(hue: hue, saturation: s, brightness: 0.86),
            Color(hue: hue, saturation: min(0.5, s * 1.15), brightness: 0.62),
        ]
    }
}

/// One frame of the living backdrop at half resolution: the enlarged,
/// warped, blurred cover with its light pool and glints. A pure function of
/// its inputs, so the offscreen check renders exactly what the player does.
struct LivingArtLayer: View {
    let source: LivingArtSource
    let half: CGSize
    let time: Double
    let intensity: CGFloat
    let animated: Bool
    /// Width (half-resolution points) of the centred band the card covers:
    /// no glint flashes where nobody can see it.
    var clearWidth: CGFloat = 0

    private typealias T = LivingArtTuning

    var body: some View {
        let t = time
        let i = intensity
        let side = max(half.width, half.height) * T.zoom
        let breath = animated ? 1 + T.breathZoom * i * CGFloat(sin(2 * .pi * t / T.breathPeriod)) : 1
        let pan = animated
            ? CGSize(width: T.pan / T.downscale * i * CGFloat(sin(2 * .pi * t / T.panPeriod)),
                     height: T.pan / T.downscale * 0.6 * i * CGFloat(sin(2 * .pi * t / (T.panPeriod * 1.37) + 1)))
            : .zero
        let glints = animated ? glintUniforms(side: side * breath, pan: pan) : [0, 0, 1, 0]
        let warp = animated ? T.warpAmplitude / T.downscale * i : 0
        Image(decorative: source.image, scale: 1)
            .resizable()
            .interpolation(.medium)
            .frame(width: side, height: side)
            .scaleEffect(breath)
            .offset(pan)
            .frame(width: half.width, height: half.height)
            .distortionEffect(
                ShaderLibrary.livingWarp(.float(t), .float(warp), .float(T.warpScale / T.downscale)),
                maxSampleOffset: CGSize(width: warp + 1, height: warp + 1),
                isEnabled: animated
            )
            .blur(radius: T.blur / T.downscale, opaque: true)
            .saturation(T.saturation)
            .contrast(T.contrast)
            .colorEffect(ShaderLibrary.livingLight(
                .float(t), .float2(half), .float(animated ? T.light * i : 0), .floatArray(glints)
            ))
            .clipped()
    }

    /// x, y, size, intensity per glint in the half-resolution layer. Each
    /// point flashes on its own deterministic period; at most three at once.
    private func glintUniforms(side: CGFloat, pan: CGSize) -> [Float] {
        var live: [(x: CGFloat, y: CGFloat, e: CGFloat)] = []
        let size = side * T.glintSize
        for glint in source.glints {
            let p = glint.point, fade = glint.fade
            let x = (time + glint.phase).truncatingRemainder(dividingBy: glint.period)
            guard x < 2 * fade else { continue }
            let e = CGFloat(sin(.pi * x / (2 * fade)))
            let pos = CGPoint(x: half.width / 2 + (p.x - 0.5) * side + pan.width,
                              y: half.height / 2 + (p.y - 0.5) * side + pan.height)
            guard pos.x > 0, pos.y > 0, pos.x < half.width, pos.y < half.height,
                  abs(pos.x - half.width / 2) > clearWidth / 2 + size * 0.5 else { continue }
            live.append((pos.x, pos.y, e))
        }
        live.sort { $0.e > $1.e }
        var out: [Float] = []
        for g in live.prefix(T.maxVisibleGlints) {
            out += [Float(g.x), Float(g.y), Float(size), Float(g.e * T.glintIntensity * intensity)]
        }
        return out.isEmpty ? [0, 0, 1, 0] : out
    }
}

/// The static finish over the backdrop: paper grain, vignette, a little dim.
struct LivingArtFinish: View {
    let size: CGSize
    let isPlaying: Bool
    private typealias T = LivingArtTuning

    var body: some View {
        ZStack {
            LivingArtGrain.image
                .resizable(resizingMode: .tile)
                .opacity(T.grain)
                .blendMode(.overlay)
            RadialGradient(
                colors: [.clear, .black.opacity(T.vignette)],
                center: .center,
                startRadius: min(size.width, size.height) * 0.3,
                endRadius: max(size.width, size.height) * 0.75
            )
            Color.black.opacity(T.dim + (isPlaying ? 0 : 0.08))
                .animation(.easeInOut(duration: 0.6), value: isPlaying)
        }
    }
}

/// Deterministic per-track randomness (FNV-1a seed, splitmix output).
struct LivingArtRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    static func seed(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return hash
    }
}

/// A 128 px paper-grain tile, made once, and an off-main image decode.
enum LivingArtGrain {
    static let image: Image = {
        let n = 128
        var pixels = [UInt8](repeating: 0, count: n * n)
        var state: UInt64 = 0x2545F4914F6CDD1D
        for i in pixels.indices {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            // Soft: two draws averaged, centred on mid-grey.
            let a = Int((state >> 33) % 256), b = Int((state >> 41) % 256)
            pixels[i] = UInt8(96 + (a + b) / 8)
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let cg = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                         provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        return Image(decorative: cg, scale: 1)
    }()

    nonisolated static func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// The proportions of the lock-screen player, measured from the macOS lock
/// screen with music playing (1920 × 1242).
enum LockScreenMetrics {
    /// Card side: this share of the width, capped by the height.
    static let cardWidthShare: CGFloat = 0.275
    static let cardHeightShare: CGFloat = 0.42
    /// Clock and date sizes as shares of the height.
    static let clockShare: CGFloat = 0.15
    static let dateShare: CGFloat = 0.027
    /// Capsule: share of the card, never narrower than its controls need.
    static let capsuleShare: CGFloat = 0.8
    static let capsuleMinWidth: CGFloat = 330
    static let capsuleRadius: CGFloat = 22
}

/// The date and the big metallic clock, tinted from the cover. Redrawn once
/// a minute.
struct LockScreenClock: View {
    let height: CGFloat
    var date = Date()

    var body: some View {
        let tint = LockScreenPalette.shared.tint
        let clockSize = min(230, max(64, height * LockScreenMetrics.clockShare))
        let dateSize = min(30, max(14, height * LockScreenMetrics.dateShare))
        Group {
            VStack(spacing: -clockSize * 0.12) {
                Text(date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                    .font(.system(size: dateSize, weight: .semibold, design: .serif))
                    .foregroundStyle(tint[0].opacity(0.92))
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                Text(date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute(.twoDigits))
                    .font(.system(size: clockSize, weight: .bold, design: .serif))
                    .tracking(-clockSize * 0.02)
                    .monospacedDigit()
                    .foregroundStyle(LinearGradient(
                        stops: [
                            .init(color: tint[0], location: 0),
                            .init(color: tint[1], location: 0.42),
                            .init(color: tint[2], location: 0.6),
                            .init(color: tint[1], location: 0.82),
                            .init(color: tint[0], location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    ))
                    // Embossed: a light lip on top, a soft drop below.
                    .shadow(color: .white.opacity(0.28), radius: 0, y: -1)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct LockGlass: ViewModifier {
    let radius: CGFloat
    let tint: Color
    /// Offscreen renders (the layout check) cannot draw Liquid Glass.
    nonisolated(unsafe) static var offscreen = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if Self.offscreen {
                content.background(Color.white.opacity(0.1), in: shape)
            } else if #available(macOS 26.0, iOS 26.0, *) {
                content.glassEffect(.regular.tint(tint.opacity(0.1)), in: shape)
            } else {
                content.background(.ultraThinMaterial, in: shape)
            }
        }
        // The thin warm edge, brighter along the top.
        .overlay {
            shape.strokeBorder(
                LinearGradient(colors: [tint.opacity(0.55), tint.opacity(0.08)], startPoint: .top, endPoint: .bottom),
                lineWidth: 0.75
            )
            .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
    }
}

extension View {
    func lockGlass(radius: CGFloat, tint: Color) -> some View {
        modifier(LockGlass(radius: radius, tint: tint))
    }
}
