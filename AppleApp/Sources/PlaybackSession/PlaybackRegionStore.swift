import Foundation
import CryptoKit

struct NonMusicSegment: Codable, Equatable, Sendable {
    var start: Double
    var end: Double
}
actor SponsorBlockStore {
    static let shared = SponsorBlockStore()
    private struct Cached: Codable { var expires: Date; var segments: [NonMusicSegment] }
    private var known: [String: Cached] = [:]
    private var inFlight: [String: Task<[NonMusicSegment], Never>] = [:]
    private let file: URL
    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("BitChord", isDirectory: true)
        file = base.appendingPathComponent("sponsorblock.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: Cached].self, from: data) { known = saved }
    }
    static func parse(_ data: Data) -> [NonMusicSegment] {
        guard let entries = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return entries.compactMap { entry in
            guard entry["category"] as? String == "music_offtopic", entry["actionType"] as? String == "skip",
                  let span = entry["segment"] as? [Double], span.count == 2,
                  span[0].isFinite, span[1].isFinite, span[0] >= 0, span[1] > span[0] else { return nil }
            return NonMusicSegment(start: span[0], end: span[1])
        }.sorted { $0.start < $1.start }
    }
    func segments(videoId: String) async -> [NonMusicSegment] {
        guard videoId.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return [] }
        if let cached = known[videoId], cached.expires > Date() { return cached.segments }
        if let task = inFlight[videoId] { return await task.value }
        let task = Task<[NonMusicSegment], Never> {
            do {
                var components = URLComponents(string: "https://sponsor.ajay.app/api/skipSegments")!
                components.queryItems = [URLQueryItem(name: "videoID", value: videoId), URLQueryItem(name: "categories", value: "[\"music_offtopic\"]")]
                var request = URLRequest(url: components.url!); request.timeoutInterval = 6
                guard let session = ProxyTransport.shared.session(for: components.url!) else { return [] }
                let (data, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse else { return [] }
                if response.statusCode == 404 { self.remember(videoId, segments: []); return [] }
                guard response.statusCode == 200 else { return [] }
                let result = Self.parse(data); self.remember(videoId, segments: result); return result
            } catch { PlaybackDebugLog.shared.record("SponsorBlock unavailable: \(error)"); return [] }
        }
        inFlight[videoId] = task
        let result = await task.value; inFlight[videoId] = nil
        return result
    }
    private func remember(_ id: String, segments: [NonMusicSegment]) {
        known = known.filter { $0.value.expires > Date() }
        if known.count >= 512, let oldest = known.min(by: { $0.value.expires < $1.value.expires })?.key { known[oldest] = nil }
        known[id] = Cached(expires: Date().addingTimeInterval(segments.isEmpty ? 86400 : 604800), segments: segments)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(known) { try? data.write(to: file, options: .atomic) }
    }
}

/// Only complete, fingerprinted audio persists a tail bound. Partial-head
/// analysis is deliberately transient: `follow` runs it once for the opening
/// and once more when the file is whole.
actor PlaybackRegionStore {
    static let shared = PlaybackRegionStore()
    // v2 is the relative-gate detection (C); v1 edges were absolute-gate
    // results and must not be reused.
    private struct Edges: Codable { var version = 2; var start: Double; var end: Double? }
    func regions(path: String, videoId: String?, trimEdges: Bool, skipSegments: Bool) async -> PlaybackRegions {
        var result = PlaybackRegions(audibleStartSeconds: 0, audibleEndSeconds: nil, excluded: [])
        // Left behind by a song change while queued on this actor: the caller
        // drops the answer, so do not decode for it.
        guard !Task.isCancelled else { return result }
        if trimEdges, !path.hasPrefix("http") {
            let complete = !FileManager.default.fileExists(atPath: path + ".grow") || FileManager.default.fileExists(atPath: path + ".complete")
            let hash = complete ? DownloadStore.hashFile(path) : nil
            let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("BitChord/Boundaries", isDirectory: true)
            let file = hash.map { directory.appendingPathComponent($0 + "-v2.json") }
            if let file, let data = try? Data(contentsOf: file), let cached = try? JSONDecoder().decode(Edges.self, from: data), cached.version == 2 {
                result.audibleStartSeconds = cached.start; result.audibleEndSeconds = cached.end
            } else if let detected = try? detectPlaybackRegions(source: path, complete: complete) {
                result = detected
                if let file {
                    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    if let data = try? JSONEncoder().encode(Edges(start: result.audibleStartSeconds, end: result.audibleEndSeconds)) { try? data.write(to: file, options: .atomic) }
                }
            }
        }
        if skipSegments, let videoId {
            result.excluded = await SponsorBlockStore.shared.segments(videoId: videoId).map { PlaybackInterval(startSeconds: $0.start, endSeconds: $0.end) }
        }
        return result
    }
}

/// When a growing file is worth decoding for its edges. A decode per second
/// while the song downloaded was most of the cost; a look at the file's size
/// and markers is nearly free.
extension PlaybackRegionStore {
    static func isComplete(_ path: String) -> Bool {
        !FileManager.default.fileExists(atPath: path + ".grow") || FileManager.default.fileExists(atPath: path + ".complete")
    }

    /// Whether about thirty seconds of audio, all a partial detection reads,
    /// have arrived. Without a length to scale by, a size that holds them for
    /// any lossy stream.
    static func openingArrived(bytes: Int64, total: Int64?, duration: Double) -> Bool {
        if let total, total > 0, duration > 0 {
            return Double(bytes) / Double(total) * duration >= min(32, duration)
        }
        return bytes >= 1_500_000
    }

    private static func openingArrived(_ path: String, duration: Double) -> Bool {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber
        let total = (try? String(contentsOfFile: path + ".len", encoding: .utf8)).flatMap { Int64($0) }
        return openingArrived(bytes: bytes?.int64Value ?? 0, total: total, duration: duration)
    }

    /// Detects the edges of `path` at most twice: the opening, then the whole
    /// file. On a slow download the opening is taken after two seconds with
    /// whatever has arrived, because a silent start can only be skipped before
    /// it has been played. Returns true when nothing more is to be learned.
    @MainActor
    static func follow(
        openingKnown: Bool, needsWholeFile: Bool,
        path: String, duration: () -> Double, wanted: () -> Bool,
        detect: () async -> PlaybackRegions, apply: (PlaybackRegions) -> Void
    ) async -> Bool {
        if needsWholeFile, !openingKnown {
            for _ in 0..<8 where !isComplete(path) && !openingArrived(path, duration: duration()) {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, wanted() else { return false }
            }
        }
        // Read before the detection: a file that finishes during it was still
        // analysed as partial.
        var whole = isComplete(path)
        if whole || !openingKnown || !needsWholeFile {
            let regions = await detect()
            guard !Task.isCancelled, wanted() else { return false }
            apply(regions)
            if whole || !needsWholeFile { return true }
        }
        // Half an hour covers any download still worth following.
        for _ in 0..<1800 {
            whole = isComplete(path)
            if whole { break }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, wanted() else { return false }
        }
        guard whole else { return false }
        let regions = await detect()
        guard !Task.isCancelled, wanted() else { return false }
        apply(regions)
        return true
    }
}
