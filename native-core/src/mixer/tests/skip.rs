//! Skip-mix: a short DJ transition from the playhead on a manual skip.

use super::super::skip_mix::{
    plan_skip, quantize_start, skip_wait, SkipContext, SkipKind, SkipWait, SKIP_CROSSFADE_SECONDS,
    SKIP_FILTER_SECONDS, SKIP_MAX_SECONDS, SKIP_MIN_LEAD_SECONDS, SKIP_RAPID_SECONDS,
};
use super::*;
use crate::analyzer::SkipGrid;
use std::time::{Duration, Instant};

fn grid(bpm: f64, first: f64, seconds: f64, confidence: f64) -> SkipGrid {
    let bar = 240.0 / bpm;
    SkipGrid {
        beat_seconds: 60.0 / bpm,
        confidence,
        downbeats: (0..)
            .map(|i| first + i as f64 * bar)
            .take_while(|d| *d < seconds)
            .collect(),
    }
}

fn blend_plan() -> TransitionPlan {
    TransitionPlan {
        style: TransitionStyle::DjBlend,
        fade_seconds: 16.0,
        ..TransitionPlan::default()
    }
}

fn ctx(now: f64, out_bpm: f64, in_bpm: f64, confidence: f64) -> SkipContext {
    SkipContext {
        now,
        out_remaining: Some(120.0),
        out_grid: Some(grid(out_bpm, 0.0, 240.0, confidence)),
        in_grid: Some(grid(in_bpm, 1.0, 240.0, confidence)),
        in_cue: 1.0,
        in_duration: 240.0,
        natural: blend_plan(),
        rapid: false,
    }
}

#[test]
fn the_start_waits_for_the_next_downbeat_when_it_is_within_a_bar() {
    // 128 BPM: bars of 1.875 s from 0.
    let g = grid(128.0, 0.0, 200.0, 0.8);
    let at = quantize_start(60.3, Some(&g));
    assert!((at - 61.875).abs() < 1e-6, "{at}");
    // Right before a downbeat: too close to pre-roll, and the one after is
    // more than a bar away, so the next beat after the lead.
    let at = quantize_start(61.8, Some(&g));
    assert!((at - (61.875 + 60.0 / 128.0)).abs() < 1e-6, "{at}");
    assert!(at - 61.8 >= SKIP_MIN_LEAD_SECONDS);
}

#[test]
fn a_far_downbeat_is_not_waited_for_the_next_beat_is() {
    // 80 BPM: a 3 s bar. 1.2 s into it the downbeat is 1.8 s away (taken);
    // 0.3 s in it is 2.7 s away, so the next beat at 0.75 s is taken.
    let g = grid(80.0, 0.0, 200.0, 0.8);
    let at = quantize_start(61.2, Some(&g));
    assert!((at - 63.0).abs() < 1e-6, "{at}");
    let at = quantize_start(60.3, Some(&g));
    assert!((at - 60.75).abs() < 1e-6, "{at}");
}

#[test]
fn a_weak_grid_starts_immediately() {
    let g = grid(120.0, 0.0, 200.0, 0.3);
    assert_eq!(quantize_start(60.3, Some(&g)), 60.3);
    assert_eq!(quantize_start(60.3, None), 60.3);
    let plan = plan_skip(&ctx(60.3, 120.0, 120.0, 0.3));
    assert_eq!(plan.kind, SkipKind::Filter);
    assert_eq!(plan.land_at, 60.3);
    assert!((plan.fade_seconds - SKIP_FILTER_SECONDS).abs() < 1e-9);
    assert_eq!(plan.rate, 1.0);
}

