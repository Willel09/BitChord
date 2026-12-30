import Foundation

// The decisions behind auto-connect and cover sync, kept free of sockets and
// app types so `scripts/check-connect-peers.sh` can run them.

enum ConnectAutoPolicy {
    /// Exactly one of two paired devices dials, or both would and each would
    /// answer the other `busy`. A Mac dials a phone or tablet (whose listener
    /// is on by default); between equals the smaller id dials. A TV never dials.
    static func shouldDial(myPlatform: String, myId: String,
                           peerPlatform: String, peerId: String) -> Bool {
        if isTV(platform: peerPlatform) { return true }
        let meMac = myPlatform.lowercased() == "macos"
        let peerMac = peerPlatform.lowercased() == "macos"
        if meMac != peerMac { return meMac }
        return myId < peerId
    }
}

extension ConnectAutoPolicy {
    static func isTV(platform: String) -> Bool { platform.lowercased() == "tizen" }
}

/// Where the peer's playhead is now, from its last State: nothing is sent just
/// because time passes.
enum ConnectClock {
    static func positionMs(_ state: ConnectState, receivedAt: Date, now: Date) -> Int {
        guard state.playing, state.buffering != true else { return state.positionMs }
        let elapsed = max(0, now.timeIntervalSince(receivedAt)) * 1000 * (state.rate ?? 1)
        let position = state.positionMs + Int(elapsed)
        return state.durationMs > 0 ? min(position, state.durationMs) : position
    }
}

/// What a press on "play these songs" sends to a TV.
enum ConnectPick {
    static let limit = 500

    /// Nil when the chosen song cannot play there. `tracks` keep their order;
    /// with `shuffled` the chosen song leads and the rest are mixed.
    static func load(_ tracks: [ConnectTrack], at index: Int, shuffled: Bool, anyStart: Bool) -> ConnectLoad? {
        guard tracks.indices.contains(index) else { return nil }
        guard shuffled else {
            guard ConnectProtocol.isPortable(tracks[index].id) else { return nil }
            let lower = max(0, min(index - ConnectProtocol.queueBehind, tracks.count - limit))
            let before = tracks[lower..<index].filter { ConnectProtocol.isPortable($0.id) }
            let after = tracks[index...].filter { ConnectProtocol.isPortable($0.id) }
            return ConnectLoad(tracks: Array((before + after).prefix(limit)), index: before.count,
                               positionMs: 0, playing: true, shuffle: false)
        }
        var rest = tracks
        var first: [ConnectTrack] = []
        if !anyStart {
            guard ConnectProtocol.isPortable(tracks[index].id) else { return nil }
            first = [rest.remove(at: index)]
        }
        let mixed = first + rest.filter { ConnectProtocol.isPortable($0.id) }.shuffled()
        guard !mixed.isEmpty else { return nil }
        return ConnectLoad(tracks: Array(mixed.prefix(limit)), index: 0, positionMs: 0, playing: true, shuffle: true)
    }
}

enum ConnectCoverPlan {
    static let maxBytes = 2 * 1024 * 1024

    /// What to do with a peer's index: ids to ask for, and removals to apply.
    static func make(mine: [ConnectCoverStamp], theirs: [ConnectCoverStamp])
        -> (wanted: [String], removals: [ConnectCoverStamp]) {
        let known = Dictionary(mine.map { ($0.id, $0.at) }, uniquingKeysWith: max)
        var wanted: [String] = []
        var removals: [ConnectCoverStamp] = []
        for stamp in theirs where accepts(id: stamp.id, at: stamp.at, over: known[stamp.id]) {
            if stamp.removed {
                removals.append(stamp)
            } else {
                wanted.append(stamp.id)
            }
        }
        return (wanted, removals)
    }

    /// Newest wins. The id must be a plain playlist id (it becomes a file name).
    static func accepts(id: String, at: Int64, over current: Int64?) -> Bool {
        guard !id.isEmpty, id.count <= 128,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return false }
        return at > (current ?? Int64.min)
    }
}
