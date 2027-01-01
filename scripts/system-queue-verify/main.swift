// A silent stand-in for the app: publishes Now Playing the way
// NowPlayingController does and answers with the shipping SystemPlaybackQueue.
import AppKit
import MediaPlayer

typealias PlatformImage = NSImage
func picture(_ color: NSColor) -> NSImage {
    NSImage(size: NSSize(width: 256, height: 256), flipped: false) { color.setFill(); $0.fill(); return true }
}
final class ArtworkCache: @unchecked Sendable {
    static let shared = ArtworkCache()
    func load(_ url: String) async -> PlatformImage? { picture(.systemBlue) }
}
enum SharedArtwork { static func sized(_ url: String, _ px: Int) -> String? { url } }

func log(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

@MainActor final class Player {
    let queue = SystemPlaybackQueue()
    // The same song twice: rows must stay distinct.
    let songs = ["a", "b", "c", "b", "d"]
    var index = 1
    var elapsed = 41.0

    var ids: [String] {
        var seen: [String: Int] = [:]
        return songs.map { let n = seen[$0, default: 0]; seen[$0] = n + 1; return "\(n):\($0)" }
    }

    func publish() {
        let art = picture(.systemRed)
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: "Song \(songs[index])", MPMediaItemPropertyArtist: "Artist",
            MPMediaItemPropertyPlaybackDuration: 200.0, MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPMediaItemPropertyArtwork: MPMediaItemArtwork(boundsSize: art.size) { _ in art },
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = .playing
        queue.sync(key: songs[index], info: info)
    }

    func start() {
        queue.rows = { [unowned self] offsets in
            let lower = max(offsets.lowerBound, -index), upper = min(offsets.upperBound, songs.count - 1 - index)
            guard lower <= upper else { return (0, []) }
            log("asked \(offsets)")
            return (lower, (index + lower ... index + upper).map {
                .init(id: ids[$0], key: songs[$0], title: "Song \(songs[$0])", artist: "Artist", album: nil,
                      duration: 200, isExplicit: nil, artworkData: nil, artworkURL: "https://example.invalid/\($0)")
            })
        }
        queue.play = { [unowned self] id in
            log("PLAY \(id)")
            guard let row = ids.firstIndex(of: id) else { return false }
            index = row; elapsed = 0
            queue.changed()
            publish()
            return true
        }
        _ = MPRemoteCommandCenter.shared().playCommand.addTarget { _ in .success }
        publish()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    let player = Player()
    player.start()
    Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { _ in exit(0) }
    withExtendedLifetime(player) { app.run() }
}
