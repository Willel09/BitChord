import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// "Living Cover": the scheduler half of the still-cover effects (drawing is
// in CoverFXCore.swift). The card is static almost all the time. Every few
// seconds one short event (a flare, a sheen, a ripple...) runs for 0.7–3 s,
// and only then does a timeline tick, at ≤ 24 fps. Between events nothing
// renders and no body is evaluated.

/// Settings ▸ Appearance ▸ Cover Art Effects.
enum CoverFXLevel: String, CaseIterable, Identifiable {
    case off, subtle, lively
    static let key = "cover_art_effects"
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .off: "Off"
        case .subtle: "Subtle"
        case .lively: "Lively"
        }
    }

    /// Effect strength.
    var intensity: CGFloat { self == .lively ? 1 : 0.55 }
    /// Subtle waits longer between events.
    var gapScale: Double { self == .lively ? 1 : 1.6 }
}

/// Every timing of the Living Cover in one place.
enum CoverFXTiming {
    /// Timeline ceiling while an event runs.
    static let fps: Double = 24
    /// Gap between two events of the current rotation, seconds.
    static let gap: ClosedRange<Double> = 8...12
    /// How long a track stays on one effect before rotating to the next.
    static let rotation: ClosedRange<Double> = 25...40
    /// Old and new effect overlap this long when the rotation switches.
    static let crossBlend: Double = 1.2
    /// Rare punch-in accent: at the best part (chorus) when known and near,
    /// else every this many seconds.
    static let punchEvery: ClosedRange<Double> = 28...36
    /// First event after the card appears.
    static let firstDelay: Double = 2.5
    /// Mac hover ripples at most this often.
    static let hoverRippleCooldown: Double = 4

    static func duration(_ kind: CoverFXKind) -> Double {
        switch kind {
        case .flare: 2.6
        case .sheen: 2.0
        case .ripple: 2.4
        case .depth: 3.0
        case .aberration: 0.7
        case .punch: 0.9
        }
    }

    /// The effects a track rotates through (aberration and punch are accents).
    static let rotating: [CoverFXKind] = [.flare, .sheen, .ripple, .depth]
}

/// Battery, thermal: read when an event is about to fire, never observed.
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

/// Per-card event state. Only `animating` is observed: the card's body runs
/// when an event starts and when the last one ends, never per frame.
@MainActor @Observable
final class LivingCoverEngine {
    private(set) var animating = false

    struct Event {
        var kind: CoverFXKind
        var start: Date
        var duration: Double
        var strength: CGFloat = 1
        var point: UnitPoint = .center
    }

    @ObservationIgnored private var events: [Event] = []
    @ObservationIgnored private var kenBurnsBase: CGFloat = 1
    @ObservationIgnored private var activeSince: Date?
    @ObservationIgnored private var endTask: Task<Void, Never>?
    @ObservationIgnored var intensity: CGFloat = 1
    @ObservationIgnored var accent: Color = CoverFXSnapshot().accent
    @ObservationIgnored var seed: UInt64 = 0
    /// Mac: the pointer over the card, in unit space.
    @ObservationIgnored var pointer: UnitPoint?
    @ObservationIgnored var lastHoverRipple = Date.distantPast

    /// The last track any card showed, so a card appearing for a new track
    /// opens with the track-change glitch but reopening the player does not.
    static var lastTrackID: String?

    func fire(_ kind: CoverFXKind, strength: CGFloat = 1, point: UnitPoint? = nil) {
        let now = Date()
        prune(now)
        // One of each at a time; a new one restarts it.
        events.removeAll { $0.kind == kind }
        events.append(Event(kind: kind, start: now, duration: CoverFXTiming.duration(kind),
                            strength: strength, point: point ?? pointer ?? driftPoint(now)))
        if !animating {
            animating = true
            activeSince = now
        }
        scheduleEnd()
    }

    /// Everything off now (gate closed): the card freezes on its rest frame.
    func stopAll() {
        endTask?.cancel()
        let now = Date()
        foldKenBurns(now)
        events.removeAll()
        finish(now)
    }

