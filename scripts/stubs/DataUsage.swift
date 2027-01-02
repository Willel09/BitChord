import AVFoundation

// The app's data-usage counter (DataSaver.swift) drags in the player and the
// video stack. The standalone Dolby check counts no bytes.
final class DataUsage {
    nonisolated(unsafe) static let shared = DataUsage()
    func markAudioItem(_ item: AVPlayerItem) {}
}
