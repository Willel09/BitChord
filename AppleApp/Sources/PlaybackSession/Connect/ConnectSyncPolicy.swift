import Foundation

// The decisions behind auto-connect and cover sync, kept free of sockets and
// app types so `scripts/check-connect-peers.sh` can run them.

enum ConnectAutoPolicy {
    /// Exactly one of two paired devices dials, or both would and each would
    /// answer the other `busy`. A Mac dials a phone or tablet (whose listener
    /// is on by default); between equals the smaller id dials.
    static func shouldDial(myPlatform: String, myId: String,
                           peerPlatform: String, peerId: String) -> Bool {
        let meMac = myPlatform.lowercased() == "macos"
        let peerMac = peerPlatform.lowercased() == "macos"
        if meMac != peerMac { return meMac }
        return myId < peerId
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
