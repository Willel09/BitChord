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
            ctx.fill(CGRect(x: 16 + 30 * (i % 4), y: 30 + 60 * (i / 4), width: 3, height: 3))
        }
        let points = LivingArtLoop.highlights(ctx.makeImage()!)
        precondition(points.count == 2)
        let size = CGSize(width: 480, height: 640)
        let start = LivingArtLoop.glints(points, frame: 0, size: size, intensity: 1)
        precondition(start == LivingArtLoop.glints(points, frame: LivingArtLoop.frames, size: size, intensity: 1))
        precondition(LivingArtLoop.glints(points, frame: 32, size: size, intensity: 1)[3] > 0)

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
        print("PASS seamless glints, inactive suppression, action attribution and hang rate limit")
    }
}
