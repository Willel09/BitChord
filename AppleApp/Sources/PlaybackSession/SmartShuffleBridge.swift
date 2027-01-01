import Foundation
import BitChordShared

/// Connects the queue policy's shuffle to the shared module (`QueueShuffleBridge`):
/// Spotify-style Standard or Fewer Repeats ordering. The policy itself stays
/// free of the framework.
enum SmartShuffleBridge {
    /// Installs the provider. Idempotent; call once at launch.
    static func install() {
        PlaybackQueuePolicy.smartOrderProvider = { rows, before in
            order(rows, before: before)
        }
    }

    private static let lock = NSLock()
    private static var historyLoadedAt = Date.distantPast
    private static var history: [String: Double] = [:]

    static func recentPlays(_ load: () -> ListeningStore.RankingHistory) -> [String: Double] {
        guard ShuffleMode.current == .fewerRepeats else { return [:] }
        lock.lock()
        if Date().timeIntervalSince(historyLoadedAt) <= 60 {
            defer { lock.unlock() }
            return history
        }
        lock.unlock()
        let result = load().lastPlayedByTrack().mapValues { $0 / 1000 }
        lock.lock(); defer { lock.unlock() }
        historyLoadedAt = Date()
        history = result
        return result
    }

    static func order(_ rows: [PlaybackQueuePolicy.ShuffleRow],
                      before: [PlaybackQueuePolicy.ShuffleRow], seed: Int64 = 0) -> [Int]? {
        guard let rowsJSON = encode(rows), let beforeJSON = encode(before) else { return nil }
        let reply = QueueShuffleBridge.shared.orderModeJson(
            songsJson: rowsJSON, beforeJson: beforeJSON, mode: ShuffleMode.current.kotlinIndex,
            nowSeconds: Date().timeIntervalSince1970, seed: seed
        )
        guard let data = reply.data(using: .utf8),
              let order = try? JSONDecoder().decode([Int].self, from: data),
              order.count == rows.count else { return nil }
        return order
    }

    private static func encode(_ rows: [PlaybackQueuePolicy.ShuffleRow]) -> String? {
        guard let data = try? JSONEncoder().encode(rows) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// Settings → Playback → Shuffle mode. Fewer Repeats is Spotify's default: of
/// several random orders it picks the one that replays recent tracks latest.
enum ShuffleMode: String, CaseIterable, Identifiable {
    case fewerRepeats = "fewer_repeats"
    case standard

    var id: String { rawValue }
    static let settingsKey = "shuffle_mode"

    var title: String {
        switch self {
        case .fewerRepeats: return String(localized: "Fewer Repeats")
        case .standard: return String(localized: "Standard")
        }
    }

    /// Matches `QueueShuffle.Mode` ordinals in the shared module.
    var kotlinIndex: Int32 { self == .standard ? 0 : 1 }

    static var current: ShuffleMode {
        get {
            ShuffleMode(rawValue: PlatformSettings.shared.getString(key: settingsKey, default: "")) ?? .fewerRepeats
        }
        set { PlatformSettings.shared.putString(key: settingsKey, value: newValue.rawValue) }
    }
}