#[test]
fn a_beatmatched_skip_is_two_to_four_bars_and_three_to_six_seconds() {
    for bpm in [80.0, 90.0, 100.0, 120.0, 128.0, 140.0, 174.0] {
        for now in [30.1, 45.77, 61.0] {
            let plan = plan_skip(&ctx(now, bpm, bpm * 1.03, 0.8));
            assert_eq!(plan.kind, SkipKind::Beatmatched, "{bpm} BPM");
            let bar = 240.0 / bpm;
            assert!((2..=4).contains(&plan.bars), "{bpm} BPM: {} bars", plan.bars);
            let body = plan.bars as f64 * bar;
            assert!(body <= SKIP_MAX_SECONDS + 0.05, "{bpm} BPM: {body:.2}s of bars");
            assert!(plan.fade_seconds >= 3.0, "{bpm} BPM: {:.2}s", plan.fade_seconds);
            // The lead-in before the landing is at most a bar or two seconds.
            let lead = plan.land_at - now;
            assert!(lead <= bar.min(2.0) + 1e-9 || lead <= 60.0 / bpm + 0.15 + 1e-9);
            // The blend ends on the bar grid.
            let end = now + plan.fade_seconds;
            let bars_from_land = (end - plan.land_at) / bar;
            assert!((bars_from_land - bars_from_land.round()).abs() < 1e-6);
        }
    }
}

#[test]
fn the_incoming_downbeat_lands_on_the_outgoing_downbeat_at_the_matched_rate() {
    let c = ctx(60.3, 124.0, 120.0, 0.8);
    let plan = plan_skip(&c);
    assert_eq!(plan.kind, SkipKind::Beatmatched);
    assert!((plan.rate - 124.0 / 120.0).abs() < 1e-6, "rate {}", plan.rate);
    // Where the incoming is when the outgoing reaches the landing.
    let at_land = plan.incoming_start + (plan.land_at - c.now) * plan.rate;
    let in_grid = c.in_grid.as_ref().unwrap();
    let nearest = in_grid
        .downbeats
        .iter()
        .map(|d| (d - at_land).abs())
        .fold(f64::INFINITY, f64::min);
    assert!(nearest < 1e-6, "incoming is {nearest:.4}s off its downbeat at the landing");
    // And it is at or after the chosen in-point, past any silent intro.
    assert!(at_land >= c.in_cue - 1e-9);
    // The bass swaps on an outgoing downbeat.
    let swap = c.now + plan.bass_swap_fraction * plan.fade_seconds;
    let out_grid = c.out_grid.as_ref().unwrap();
    assert!(out_grid.downbeats.iter().any(|d| (d - swap).abs() < 1e-6), "swap at {swap}");
}

#[test]
fn tempos_outside_the_stretch_band_get_the_filter_fade() {
    let plan = plan_skip(&ctx(60.3, 120.0, 100.0, 0.8));
    assert_eq!(plan.kind, SkipKind::Filter);
    assert_eq!(plan.rate, 1.0);
    assert_eq!(plan.incoming_start, 1.0, "the in-point after the silent intro");
    // Half/double time is the same beat.
    let plan = plan_skip(&ctx(60.3, 87.0, 174.0, 0.8));
    assert_eq!(plan.kind, SkipKind::Beatmatched);
}

#[test]
fn albums_and_podcasts_keep_a_short_plain_crossfade() {
    // An album in order (gapless) and spoken material (`spoken:`): a plain
    // crossfade even with trusted grids. Not a cut, and not a DJ move.
    for (style, reason) in [
        (TransitionStyle::Gapless, String::new()),
        (TransitionStyle::EqualPower, crate::analyzer::SPOKEN_REASON.to_string()),
    ] {
        let mut c = ctx(60.3, 120.0, 120.0, 0.9);
        c.natural.style = style;
        c.natural.reason = reason;
        let plan = plan_skip(&c);
        assert_eq!(plan.kind, SkipKind::Crossfade);
        assert!((plan.fade_seconds - SKIP_CROSSFADE_SECONDS).abs() < 1e-9);
        assert_eq!(plan.land_at, 60.3);
    }
}

#[test]
fn a_skip_near_the_end_never_outruns_the_outgoing() {
    let mut c = ctx(60.3, 120.0, 120.0, 0.9);
    c.out_remaining = Some(1.0);
    let plan = plan_skip(&c);
    assert_eq!(plan.kind, SkipKind::Filter);
    assert!(plan.fade_seconds <= 1.0 + 1e-9);
}

