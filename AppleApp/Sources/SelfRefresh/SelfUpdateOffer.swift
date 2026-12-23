import Foundation

/// A release a self-signed iPhone install can update itself to: the
/// `BitChord-X.Y.Z-ios.ipa` asset and its `.sha256` from the same GitHub
/// release (scripts/publish-update.sh). Built by `UpdateChecker`; installed by
/// `SelfRefreshManager` through the signing core (`refresh_self` with
/// `ipa_path`). Plain Foundation so `AppReleaseUpdate` can carry it on every
/// platform.
struct SelfUpdateOffer: Codable, Equatable, Sendable, Identifiable {
    let version: String
    let build: Int?
    let ipaURL: URL
    let sha256URL: URL
    /// Size GitHub reports for the IPA (bytes).
    let ipaSize: Int64

    var id: String { build.map { "\(version)-build\($0)" } ?? version }
    var label: String { version }
    var identity: ReleaseIdentity { ReleaseIdentity(version: version, build: build) }

    static func ipaName(_ version: String) -> String { "BitChord-\(version)-ios.ipa" }

    /// Exactly one `BitChord-<version>-ios.ipa` and one `….ipa.sha256` under
    /// this release's download path, or nil.
    static func from(assets: [ReleaseAsset], tag: String, version: String, build: Int?) -> SelfUpdateOffer? {
        let ipaName = Self.ipaName(version).lowercased()
        let ipas = assets.filter { $0.name.lowercased() == ipaName }
        let shas = assets.filter { $0.name.lowercased() == ipaName + ".sha256" }
        guard ipas.count == 1, shas.count == 1, ipas[0].size > 0, shas[0].size > 0, shas[0].size < 4_096,
              let ipa = URL(string: ipas[0].browser_download_url), SelfUpdatePolicy.isAllowedAsset(ipa, tag: tag),
              let sha = URL(string: shas[0].browser_download_url), SelfUpdatePolicy.isAllowedAsset(sha, tag: tag)
        else { return nil }
        return SelfUpdateOffer(version: version, build: build, ipaURL: ipa, sha256URL: sha, ipaSize: ipas[0].size)
    }
}

/// Where the self-update may download from.
enum SelfUpdatePolicy {
    static let owner = "Willel09"
    static let repo = "BitChord"
    /// GitHub answers an asset URL with a signed redirect to one of these.
    static let redirectHosts: Set<String> = ["objects.githubusercontent.com", "release-assets.githubusercontent.com"]

    private static func plainHTTPS(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    /// `https://github.com/Willel09/BitChord/releases/download/<tag>/<name>`.
    static func isAllowedAsset(_ url: URL, tag: String? = nil) -> Bool {
        guard plainHTTPS(url), url.host?.lowercased() == "github.com", !url.path.contains("..") else { return false }
        let prefix = "/\(owner)/\(repo)/releases/download/" + (tag.map { "\($0)/" } ?? "")
        return url.path.hasPrefix(prefix) && url.path.count > prefix.count
    }

    static func isAllowedRedirect(_ url: URL) -> Bool {
        plainHTTPS(url) && redirectHosts.contains(url.host?.lowercased() ?? "")
    }

    /// First 64-hex token of a `.sha256` file (`shasum` output or bare hex).
    static func parseSHA256(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let token = text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        guard token.count == 64, token.allSatisfy(\.isHexDigit) else { return nil }
        return token.lowercased()
    }
}
