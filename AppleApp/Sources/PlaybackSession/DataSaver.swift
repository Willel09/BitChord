import Foundation
import AVFoundation
import BitChordShared

/// Data Saver: one switch for everything optional that costs data.
///
/// While on, streaming is capped at Low quality (the shared core applies the
/// cap to every source), and the app skips animated covers and music videos,
/// the Lock Screen cover prewarm, the lossless upgrade race, the next song's
/// early stream-link lookup, the new-release check, and fetches artwork one
/// size smaller. Downloads keep their own quality.
enum DataSaver {
    enum Mode: String, CaseIterable, Identifiable {
        case off, cellular, always
        var id: String { rawValue }
        var title: String {
            switch self {
            case .off: String(localized: "Off")
            case .cellular: String(localized: "On Cellular")
            case .always: String(localized: "Always")
            }
        }
    }

    static let key = "data_saver_mode"

    @MainActor static var mode: Mode {
        get { Mode(rawValue: PlatformSettings.shared.getString(key: key, default: "off")) ?? .off }
        set {
            PlatformSettings.shared.putString(key: key, value: newValue.rawValue)
            sync()
        }
    }

    /// Whether Data Saver applies on the connection in hand.
    @MainActor static var isOn: Bool {
        switch mode {
        case .off: false
        case .always: true
        case .cellular: NetworkQuality.shared.metered
        }
    }

    /// Thread-safe mirror of `isOn` for code off the main actor.
    nonisolated(unsafe) private(set) static var active = false

    /// Pushes the state to the shared core (stream quality cap). Called at
    /// launch, on every network change and when the setting changes.
    @MainActor static func sync() {
        let on = isOn
        active = on
        AppSettings.shared.setDataSaverActive(value: on)
        VideoPlayback.shared.refreshNetworkPolicy()
    }
}

/// Bytes this app fetched, by what they were for. Counts what passes through
/// the app's own URL sessions, the audio decoder and AVPlayer items; the
/// shared core's catalogue and lyrics requests are counted under "Catalog &
/// lyrics" only when they go through the app's sessions.
///
/// Kept for the current session and as a running total since the last reset.
final class DataUsage: @unchecked Sendable {
    static let shared = DataUsage()

    enum Category: String, CaseIterable, Identifiable {
        case audio, video, artwork, catalog, downloads, other
        var id: String { rawValue }
        var title: String {
            switch self {
            case .audio: String(localized: "Streaming audio")
            case .video: String(localized: "Canvas & music videos")
            case .artwork: String(localized: "Artwork")
            case .catalog: String(localized: "Catalog & lyrics")
            case .downloads: String(localized: "Downloads & cached audio")
            case .other: String(localized: "Other")
            }
        }
    }

