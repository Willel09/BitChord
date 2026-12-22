import SwiftUI
#if os(macOS)
import AppKit
#endif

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
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            report()
        }

        private func report() {
            guard let window else { return }
            let visible = window.occlusionState.contains(.visible)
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
