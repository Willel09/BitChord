import SwiftUI
import BitChordShared
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// Appearance and performance.
extension SettingsView {
    func buildAppearanceRows(_ rows: inout SettingsRows) {
        rows.row("App icon", "icon", "app icon", "alternate icon", "home screen icon", "dock icon") {
            AppIconPicker()
                .padding(.vertical, 4)
        }
        rows.row("Appearance", "theme", "dark mode", "light mode", "colour", "color", "system", "accent", "tint") {
            VStack(alignment: .leading, spacing: 10) {
                SettingsLine(glyph: .theme, title: "Appearance") { EmptyView() }
                Picker("Appearance", selection: $theme) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.leading, 41)
            }
            .padding(.vertical, 4)
        }
        rows.row("Reduce Animation", "reduce motion", "animation", "gradient", "drift") {
            SettingsToggleLine(
                glyph: .reduceMotion,
                title: String(localized: "Reduce Animation"),
                subtitle: String(localized: "Freezes the player gradient"),
                isOn: $reduceAnimation
            )
        }
        rows.row("Reduce Dynamic Blur", "reduce transparency", "dynamic blur", "blur", "glass", "frosted",
                 "transparency", "contrast") {
            SettingsToggleLine(
                glyph: .reduceBlur,
                title: String(localized: "Reduce Dynamic Blur"),
                subtitle: String(localized: "Uses solid fills instead of frosted glass"),
                isOn: $reduceBlur
            )
        }
        rows.row("Full-Screen Cover Art", "artwork", "full bleed", "cover", "sleeve", "art") {
            SettingsToggleLine(
                glyph: .fullBleed,
                title: String(localized: "Full-Screen Cover Art"),
                subtitle: String(localized: "Extends artwork to screen edges"),
                isOn: $fullBleed
            )
        }
        rows.row("Cover Art Motion", "motion", "animation", "cover art", "artwork", "swipe", "spring", "backdrop") {
            CoverArtMotionToggle()
        }
        rows.row("Cover Art Effects", "effects", "sheen", "light", "drift", "cover art", "living") {
            CoverArtEffectsPicker()
        }
        rows.row("Legacy Mesh Gradient", "mesh", "gradient", "backdrop", "wash", "background") {
            SettingsToggleLine(
                glyph: .mesh,
                title: String(localized: "Legacy Mesh Gradient"),
                subtitle: String(localized: "Single-wash backdrop instead of artwork colors"),
                isOn: $legacyMesh
            )
        }
        rows.row("Animated Cover Art", "canvas", "animated", "cover art", "video", "motion") {
            SettingsToggleLine(
                glyph: .canvas,
                title: String(localized: "Animated Cover Art"),
                subtitle: String(localized: "Plays looping video artwork"),
                isOn: $canvas
            )
        }
        if canvas {
            rows.row("Play Animated Cover over Cellular", "canvas", "cellular", "mobile data", "animated") {
                SettingsSubToggle(title: "Play Animated Cover over Cellular", isOn: $canvasCellular)
            }
        }
        rows.row("Artist Signatures", "artist", "signature", "wikimedia", "commons", "url", "logo") {
            VStack(alignment: .leading, spacing: 8) {
                SettingsToggleLine(
                    glyph: .artistSignature,
                    title: String(localized: "Artist Signatures"),
                    subtitle: String(localized: "Shows artist signatures from Wikimedia"),
                    isOn: Binding(
                        get: { artistSignatures },
                        set: { value in
                            artistSignatures = value
                            AppSettings.shared.setArtistSignaturesEnabled(value: value)
                        }
                    )
                )
                if artistSignatures {
                    TextField("Wikimedia URL (optional)", text: Binding(
                        get: { artistSignaturesWikimediaUrl },
                        set: { value in
                            artistSignaturesWikimediaUrl = value
                            AppSettings.shared.setArtistSignaturesWikimediaUrl(value: value)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.footnote)
                    Text("Leave blank to use Wikimedia Commons by default.")
                        .font(.caption)
                        .foregroundStyle(DS.Palette.textSubdued)
                        .padding(.leading, 41)
                }
            }
        }
        rows.row("Synced Lyrics", "lyrics", "synced", "karaoke", "words") {
            SettingsToggleLine(
                glyph: .lyrics,
                title: String(localized: "Synced Lyrics"),
                subtitle: String(localized: "Highlights words as they're sung"),
                isOn: $syncedLyrics
            )
        }
        rows.row("Lyrics on Player", "lyrics", "inline", "player", "line", "hide") {
            SettingsToggleLine(
                glyph: .lyricsPlayer,
                title: String(localized: "Lyrics on Player"),
                subtitle: String(localized: "Shows the current lyric line"),
                isOn: $playerLyricLine
            )
        }
        rows.row("Hide Lyrics Preview", "lyrics", "preview", "hide", "strip", "sung") {
            SettingsToggleLine(
                glyph: .lyricsPreview,
                title: String(localized: "Hide Lyrics Preview"),
                subtitle: String(localized: "Hides the sung line under the track title"),
                isOn: Binding(
                    get: { PlatformSettings.shared.getBoolean(key: "hide_lyrics_preview", default: false) },
                    set: { PlatformSettings.shared.putBoolean(key: "hide_lyrics_preview", value: $0) }
                )
            )
        }
        rows.row("Keep Screen Awake", "keep awake", "screen", "awake", "idle", "timeout", "display") {
            SettingsToggleLine(
                glyph: .performance,
                title: String(localized: "Keep Screen Awake"),
                subtitle: String(localized: "Prevents the display from sleeping while the player is open"),
                isOn: Binding(
                    get: { PlatformSettings.shared.getBoolean(key: "keep_screen_on", default: false) },
                    set: { PlatformSettings.shared.putBoolean(key: "keep_screen_on", value: $0) }
                )
            )
        }
        rows.row("Show Total Duration", "time", "duration", "remaining", "elapsed", "total", "timestamp") {
            SettingsToggleLine(
                glyph: .totalDuration,
                title: String(localized: "Show Total Duration"),
                subtitle: String(localized: "Shows total track length instead of remaining time"),
                isOn: Binding(
                    get: { PlatformSettings.shared.getBoolean(key: "show_total_duration", default: false) },
                    set: { PlatformSettings.shared.putBoolean(key: "show_total_duration", value: $0) }
                )
            )
        }
        if syncedLyrics {
            rows.row("Blur Unfocused Lyrics", "blur", "lyrics", "focus") {
                SettingsToggleLine(glyph: .lyricsBlur, title: String(localized: "Blur Unfocused Lyrics"),
                                   subtitle: String(localized: "Softens unfocused lyric lines"), isOn: $lyricsBlur)
            }
            rows.row("Translation Language", "translation", "language", "romanize", "lyrics") {
                PushLink {
                    TranslationPreferenceView(selection: $translationLanguage, translator: controller.lyricsTranslator)
                } label: {
                    SettingsLine(glyph: .translationLanguage, title: String(localized: "Translation Language"),
                                 subtitle: translationLanguage.isEmpty ? String(localized: "Follow the app language") : (Locale.current.localizedString(forIdentifier: translationLanguage) ?? translationLanguage)) { EmptyView() }
                }
            }
            rows.row("Prefer Word-Synced Lyrics", "syllable", "word", "synced", "lyrics", "timing") {
                SettingsToggleLine(
                    glyph: .wordSynced,
                    title: String(localized: "Prefer Word-Synced Lyrics"),
                    subtitle: String(localized: "Prefers word-synced timings"),
                    isOn: $syllableSync
                )
            }
            rows.row("Lyrics Sources", "lyrics", "sources", "provider", "paxsenix", "api key", "lrc", "translation") {
                PushLink {
                    LyricsSourcesView(selection: $lyricsSources, order: $lyricsSourceOrder, syllableSync: $syllableSync)
                } label: {
                    SettingsLine(
                        glyph: .lyricsSources,
                        title: String(localized: "Lyrics Sources"),
                        subtitle: LyricsSourceOption.summary(lyricsSources)
                    ) {
                        EmptyView()
                    }
                }
            }
        }
        #if os(macOS)
        rows.row("Show Player in Menu Bar", "menu bar", "player", "status bar", "extra") {
            Toggle("Show Player in Menu Bar", isOn: $menuBarPlayer)
        }
        #endif
    }

    // MARK: - Performance

    func buildPerformanceRows(_ rows: inout SettingsRows) {
        rows.row("High Performance Mode", "performance", "refresh rate", "hz", "promotion", "battery", "smooth") {
            Toggle(isOn: Binding(
                get: { highPerf },
                set: { enabled in
                    // Turning it on is the consequential direction — a sustained
                    // high refresh rate costs real battery — so that way goes
                    // through the warning first. Turning it off just stops.
                    if enabled { showPerfWarning = true } else { highPerf = false }
                }
            )) {
                SettingsLine(
                    glyph: .performance,
                    title: "High Performance Mode",
                    subtitle: highPerf
                        ? "Holding \(refreshRate) Hz"
                        : "Sustains a high refresh rate"
                ) {
                    EmptyView()
                }
            }
            .padding(.vertical, 2)
        }
        if highPerf {
            rows.row("Refresh Rate", "frame rate", "hz", "display", "performance") {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsLine(glyph: .refreshRate, title: "Refresh Rate") { EmptyView() }
                    Picker("Refresh Rate", selection: $refreshRate) {
                        ForEach(PerformanceTuner.supportedRates, id: \.self) { rate in
                            Text("\(rate) Hz").tag(rate)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(.leading, 41)
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Local music
}

/// Settings ▸ Appearance ▸ Cover Art Motion: the player's art spring, slide
/// and moving backdrop. Stored straight in PlatformSettings' defaults so the
/// player, which observes the same key, follows it live.
private struct CoverArtMotionToggle: View {
    @AppStorage(PlayerArtMotion.enabledKey) private var enabled = true

    var body: some View {
        SettingsToggleLine(
            glyph: .canvas,
            title: String(localized: "Cover Art Motion"),
            subtitle: String(localized: "Springs, slides and a moving backdrop in the player"),
            isOn: $enabled
        )
    }
}

private struct CoverArtEffectsPicker: View {
    @AppStorage(CoverFXLevel.key) private var level = CoverFXLevel.defaultLevel.rawValue
    @AppStorage(PlayerArtMotion.enabledKey) private var motion = true

    var body: some View {
        SettingsLine(
            glyph: .canvas,
            title: "Cover Art Effects",
            subtitle: "Slow light and drift on still covers"
        ) {
            Picker("Cover Art Effects", selection: $level) {
                ForEach(CoverFXLevel.allCases) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
        }
        .disabled(!motion)
        .opacity(motion ? 1 : 0.5)
    }
}
