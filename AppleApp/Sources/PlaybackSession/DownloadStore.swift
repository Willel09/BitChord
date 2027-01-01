import Foundation
import Observation
import CryptoKit
import BitChordShared

private struct DownloadLyrics: Sendable {
    let plain: String?
    let synced: String?
}

struct DownloadedTrack: Identifiable, Hashable {
    let path: String
    var title: String
    var artist: String
    var album: String
    var artwork: Data?
    var artworkURL: String? = nil
    var id: String { path }
}

/// Durable intent and assets are separate: collections own requests, requests
/// resolve to renditions, and several requests may share one physical file.
@MainActor @Observable
final class DownloadStore {
    static let shared = DownloadStore()
    enum RequestResult: Equatable { case started, blockedByWifiOnly, alreadyExists, ignoredLocalTrack }
    enum RetryAllResult: Equatable { case started(Int), waitingForWiFi(Int), waitingForNetwork(Int), noFailedJobs }
    struct Job: Identifiable, Codable {
        enum Status: String, Codable { case queued, running, done, failed }
        let id: String
        var runID: String
        var title: String
        var status: Status
        var message: String?
        var entry: QueueEntry
        var quality: String
        var attempts = 0
        var retryAt: Date? = nil
        var cancelled = false
        var resolved: ResolvedDownload? = nil
        var youtubeFallback: Bool? = nil
        var requiresNetwork: Bool? = nil
    }
    struct Owner: Identifiable, Codable {
        var id: String
        var browseId: String?
        var accountId: String
        var title: String
        var requests: [String]
        var thumbnailUrl: String? = nil
        /// What each request asked for, so a saved playlist keeps its own
        /// rows (title, id, artwork) even when audio is shared or not there yet.
        var entries: [String: QueueEntry]? = nil
    }
    /// One row of a saved playlist, in playlist order.
    struct PlaylistSong: Identifiable {
        let id: Int
        let requestId: String
        let entry: QueueEntry
        let saved: Bool
    }
    /// A playlist that exists only on this device (an import); never synced.
    static let localPrefix = "local:"
    struct Asset: Codable {
        var id: String
        var path: String
        var provider: String
        var recordingIdentity: String
        var codec: String
        var kbps: Int
        var lossless: Bool
        var youtubeVideoId: String?
        var bytes: Int64
        var sha256: String
        var entry: QueueEntry
        var managed: Bool
        var sampleRate: Int? = nil
        var bitDepth: Int? = nil
        var quality: String? = nil
        var entryKeys: Set<String>? = nil
        var recordingVerified: Bool? = nil
    }
    private struct Index: Codable {
        var version = 1
        var owners: [String: Owner] = [:]
        var assets: [String: Asset] = [:]
        var bindings: [String: String] = [:]
        var jobs: [Job] = []
        var migrated = false
        var pendingDeletes: Set<String>? = nil
    }
    private var index = Index()
    @ObservationIgnored private var historyOriginsByPath: [String: String]?
    @ObservationIgnored private var canonicalAssetPaths: [String: String]?
    private var restoreTask: Task<Void, Never>?
    private var restoreActions: [@MainActor () -> Void] = []
    private(set) var restoring = false
    private var refreshTask: Task<Void, Never>?
    private var refreshID = UUID()
    private(set) var items: [DownloadedTrack] = []
    private(set) var downloadedBytes: Int64 = 0
    private var storedBytesByRequest: [String: Int64] = [:]
    private(set) var downloadedEntryKeys: Set<String> = []
    var jobs: [Job] = []
    private(set) var activities: [String: DownloadActivity] = [:]
    var onChange: (() -> Void)?
    private var tasks: [String: Task<Void, Never>] = [:]
    private var taskVersions: [String: UUID] = [:]
    private var transferring: Set<String> = []
    private var leasePaths: Set<String> = []
    private var timer: Timer?
    private var syncs: Set<String> = []
    private var writable = true
    private let backend: any DownloadBackend
    private let workersEnabled: Bool
    private var verified: [String: Date] = [:]
    private var artworkBackfills: [String: Task<Void, Never>] = [:]
    var activeCount: Int { jobs.filter { $0.status == .queued || $0.status == .running }.count }
    var failedCount: Int { jobs.filter { $0.status == .failed }.count }
    var completedCount: Int { jobs.filter { $0.status == .done }.count }
    var collections: [Owner] { index.owners.values.filter { $0.browseId != nil && $0.accountId == accountId }.sorted { $0.title < $1.title } }
    var folder: URL { directory.appendingPathComponent("audio", isDirectory: true) }
    private let directory: URL
    private let legacyDirectoryOverride: URL?
    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private var accountId: String { AccountStore.shared.activeAccount()?.accountId ?? "guest" }
    private var legacyFolder: URL {
        if let legacyDirectoryOverride { return legacyDirectoryOverride }
        let base = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("BitChord", isDirectory: true)
    }

