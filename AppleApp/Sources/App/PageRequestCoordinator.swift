import Foundation
import CryptoKit

/// Request identity contains no credentials.
struct PageContext: Sendable, Equatable {
    let identity: String
    let generation: Int64
    let locale: String
    let region: String

    var partition: String {
        PageRequestCoordinator.digest([identity, locale, region].joined(separator: "\u{0}"))
    }
}

/// Shares only requests currently running. Completed page data is never retained.
actor PageRequestCoordinator {
    static let shared = PageRequestCoordinator()
    private struct Flight { let id: UUID; let task: Task<any Sendable, Error> }
    private var flights: [String: Flight] = [:]
    private var revision: UInt64 = 0
    nonisolated static func digest(_ value: String) -> String {
        // Lowercase hex, byte for byte what `String(format: "%02x")` gave (the
        // artwork disk cache is keyed on it), without 32 format calls: this
        // runs for every artwork view's cache lookup, from `body`.
        let hex: [UInt8] = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(value.utf8)) {
            out.append(hex[Int(byte >> 4)])
            out.append(hex[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }
    func fetch<T: Sendable>(_ name: String, context: PageContext, force: Bool = false,
               currentGeneration: @escaping @Sendable () -> Int64,
               network: @escaping @Sendable () async throws -> T) async throws -> T {
        guard currentGeneration() == context.generation else { throw CancellationError() }
        let key = context.partition + ":\(context.generation):" + name + ":" + String(reflecting: T.self)
        let version = revision
        let flight: Flight
        if let existing = flights[key] { flight = existing }
        else {
            flight = Flight(id: UUID(), task: Task { try await network() })
            flights[key] = flight
        }
        defer { if flights[key]?.id == flight.id { flights.removeValue(forKey: key) } }
        let data = try await flight.task.value
        try Task.checkCancellation()
        guard currentGeneration() == context.generation, version == revision else { throw CancellationError() }
        guard let value = data as? T else { throw URLError(.cannotDecodeContentData) }
        return value
    }
    func invalidate(partition: String? = nil) {
        revision &+= 1
        flights.values.forEach { $0.task.cancel() }; flights.removeAll()
    }
    /// One-time removal of the retired page cache, outside the main actor.
    func removeLegacyCache() {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BitChord/pages-v1", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Rules for actions that must see a whole playlist, not only the pages read so far.
enum PlaylistPaging {
    /// Asks for pages until none is left. `token` is the next page's (nil or
    /// empty at the end) and `loadNext` reads it. False when a page failed
    /// (the token did not move) or the caller was cancelled.
    @MainActor
    static func readAll(token: () -> String?, loadNext: () async -> Void) async -> Bool {
        var failures = 0
        while let next = token(), !next.isEmpty {
            if Task.isCancelled { return false }
            await loadNext()
            // Twice: the first wait may have joined a request already failing.
            failures = token() == next ? failures + 1 : 0
            if failures == 2 { return false }
        }
        return true
    }

    /// Every copy after the first of each video, in list order.
    static func laterCopies(
        _ songs: [(setVideoId: String, videoId: String)]
    ) -> [(setVideoId: String, videoId: String)] {
        var seen = Set<String>()
        return songs.filter { !seen.insert($0.videoId).inserted }
    }
}
