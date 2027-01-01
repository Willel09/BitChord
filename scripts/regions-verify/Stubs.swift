// The three app services PlaybackRegionStore touches, without the app.
import CryptoKit
import Foundation

enum DownloadStore {
    static func hashFile(_ path: String) -> String? {
        (try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }
}
struct ProxyTransport {
    static let shared = ProxyTransport()
    func session(for url: URL) -> URLSession? { nil }
}
struct PlaybackDebugLog {
    static let shared = PlaybackDebugLog()
    func record(_ line: String) {}
}
