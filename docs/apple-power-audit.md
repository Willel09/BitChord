# BitChord playback power audit

Source review for iOS and macOS. Rates below are timer opportunities or requested buffer sizes. Actual wakeups, current draw and display frames need hardware measurements. Swift locations are relative to `AppleApp/Sources`.

## Likely impact, highest first

1. **Continuous playback and pause.** `native-core/src/mixer/mod.rs:241` waits for commands instead of sleeping between polls. The full-queue timeout moves from 4 to 16 ms (250 to 62.5/s), idle from 20 to 500 ms (50 to 2/s). Commands wake the worker immediately. Flushes and draining tails get a 4 ms retry. Mixer QoS, adaptive queue target, pitch/time processing and resampler quality stay unchanged. `PlaybackSession/AudioSessionManager.swift:38` requests 4096 frames (85–93 ms) on eligible battery-powered background transitions, restoring the prior preference on return. A route granting this instead of 1024 frames would need about one quarter as many callbacks. This excludes bit-perfect, Dolby, active transitions, mixed audio, external DACs, AirPlay and nonstandard rates. The session log records requested and actual durations.
2. **Automix.** `PlaybackSession/BeatThisCoreML.swift:84`, `native-core/src/analyzer/beat.rs:236`: the iOS background safety guard used to look like a model failure. The new availability check skips the FFI window copy and prediction while suspended. Prediction errors, unexpected shapes and nonfinite scores disable that model instance and log the cause. The next transition still requires the current and incoming tracks. `PlaybackController+LoadResults.swift:576` dispatches known fallback plans at utility QoS. `PlaybackController+Autoplay.swift:182` and `AutomixQueueRanker.swift` skip speculative ranks during fallback. A failure during an already-running pass can still trigger one full same-backend retry. The converter specifies the expected 1500 × 128 float32 input and two float32 heads; the old generic warning alone cannot identify which of the 24 events were real model errors.
3. **Screen and video.** `UI/NowPlaying/NowPlayingView.swift:144` releases the optional display-sleep hold on pause and off screen. No `ProcessInfo.beginActivity` was found. The window policy below stops playback decorations and display-link requests. The iPhone backdrop requests 12 instead of 15 fps on battery (20% fewer scheduled frames); Mac retains 15 fps, as the existing governor treats Macs as charging. Reduced luminance freezes it. Canvas palette sampling now wakes every 3 s after the initial sample instead of checking every 250 ms for a 3 s minimum. User-selected video remains independent of art preferences, with iOS PiP governed separately.
4. **Long HTTP streams.** `native-core/src/decode/http_source.rs:51,299` compacts consumed bytes in 1 MiB batches instead of shifting up to 36 MiB on every small read. A full producer blocks on the existing condition variable until 1 MiB drains, seek or shutdown, replacing 50 ms polling. Range size (1 MiB), maximum read-ahead (32 MiB plus a read block) and at least 4 MiB seek history remain. Growing-file waits still retry at 8 ms only when starved. No continuous spectrum worker was found; analysis FFTs run with jobs.
5. **Downloads.** `PlaybackSession/DownloadStore.swift:580,798,825` removes the idle index sweep, reuses post-tag verification by modification date and avoids a second success save. WebM skips unsupported embedded tags and keeps sidecars; `native-core/src/metadata.rs:116` skips property parsing for tag writes. A tag failure alone never requeues the file. The 149 historical failures need container/error samples to attribute them.
6. **Self-signing and updates.** `SelfRefresh/SelfRefreshManager.swift:295` counts settings/onboarding views, cancels polling on inactivity or last disappearance and restarts on activation. Checks run every 4 s while unresolved and every 30 s once reachable. Only checks and refreshes need the peer; an in-flight check finishes before idle teardown. `sideload/bitchord-sideload/src/wg.rs:112,240` uses a 10 s idle receive timeout instead of 200 ms, a shutdown datagram, and 200 ms servicing for 10 s after traffic. `UI/UpdateChecker.swift:53` shares the six-hour automatic throttle, with one hour between failed attempts; explicit checks bypass it. BG processing still prefers charging unless urgent and schedules 15 min to 24 h out depending on pending updates/expiry. Sparkle requests 86400 s in `AppleApp/project.yml`.
7. **Widgets and library.** `PlaybackSession/NowPlayingController.swift:1030,1160` cancels superseded fetches, backs off failures, reuses the saved cover and briefly waits for missing art to coalesce a track change. Media reloads retain a 1 s minimum for transport responsiveness. `WidgetShortcutsPublisher.swift:90` spaces recents reloads by 60 s; pin edits bypass this. Widget timelines use `.never`. No OS reload quota is assumed. `UI/HomePins.swift:139` limits missing/failed metadata attempts per pin to hourly. The carousel, legacy mesh and playlist covers use gestures, finite transitions or keyed loads. No recurring Spotlight or filesystem scan timer was found.

## Recurring work inventory

`UI/WindowVisibility.swift:12` supplies the common gates. **Visible** means active scene, normal luminance and, on Mac, a visible window, awake screens and active session. **Motion** also requires Low Power Mode off, both motion-reduction settings off, art motion enabled and playback not explicitly paused. **Playing** additionally requires active playback. These checks cover app windows, mini player, menu extra and settings. The standalone Mac setup utility is outside these two apps.

