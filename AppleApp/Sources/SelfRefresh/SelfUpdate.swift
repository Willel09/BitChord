#if os(iOS)
import CryptoKit
import Foundation
import UIKit

/// Downloads a `SelfUpdateOffer` to Caches/SelfUpdate. Each hop goes through
/// `ProxyTransport` (whose sessions refuse redirects), so every redirect is
/// checked against `SelfUpdatePolicy` before it is followed. Not a background
/// URLSession: those follow redirects without asking. While the app is in the
/// background the download keeps going under a background-task assertion;
/// an interrupted download simply starts again at the next attempt.
enum SelfUpdateDownloader {
    enum Failure: Error, LocalizedError {
        case blockedURL
        case badChecksumFile
        case tooLarge
        case diskSpace
        case http(Int)
        case damaged

        var errorDescription: String? {
            switch self {
            case .blockedURL: return String(localized: "The update link doesn’t point to BitChord’s GitHub releases, so it wasn’t downloaded.")
            case .badChecksumFile: return String(localized: "The update’s checksum file is missing or unreadable.")
            case .tooLarge: return String(localized: "The update download is larger than GitHub reported, so it was stopped.")
            case .diskSpace: return String(localized: "Not enough free space on this iPhone to install the update.")
            case .http(let code): return String(localized: "GitHub answered the update download with HTTP \(code).")
            case .damaged: return String(localized: "The downloaded update is damaged (checksum mismatch). Try again.")
            }
        }
    }

    static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SelfUpdate", isDirectory: true)
    }

    static func ipaFile(for offer: SelfUpdateOffer) -> URL {
        directory.appendingPathComponent(SelfUpdateOffer.ipaName(offer.version))
    }

    /// Removes downloaded updates (after installing, or when one is bad).
    static func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The IPA on disk plus its verified SHA-256 (hex).
    static func download(
        _ offer: SelfUpdateOffer,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (ipa: URL, sha256: String) {
        guard SelfUpdatePolicy.isAllowedAsset(offer.ipaURL), SelfUpdatePolicy.isAllowedAsset(offer.sha256URL) else {
            throw Failure.blockedURL
        }
        let shaData = try await fetch(offer.sha256URL, limit: 4_096, to: nil, progress: nil)
        guard let sha = SelfUpdatePolicy.parseSHA256(shaData ?? Data()) else { throw Failure.badChecksumFile }

        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)

        let target = ipaFile(for: offer)
        // A finished earlier download is reused when its hash still matches.
        if fm.fileExists(atPath: target.path) {
            if (try? sha256(of: target)) == sha {
                progress(1)
                return (target, sha)
            }
            try? fm.removeItem(at: target)
        }
        // Old versions' downloads go; then room for the IPA, its unpacked and its signed copy.
        for old in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] where old != target {
            try? fm.removeItem(at: old)
        }
        let free = (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
        guard free > offer.ipaSize * 3 else { throw Failure.diskSpace }

        let partial = target.appendingPathExtension("partial")
        try? fm.removeItem(at: partial)
        do {
            _ = try await fetch(offer.ipaURL, limit: offer.ipaSize + 1_048_576, to: partial, progress: { done in
                progress(min(1, Double(done) / Double(max(offer.ipaSize, 1))))
            })
            guard try sha256(of: partial) == sha else { throw Failure.damaged }
            try fm.moveItem(at: partial, to: target)
        } catch {
            try? fm.removeItem(at: partial)
            throw error
        }
        return (target, sha)
    }

    /// GET with manually walked, policy-checked redirects. With `file` the
    /// body streams there and nil is returned; otherwise the body (≤ limit).
    private static func fetch(
        _ url: URL,
        limit: Int64,
        to file: URL?,
        progress: (@Sendable (Int64) -> Void)?
    ) async throws -> Data? {
        var target = url
        for hop in 0...4 {
            try Task.checkCancellation()
            guard hop == 0 ? SelfUpdatePolicy.isAllowedAsset(target) : SelfUpdatePolicy.isAllowedRedirect(target) else {
                throw Failure.blockedURL
            }
            guard let session = ProxyTransport.shared.session(for: target) else { throw URLError(.cannotConnectToHost) }
            var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
            request.setValue("BitChord Apple updater", forHTTPHeaderField: "User-Agent")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if [301, 302, 303, 307, 308].contains(http.statusCode) {
                guard let location = http.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: target)?.absoluteURL else { throw URLError(.badServerResponse) }
                target = next
                continue
            }
            guard http.statusCode == 200 else { throw Failure.http(http.statusCode) }
            if http.expectedContentLength > limit { throw Failure.tooLarge }
            return try await consume(bytes, limit: limit, to: file, progress: progress)
        }
        throw URLError(.httpTooManyRedirects)
    }

    private static func consume(
        _ bytes: URLSession.AsyncBytes,
        limit: Int64,
        to file: URL?,
        progress: (@Sendable (Int64) -> Void)?
    ) async throws -> Data? {
        let chunk = 1 << 20
        var buffer = Data()
        buffer.reserveCapacity(chunk)
        var total: Int64 = 0
        var reported: Int64 = 0
        var handle: FileHandle?
        if let file {
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            handle = try FileHandle(forWritingTo: file)
        }
        defer { try? handle?.close() }
        for try await byte in bytes {
            buffer.append(byte)
            total += 1
            if total > limit { throw Failure.tooLarge }
            if let handle, buffer.count >= chunk {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                if total - reported >= 2 * Int64(chunk) {
                    reported = total
                    progress?(total)
                    try Task.checkCancellation()
                }
            }
        }
        guard let handle else { return buffer }
        if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
        try handle.synchronize()
        progress?(total)
        return nil
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Persisted pending update, auto-update switch, and the version an update
/// install was started for (to greet the relaunch).
enum SelfUpdateStore {
    private enum Key {
        static let offer = "selfsign.update.offer"
        static let auto = "selfsign.update.auto"
        static let pending = "selfsign.update.pending_version"
        static let rejected = "selfsign.update.rejected"
    }

    /// An offer the signing core refused as "not newer" (it compares
    /// CFBundleVersion). Not offered again, so the app does not download the
    /// same IPA in a loop.
    static var rejectedOfferID: String? {
        get { UserDefaults.standard.string(forKey: Key.rejected) }
        set { UserDefaults.standard.set(newValue, forKey: Key.rejected) }
    }

    static var offer: SelfUpdateOffer? {
        get { UserDefaults.standard.data(forKey: Key.offer).flatMap { try? JSONDecoder().decode(SelfUpdateOffer.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: Key.offer)
            } else {
                UserDefaults.standard.removeObject(forKey: Key.offer)
            }
        }
    }

    /// Default on.
    static var autoUpdate: Bool {
        get { UserDefaults.standard.object(forKey: Key.auto) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Key.auto) }
    }

    static var pendingVersion: String? {
        get { UserDefaults.standard.string(forKey: Key.pending) }
        set { UserDefaults.standard.set(newValue, forKey: Key.pending) }
    }
}
#endif
