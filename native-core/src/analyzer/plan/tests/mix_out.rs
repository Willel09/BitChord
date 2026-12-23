//! The mix-out anchor, bass swaps, and when a pair gets only a plain fade.

use super::*;

#[test]
fn bass_swap_fraction_defaults_and_stays_bounded() {
    let out = analysis(0.5, 200.0, vec![0.5, 1.0, 1.5, 2.0]);
    let inc = analysis(0.5, 200.0, vec![0.5, 1.0, 1.5, 2.0]);
    // Non-positive overlap returns the fixed default.
    assert!((bass_swap_fraction_for(&out, &inc, 0.0, 0.5, 0.5, 0.5, 0.0, 16) - 0.7).abs() < 1e-9);
    // A normal overlap stays bounded even with no low-energy structure.
    let fraction = bass_swap_fraction_for(&out, &inc, 0.0, 0.5, 0.5, 0.5, 6.0, 16);
    assert!((0.0..=1.0).contains(&fraction), "fraction {fraction}");
}

#[test]
fn blocked_text_matches_word_boundaries_only() {
    assert!(blocked_text("The Daily Podcast Episode 12"));
    assert!(blocked_text("Live at the Apollo (Concert)"));
    assert!(blocked_text("an audiobook performance"));
    // "alive" and "lively" are not "live"; "concerted" is not "concert".
    assert!(!blocked_text("Stay Alive"));
    assert!(!blocked_text("Lively Discussion"));
    assert!(!blocked_text("A Concerted Effort"));
    assert!(!blocked_text("Ordinary Song Title"));
}

#[test]
fn interior_energy_cliff_wins_the_mix_out_anchor() {
    let mut out = analysis(0.5, 200.0, vec![0.5, 1.0, 1.5, 2.0]);
    out.content_end = 180.0;
    out.mix_out_candidates.push(audio_analysis::MixCuePoint {
        time: 175.0,
        score: 0.95,
        kind: "energy_cliff".into(),
    });
    // The cliff is 5 s before content end (inside the 12 s budget) and ranks
    // above the implicit content_end, so it is the anchor — and it is
    // interior, which is what gates the gapless path off.
    let (anchor, _) = resolve_mix_out_anchor(&out);
    assert!((anchor - 175.0).abs() < 1e-9, "anchor {anchor}");
    assert!(anchor < 180.0 - 1.0);
}

#[test]
fn mix_out_anchor_falls_back_to_content_end() {
    let mut out = analysis(0.5, 200.0, vec![0.5, 1.0, 1.5, 2.0]);
    out.content_end = 180.0;
    // No mix-out candidates and no energy curve → content_end is the anchor
    // with no discarded-music charge.
    let (time, discarded) = resolve_mix_out_anchor(&out);
    assert!((time - 180.0).abs() < 1e-9, "time {time}");
    assert_eq!(discarded, 0.0);
}

#[test]
fn mix_out_candidate_cannot_discard_more_than_twelve_wall_clock_seconds() {
    let mut out = analysis(0.5, 200.0, vec![0.5, 1.0, 1.5, 2.0]);
    out.content_end = 180.0;
    // The last eleven seconds are clearly audible, but the high-ranked
    // candidate would still abandon 25 seconds of the recording. The hard
    // wall-clock cap must reject it even though its audible-energy cost is <12s.
    with_energy(&mut out, 180.0, |time| if time < 169.0 { 0.01 } else { 0.8 });
    out.mix_out_candidates.push(audio_analysis::MixCuePoint {
        time: 155.0,
        score: 1.0,
        kind: "energy_cliff".into(),
    });
    let (anchor, discarded_music) = resolve_mix_out_anchor(&out);
    assert!((anchor - 180.0).abs() < 1e-9, "anchor {anchor}");
    assert_eq!(discarded_music, 0.0);
    assert!(out.content_end - anchor <= 12.0);
}

#[test]
fn short_track_gets_plain_crossfade_despite_strong_beat_evidence() {
    // Upstream MIN_SMART_DURATION_SECONDS=45: a sub-45s track must never get
    // a smart transition, even when its beat grid would otherwise qualify.
    let mut short = analysis(0.5, 30.0, vec![0.5, 1.0, 1.5, 2.0]);
    short.bpm = 120.0;
    short.beat_confidence = 0.8;
    let mut long = analysis(0.5, 200.0, vec![0.5, 1.0, 1.5, 2.0]);
    long.bpm = 120.0;
    long.beat_confidence = 0.8;

    let plan = plan_from(&long, &short, 8.0, true);
    assert_eq!(plan.style, TransitionStyle::EqualPower);
    assert!(!plan.bass_swap);
}

