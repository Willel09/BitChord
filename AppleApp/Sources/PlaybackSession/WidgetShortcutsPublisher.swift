import Foundation
import WidgetKit
import BitChordShared

/// Feeds the "Pinned & Recent" widget: Home pins plus recently played tracks,
/// each with a small cover JPEG cached in the App Group container (widgets
/// cannot load remote URLs). Writes off the main thread; reloads the widget
/// kind only when the published list actually changes.
@MainActor
final class WidgetShortcutsPublisher {
    static let shared = WidgetShortcutsPublisher()
    static let kind = "BitChordShortcutsWidget"
    static let maxRecents = 8
    private static let artEdge = 300

    private let writeQueue = DispatchQueue(label: "app.bitchord.widget-shortcuts", qos: .utility)
    private var pins: [WidgetShortcut] = []
    private var recents: [WidgetShortcut] = []
    private var lastPublished: [WidgetShortcut] = []
    private var pinTask: Task<Void, Never>?
    private var pendingReload: DispatchWorkItem?
    private var lastReload = Date.distantPast

    private init() {
        let saved = WidgetShortcut.load(from: BitChordAppGroup.defaults)
        pins = saved.filter { $0.kind == .pin }
        recents = saved.filter { $0.kind == .recent }
        lastPublished = saved
    }

    /// Home pins changed (or were loaded). Covers are fetched once per pin
    /// and artwork URL, then reused.
    func updatePins(_ homePins: [(id: String, title: String, subtitle: String?, artworkUrl: String?)]) {
        guard BitChordAppGroup.isProvisioned else { return }
        pinTask?.cancel()
        let previous = Dictionary(pins.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        pinTask = Task { [weak self] in
            var next: [WidgetShortcut] = []
            for pin in homePins {
                if Task.isCancelled { return }
                let file = "widget-pin-\(Self.stableHash(pin.id + "|" + (pin.artworkUrl ?? ""))).jpg"
                var artworkFile: String? = nil
                if let url = WidgetArtworkFiles.url(file), FileManager.default.fileExists(atPath: url.path) {
                    artworkFile = file
                } else if let raw = pin.artworkUrl, !raw.isEmpty {
                    artworkFile = await Self.cacheCover(remote: raw, file: file, label: pin.title)
                } else if let old = previous[pin.id]?.artworkFile {
                    artworkFile = old
                }
                next.append(WidgetShortcut(
                    id: pin.id, kind: .pin, title: pin.title, subtitle: pin.subtitle,
                    artworkFile: artworkFile,
                    link: Self.link("open-page", id: pin.id, title: pin.title)
                ))
            }
            guard !Task.isCancelled, let self else { return }
            self.pins = next
            self.commit(pinChange: true)
        }
    }

    /// A track started with its cover written for the Now Playing widget.
    /// Local files are skipped: a widget tile cannot reopen them.
    func notePlayed(id: String, videoId: String?, title: String, artist: String, coverJPEG: Data?) {
        guard BitChordAppGroup.isProvisioned, let videoId, !videoId.isEmpty else { return }
        let file = "widget-recent-\(Self.stableHash(videoId)).jpg"
        let existing = recents.first { $0.id == videoId }
        if existing != nil, recents.first?.id == videoId, existing?.artworkFile != nil || coverJPEG == nil { return }
        var item = WidgetShortcut(
            id: videoId, kind: .recent, title: title, subtitle: artist,
            artworkFile: existing?.artworkFile,
            link: Self.link("play-track", id: videoId, title: title)
        )
        if let coverJPEG {
            writeQueue.async {
                guard let url = WidgetArtworkFiles.url(file),
                      let small = WidgetArtworkFiles.jpeg(coverJPEG, maxEdge: Self.artEdge) else { return }
                do { try WidgetArtworkFiles.write(small, to: url) } catch {
                    PlaybackDebugLog.shared.record("Widget: couldn't write recent cover \(file): \(error.localizedDescription)")
                }
            }
            item.artworkFile = file
        }
        recents.removeAll { $0.id == videoId }
        recents.insert(item, at: 0)
        recents = Array(recents.prefix(Self.maxRecents))
        commit()
    }

    private func commit(pinChange: Bool = false) {
        let all = pins + recents
        guard all != lastPublished else { return }
        lastPublished = all
        let keep = Set(all.compactMap(\.artworkFile))
        writeQueue.async {
            guard let data = try? JSONEncoder().encode(all) else { return }
            let defaults = BitChordAppGroup.defaults
            defaults?.set(data, forKey: WidgetKeys.shortcuts)
            defaults?.synchronize()
            WidgetArtworkFiles.prune(prefix: "widget-pin-", keeping: keep)
            WidgetArtworkFiles.prune(prefix: "widget-recent-", keeping: keep)
        }
        pendingReload?.cancel()
        // Pins are explicit edits. Coalesce rapid skips on the recents shelf.
        let delay = pinChange ? 0.5 : max(1, 60 - Date().timeIntervalSince(lastReload))
        let work = DispatchWorkItem { [weak self] in
            self?.lastReload = Date()
            PowerDiagnostics.shared.note(.widgetReload)
            WidgetCenter.shared.reloadTimelines(ofKind: Self.kind)
        }
        pendingReload = work
        // After the write above lands (same serial queue, then a main hop).
        writeQueue.async { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }
    }

    private static func cacheCover(remote: String, file: String, label: String) async -> String? {
        let sized = SharedArtwork.sized(remote, artEdge) ?? remote
        let headers = LocalArtwork.isReference(sized) ? [:] : WebDavBridge.shared.playbackHeaders(fileUrl: sized)
        guard let data = await ArtworkRequests.shared.data(url: sized, headers: headers), !data.isEmpty else {
            PlaybackDebugLog.shared.record("Widget: couldn't fetch cover for pin \"\(label)\"")
            return nil
        }
        guard let url = WidgetArtworkFiles.url(file),
              let jpeg = WidgetArtworkFiles.jpeg(data, maxEdge: artEdge) else {
            PlaybackDebugLog.shared.record("Widget: couldn't decode cover for pin \"\(label)\"")
            return nil
        }
        do {
            try WidgetArtworkFiles.write(jpeg, to: url)
            return file
        } catch {
            PlaybackDebugLog.shared.record("Widget: couldn't write pin cover \(file): \(error.localizedDescription)")
            return nil
        }
    }

    private static func link(_ host: String, id: String, title: String) -> String {
        var c = URLComponents()
        c.scheme = "bitchord"
        c.host = host
        c.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "title", value: title)]
        return c.url?.absoluteString ?? "bitchord://open-player"
    }

    /// FNV-1a: stable across launches (Swift's `Hasher` is seeded per process).
    nonisolated static func stableHash(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }
}
