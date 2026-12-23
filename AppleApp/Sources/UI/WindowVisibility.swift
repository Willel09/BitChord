import SwiftUI
import Combine
#if os(macOS)
import AppKit
#endif

extension EnvironmentValues {
    @Entry var visualMotionAllowed = false
    @Entry var backdropMotionAllowed = false
    @Entry var playbackMotionAllowed = false
    @Entry var windowOnScreen = false
    // A visible Mac clock must keep time even when another app has focus.
    @Entry var windowVisibleForClock = true
}

/// One set of visibility and power observations per window, shared by rows,
/// sheets and the player. Loading and onboarding can animate without music.
struct WindowMotionPolicy: ViewModifier {
    @Environment(PlaybackController.self) private var controller
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isLuminanceReduced) private var dimmed
    @AppStorage(PlayerArtMotion.enabledKey) private var enabled = true
    @AppStorage("reduce_animation") private var reduceAnimation = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    #if os(macOS)
    @State private var windowVisible = false
    @State private var screensAwake = true
    @State private var sessionActive = true
    private var visible: Bool { windowVisible && screensAwake && sessionActive }
    #else
    private let visible = true
    #endif

    func body(content: Content) -> some View {
        let onScreen = visible && phase == .active && !dimmed
        let motion = onScreen && enabled && !reduced && !reduceAnimation && !lowPower
        let playing = motion && controller.isPlaying
        content
            .environment(\.windowOnScreen, onScreen)
            .environment(\.backdropMotionAllowed, motion)
            .environment(\.visualMotionAllowed, motion && controller.state != .paused)
            .environment(\.playbackMotionAllowed, playing)
            #if os(macOS)
            .environment(\.windowVisibleForClock, visible)
            .onWindowVisibilityChange { windowVisible = $0 }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in screensAwake = false }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidWakeNotification)) { _ in screensAwake = true }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in sessionActive = false }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidBecomeActiveNotification)) { _ in sessionActive = true }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
                .receive(on: RunLoop.main)) { _ in lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
            #if os(iOS)
            .onChange(of: playing, initial: true) { _, allow in PerformanceTuner.shared.setVisible(allow) }
            #endif
    }
}

/// Reports whether any part of the view's window can be seen.
///
/// On the Mac `scenePhase` stays `.active` while the window sits fully behind
/// other windows, on another Space, or minimized to the Dock, so work gated on
/// it alone (a looping canvas decoder, say) kept running for nobody.
/// `NSWindow.occlusionState` is what AppKit itself uses to stop drawing.
/// On iOS the scene phase already covers this and the value is always true.
extension View {
    func onWindowVisibilityChange(_ action: @escaping (Bool) -> Void) -> some View {
        #if os(macOS)
        background(WindowVisibilityReader(onChange: action).allowsHitTesting(false))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    final class ReaderView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observer: NSObjectProtocol?
        private var reported: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { report(); return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            report()
        }

        private func report() {
            let visible = window?.occlusionState.contains(.visible) == true
            guard visible != reported else { return }
            reported = visible
            // Off the view-update pass that moved the view into its window.
            DispatchQueue.main.async { [weak self] in self?.onChange?(visible) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
#endif
