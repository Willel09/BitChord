// Standalone macOS probe, no playback engine or App Group required.
import Foundation
import CoreGraphics

final class PlaybackDebugLog {
    static let shared = PlaybackDebugLog()
    var lines: [String] = []
    func record(_ line: String) { lines.append(line) }
}

@main struct Check {
    @MainActor static func main() {
        let ctx = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8,
                            bytesPerRow: 512, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1)
        for i in 0..<8 {
            ctx.fill(CGRect(x: 16 + 30 * (i % 4), y: 30 + 60 * (i / 4), width: 1, height: 1))
        }
        let source = LivingArtSource.analyse(ctx.makeImage()!, seed: "track")
        precondition(source.glints.count == 8)
        var rng = LivingArtRandom(seed: LivingArtRandom.seed("track"))
        for glint in source.glints {
            let period = Double.random(in: LivingArtTuning.glintPeriod, using: &rng)
            precondition(glint.period == period)
            precondition(glint.fade == Double.random(in: LivingArtTuning.glintFade, using: &rng))
            precondition(glint.phase == Double.random(in: 0..<period, using: &rng))
        }

        let monitor = LoadingMonitor.shared
        monitor.setActive(false)
        monitor.noteAction("inactive")
        Thread.sleep(forTimeInterval: 0.6)
        monitor.setActive(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        precondition(PlaybackDebugLog.shared.lines.isEmpty)
        for _ in 0..<2 {
            monitor.noteAction("tap")
            Thread.sleep(forTimeInterval: 0.6)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        let lines = PlaybackDebugLog.shared.lines
        precondition(lines.count == 1 && lines[0].contains("action=tap"))
        print("PASS 8 glint schedules, inactive suppression, action attribution and hang rate limit")
    }
}
