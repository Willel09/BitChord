import SwiftUI

// "Living Cover": the scheduler half of the still-cover effect (drawing is
// in CoverFXCore.swift). The card is static almost all the time. Every
// 28–40 s one slow "drift" runs for 4.5 s: the art eases to its next zoom
// and pan waypoint while a soft sheen passes and the highlights breathe.
// Only then does a timeline tick, at ≤ 24 fps. Between drifts nothing
// renders and no body is evaluated (~87 % idle).

/// Settings ▸ Appearance ▸ Cover Art Effects.
enum CoverFXLevel: String, CaseIterable, Identifiable {
    case off, subtle, lively
    static let key = "cover_art_effects"
    static let defaultLevel: CoverFXLevel = .subtle
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .off: "Off"
        case .subtle: "Subtle"
        case .lively: "Lively"
        }
    }

    /// Strength against `CoverFXStyle`'s full amplitudes: Lively is 1.5×
    /// Subtle.
    var intensity: CGFloat { self == .lively ? 1 : 2.0 / 3.0 }
}

/// Every timing of the Living Cover in one place.
enum CoverFXTiming {
    /// Timeline ceiling while a drift or settle runs.
    static let fps: Double = 24
    /// Start-to-start gap between drifts, seconds.
    static let gap: ClosedRange<Double> = 28...40
    /// One drift: zoom/pan ease, sheen pass and bloom breath together.
    static let drift: Double = 4.5
    /// The new cover's settle on a track change.
    static let settle: Double = 0.4
    /// First drift after the card appears.
    static let firstDelay: Double = 6
}

/// Battery, thermal: read when a drift is about to start, never observed.
@MainActor
enum CoverFXPower {
    static var allowsEvents: Bool {
        let snap = AnalysisResourceGovernor.shared.snapshot
        if snap.isLowPowerMode { return false }
        if snap.thermalState == .serious || snap.thermalState == .critical { return false }
        if !snap.isCharging, snap.batteryLevel >= 0, snap.batteryLevel < 0.2 { return false }
        return true
    }
}

/// Deterministic per-track randomness.
struct CoverFXRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// FNV-1a: stable across launches, unlike `hashValue`.
    static func seed(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return hash
    }
}

/// Per-card state. Only `animating` is observed: the card's body runs when a
/// drift starts and when it ends, never per frame.
@MainActor @Observable
final class LivingCoverEngine {
    private(set) var animating = false

    /// A resting zoom/pan the art eases between (unit values).
    struct Waypoint { var zoom: CGFloat; var pan: CGSize }

    @ObservationIgnored private var from = Waypoint(zoom: 0, pan: .zero)
    @ObservationIgnored private var to = Waypoint(zoom: 0, pan: .zero)
    @ObservationIgnored private var driftStart: Date?
    @ObservationIgnored private var settleStart: Date?
    @ObservationIgnored private var activeSince: Date?
    @ObservationIgnored private var endTask: Task<Void, Never>?
    @ObservationIgnored var intensity: CGFloat = CoverFXLevel.defaultLevel.intensity

    /// The last track any card showed, so a card appearing for a new track
    /// settles in but reopening the player does not.
    static var lastTrackID: String?

    func startDrift(to next: Waypoint) {
        let now = Date()
        from = current(now)
        to = next
        driftStart = now
        begin(now)
    }

    func startSettle() {
        settleStart = Date()
        begin(settleStart!)
    }

    /// Gate closed: freeze on the current resting frame.
    func stopAll() {
        endTask?.cancel()
        let now = Date()
        from = current(now)
        to = from
        driftStart = nil
        settleStart = nil
        finish(now)
    }

