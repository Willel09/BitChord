import SwiftUI
import Combine
import BitChordShared
#if os(macOS)
import AppKit
#endif

/// Cover-art motion in the player, Apple Music style: the play/pause spring,
/// the artwork carousel, the track-change entrance, the faint banner drift
/// and the fluid backdrop's tuning.
///
/// Everything is a transform or an opacity on one layer, so it costs a
/// compositor update, never a redraw of the image. Nothing runs per frame on
/// the CPU: the drift is one repeating animation, started only while it can
/// be seen and replaced by a short settle back to rest the moment it cannot.
enum PlayerArtMotion {
    // MARK: Tuning — every amplitude lives here.

    /// Settings ▸ Appearance ▸ Cover Art Motion (PlatformSettings, i.e.
    /// standard UserDefaults, so `@AppStorage` observes it live).
    static let enabledKey = "art_motion_enabled"

    /// Play/pause, Apple Music style: playing = 1.0 with a big soft shadow;
    /// paused = the card shrinks and the shadow tightens. One spring,
    /// interruptible and velocity-preserving; its damping gives the small
    /// overshoot on resume.
    static let sleevePausedScale: CGFloat = 0.84
    static let pauseSpring: Animation = .spring(response: 0.45, dampingFraction: 0.72)
    static let playingShadow = Shadow(opacity: 0.5, radius: 30, y: 16)
    static let pausedShadow = Shadow(opacity: 0.32, radius: 12, y: 6)
    /// Corner radius of the big card (continuous).
    static let cardRadius: CGFloat = 12

    /// Optional full-bleed banner: shrinks about its centre with a corner
    /// reveal and edge darkening (masked with it).
    static let heroPausedScale: CGFloat = 0.92
    static let heroPausedRadius: CGFloat = 16
    static let heroPausedDim: Double = 0.14
    /// Reduce Motion / motion off: no scale, the dim and shadow just fade.
    static let reducedFade: Animation = .easeInOut(duration: 0.3)

    /// A very faint drift on the full-bleed banner only (the card is still,
    /// as in Apple Music). Pan stays inside the scaled overflow.
    static let heroDrift = Drift(scale: 0.02, pan: CGSize(width: -3, height: -2), period: 16)

    /// Artwork carousel (track change and swipe).
    enum Carousel {
        /// Space between neighbouring covers.
        static let gap: CGFloat = 28
        /// Fraction of the side, or a flick velocity, that commits a skip.
        static let commitFraction: CGFloat = 0.28
        static let commitVelocity: CGFloat = 600
        /// Neighbours shrink as they leave the centre slot.
        static let neighbourScale: CGFloat = 0.9
        /// Resistance past the ends of the queue.
        static let rubberBand: CGFloat = 0.22
        static let snap: Animation = .spring(response: 0.42, dampingFraction: 0.86)
        /// Give up waiting for the skipped-to track after this long.
        static let commitTimeout: Double = 1.5
    }

    /// Track change outside the carousel (lyrics header, banner): the new
    /// art enters from `swapScale` and settles while the old one fades out.
    /// Reduce Motion / motion off: cross-fade only.
    static let swapScale: CGFloat = 1.06
    static let swapAnimation: Animation = .easeOut(duration: 0.5)

    /// Mac: from this window width the two-column player always fills its
    /// right column (lyrics, else Up Next).
    static let macAutoColumnMinWidth: CGFloat = 1100

    /// The fluid backdrop.
    enum Backdrop {
        static let fps: Double = 15
        static let downscale: CGFloat = 8
        static let blur: CGFloat = 90
        static let saturationBoost: CGFloat = 1.4
        static let minBrightness: CGFloat = 0.28
        static let maxBrightness: CGFloat = 0.82
        static let vignette: Double = 0.45
        static let footDim: Double = 0.55
        static let pausedDim: Double = 0.18
        static let colorFade: Double = 0.8
        /// Paused this long, the blobs freeze into a static gradient.
        static let pauseGrace: Double = 2
    }

    // MARK: -

    struct Shadow: Equatable {
        var opacity: Double
        var radius: CGFloat
        var y: CGFloat
    }

    struct Drift: Equatable {
        var scale: CGFloat
        var pan: CGSize
        var period: Double
    }

    /// Motion suppressed: system Reduce Motion, the app's Reduce Animation,
    /// or Cover Art Motion switched off.
    static func reduced(_ systemReduceMotion: Bool, enabled: Bool = true) -> Bool {
        !enabled || systemReduceMotion
            || PlatformSettings.shared.getBoolean(key: "reduce_animation", default: false)
    }

    static var enabled: Bool {
        PlatformSettings.shared.getBoolean(key: enabledKey, default: true)
    }

    static func swapTransition(reduced: Bool) -> AnyTransition {
        guard !reduced else { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: swapScale)),
            removal: .opacity
        )
    }
}

/// Cross-fades artwork when the track changes. Wrap the view that used to be
/// keyed with `.id(track)`; old and new overlap for the swap's 500 ms.
struct ArtworkSwap<Content: View>: View {
    let id: String?
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerArtMotion.enabledKey) private var motionOn = true

    var body: some View {
        let reduced = PlayerArtMotion.reduced(reduceMotion, enabled: motionOn)
        ZStack {
            content()
                .id(id)
                .transition(PlayerArtMotion.swapTransition(reduced: reduced))
        }
        .animation(reduced ? .easeInOut(duration: 0.3) : PlayerArtMotion.swapAnimation, value: id)
    }
}

