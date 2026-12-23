//! Bar-aligned beatmatching: the incoming held on the outgoing's grid for
//! the whole blend, whole bars long, placed past the last sung bar, and the
//! technique chosen by how far the grids can be trusted.

use super::*;
use crate::mixer::TransitionStyle;

/// A record on a real bar grid: downbeats every bar from `first` (each bar
/// `bar_at(i)` seconds long), the vocal mask high inside `sung` and low
/// elsewhere, at 100 ms resolution.
fn barred(
    bpm: f64,
    duration: f64,
    first: f64,
    bar_at: impl Fn(usize) -> f64,
    sung: &[(f64, f64)],
) -> Analysis {
    let mut downbeats = Vec::new();
    let mut t = first;
    let mut i = 0;
    while t < duration - 1.0 {
        downbeats.push(t);
        t += bar_at(i);
        i += 1;
    }
    let mut a = analysis(first, duration, downbeats);
    a.bpm = bpm;
    a.beat_interval = 60.0 / bpm;
    a.beat_confidence = 0.85;
    a.content_end = duration - 1.0;
    a.key = "C major".into();
    a.key_confidence = 0.9;
    with_energy(&mut a, duration, |t| if t < first { 0.0 } else { 0.8 });
    let times: Vec<f64> = a.energy_curve.iter().map(|p| p.time).collect();
    a.vocal_activity_mask = times
        .iter()
        .map(|t| if sung.iter().any(|(s, e)| t >= s && t < e) { 0.85 } else { 0.1 })
        .collect();
    a
}

fn steady(bpm: f64, duration: f64, first: f64, sung: &[(f64, f64)]) -> Analysis {
    let bar = 240.0 / bpm;
    barred(bpm, duration, first, move |_| bar, sung)
}

/// Worst distance, in ms of output time, between each outgoing downbeat
/// inside the blend and the incoming downbeat the plan puts under it.
fn worst_bar_error_ms(out: &Analysis, inc: &Analysis, plan: &TransitionPlan) -> f64 {
    let start = plan.transition_end_seconds - plan.fade_seconds;
    out.downbeats
        .iter()
        .filter(|d| **d >= start - 1e-6 && **d <= plan.transition_end_seconds + 1e-6)
        .map(|d| {
            let position = plan.cue_seconds + (d - start) * plan.playback_rate;
            let nearest = inc
                .downbeats
                .iter()
                .map(|x| (x - position).abs())
                .fold(f64::INFINITY, f64::min);
            nearest / plan.playback_rate * 1000.0
        })
        .fold(0.0, f64::max)
}

fn bars_of(plan: &TransitionPlan) -> f64 {
    plan.fade_seconds / (4.0 * plan.beat_seconds)
}

#[test]
fn a_128_to_126_blend_holds_every_bar_within_10_ms() {
    // Sung to 135 s; an instrumental outro to 160 s.
    let out = steady(128.0, 162.0, 0.0, &[(15.0, 135.0)]);
    let inc = steady(126.0, 170.0, 0.0, &[(15.2, 137.0)]);
    let plan = plan_from(&out, &inc, 8.0, false);
    assert_eq!(plan.style, TransitionStyle::DjBlend, "{}", plan.reason);
    let worst = worst_bar_error_ms(&out, &inc, &plan);
    assert!(worst < 10.0, "a bar drifted {worst:.1} ms off the outgoing's grid");
    assert!((plan.playback_rate - 128.0 / 126.0).abs() < 1e-3, "rate {}", plan.playback_rate);
}

#[test]
fn the_stretch_follows_the_local_tempo_not_the_nominal_one() {
    // The outgoing is labelled 120 BPM but has pushed to 121.5 by its outro:
    // the nominal beat drifts a bar of 16 by ~0.4 s; the measured one holds.
    let out = barred(120.0, 170.0, 0.0, |i| 240.0 / (120.0 + 1.5 * (i as f64 / 85.0)), &[(16.0, 144.0)]);
    let inc = steady(118.0, 170.0, 0.0, &[(16.0, 140.0)]);
    let plan = plan_from(&out, &inc, 8.0, false);
    assert_eq!(plan.style, TransitionStyle::DjBlend, "{}", plan.reason);
    let worst = worst_bar_error_ms(&out, &inc, &plan);
    assert!(worst < 10.0, "a bar drifted {worst:.1} ms off the outgoing's grid");
}

#[test]
fn a_four_on_the_floor_blend_is_8_to_16_whole_bars() {
    // A 24-bar instrumental outro leaves room for the full 16.
    let out = steady(124.0, 200.0, 0.0, &[(15.0, 150.0)]);
    let inc = steady(124.0, 200.0, 0.0, &[(20.0, 150.0)]);
    let plan = plan_from(&out, &inc, 8.0, false);
    let bars = bars_of(&plan);
    assert!((bars - bars.round()).abs() < 1e-6, "{bars} bars");
    assert!((8.0..=16.0).contains(&bars.round()), "{bars} bars");
    assert!(plan.fade_seconds >= 15.0, "blend {:.1}s", plan.fade_seconds);
}

