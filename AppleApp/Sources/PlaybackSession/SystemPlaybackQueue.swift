#if os(macOS)
import AppKit
import MediaPlayer

/// Shares the queue with the Mac's Now Playing service, the way Music does, so
/// that a notch player (Vorssaint's "Up next") can list it and play a row.
///
/// AppKit has no public API for this: `playbackQueueDataSource`, the content
/// item class and the play-item command are private, so each one is looked up
/// at run time and nothing is installed when any of them is missing. The system
/// asks only when somebody is looking, on the main queue.
///
/// Once a data source is installed the system describes the playing song from
/// its content item, not from `nowPlayingInfo`, so `sync` mirrors every
/// publication onto that item.
@MainActor
final class SystemPlaybackQueue: NSObject {
    struct Row {
        /// Unique per queue row: the same song can be queued twice.
        let id: String
        /// The song, as `sync(key:info:)` names it.
        let key: String
        var title: String
        var artist: String
        var album: String?
        var duration: Double
        var isExplicit: Bool?
        var artworkData: Data?
        var artworkURL: String?
    }

    /// The rows at `offsets` from the playing one (0), clipped to the queue.
    /// `first` is the offset of the first row returned.
    var rows: ((_ offsets: ClosedRange<Int>) -> (first: Int, rows: [Row]))?
    /// Plays the row with this identifier; false when it left the queue.
    var play: ((String) -> Bool)?

    private static let itemClass = NSClassFromString("MPNowPlayingContentItem") as? MPContentItem.Type
    private static let setSource = NSSelectorFromString("setPlaybackQueueDataSource:")
    private static let invalidateQueue = NSSelectorFromString("invalidatePlaybackQueue")

    private var installed = false
    private var commandTarget: Any?
    private var items: [String: MPContentItem] = [:]
    private var known: [String: Row] = [:]
    private var playingID: String?
    private var published: (key: String, info: [String: Any])?
    private var invalidation: Task<Void, Never>?

    private var playCommand: MPRemoteCommand? {
        let center = MPRemoteCommandCenter.shared()
        guard center.responds(to: NSSelectorFromString("playItemInQueueCommand")) else { return nil }
        return center.value(forKey: "playItemInQueueCommand") as? MPRemoteCommand
    }

    /// Called with every publication of the playing song.
    func sync(key: String?, info: [String: Any]) {
        guard let key else { return }
        published = (key, info)
        if !installed {
            install()
        } else if let playingID, known[playingID]?.key == key, let item = items[playingID] {
            describe(item, from: info)
        } else {
            changed()
        }
    }

    /// The queue or the playing row changed. Coalesced: one edit writes the
    /// queue and the index separately.
    func changed() {
        guard installed, invalidation == nil else { return }
        invalidation = Task { @MainActor [weak self] in
            guard let self else { return }
            self.invalidation = nil
            guard self.installed else { return }
            MPNowPlayingInfoCenter.default().perform(Self.invalidateQueue)
        }
    }

    func remove() {
        invalidation?.cancel()
        invalidation = nil
        published = nil
        items = [:]
        known = [:]
        playingID = nil
        guard installed else { return }
        installed = false
        if let commandTarget { playCommand?.removeTarget(commandTarget) }
        commandTarget = nil
        playCommand?.isEnabled = false
        MPNowPlayingInfoCenter.default().perform(Self.setSource, with: nil)
    }

    private func install() {
        let center = MPNowPlayingInfoCenter.default()
        guard rows != nil, Self.itemClass != nil,
              center.responds(to: Self.setSource), center.responds(to: Self.invalidateQueue),
              let command = playCommand else { return }
        installed = true
        command.isEnabled = true
        commandTarget = command.addTarget { [weak self] event in
            let selector = NSSelectorFromString("contentItemID")
            guard event.responds(to: selector),
                  let id = event.value(forKey: "contentItemID") as? String else { return .commandFailed }
            Task { @MainActor [weak self] in _ = self?.play?(id) }
            return .success
        }
        center.perform(Self.setSource, with: self)
        changed()
    }

    // MARK: - Data source (selectors MediaPlayer calls)