#[test]
fn fade_is_capped_by_incoming_duration() {
    // A 30 s incoming track must not fade longer than 40 % of itself.
    let mut short = analysis(0.5, 30.0, vec![0.5, 1.0, 1.5, 2.0]);
    short.bpm = 90.0;
    short.beat_confidence = 0.8;
    let mut long = analysis(0.5, 200.0, vec![0.5, 1.0, 1.5, 2.0]);
    long.bpm = 90.0;
    long.beat_confidence = 0.8;
    // Without the cap, 16 beats at 90 BPM is ~10.7 s.
    let plan = plan_from(&long, &short, 8.0, true);
    assert!(
        plan.fade_seconds <= 30.0 * 0.4 + 1e-6,
        "fade {}",
        plan.fade_seconds
    );
}

// ---- Fade-out endings --------------------------------------------------------

/// A 1 s energy curve (the resolution a full track's curve has) at 0.8 until
/// `fade_from`, then `energy(t)` after it.
fn with_ending(a: &mut Analysis, seconds: f64, fade_from: f64, energy: impl Fn(f64) -> f64) {
    let points = (0..=(seconds as usize))
        .map(|index| {
            let time = index as f64;
            audio_analysis::EnergyPoint {
                time,
                energy: if time < fade_from { 0.8 } else { energy(time) },
            }
        })
        .collect::<Vec<_>>();
    a.vocal_activity_mask = vec![0.0; points.len()];
    a.energy_curve = points;
}

/// A radio fade: 1 dB a second from 180 s, so the silence gate (about −24 dB)
/// puts the content end at 204 s.
fn radio_fade_out() -> Analysis {
    let mut out = matched(0.0, 210.0);
    out.content_end = 204.0;
    with_ending(&mut out, 210.0, 180.0, |t| {
        if t > 204.0 {
            0.0
        } else {
            0.8 * 10f64.powf(-(t - 180.0) / 20.0)
        }
    });
    out
}

#[test]
fn a_long_fade_out_is_mixed_out_of_while_still_audible() {
    let out = radio_fade_out();
    let (fade_start, anchor) = fade_out_span(&out).expect("a 24 s fade is a fade-out");
    // −3 dB is reached at ~183 s and −10.5 dB at ~190.5 s.
    assert!((181.0..=185.0).contains(&fade_start), "fade start {fade_start}");
    assert!((189.0..=192.5).contains(&anchor), "anchor {anchor}");
    let (resolved, discarded) = resolve_mix_out_anchor(&out);
    assert!((resolved - anchor).abs() < 1e-9, "resolved {resolved}");
    assert!(discarded <= MAX_DISCARDED_MUSIC_SECONDS);
    // Before: the blend ended at 204 s, 24 dB down.
    assert!(resolved < out.content_end - 10.0);
}

#[test]
fn the_keep_fade_policy_removes_the_fade_out_anchor() {
    let mut out = radio_fade_out();
    out.keep_fade = true;
    assert!(fade_out_span(&out).is_none());
    let (anchor, _) = resolve_mix_out_anchor(&out);
    assert!((anchor - 204.0).abs() < 1e-9, "anchor {anchor}");
}

#[test]
fn the_blend_spans_the_fade_and_ends_where_the_fade_is_still_audible() {
    let out = radio_fade_out();
    let (fade_start, anchor) = fade_out_span(&out).unwrap();
    let mut inc = matched(0.0, 200.0);
    with_ending(&mut inc, 200.0, 1e9, |_| 0.8);
    let plan = plan_from(&out, &inc, 8.0, false);
    // A bar-aligned blend ends on the outgoing's bar nearest the anchor.
    assert!(
        (plan.transition_end_seconds - anchor).abs() < 0.5,
        "end {} anchor {anchor}",
        plan.transition_end_seconds
    );
    let start = plan.transition_end_seconds - plan.fade_seconds;
    assert!(
        start <= fade_start + 0.5,
        "blend starts at {start}, after the fade began at {fade_start}"
    );
}

#[test]
fn a_cold_ending_is_not_a_fade_out() {
    let mut out = matched(0.0, 200.0);
    out.content_end = 199.0;
    with_ending(&mut out, 200.0, 199.0, |_| 0.0);
    assert!(fade_out_span(&out).is_none());
}

#[test]
fn a_fast_drop_is_a_cliff_not_a_fade_out() {
    // From full to −20 dB in two seconds, then a quiet ring-out.
    let mut out = matched(0.0, 200.0);
    out.content_end = 196.0;
    with_ending(&mut out, 200.0, 185.0, |t| {
        if t < 187.0 {
            0.8 - (t - 185.0) * 0.36
        } else if t <= 196.0 {
            0.08
        } else {
            0.0
        }
    });
    assert!(fade_out_span(&out).is_none());
}

#[test]
fn a_quiet_outro_section_is_not_a_fade_out() {
    // A sustained piano outro at −12 dB: there is no fade to mix out of, and
    // leaving early would skip a section the record means to play.
    let mut out = matched(0.0, 210.0);
    out.content_end = 205.0;
    with_ending(&mut out, 210.0, 175.0, |t| if t <= 205.0 { 0.2 } else { 0.0 });
    assert!(fade_out_span(&out).is_none());
}

