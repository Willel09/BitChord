import SwiftUI
import CoreGraphics
#if os(macOS)
import AppKit
#endif

/// The Mac lock-screen player's backdrop: loads and analyses the cover,
/// gates and clocks the shaders (LivingArtCore.swift draws them).
struct LivingArtBackdrop: View {
    let entry: QueueEntry?
    let isPlaying: Bool
    /// False under a motion canvas or video: those covers already move, so
    /// the backdrop stays a still, blurred cover.
    let still: Bool
    /// Width of the centred band the cover card hides (full-size points).
    var clearWidth: CGFloat = 0

    @Environment(\.backdropMotionAllowed) private var motion
    @AppStorage(CoverFXLevel.key) private var levelRaw = CoverFXLevel.defaultLevel.rawValue
    @State private var source: LivingArtSource?
    @State private var loadedKey: String?
    @State private var idle = false
    @State private var hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
    /// The animation clock: effective time = now − epoch − paused, or frozen.
    @State private var epoch = Date()
    @State private var frozenAt: Double? = 0
    @State private var runningSince: Date?

    private typealias T = LivingArtTuning

    private var level: CoverFXLevel { CoverFXLevel(rawValue: levelRaw) ?? CoverFXLevel.defaultLevel }

    /// The shaders run only when everything agrees: playing, a still cover,
    /// effects on, the window visible and the app active (all folded into
    /// `backdropMotionAllowed` with Reduce Motion, Low Power Mode and Cover
    /// Art Motion), not hot, and someone at the computer.
    private var canAnimate: Bool { isPlaying && effects && motion && !hot && source != nil }
    private var running: Bool { canAnimate && !idle }

    private var effects: Bool { still && level != .off }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let half = CGSize(width: max(1, size.width / T.downscale), height: max(1, size.height / T.downscale))
            ZStack {
                Color.black
                if let source {
                    TimelineView(.animation(minimumInterval: 1 / T.fps, paused: !running)) { context in
                        let _ = running ? PowerDiagnostics.shared.note(.lockFrame) : ()
                        let t = frozenAt ?? context.date.timeIntervalSince(epoch)
                        LivingArtLayer(source: source, half: half, time: t, intensity: level.intensity,
                                       animated: effects,
                                       clearWidth: clearWidth / T.downscale)
                    }
                    .frame(width: half.width, height: half.height)
                    .scaleEffect(T.downscale, anchor: .topLeading)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .clipped()
                    .transition(.opacity)
                }
                LivingArtFinish(size: size, isPlaying: isPlaying)
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.8), value: loadedKey)
        .task(id: key) { await load() }
        .onAppear { setClock(running) }
        .onDisappear { setClock(false) }
        .onChange(of: running) { _, now in setClock(now) }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: RunLoop.main)) { _ in
            hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        }
        #if os(macOS)
        .task(id: canAnimate) { await watchIdle() }
        #endif
    }

    private var key: String {
        guard let entry else { return "none" }
        return "\(entry.id)|\(entry.thumbnailUrl ?? "")|\(entry.artworkData?.count ?? 0)"
    }

    // MARK: State

    private func setClock(_ running: Bool) {
        let now = Date()
        if running {
            if let frozenAt { epoch = now.addingTimeInterval(-frozenAt) }
            frozenAt = nil
            runningSince = now
        } else {
            if frozenAt == nil { frozenAt = now.timeIntervalSince(epoch) }
            if let since = runningSince {
                PowerDiagnostics.shared.note(.lockActiveMs, count: Int(now.timeIntervalSince(since) * 1000))
            }
            runningSince = nil
        }
    }

    #if os(macOS)
    /// Input can only postpone the idle deadline. Keep the 5 s resume check.
    private func watchIdle() async {
        guard canAnimate else { idle = false; return }
        while !Task.isCancelled {
            let any = CGEventType(rawValue: ~0)!
            let seconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
            let nowIdle = seconds >= T.idleAfter
            if nowIdle != idle { idle = nowIdle }
            try? await Task.sleep(for: .seconds(nowIdle ? 5 : max(1, T.idleAfter - seconds)))
        }
    }
    #endif

    private func load() async {
        guard let entry, loadedKey != key else { return }
        let wanted = key
        var cg: CGImage?
        if let data = entry.artworkData {
            cg = await Task.detached(priority: .utility) { LivingArtGrain.decode(data, maxPixels: 720) }.value
        } else if let url = entry.thumbnailUrl,
                  let image = await ArtworkCache.shared.load(SharedArtwork.sized(url, 720) ?? url) {
            #if os(macOS)
            cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #else
            cg = image.cgImage
            #endif
        }
        guard !Task.isCancelled, let cg else { return }
        let seed = entry.id
        let analysed = await Task.detached(priority: .utility) { LivingArtSource.analyse(cg, seed: seed) }.value
        guard !Task.isCancelled, wanted == key else { return }
        source = analysed
        loadedKey = wanted
        LockScreenPalette.shared.update(analysed.tint)
    }
}