    private func scheduleEnd() {
        endTask?.cancel()
        let end = events.map { $0.start.addingTimeInterval($0.duration) }.max() ?? Date()
        endTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow) + 0.05))
            guard !Task.isCancelled, let self else { return }
            let now = Date()
            self.prune(now)
            if self.events.isEmpty { self.finish(now) } else { self.scheduleEnd() }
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

    /// Drops finished events, banking their share of the slow zoom-in.
    private func prune(_ now: Date) {
        let done = events.filter { now.timeIntervalSince($0.start) >= $0.duration }
        for event in done where event.kind != .aberration {
            kenBurnsBase = min(CoverFXStyle.kenBurnsMax, kenBurnsBase + CoverFXStyle.kenBurnsStep * intensity)
        }
        events.removeAll { now.timeIntervalSince($0.start) >= $0.duration }
    }

    private func foldKenBurns(_ now: Date) {
        for event in events where event.kind != .aberration {
            let p = min(1, max(0, now.timeIntervalSince(event.start) / event.duration))
            kenBurnsBase = min(CoverFXStyle.kenBurnsMax, kenBurnsBase + CoverFXStyle.kenBurnsStep * intensity * p)
        }
    }

    /// A slow Lissajous wander, for ripples nobody pointed at.
    private func driftPoint(_ now: Date) -> UnitPoint {
        let t = now.timeIntervalSinceReferenceDate / 9 + Double(seed % 97)
        return UnitPoint(x: 0.5 + 0.28 * sin(t * 1.3), y: 0.5 + 0.24 * sin(t * 0.9 + 1.1))
    }

    func snapshot(at date: Date, frame: Int = 0) -> CoverFXSnapshot {
        var s = CoverFXSnapshot()
        s.intensity = intensity
        s.accent = accent
        s.seed = seed
        s.frame = frame
        var zoom = kenBurnsBase
        for event in events {
            let p = CGFloat(min(1, max(0, date.timeIntervalSince(event.start) / event.duration)))
            if event.kind != .aberration {
                zoom += CoverFXStyle.kenBurnsStep * intensity * p
            }
            switch event.kind {
            case .flare: s.flare = p
            case .sheen: s.sheen = p
            case .ripple:
                s.ripple = p
                s.ripplePoint = event.point
                s.rippleStrength = event.strength
            case .depth: s.depth = p
            case .aberration: s.aberration = p
            case .punch: s.punch = p
            }
        }
        s.kenBurns = min(CoverFXStyle.kenBurnsMax, zoom)
        return s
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

/// The still cover with its Living Cover layer. Draws `ArtworkView` as is
/// when the effect is off; otherwise the same art through the compositor,
/// static between events.
struct LivingCover: View {
    var entry: QueueEntry?
    var side: CGFloat
    var isPlaying: Bool
    /// False under a canvas or a video: those covers already move.
    var still: Bool

    @Environment(PlaybackController.self) private var controller
    @Environment(\.backdropMotionAllowed) private var motion
    @AppStorage(CoverFXLevel.key) private var levelRaw = CoverFXLevel.lively.rawValue
    @State private var engine = LivingCoverEngine()

    private var level: CoverFXLevel { CoverFXLevel(rawValue: levelRaw) ?? .lively }

    /// Every gate except play state (the pause pulse still runs).
    /// `backdropMotionAllowed` already folds in Reduce Motion, Reduce
    /// Animation, Cover Art Motion, Low Power Mode, the scene phase, the
    /// screen dimming and (Mac) window occlusion.
    private var eligible: Bool {
        level != .off && motion && still && side >= 120 && entry != nil
    }

    var body: some View {
        let art = ArtworkView(entry: entry, side: side)
        Group {
            if level == .off || !still {
                art
            } else {
                TimelineView(.animation(minimumInterval: 1 / CoverFXTiming.fps,
                                        paused: !(engine.animating && eligible))) { context in
                    let ticking = engine.animating && eligible
                    let _ = ticking ? PowerDiagnostics.shared.note(.coverFXFrame) : ()
                    CoverFXCompositor(
                        art: art, side: side,
                        snapshot: engine.snapshot(
                            at: context.date,
                            frame: Int(context.date.timeIntervalSinceReferenceDate * CoverFXTiming.fps)
                        )
                    )
                }
                #if os(macOS)
                .onContinuousHover { phase in hover(phase) }
                #endif
            }
        }
        .frame(width: side, height: side)
        .onChange(of: isPlaying) { _, _ in
            // A ripple pulse on every play/pause.
            if eligible, CoverFXPower.allowsEvents { engine.fire(.ripple, strength: 2) }
        }
        .onChange(of: eligible) { _, now in if !now { engine.stopAll() } }
        .task(id: loopKey) { await runLoop() }
    }

    private var loopKey: String {
        "\(entry?.id ?? "-")|\(eligible && isPlaying)|\(levelRaw)"
    }

    #if os(macOS)
    private func hover(_ phase: HoverPhase) {
        switch phase {
        case .active(let location):
            let point = UnitPoint(x: location.x / max(1, side), y: location.y / max(1, side))
            let entering = engine.pointer == nil
            engine.pointer = point
            let now = Date()
            if entering, eligible, isPlaying, CoverFXPower.allowsEvents,
               now.timeIntervalSince(engine.lastHoverRipple) > CoverFXTiming.hoverRippleCooldown {
                engine.lastHoverRipple = now
                engine.fire(.ripple, point: point)
            }
        case .ended:
            engine.pointer = nil
        }
    }
    #endif

    /// The per-track schedule. Runs only while eligible and playing; sleeps
    /// between events, so most of the time nothing at all happens.
    private func runLoop() async {
        guard eligible, isPlaying, let entry else { return }
        let seed = CoverFXRandom.seed(entry.id)
        var rng = CoverFXRandom(seed: seed)
        engine.seed = seed
        engine.intensity = level.intensity
        let gapScale = level.gapScale
        await loadAccent(entry)
        guard !Task.isCancelled else { return }

        // Track change: a short RGB split and grain as the new cover lands.
        if let last = LivingCoverEngine.lastTrackID, last != entry.id, CoverFXPower.allowsEvents {
            engine.fire(.aberration)
        }
        LivingCoverEngine.lastTrackID = entry.id

        let order = CoverFXTiming.rotating.shuffled(using: &rng)
        var slot = 0
        let start = Date()
        var rotateAt = start.addingTimeInterval(Double.random(in: CoverFXTiming.rotation, using: &rng))
        var nextEvent = start.addingTimeInterval(CoverFXTiming.firstDelay)
        var nextPunch = start.addingTimeInterval(punchDelay(&rng))

        while !Task.isCancelled {
            let wake = min(nextEvent, nextPunch)
            try? await Task.sleep(for: .seconds(max(0.05, wake.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            let now = Date()
            let allowed = CoverFXPower.allowsEvents
            if now >= nextPunch {
                if allowed { engine.fire(.punch) }
                nextPunch = now.addingTimeInterval(Double.random(in: CoverFXTiming.punchEvery, using: &rng))
            }
            if now >= nextEvent {
                let kind = order[slot % order.count]
                if allowed { engine.fire(kind) }
                if now >= rotateAt {
                    // Rotation: the next effect starts while this one is
                    // still fading, overlapping by the cross-blend.
                    slot += 1
                    rotateAt = now.addingTimeInterval(Double.random(in: CoverFXTiming.rotation, using: &rng))
                    nextEvent = now.addingTimeInterval(max(0.3, CoverFXTiming.duration(kind) - CoverFXTiming.crossBlend))
                } else {
                    nextEvent = now.addingTimeInterval(Double.random(in: CoverFXTiming.gap, using: &rng) * gapScale)
                }
            }
        }
    }

    /// Seconds until the first punch-in: the best part (chorus) when it is
    /// ahead and near, otherwise the regular accent interval.
    private func punchDelay(_ rng: inout CoverFXRandom) -> Double {
        if let ms = controller.bestPartMs {
            let ahead = Double(ms) / 1000 - controller.livePosition(at: Date())
            if ahead > 1, ahead < 90 { return ahead }
        }
        return Double.random(in: CoverFXTiming.punchEvery, using: &rng)
    }

    /// The flare tint: the cover's brightest region, from a small thumbnail
    /// (the cache already holds it for the backdrop).
    private func loadAccent(_ entry: QueueEntry) async {
        var image: CGImage?
        if let data = entry.artworkData {
            image = await Task.detached(priority: .utility) { CoverFXPalette.decode(data) }.value
        } else if let url = entry.thumbnailUrl,
                  let platform = await ArtworkCache.shared.load(SharedArtwork.sized(url, 120) ?? url) {
            image = platform.coverFXCGImage
        }
        guard let image else { return }
        let accent = await Task.detached(priority: .utility) { CoverFXPalette.brightest(image) }.value
        engine.accent = accent
    }
}

extension PlatformImage {
    var coverFXCGImage: CGImage? {
        #if os(macOS)
        cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        cgImage
        #endif
    }
}
