import SwiftUI
import BitChordShared
#if os(macOS)
import AppKit
#endif

/// Small, subtle motion for the player's cover art.
///
/// Everything here is a transform on one layer — a scale, an offset — so it
/// costs a compositor update, never a body evaluation or a redraw of the
/// image. Nothing runs per frame on the CPU: the ambient drift is a single
/// repeating animation, started only while it can be seen and replaced by a
/// short settle back to rest the moment it cannot.
enum PlayerArtMotion {
    /// System Reduce Motion or the app's own Reduce Animation switch.
    static func reduced(_ systemReduceMotion: Bool) -> Bool {
        systemReduceMotion || PlatformSettings.shared.getBoolean(key: "reduce_animation", default: false)
    }

    /// Track change: the new sleeve fades in from slightly smaller and a few
    /// points low, the old one fades out — never a hard swap. Reduce Motion
    /// keeps only the cross-fade.
    static func swapTransition(reduced: Bool) -> AnyTransition {
        guard !reduced else { return .opacity }
        return .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.97))
                .combined(with: .offset(y: 6)),
            removal: .opacity
        )
    }

    static let swapAnimation: Animation = .easeOut(duration: 0.25)

    /// Play/pause: the Apple Music / Spotify sleeve shrink.
    static let pausedScale: CGFloat = 0.9
    static let pauseSpring: Animation = .spring(response: 0.55, dampingFraction: 0.78)

    /// Ambient breathing: ±1.2 % and a couple of points of drift over 9 s
    /// each way (an 18 s round trip).
    static let breathScale: CGFloat = 0.012
    static let breathPeriod: Double = 9
}

/// Cross-fades artwork when the track changes. Wrap the view that used to be
/// keyed with `.id(track)`; the old and new copies overlap for 250 ms.
struct ArtworkSwap<Content: View>: View {
    let id: String?
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let reduced = PlayerArtMotion.reduced(reduceMotion)
        ZStack {
            content()
                .id(id)
                .transition(PlayerArtMotion.swapTransition(reduced: reduced))
        }
        .animation(PlayerArtMotion.swapAnimation, value: id)
    }
}

/// The very slow ambient drift, only while the art is visible and playing.
///
/// Gated on: playing, the scene being active (iOS backgrounding, a Mac app
/// hidden), the Mac window not being occluded, Reduce Motion, and the caller
/// saying still art is what shows (no music video, no motion canvas). When
/// any gate closes the repeating animation is replaced by a 0.6 s ease back
/// to rest, which ends it — nothing keeps ticking in the background.
struct AmbientArtBreathing: ViewModifier {
    var active: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var windowVisible = true
    @State private var inhaled = false

    private var running: Bool {
        active && windowVisible && scenePhase == .active && !PlayerArtMotion.reduced(reduceMotion)
    }

    func body(content: Content) -> some View {
        content
            .scaleEffect(inhaled ? 1 + PlayerArtMotion.breathScale : 1)
            .offset(y: inhaled ? -2 : 0)
            .onWindowVisibilityChange { windowVisible = $0 }
            .onAppear { apply(running) }
            .onChange(of: running) { _, now in apply(now) }
            .onDisappear { inhaled = false }
    }

    private func apply(_ run: Bool) {
        if run {
            // Start from rest so the first breath is as slow as the rest.
            var reset = Transaction(); reset.disablesAnimations = true
            withTransaction(reset) { inhaled = false }
            withAnimation(.easeInOut(duration: PlayerArtMotion.breathPeriod).repeatForever(autoreverses: true)) {
                inhaled = true
            }
        } else if inhaled {
            withAnimation(.easeOut(duration: 0.6)) { inhaled = false }
        }
    }
}

#if os(macOS)
/// Mac hover: a tiny lift and the pointing-hand cursor on clickable art.
struct ArtHoverLift: ViewModifier {
    var enabled: Bool
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(enabled && hovering && !PlayerArtMotion.reduced(reduceMotion) ? 1.02 : 1)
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
    func ambientArtBreathing(_ active: Bool) -> some View {
        modifier(AmbientArtBreathing(active: active))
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
