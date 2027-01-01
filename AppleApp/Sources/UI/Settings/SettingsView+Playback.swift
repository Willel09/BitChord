import SwiftUI
import BitChordShared
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// Playback: the Transitions group (Crossfade, Automix and its timing, Skip
// Silence), then the rest of playback.
extension SettingsView {
    func buildPlaybackRows(_ rows: inout SettingsRows) {
        #if os(macOS)
        rows.row("Single-Click to Play", "single click", "double click", "mouse", "song", "select") {
            SettingsToggleLine(
                glyph: .singleClick,
                title: String(localized: "Single-Click to Play"),
                subtitle: String(localized: "Play songs with a single click"),
                isOn: $singleClickToPlay
            )
        }
        #endif

        // MARK: Transitions — crossfade, Automix and silence trimming sit
        // together because they all shape the seam between one track and the
        // next. Crossfade stays adjustable whether or not Automix is on: Automix
        // picks musical timing per track, and this slider is the fallback blend
        // for tracks it has not analyzed, or the manual blend when Automix is off.

        rows.row("Crossfade", "crossfade", "fade", "timing", "transition", "automix", "silence",
                 "blend", "gapless", "cross fade", "fade length", "transition timing") {
            VStack(alignment: .leading, spacing: 6) {
                SettingsSliderRow(glyph: .crossfade, title: String(localized: "Crossfade"),
                    subtitle: crossfadeSubtitle,
                    valueText: crossfade == 0 ? String(localized: "Off") : "\(crossfade)s",
                    value: Binding(get: { Double(crossfade) }, set: { crossfade = Int($0.rounded()) }),
                    range: 0...12, step: 1)
                    .disabled(controller.settingsAudioReadout.processingBypass != nil)
                if let reason = controller.settingsAudioReadout.processingBypass {
                    Text(reason).font(.footnote).foregroundStyle(DS.Palette.textSubdued)
                }
            }
        }
        rows.row("Automix", "automix", "blend", "transition", "beat", "model", "timing", "crossfade",
                 "overheating", "lag", "smart fade", "auto fade") {
            SettingsToggleLine(
                glyph: .automix,
                title: String(localized: "Automix [Beta]"),
                subtitle: automixSubtitle,
                isOn: $automix
            )
        }
        rows.child("Phrase Length", "automix", "phrase", "bars", "adaptive", "8 bars", "16 bars",
                 "transition", "timing") {
            Picker("Phrase Length", selection: Binding(
                get: { controller.automixPhraseBars },
                set: { controller.setAutomixPhraseBars($0) }
            )) {
                Text("Adaptive").tag(0)
                Text("8 bars").tag(8)
                Text("16 bars").tag(16)
            }
            .disabled(!automix)
            .accessibilityHint(automix ? "Choose the phrase length for AutoMix effects" : "Enable Automix to use phrase timing")
            if !automix { Text("Inactive · enable Automix to use phrase timing.").font(.footnote).foregroundStyle(DS.Palette.textSubdued) }
        }
        rows.child("Smart Sequencing", "sequence", "order", "suggestions", "autoplay", "transition", "shuffle",
                 "automix") {
            SettingsToggleLine(
                glyph: .smartSequence,
                title: "Smart Sequencing",
                subtitle: automix ? "Orders upcoming tracks for smooth transitions" : "Enable Automix to use",
                isOn: $automixSequence
            ).disabled(!automix)
        }
        rows.child("Mix on Skip", "skip", "next", "transition", "beat", "automix", "crossfade") {
            SettingsToggleLine(
                glyph: .mixOnSkip,
                title: "Mix on Skip",
                subtitle: automix ? "Blends into the next track on skip" : "Enable Automix to use",
                isOn: Binding(
                    get: { controller.automixOnSkipEnabled },
                    set: { controller.setAutomixOnSkipEnabled($0) }
                )
            ).disabled(!automix)
        }
        rows.child("LoopMix", "loopmix", "loop mix", "loop", "instrumental", "beat-matched", "beatmatch",
                 "automix", "transition", "dj") {
            SettingsToggleLine(
                glyph: .loopMix,
                title: "LoopMix",
                subtitle: automix
                    ? "Beat-matched instrumental loop transitions between compatible tracks"
                    : "Enable Automix to use",
                isOn: Binding(
                    get: { controller.automixLoopMixEnabled },
                    set: { controller.setAutomixLoopmixEnabled($0) }
                )
            )
            .disabled(!automix)
            .accessibilityHint(
                automix
                    ? "Allows Automix to transition between compatible tracks by beat-matching their instrumental loops"
                    : "Enable Automix to use LoopMix"
            )
            if !automix { Text("Inactive · enable Automix to use LoopMix.").font(.footnote).foregroundStyle(DS.Palette.textSubdued) }
        }
        rows.row("Shuffle Mode", "shuffle", "random", "fewer repeats", "standard", "repeat", "order") {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Shuffle Mode", selection: Binding(
                    get: { ShuffleMode.current },
                    set: { ShuffleMode.current = $0 }
                )) {
                    ForEach(ShuffleMode.allCases) { Text($0.title).tag($0) }
                }
                Text("Fewer Repeats picks the shuffle that replays recently heard tracks the latest. Standard is a random order that spreads each artist out.")
                    .font(.footnote).foregroundStyle(DS.Palette.textSubdued)
            }
        }
        rows.row("Skip Silence", "silence", "skip silence", "silence trimming", "gaps", "trim", "crossfade",
                 "transition", "automix", "dead air") {
            SettingsToggleLine(
                glyph: .skipSilence,
                title: String(localized: "Skip Silence"),
                subtitle: skipSilenceSubtitle,
                isOn: $skipSilence
            )
        }
        rows.row("Trim Leading and Trailing Silence", "silence", "trim", "edges", "gap", "crossfade",
                 "transition", "leading", "trailing") {
            Toggle("Trim Leading and Trailing Silence", isOn: $trimEdges)
                .onChange(of: trimEdges) { _, value in
                    PlatformSettings.shared.putBoolean(key: "trim_edge_silence", value: value)
                    controller.refreshPlaybackRegions()
                }
        }
        rows.row("Skip Non-Music Segments", "non-music", "segments", "skit", "intro", "podcast", "silence") {
            Toggle("Skip Non-Music Segments", isOn: $skipNonMusic)
                .onChange(of: skipNonMusic) { _, value in
                    PlatformSettings.shared.putBoolean(key: "skip_non_music", value: value)
                    controller.refreshPlaybackRegions()
                }
        }
        rows.child("Non-music Segments", "automix", "boundaries", "segments") {
            Text("Non-music segments and audible boundaries are always used by Automix.")
                .font(.caption).foregroundStyle(DS.Palette.textSubdued)
        }

        // MARK: Rest of playback

        rows.row("Show Music Videos", "video", "music video", "clip", "picture", "avc", "mv") {
            SettingsToggleLine(
                glyph: .video,
                title: String(localized: "Show Music Videos"),
                subtitle: String(localized: "Shows music videos in the player"),
                isOn: $showMusicVideos
            )
        }
        rows.child("Play Music Videos over Cellular", "video", "cellular", "mobile data") {
            SettingsSubToggle(title: "Play Music Videos over Cellular", isOn: $videoOverCellular).disabled(!showMusicVideos)
            if !showMusicVideos { Text("Inactive · Show Music Videos is off.").font(.footnote).foregroundStyle(DS.Palette.textSubdued) }
        }
        rows.row("Diagnostic Reports", "debug", "log", "report", "diagnostics") {
            PushLink("Diagnostic Reports") { DiagnosticReportsView() }
        }
        rows.row("Playback Speed", "speed", "tempo", "rate", "pitch", "slow", "fast") {
            SettingsSliderRow(
                glyph: .speed,
                title: String(localized: "Playback Speed"),
                subtitle: String(localized: "Adjusts speed without changing pitch"),
                valueText: String(format: "%.2fx", playbackSpeed),
                value: $playbackSpeed,
                range: 0.5...2.0,
                step: 0.05
            )
        }
        rows.row("Best Part", "best part", "skip", "replay", "heatmap", "most replayed", "chorus") {
            SettingsToggleLine(
                glyph: .bestPart,
                title: String(localized: "Best Part button"),
                subtitle: String(localized: "Skips to the most-replayed part"),
                isOn: Binding(
                    get: { bestPartEnabled },
                    set: { bestPartEnabled = $0; controller.setBestPartEnabled($0) }
                )
            )
        }
