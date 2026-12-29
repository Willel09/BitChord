import CryptoKit
import Foundation

/// Who an identity was and the picture it had, kept so an offline launch can
/// still show them.
struct AvatarIdentity: Codable, Equatable, Sendable {
    var name: String
    var email: String
    var photoUrl: String?
}

/// The account pictures on disk, so they show without a network.
///
/// Image bytes are filed by address. Identities are filed by account and
/// channel, so one account's picture is never offered for another, and
/// forgetting an account takes its pictures with it.
final class AvatarStore: @unchecked Sendable {
    typealias Fetch = @Sendable (URL) async throws -> Data

    static let shared = AvatarStore(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BitChordAvatars", isDirectory: true)
    )

    private let directory: URL
    private let fetch: Fetch
    private let lock = NSLock()
    /// Addresses already refreshed since launch.
    private var fresh: Set<String> = []
    /// Bumped by `forget`, so a fetch in flight cannot put a picture back.
    private var generation = 0

    init(directory: URL, fetch: @escaping Fetch = AvatarStore.download) {
        self.directory = directory
        self.fetch = fetch
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - Images

    /// The saved picture for this address, without touching the network.
    func cached(_ address: String) -> Data? {
        try? Data(contentsOf: imageFile(address))
    }

    /// Fetches the picture once per launch and saves it. Nil when there is
    /// nothing new: already fetched, offline, or forgotten meanwhile.
    func refresh(_ address: String) async -> Data? {
        guard let url = URL(string: address) else { return nil }
        let started: Int? = lock.withLock { fresh.contains(address) ? nil : generation }
        guard let started, let data = try? await fetch(url), !data.isEmpty else { return nil }
        return lock.withLock {
            guard started == generation else { return nil }
            fresh.insert(address)
            try? data.write(to: imageFile(address), options: .atomic)
            return data
        }
    }

    // MARK: - Identities

    func identity(account: String, profile: String) -> AvatarIdentity? {
        lock.withLock { identities(account)[profile] }
    }

    func remember(_ identity: AvatarIdentity, account: String, profile: String) {
        lock.withLock {
            var all = identities(account)
            let old = all[profile]?.photoUrl
            all[profile] = identity
            if let data = try? JSONEncoder().encode(all) {
                try? data.write(to: identityFile(account), options: .atomic)
            }
            if let old, !all.values.contains(where: { $0.photoUrl == old }) { removeImage(old) }
        }
    }

    /// Removes an account's identities and pictures. `alsoRemoving` names the
    /// channel pictures, which are not identities of their own.
    func forget(account: String, alsoRemoving addresses: [String] = []) {
        lock.withLock {
            generation += 1
            for address in identities(account).values.compactMap(\.photoUrl) + addresses {
                removeImage(address)
            }
            try? FileManager.default.removeItem(at: identityFile(account))
        }
    }

    // MARK: - Files

    private func identities(_ account: String) -> [String: AvatarIdentity] {
        guard let data = try? Data(contentsOf: identityFile(account)) else { return [:] }
        return (try? JSONDecoder().decode([String: AvatarIdentity].self, from: data)) ?? [:]
    }

    private func removeImage(_ address: String) {
        fresh.remove(address)
        try? FileManager.default.removeItem(at: imageFile(address))
    }

    private func imageFile(_ address: String) -> URL {
        directory.appendingPathComponent(Self.hash(address) + ".img")
    }

    private func identityFile(_ account: String) -> URL {
        directory.appendingPathComponent(Self.hash(account) + ".json")
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// No URL cache: the file above is the only copy, so forgetting it is
    /// enough.
    @Sendable static func download(_ url: URL) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 4_000_000 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private static let session = URLSession(configuration: .ephemeral)
}
