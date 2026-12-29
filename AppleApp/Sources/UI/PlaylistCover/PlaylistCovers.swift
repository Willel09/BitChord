import SwiftUI
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Custom playlist covers chosen on this device.
///
/// One square JPEG per playlist in
/// Application Support/BitChord/PlaylistCovers/<id>.jpg plus a small JSON index.
/// A change made here is also uploaded to the YouTube Music playlist (which
/// only accepts it for the account's own playlists), and every change carries a
/// timestamp that BitChord Connect uses to sync paired devices, newest winning.
///
/// Every surface that draws a playlist asks this one store — through
/// `.playlistCover(_:)` or `PlaylistCovers.shared.data(for:)` — so the lookup is
/// a single function and a change shows everywhere at once: `revision` bumps,
/// every observing view re-reads, and the decoded-image cache is keyed by
/// revision so no stale bitmap survives.
@MainActor
@Observable
final class PlaylistCovers {
    static let shared = PlaylistCovers()

    /// The longest side a stored cover may have, in pixels.
    static let maxPixels = 1024

    /// Playlist id → revision. Present only for playlists with a custom cover.
    private(set) var revisions: [String: Int] = [:]

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let indexURL: URL
    @ObservationIgnored private var bytes: [String: Data] = [:]
    @ObservationIgnored private let decoded = NSCache<NSString, PlatformImage>()

    /// Playlist id → when its cover last changed (ms since the epoch),
    /// including removals, which are the ids missing from `revisions`.
    @ObservationIgnored private var changed: [String: Int64] = [:]