#if os(iOS)
        rows.row("Play Alongside Other Apps", "mix", "other apps", "background audio", "interrupt") {
            SettingsToggleLine(
                glyph: .musicOnly,
                title: String(localized: "Play Alongside Other Apps"),
                subtitle: String(localized: "Mixes with other apps' audio · hides Lock Screen controls"),
                isOn: Binding(
                    get: { controller.mixWithOtherAudio },
                    set: { controller.setMixWithOtherAudio($0) }
                )
            )
        }
#endif
        rows.row("Show Stats for Nerds", "nerds", "stats", "codec", "bitrate", "sample rate") {
            SettingsToggleLine(
                glyph: .nerd,
                title: String(localized: "Show Stats for Nerds"),
                subtitle: String(localized: "Codec, bitrate and sample rate on the player"),
                isOn: $nerdStats
            )
        }
        rows.row("Stop Converting Video Songs to Audio", "video", "music video", "convert", "audio") {
            SettingsToggleLine(
                glyph: .videoKeep,
                title: String(localized: "Stop Converting Video Songs to Audio"),
                subtitle: String(localized: "Keeps video uploads as video"),
                isOn: Binding(
                    get: { !convertVideo },
                    set: { convertVideo = !$0 }
                )
            )
        }
        rows.row("Prefer Music Only", "music video", "video", "catalogue", "upload") {
            SettingsToggleLine(
                glyph: .musicOnly,
                title: String(localized: "Prefer Music Only"),
                subtitle: String(localized: "Prefers catalogue audio over video uploads"),
                isOn: $preferMusicOnly
            )
        }
        rows.row("Offline Playback", "offline", "saved audio", "downloaded", "device only", "airplane mode") {
            SettingsToggleLine(
                glyph: .download,
                title: String(localized: "Offline Playback"),
                subtitle: String(localized: "Plays downloaded tracks only"),
                isOn: Binding(
                    get: { OfflinePlaybackPolicy.isEnabled },
                    set: { enabled in
                        OfflinePlaybackPolicy.setEnabled(enabled)
                        if enabled { controller.offlinePlaybackEnabled() }
                    }
                )
            )
        }
    }

    /// What the Crossfade slider says, adaptive to whether Automix is on.
    ///
    /// The slider is never disabled by Automix: the two settings answer
    /// different questions. Automix chooses *when* to blend from each track's
    /// musical timing; Crossfade sets *how long* the blend lasts when Automix
    /// is off, or when a track has not been analyzed and Automix falls back.
    private var crossfadeSubtitle: String {
        if let bypass = controller.settingsAudioReadout.processingBypass {
            return String(localized: "Inactive: \(bypass)")
        }
        if automix {
            if crossfade == 0 {
                return String(localized: "Automix times transitions. At 0s, unanalyzed tracks cut gapless.")
            }
            return String(localized: "Automix times transitions; this sets the \(crossfade)s fallback blend.")
        }
        if crossfade == 0 {
            return String(localized: "Off: gapless playback. Raise to blend tracks.")
        }
        return String(localized: "Blends \(crossfade)s between tracks.")
    }

    /// What the Skip Silence row says, adaptive to the sound mode and to how it
    /// interacts with the transition settings around it.
    private var skipSilenceSubtitle: String {
        if controller.soundMode == "TRANSPARENT" {
            return String(localized: "Inactive in Transparent mode. Choose Enhanced.")
        }
        if controller.soundMode == "DYNAMIC" {
            return String(localized: "Inactive in Dynamic mode. Choose Enhanced.")
        }
        if let bypass = controller.settingsAudioReadout.processingBypass {
            return String(localized: "Inactive: \(bypass)")
        }
        if skipSilence {
            return String(localized: "Trims dead air before transitions.")
        }
        return String(localized: "Trims silence gaps before transitions.")
    }

    private var automixSubtitle: String {
        if let bypass = controller.settingsAudioReadout.processingBypass { return String(localized: "Inactive: ") + bypass }
        guard automix else { return String(localized: "Blends transitions automatically when enabled.") }
        if AutomixModelStore.shared.beatAvailable { return String(localized: "Blends transitions from each track's timing.") }
        return String(localized: "Uses tempo analysis. Install the beat model under Advanced.")
    }

    func buildAutomixAdvancedRows(_ rows: inout SettingsRows) {
        rows.row("Automix Performance", "cpu", "threads", "analysis", "budget", "efficient", "balanced", "performance", "battery") {
            PushLink {
                AutomixPerformancePage(selection: $automixPerf)
            } label: {
                SettingsLine(
                    glyph: .cpu,
                    title: "Automix Performance",
                    subtitle: String(localized: "Up to \(controller.automixInferenceThreads) inference workers")
                ) {
                    Text(Self.automixPerfLabel(automixPerf))
                        .foregroundStyle(DS.Palette.textSubdued)
                }
            }
        }
        rows.row("Automix Models", "models", "model", "onnx", "beat", "downbeat", "vocal", "install", "download models") {
            PushLink {
                AutomixModelsPage()
            } label: {
                SettingsLine(
                    glyph: .models,
                    title: String(localized: "Automix Models"),
                    subtitle: Self.automixModelsSubtitle
                ) {
                    EmptyView()
                }
            }
        }
    }

    private static func automixPerfLabel(_ mode: String) -> String {
        switch mode {
        case "EFFICIENT": return String(localized: "Efficient")
        case "PERFORMANCE": return String(localized: "Performance")
        default: return String(localized: "Balanced")
        }
    }

    /// What the Automix Models row says without opening it.
    ///
    /// State rather than instruction: "Not installed" is the fact, and the row's
    /// destination is where the action is — a subtitle that also shouts "tap here"
    /// is a settings row pretending to be a button.
    private static var automixModelsSubtitle: String {
        let store = AutomixModelStore.shared
        if store.isUsingPreviousGraph(.beat) || store.isUsingPreviousGraph(.beatCoreML) || store.isUsingPreviousGraph(.vocals) {
            return String(localized: "Update available. Using previous version, \(AutomixModelStore.bytes(store.totalBytesOnDisk)) on disk")
        }
        let beat = store.status(of: .beat).isInstalled
        let vocals = store.status(of: .vocals).isInstalled
        let accelerated = store.status(of: .beatCoreML).isInstalled
        switch (beat, vocals) {
        case (true, true):
            if accelerated {
                return String(localized: "All models installed, Core ML accelerated, \(AutomixModelStore.bytes(store.totalBytesOnDisk)) on disk")
            }
            return String(localized: "All models installed, \(AutomixModelStore.bytes(store.totalBytesOnDisk)) on disk")
        case (true, false):
            if accelerated {
                return String(localized: "Beat model installed with Core ML. Add vocals for clash avoidance.")
            }
            return String(localized: "Beat model installed. Add vocals for clash avoidance.")
        case (false, true):
            return String(localized: "Vocal model installed. Automix uses tempo analysis.")
        case (false, false):
            return String(localized: "Not installed. Automix uses tempo analysis.")
        }
    }

    // MARK: - Appearance
}
