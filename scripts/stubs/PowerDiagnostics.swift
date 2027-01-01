// The real counter lives in PlaybackController+Power.swift, which needs the
// whole player. Standalone checks do not count wake-ups.
final class PowerDiagnostics: @unchecked Sendable {
    enum Source { case analysisJob }
    static let shared = PowerDiagnostics()
    func note(_ source: Source, count: Int = 1) {}
}