| Location | Gate |
|---|---|
| `UI/NowPlaying/FluidArtworkBackdrop.swift:78` | Motion with up to 2 s pause grace; initially paused is static. |
| `UI/NowPlaying/PlayerArtMotion.swift:174`, `NowPlayingView+Transport.swift:425`, `MarqueeText.swift:85` | Playing plus still banner, searching/premium badge or overflowing text respectively. |
| `UI/NowPlaying/LyricsRows.swift:459,533,569`, `LyricStripView.swift:265,316` | Playing and lyric clock running; only active words/open gaps sweep. Visible static mode follows the existing playhead. |
| `UI/Common.swift:748,1552` | Playing bars need a mounted layer; liquid bar needs an active mix and Playing. |
| `UI/AudioPipelineSheet.swift:295,683,857,913`, `UI/Settings/AudioSettingsPageView.swift:229,239` | Playing and corresponding sheet/row mounted; rail also needs an active stage. |
| `UI/Settings/PerformanceTuner.swift:47` | Playing and opted-in High Performance Mode, iOS only. |
| `UI/CanvasPlayer.swift:567`, `PlaybackSession/VideoSideController.swift:295` | Canvas: Playing, mounted, active clip with sampling requested. Video: ready picture, running audio clock, surface/scene or PiP gate. |
| `UI/MacTouchBar.swift:111,514` | Visible Touch Bar, active app, unoccluded main-capable window, playing and motion allowed; overflow required for marquee. `UI/MacMiniPlayer.swift` uses the existing position, no timelines. |
| `UI/ReplayView.swift:748`, `WelcomeArtworkWall.swift:209` | Motion; replay also pauses while held. |
| `UI/Common.swift:416`, `FeedViews.swift:42`, `Library/HomeView.swift:648` | Motion and a mounted loading placeholder. |
| `UI/ListenTogetherView.swift:796`, `ListenTogetherSheets.swift:901` | Motion and avatar mounted or focused empty code cell. Removed an unused 4 Hz party-row task. |
| `UI/Theme.swift:120` | Animation factory only, no active callers found. |
| `App/LoadingMonitor.swift:12`, `UI/DiscordLoginView.swift:263` | Active scene monitor; one-shot login retry. |
| `PlaybackSession/DownloadStore.swift:589` | Connected retry or pending deletion, 2 s with 0.5 s tolerance. |
| `PlaybackSession/DiscordGateway.swift:97,154`, `Connect/ConnectManager.swift:310,655` | Authenticated reconnect/heartbeat, pairing timeout or connected session. Protocol work can continue without visual motion. |
| `PlaybackSession/PlaybackController.swift:870` | Existing engine timer also checks widget commands and recovery while paused. History/scrobbling follows playback. Explicit sleep countdown runs once per second until the last 6 s fade. |

## 1.2.11 follow-up

- `App/LoadingMonitor.swift`: active sampling requests 5 probes/s instead of 10 outside the five seconds after a recorded action. The first action requests an immediate probe and restores 10/s. The 300 ms reporting threshold remains; outside that window a short stall can now escape sampling more often. Inactive scenes suspend the timer.
- `UI/NowPlaying/LivingArtBackdrop.swift` and `LivingArtCore.swift`: only an eligible backdrop checks input idle time. Sleep until the earliest possible five-minute idle deadline, retaining the five-second resume check. Cache three random values per highlight at analysis time (up to 576 fewer random draws/s at 24 fps with eight points). Skip the zero-amplitude warp when effects are disabled. The Mac clock keeps updating in unfocused visible windows and drops its minute timeline while covered, asleep or switched out.
- `LivingCover.swift`: pause and disappearance stop an in-flight drift and its completion task. The next eligible appearance retains the normal six-second first delay. `PlaybackSession/NowPlayingController.swift`: iOS requests a play/pause control reload on first publish and after playing-state changes, including coalesced pause/resume. Artwork and metadata alone still refresh the media widget.

Standalone Mac check for seeded timing parity, inactive hang suppression, attribution and rate limiting:

```sh
xcrun swiftc -parse-as-library AppleApp/Sources/App/LoadingMonitor.swift AppleApp/Sources/UI/NowPlaying/LivingArtCore.swift scripts/power-verify/check.swift -o .power-check
./.power-check
rm .power-check
```

## Hardware checks

Compare matched 10-minute runs with the same queue, output route, volume, network, brightness and charge state. Record Instruments Energy Log, Time Profiler, System Trace, Core Animation and audio underruns. Compare foreground, paused, locked, Low Power Mode, Reduce Motion, art motion off, Mac minimized/covered and display sleep. Check resume, seeking, track boundaries, Bluetooth, PiP, DACs, Touch Bar, widget rapid skips and a self-refresh after suspension. Check `power:` deltas for `backdropFrames` (running timeline evaluations), `widgetReloads` (requests) and `wgWakeups` (receive returns including traffic). Counts do not measure screen presentation, system-granted reloads or hardware wakeups. Confirm no audio dropouts and inspect actual I/O durations and first Core ML errors before attributing battery savings.
