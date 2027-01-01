import Foundation

struct PlaybackQualityBadge: Equatable {
    let title: String
    let symbol: String
    var premium = false
    var searching = false

    static func resolve(codec: String, kbps: Int, depth: Int, rate: Int, source: String?,
                        dsd: String?, lossless: Bool, searching: Bool) -> Self? {
        if let dsd { return Self(title: dsd, symbol: "waveform", premium: true) }
        let name = codec.lowercased()
        if name.contains("atmos") || name.contains("joc") {
            return Self(title: String(localized: "Dolby Atmos"), symbol: "spatialaudio", premium: true)
        }
        if lossless {
            let high = depth > 16 || rate > 48_000
            return Self(title: high ? String(localized: "Hi-Res Lossless") : String(localized: "Lossless"), symbol: "waveform", premium: true)
        }
        if name == "live hls" { return Self(title: String(localized: "Live HLS"), symbol: "antenna.radiowaves.left.and.right") }
        if kbps >= 256 { return Self(title: String(localized: "High quality"), symbol: "headphones") }
        if codec.isEmpty && searching { return Self(title: String(localized: "Upgrading Quality"), symbol: "waveform", searching: true) }
        let title = [source, codec].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return title.isEmpty ? nil : Self(title: title, symbol: "headphones")
    }
}
