//! Final chords, cold endings and fade-outs.

use super::*;

#[test]
fn a_final_chord_is_struck_at_unity_after_a_held_phrase() {
    let mut out = analysis(0.0, 60.0, vec![0.0, 2.0, 4.0]);
    out.content_end = 60.0;
    // A quiet break, then the final chord at 57 s.
    with_energy(&mut out, 60.0, |time| if time < 57.0 { 0.08 } else { 0.8 });
    let mut inc = analysis(0.0, 40.0, vec![0.0, 2.0, 4.0]);
    with_energy(&mut inc, 40.0, |_| 0.8);
    let mut plan = edge_plan(60.0, 8.0, 0.0);
    respect_music_edges(&out, &inc, &mut plan);
    let chord = final_chord_attack(&out).expect("the fixture ends on a chord");
    let start = plan.transition_end_seconds - plan.fade_seconds;
    // The blend is a phrase plus the decay, and the outgoing is still at
    // unity when the chord is struck, not already falling.
    assert!(
        plan.fade_seconds >= 4.0,
        "fade {:.2}s is under the phrase",
        plan.fade_seconds
    );
    assert!((plan.outgoing_hold_seconds - 4.0).abs() < 1e-6);
    assert!((start + plan.outgoing_hold_seconds - chord).abs() < 1e-6);
    assert!((plan.transition_end_seconds - 60.0).abs() < 1e-6);
    record_transition_edges(&out, &inc, &plan);
    let edges = last_transition_edges();
    assert!(edges.cold_ending, "{edges:?}");
    assert!(!edges.clipped_final_chord, "{edges:?}");
}

/// Pair 5 of the real corpus, pinned as a shape: 143 BPM (a 3.36 s phrase)
/// whose final chord is 1.5 s before the content end. E used to leave a
/// 1.5 s blend here; E-2 keeps the phrase in the overlap and holds the
/// outgoing until the chord instead.
#[test]
fn pair_five_keeps_its_phrase_and_holds_the_final_chord() {
    let mut out = analysis(0.0, 215.0, vec![0.0, 2.0, 4.0]);
    out.bpm = 143.0;
    out.beat_interval = 0.42;
    out.content_end = 215.0;
    with_energy(
        &mut out,
        215.0,
        |time| if time <= 213.5 { 0.8 } else { 0.1 },
    );
    let mut inc = analysis(0.0, 200.0, vec![0.0, 2.0, 4.0]);
    with_energy(&mut inc, 200.0, |_| 0.8);
    let mut plan = edge_plan(215.0, 3.36, 0.0);
    respect_music_edges(&out, &inc, &mut plan);
    let start = plan.transition_end_seconds - plan.fade_seconds;
    assert!(
        plan.fade_seconds >= 3.36 - 1e-6,
        "pair 5's overlap fell to {:.2}s",
        plan.fade_seconds
    );
    assert!(
        (plan.fade_seconds - 4.86).abs() < 1e-6,
        "{:.2}s",
        plan.fade_seconds
    );
    assert!((plan.outgoing_hold_seconds - 3.36).abs() < 1e-6);
    assert!((start + plan.outgoing_hold_seconds - 213.5).abs() < 1e-6);
    record_transition_edges(&out, &inc, &plan);
    let edges = last_transition_edges();
    assert!(edges.cold_ending, "{edges:?}");
    assert!(!edges.clipped_final_chord, "{edges:?}");
}

#[test]
fn a_cold_ending_keeps_its_effect_inside_the_decay() {
    let mut out = analysis(0.0, 215.0, vec![0.0, 2.0, 4.0]);
    out.bpm = 143.0;
    out.beat_interval = 0.42;
    out.content_end = 215.0;
    with_energy(
        &mut out,
        215.0,
        |time| if time <= 213.5 { 0.8 } else { 0.1 },
    );
    let mut inc = analysis(0.0, 200.0, vec![0.0, 2.0, 4.0]);
    with_energy(&mut inc, 200.0, |_| 0.8);
    let mut plan = edge_plan(215.0, 6.0, 0.0);
    plan.style = TransitionStyle::EchoOut;
    plan.effect_seconds = 3.0;
    plan.effect_start_seconds = 209.0;
    respect_music_edges(&out, &inc, &mut plan);
    let chord = final_chord_attack(&out).expect("the fixture ends on a chord");
    // The effect dresses the ending, not the phrase that leads into it.
    assert!(
        (plan.effect_seconds - 1.5).abs() < 1e-6,
        "{:.2}s",
        plan.effect_seconds
    );
    assert!(plan.effect_start_seconds >= chord - 1e-6);
    assert!(
        (plan.effect_start_seconds + plan.effect_seconds - 215.0).abs() < 1e-3,
        "the effect no longer ends with the record"
    );
}

