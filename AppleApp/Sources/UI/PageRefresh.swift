import SwiftUI

extension Notification.Name {
    /// View › Reload Page (⌘R) on the Mac.
    static let reloadVisiblePage = Notification.Name("BitChordReloadVisiblePage")
}

extension View {
    /// `.refreshable`, plus ⌘R on the Mac (which has no pull-to-refresh):
    /// the page reloads while it is the one on screen.
    func pageRefreshable(_ action: @escaping @Sendable () async -> Void) -> some View {
        refreshable(action: action)
            #if os(macOS)
            .modifier(MacReloadCommand(action: action))
            #endif
    }
}

#if os(macOS)
private struct MacReloadCommand: ViewModifier {
    let action: @Sendable () async -> Void
    @State private var visible = false
    @State private var reloading = false

    func body(content: Content) -> some View {
        content
            .onAppear { visible = true }
            .onDisappear { visible = false }
            .onReceive(NotificationCenter.default.publisher(for: .reloadVisiblePage)) { _ in
                guard visible, !reloading else { return }
                reloading = true
                Task {
                    await action()
                    reloading = false
                }
            }
    }
}
#endif