#[test]
fn a_breakdown_that_comes_back_is_not_a_fade_out() {
    // Falls away over ten seconds, then the band comes back for the last chorus.
    let mut out = matched(0.0, 210.0);
    out.content_end = 208.0;
    with_ending(&mut out, 210.0, 180.0, |t| {
        if t < 192.0 {
            0.8 * 10f64.powf(-(t - 180.0) / 20.0)
        } else if t <= 208.0 {
            0.8
        } else {
            0.0
        }
    });
    assert!(fade_out_span(&out).is_none());
}

#[test]
fn a_stepped_outro_is_not_a_fade_out() {
    // Full, then a sustained half level, then a quarter level eight seconds
    // later: two arrangement steps, flat between them.
    let mut out = matched(0.0, 210.0);
    out.content_end = 205.0;
    with_ending(&mut out, 210.0, 180.0, |t| {
        if t < 188.0 {
            0.4
        } else if t <= 205.0 {
            0.2
        } else {
            0.0
        }
    });
    assert!(fade_out_span(&out).is_none());
}

#[test]
fn short_material_gets_no_early_fade_anchor_and_no_negative_start() {
    // A 40 s clip that fades over its last 24 s.
    let mut out = matched(0.0, 40.0);
    out.content_end = 38.0;
    with_ending(&mut out, 40.0, 14.0, |t| {
        if t > 38.0 {
            0.0
        } else {
            0.8 * 10f64.powf(-(t - 14.0) / 20.0)
        }
    });
    assert!(fade_out_span(&out).is_none());
    let inc = matched(0.0, 200.0);
    let plan = plan_from(&out, &inc, 12.0, false);
    assert_eq!(plan.style, TransitionStyle::EqualPower);
    assert!(plan.transition_end_seconds - plan.fade_seconds >= 0.0);

    // A six-second sting: the fade fits inside it, and inside the incoming.
    let mut sting = matched(0.0, 6.0);
    sting.content_end = 6.0;
    let mut blip = matched(0.0, 5.0);
    blip.content_end = 5.0;
    let plan = plan_from(&sting, &blip, 12.0, false);
    assert!(plan.transition_end_seconds - plan.fade_seconds >= 0.0, "{plan:?}");
    assert!(plan.fade_seconds <= 5.0 + 1e-9, "fade {}", plan.fade_seconds);
}

fn album_request() -> super::PairRequest<'static> {
    super::PairRequest {
        blocked: false,
        album_sequential: true,
        fade: 8.0,
        outgoing_duration: 210.0,
        allow_effects: true,
        phrase_bars: 0,
        loopmix_enabled: false,
        tier_label: "test",
    }
}

fn flat_incoming() -> Analysis {
    let mut inc = matched(0.0, 200.0);
    with_ending(&mut inc, 200.0, 1e9, |_| 0.8);
    inc
}

#[test]
fn an_album_in_order_keeps_its_fade_out_as_a_gapless_join() {
    let out = radio_fade_out();
    let inc = flat_incoming();
    let plan = super::plan_analyzed(&out, || Arc::new(inc.clone()), &album_request());
    assert_eq!(plan.style, TransitionStyle::Gapless);
}

#[test]
fn an_album_outro_near_the_end_is_not_an_interior_cliff() {
    let mut out = radio_fade_out();
    out.mix_out_candidates.push(audio_analysis::MixCuePoint {
        time: 198.0,
        score: 0.9,
        kind: "outro_start".into(),
    });
    let inc = flat_incoming();
    let plan = super::plan_analyzed(&out, || Arc::new(inc.clone()), &album_request());
    assert_eq!(plan.style, TransitionStyle::Gapless);
}

#[test]
fn an_album_cliff_is_mixed_out_of_and_the_fade_stays_excluded_downstream() {
    // A weak cliff at 196 s that, outside album policy, loses to the fade-out
    // anchor (~190.5 s). On an album the gapless check accepts the cliff, and
    // every later anchor resolution must agree — not pick the fade back up.
    let mut out = radio_fade_out();
    out.mix_out_candidates.push(audio_analysis::MixCuePoint {
        time: 196.0,
        score: 0.85,
        kind: "energy_cliff".into(),
    });
    let (fade_anchor, _) = resolve_mix_out_anchor(&out);
    assert!(fade_anchor < 193.0, "outside album policy the fade wins: {fade_anchor}");

    let inc = flat_incoming();
    let plan = super::plan_analyzed(&out, || Arc::new(inc.clone()), &album_request());
    assert_ne!(plan.style, TransitionStyle::Gapless);
    assert!(
        plan.transition_end_seconds >= 196.0 - 0.05,
        "end {} fell back onto the fade anchor {fade_anchor}",
        plan.transition_end_seconds
    );
}
