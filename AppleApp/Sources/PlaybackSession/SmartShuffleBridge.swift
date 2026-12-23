import Foundation
import BitChordShared

/// Connects the queue policy's shuffle to the shared module's spread-aware
/// order (`QueueShuffleBridge`): artists and albums spread, recent tracks kept
/// out of the opening. The policy itself stays free of the framework.
enum SmartShuffleBridge {
    /// Installs the provider. Idempotent; call once at launch.
    static func install() {
        PlaybackQueuePolicy.smartOrderProvider = { rows, before in
            order(rows, before: before)
        }
    }

    static func order(_ rows: [PlaybackQueuePolicy.ShuffleRow],
                      before: [PlaybackQueuePolicy.ShuffleRow], seed: Int64 = 0) -> [Int]? {
        guard let rowsJSON = encode(rows), let beforeJSON = encode(before) else { return nil }
        let reply = QueueShuffleBridge.shared.orderJson(songsJson: rowsJSON, beforeJson: beforeJSON, seed: seed)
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