#[test]
fn a_waiting_skip_starts_when_ready_and_cuts_after_the_deadline() {
    let now = Instant::now();
    let deadline = now + Duration::from_millis(1_500);
    assert_eq!(skip_wait(false, now, deadline), SkipWait::Wait);
    assert_eq!(skip_wait(true, now, deadline), SkipWait::Start);
    assert_eq!(skip_wait(false, deadline, deadline), SkipWait::Cut);
    assert_eq!(skip_wait(true, deadline + Duration::from_secs(1), deadline), SkipWait::Start);
}

fn skip_files(tag: &str) -> (std::path::PathBuf, std::path::PathBuf, std::path::PathBuf) {
    let dir = std::env::temp_dir().join(format!("bitchord-skipmix-{tag}-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let (a, b, c) = (dir.join("out.wav"), dir.join("in.wav"), dir.join("third.wav"));
    test_wav(&a, 12.0, 440.0);
    test_wav(&b, 12.0, 660.0);
    test_wav(&c, 12.0, 550.0);
    (a, b, c)
}

fn queued(path: &std::path::Path, title: &str) -> TrackSource {
    TrackSource {
        source: path.display().to_string(),
        title: title.into(),
        artist: String::new(),
        start_seconds: 0.5,
        plan: blend_plan(),
        headers: std::collections::HashMap::new(),
        claimed_kbps: 0,
        loudness_db: None,
        duration_seconds: 12.0,
    }
}

#[test]
fn a_skip_mid_track_starts_a_mix_from_the_playhead_at_once() {
    let (a, b, c) = skip_files("mid");
    let mut state = armed_test_state(&a, &b, Phase::Arming);
    // Nothing armed yet, only queued: the ordinary mid-song case.
    state.transition = None;
    state.incoming = None;
    state.pending_next = Some(queued(&c, "third"));
    let info = state.skip_with_mix().expect("a queued track is mixed into");
    assert_eq!(info.title, "third");
    let t = state.transition.as_ref().unwrap();
    assert!(t.phase == Phase::Fading, "the fade starts at the press");
    assert!(t.plan.reason.starts_with("skip-mix:"), "{}", t.plan.reason);
    // No cached analysis for these files: no grid, so the fast filter fade.
    assert_eq!(t.plan.style, TransitionStyle::DjFilter);
    assert!((t.fade_frames as f64 / 44_100.0 - SKIP_FILTER_SECONDS).abs() < 0.01);
    assert!(state.pending_next.is_none());
    assert!(state.current.as_ref().is_some_and(|v| v.info.title == "out"));
}

#[test]
fn an_armed_successor_is_mixed_into_without_reopening_it() {
    let (a, b, _) = skip_files("armed");
    let mut state = armed_test_state(&a, &b, Phase::Arming);
    state.transition.as_mut().unwrap().plan = blend_plan();
    let info = state.skip_with_mix().expect("the armed track is mixed into");
    assert_eq!(info.title, "in");
    assert!(state.transition.as_ref().unwrap().phase == Phase::Fading);
}

#[test]
fn a_rapid_second_skip_cancels_the_running_mix_and_fades_to_the_newest_target() {
    let (a, b, c) = skip_files("rapid");
    let mut state = armed_test_state(&a, &b, Phase::Arming);
    state.transition = None;
    state.incoming = None;
    state.pending_next = Some(queued(&b, "in"));
    state.skip_with_mix().expect("first skip");
    // The app flips to "in" and queues the track after it.
    state.pending_next = Some(queued(&c, "third"));
    let info = state.skip_with_mix().expect("second skip");
    assert_eq!(info.title, "third");
    // The first mix's outgoing ramps away; its incoming is now the record
    // being left; exactly one new incoming. Nothing stacks.
    assert_eq!(state.retiring.len(), 1);
    assert_eq!(state.current.as_ref().unwrap().info.title, "in");
    assert_eq!(state.incoming.as_ref().unwrap().info.title, "third");
    let t = state.transition.as_ref().unwrap();
    assert_eq!(t.plan.style, TransitionStyle::EqualPower);
    assert!((t.fade_frames as f64 / 44_100.0 - SKIP_RAPID_SECONDS).abs() < 0.01);
}

#[test]
fn an_incoming_with_no_audio_waits_then_cuts() {
    let (a, b, _) = skip_files("wait");
    let mut state = armed_test_state(&a, &b, Phase::Arming);
    state.transition.as_mut().unwrap().plan = blend_plan();
    // A skip armed while its incoming's decoder has nothing to give yet: it
    // waits instead of fading into silence.
    state.transition.as_mut().unwrap().plan.reason = "skip-mix: filter".into();
    {
        let voice = state.incoming.as_mut().unwrap();
        voice.finished = true;
        voice.pending_dev.clear();
        voice.pending_dev_cursor = 0;
    }
    state.pending_skip = Some(super::super::skip_mix::PendingSkip {
        deadline: Instant::now() + Duration::from_millis(1_500),
    });
    assert!(state.poll_pending_skip(), "still waiting inside 1.5 s");
    state.consider_start_fade();
    assert!(
        state.transition.as_ref().unwrap().phase == Phase::Arming,
        "the ordinary schedule must not start it into silence"
    );
    // Past the deadline it cuts: the incoming is current, the outgoing ramps.
    state.pending_skip.as_mut().unwrap().deadline = Instant::now() - Duration::from_millis(1);
    assert!(!state.poll_pending_skip());
    assert!(state.pending_skip.is_none());
    assert!(state.transition.is_none());
    assert_eq!(state.current.as_ref().unwrap().info.title, "in");
    assert_eq!(state.retiring.len(), 1);
}

#[test]
fn skip_mix_is_refused_when_paused_or_bit_perfect() {
    let (a, b, c) = skip_files("refuse");
    for (playing, bit_perfect) in [(false, false), (true, true)] {
        let mut state = armed_test_state(&a, &b, Phase::Arming);
        state.transition = None;
        state.incoming = None;
        state.playing = playing;
        state.bit_perfect = bit_perfect;
        state.pending_next = Some(queued(&c, "third"));
        assert!(state.skip_with_mix().is_none());
        assert!(state.pending_next.is_some(), "the plain skip path still has its track");
    }
}

#[test]
fn the_outgoing_top_moves_within_the_first_300_ms() {
    use super::super::skip_mix::skip_out_low_pass;
    for fade in [2.0, 4.0, 6.0] {
        let at_300ms = skip_out_low_pass(0.3 / fade, fade);
        assert!(at_300ms < 6_000.0, "{fade}s skip: {at_300ms:.0} Hz at 300 ms");
        assert!(skip_out_low_pass(0.0, fade) > 19_000.0);
        assert!(skip_out_low_pass(1.0, fade) < 800.0);
    }
}

#[test]
fn a_skip_before_analysis_lands_gets_the_filter_fade_not_the_album_crossfade() {
    // The safety overlap Swift queues before analysis is an equal-power plan;
    // it is music, so the skip sweeps rather than plainly crossfading.
    let mut c = ctx(30.0, 120.0, 120.0, 0.9);
    c.out_grid = None;
    c.in_grid = None;
    c.natural = TransitionPlan {
        style: TransitionStyle::EqualPower,
        fade_seconds: 8.0,
        reason: "safety:".into(),
        ..TransitionPlan::default()
    };
    let plan = plan_skip(&c);
    assert_eq!(plan.kind, SkipKind::Filter);
    assert!((plan.fade_seconds - SKIP_FILTER_SECONDS).abs() < 1e-9);
    // The analyzer's plain no-grid fallback is music as well.
    c.natural.reason = String::new();
    assert_eq!(plan_skip(&c).kind, SkipKind::Filter);
}

#[test]
fn spoken_material_keeps_an_audible_plain_crossfade() {
    let mut c = ctx(30.0, 120.0, 120.0, 0.9);
    c.natural = TransitionPlan {
        style: TransitionStyle::EqualPower,
        reason: format!("{} podcast", crate::analyzer::SPOKEN_REASON),
        ..TransitionPlan::default()
    };
    let plan = plan_skip(&c);
    assert_eq!(plan.kind, SkipKind::Crossfade);
    assert!(plan.fade_seconds >= 1.5, "{:.2}s is not heard as a mix", plan.fade_seconds);
}

#[test]
fn every_mixed_skip_kind_is_at_least_one_and_a_half_seconds() {
    assert!(SKIP_CROSSFADE_SECONDS >= 1.5);
    assert!(SKIP_FILTER_SECONDS >= 1.5);
    assert!(SKIP_RAPID_SECONDS >= 1.5);
}

fn load(harness: &SwapHarness, path: &std::path::Path, title: &str) {
    let (reply, loaded) = crossbeam_channel::bounded(1);
    harness
        .tx
        .send(Command::Load {
            request: SwapHarness::source(path, title, 96),
            reply,
        })
        .unwrap();
    loaded.recv_timeout(Duration::from_secs(5)).unwrap().unwrap();
}

fn load_mixed(harness: &SwapHarness, path: &std::path::Path, title: &str, on: bool) -> TrackInfo {
    let (reply, loaded) = crossbeam_channel::bounded(1);
    harness
        .tx
        .send(Command::LoadMixed {
            request: SwapHarness::source(path, title, 320),
            skip_mix_enabled: on,
            reply,
        })
        .unwrap();
    loaded.recv_timeout(Duration::from_secs(10)).unwrap().unwrap()
}

fn skip_mode(harness: &SwapHarness) -> String {
    harness.nerd.lock().unwrap().last_skip_mode.clone()
}

#[test]
fn a_next_to_an_unarmed_track_mixes_from_the_playhead() {
    let (mut harness, first, second) = SwapHarness::new("load-mixed");
    load(&harness, &first, "First");
    drain_frames(&mut harness.consumer, &harness.buffered, 44_100);
    let info = load_mixed(&harness, &second, "Second", true);
    assert_eq!(info.title, "Second");
    let mode = skip_mode(&harness);
    // No analysis for the fixtures: the fast filter fade, never a cut.
    assert!(mode.starts_with("filter-fade"), "{mode}");
    assert!(harness.events.handoffs.lock().unwrap().contains(&"Second".to_string()));
    harness.finish();
}

#[test]
fn a_next_with_skip_mix_off_still_loads_by_cutting() {
    let (harness, first, second) = SwapHarness::new("load-mixed-off");
    load(&harness, &first, "First");
    let info = load_mixed(&harness, &second, "Second", false);
    assert_eq!(info.title, "Second");
    assert!(skip_mode(&harness).starts_with("cut (automix on skip off)"));
    harness.finish();
}

#[test]
fn rapid_unarmed_nexts_fade_to_the_newest_target_without_stacking() {
    let (harness, first, second) = SwapHarness::new("load-mixed-rapid");
    load(&harness, &first, "First");
    load_mixed(&harness, &second, "Second", true);
    // A second Next while the first mix still sounds.
    let info = load_mixed(&harness, &first, "Third", true);
    assert_eq!(info.title, "Third");
    let mode = skip_mode(&harness);
    assert!(mode.starts_with("rapid-fade"), "{mode}");
    harness.finish();
}

#[test]
fn a_next_with_nothing_playing_is_an_ordinary_load() {
    let (harness, _, second) = SwapHarness::new("load-mixed-cold");
    let info = load_mixed(&harness, &second, "Second", true);
    assert_eq!(info.title, "Second");
    let mode = skip_mode(&harness);
    assert!(mode.starts_with("cut (paused)") || mode.starts_with("cut (nothing playing)"), "{mode}");
    harness.finish();
}