    private func begin(_ now: Date) {
        if !animating {
            animating = true
            activeSince = now
        }
        endTask?.cancel()
        let ends = [driftStart.map { $0.addingTimeInterval(CoverFXTiming.drift) },
                    settleStart.map { $0.addingTimeInterval(CoverFXTiming.settle) }].compactMap { $0 }
        let end = ends.max() ?? now
        endTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow) + 0.05))
            guard !Task.isCancelled, let self else { return }
            let done = Date()
            self.from = self.current(done)
            self.to = self.from
            self.driftStart = nil
            self.settleStart = nil
            self.finish(done)
        }
    }

    private func finish(_ now: Date) {
        guard animating else { return }
        if let since = activeSince {
            PowerDiagnostics.shared.note(.coverFXActiveMs, count: Int(now.timeIntervalSince(since) * 1000))
        }
        activeSince = nil
        animating = false
    }

    private func progress(_ start: Date?, _ duration: Double, _ now: Date) -> CGFloat? {
        guard let start else { return nil }
        return CGFloat(min(1, max(0, now.timeIntervalSince(start) / duration)))
    }

    private static func ease(_ p: CGFloat) -> CGFloat { p * p * (3 - 2 * p) }

    private func current(_ now: Date) -> Waypoint {
        guard let p = progress(driftStart, CoverFXTiming.drift, now) else { return to }
        let e = Self.ease(p)
        return Waypoint(
            zoom: from.zoom + (to.zoom - from.zoom) * e,
            pan: CGSize(width: from.pan.width + (to.pan.width - from.pan.width) * e,
                        height: from.pan.height + (to.pan.height - from.pan.height) * e)
        )
    }

    func snapshot(at date: Date) -> CoverFXSnapshot {
        let w = current(date)
        var s = CoverFXSnapshot()
        s.intensity = intensity
        s.scale = 1 + CoverFXStyle.zoom * intensity * w.zoom
        s.pan = CGSize(width: CoverFXStyle.pan * intensity * w.pan.width,
                       height: CoverFXStyle.pan * intensity * w.pan.height)
        if let p = progress(driftStart, CoverFXTiming.drift, date) {
            s.sheen = p
            s.bloom = sin(.pi * p)
        }
        if let p = progress(settleStart, CoverFXTiming.settle, date), p < 1 { s.settle = p }
        return s
    }
}

/// The still cover with its Living Cover layer. Plain `ArtworkView` when
/// the effect is off; otherwise the same art through the compositor, static
/// between drifts.
struct LivingCover: View {
    var entry: QueueEntry?
    var side: CGFloat
    var isPlaying: Bool
    /// False under a canvas or a video: those covers already move.
    var still: Bool

    @Environment(\.backdropMotionAllowed) private var motion
    @AppStorage(CoverFXLevel.key) private var levelRaw = CoverFXLevel.defaultLevel.rawValue
    @State private var engine = LivingCoverEngine()

    private var level: CoverFXLevel { CoverFXLevel(rawValue: levelRaw) ?? CoverFXLevel.defaultLevel }

    /// `backdropMotionAllowed` already folds in
    /// Reduce Motion, Reduce Animation, Cover Art Motion, Low Power Mode, the
    /// scene phase, screen dimming and (Mac) window occlusion.
    private var eligible: Bool {
        isPlaying && level != .off && motion && still && side >= 120 && entry != nil
    }

    var body: some View {
        let art = ArtworkView(entry: entry, side: side)
        Group {
            if level == .off || !still {
                art
            } else {
                TimelineView(.animation(minimumInterval: 1 / CoverFXTiming.fps,
                                        paused: !(engine.animating && eligible))) { context in
                    let _ = engine.animating && eligible ? PowerDiagnostics.shared.note(.coverFXFrame) : ()
                    CoverFXCompositor(art: art, side: side, snapshot: engine.snapshot(at: context.date))
                }
            }
        }
        .frame(width: side, height: side)
        .onChange(of: eligible) { _, now in if !now { engine.stopAll() } }
        .onDisappear { engine.stopAll() }
        .task(id: loopKey) { await runLoop() }
    }

    private var loopKey: String {
        "\(entry?.id ?? "-")|\(eligible)|\(levelRaw)"
    }

    /// The per-track schedule. Runs only while eligible and playing and
    /// sleeps between drifts.
    private func runLoop() async {
        guard eligible, let entry else { return }
        var rng = CoverFXRandom(seed: CoverFXRandom.seed(entry.id))
        engine.intensity = level.intensity

        if let last = LivingCoverEngine.lastTrackID, last != entry.id, CoverFXPower.allowsEvents {
            engine.startSettle()
        }
        LivingCoverEngine.lastTrackID = entry.id

        var delay = CoverFXTiming.firstDelay
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            if CoverFXPower.allowsEvents {
                let angle = Double.random(in: 0..<(2 * .pi), using: &rng)
                let reach = CGFloat.random(in: 0.4...1, using: &rng)
                engine.startDrift(to: .init(
                    zoom: CGFloat.random(in: 0.35...1, using: &rng),
                    pan: CGSize(width: reach * cos(angle), height: reach * sin(angle))
                ))
            }
            delay = Double.random(in: CoverFXTiming.gap, using: &rng)
        }
    }
}
