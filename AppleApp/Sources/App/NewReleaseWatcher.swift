import Foundation
import UserNotifications
import BitChordShared
#if os(iOS)
import UIKit
#endif

/// Notices new albums, singles and EPs from the artists the listener follows
/// (YouTube Music subscriptions) and posts a local notification for each.
///
/// Opt-in (Settings › Playback › New Release Alerts). Runs when the app comes
/// to the foreground, at most every 12 hours, only on an unmetered network and
/// outside Low Power Mode, for up to 40 followed artists. An artist seen for
/// the first time is recorded silently, so turning the feature on does not
/// announce a back catalogue.
@MainActor
final class NewReleaseWatcher: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NewReleaseWatcher()

    static let enabledKey = "new_release_alerts"
    private static let lastCheckKey = "newReleases.lastCheck"
    private static let seenKey = "newReleases.seen"
    private static let interval: TimeInterval = 12 * 3600
    private static let artistCap = 40
    private static let perArtistMemory = 30

    /// Opens a release page (set by the app at launch).
    var open: ((_ browseId: String, _ title: String) -> Void)?
    private var running = false

    static var enabled: Bool {
        get { PlatformSettings.shared.getBoolean(key: enabledKey, default: false) }
        set { PlatformSettings.shared.putBoolean(key: enabledKey, value: newValue) }
    }

    func install(open: @escaping (_ browseId: String, _ title: String) -> Void) {
        self.open = open
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asks for permission to notify; false when refused.
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func checkIfDue(signedIn: Bool, force: Bool = false) {
        guard Self.enabled, signedIn, !running else { return }
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        guard force || Date().timeIntervalSince1970 - last > Self.interval else { return }
        guard NetworkQuality.shared.connected, !NetworkQuality.shared.metered,
              !ProcessInfo.processInfo.isLowPowerModeEnabled, !DataSaver.isOn else { return }
        running = true
        Task { [weak self] in
            await self?.check()
            self?.running = false
        }
    }

    private func check() async {
        guard let shelves = try? await InnertubeFeed.shared.library() else { return }
        let artists = (libraryShelf(titled: "subscriptions", in: shelves)?.items ?? [])
            .compactMap { card -> (String, String)? in
                guard let id = card.browseId, id.hasPrefix("UC") else { return nil }
                return (id, card.title)
            }
            .prefix(Self.artistCap)
        var seen = (UserDefaults.standard.dictionary(forKey: Self.seenKey) as? [String: [String]]) ?? [:]
        var fresh: [(release: ShelfCard, artist: String)] = []
        let thisYear = Calendar.current.component(.year, from: Date())
        for (artistId, artistName) in artists {
            guard !Task.isCancelled, Self.enabled else { return }
            guard let page = try? await InnertubeDetail.shared.browseArtist(browseId: artistId) else { continue }
            let releases = Self.recentReleases(page.sections)
            guard !releases.isEmpty else { continue }
            let known = seen[artistId]
            if let known {
                for card in releases where !known.contains(card.id) {
                    // A release YouTube only now lists can be years old.
                    if let year = ArtistDiscographyView.year(card), year < thisYear - 1 { continue }
                    fresh.append((card, artistName))
                }
            }
            let merged = (releases.map(\.id) + (known ?? [])).reduce(into: [String]()) { list, id in
                if !list.contains(id) { list.append(id) }
            }
            seen[artistId] = Array(merged.prefix(Self.perArtistMemory))
        }
        UserDefaults.standard.set(seen, forKey: Self.seenKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
        await notify(fresh)
    }

    /// The newest few releases on an artist page: the promoted latest release
    /// and the first cards of Albums and Singles & EPs.
    static func recentReleases(_ sections: [FeedShelf]) -> [ShelfCard] {
        let latest = sections.filter { $0.title.localizedCaseInsensitiveContains("latest release") }
            .flatMap { $0.items.prefix(1) }
        let shelves = ArtistDiscographyView.releaseShelves(sections).flatMap { $0.items.prefix(3) }
        var ids = Set<String>()
        return (latest + shelves).filter { $0.browseId != nil && ids.insert($0.id).inserted }
    }

    private func notify(_ fresh: [(release: ShelfCard, artist: String)]) async {
        guard !fresh.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        for item in fresh.prefix(4) {
            let content = UNMutableNotificationContent()
            content.title = String(localized: "New from \(item.artist)")
            content.body = item.release.subtitle.map { "\(item.release.title) · \($0)" } ?? item.release.title
            content.sound = .default
            content.threadIdentifier = "new-releases"
            content.userInfo = ["browseId": item.release.browseId ?? "", "title": item.release.title]
            let request = UNNotificationRequest(identifier: "release-\(item.release.id)", content: content, trigger: nil)
            try? await center.add(request)
        }
        if fresh.count > 4 {
            let content = UNMutableNotificationContent()
            content.title = String(localized: "New releases")
            content.body = String(localized: "\(fresh.count - 4) more from artists you follow")
            content.threadIdentifier = "new-releases"
            try? await center.add(UNNotificationRequest(identifier: "release-more-\(UUID().uuidString)", content: content, trigger: nil))
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let browseId = info["browseId"] as? String, !browseId.isEmpty else { return }
        let title = info["title"] as? String ?? ""
        await MainActor.run {
            NewReleaseWatcher.shared.open?(browseId, title)
        }
    }
}
