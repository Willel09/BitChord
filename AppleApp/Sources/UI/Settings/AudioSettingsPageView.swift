import SwiftUI
import BitChordShared

/// Bind to the owning Settings screen so the existing persistence path stays authoritative.
struct AudioSettingsPreferences: DynamicProperty {
    @Binding var wifiQuality: String
    @Binding var cellQuality: String
    @Binding var ytmCodecPreference: String
    @Binding var outputPcm: String
    @Binding var matchSourceRate: Bool
    @Binding var bitPerfect: Bool
    @Binding var preferUsbDac: Bool
    @Binding var loudness: Bool
    @Binding var loudnessMode: String
    @Binding var loudnessOffOnSpeaker: Bool
    @Binding var spatial: Bool
    @Binding var dolbyAtmos: Bool
}

struct AudioSettingsPageView: View {
    @Environment(\.playbackMotionAllowed) private var liveReadouts
    let page: AudioSettingsPage
    var preferences: AudioSettingsPreferences
    var focus: AudioSettingsItem? = nil
    @Environment(PlaybackController.self) private var controller
    @State private var showingPipeline = false
    @State private var qualityApplyNotice: String?

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section {
                    ForEach(AudioSettingsItem.allCases.filter { $0.page == page }) { item in
                        itemView(item).id(item)
                    }
                } header: {
                    Text(page.title)
                        .scaledFont(size: 15, weight: .bold, relativeTo: .subheadline)
                        .foregroundStyle(DS.Palette.textPrimary)
                        .textCase(nil)
                } footer: {
                    Text(footer)
                }
                if page == .source {
                    Section {
                        itemView(.requested)
                        itemView(.decoded)
                        Button {
                            controller.applySavedQualityToCurrentTrack()
                            qualityApplyNotice = OfflinePlaybackPolicy.isEnabled
                                ? String(localized: "Turn off Offline Playback before resolving a new stream.")
                                : String(localized: "Applying the saved quality at the current position. Playback intent is preserved.")
                        } label: {
                            Label("Apply to Current Track", systemImage: "arrow.clockwise")
                        }
                        .disabled(controller.current == nil || controller.current?.isLocal == true)
                        if let qualityApplyNotice { note(qualityApplyNotice) }
                        PushLink {
                            AudioSettingsPageView(page: .output, preferences: preferences)
                        } label: {
                            Label("View Current Output", systemImage: "hifispeaker")
                        }
                    } header: {
                        Text("Current Track")
                            .scaledFont(size: 15, weight: .bold, relativeTo: .subheadline)
                            .foregroundStyle(DS.Palette.textPrimary)
                            .textCase(nil)
                    } footer: {
                        Text("New stream requests use your saved preference. Already loaded or queued audio may keep its current format.")
                    }
                }
            }
            .formStyle(.grouped)
            #if os(iOS)
            .scrollContentBackground(.hidden)
            .background(DS.Palette.base)
            #endif
            .tint(DS.Palette.accent)
            .navigationTitle(page.title)
            .onAppear {
                if let focus {
                    Task { @MainActor in
                        await Task.yield()
                        proxy.scrollTo(focus, anchor: .center)
                    }
                }
            }
            .sheet(isPresented: $showingPipeline) {
                NavigationStack {
                    AudioPipelineSheet()
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { showingPipeline = false }
                            }
                        }
                }
            }
        }
    }

    private var metered: Bool { NetworkQuality.shared.metered }
    private var loaded: Bool {
        guard let id = controller.current?.id else { return false }
        return controller.engineLoadedId == id
    }
    private var readout: AudioSettingsReadout { controller.settingsAudioReadout }
    private var footer: String {
        switch page {
        case .source: return String(localized: "Low caps streams at 64 kbps and Medium at 128 kbps. The source must provide a known format within the cap; otherwise a track may be unavailable. Highest Available prefers lossless and Hi-Res when supplied, with fallback to available audio. Downloads have their own quality setting.")
        case .processing: return String(localized: "Preferences stay saved when an effect cannot run. The status under each option describes the current audio path. Playback speed and transitions remain under Playback.")
        case .output: return String(localized: "Decoded source quality and device output are different stages. Bluetooth may compress a lossless source. Unknown values stay unreported until playback measures them.")
        case .technical: return String(localized: "These preferences affect the device output, not the quality supplied by an addon. The operating system and connected hardware determine which formats are available.")
        }
    }

    @ViewBuilder private func itemView(_ item: AudioSettingsItem) -> some View {
        switch item {
        case .sources:
            PushLink { SourcesView() } label: {
                SettingsLine(glyph: .sources, title: item.title, subtitle: String(localized: "Where audio comes from, and in what order")) { EmptyView() }
            }
        case .wifi:
            qualityPicker(item.title, selection: preferences.$wifiQuality, inUse: !metered)
        case .cellular:
            qualityPicker(item.title, selection: preferences.$cellQuality, inUse: metered)
        case .ytmCodec:
            VStack(alignment: .leading, spacing: 6) {
                Picker(item.title, selection: preferences.$ytmCodecPreference) {
                    Text("Auto").tag("AUTO")
                    Text("Opus").tag("OPUS")
                    Text("AAC").tag("AAC")
                }
                .pickerStyle(.segmented)
                note(String(localized: "Auto picks the highest-bitrate rendition within the connection's data budget, preferring Opus on a tie. Opus and AAC pin the codec family. The data ceiling always wins over the codec choice."))
            }
        case .soundMode:
            VStack(alignment: .leading, spacing: 6) {
                Picker(item.title, selection: Binding(get: { controller.soundMode }, set: { controller.updateSoundMode($0) })) {
                    Text("Transparent").tag("TRANSPARENT")
                    Text("Enhanced").tag("ENHANCED")
                    Text("Dynamic").tag("DYNAMIC")
                }
                .disabled(readout.processingBypass != nil)
                note(readout.processingBypass ?? {
                    switch controller.soundMode {
                    case "TRANSPARENT":
                        return String(localized: "Transparent preserves the recording. Normalization, speed and transitions retain their own preferences.")
                    case "DYNAMIC":
                        return String(localized: "Dynamic lifts quiet tracks by up to +3 dB and controls peaks with a per-deck compressor for fuller, consistent loudness.")
                    default:
                        return readout.stageStatus("Enhanced clarity (4× exciter)")
                    }
                }())
            }
        case .clarityPreset:
            VStack(alignment: .leading, spacing: 6) {
                Picker(item.title, selection: Binding(get: { controller.clarityPreset }, set: { controller.updateClarity(preset: $0) })) {
                    Text("Reference").tag("REFERENCE")
                    Text("Speaker").tag("SPEAKER")
                    Text("Headphone").tag("HEADPHONE")
                    Text("DAC").tag("DAC")
                }.disabled(clarityUnavailable != nil)
                note(clarityUnavailable ?? readout.stageStatus("Enhanced clarity (4× exciter)"))
            }
        case .clarityMix:
            VStack(alignment: .leading, spacing: 6) {
                Text("Clarity Mix · \(Int(controller.clarityWet * 100))%")
                Slider(value: Binding(get: { controller.clarityWet }, set: { controller.updateClarity(wet: $0) }), in: 0...1)
                    .disabled(clarityUnavailable != nil)
                    .accessibilityLabel("Clarity Mix")
                note(clarityUnavailable ?? (controller.clarityWet == 0 ? String(localized: "Inactive · mix is set to zero.") : readout.stageStatus("Enhanced clarity (4× exciter)")))
            }
        case .normalization:
            VStack(alignment: .leading, spacing: 6) {
                SettingsToggleLine(glyph: .loudness, title: item.title, subtitle: String(localized: "Levels tracks to a consistent loudness"), isOn: preferences.$loudness)
                    .disabled(readout.processingBypass != nil)
                Picker("Normalization Mode", selection: preferences.$loudnessMode) {
                    Text("Track").tag("TRACK")
                    Text("Album").tag("ALBUM")
                }.pickerStyle(.segmented)
                    .disabled(!preferences.loudness || readout.processingBypass != nil)
                #if os(iOS)
                SettingsSubToggle(title: "Off on iPhone Speaker", isOn: preferences.$loudnessOffOnSpeaker)
                #endif
                note(normalizationStatus)
            }
        case .spatial:
            VStack(alignment: .leading, spacing: 6) {
                SettingsToggleLine(glyph: .spatial, title: item.title, subtitle: String(localized: "Stereo widening and head tracking"), isOn: preferences.$spatial)
                    .disabled(spatialUnavailable != nil)
                note(spatialUnavailable ?? (preferences.spatial ? readout.stageStatus("Spatial / head tracking") : String(localized: "Off · preference is disabled.")))
                note(String(localized: "Apple’s Spatial Audio, Headphone Accommodations and Adaptive Audio are managed in system settings."))
            }
        case .equalizer:
            VStack(alignment: .leading, spacing: 6) {
                PushLink { EqualizerView() } label: {
                    SettingsLine(glyph: .equalizer, title: item.title, subtitle: String(localized: "Ten-band EQ and tone controls")) { EmptyView() }
                }
                note(readout.processingBypass ?? {
                    if controller.soundMode == "TRANSPARENT" {
                        return String(localized: "Inactive in Transparent mode · choose Enhanced to hear your EQ settings.")
                    }
                    if controller.soundMode == "DYNAMIC" {
                        return String(localized: "Inactive in Dynamic mode · choose Enhanced to hear your EQ settings.")
                    }
                    return readout.stageStatus("Manual EQ / tone")
                }())
            }
        case .dolby:
            VStack(alignment: .leading, spacing: 6) {
                SettingsToggleLine(glyph: .dolby, title: item.title, subtitle: String(localized: "Prefer supported Dolby audio when a source supplies it"), isOn: preferences.$dolbyAtmos)
                    .disabled(!AppleDolbyRenderer.available)
                note(dolbyStatus)
            }
        case .requested:
            VStack(alignment: .leading, spacing: 6) {
                valueRow(item.title, "\(AudioQualityOption.label(metered ? preferences.cellQuality : preferences.wifiQuality, in: AudioQualityOption.stream)) · \(metered ? "Mobile Data" : "Wi-Fi")")
                if controller.current?.isLocal == true || controller.current.flatMap({ controller.resolvedOrigin[$0.id] }) == .local {
                    note(String(localized: "This track is a local file or saved download. Streaming quality does not change its stored format."))
                }
            }
        case .decoded:
            VStack(alignment: .leading, spacing: 6) {
                valueRow(String(localized: "Actual Source"), loaded ? controller.playbackSourceName ?? String(localized: "Not reported") : String(localized: "Not loaded"))
                valueRow(item.title, decodedFormat)
                if loaded, let id = controller.current?.id, let decision = controller.sourceDecisionNotes[id] { note(decision) }
            }
        case .device:
            TimelineView(.animation(minimumInterval: 1, paused: !liveReadouts)) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    valueRow(item.title, AudioRouteState.shared.name)
                    valueRow(String(localized: "Actual PCM Output"), outputFormat)
                    if !AudioRouteState.shared.carriesLossless {
                        note(String(localized: "Bluetooth compresses the device output. The source can still be FLAC or another lossless format."))
                    }
                }
            }
        case .activeProcessing:
            TimelineView(.animation(minimumInterval: 1, paused: !liveReadouts)) { _ in
                valueRow(item.title, processingStatus)
            }
        case .pipeline:
            Button { showingPipeline = true } label: {
                SettingsLine(glyph: .nerd, title: item.title, subtitle: String(localized: "Detailed measurements and source decisions")) { EmptyView() }
            }.buttonStyle(.plain)
        case .technical:
            PushLink { AudioSettingsPageView(page: .technical, preferences: preferences) } label: {
                SettingsLine(glyph: .precision, title: item.title, subtitle: AudioSettingsPage.technical.detail) { EmptyView() }
            }
        case .pcm:
            VStack(alignment: .leading, spacing: 6) {
                Picker(item.title, selection: preferences.$outputPcm) {
                    #if os(macOS)
                    Text("PCM 16").tag("PCM_16")
                    #endif
                    Text("Float 32").tag("FLOAT_32")
                }.pickerStyle(.segmented)
                .disabled(outputPrecisionIsFixed)
                #if os(iOS)
                note(String(localized: "iPhone and iPad use Float 32 for CoreAudio. PCM 16 is not selectable on iOS."))
                #else
                note(String(localized: "Requested \(AudioSettingsReadout.pcmLabel(preferences.outputPcm)). This does not add detail to the source recording."))
                #endif
                note(String(localized: "Actual output: \(outputFormat)"))
            }
        case .sampleRate:
            VStack(alignment: .leading, spacing: 6) {
                SettingsToggleLine(glyph: .matchSourceRate, title: item.title, subtitle: String(localized: "Request each track’s native rate from the output route"), isOn: preferences.$matchSourceRate)
                note(readout.sampleRateStatus(requested: preferences.matchSourceRate))
            }
        case .bitPerfect:
            #if os(macOS)
            VStack(alignment: .leading, spacing: 6) {
                SettingsToggleLine(glyph: .bitPerfect, title: item.title, subtitle: String(localized: "Request exclusive output for supported lossless stereo"), isOn: preferences.$bitPerfect)
                note(readout.bitPerfectStatus(requested: preferences.bitPerfect))
            }
            #else
            valueRow(item.title, String(localized: "Unavailable on iOS · exclusive integer PCM output is supported on Mac only."))
            #endif
        case .usb:
            VStack(alignment: .leading, spacing: 6) {
                SettingsToggleLine(glyph: .usbDac, title: item.title, subtitle: String(localized: "Prefer a supported USB device when opening audio output"), isOn: preferences.$preferUsbDac)
                note(AudioRouteState.shared.kind.lowercased().contains("usb") ? String(localized: "USB is the current route.") : String(localized: "No USB route is currently in use. This preference does not connect or unlock a DAC."))
            }
        }
    }

    private var dolbyStatus: String {
        guard AppleDolbyRenderer.available else { return String(localized: "Unavailable · this system does not support the Apple Dolby renderer.") }
        if controller.dolbyRenderer != nil { return String(localized: "Active · this track uses Apple’s Dolby renderer.") }
        return preferences.dolbyAtmos ? String(localized: "Requested · the current track is not using Apple’s Dolby renderer.") : String(localized: "Off · preference is disabled.")
    }
    private var processingStatus: String {
        if let bypass = readout.processingBypass { return bypass }
        guard loaded else { return String(localized: "Play a track to inspect processing.") }
        return readout.activeStages.isEmpty ? String(localized: "No processing stages reported.") : readout.activeStages.joined(separator: " · ")
    }
    private var outputPrecisionIsFixed: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }
    private var clarityUnavailable: String? {
        if let bypass = readout.processingBypass { return bypass }
        if controller.soundMode == "TRANSPARENT" { return String(localized: "Inactive in Transparent mode · choose Enhanced to use Clarity.") }
        if controller.soundMode == "DYNAMIC" { return String(localized: "Inactive in Dynamic mode · Dynamic is a loudness profile, not a tone colour. Choose Enhanced for Clarity.") }
        return nil
    }
    private var spatialUnavailable: String? {
        if let reason = readout.processingBypass { return reason }
        if AudioRouteState.shared.monoAudioEnabled { return String(localized: "Inactive while system Mono Audio is enabled.") }
        if AudioRouteState.shared.systemSpatialEnabled == true { return String(localized: "Inactive while Apple’s Spatial Audio is enabled, to avoid processing twice.") }
        if controller.soundMode == "TRANSPARENT" { return String(localized: "Inactive in Transparent mode · choose Enhanced to use this effect.") }
        if controller.soundMode == "DYNAMIC" { return String(localized: "Inactive in Dynamic mode · choose Enhanced to use this effect.") }
        return nil
    }
    private var normalizationStatus: String {
        if let reason = readout.processingBypass { return reason }
        guard preferences.loudness else { return String(localized: "Off · choose Track or Album after enabling normalization.") }
        #if os(iOS)
        if preferences.loudnessOffOnSpeaker && AudioRouteState.shared.kind == "Speaker" {
            return String(localized: "Requested \(catalogText(preferences.loudnessMode.capitalized)) · inactive on the iPhone speaker because Off on iPhone Speaker is enabled.")
        }
        #endif
        return String(localized: "Requested \(catalogText(preferences.loudnessMode.capitalized)) · \(readout.stageStatus("Normalization"))")
    }
    private var decodedFormat: String {
        guard loaded else { return String(localized: "Play a track to measure its format.") }
        if controller.dolbyRenderer != nil { return String(localized: "Apple Dolby renderer · PCM decoder measurements do not apply.") }
        guard let stats = controller.nerd else { return String(localized: "Waiting for decoder measurements.") }
        var values: [String] = []
        if !stats.codec.isEmpty { values.append(stats.codec) }
        if stats.kbps > 0 { values.append("\(stats.kbps) kbps") }
        if stats.bitDepth > 0 { values.append("\(stats.bitDepth)-bit") }
        if stats.sampleRate > 0 { values.append("\(stats.sampleRate) Hz") }
        if stats.channels > 0 { values.append("\(stats.channels) ch") }
        return values.isEmpty ? String(localized: "Not reported") : values.joined(separator: " · ")
    }
    private var outputFormat: String {
        guard loaded else { return String(localized: "Not open for the selected track.") }
        if controller.dolbyRenderer != nil { return String(localized: "Managed by Apple’s renderer; native PCM format is not reported.") }
        let device = controller.outputDevice
        guard device.started else { return String(localized: "Waiting for output.") }
        return "\(AudioSettingsReadout.pcmLabel(device.sampleFormat)) · \(device.sampleRate) Hz · \(device.channels) ch"
    }
    private func qualityPicker(_ title: String, selection: Binding<String>, inUse: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(title, selection: selection) {
                ForEach(AudioQualityOption.stream) { option in Text(option.title).tag(option.id) }
            }
            note("\(inUse ? String(localized: "In use on this connection") : String(localized: "Saved for this connection")) · \(AudioQualityOption.stream.first { $0.id == selection.wrappedValue }?.detail ?? selection.wrappedValue)")
        }
    }
    private func valueRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline.weight(.medium))
            Text(value).foregroundStyle(DS.Palette.textSubdued).textSelection(.enabled)
        }
    }
    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(DS.Palette.textSubdued).fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor extension PlaybackController {
    var settingsAudioReadout: AudioSettingsReadout {
        let loaded = current != nil && current?.id == engineLoadedId
        let device = outputDevice
        return AudioSettingsReadout(loaded: loaded, appleRenderer: dolbyRenderer != nil,
            outputStarted: device.started, sourceRate: loaded ? nerd?.sampleRate ?? 0 : 0,
            outputRate: device.sampleRate, outputFormat: device.sampleFormat,
            bitPerfectActive: device.bitPerfectActive, bitPerfectReason: device.bitPerfectReason,
            activeStages: loaded ? nerd?.activeStages ?? [] : [])
    }
}