#[test]
fn a_hip_hop_blend_is_4_to_8_bars() {
    let out = steady(90.0, 220.0, 0.0, &[(20.0, 180.0)]);
    let inc = steady(95.0, 210.0, 0.0, &[(20.0, 180.0)]);
    let plan = plan_from(&out, &inc, 8.0, false);
    assert_eq!(plan.style, TransitionStyle::DjBlend, "{}", plan.reason);
    let bars = bars_of(&plan).round();
    assert!((4.0..=8.0).contains(&bars), "{bars} bars");
    let worst = worst_bar_error_ms(&out, &inc, &plan);
    assert!(worst < 10.0, "a bar drifted {worst:.1} ms off the outgoing's grid");
}

#[test]
fn a_short_outro_gets_a_shorter_blend_rather_than_the_last_chorus() {
    // Five instrumental bars at 128 BPM after the last sung bar: the blend
    // stays out of the chorus and is still at least four bars.
    let bar: f64 = 240.0 / 128.0;
    let sung_to: f64 = (140.0_f64 / bar).round() * bar;
    let out = steady(128.0, sung_to + 5.0 * bar + 1.0, 0.0, &[(15.0, sung_to)]);
    let inc = steady(128.0, 200.0, 0.0, &[(20.0, 150.0)]);
    let plan = plan_from(&out, &inc, 8.0, false);
    let start = plan.transition_end_seconds - plan.fade_seconds;
    assert!(start >= sung_to - 0.05, "blend starts at {start:.2}s, inside the vocal to {sung_to:.2}s");
    assert!(bars_of(&plan).round() >= 4.0, "{} bars", bars_of(&plan));
}

#[test]
fn the_blend_starts_on_the_bar_after_the_last_sung_one() {
    let out = steady(120.0, 170.0, 0.0, &[(16.0, 144.0)]);
    let inc = steady(120.0, 170.0, 0.0, &[(16.0, 140.0)]);
    let plan = plan_from(&out, &inc, 8.0, false);
    let start = plan.transition_end_seconds - plan.fade_seconds;
    assert!((start - 144.0).abs() < 0.05, "blend starts at {start:.2}s, not 144 s");
    assert!(plan.vocal_overlap < 0.05, "vocal overlap {}", plan.vocal_overlap);
}

#[test]
fn the_incoming_starts_on_its_first_downbeat_after_a_silent_intro() {
    let out = steady(120.0, 170.0, 0.0, &[(16.0, 144.0)]);
    // 2.5 s of silence, then the record's bar one.
    let inc = steady(124.0, 170.0, 2.5, &[(18.0, 140.0)]);
    let plan = plan_from(&out, &inc, 8.0, false);
    assert_eq!(plan.style, TransitionStyle::DjBlend, "{}", plan.reason);
    assert!((plan.cue_seconds - 2.5).abs() < 1e-6, "cue {}", plan.cue_seconds);
}

#[test]
fn the_bass_swaps_on_a_downbeat() {
    let out = steady(126.0, 180.0, 0.0, &[(15.0, 140.0)]);
    let inc = steady(126.0, 180.0, 0.0, &[(15.0, 140.0)]);
    let plan = plan_from(&out, &inc, 8.0, false);
    assert!(plan.bass_swap);
    let at = plan.bass_swap_fraction * bars_of(&plan);
    assert!((at - at.round()).abs() < 1e-6, "swap {at:.3} bars in");
    assert!(plan.bass_swap_fraction > 0.2 && plan.bass_swap_fraction < 0.9);
}

#[test]
fn a_loose_grid_gets_an_echo_out_or_a_filter_but_never_a_beatmatch() {
    // Live drums: a 120 → 116 pair whose grids read under the beatmatch
    // confidence. No stretch, no long overlap of two kits.
    let out = steady(120.0, 170.0, 0.0, &[(16.0, 144.0)]);
    let mut inc = steady(116.0, 180.0, 0.0, &[(16.0, 140.0)]);
    let mut loose_out = out.clone();
    loose_out.beat_confidence = 0.45;
    inc.beat_confidence = 0.45;
    let with_effects = plan_from(&loose_out, &inc, 8.0, true);
    assert_eq!(with_effects.style, TransitionStyle::EchoOut, "{}", with_effects.reason);
    assert_eq!(with_effects.playback_rate, 1.0);
    let start = with_effects.transition_end_seconds - with_effects.fade_seconds;
    assert!(start >= 144.0 - 0.05, "echo blend starts in the vocal at {start:.2}s");

    let budget_spent = plan_from(&loose_out, &inc, 8.0, false);
    assert_eq!(budget_spent.style, TransitionStyle::DjFilter, "{}", budget_spent.reason);
    assert_eq!(budget_spent.playback_rate, 1.0);
    assert!(budget_spent.bass_swap, "the low end changes hands, it does not stack");
    assert!(budget_spent.fade_seconds <= AUTO_TRANSITION_MAX_SECONDS + 1e-9);
}

#[test]
fn eight_percent_is_the_beatmatch_band() {
    let out = steady(120.0, 170.0, 0.0, &[(16.0, 144.0)]);
    let inside = steady(111.5, 180.0, 0.0, &[(16.0, 140.0)]);
    let plan = plan_from(&out, &inside, 8.0, false);
    assert_eq!(plan.style, TransitionStyle::DjBlend, "{}", plan.reason);
    let outside = steady(108.0, 180.0, 0.0, &[(16.0, 140.0)]);
    let plan = plan_from(&out, &outside, 8.0, false);
    assert_ne!(plan.style, TransitionStyle::DjBlend, "{}", plan.reason);
    assert_eq!(plan.playback_rate, 1.0);
}
