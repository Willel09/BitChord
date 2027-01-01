#if os(iOS)
import SwiftUI
import UIKit

/// The Home Screen quick actions on the app icon. Set in code, so the titles
/// come from the string catalogue like every other label.
@MainActor
enum QuickAction: String, CaseIterable {
    case resume, search, liked, downloads

    private var item: UIApplicationShortcutItem {
        let title: String
        let symbol: String
        switch self {
        case .resume: (title, symbol) = (String(localized: "Resume"), "play.fill")
        case .search: (title, symbol) = (String(localized: "Search"), "magnifyingglass")
        case .liked: (title, symbol) = (String(localized: "Liked Music"), "heart.fill")
        case .downloads: (title, symbol) = (String(localized: "Downloads"), "arrow.down.circle")
        }
        return UIApplicationShortcutItem(type: rawValue, localizedTitle: title, localizedSubtitle: nil,
                                         icon: UIApplicationShortcutIcon(systemImageName: symbol))
    }

    static func install() {
        UIApplication.shared.shortcutItems = allCases.map(\.item)
    }

    /// Waits for the first content first: on a cold start the views that act on
    /// these requests do not exist yet.
    func perform() async {
        let services = AppServices.shared
        if self == .resume { return await services.runTransport("play") }
        await services.waitUntilReady()
        let model = services.appModel
        let wasPresenting = model.nowPlayingPresented || model.settingsPresented
            || model.pendingDetail != nil || model.downloadsPresented
        model.nowPlayingPresented = false
        model.settingsPresented = false
        model.pendingDetail = nil
        model.downloadsPresented = false
        // A sheet cannot go up while the last one is still coming down.
        if wasPresenting { try? await Task.sleep(for: .milliseconds(600)) }
        switch self {
        case .resume: break
        case .search:
            model.requestedTab = .search
            model.focusSearch = true
        case .liked:
            model.pendingDetail = .detail(browseId: "VLLM", title: String(localized: "Liked Music"))
        case .downloads:
            model.downloadsPresented = true
        }
    }
}

extension DownloadAppDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .windowApplication { configuration.delegateClass = QuickActionSceneDelegate.self }
        return configuration
    }
}

final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    /// Cold start: the action arrives with the scene's connection.
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let action = options.shortcutItem.flatMap({ QuickAction(rawValue: $0.type) }) else { return }
        Task { await action.perform() }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        let action = QuickAction(rawValue: shortcutItem.type)
        if let action { Task { await action.perform() } }
        completionHandler(action != nil)
    }
}
#endif