    private struct Index: Codable {
        var revisions: [String: Int]
        var changed: [String: Int64]?
    }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BitChord", isDirectory: true)
        folder = support.appendingPathComponent("PlaylistCovers", isDirectory: true)
        indexURL = folder.appendingPathComponent("index.json")
        decoded.countLimit = 80
        if let data = try? Data(contentsOf: indexURL),
           let index = try? JSONDecoder().decode(Index.self, from: data) {
            // Only ids whose file still exists: a cleared folder clears covers.
            revisions = index.revisions.filter {
                FileManager.default.fileExists(atPath: fileURL(for: $0.key).path)
            }
            changed = index.changed ?? [:]
            // Covers from before timestamps: the file's own date.
            for key in revisions.keys where changed[key] == nil {
                let date = (try? FileManager.default.attributesOfItem(atPath: fileURL(for: key).path))?[.modificationDate] as? Date
                changed[key] = Int64((date ?? .distantPast).timeIntervalSince1970 * 1000)
            }
            // A file that vanished is not a removal the user made.
            for key in changed.keys where index.revisions[key] != nil && revisions[key] == nil {
                changed[key] = nil
            }
        }
    }

    // MARK: Lookup

    /// The store's key for a playlist: its id without YouTube's "VL" browse prefix,
    /// so "VLPL…" from a page and "PL…" from the library list are the same cover.
    nonisolated static func key(_ id: String) -> String {
        id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
    }

    /// Whether a browse id is a playlist that can carry a custom cover.
    nonisolated static func supports(_ id: String?) -> Bool {
        guard let id, !id.isEmpty else { return false }
        let key = key(id)
        // Liked Music and auto-generated mixes keep their own art.
        return key != "LM" && !key.hasPrefix("RD") && (id.hasPrefix("VL") || id.hasPrefix("PL"))
    }

    func hasCover(_ id: String?) -> Bool {
        guard let id else { return false }
        return revisions[Self.key(id)] != nil
    }

    /// The revision of a playlist's cover, or nil. Reading it registers the
    /// caller for changes, which is what `.task(id:)` keys hang on.
    func revision(_ id: String?) -> Int? {
        guard let id else { return nil }
        return revisions[Self.key(id)]
    }

    /// The file of a playlist's custom cover, when it has one.
    func url(forPlaylist id: String?) -> URL? {
        guard let id, hasCover(id) else { return nil }
        return fileURL(for: Self.key(id))
    }

    /// The JPEG bytes of a playlist's custom cover, when it has one.
    func data(for id: String?) -> Data? {
        guard let id else { return nil }
        let key = Self.key(id)
        guard revisions[key] != nil else { return nil }
        if let hit = bytes[key] { return hit }
        let read = try? Data(contentsOf: fileURL(for: key))
        bytes[key] = read
        return read
    }

    /// The cover decoded at the pixel size it will be drawn at.
    func image(for id: String?, side: CGFloat) -> PlatformImage? {
        guard let id, let revision = revision(id), let data = data(for: id) else { return nil }
        let pixels = min(Self.maxPixels, max(48, Int((side * PlatformScale.current).rounded())))
        let cacheKey = "\(Self.key(id))#\(revision)#\(pixels)" as NSString
        if let hit = decoded.object(forKey: cacheKey) { return hit }
        guard let image = Self.decode(data, maxPixels: pixels) else { return nil }
        decoded.setObject(image, forKey: cacheKey)
        return image
    }

    #if os(iOS)
    /// The cover as a rounded sidebar tile (the iPad sidebar takes a `UIImage`
    /// label, not a view), matching `SidebarArtwork.load`.
    func sidebarTile(for id: String?, side: CGFloat) -> UIImage? {
        guard let image = image(for: id, side: side) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = PlatformScale.current
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            UIBezierPath(roundedRect: rect, cornerRadius: DS.Metrics.artRadius).addClip()
            image.draw(in: rect)
        }
    }
    #endif

    // MARK: Changes

    /// Stores an already-cropped square image as the playlist's cover.
    func setCover(_ image: CGImage, for id: String) throws {
        guard let jpeg = Self.jpeg(image) else { throw CoverError.encode }
        let key = Self.key(id)
        try store(jpeg, key: key, at: nextStamp(key), remote: false)
        PlaylistCoverCloud.push(key, jpeg: jpeg)
    }

    func removeCover(for id: String) {
        let key = Self.key(id)
        guard revisions[key] != nil else { return }
        try? store(nil, key: key, at: nextStamp(key), remote: false)
        PlaylistCoverCloud.push(key, jpeg: nil)
    }

    // MARK: Sync

    func stamp(for id: String) -> ConnectCoverStamp? {
        let key = Self.key(id)
        guard let at = changed[key] else { return nil }
        return ConnectCoverStamp(id: key, at: at, removed: revisions[key] == nil)
    }

    func stamps() -> [ConnectCoverStamp] {
        changed.keys.compactMap(stamp(for:))
    }

    /// A paired device's change. Ignored unless newer than ours and, for an
    /// image, something that decodes.
    func applyRemote(_ data: Data?, for id: String, at: Int64) {
        let key = Self.key(id)
        guard ConnectCoverPlan.accepts(id: key, at: at, over: changed[key]) else { return }
        var jpeg: Data?
        if let data {
            guard data.count <= ConnectCoverPlan.maxBytes,
                  let image = Self.cgImage(from: data, maxPixels: Self.maxPixels) else { return }
            let side = CGFloat(min(image.width, image.height))
            let square = CGRect(x: (CGFloat(image.width) - side) / 2, y: (CGFloat(image.height) - side) / 2,
                                width: side, height: side)
            // Already a small square JPEG: keep the bytes, so it does not
            // lose quality on every hop.
            if image.width == image.height, data.starts(with: [0xFF, 0xD8]) {
                jpeg = data
            } else {
                jpeg = Self.squareCrop(image, crop: square).flatMap(Self.jpeg)
            }
            guard jpeg != nil else { return }
        }
        try? store(jpeg, key: key, at: at, remote: true)
    }

    /// Now, but always after what is already recorded, so a change made here
    /// wins even if a paired device's clock runs ahead.
    private func nextStamp(_ key: String) -> Int64 {
        max(connectNowMs(), (changed[key] ?? 0) + 1)
    }

    private func store(_ jpeg: Data?, key: String, at: Int64, remote: Bool) throws {
        if let jpeg {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try jpeg.write(to: fileURL(for: key), options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: fileURL(for: key))
        }
        bytes[key] = jpeg
        // The stamp as the revision: never repeats after a remove and re-add.
        revisions[key] = jpeg == nil ? nil : Int(at)
        changed[key] = at
        persist()
        mirrorToAppGroup(key: key, jpeg: jpeg)
        NotificationCenter.default.post(name: .playlistCoverChanged, object: nil,
                                        userInfo: ["playlistId": key, "remote": remote])
    }

    enum CoverError: LocalizedError {
        case unreadable, encode
        var errorDescription: String? {
            switch self {
            case .unreadable: String(localized: "That file isn't an image BitChord can read.")
            case .encode: String(localized: "The cover couldn't be saved.")
            }
        }
    }

    private func fileURL(for key: String) -> URL {
        // Ids are base64url-ish already; strip anything that could leave the folder.
        let safe = key.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return folder.appendingPathComponent("\(safe).jpg")
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(Index(revisions: revisions, changed: changed)) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: indexURL, options: .atomic)
    }

    /// A copy in the App Group, so a widget that shows a playlist can draw the
    /// same cover: `<group>/PlaylistCovers/<id>.jpg`, absent when there is none.
    private func mirrorToAppGroup(key: String, jpeg: Data?) {
        guard let container = BitChordAppGroup.container else { return }
        let dir = container.appendingPathComponent("PlaylistCovers", isDirectory: true)
        let file = dir.appendingPathComponent(fileURL(for: key).lastPathComponent)
        if let jpeg {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? jpeg.write(to: file, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// The App Group path of a playlist's cover, for widget code.
    nonisolated static func appGroupURL(forPlaylist id: String) -> URL? {
        guard let container = BitChordAppGroup.container else { return nil }
        let safe = key(id).filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let file = container.appendingPathComponent("PlaylistCovers/\(safe).jpg")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    // MARK: Image helpers

    nonisolated static func decode(_ data: Data, maxPixels: Int) -> PlatformImage? {
        guard let cg = cgImage(from: data, maxPixels: maxPixels) else { return nil }
        #if os(iOS)
        return UIImage(cgImage: cg)
        #else
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        #endif
    }

    /// Decodes and downsamples, honouring EXIF orientation (photos from a phone).
    nonisolated static func cgImage(from data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    nonisolated static func jpeg(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Crops `image` to the square `crop` (in the image's own pixel space) and
    /// scales the result to at most `maxPixels` a side.
    nonisolated static func squareCrop(_ image: CGImage, crop: CGRect) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let rect = crop.integral.intersection(bounds)
        guard rect.width >= 1, rect.height >= 1, let cropped = image.cropping(to: rect) else { return nil }
        let side = min(maxPixels, Int(min(rect.width, rect.height)))
        guard let ctx = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()
    }
}

extension Notification.Name {
    /// Posted with `userInfo["playlistId"]` (no "VL" prefix) when a cover is set or removed.
    static let playlistCoverChanged = Notification.Name("BitChordPlaylistCoverChanged")
}

// MARK: - Drawing

/// Draws a playlist's custom cover over whatever artwork view it modifies, and
/// nothing when the playlist has none (or the id is not a playlist). The
/// overlay takes the modified view's frame, so it inherits its clip shape when
/// applied before `.clipShape`.
private struct PlaylistCoverOverlay: ViewModifier {
    let id: String?

    func body(content: Content) -> some View {
        let covers = PlaylistCovers.shared
        content.overlay {
            if PlaylistCovers.supports(id), covers.revision(id) != nil {
                GeometryReader { proxy in
                    let side = max(proxy.size.width, proxy.size.height)
                    if let image = covers.image(for: id, side: side) {
                        #if os(iOS)
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                        #else
                        Image(nsImage: image).resizable().scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                        #endif
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    /// Shows the playlist's custom cover (if any) in place of this artwork.
    /// A no-op for ids that are not playlists, so card views can pass any browse id.
    func playlistCover(_ id: String?) -> some View {
        modifier(PlaylistCoverOverlay(id: id))
    }
}
