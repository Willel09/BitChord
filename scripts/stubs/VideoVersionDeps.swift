import Foundation

// Stand-ins for the app's stream cache and analysis turn-taking: the
// standalone check starts with no cache and runs one job at a time.
actor StreamFileCache {
    static let shared = StreamFileCache()
    func completedDownloadPath(videoId: String, requireLossless: Bool, minimumKbps: Int) -> String? { nil }
}
enum AnalysisTurns {
    static func take<T: Sendable>(_ job: @Sendable () async throws -> T) async rethrows -> T { try await job() }
}
enum MemoryRelief { static func soon() {} }