    @objc(nowPlayingInfoCenter:contentItemIDsFromOffset:toOffset:nowPlayingIndex:)
    private func contentItemIDs(_ center: Any, from: Int, to: Int,
                                nowPlayingIndex: UnsafeMutablePointer<Int>?) -> [String] {
        guard from <= to, let answer = rows?(from...to) else { return [] }
        nowPlayingIndex?.pointee = max(0, -answer.first)
        for (index, row) in answer.rows.enumerated() {
            known[row.id] = row
            if answer.first + index == 0 { playingID = row.id }
        }
        return answer.rows.map(\.id)
    }

    @objc(nowPlayingInfoCenter:contentItemIDForOffset:)
    private func contentItemID(_ center: Any, offset: Int) -> String? {
        var index = 0
        let ids = contentItemIDs(center, from: offset, to: offset, nowPlayingIndex: &index)
        return ids.first
    }

    @objc(nowPlayingInfoCenter:contentItemForID:)
    private func contentItem(_ center: Any, id: String) -> MPContentItem? {
        if let item = items[id] {
            describePlaying(item, id: id)
            return item
        }
        guard let row = known[id], let type = Self.itemClass else { return nil }
        let item = type.init(identifier: id)
        item.title = row.title
        set(item, "trackArtistName", row.artist)
        set(item, "albumName", row.album)
        if row.duration > 0 { set(item, "duration", row.duration) }
        if let explicit = row.isExplicit { item.isExplicitContent = explicit }
        describePlaying(item, id: id)
        // A long listening session walks far; keep only what can be asked for.
        if items.count > 200 { items = items.filter { $0.key == playingID } }
        items[id] = item
        return item
    }

    @objc(playbackQueueIdentifierForNowPlayingInfoCenter:)
    private func queueIdentifier(_ center: Any) -> String { "bitchord-queue" }

    @objc(nowPlayingInfoCenter:artworkForContentItem:size:completion:)
    private func artwork(_ center: Any, item: MPContentItem, size: CGSize,
                         completion: @escaping @convention(block) (NSImage?, NSError?) -> Void) {
        let side = max(size.width, size.height, 96)
        let id = item.identifier
        if id == playingID, let published, published.key == known[id]?.key,
           let artwork = published.info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork {
            completion(artwork.image(at: CGSize(width: side, height: side)), nil)
        } else if let data = known[id]?.artworkData {
            completion(NSImage(data: data), nil)
        } else if let url = known[id]?.artworkURL,
                  let sized = SharedArtwork.sized(url, Int(side)) {
            Task { completion(await ArtworkCache.shared.load(sized), nil) }
        } else {
            completion(nil, nil)
        }
    }

    // MARK: - Content items

    private func describePlaying(_ item: MPContentItem, id: String) {
        guard id == playingID, let published, published.key == known[id]?.key else { return }
        describe(item, from: published.info)
    }

    private func describe(_ item: MPContentItem, from info: [String: Any]) {
        if let title = info[MPMediaItemPropertyTitle] as? String { item.title = title }
        set(item, "trackArtistName", info[MPMediaItemPropertyArtist])
        set(item, "duration", info[MPMediaItemPropertyPlaybackDuration])
        set(item, "playbackRate", info[MPNowPlayingInfoPropertyPlaybackRate])
        set(item, "elapsedTime", info[MPNowPlayingInfoPropertyElapsedPlaybackTime])
        if let explicit = info[MPMediaItemPropertyIsExplicit] as? Bool { item.isExplicitContent = explicit }
        if let artwork = info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork, item.artwork !== artwork {
            item.artwork = artwork
        }
        // Without these the song has no cover until somebody asks for one.
        if info[MPMediaItemPropertyArtwork] != nil, let published {
            set(item, "artworkIdentifier", published.key)
            set(item, "hasArtwork", true)
        }
    }

    private func set(_ item: MPContentItem, _ key: String, _ value: Any?) {
        let setter = NSSelectorFromString("set\(key.prefix(1).uppercased())\(key.dropFirst()):")
        guard let value, item.responds(to: setter) else { return }
        item.setValue(value, forKey: key)
    }
}
#endif