    init(directory: URL? = nil, startWorker: Bool = true, legacyDirectory: URL? = nil, backend: (any DownloadBackend)? = nil) {
        self.backend = backend ?? BridgeDownloadBackend()
        self.workersEnabled = startWorker
        self.legacyDirectoryOverride = legacyDirectory
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BitChord/Downloads", isDirectory: true)
        // A gathered index write must reach disk before the app is
        // suspended or quits (names, so this file needs neither UIKit nor AppKit).
        for name in ["UIApplicationDidEnterBackgroundNotification", "UIApplicationWillTerminateNotification",
                     "NSApplicationWillTerminateNotification"] {
            NotificationCenter.default.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.flushIndex(wait: true) }
            }
        }
        if startWorker {
            restoring = true; writable = false
            let root = self.directory
            let legacy = self.legacyFolder
            restoreTask = Task { [weak self] in
                let restored = await Task.detached(priority: .utility) { Self.readIndex(directory: root, legacyFolder: legacy) }.value
                guard let self else { return }
                switch restored {
                case .success(let restoredIndex):
                    self.index = restoredIndex
                    self.historyOriginsByPath = nil
                    self.canonicalAssetPaths = nil
                    self.jobs = Self.recoveredJobs(restoredIndex.jobs)
                    self.backfillOwnerEntries()
                    self.writable = true
                    self.reconcileRecoveredJobs()
                    self.refreshDownloadedEntryKeys()
                case .failure:
                    PlaybackDebugLog.shared.record("download index unavailable; downloads kept unchanged")
                }
                self.restoring = false
                let actions = self.restoreActions; self.restoreActions.removeAll()
                actions.forEach { $0() }
                self.refresh()
                self.prune()
                self.pump()
            }
            return
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: indexURL.path) {
                index = try JSONDecoder().decode(Index.self, from: Data(contentsOf: indexURL))
                guard index.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
            }
            jobs = Self.recoveredJobs(index.jobs)
            backfillOwnerEntries()
        } catch {
            // A corrupt/newer index must not authorize deletion or overwrite.
            writable = false
            PlaybackDebugLog.shared.record("download index unavailable: \(error)")
        }
        if writable { reconcileRecoveredJobs() }
        if legacyDirectory != nil { migrateLegacy() }
        refreshDownloadedEntryKeys()
    }

    func waitUntilReady() async { await restoreTask?.value }
    private func afterRestore(_ action: @escaping @MainActor () -> Void) -> Bool {
        guard restoring else { return false }
        restoreActions.append(action)
        return true
    }

    nonisolated private static func recoveredJobs(_ jobs: [Job]) -> [Job] {
        jobs.map { job in
            var job = job
            if job.status == .running {
                // A process death is not a failed attempt and must not leave a
                // stale backoff or network marker suppressing the recovered run.
                job.status = .queued
                job.retryAt = nil
                job.requiresNetwork = nil
            }
            return job
        }
    }

    @discardableResult private func reconcileRecoveredJobs() -> Bool {
        var changed = false
        for i in jobs.indices where jobs[i].status == .queued {
            guard let assetID = index.bindings[jobs[i].id],
                  let asset = index.assets[assetID], valid(asset) else { continue }
            jobs[i].status = .done
            jobs[i].message = nil; jobs[i].cancelled = false
            jobs[i].retryAt = nil; jobs[i].requiresNetwork = nil
            changed = true
        }
        if changed { refreshDownloadedEntryKeys(); persist() }
        return changed
    }

    nonisolated private static func sidecarURL(for path: String) -> URL {
        URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("lrc")
    }

    nonisolated private static func readIndex(directory: URL, legacyFolder: URL) -> Result<Index, Error> {
        do {
            try FileManager.default.createDirectory(at: directory.appendingPathComponent("audio"), withIntermediateDirectories: true)
            DiskCache.allowLockedPlayback(directory)
            DiskCache.allowLockedPlayback(directory.appendingPathComponent("audio"))
            let url = directory.appendingPathComponent("index.json")
            var index = FileManager.default.fileExists(atPath: url.path)
                ? try JSONDecoder().decode(Index.self, from: Data(contentsOf: url)) : Index()
            guard index.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
            var rebased = false
            for (id, asset) in index.assets where asset.managed {
                let current = directory.appendingPathComponent("audio").appendingPathComponent(URL(fileURLWithPath: asset.path).lastPathComponent)
                if asset.path != current.path, FileManager.default.fileExists(atPath: current.path), hashFile(current.path) == asset.sha256 {
                    let previousSidecar = Self.sidecarURL(for: asset.path)
                    let currentSidecar = Self.sidecarURL(for: current.path)
                    if FileManager.default.fileExists(atPath: previousSidecar.path),
                       !FileManager.default.fileExists(atPath: currentSidecar.path) {
                        try? FileManager.default.copyItem(at: previousSidecar, to: currentSidecar)
                    }
                    var moved = asset; moved.path = current.path; index.assets[id] = moved; rebased = true
                }
            }
            if rebased { try JSONEncoder().encode(index).write(to: url, options: .atomic) }
            for asset in index.assets.values { DiskCache.allowLockedPlayback(URL(fileURLWithPath: asset.path)) }
            if !index.migrated {
                let files = (try? FileManager.default.contentsOfDirectory(at: legacyFolder, includingPropertiesForKeys: nil)) ?? []
                for file in files where ["m4a", "mp3", "flac", "mp4", "aac", "opus", "ogg", "wav"].contains(file.pathExtension.lowercased()) {
                    guard let hash = hashFile(file.path) else { continue }
                    let metadata = readTrackMetadata(path: file.path)
                    let id = "legacy:" + digest(file.path)
                    let entry = QueueEntry(id: id, title: metadata?.title.downloadNonEmpty ?? file.deletingPathExtension().lastPathComponent,
                        artist: metadata?.artist.downloadNonEmpty ?? "Unknown artist", source: file.path,
                        albumName: metadata?.album, artworkData: nil, isLocal: true)
                    let bytes = ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.int64Value ?? 0
                    index.assets[id] = Asset(id: id, path: file.path, provider: "legacy", recordingIdentity: id,
                        codec: file.pathExtension, kbps: 0, lossless: false, youtubeVideoId: nil, bytes: bytes,
                        sha256: hash, entry: entry, managed: false)
                    index.bindings[id] = id
                    index.owners[id] = Owner(id: id, browseId: nil, accountId: "", title: entry.title, requests: [id])
                }
                index.migrated = true
                try JSONEncoder().encode(index).write(to: url, options: .atomic)
            }
            return .success(index)
        } catch { return .failure(error) }
    }

    nonisolated static func digest(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
    nonisolated static func hashFile(_ path: String) -> String? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        var hash = SHA256()
        do {
            while true {
                let data = try file.read(upToCount: 65536) ?? Data()
                if data.isEmpty { break }; hash.update(data: data)
            }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        } catch { return nil }
    }
    /// Index writes, off the main thread and one at a time.
    private static let indexWriter = DispatchQueue(label: "app.bitchord.downloads.index", qos: .utility)
    private var indexWritePending = false
    /// How long changes are gathered into one index write. A playlist
    /// download changes the index several times per song; encoding and
    /// writing the whole index (every asset and job) on the main thread each
    /// time made scrolling stutter while downloads ran.
    nonisolated(unsafe) static var indexWriteDelay: Duration = .milliseconds(300)

    private func persist() {
        historyOriginsByPath = nil
        canonicalAssetPaths = nil
        guard writable else { return }
        index.jobs = jobs
        refreshActivities()
        if Self.indexWriteDelay == .zero {
            indexWritePending = true
            flushIndex(wait: true)
            return
        }
        guard !indexWritePending else { return }
        indexWritePending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.indexWriteDelay)
            self?.flushIndex()
        }
    }

    /// Writes the pending index now; `wait` blocks until it is on disk (app
    /// exit, and a new store over the same folder).
    func flushIndex(wait: Bool = false) {
        guard indexWritePending else { return }
        indexWritePending = false
        guard writable else { return }
        let snapshot = index
        let url = indexURL
        let write = {
            do { try JSONEncoder().encode(snapshot).write(to: url, options: .atomic) }
            catch {
                Task { @MainActor [weak self] in
                    self?.writable = false
                    PlaybackDebugLog.shared.record("download index save failed: \(error)")
                }
            }
        }
        if wait { Self.indexWriter.sync(execute: write) } else { Self.indexWriter.async(execute: write) }
    }
    private func canonicalPath(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
    private func requestId(_ entry: QueueEntry, quality: String) -> String { Self.digest(entry.source + "|" + entry.id + "|" + quality) }
    func isDownloaded(_ entry: QueueEntry) -> Bool {
        downloadedEntryKeys.contains(entryKey(entry))
    }
    private func entryKey(_ entry: QueueEntry) -> String { canonicalPath(entry.source) + "|" + entry.id }
    func activity(for entry: QueueEntry) -> DownloadActivity? { activities[entryKey(entry)] }
    func activity(for job: Job) -> DownloadActivity? { activity(for: job.entry) }
    private func refreshActivities() {
        let retained = Set(jobs.map { entryKey($0.entry) })
        let wifiOnly = PlatformSettings.shared.getBoolean(key: "wifi_only_downloads", default: true)
        for key in Array(activities.keys) where !retained.contains(key) { activities[key] = nil }
        for job in jobs {
            let key = entryKey(job.entry)
            let activity = activities[key] ?? DownloadActivity()
            if activities[key] == nil { activities[key] = activity }
            // Set only what changed: an @Observable setter notifies even for
            // the same value, and this runs for every job on every save, so
            // each row showing a download redrew on every index change.
            if activity.detail != job.message { activity.detail = job.message }
            var phase = activity.phase
            switch job.status {
            case .queued:
                phase = !NetworkQuality.shared.connected ? .waitingForNetwork
                    : (NetworkQuality.shared.metered && wifiOnly ? .waitingForWiFi : .queued)
            case .running:
                if !NetworkQuality.shared.connected { phase = .waitingForNetwork }
                else if phase != .transferring && phase != .verifying { phase = .resolving }
            case .done: phase = .saved
            case .failed: phase = job.cancelled ? .cancelled : .failed
            }
            if activity.phase != phase { activity.phase = phase }
        }
    }
    /// A presence snapshot for rows; menus still validate the rendition with asset(for:).
    /// Keep request aliases on the asset because several songs can share one recording.
    private func refreshDownloadedEntryKeys() {
        for job in jobs {
            if let assetId = index.bindings[job.id], var asset = index.assets[assetId] {
                var keys = asset.entryKeys ?? []
                keys.insert(entryKey(job.entry))
                asset.entryKeys = keys
                index.assets[assetId] = asset
            }
        }
        var keys: Set<String> = []
        for asset in index.assets.values where FileManager.default.fileExists(atPath: asset.path) {
            keys.insert(entryKey(asset.entry))
            keys.formUnion(asset.entryKeys ?? [])
        }
        if keys != downloadedEntryKeys { downloadedEntryKeys = keys }
    }
    private func sizeMatches(_ asset: Asset) -> Bool {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: asset.path))?[.size] as? NSNumber
        return bytes?.int64Value == asset.bytes
    }
    private func valid(_ asset: Asset) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: asset.path),
              let bytes = attributes[.size] as? NSNumber,
              bytes.int64Value == asset.bytes else { return false }
        let modified = (attributes[.modificationDate] as? Date) ?? .distantPast
        if verified[asset.id] == modified { return true }
        guard Self.hashFile(asset.path) == asset.sha256 else { return false }
        verified[asset.id] = modified; return true
    }
    /// `valid`, with a first-time hash of the file off the main thread.
    private func validOffMain(_ asset: Asset) async -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: asset.path),
              let bytes = attributes[.size] as? NSNumber,
              bytes.int64Value == asset.bytes else { return false }
        let modified = (attributes[.modificationDate] as? Date) ?? .distantPast
        if verified[asset.id] == modified { return true }
        let path = asset.path
        let hash = await Task.detached(priority: .utility) { Self.hashFile(path) }.value
        guard hash == asset.sha256 else { return false }
        verified[asset.id] = modified; return true
    }
    private func migrateLegacy() {
        guard writable, !index.migrated else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: legacyFolder, includingPropertiesForKeys: nil)) ?? []
        for file in files where ["m4a", "mp3", "flac", "mp4", "aac", "opus", "ogg", "wav"].contains(file.pathExtension.lowercased()) {
            guard let hash = Self.hashFile(file.path) else { continue }
            let metadata = readTrackMetadata(path: file.path)
            let id = "legacy:" + Self.digest(file.path)
            let entry = QueueEntry(id: id, title: metadata?.title.downloadNonEmpty ?? file.deletingPathExtension().lastPathComponent,
                                   artist: metadata?.artist.downloadNonEmpty ?? "Unknown artist", source: file.path,
                                   albumName: metadata?.album, artworkData: nil, isLocal: true)
            let bytes = ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber)?.int64Value ?? 0
            index.assets[id] = Asset(id: id, path: file.path, provider: "legacy", recordingIdentity: id, codec: file.pathExtension,
                                     kbps: 0, lossless: false, youtubeVideoId: nil, bytes: bytes, sha256: hash, entry: entry, managed: false)
            index.bindings[id] = id
            index.owners[id] = Owner(id: id, browseId: nil, accountId: "", title: entry.title, requests: [id])
        }
        index.migrated = true; refreshDownloadedEntryKeys(); persist()
    }
    func refresh() {
        guard !restoring else { return }
        refreshDownloadedEntryKeys()
        let assets = Array(index.assets.values)
        // Repair older downloads from local image bytes first. Failed requests
        // never block audio publication, and subsequent playback can retry online.
        for asset in assets where asset.managed && artworkBackfills[asset.id] == nil && !FileManager.default.fileExists(atPath: OfflineArtworkStore.coverURL(audioPath: asset.path).path) {
            artworkBackfills[asset.id] = Task(priority: .utility) { [weak self] in
                await OfflineArtwork.preserve(asset.entry, audioPath: asset.path, allowNetwork: false)
                self?.artworkBackfills[asset.id] = nil
                if FileManager.default.fileExists(atPath: OfflineArtworkStore.coverURL(audioPath: asset.path).path) { self?.refresh() }
            }
        }
        let id = UUID(); refreshID = id
        refreshTask?.cancel()
        let bindings = index.bindings
        let work = Task.detached(priority: .utility) {
            var scanned: [DownloadedTrack] = []
            var assetSizes: [String: Int64] = [:]
            for asset in assets {
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: asset.path),
                      let bytes = attributes[.size] as? NSNumber else { continue }
                assetSizes[asset.id] = bytes.int64Value
                scanned.append(DownloadedTrack(path: asset.path, title: asset.entry.title, artist: asset.entry.artist,
                    album: asset.entry.albumName ?? "", artwork: nil, artworkURL: LocalArtwork.reference(path: asset.path)))
            }
            var requestSizes: [String: Int64] = [:]
            for (requestID, assetID) in bindings {
                if let bytes = assetSizes[assetID] { requestSizes[requestID] = bytes }
            }
            let totalBytes = assetSizes.values.reduce(Int64(0), +)
            return (scanned.sorted { $0.title < $1.title }, requestSizes, totalBytes)
        }
        refreshTask = Task {
            let (scanned, requestSizes, totalBytes) = await work.value
            guard refreshID == id, !Task.isCancelled else { return }
            items = scanned
            storedBytesByRequest = requestSizes
            downloadedBytes = totalBytes
            onChange?()
        }
    }
    func waitForRefresh() async { await refreshTask?.value }
    /// - Parameter verifyContents: hash the file (once per launch and file
    ///   change) as well as checking its size. Off for collection syncs,
    ///   which only ask "is it there already": hashing every song of a
    ///   playlist on the main thread each time it was opened froze the app.
    func asset(for entry: QueueEntry, quality: String? = nil, onlyOriginal: Bool = false, verifyContents: Bool = true) -> Asset? {
        // Song menus call this for every visible row: hash and resolve once per call, not per asset.
        let bound = Set(["STANDARD", "HIGH", "LOSSLESS"].compactMap { index.bindings[requestId(entry, quality: $0)] })
        let source = entry.source.hasPrefix("/") ? canonicalPath(entry.source) : nil
        if source != nil, canonicalAssetPaths == nil {
            canonicalAssetPaths = Dictionary(index.assets.values.map { ($0.id, canonicalPath($0.path)) }, uniquingKeysWith: { a, _ in a })
        }
        let candidates = index.assets.values.filter { asset in
            (!onlyOriginal || asset.youtubeVideoId == entry.videoId) && (
                (asset.entry.source == entry.source && asset.entry.id == entry.id) || bound.contains(asset.id) ||
                (source != nil && (canonicalAssetPaths?[asset.id] ?? canonicalPath(asset.path)) == source)
            )
        }
        return candidates.sorted { ($0.lossless ? Int.max : $0.kbps) > ($1.lossless ? Int.max : $1.kbps) }.first {
            (quality != "LOSSLESS" || $0.lossless) && (quality != "HIGH" || $0.lossless || $0.kbps >= 128)
                && (verifyContents ? valid($0) : sizeMatches($0))
        }
    }
    func provenance(for path: String) -> String? { index.assets.values.first { canonicalPath($0.path) == canonicalPath(path) }?.youtubeVideoId }
    /// Older downloads retain their files, but automatic substitutions must
    /// establish audio identity before being reused for a YouTube selection.
    func playbackAsset(for entry: QueueEntry, onlyOriginal: Bool = false) async -> Asset? {
        guard var asset = asset(for: entry, onlyOriginal: onlyOriginal) else { return nil }
        if entry.source.hasPrefix("yt:"), asset.youtubeVideoId != entry.videoId, asset.recordingVerified != true {
            do { try await backend.verify(path: asset.path, entry: entry, provider: asset.provider) }
            catch { return nil }
            guard !Task.isCancelled, index.assets[asset.id]?.sha256 == asset.sha256 else { return nil }
            asset.recordingVerified = true; index.assets[asset.id] = asset; persist()
        }
        return asset
    }
    /// History belongs to the selected YouTube song, even when its saved audio
    /// came from a lossless substitute. Region analysis still uses `provenance`.
    func selectedYouTubeVideoId(for path: String) -> String? {
        if historyOriginsByPath == nil {
            var origins: [String: String] = [:]
            for asset in index.assets.values {
                let id = asset.entry.source.hasPrefix("yt:") ? asset.entry.videoId : asset.youtubeVideoId
                if let id { origins[asset.path] = id }
            }
            historyOriginsByPath = origins
        }
        return historyOriginsByPath?[path] ?? historyOriginsByPath?[canonicalPath(path)]
    }
    func retainPlayback(paths: Set<String>) { leasePaths = Set(paths.map(canonicalPath)); prune() }
    func progress(_ owner: Owner) -> String {
        let done = owner.requests.filter { id in index.bindings[id].flatMap { index.assets[$0] }.map(sizeMatches) ?? false }.count
        let failed = jobs.filter { owner.requests.contains($0.id) && $0.status == .failed }.count
        return String(localized: "\(done) of \(owner.requests.count) saved") + (failed > 0 ? " · " + String(localized: "\(failed) failed") : "")
    }
    func storedBytes(for requestId: String) -> Int64? {
        storedBytesByRequest[requestId]
    }
    @discardableResult func download(_ entry: QueueEntry) -> RequestResult {
        if afterRestore({ _ = self.download(entry) }) { return .started }
        guard writable else { return .ignoredLocalTrack }
        guard !entry.isLocal else { return .ignoredLocalTrack }
        let quality = PlatformSettings.shared.getString(key: "download_quality", default: "LOSSLESS")
        let id = requestId(entry, quality: quality)
        index.owners["single:" + id] = Owner(id: "single:" + id, browseId: nil, accountId: "", title: entry.title, requests: [id])
        let result = enqueue(entry, quality: quality)
        persist(); pump(); return result
    }
    private func enqueue(_ entry: QueueEntry, quality: String, fromSync: Bool = false) -> RequestResult {
        let id = requestId(entry, quality: quality)
        if var existing = asset(for: entry, quality: quality, verifyContents: !fromSync) {
            index.bindings[id] = existing.id
            var keys = existing.entryKeys ?? []
            keys.insert(entryKey(entry))
            existing.entryKeys = keys; index.assets[existing.id] = existing
            // A sync refreshes the row index once, after all its songs.
            if !fromSync { refreshDownloadedEntryKeys() }
            return .alreadyExists
        }
        if jobs.contains(where: { $0.id == id && ($0.status == .queued || $0.status == .running) }) { return .alreadyExists }
        jobs.removeAll { $0.id == id }
        jobs.append(Job(id: id, runID: UUID().uuidString, title: entry.title, status: .queued, entry: entry, quality: quality))
        return .started
    }
    func hasCollection(_ browseId: String) -> Bool { index.owners[collectionId(browseId)] != nil }

    /// The saved entries of a downloaded collection, in the order the download
    /// recorded them. The offline stand-in for a page whose network copy has
    /// not arrived (upstream's `downloadedCopyOf`).
    func savedEntries(for browseId: String) -> [QueueEntry] {
        guard let owner = index.owners[collectionId(browseId)] else { return [] }
        return songs(in: owner).filter(\.saved).map(\.entry)
    }

    /// Every song of a saved playlist, in its order, repeats included.
    func songs(in owner: Owner) -> [PlaylistSong] {
        let current = index.owners[owner.id] ?? owner
        var rows: [PlaylistSong] = []
        for (position, request) in current.requests.enumerated() {
            let asset = index.bindings[request].flatMap { index.assets[$0] }
            guard let entry = current.entries?[request] ?? jobs.first(where: { $0.id == request })?.entry ?? asset?.entry else { continue }
            rows.append(PlaylistSong(id: position, requestId: request, entry: entry, saved: asset != nil))
        }
        return rows
    }

    /// Songs for the Songs tab: downloaded one by one, or in no saved playlist.
    var singleItems: [DownloadedTrack] {
        var single: Set<String> = [], listed: Set<String> = []
        for owner in index.owners.values {
            let paths = owner.requests.compactMap { index.bindings[$0].flatMap { index.assets[$0]?.path } }
            if owner.browseId == nil { single.formUnion(paths) }
            else if owner.accountId == accountId { listed.formUnion(paths) }
        }
        return items.filter { single.contains($0.path) || !listed.contains($0.path) }
    }

    private var coversDirectory: URL { directory.appendingPathComponent("covers", isDirectory: true) }
    private func coverURL(_ ownerId: String) -> URL { coversDirectory.appendingPathComponent(ownerId) }
    @ObservationIgnored private var coverCache: [String: Data] = [:]
    /// The playlist's own cover as saved on this device.
    func coverData(_ owner: Owner) -> Data? {
        if let data = coverCache[owner.id] { return data }
        let data = try? Data(contentsOf: coverURL(owner.id))
        coverCache[owner.id] = data
        return data
    }
    /// The first saved song's own artwork, for a playlist with no cover.
    func coverFallback(_ owner: Owner) -> String? {
        owner.requests.lazy.compactMap { self.index.bindings[$0].flatMap { self.index.assets[$0]?.path } }
            .first.map { LocalArtwork.reference(path: $0) }
    }
    /// Covers waiting for Wi-Fi, by owner. Retried on the next network change.
    @ObservationIgnored private var coversAwaitingWiFi: [String: (url: String, title: String)] = [:]
    /// Whether a download may fetch data now: the queue's rule, so downloads
    /// and covers never use mobile data while Wi-Fi only is on.
    private var mayFetchDownloads: Bool {
        NetworkQuality.shared.connected
            && !(NetworkQuality.shared.metered && PlatformSettings.shared.getBoolean(key: "wifi_only_downloads", default: true))
    }
    private func saveCover(ownerId: String, url: String, title: String) async {
        var entry = QueueEntry(id: ownerId, title: title, artist: "", source: "", isLocal: false)
        entry.thumbnailUrl = url
        let allowed = mayFetchDownloads
        // Off Wi-Fi only a copy already on the device is used; nothing is fetched.
        let fetched = allowed ? await backend.artwork(for: entry)
            : await OfflineArtwork.data(for: entry, allowNetwork: false)
        guard index.owners[ownerId] != nil else { return }
        guard let data = fetched else {
            if !allowed { coversAwaitingWiFi[ownerId] = (url, title) }
            return
        }
        coversAwaitingWiFi[ownerId] = nil
        try? FileManager.default.createDirectory(at: coversDirectory, withIntermediateDirectories: true)
        try? (OfflineArtworkStore.normalized(data) ?? data).write(to: coverURL(ownerId), options: .atomic)
        coverCache[ownerId] = nil
        // Republish so views showing this playlist pick the cover up.
        index.owners[ownerId]?.thumbnailUrl = url
    }
    private func removeCover(_ ownerId: String) {
        coverCache[ownerId] = nil
        coversAwaitingWiFi[ownerId] = nil
        try? FileManager.default.removeItem(at: coverURL(ownerId))
    }

    /// Indexes written before playlists kept their own rows: take them from the
    /// jobs and assets already there. Nothing is downloaded again.
    private func backfillOwnerEntries() {
        let jobEntries = Dictionary(jobs.map { ($0.id, $0.entry) }, uniquingKeysWith: { a, _ in a })
        for (key, owner) in index.owners where owner.browseId != nil {
            var entries = owner.entries ?? [:]
            for request in owner.requests where entries[request] == nil {
                if var entry = jobEntries[request] ?? index.bindings[request].flatMap({ index.assets[$0]?.entry }) {
                    entry.artworkData = nil
                    entries[request] = entry
                }
            }
            if entries != (owner.entries ?? [:]) { index.owners[key]?.entries = entries }
        }
    }

    /// The title the download recorded, for the offline page's header.
    func savedTitle(for browseId: String) -> String? {
        index.owners[collectionId(browseId)]?.title
    }
    private func collectionId(_ browseId: String) -> String { Self.digest(accountId + "|" + browseId) }
    /// When each collection was last synced from opening its page.
    private var lastPageSync: [String: Date] = [:]

    /// Opening a downloaded collection's page checks it for added songs —
    /// at most every ten minutes, not on every visit (each one re-read every
    /// page of the playlist).
    func syncIfOwned(browseId: String) async {
        await waitUntilReady()
        guard !browseId.hasPrefix(Self.localPrefix), hasCollection(browseId), NetworkQuality.shared.connected else { return }
        if let last = lastPageSync[browseId], Date().timeIntervalSince(last) < 600 { return }
        _ = await downloadCollection(browseId: browseId, onlyIfOwned: true)
    }
    /// Brings every saved playlist up to date (added, removed, reordered).
    func syncCollections() async {
        await waitUntilReady()
        for browseId in collections.compactMap(\.browseId) {
            guard !Task.isCancelled else { return }
            await syncIfOwned(browseId: browseId)
        }
    }
    @discardableResult func downloadCollection(browseId: String, onlyIfOwned: Bool = false) async -> RequestResult {
        let generation = PageSession.generation()
        await waitUntilReady()
        guard generation == PageSession.generation(), !Task.isCancelled else { return .ignoredLocalTrack }
        let ownerId = collectionId(browseId), scope = accountId
        guard writable, syncs.insert(ownerId).inserted else { return .alreadyExists }
        defer { syncs.remove(ownerId) }
        do {
            var page = try await InnertubeDetail.shared.browse(browseId: browseId, force: true)
            var seen: Set<String> = []
            while let token = page.continuation, !token.isEmpty {
                guard generation == PageSession.generation(), !Task.isCancelled else { return .ignoredLocalTrack }
                guard seen.insert(token).inserted else { throw CocoaError(.fileReadCorruptFile) }
                let extra = try await InnertubeDetail.shared.more(token: token)
                page.songs += extra.songs; page.continuation = extra.continuation
            }
            guard accountId == scope, generation == PageSession.generation() else { return .ignoredLocalTrack }
            // Deleted while the pages were loading: do not bring it back.
            if onlyIfOwned, index.owners[ownerId] == nil { return .ignoredLocalTrack }
            // An answer with no songs (signed out, changed page) must not
            // delete every saved file of a playlist that had some.
            if page.songs.isEmpty, index.owners[ownerId]?.requests.isEmpty == false {
                throw CocoaError(.fileReadCorruptFile)
            }
            lastPageSync[browseId] = Date()
            saveCollection(ownerId: ownerId, browseId: browseId, accountId: scope, title: page.title,
                           entries: page.songs.map { $0.asEntry(fallbackArt: page.thumbnailUrl) })
            if let cover = page.thumbnailUrl, index.owners[ownerId]?.thumbnailUrl != cover
                || !FileManager.default.fileExists(atPath: coverURL(ownerId).path) {
                await saveCover(ownerId: ownerId, url: cover, title: page.title)
            }
            return .started
        } catch { PlaybackDebugLog.shared.record("collection refresh failed; previous membership retained: \(error)"); return .ignoredLocalTrack }
    }

    /// Saves a list that only this device knows (an imported playlist) as an
    /// offline playlist, or brings an already saved one up to date.
    @discardableResult func downloadPlaylist(id: String, title: String, entries: [QueueEntry], onlyIfOwned: Bool = false) -> RequestResult {
        if afterRestore({ _ = self.downloadPlaylist(id: id, title: title, entries: entries, onlyIfOwned: onlyIfOwned) }) { return .started }
        let browseId = Self.localPrefix + id, scope = accountId
        // An import belongs to the device; keep the account it was saved under.
        let existing = index.owners.first { $0.value.browseId == browseId }
        if onlyIfOwned && existing == nil { return .ignoredLocalTrack }
        guard writable, !entries.isEmpty || existing != nil else { return .ignoredLocalTrack }
        saveCollection(ownerId: existing?.key ?? collectionId(browseId), browseId: browseId,
                       accountId: scope, title: title, entries: entries.filter { !$0.isLocal })
        return .started
    }

    private func saveCollection(ownerId: String, browseId: String, accountId: String, title: String, entries: [QueueEntry]) {
        let quality = PlatformSettings.shared.getString(key: "download_quality", default: "LOSSLESS")
        let previous = index.owners[ownerId]
        // A song already in the playlist keeps its request, and with it its
        // file, whatever the quality setting says now: an update only fetches
        // what was added.
        var kept: [String: String] = [:]
        for request in previous?.requests ?? [] {
            guard let asset = index.bindings[request].flatMap({ index.assets[$0] }), sizeMatches(asset),
                  let entry = previous?.entries?[request] else { continue }
            kept[entryKey(entry)] = request
        }
        var requests: [String] = [], rows: [String: QueueEntry] = [:]
        for var entry in entries {
            entry.artworkData = nil
            let id: String
            if let old = kept[entryKey(entry)] {
                id = old
            } else {
                id = requestId(entry, quality: quality)
                _ = enqueue(entry, quality: quality, fromSync: true)
            }
            requests.append(id); rows[id] = entry
        }
        refreshDownloadedEntryKeys()
        index.owners[ownerId] = Owner(id: ownerId, browseId: browseId, accountId: accountId, title: title,
                                      requests: requests, thumbnailUrl: previous?.thumbnailUrl, entries: rows)
        persist(); prune(); pump()
    }
    func removeOwner(_ id: String) { if afterRestore({ self.removeOwner(id) }) { return }; index.owners.removeValue(forKey: id); removeCover(id); persist(); prune(); refresh() }
    func retryOwner(_ owner: Owner) { for id in owner.requests { _ = retry(id) } }
    @discardableResult func retryAllFailed() -> RetryAllResult {
        let ids = jobs.filter { $0.status == .failed }.map(\.id)
        let disposition = DownloadRetryPolicy.disposition(
            failedCount: ids.count,
            connected: NetworkQuality.shared.connected,
            metered: NetworkQuality.shared.metered,
            wifiOnly: PlatformSettings.shared.getBoolean(key: "wifi_only_downloads", default: true)
        )
        guard !ids.isEmpty else { return .noFailedJobs }
        for id in ids { _ = retry(id) }
        switch disposition {
        case .started: return .started(ids.count)
        case .waitingForWiFi: return .waitingForWiFi(ids.count)
        case .waitingForNetwork: return .waitingForNetwork(ids.count)
        case .noFailedJobs: return .noFailedJobs
        }
    }
    @discardableResult func retry(_ id: String) -> RequestResult {
        if afterRestore({ _ = self.retry(id) }) { return .started }
        guard let i = jobs.firstIndex(where: { $0.id == id && $0.status == .failed }) else { return .alreadyExists }
        jobs[i].status = .queued; jobs[i].attempts = 0; jobs[i].retryAt = nil; jobs[i].cancelled = false
        jobs[i].message = nil; jobs[i].requiresNetwork = nil
        persist(); pump()
        if NetworkQuality.shared.metered && PlatformSettings.shared.getBoolean(key: "wifi_only_downloads", default: true) {
            return .blockedByWifiOnly
        }
        return .started
    }
    func cancel(_ id: String, restartWorker: Bool = true) {
        if afterRestore({ self.cancel(id, restartWorker: restartWorker) }) { return }
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        guard jobs[i].status == .queued || jobs[i].status == .running else { return }
        let runID = jobs[i].runID
        // Publish the terminal state before cancelling the backend. A callback
        // from the old worker then fails the runID/status guards below.
        jobs[i].runID = UUID().uuidString; jobs[i].status = .failed; jobs[i].cancelled = true; jobs[i].message = String(localized: "Cancelled")
        jobs[i].resolved = nil; jobs[i].requiresNetwork = nil; jobs[i].retryAt = nil
        tasks.removeValue(forKey: id)?.cancel()
        taskVersions[id] = nil
        backend.cancel(id: runID)
        persist(); if restartWorker { pump() }
    }
    func cancelAll() {
        if afterRestore({ self.cancelAll() }) { return }
        for id in jobs.filter({ $0.status == .queued || $0.status == .running }).map(\.id) {
            cancel(id, restartWorker: false)
        }
        pump()
    }
    func clearFinishedJobs() { if afterRestore({ self.clearFinishedJobs() }) { return }; jobs.removeAll { $0.status == .done || $0.status == .failed }; persist() }
    func delete(_ path: String) {
        if afterRestore({ self.delete(path) }) { return }
        guard let asset = index.assets.values.first(where: { canonicalPath($0.path) == canonicalPath(path) }) else { return }
        let requests = Set(index.bindings.filter { $0.value == asset.id }.map(\.key))
        for key in Array(index.owners.keys) { index.owners[key]?.requests.removeAll { requests.contains($0) } }
        // Explicit deletion may remove a legacy/exported item, but not a file in use.
        if index.pendingDeletes == nil { index.pendingDeletes = [] }; index.pendingDeletes?.insert(asset.id)
        persist(); prune(); refresh()
    }
    func clearDownloads() { if afterRestore({ self.clearDownloads() }) { return }; cancelAll(); index.owners = [:]; coverCache = [:]; try? FileManager.default.removeItem(at: coversDirectory); persist(); prune(); refresh() }
    // Keep retry polling only while jobs or playback-held deletions need it.
    private var deferredPrune = false
    private func updateWorkerTimer() {
        // Network and settings changes, transfer completions and enqueue all
        // call pump directly. Offline queues need no polling.
        let retry = jobs.contains { $0.status == .queued && $0.retryAt != nil }
        guard workersEnabled, writable, deferredPrune || (retry && NetworkQuality.shared.connected) else {
            timer?.invalidate(); timer = nil
            return
        }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.pump()
                if self.deferredPrune { self.prune() }
            }
        }
        timer?.tolerance = 0.5
    }
    private func prune() {
        guard writable else { return }
        let requests = Set(index.owners.values.flatMap(\.requests))
        let previousJobs = jobs.count, previousBindings = index.bindings.count
        for job in jobs where !requests.contains(job.id) && job.status == .running { cancel(job.id, restartWorker: false) }
        jobs.removeAll { !requests.contains($0.id) }
        index.bindings = index.bindings.filter { requests.contains($0.key) }
        let assets = Set(index.bindings.values)
        var removedAsset = false
        for asset in Array(index.assets.values) where !assets.contains(asset.id) && !leasePaths.contains(canonicalPath(asset.path)) && !sourceHasPlaybackReaders(source: asset.path) {
            if asset.managed || index.pendingDeletes?.contains(asset.id) == true {
                do {
                    if FileManager.default.fileExists(atPath: asset.path) { try FileManager.default.removeItem(atPath: asset.path) }
                    OfflineArtworkStore.remove(audioPath: asset.path)
                    artworkBackfills.removeValue(forKey: asset.id)?.cancel()
                } catch { PlaybackDebugLog.shared.record("private download deletion deferred: \(error)"); continue }
                let sidecar = Self.sidecarURL(for: asset.path)
                let sharedSidecar = index.assets.values.contains {
                    $0.id != asset.id && Self.sidecarURL(for: $0.path) == sidecar
                }
                if !sharedSidecar { try? FileManager.default.removeItem(at: sidecar) }
            }
            index.assets.removeValue(forKey: asset.id)
            removedAsset = true
            index.pendingDeletes?.remove(asset.id)
        }
        deferredPrune = index.assets.keys.contains { !assets.contains($0) }
        updateWorkerTimer()
        if removedAsset { refreshDownloadedEntryKeys() }
        if removedAsset || jobs.count != previousJobs || index.bindings.count != previousBindings { persist() }
    }
    func networkPolicyChanged() {
        pump()
        // Covers that waited for Wi-Fi are fetched now that the network allows it.
        guard mayFetchDownloads, !coversAwaitingWiFi.isEmpty else { return }
        let waiting = coversAwaitingWiFi
        coversAwaitingWiFi = [:]
        for (ownerId, cover) in waiting {
            Task { await saveCover(ownerId: ownerId, url: cover.url, title: cover.title) }
        }
    }
    private func pump() {
        defer { updateWorkerTimer() }
        guard writable, workersEnabled else { return }
        guard jobs.contains(where: { $0.status == .queued || $0.status == .running }) else { return }
        let networkAllowed = mayFetchDownloads
        if NetworkQuality.shared.connected && !networkAllowed {
            var changed = false
            for i in jobs.indices where jobs[i].status == .running {
                let id = jobs[i].id, runID = jobs[i].runID
                // Keep the transfer identity so URLSession resume data can be
                // adopted, but make the queued state visible before pause callbacks.
                jobs[i].status = .queued; jobs[i].attempts = max(0, jobs[i].attempts - 1); jobs[i].retryAt = nil
                tasks.removeValue(forKey: id)?.cancel()
                taskVersions[id] = nil
                backend.pause(id: runID)
                changed = true
            }
            if changed { persist() }
        }
        refreshActivities()
        for id in jobs.filter({ $0.status == .queued && !$0.cancelled && ($0.retryAt ?? .distantPast) <= Date() }).map(\.id) {
            guard tasks.count < 2, let i = jobs.firstIndex(where: { $0.id == id }) else { break }
            guard networkAllowed || (jobs[i].requiresNetwork != true && backend.hasCompletedTransfer(id: jobs[i].runID)) else { continue }
            jobs[i].status = .running; jobs[i].attempts += 1
            jobs[i].requiresNetwork = nil
            let job = jobs[i]; persist()
            let version = UUID(); taskVersions[id] = version
            tasks[id] = Task { [weak self] in
                guard let self else { return }
                do { try await self.transfer(job, version: version) }
                catch {
                    if let i = self.jobs.firstIndex(where: { $0.id == id && $0.runID == job.runID && $0.status == .running }) {
                        if Task.isCancelled {
                            // Explicit cancellation and policy pauses change the
                            // runID/status before cancelling, so this is an
                            // interrupted worker that still needs recovery.
                            self.jobs[i].status = .queued
                            self.jobs[i].attempts = max(0, self.jobs[i].attempts - 1)
                            self.jobs[i].retryAt = nil
                            self.jobs[i].requiresNetwork = NetworkQuality.shared.connected ? nil : true
                        } else {
                            let failure = error as NSError
                            if NetworkQuality.shared.connected, job.entry.source.hasPrefix("yt:"), self.jobs[i].resolved?.provider.hasPrefix("source:") == true,
                               (failure.domain == "Download" || (failure.domain == NSURLErrorDomain && failure.code == URLError.cannotDecodeContentData.rawValue)) {
                                self.jobs[i].youtubeFallback = true
                            }
                            self.jobs[i].message = PlaybackDebugLog.sanitize(error.localizedDescription)
                            if !NetworkQuality.shared.connected {
                                self.jobs[i].requiresNetwork = true
                                self.jobs[i].status = .queued
                                self.jobs[i].attempts = max(0, self.jobs[i].attempts - 1)
                                self.jobs[i].retryAt = nil
                            } else {
                                self.jobs[i].status = self.jobs[i].attempts < 3 ? .queued : .failed
                                self.jobs[i].retryAt = Date().addingTimeInterval(pow(2, Double(self.jobs[i].attempts)) * 2)
                            }
                            PlaybackDebugLog.shared.record("download failed: \(error)", about: id)
                        }
                    }
                }
                guard self.taskVersions[id] == version else { return }
                self.tasks.removeValue(forKey: id); self.taskVersions[id] = nil
                // Success already committed the binding before backend.finish.
                if self.jobs.contains(where: { $0.id == id && $0.status != .done }) { self.persist() }
                self.refresh(); self.pump()
            }
        }
    }
    private func transfer(_ job: Job, version: UUID) async throws {
        let progress: DownloadProgressHandler = { [weak self] received, total in
            Task { @MainActor [weak self] in
                guard let self, self.taskVersions[job.id] == version,
                      self.jobs.contains(where: { $0.id == job.id && $0.runID == job.runID && $0.status == .running }) else { return }
                self.activity(for: job.entry)?.update(received: received, total: total)
            }
        }
        let restored = try await backend.restoreTransfer(id: job.runID, progress: progress)
        let payload: String?
        if restored != nil {
            // The bytes already exist; only recreate metadata if an older
            // index did not save it with the job.
            payload = job.resolved == nil ? try await backend.resolve(job.entry, quality: job.quality, youtubeFallback: job.youtubeFallback == true) : nil
        } else {
            // No completed file means a retry needs a fresh, unexpired URL.
            payload = try await backend.resolve(job.entry, quality: job.quality, youtubeFallback: job.youtubeFallback == true)
        }
        try Task.checkCancellation()
        var hit: ResolvedDownload
        if restored != nil, let saved = job.resolved {
            hit = saved
        } else if let payload {
            hit = try JSONDecoder().decode(ResolvedDownload.self, from: Data(payload.utf8))
        } else if let saved = job.resolved {
            hit = saved
        } else {
            throw DownloadError(String(localized: "Download resolved without rendition metadata"))
        }
        if hit.provider.hasPrefix("custom:") { hit.provider = "custom:" + Self.digest(hit.provider) }
        var cached: String?
        if restored == nil, hit.provider == "youtube" {
            cached = await StreamFileCache.shared.completedDownloadPath(videoId: hit.recordingIdentity ?? job.entry.id, requireLossless: hit.lossless == true,
                minimumKbps: max(hit.kbps ?? 0, job.quality == "HIGH" ? 128 : 0), maximumKbps: job.quality == "STANDARD" ? 128 : Int.max)
        }
        if let cached, let metadata = await StreamFileCache.shared.metadata(at: cached) {
            hit.codec = metadata.codec; hit.kbps = metadata.kbps
            hit.lossless = ["FLAC", "ALAC", "PCM", "WAV"].contains(metadata.codec.uppercased())
        }
        let identity = hit.recordingIdentity ?? job.id
        let codec = hit.codec ?? hit.mimeType ?? "unknown"
        let assetId = Self.digest(hit.provider + "|" + identity + "|" + codec + "|\(hit.kbps ?? 0)|\(hit.sampleRate ?? 0)|\(hit.bitDepth ?? 0)|\(hit.lossless ?? false)")
        while transferring.contains(assetId) { try await Task.sleep(for: .milliseconds(100)) }
        try Task.checkCancellation()
        if var existing = index.assets[assetId], await validOffMain(existing) {
            if existing.recordingVerified != true {
                try await backend.verify(path: existing.path, entry: job.entry, provider: hit.provider)
                try Task.checkCancellation()
                existing.recordingVerified = true; index.assets[assetId] = existing
            }
            guard finishJob(job, asset: existing) else { return }
            persist(); backend.finish(id: job.runID); return
        }
        let lyricLookup = beginLyricLookup(job: job, videoId: hit.youtubeVideoId ?? job.entry.videoId ?? job.entry.id)
        defer { lyricLookup.cancel() }
        transferring.insert(assetId); defer { transferring.remove(assetId) }
        if let i = jobs.firstIndex(where: { $0.id == job.id && $0.runID == job.runID }) {
            var metadata = hit; metadata.url = ""; metadata.headers = nil
            jobs[i].resolved = metadata; persist()
        }
        let path: String
        if let restored { path = restored }
        else if let cached {
            let temporary = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(URL(fileURLWithPath: cached).pathExtension)
            try await Task.detached(priority: .utility) {
                try FileManager.default.copyItem(atPath: cached, toPath: temporary.path)
            }.value
            path = temporary.path
        } else {
            path = try await backend.transfer(id: job.runID, url: hit.url, headers: hit.headers ?? [:], progress: progress)
        }
        var retainDownloadedFile = false
        defer {
            let current = jobs.first(where: { $0.id == job.id })
            let keepForRecovery = current?.runID == job.runID && current?.cancelled == false &&
                (retainDownloadedFile || (Task.isCancelled && backend.hasCompletedTransfer(id: job.runID)))
            if path != index.assets[assetId]?.path && !keepForRecovery { discardTemporary(path) }
        }
        try Task.checkCancellation()
        guard jobs.contains(where: { $0.id == job.id && $0.runID == job.runID && $0.status == .running }) else { return }
        activity(for: job.entry)?.phase = .verifying
        do { try await backend.verify(path: path, entry: job.entry, provider: hit.provider) }
        catch {
            if !NetworkQuality.shared.connected { retainDownloadedFile = backend.hasCompletedTransfer(id: job.runID) }
            throw error
        }
        try Task.checkCancellation()
        let artwork = await backend.artwork(for: job.entry)
        try Task.checkCancellation()
        guard jobs.contains(where: { $0.id == job.id && $0.runID == job.runID && $0.status == .running }) else { return }
        let ext = AudioDownloadContainer.fileExtension(at: path) ?? URL(fileURLWithPath: path).pathExtension.downloadNonEmpty ?? "m4a"
        let destination = folder.appendingPathComponent(assetId).appendingPathExtension(ext)
        defer { if index.assets[assetId] == nil { try? FileManager.default.removeItem(at: destination); OfflineArtworkStore.remove(audioPath: destination.path) } }
        if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
        try FileManager.default.moveItem(atPath: path, toPath: destination.path)
        copySidecarIfMissing(from: URL(fileURLWithPath: path), to: destination)
        DiskCache.allowLockedPlayback(destination)
        let lyrics = await waitForLyrics(lyricLookup)
        try Task.checkCancellation()
        writeLyricsSidecar(at: destination, plain: lyrics.plain, synced: lyrics.synced)
        let hash = await Task.detached(priority: .utility) {
            // Lofty cannot tag WebM. Retain the artwork and lyrics sidecars
            // without re-encoding a cover for a guaranteed failed write.
            if ext.lowercased() != "webm" {
                _ = writeTrackTagsWithLyrics(path: destination.path, title: job.entry.title, artist: job.entry.artist,
                    album: job.entry.albumName ?? "", artwork: artwork.flatMap(OfflineArtworkStore.normalized) ?? Data(),
                    plainLyrics: lyrics.plain, syncedLyrics: lyrics.synced)
            }
            return Self.hashFile(destination.path)
        }.value
        try Task.checkCancellation()
        guard jobs.contains(where: { $0.id == job.id && $0.runID == job.runID && $0.status == .running }) else { return }
        let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        guard let hash, let bytes = attributes[.size] as? NSNumber else { throw DownloadError(String(localized: "Incomplete asset")) }
        if let artwork {
            let url = job.entry.thumbnailUrl ?? "embedded:\(job.entry.source)|\(job.entry.id)"
            let headers = LocalArtwork.isReference(url) ? [:] : WebDavBridge.shared.playbackHeaders(fileUrl: url)
            await OfflineArtworkStore.shared.retain(data: artwork, url: url, headers: headers, audioPath: destination.path)
        }
        try Task.checkCancellation()
        guard jobs.contains(where: { $0.id == job.id && $0.runID == job.runID && $0.status == .running }) else { return }
        var savedEntry = job.entry; savedEntry.artworkData = nil
        let asset = Asset(id: assetId, path: destination.path, provider: hit.provider, recordingIdentity: identity, codec: codec,
                          kbps: hit.kbps ?? 0, lossless: hit.lossless ?? false, youtubeVideoId: hit.youtubeVideoId,
                          bytes: bytes.int64Value, sha256: hash, entry: savedEntry, managed: true, sampleRate: hit.sampleRate, bitDepth: hit.bitDepth, quality: job.quality, recordingVerified: true)
        index.assets[assetId] = asset
        guard finishJob(job, asset: asset) else {
            index.assets.removeValue(forKey: assetId)
            return
        }
        verified[assetId] = attributes[.modificationDate] as? Date
        persist()
        backend.finish(id: job.runID)
        if PlatformSettings.shared.getBoolean(key: "export_downloads", default: false) {
            do {
                try FileManager.default.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
                let name = job.entry.title.replacingOccurrences(of: "/", with: "-")
                let exported = legacyFolder.appendingPathComponent("\(name)-\(assetId.prefix(12))").appendingPathExtension(ext)
                if !FileManager.default.fileExists(atPath: exported.path) { try FileManager.default.copyItem(at: destination, to: exported) }
                copySidecarIfMissing(from: destination, to: exported)
            } catch {
                PlaybackDebugLog.shared.record("download export failed; private asset retained: \(error)", about: job.id)
            }
        }
        PowerDiagnostics.shared.note(.downloadSaved)
        PlaybackDebugLog.shared.record("download saved provider=\(hit.provider) codec=\(codec) bytes=\(bytes)", about: job.id)
    }
    // MARK: - Lyrics missing from a saved song

    /// Saved lyrics never cause a request. Missing ones are fetched only on a
    /// connection that is not metered.
    nonisolated static func shouldFetchLyrics(saved: Bool, enabled: Bool, connected: Bool, metered: Bool) -> Bool {
        !saved && enabled && connected && !metered
    }
    /// Lookups that found nothing are not repeated until the next launch.
    @ObservationIgnored private var lyricMisses: Set<String> = []
    /// Fetches lyrics for a downloaded song that has none and saves them beside
    /// its file. True when there is now something new to read.
    func saveMissingLyrics(for entry: QueueEntry, asset: Asset, enabled: Bool) async -> Bool {
        let saved = FileManager.default.fileExists(atPath: Self.sidecarURL(for: asset.path).path)
        guard Self.shouldFetchLyrics(saved: saved, enabled: enabled, connected: NetworkQuality.shared.connected,
                                     metered: NetworkQuality.shared.metered),
              !lyricMisses.contains(asset.path) else { return false }
        // A row played from the Songs tab is only a file path; the asset knows the song.
        let song = entry.source.hasPrefix("yt:") ? entry : asset.entry
        lyricMisses.insert(asset.path)
        let lookup = LyricLookup()
        backend.lookupLyrics(for: song, videoId: asset.youtubeVideoId ?? song.videoId ?? song.id) { plain, enhanced in
            lookup.complete(plain: plain, synced: enhanced)
        }
        let lyrics = await waitForLyrics(lookup)
        guard FileManager.default.fileExists(atPath: asset.path) else { return false }
        writeLyricsSidecar(at: URL(fileURLWithPath: asset.path), plain: lyrics.plain, synced: lyrics.synced)
        return FileManager.default.fileExists(atPath: Self.sidecarURL(for: asset.path).path)
    }

    private func beginLyricLookup(job: Job, videoId: String) -> LyricLookup {
        let lookup = LyricLookup()
        backend.lookupLyrics(for: job.entry, videoId: videoId) { plain, enhanced in
            lookup.complete(plain: plain, synced: enhanced)
        }
        return lookup
    }

    private func waitForLyrics(_ lookup: LyricLookup) async -> DownloadLyrics {
        return await withTaskCancellationHandler {
            await lookup.wait()
        } onCancel: {
            lookup.cancel()
        }
    }

    private func copySidecarIfMissing(from sourceAudio: URL, to destinationAudio: URL) {
        let source = Self.sidecarURL(for: sourceAudio.path)
        let destination = Self.sidecarURL(for: destinationAudio.path)
        guard FileManager.default.fileExists(atPath: source.path),
              !FileManager.default.fileExists(atPath: destination.path) else { return }
        try? FileManager.default.copyItem(at: source, to: destination)
    }

    private func writeLyricsSidecar(at audio: URL, plain: String?, synced: String?) {
        let sidecar = Self.sidecarURL(for: audio.path)
        let enhanced = synced?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? synced : nil
        if let enhanced {
            try? enhanced.write(to: sidecar, atomically: true, encoding: .utf8)
            return
        }
        guard let plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let existing = try? String(contentsOf: sidecar, encoding: .utf8), Self.containsWordTimings(existing) {
            return
        }
        try? plain.write(to: sidecar, atomically: true, encoding: .utf8)
    }

    private static func containsWordTimings(_ text: String) -> Bool {
        text.range(of: #"<\d{1,3}:\d{2}[.:]\d{1,3}>"#, options: .regularExpression) != nil
    }

    @discardableResult private func finishJob(_ job: Job, asset: Asset) -> Bool {
        guard let i = jobs.firstIndex(where: {
            $0.id == job.id && $0.runID == job.runID && $0.status == .running
        }) else { return false }
        index.bindings[job.id] = asset.id
        jobs[i].status = .done; jobs[i].message = nil; jobs[i].cancelled = false
        jobs[i].retryAt = nil; jobs[i].requiresNetwork = nil
        refreshDownloadedEntryKeys()
        return true
    }
    private func discardTemporary(_ path: String) { for path in [path, path + ".len", path + ".grow", path + ".complete"] { try? FileManager.default.removeItem(atPath: path) } }
    struct ResolvedDownload: Codable {
        var url: String; var provider: String; var recordingIdentity: String?; var codec: String?; var mimeType: String?
        var kbps: Int?; var sampleRate: Int?; var bitDepth: Int?; var lossless: Bool?; var youtubeVideoId: String?; var headers: [String: String]?
    }
    private struct DownloadError: LocalizedError { let message: String; init(_ message: String) { self.message = message }; var errorDescription: String? { message } }
}
private extension String { var downloadNonEmpty: String? { isEmpty ? nil : self } }

private final class LyricLookup: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<DownloadLyrics, Never>?
    private var result: DownloadLyrics?
    private var completed = false

    func wait() async -> DownloadLyrics {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func complete(plain: String?, synced: String?) {
        let result = DownloadLyrics(plain: plain, synced: synced)
        lock.lock()
        guard !completed else { lock.unlock(); return }
        completed = true
        self.result = result
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: result)
    }

    func cancel() { complete(plain: nil, synced: nil) }
}