/// The faint ambient drift on the full-bleed banner, only while it is
/// visible and playing.
///
/// Gated on: `active` (playing, still art showing — no music video, no motion
/// canvas), the scene being active (backgrounding and the screen locking
/// both leave `.active`; a Mac app hidden), the Mac window not being
/// occluded, Low Power Mode, Reduce Motion / Reduce Animation and Cover Art
/// Motion. When any gate closes, the repeating animation is replaced by a
/// 0.6 s ease back to rest, which ends it — nothing ticks in the background.
///
/// `inhaled` flips only when the drift starts or stops; the frames between
/// are interpolated by the renderer and never re-run `body`.
struct AmbientArtBreathing: ViewModifier {
    var active: Bool
    var drift: PlayerArtMotion.Drift = PlayerArtMotion.heroDrift
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerArtMotion.enabledKey) private var motionOn = true
    @State private var windowVisible = true
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var inhaled = false

    private var running: Bool {
        active && windowVisible && !lowPower && scenePhase == .active
            && !PlayerArtMotion.reduced(reduceMotion, enabled: motionOn)
    }

    func body(content: Content) -> some View {
        content
            .scaleEffect(inhaled ? 1 + drift.scale : 1)
            .offset(inhaled ? drift.pan : .zero)
            .onWindowVisibilityChange { windowVisible = $0 }
            .onReceive(
                NotificationCenter.default
                    .publisher(for: .NSProcessInfoPowerStateDidChange)
                    .receive(on: RunLoop.main)
            ) { _ in
                let now = ProcessInfo.processInfo.isLowPowerModeEnabled
                if now != lowPower { lowPower = now }
            }
            .onAppear { apply(running) }
            .onChange(of: running) { _, now in apply(now) }
            .onDisappear { inhaled = false }
    }

    private func apply(_ run: Bool) {
        if run {
            // Start from rest so the first breath is as slow as the rest.
            var reset = Transaction(); reset.disablesAnimations = true
            withTransaction(reset) { inhaled = false }
            withAnimation(.easeInOut(duration: drift.period).repeatForever(autoreverses: true)) {
                inhaled = true
            }
        } else if inhaled {
            withAnimation(.easeOut(duration: 0.6)) { inhaled = false }
        }
    }
}

/// The paused shrink with its corner reveal, or under Reduce Motion /
/// motion off nothing but the caller's fades.
struct ArtPauseShrink: ViewModifier {
    var isPlaying: Bool
    var scale: CGFloat
    var restRadius: CGFloat
    var pausedRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerArtMotion.enabledKey) private var motionOn = true

    func body(content: Content) -> some View {
        let reduced = PlayerArtMotion.reduced(reduceMotion, enabled: motionOn)
        let shrunk = !isPlaying && !reduced
        content
            .clipShape(.rect(cornerRadius: shrunk ? pausedRadius : restRadius, style: .continuous))
            .scaleEffect(shrunk ? scale : 1)
            .animation(reduced ? PlayerArtMotion.reducedFade : PlayerArtMotion.pauseSpring, value: isPlaying)
    }
}

struct PlayerArtMatch: ViewModifier {
    var namespace: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerArtMotion.enabledKey) private var motionOn = true

    func body(content: Content) -> some View {
        if PlayerArtMotion.reduced(reduceMotion, enabled: motionOn) {
            content
        } else {
            content.matchedGeometryEffect(id: "player.art", in: namespace)
        }
    }
}

#if os(macOS)
struct MacHoverHighlight: ViewModifier {
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .background {
                Circle()
                    .fill(.white.opacity(hovering ? 0.12 : 0))
                    .animation(.easeOut(duration: 0.15), value: hovering)
            }
            .onHover { hovering = $0 }
    }
}

/// Mac hover: a tiny lift and the pointing-hand cursor on clickable art.
struct ArtHoverLift: ViewModifier {
    var enabled: Bool
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerArtMotion.enabledKey) private var motionOn = true

    func body(content: Content) -> some View {
        content
            .scaleEffect(enabled && hovering && !PlayerArtMotion.reduced(reduceMotion, enabled: motionOn) ? 1.02 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: hovering)
            .onHover { inside in
                guard enabled else { return }
                hovering = inside
            }
            .onChange(of: enabled) { _, on in if !on { hovering = false } }
            .pointerStyle(enabled ? .link : nil)
    }
}
#endif

extension View {
    func ambientArtBreathing(
        _ active: Bool, drift: PlayerArtMotion.Drift = PlayerArtMotion.heroDrift
    ) -> some View {
        modifier(AmbientArtBreathing(active: active, drift: drift))
    }

    func artPauseShrink(_ isPlaying: Bool, scale: CGFloat, restRadius: CGFloat, pausedRadius: CGFloat) -> some View {
        modifier(ArtPauseShrink(isPlaying: isPlaying, scale: scale, restRadius: restRadius, pausedRadius: pausedRadius))
    }

    /// The player's cover as one shared element, so switching to lyrics
    /// morphs the big card into the header (they are never on screen
    /// together). Off with Reduce Motion / Cover Art Motion.
    func playerArtMatch(_ namespace: Namespace.ID) -> some View {
        modifier(PlayerArtMatch(namespace: namespace))
    }

    /// Mac: a soft circular highlight behind a transport glyph on hover.
    @ViewBuilder
    func macHoverHighlight() -> some View {
        #if os(macOS)
        modifier(MacHoverHighlight())
        #else
        self
        #endif
    }

    @ViewBuilder
    func artHoverLift(_ enabled: Bool) -> some View {
        #if os(macOS)
        modifier(ArtHoverLift(enabled: enabled))
        #else
        self
        #endif
    }
}
