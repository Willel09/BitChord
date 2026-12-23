import Foundation
import AVFoundation
import QuartzCore
import Observation

@MainActor @Observable final class FixtureTransport {
    var playing = false
    var position = 0.0
}

// Logging, proxy selection and the app-wide owner are stubbed. The controller,
// resource loader, network delivery, segment parser and AVPlayer are production.
final class PlaybackDebugLog: @unchecked Sendable {
    static let shared = PlaybackDebugLog()
    func record(_ message: String) { print(message) }
}
@MainActor final class VideoPlayback {
    let controller = VideoSideController(clock: VideoClock(position: { 0 }, isPlaying: { false }))
}

@main struct VideoStartupVerification {
    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        let source = CommandLine.arguments[1]
        let variant = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "current"
        func rendition(_ source: String) -> ResolvedVideoSide {
            ResolvedVideoSide(url: source, width: 1920, height: 1080, itag: 0, mimeType: "video/mp4",
                codecs: "avc1", bitrate: 2_000_000, headers: [:], availableVideoHeights: [1080], hasNParameter: false,
                clientName: "fixture", profileId: "fixture", musicVideoType: "MUSIC_VIDEO_TYPE_OMV")
        }
        let side = rendition(source)
        let cases = ["cold", "warm"] + (variant == "current" ? ["prepared-next"] : [])
        for temperature in cases {
            let picture = temperature == "prepared-next" ? rendition(source + "?prepared=1") : side
            if temperature == "prepared-next" {
                _ = try await VideoIndexCache.shared.index(source: URL(string: picture.url!)!, headers: [:])
            }
            let start = CACurrentMediaTime()
            let controller = VideoSideController(clock: VideoClock(position: { CACurrentMediaTime() - start }, isPlaying: { true }))
            controller.attach(picture)
            var observed: AVPlayerItem?
            var output: AVPlayerItemVideoOutput?
            var gotFrame = false
            while CACurrentMediaTime() - start < 12 {
                if controller.state == .failed { break }
                if let item = controller.player.currentItem, item !== observed {
                    observed = item
                    let fresh = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                    item.add(fresh); output = fresh
                }
                if let output, let frame = output.copyPixelBuffer(forItemTime: controller.player.currentTime(), itemTimeForDisplay: nil) {
                    guard CVPixelBufferGetWidth(frame) == 1920 && CVPixelBufferGetHeight(frame) == 1080 else { fatalError("unexpected video frame") }
                    print(String(format: "FIRST_FRAME %@ %@ %.1f ms 1920x1080", variant, temperature, (CACurrentMediaTime() - start) * 1000))
                    gotFrame = true
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            controller.detach()
            guard gotFrame else { fatalError("no decoded \(temperature) frame from local H.264 fixture") }
        }
        if variant == "current" {
            let audio = FixtureTransport()
            let controller = VideoSideController(clock: VideoClock(position: { audio.position }, isPlaying: { audio.playing }))
            controller.attach(side)
            // Give the paused item a video sink, as the mounted layer does.
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            controller.player.currentItem?.add(output)
            let deadline = CACurrentMediaTime() + 8
            while controller.state != .ready && CACurrentMediaTime() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard controller.state == .ready else { fatalError("paused fixture never became ready") }
            guard controller.player.rate == 0 else { fatalError("picture started before audio") }
            audio.playing = true
            while controller.player.currentTime().seconds < 0.06 && CACurrentMediaTime() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard controller.player.rate > 0, controller.player.currentTime().seconds >= 0.06 else {
                fatalError("ready video stayed paused after audio started")
            }
            print("PASS ready video advances when buffering ends without a remount")
            audio.playing = false
            while controller.player.rate != 0 && CACurrentMediaTime() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let map = VideoVersionAlignment.Map(segments: [.init(songStart: 0, songEnd: 3, offset: 1)], confident: true, minimumWindowSimilarity: 1)
            controller.attach(side, timeMap: map)
            while abs(controller.player.currentTime().seconds - 1) > 0.12 && CACurrentMediaTime() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard abs(controller.player.currentTime().seconds - 1) <= 0.12, controller.player.rate == 0 else {
                fatalError("paused picture did not adopt its new alignment without a timer or transport event")
            }
            print("PASS paused video adopts a new alignment without restarting playback")
            // Both scrubs arrive within the previous seek's 500 ms cooldown.
            for position in [0.5, 1.5] {
                audio.position = position
                controller.clockChanged()
            }
            while abs(controller.player.currentTime().seconds - 2.5) > 0.12 && CACurrentMediaTime() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard abs(controller.player.currentTime().seconds - 2.5) <= 0.12, controller.player.rate == 0 else {
                fatalError("paused picture lost the final scrub: \(controller.player.currentTime().seconds), duration \(controller.player.currentItem?.duration.seconds ?? -1), state \(controller.state)")
            }
            print("PASS paused video follows the last rapid scrub")
            // Replace the item mid-seek, keeping the same player and transport.
            audio.position = 0
            controller.attach(rendition(source + "?handoff=1"))
            controller.player.currentItem?.add(AVPlayerItemVideoOutput(pixelBufferAttributes: nil))
            while controller.state == .loading && CACurrentMediaTime() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard controller.state == .ready else { fatalError("replacement never became ready") }
            audio.playing = true
            while controller.player.currentTime().seconds < 0.06 && CACurrentMediaTime() < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard controller.player.rate > 0, controller.player.currentTime().seconds >= 0.06 else {
                fatalError("replacement stayed paused after audio started")
            }
            print("PASS replacement item advances on the same player")
            controller.detach()
        }
    }
}