    private let lock = NSLock()
    private var session: [Category: Int64] = [:]
    private var lastDecoderBytes: UInt64 = 0
    private var itemBytes: [ObjectIdentifier: Int64] = [:]
    private var audioItems = Set<ObjectIdentifier>()
    private var observer: NSObjectProtocol?
    private var dirty = 0
    private static let totalKey = "dataUsage.total"
    private static let sinceKey = "dataUsage.since"

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.newAccessLogEntryNotification, object: nil, queue: nil
        ) { [weak self] note in
            guard let item = note.object as? AVPlayerItem else { return }
            self?.noteAccessLog(item)
        }
    }

    /// Starts observing (AVPlayer access logs). Call once at launch; the
    /// observer is installed by `init`.
    func start() { _ = since }

    var since: Date {
        let t = UserDefaults.standard.double(forKey: Self.sinceKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : Date()
    }

    func record(_ category: Category, bytes: Int64) {
        guard bytes > 0 else { return }
        lock.lock()
        session[category, default: 0] += bytes
        dirty += 1
        let flush = dirty >= 50
        if flush { dirty = 0 }
        lock.unlock()
        if flush { persist() }
    }

    /// Classifies a finished URL request by host.
    func record(url: URL?, bytes: Int64, download: Bool = false) {
        record(download ? .downloads : Self.category(for: url), bytes: bytes)
    }

    static func category(for url: URL?) -> Category {
        guard let host = url?.host?.lowercased() else { return .other }
        if host.hasSuffix("googlevideo.com") || host.contains("saavn") || host.hasSuffix("sndcdn.com")
            || host.contains("aac.") || host.contains("audio") { return .audio }
        if host.hasSuffix("ytimg.com") || host.hasSuffix("ggpht.com") || host.hasSuffix("googleusercontent.com")
            || host.contains("img") || host.contains("image") || host.contains("artwork")
            || host.hasSuffix("mzstatic.com") { return .artwork }
        if host.contains("canvas") || host.contains("video") || host.hasSuffix("scdn.co") { return .video }
        if host.hasSuffix("youtube.com") || host.hasSuffix("lrclib.net") || host.contains("lyric")
            || host.contains("musixmatch") || host.contains("genius") || host.hasSuffix("googleapis.com") { return .catalog }
        return .other
    }

    /// AVPlayer items whose bytes are audio (the Dolby/HLS audio renderer).
    func markAudioItem(_ item: AVPlayerItem) {
        lock.lock(); audioItems.insert(ObjectIdentifier(item)); lock.unlock()
    }

    private func noteAccessLog(_ item: AVPlayerItem) {
        let total = (item.accessLog()?.events ?? []).reduce(Int64(0)) { $0 + max(0, $1.numberOfBytesTransferred) }
        let id = ObjectIdentifier(item)
        lock.lock()
        let delta = total - (itemBytes[id] ?? 0)
        itemBytes[id] = total
        if itemBytes.count > 64 { itemBytes = [id: total] }
        let audio = audioItems.contains(id)
        lock.unlock()
        if delta > 0 { record(audio ? .audio : .video, bytes: delta) }
    }

    /// The decoder's own HTTP stream bytes, picked up when the panel asks.
    private func collectDecoder() {
        let now = mediaBytesReceived()
        lock.lock()
        let delta = now >= lastDecoderBytes ? now - lastDecoderBytes : now
        lastDecoderBytes = now
        lock.unlock()
        if delta > 0 { record(.audio, bytes: Int64(delta)) }
    }

    struct Snapshot {
        var session: [Category: Int64]
        var total: [Category: Int64]
        var since: Date
    }

    func snapshot() -> Snapshot {
        collectDecoder()
        lock.lock()
        let current = session
        lock.unlock()
        var total = storedTotal()
        for (k, v) in current { total[k, default: 0] += v }
        return Snapshot(session: current, total: total, since: since)
    }

    /// Folds the session into the stored total (on background and every 50
    /// records).
    func persist() {
        collectDecoder()
        lock.lock()
        let current = session
        session = [:]
        lock.unlock()
        guard !current.isEmpty else { return }
        var total = storedTotal()
        for (k, v) in current { total[k, default: 0] += v }
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: total.map { ($0.key.rawValue, $0.value) }), forKey: Self.totalKey)
        if UserDefaults.standard.double(forKey: Self.sinceKey) == 0 {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.sinceKey)
        }
        lock.lock()
        for (k, v) in current { sessionPersisted[k, default: 0] += v }
        lock.unlock()
    }

    /// What this session already folded into the total (so "this session"
    /// stays whole after a persist).
    private var sessionPersisted: [Category: Int64] = [:]

    func sessionTotals() -> [Category: Int64] {
        let snap = snapshot()
        lock.lock()
        var merged = sessionPersisted
        lock.unlock()
        for (k, v) in snap.session { merged[k, default: 0] += v }
        return merged
    }

    func reset() {
        lock.lock()
        session = [:]
        sessionPersisted = [:]
        lock.unlock()
        UserDefaults.standard.removeObject(forKey: Self.totalKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.sinceKey)
    }

    private func storedTotal() -> [Category: Int64] {
        let raw = UserDefaults.standard.dictionary(forKey: Self.totalKey) as? [String: Int64] ?? [:]
        var out: [Category: Int64] = [:]
        for (k, v) in raw { if let c = Category(rawValue: k) { out[c] = v } }
        return out
    }
}

/// Collects per-request byte counts for a URL session (its delegate forwards
/// `didFinishCollecting metrics` here).
enum DataUsageMetrics {
    static func record(_ metrics: URLSessionTaskMetrics, task: URLSessionTask, download: Bool = false) {
        let bytes = metrics.transactionMetrics.reduce(Int64(0)) { $0 + max(0, $1.countOfResponseBodyBytesReceived) }
        DataUsage.shared.record(url: task.originalRequest?.url ?? task.currentRequest?.url, bytes: bytes, download: download)
    }
}
