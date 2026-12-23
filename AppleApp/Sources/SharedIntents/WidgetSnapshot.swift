import Foundation
import CoreGraphics
import ImageIO

/// App Group keys shared by `WidgetStatePublisher` (app) and the widget
/// extension. The original keys (`title` … `artworkPath`) are unchanged; the
/// rest were added for the redesigned widgets and are all optional on read.
enum WidgetKeys {
    static let title = "widget.title"
    static let artist = "widget.artist"
    static let playing = "widget.playing"
    static let canNext = "widget.canNext"
    static let canPrevious = "widget.canPrevious"
    static let explicit = "widget.explicit"
    static let artworkPath = "widget.artworkPath"
    /// Dominant artwork colour, packed 0xRRGGBB (undarkened).
    static let tintRGB = "widget.tintRGB"
    /// Playback position in seconds at `positionAt` (seconds since 1970).
    static let position = "widget.position"
    static let positionAt = "widget.positionAt"
    static let duration = "widget.duration"
    static let upNextTitle = "widget.upNextTitle"
    static let upNextArtist = "widget.upNextArtist"
    /// Artwork file *name* inside the App Group container. Preferred over the
    /// absolute `artworkPath`, which goes stale if the container moves.
    static let artworkFile = "widget.artworkFile"
    /// Last artwork problem the widget hit (read/decode); the app logs and clears it.
    static let artworkReadError = "widget.artworkReadError"
    /// JSON `[WidgetShortcut]` for the Pinned & Recent widget.
    static let shortcuts = "widget.shortcuts"
}

/// One tile of the Pinned & Recent widget: a Home pin (playlist/album/artist)
/// or a recently played track. Artwork is a pre-sized JPEG in the container.
struct WidgetShortcut: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case pin, recent }
    var id: String
    var kind: Kind
    var title: String
    var subtitle: String?
    /// File name in the App Group container (nil: draw a placeholder).
    var artworkFile: String?
    /// Opens it in the app: `bitchord://open-page?id=…` or `bitchord://play-track?id=…`.
    var link: String

    static func load(from defaults: UserDefaults?) -> [WidgetShortcut] {
        guard let data = defaults?.data(forKey: WidgetKeys.shortcuts),
              let items = try? JSONDecoder().decode([WidgetShortcut].self, from: data) else { return [] }
        return items
    }
}

/// Artwork files in the App Group container, shared by the app (writer) and
/// the widget (reader). Widgets may not fetch remote URLs, so every cover
/// they draw must be one of these local files.
enum WidgetArtworkFiles {
    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: BitChordAppGroup.id)
    }

    static func url(_ file: String) -> URL? {
        // Only a bare name: never let a stored value walk out of the container.
        guard !file.isEmpty, !file.contains("/") else { return nil }
        return container?.appendingPathComponent(file)
    }

    /// Writes readable-while-locked (Lock Screen widgets render on a locked
    /// device; `.complete` files are unreadable then).
    static func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    /// JPEG of `data` downscaled so its longest edge is <= `maxEdge` px.
    static func jpeg(_ data: Data, maxEdge: Int, quality: Double = 0.82) -> Data? {
        guard let image = thumbnail(data, maxEdge: maxEdge) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Decoded, downscaled image. WidgetKit refuses to archive a widget whose
    /// images exceed its pixel budget, which renders a blank or placeholder
    /// widget, so the widget always decodes through this at its own size.
    static func thumbnail(_ data: Data, maxEdge: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(16, maxEdge),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    /// Deletes files with `prefix` that are not in `keep`.
    static func prune(prefix: String, keeping keep: Set<String>) {
        guard let container,
              let names = try? FileManager.default.contentsOfDirectory(atPath: container.path) else { return }
        for name in names where name.hasPrefix(prefix) && !keep.contains(name) {
            try? FileManager.default.removeItem(at: container.appendingPathComponent(name))
        }
    }
}

/// The artwork's dominant colour from a tiny thumbnail: a saturation-weighted
/// average, so a cover with one strong colour on grey/white does not collapse
/// into mud. Cheap enough for either process (24 px decode).
enum WidgetArtworkTint {
    static func rgb(fromImageData data: Data) -> Int? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 24,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary)
        else { return nil }
        return rgb(from: cg)
    }

    static func rgb(from image: CGImage) -> Int? {
        let side = 16
        var px = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side,
                                      bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var r = 0.0, g = 0.0, b = 0.0, total = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let pr = Double(px[i]) / 255, pg = Double(px[i + 1]) / 255, pb = Double(px[i + 2]) / 255
            let maxC = max(pr, pg, pb), minC = min(pr, pg, pb)
            let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
            // Favour colourful, mid-bright pixels; near-black/near-white count little.
            let weight = 0.08 + saturation * saturation * (0.3 + maxC) * (maxC > 0.95 && saturation < 0.1 ? 0.2 : 1)
            r += pr * weight; g += pg * weight; b += pb * weight; total += weight
        }
        guard total > 0 else { return nil }
        let ri = Int((r / total * 255).rounded()), gi = Int((g / total * 255).rounded()), bi = Int((b / total * 255).rounded())
        return (min(ri, 255) << 16) | (min(gi, 255) << 8) | min(bi, 255)
    }

    /// The tint darkened for white text (>= 4.5:1 needs luminance <= ~0.18;
    /// this targets <= `maxLuminance` for margin), keeping its hue.
    static func darkened(_ rgb: Int, maxLuminance: Double = 0.075, scale: Double = 0.8) -> (Double, Double, Double) {
        var r = Double((rgb >> 16) & 0xFF) / 255 * scale
        var g = Double((rgb >> 8) & 0xFF) / 255 * scale
        var b = Double(rgb & 0xFF) / 255 * scale
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let lum = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        if lum > maxLuminance {
            let k = pow(maxLuminance / lum, 1 / 2.2)
            r *= k; g *= k; b *= k
        }
        return (r, g, b)
    }
}
