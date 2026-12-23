import SwiftUI
import CoreGraphics

// "Living Cover": the drawing half of the still-cover effect. Pure SwiftUI,
// no app dependencies, so the same code renders in the player and in an
// offscreen check. Everything here is a function of one snapshot; the
// scheduler (LivingCover.swift) decides *when*.
//
// Deliberately quiet: light moving across a physical sleeve, nothing that
// draws shapes, lines or hard edges. Three soft layers:
//   1. a very slow zoom and pan of the art inside the card,
//   2. a wide, heavily blurred, low-opacity sheen drifting across,
//   3. a faint bloom on the highlights that breathes with the drift.
// Plus a short scale/fade settle when a new cover lands.

/// Everything the compositor needs for one frame.
struct CoverFXSnapshot: Equatable {
    /// 1 = Lively, 2/3 = Subtle.
    var intensity: CGFloat = 1
    /// Zoom of the art inside the card (≥ 1, edges never show).
    var scale: CGFloat = 1
    /// Pan of the art, points.
    var pan: CGSize = .zero
    /// Sheen sweep progress 0…1 (nil = no sheen).
    var sheen: CGFloat?
    /// Bloom envelope 0…1.
    var bloom: CGFloat = 0
    /// Track-change settle progress 0…1 (nil = none).
    var settle: CGFloat?
}

/// Amplitudes at full (Lively) strength. Subtle is two thirds of these.
enum CoverFXStyle {
    /// Slow zoom ceiling: 1 + this.
    static let zoom: CGFloat = 0.03
    /// Slow pan, points.
    static let pan: CGFloat = 4
    /// Sheen peak, white opacity.
    static let sheenOpacity: CGFloat = 0.11
    /// Sheen band width as a fraction of the card (≥ 60 pt on any player card).
    static let sheenWidth: CGFloat = 0.6
    /// Sheen blur as a fraction of the card.
    static let sheenBlur: CGFloat = 0.13
    /// Highlight bloom peak opacity.
    static let bloomOpacity: CGFloat = 0.06
    /// New cover: starts this much larger and slightly faded, settles in.
    static let settleScale: CGFloat = 0.02
    static let settleFade: CGFloat = 0.06
}

/// Draws the art with the snapshot's light, clipped to `side`.
struct CoverFXCompositor<Art: View>: View {
    let art: Art
    let side: CGFloat
    let snapshot: CoverFXSnapshot

    var body: some View {
        let s = snapshot
        let settle = s.settle.map { 1 - smooth($0) } ?? 0
        let scale = coverScale * (1 + CoverFXStyle.settleScale * settle)
        ZStack {
            Color.black
            art.scaleEffect(scale).offset(s.pan)
                .opacity(Double(1 - CoverFXStyle.settleFade * settle))
            if s.bloom > 0.001 {
                // Highlights only: the art blurred, masked by its own luminance.
                art.scaleEffect(scale).offset(s.pan)
                    .blur(radius: side * 0.04)
                    .mask { art.scaleEffect(scale).offset(s.pan).luminanceToAlpha() }
                    .opacity(Double(CoverFXStyle.bloomOpacity * s.intensity * s.bloom))
                    .blendMode(.screen)
            }
            if let p = s.sheen { sheen(p) }
        }
        .frame(width: side, height: side)
        .clipped()
    }

    /// Always large enough that the pan never uncovers an edge.
    private var coverScale: CGFloat {
        let s = snapshot
        let needed = 1 + 2 * max(abs(s.pan.width), abs(s.pan.height)) / max(1, side) + 0.002
        return max(s.scale, needed)
    }

    private func smooth(_ p: CGFloat) -> CGFloat {
        let x = min(1, max(0, p)); return x * x * (3 - 2 * x)
    }

    /// A wide, very soft band of white light, no edges, no colour.
    private func sheen(_ p: CGFloat) -> some View {
        let e = sin(.pi * min(1, max(0, p)))
        let x = (-0.9 + 1.8 * smooth(p)) * side
        return LinearGradient(
            stops: [
                .init(color: .white.opacity(0), location: 0),
                .init(color: .white, location: 0.5),
                .init(color: .white.opacity(0), location: 1),
            ],
            startPoint: .leading, endPoint: .trailing
        )
        .frame(width: side * CoverFXStyle.sheenWidth, height: side * 2)
        .blur(radius: side * CoverFXStyle.sheenBlur)
        .rotationEffect(.degrees(20))
        .offset(x: x)
        .opacity(Double(CoverFXStyle.sheenOpacity * snapshot.intensity * e))
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }
}
