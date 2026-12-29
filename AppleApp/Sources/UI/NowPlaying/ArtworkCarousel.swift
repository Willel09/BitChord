import SwiftUI
import BitChordShared
#if os(iOS)
import UIKit
#endif

/// Apple Music's artwork carousel: the big card with the previous and next
/// covers waiting either side of it.
///
/// - Swipe (iPhone/iPad): the card follows the finger horizontally, the
///   neighbour peeks in, past the queue's ends it rubber-bands; releasing
///   past a fraction of the side or with a flick commits a skip, snapping
///   with a spring and a light haptic. A UIKit pan that only begins when
///   the touch moves more sideways than vertically, so the stage's swipe up
///   for Up Next and the sheet's swipe down to close keep working.
/// - Any other track change (auto-advance, buttons, keys): the old cover
///   slides out and the new one slides in from the side it came from.
/// - Reduce Motion / Cover Art Motion off: no sliding; covers cross-fade,
///   and a swipe still skips.
///
/// Neighbours are plain still art (no canvas decoder), drawn only while the
/// strip is moving.
struct ArtworkCarousel: View {
    @Environment(PlaybackController.self) private var controller
    var side: CGFloat
    var canvasActive: Bool
    var swipeEnabled: Bool
    /// Clips the strip to the slot (plus room for the shadow), for layouts
    /// with other content beside the art (the Mac two-column player).
    var clipsToSlot = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerArtMotion.enabledKey) private var motionOn = true
    @State private var offset: CGFloat = 0
    @State private var neighboursShown = false
    /// A committed swipe waiting for its track: +1 next, −1 previous.
    @State private var pending = 0
    @State private var pendingTask: Task<Void, Never>?

    private typealias Tuning = PlayerArtMotion.Carousel

    private var pitch: CGFloat { side + Tuning.gap }
    @Environment(\.visualMotionAllowed) private var motion
    private var reduced: Bool { !motion || PlayerArtMotion.reduced(reduceMotion, enabled: motionOn) }

    private var previousEntry: QueueEntry? {
        let queue = controller.queue, index = controller.playingIndex
        guard !queue.isEmpty else { return nil }
        if index > 0, index - 1 < queue.count { return queue[index - 1] }
        if controller.repeatMode == .all, queue.count > 1 { return queue.last }
        return nil
    }

    private var nextEntry: QueueEntry? {
        let queue = controller.queue, index = controller.playingIndex
        guard !queue.isEmpty else { return nil }
        if index + 1 < queue.count { return queue[index + 1] }
        if controller.repeatMode == .all, queue.count > 1 { return queue.first }
        return nil
    }

    var body: some View {
        let current = controller.current
        ZStack {
            if neighboursShown, let previousEntry {
                neighbour(previousEntry, at: offset - pitch)
            }
            SleeveArt(
                entry: current,
                canvasURL: controller.canvasURL,
                fallbackURL: controller.canvasFallbackURL,
                isPlaying: controller.isPlaying,
                canvasActive: canvasActive,
                side: side
            )
            .id(current?.id)
            .transition(.opacity)
            .scaleEffect(scale(at: offset))
            .rotation3DEffect(tilt(at: offset), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .offset(x: offset)
            if neighboursShown, let nextEntry {
                neighbour(nextEntry, at: offset + pitch)
            }
        }
        .frame(width: side, height: side)
        .modifier(SlotClip(enabled: clipsToSlot))
        .modifier(SwipeToSkip(enabled: swipeEnabled, onChanged: dragChanged, onEnded: dragEnded))
        .onChange(of: current?.id) { old, new in trackChanged(from: old, to: new) }
        .onDisappear { pendingTask?.cancel() }
    }

    /// Covers shrink a little and fade as they leave the centre slot.
    private func scale(at x: CGFloat) -> CGFloat {
        let progress = min(1, abs(x) / pitch)
        return 1 - (1 - Tuning.neighbourScale) * progress
    }

    /// Covers turn away from the centre as they travel, like a shelf of
    /// records.
    private func tilt(at x: CGFloat) -> Angle {
        .degrees(-Tuning.neighbourTilt * Double(max(-1, min(1, x / pitch))))
    }

    private func neighbour(_ entry: QueueEntry, at x: CGFloat) -> some View {
        ArtworkView(entry: entry, side: side)
            .frame(width: side, height: side)
            .clipShape(.rect(cornerRadius: PlayerArtStyle.radius(for: side), style: .continuous))
            .modifier(SleeveMotion(isPlaying: controller.isPlaying, large: side >= 120))
            .scaleEffect(scale(at: x))
            .rotation3DEffect(tilt(at: x), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .opacity(Double(min(1, max(0, 1 - abs(x) / pitch * 0.6))))
            .offset(x: x)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Swipe

    private func dragChanged(_ dx: CGFloat) {
        guard pending == 0 else { return }
        pendingTask?.cancel()
        neighboursShown = true
        let blocked = (dx < 0 && nextEntry == nil) || (dx > 0 && previousEntry == nil)
        offset = blocked ? dx * Tuning.rubberBand : dx
    }

    private func dragEnded(_ dx: CGFloat, _ velocity: CGFloat) {
        guard pending == 0 else { return }
        let threshold = side * Tuning.commitFraction
        let forward = (dx < -threshold || velocity < -Tuning.commitVelocity) && nextEntry != nil && dx <= 0
        let backward = (dx > threshold || velocity > Tuning.commitVelocity) && previousEntry != nil && dx >= 0
        guard forward || backward else {
            settle()
            return
        }
        let direction = forward ? 1 : -1
        pending = direction
        Haptics.play(.tick)
        withAnimation(reduced ? .easeOut(duration: 0.2) : Tuning.snap) {
            offset = reduced ? 0 : -CGFloat(direction) * pitch
        } completion: {
            guard pending == direction else { return }
            if direction > 0 {
                controller.next()
            } else {
                // A swipe back always means the previous track, never the
                // "restart this one" that Previous does a few seconds in.
                if controller.position > PlaybackController.backRestartsAfter { controller.seek(to: 0) }
                controller.previous()
            }
            // The load may fail or the queue may not move: spring back.
            pendingTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(Tuning.commitTimeout))
                guard !Task.isCancelled, pending == direction else { return }
                pending = 0
                settle()
            }
        }
    }

    private func settle() {
        withAnimation(Tuning.snap) { offset = 0 } completion: {
            if offset == 0, pending == 0 { neighboursShown = false }
        }
    }

    // MARK: Track change

    private func trackChanged(from old: String?, to new: String?) {
        pendingTask?.cancel()
        guard old != nil, new != nil else { offset = 0; pending = 0; return }
        let direction: Int
        if pending != 0 {
            direction = pending
        } else if let old, let oldIndex = controller.queue.firstIndex(where: { $0.id == old }) {
            let index = controller.playingIndex
            let wrappedForward = oldIndex == controller.queue.count - 1 && index == 0
            direction = (oldIndex < index || wrappedForward) ? 1 : -1
        } else {
            direction = 1
        }
        pending = 0
        if reduced {
            // Cross-fade only (the centre card's opacity transition).
            withAnimation(.easeInOut(duration: 0.3)) { offset = 0 }
            neighboursShown = false
            return
        }
        // The new card now sits in the centre slot. Shift the strip by one
        // slot without animation so it is drawn where it came from — the
        // outgoing card lands in the neighbour slot it is leaving to — then
        // let the spring carry both home.
        var shift = Transaction(); shift.disablesAnimations = true
        withTransaction(shift) {
            neighboursShown = true
            offset += CGFloat(direction) * pitch
        }
        withAnimation(Tuning.snap) { offset = 0 } completion: {
            if offset == 0, pending == 0 { neighboursShown = false }
        }
    }
}

private struct SlotClip: ViewModifier {
    var enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.mask { Rectangle().padding(-30) }
        } else {
            content
        }
    }
}

/// The horizontal-only pan on iOS; nothing on the Mac.
private struct SwipeToSkip: ViewModifier {
    var enabled: Bool
    var onChanged: (CGFloat) -> Void
    var onEnded: (CGFloat, CGFloat) -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        if enabled {
            content.gesture(HorizontalPan(onChanged: onChanged, onEnded: onEnded))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(iOS)
/// A pan that begins only when the touch is moving clearly sideways, so it
/// never claims the vertical swipes around it.
private struct HorizontalPan: UIGestureRecognizerRepresentable {
    var onChanged: (CGFloat) -> Void
    var onEnded: (CGFloat, CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let dx = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began, .changed:
            onChanged(dx)
        case .ended:
            onEnded(dx, recognizer.velocity(in: recognizer.view).x)
        case .cancelled, .failed:
            onEnded(0, 0)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.3
        }
    }
}
#endif