#[test]
fn a_fade_out_is_not_treated_as_a_final_chord() {
    let mut out = analysis(0.0, 60.0, vec![0.0, 2.0, 4.0]);
    out.content_end = 60.0;
    with_energy(&mut out, 60.0, |time| {
        if time < 50.0 {
            0.8
        } else {
            0.8 * (1.0 - (time - 50.0) / 10.0).max(0.02)
        }
    });
    assert!(final_chord_attack(&out).is_none());
}

#[test]
fn a_cold_ending_ringing_past_the_plan_end_is_kept() {
    let mut out = analysis(0.0, 60.0, vec![0.0, 2.0, 4.0]);
    out.content_end = 50.0;
    with_energy(&mut out, 50.0, |time| if time < 44.0 { 0.08 } else { 0.8 });
    let mut inc = analysis(0.0, 40.0, vec![0.0, 2.0, 4.0]);
    with_energy(&mut inc, 40.0, |_| 0.8);
    let mut plan = edge_plan(49.0, 6.0, 0.0);
    respect_music_edges(&out, &inc, &mut plan);
    assert!((plan.transition_end_seconds - 50.0).abs() < 1e-6);
    let chord = final_chord_attack(&out).expect("the fixture ends on a chord");
    let start = plan.transition_end_seconds - plan.fade_seconds;
    assert!(plan.fade_seconds >= 4.0);
    assert!((start + plan.outgoing_hold_seconds - chord).abs() < 1e-6);
}

// ---- Fade-in openings --------------------------------------------------------

/// A 200 s record that fades in over its first twelve seconds, 2 dB a second
/// from −24 dB, on a 1 s energy curve.
fn fading_in(bpm: f64) -> Analysis {
    let mut inc = matched(0.0, 200.0);
    inc.bpm = bpm;
    inc.beat_interval = 60.0 / bpm;
    let points = (0..=200)
        .map(|index| {
            let time = index as f64;
            super::audio_analysis::EnergyPoint {
                time,
                energy: if time < 12.0 {
                    0.8 * 10f64.powf((time - 12.0) * 2.0 / 20.0)
                } else {
                    0.8
                },
            }
        })
        .collect::<Vec<_>>();
    inc.vocal_activity_mask = vec![0.0; points.len()];
    inc.energy_curve = points;
    inc
}

fn steady_outgoing(bpm: f64) -> Analysis {
    let mut out = matched(0.0, 200.0);
    out.bpm = bpm;
    out.beat_interval = 60.0 / bpm;
    with_energy(&mut out, 200.0, |_| 0.8);
    out
}

#[test]
fn a_fade_in_is_found_where_it_reaches_its_loud_level() {
    let inc = fading_in(120.0);
    let arrival = fade_in_arrival(&inc, 0.0).expect("a 12 s fade-in");
    // −3 dB is reached at ~10.5 s.
    assert!((9.0..=12.0).contains(&arrival), "arrival {arrival}");
}

#[test]
fn a_quiet_intro_that_steps_up_is_not_a_fade_in() {
    let mut inc = matched(0.0, 200.0);
    with_energy(&mut inc, 200.0, |t| if t < 12.0 { 0.2 } else { 0.8 });
    assert!(fade_in_arrival(&inc, 0.0).is_none());
}

#[test]
fn an_ordinary_entry_is_not_a_fade_in() {
    let mut inc = matched(0.0, 200.0);
    with_energy(&mut inc, 200.0, |_| 0.8);
    assert!(fade_in_arrival(&inc, 0.0).is_none());
}

#[test]
fn the_blend_lasts_until_a_fading_in_record_has_arrived() {
    // 120 → 126 BPM: inside the 7 % filter-blend band, so a short DjFilter
    // blend of about eight beats, which used to end with the incoming still
    // ~9 dB down.
    let out = steady_outgoing(120.0);
    let inc = fading_in(126.0);
    let arrival = fade_in_arrival(&inc, 0.0).unwrap();
    let plan = plan_from(&out, &inc, 8.0, false);
    assert_eq!(plan.style, TransitionStyle::DjFilter, "{}", plan.reason);
    let arrives_at = plan.cue_seconds + plan.fade_seconds * plan.playback_rate;
    assert!(
        arrives_at + 0.6 >= arrival,
        "blend {:.1}s from cue {:.1}s ends before the fade-in arrives at {arrival:.1}s",
        plan.fade_seconds,
        plan.cue_seconds
    );

    // The same pair without the fade-in keeps its short blend.
    let mut flat = fading_in(126.0);
    for point in &mut flat.energy_curve {
        point.energy = 0.8;
    }
    let short = plan_from(&out, &flat, 8.0, false);
    assert!(
        short.fade_seconds < plan.fade_seconds,
        "flat {:.1}s vs fade-in {:.1}s",
        short.fade_seconds,
        plan.fade_seconds
    );
}
