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

/// Upstream `MeshGradientBackground`: four luminous radial blobs sampled from
/// the sleeve, blurred into a wash. Not SwiftUI `MeshGradient` — that warps a
/// vertex grid and is what tore the artwork's edges. Blobs drift once on a
/// track change, then rest.
struct MeshBackdrop: View {
    /// `.wash` is the original animated blob mesh; `.player` is the
    /// streaming-app Now Playing look: a solid artwork tint at the top that
    /// fades into near-black. Both read the same artwork palette.
    enum Style { case wash, player }

    var seed: Int
    var artwork: Data? = nil
    var style: Style = .wash

    @State private var phase: Double = 0
    @State private var base: Color = .black
    @State private var blob0 = Color.clear
    @State private var blob1 = Color.clear
    @State private var blob2 = Color.clear
    @State private var blob3 = Color.clear

    private var reduceBlur: Bool {
        PlatformSettings.shared.getBoolean(key: "reduce_dynamic_blur", default: false)
    }
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// The in-app Reduce Animation switch or the system's Reduce Motion.
    private var reduceAnimation: Bool {
        systemReduceMotion || PlatformSettings.shared.getBoolean(key: "reduce_animation", default: false)
    }

    var body: some View {
        Group {
            // The Appearance ▸ legacy mesh switch wins over both styles: one
            // static artwork wash, exactly as before.
            if legacyMesh {
                // v1.5's backdrop behind its switch: one static wash, no
                // animated blobs. The colour still follows the artwork; only
                // the motion is gone.
                base
                    .overlay {
                        LinearGradient(
                            colors: [Color.black.opacity(0.10), Color.black.opacity(0.38)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .onAppear { base = ArtworkPalette.meshBlobs(from: artwork, seed: seed).base }
                    .onChange(of: seed) { _, new in
                        base = ArtworkPalette.meshBlobs(from: artwork, seed: new).base
                    }
                    .onChange(of: artwork) { _, data in
                        base = ArtworkPalette.meshBlobs(from: data, seed: seed).base
                    }
            } else if style == .player {
                playerGradient
            } else {
                animatedMesh
            }
        }
    }

    private var legacyMesh: Bool {
        PlatformSettings.shared.getBoolean(key: "legacy_mesh_gradient", default: false)
    }

    private var animatedMesh: some View {
        let blobs = [blob0, blob1, blob2, blob3]
        return Canvas { context, size in
            let anchors: [(CGFloat, CGFloat)] = [
                (0.20, 0.25), (0.80, 0.20), (0.75, 0.80), (0.25, 0.75),
            ]
            let speeds: [Double] = [1, -0.7, 0.85, -1.15]
            let radius = max(size.width, size.height) * 0.62
            for i in 0..<4 {
                let color = blobs[i]
                let x = (anchors[i].0 + 0.16 * cos(phase * speeds[i] + Double(i) * 1.7)) * size.width
                let y = (anchors[i].1 + 0.16 * sin(phase * speeds[i] * 0.9 + Double(i) * 2.3)) * size.height
                let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                context.fill(
                    Path(ellipseIn: rect),
                    with: .radialGradient(
                        Gradient(colors: [color.opacity(0.85), color.opacity(0)]),
                        center: CGPoint(x: x, y: y),
                        startRadius: 0,
                        endRadius: radius
                    )
                )
            }
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(
                    Gradient(colors: [Color.black.opacity(0.10), Color.black.opacity(0.38)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
        }
        .background(base)
        .blur(radius: reduceBlur ? 0 : 64)
        .scaleEffect(1.3)
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear { settle(seed: seed, artwork: artwork, first: true) }
        .onChange(of: seed) { _, new in settle(seed: new, artwork: artwork, first: false) }
        .onChange(of: artwork) { _, data in apply(ArtworkPalette.meshBlobs(from: data, seed: seed), animated: true) }
    }

    /// The player's vertical gradient: the artwork's dominant colour, darkened
    /// so white text always reads on it, fading to the page colour by about
    /// two thirds of the height and to near-black at the foot. Static, so it
    /// needs no Reduce Motion handling beyond the cross-fade on a new track.
    private var playerGradient: some View {
        LinearGradient(
            stops: [
                .init(color: PlayerTint.top(blob0), location: 0),
                .init(color: PlayerTint.mid(blob0), location: 0.38),
                .init(color: DS.Palette.base, location: 0.72),
                .init(color: Color(hex: 0x0A0A0A), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .background(Color.black)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear { apply(ArtworkPalette.meshBlobs(from: artwork, seed: seed), animated: false) }
        .onChange(of: seed) { _, new in apply(ArtworkPalette.meshBlobs(from: artwork, seed: new), animated: true) }
        .onChange(of: artwork) { _, data in apply(ArtworkPalette.meshBlobs(from: data, seed: seed), animated: true) }
    }

    private func settle(seed: Int, artwork: Data?, first: Bool) {
        apply(ArtworkPalette.meshBlobs(from: artwork, seed: seed), animated: !first)
        guard !reduceAnimation else { return }
        withAnimation(.timingCurve(0.4, 0.0, 0.2, 1.0, duration: 8)) {
            phase += .pi * 0.45
        }
    }

    private func apply(_ mesh: ArtworkPalette.MeshBlobs, animated: Bool) {
        let run = {
            base = mesh.base
            blob0 = mesh.blobs[0]
            blob1 = mesh.blobs[1]
            blob2 = mesh.blobs[2]
            blob3 = mesh.blobs[3]
        }
        // The player gradient only changes colour, never moves, so it keeps
        // its cross-fade under Reduce Motion instead of snapping on a new
        // cover; the drifting wash still stops.
        if animated && (!reduceAnimation || style == .player) {
            withAnimation(.easeInOut(duration: style == .player ? 0.45 : 1.4), run)
        } else {
            run()
        }
    }
}

/// Derives the player's tint from an artwork colour: the hue and saturation
/// kept, the brightness capped so white text and glyphs stay readable on any
/// sleeve — a white or yellow cover included.
enum PlayerTint {
    static func top(_ color: Color) -> Color { shade(color, brightness: 0.42, saturation: 0.85) }
    static func mid(_ color: Color) -> Color { shade(color, brightness: 0.24, saturation: 0.8) }
    /// The lyrics surface: a deeper, more saturated variant, as a solid fill.
    static func lyrics(_ color: Color) -> Color { shade(color, brightness: 0.36, saturation: 0.95) }

    private static func shade(_ color: Color, brightness bCap: CGFloat, saturation sCap: CGFloat) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if os(macOS)
        NSColor(color).usingColorSpace(.deviceRGB)?.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        #else
        UIColor(color).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        #endif
        return Color(hue: Double(h), saturation: Double(min(sCap, s)), brightness: Double(min(bCap, max(0.12, b))))
    }
}

/// A solid artwork-coloured fill for the lyrics surfaces, sampled once per
/// track (never per frame) from the same palette the backdrop uses.
struct ArtworkTintFill: View {
    var seed: Int
    var artwork: Data?
    var opacity: Double = 1

    @State private var tint: Color = Color(hex: 0x2A2A2A)

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// The in-app Reduce Animation switch or the system's Reduce Motion.
    private var reduceAnimation: Bool {
        systemReduceMotion || PlatformSettings.shared.getBoolean(key: "reduce_animation", default: false)
    }

    var body: some View {
        tint
            .opacity(opacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { tint = Self.resolve(artwork, seed) }
            .onChange(of: seed) { _, new in update(Self.resolve(artwork, new)) }
            .onChange(of: artwork) { _, data in update(Self.resolve(data, seed)) }
    }

    private func update(_ value: Color) {
        if reduceAnimation { tint = value } else { withAnimation(.easeInOut(duration: 0.45)) { tint = value } }
    }

    private static func resolve(_ data: Data?, _ seed: Int) -> Color {
        PlayerTint.lyrics(ArtworkPalette.meshBlobs(from: data, seed: seed).blobs[0])
    }
}
