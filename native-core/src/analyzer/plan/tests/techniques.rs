//! When a pair earns a DJ technique, and the intro that brings the next record in.

use super::*;
use crate::analyzer::plan::technique::{
    avoid_threepeat, effect_window_start, phrase_window_or_adaptive, technique_style_weight,
    with_recent_techniques,
};
use crate::analyzer::plan::choose::pair_salt;
use crate::analyzer::plan::technique::technique_plan;

#[test]
fn an_unmatched_pair_crosses_over_where_the_tail_falls() {
    // 8 % apart, the outgoing record's last 12 s fall away, and the
    // session's effect budget is spent: a clean equal-power crossfade
    // placed on the fall, at the record's own rate.
    let (mut out, inc) = flat_out_and_tempo_gap(200.0, 120.0, 130.0);
    with_falling_tail(&mut out, 205.0, 12.0);
    let plan = plan_from(&out, &inc, 8.0, false);
    assert_eq!(plan.style, TransitionStyle::DjFilter);
    assert!(plan.filter_sweep > 0.0, "a filter fade, not a bare one");
    assert_eq!(
        plan.playback_rate, 1.0,
        "an unmatched pair is not stretched"
    );
    assert!(plan.effect_seconds == 0.0);
    assert!(!plan.bass_swap, "no bass swap on a clean crossfade");
    assert!(
        plan.fade_seconds >= 8.0 * 60.0 / 120.0 - 1e-6,
        "at least a phrase: {:.2}s",
        plan.fade_seconds
    );
    assert!((plan.transition_end_seconds - out.content_end).abs() < 1e-6);
    assert!(plan.reason.contains("falls away"), "{}", plan.reason);
}

#[test]
fn an_unmatched_falling_pair_gets_the_filter_fade_even_with_effect_budget() {
    // A falling tail is never given a cut (it would hold the next record
    // across a quiet gap), and the echo/wash/brake effects are no longer
    // chosen, so the effect budget changes nothing: the filter fade.
    let (mut out, inc) = flat_out_and_tempo_gap(200.0, 120.0, 130.0);
    with_falling_tail(&mut out, 205.0, 12.0);
    let plan = plan_from(&out, &inc, 8.0, true);
    assert_eq!(plan.style, TransitionStyle::DjFilter, "{}", plan.reason);
    assert!(!plan.style.is_effect());
    assert_eq!(plan.playback_rate, 1.0);
    assert!(plan.effect_seconds == 0.0);
}

#[test]
fn an_effect_brings_the_next_record_in_before_the_throw() {
    // "A cloud, then the next song": the incoming has to be under the
    // outgoing, plainly audible, for two bars before the technique takes
    // the outgoing out, and the blend still ends where the analysis put it.
    let (out, inc) = flat_out_and_tempo_gap(200.0, 120.0, 130.0);
    let plan = plan_from(&out, &inc, 8.0, true);
    assert!(
        plan.style.is_effect(),
        "got {:?}: {}",
        plan.style,
        plan.reason
    );
    let beat = plan.beat_seconds;
    let intro = (EFFECT_INTRO_BEATS * beat).max(EFFECT_INTRO_MIN_SECONDS);
    if plan.style != TransitionStyle::DropCut {
        assert!(
            plan.outgoing_hold_seconds
                >= intro.min(AUTO_TRANSITION_MAX_SECONDS - plan.effect_seconds) - 1e-6,
            "intro {:.2}s, wanted {intro:.2}s: {}",
            plan.outgoing_hold_seconds,
            plan.reason
        );
        assert!(plan.bed_gain_db >= EFFECT_INTRO_KEY_CLASH_DB && plan.bed_gain_db < 0.0);
        // A 130/120 pair is a grid clash: the incoming's top is held back.
        assert_eq!(plan.filter_sweep, 1.0);
    }
    assert!(plan.transition_end_seconds <= out.content_end + 1e-6);
}

#[test]
fn the_effect_memory_skips_its_own_pair_and_keeps_two_others() {
    note_technique(1, TransitionStyle::ReverbWash);
    note_technique(2, TransitionStyle::EchoOut);
    // A re-plan of pair 2 sees only pair 1 behind it.
    assert_eq!(recent_techniques(2), vec![TransitionStyle::ReverbWash]);
    // A new pair sees both, newest first.
    assert_eq!(
        recent_techniques(3),
        vec![TransitionStyle::EchoOut, TransitionStyle::ReverbWash]
    );
    // A re-plan replaces its own entry rather than adding one.
    note_technique(2, TransitionStyle::LoopRoll);
    assert_eq!(
        recent_techniques(3),
        vec![TransitionStyle::LoopRoll, TransitionStyle::ReverbWash]
    );
}

#[test]
fn recent_style_history_reweights_candidates_and_blocks_a_third_repeat() {
    let texture = technique_style_weight(
        TransitionStyle::Texture,
        0.1,
        false,
        false,
        false,
        false,
        &[],
    );
    let repeated_texture = technique_style_weight(
        TransitionStyle::Texture,
        0.1,
        false,
        false,
        false,
        false,
        &[TransitionStyle::Texture],
    );
    let older_texture = technique_style_weight(
        TransitionStyle::Texture,
        0.1,
        false,
        false,
        false,
        false,
        &[TransitionStyle::Brake, TransitionStyle::Texture],
    );
    assert!(repeated_texture < texture, "a recent style must be downweighted");
    assert!(older_texture > repeated_texture, "the newest history counts most");

    let candidates = [
        (TransitionStyle::Texture, "texture"),
        (TransitionStyle::Brake, "brake"),
        (TransitionStyle::EchoOut, "echo"),
    ];
    let varied = avoid_threepeat(
        &candidates,
        &[TransitionStyle::Texture, TransitionStyle::Texture],
    );
    assert!(!varied.iter().any(|(style, _)| *style == TransitionStyle::Texture));
    assert_eq!(varied.len(), 2);
    let only_texture = avoid_threepeat(
        &candidates[..1],
        &[TransitionStyle::Texture, TransitionStyle::Texture],
    );
    assert_eq!(only_texture.len(), 1);
    assert_eq!(only_texture[0].0, TransitionStyle::Texture);
}

#[test]
fn replan_of_the_same_pair_keeps_its_weighted_style() {
    let (out, inc) = flat_out_and_tempo_gap(200.0, 120.0, 130.0);
    let first = plan_from(&out, &inc, 8.0, true);
    let second = plan_from(&out, &inc, 8.0, true);
    assert_eq!(first.style, second.style);
}

#[test]
fn gimmick_effects_are_never_selected_even_when_their_old_evidence_fits() {
    // These fixtures used to pick Texture (instrumental) and Brake (sung).
    // Neither, nor echo, loop roll or reverb wash, is chosen any more; with
    // no hot incoming for a cut, there is no technique at all.
    for vocal in [0.1, 0.9] {
        let (mut out, mut inc) = flat_out_and_tempo_gap(200.0, 120.0, 121.0);
        out.beat_confidence = 0.42;
        let duration = out.duration;
        with_vocal_curve(&mut out, duration, vocal);
        let incoming_duration = inc.duration;
        with_energy(&mut inc, incoming_duration, |_| 0.2);
        out.key = "C major".into();
        out.key_confidence = 0.9;
        inc.key = "C major".into();
        inc.key_confidence = 0.9;
        let salt = pair_salt(&out, &inc);
        with_recent_techniques(|recent| {
            recent.clear();
            recent.push((salt.wrapping_add(1), TransitionStyle::EchoOut));
            recent.push((salt.wrapping_add(2), TransitionStyle::EchoOut));
        });
        let plan = technique_plan(&out, &inc, Tier::Plain, 8.0, None, None, 8);
        assert!(
            plan.is_none(),
            "{vocal} vocal fixture chose {:?}",
            plan.map(|p| p.style)
        );
    }
}

#[test]
fn the_only_technique_left_is_the_cut_on_the_one() {
    // A confident grid, a hot incoming and a record still going: the cut.
    // Every other unmatched pair gets a blend or a fade, never an effect.
    let (out, inc) = flat_out_and_tempo_gap(200.0, 120.0, 130.0);
    let plan = plan_from(&out, &inc, 8.0, true);
    assert_eq!(plan.style, TransitionStyle::DropCut, "{}", plan.reason);
}

#[test]
fn interleaved_replans_exclude_only_their_own_pair_history() {
    let (out_a, inc_a) = flat_out_and_tempo_gap(200.0, 120.0, 130.0);
    let (out_b, inc_b) = flat_out_and_tempo_gap(210.0, 120.0, 130.0);
    let salt_a = pair_salt(&out_a, &inc_a);
    let salt_b = pair_salt(&out_b, &inc_b);
    note_technique(salt_a, TransitionStyle::Texture);
    note_technique(salt_b, TransitionStyle::Brake);
    note_technique(salt_a, TransitionStyle::EchoOut);
    assert_eq!(recent_techniques(salt_a), vec![TransitionStyle::Brake]);
    assert_eq!(recent_techniques(salt_b), vec![TransitionStyle::EchoOut]);
}

#[test]
fn a_spent_effect_budget_keeps_the_blend() {
    // The same pair that earns a technique with the budget available gets
    // the analysed blend when the session's last four transitions already
    // used one, and says why.
    let (out, inc) = flat_out_and_tempo_gap(200.0, 120.0, 130.0);
    assert!(plan_from(&out, &inc, 8.0, true).style.is_effect());
    let paced = plan_from(&out, &inc, 8.0, false);
    assert!(!paced.style.is_effect(), "got {:?}", paced.style);
    assert!(paced.reason.contains("pacing"), "{}", paced.reason);
}

#[test]
fn a_busy_handover_earns_the_technique() {
    // The same 8 % gap, but both records are still at full energy across
    // the join: there is nowhere to cross over, so the technique stands.
    let (out, inc) = flat_out_and_tempo_gap(200.0, 120.0, 130.0);
    let plan = plan_from(&out, &inc, 8.0, true);
    assert!(
        plan.style.is_effect(),
        "got {:?}: {}",
        plan.style,
        plan.reason
    );
    assert!(!plan.reason.is_empty());
}

#[test]
fn phrase_windows_end_at_content_end_and_fall_back_when_material_is_short() {
    let beat = 0.5;
    let adaptive = phrase_window_or_adaptive(
        TransitionStyle::EchoOut,
        beat,
        0,
        120.0,
        120.0,
        4.0,
    );
    assert_eq!(adaptive, 2.5, "0 keeps today's adaptive EchoOut window");

    let eight_bars = phrase_window_or_adaptive(
        TransitionStyle::EchoOut,
        beat,
        8,
        120.0,
        120.0,
        4.0,
    );
    assert_eq!(eight_bars, 16.0);

    let content_end = 120.0;
    let outgoing_duration = 124.0;
    let sixteen_bars = phrase_window_or_adaptive(
        TransitionStyle::EchoOut,
        beat,
        16,
        120.0,
        120.0,
        4.0,
    );
    let window_start = effect_window_start(content_end, sixteen_bars);
    assert!((sixteen_bars - 32.0).abs() <= beat, "window={sixteen_bars:.3}s");
    assert!((content_end - window_start - 32.0).abs() <= beat);
    let outgoing_discard = outgoing_duration - content_end;
    assert!(outgoing_discard <= 12.0, "outgoing discard={outgoing_discard}s");

    let short_outro = phrase_window_or_adaptive(
        TransitionStyle::EchoOut,
        beat,
        16,
        35.0,
        120.0,
        4.0,
    );
    assert_eq!(short_outro, 2.5, "short outgoing material uses the adaptive window");
    let short_intro = phrase_window_or_adaptive(
        TransitionStyle::EchoOut,
        beat,
        16,
        120.0,
        5.9,
        4.0,
    );
    assert_eq!(short_intro, 2.5, "short incoming material uses the adaptive window");
}

#[test]
fn a_key_clash_with_a_falling_tail_gets_no_gimmick_effect() {
    // Pair 10 of the corpus: C minor against A♭ major. They are a semitone
    // distance no blend wants and neither is a Camelot neighbour. It used to
    // earn an echo or wash; a falling tail cannot take a cut, so it now gets
    // a filtered blend at the record's own rate.
    let (mut out, mut inc) = flat_out_and_tempo_gap(200.0, 144.0, 121.0);
    out.key = "C minor".into();
    out.key_confidence = 0.51;
    inc.key = "A♭ major".into();
    inc.key_confidence = 0.35;
    with_falling_tail(&mut out, 205.0, 12.0);
    assert!(keys_clash(
        &out.key,
        out.key_confidence,
        &inc.key,
        inc.key_confidence
    ));
    let plan = plan_from(&out, &inc, 8.0, true);
    assert!(
        !plan.style.is_effect(),
        "got {:?}: {}",
        plan.style,
        plan.reason
    );
    assert_eq!(plan.playback_rate, 1.0);
}

/// The pairs an autoplay run is made of — different tempos, a confident
/// grid. Without an energetic incoming for a cut, they get a blend or a
/// fade inside the outgoing record, never an echo, wash or brake.
#[test]
fn mismatched_tempos_without_a_hot_incoming_get_no_effect() {
    let grid = |bpm: f64| {
        (0..200)
            .map(|i| i as f64 * 4.0 * 60.0 / bpm)
            .collect::<Vec<_>>()
    };
    let mut out = analysis(0.0, 210.0, grid(124.0));
    out.bpm = 124.0;
    out.beat_interval = 60.0 / 124.0;
    out.beat_confidence = 0.8;
    out.content_end = 205.0;
    let mut inc = analysis(0.0, 190.0, grid(92.0));
    inc.bpm = 92.0;
    inc.beat_interval = 60.0 / 92.0;
    inc.beat_confidence = 0.8;
    let plan = plan_from(&out, &inc, 8.0, true);
    assert!(
        !plan.style.is_effect(),
        "got {:?}: {}",
        plan.style,
        plan.reason
    );
    assert!(plan.transition_end_seconds <= 205.0 + 1e-6);
    assert!(plan.effect_seconds == 0.0);
}

#[test]
fn effect_earned_only_for_a_real_clash() {
    assert!(!effect_earned(false, 0.0));
    // The 4–7 % DjFilter band is still a blend.
    assert!(!effect_earned(false, 0.049));
    assert!(!effect_earned(false, 0.069));
    // A key the stretch cannot reconcile, or a gap past the filter band,
    // earns an effect; a vocal overlap never does on its own — the blend
    // ducks it instead.
    assert!(effect_earned(true, 0.0));
    assert!(effect_earned(false, 0.071));
}

/// A pair that clears every LoopMix gate: the same confident 120 BPM grid on
/// both sides, the same key, a long blend allowed, and flat instrumental
/// energy so a clean loop exists on each side.
fn loopmix_pair() -> (Analysis, Analysis) {
    let seconds = 200.0;
    let mut out = matched(0.0, seconds);
    with_vocal_curve(&mut out, seconds, 0.0);
    let mut inc = matched(0.0, seconds);
    with_vocal_curve(&mut inc, seconds, 0.0);
    (out, inc)
}

#[test]
fn a_bar_aligned_blend_takes_precedence_over_loopmix() {
    // Two records on one grid, mixed on the bars, is the mix; the loop is
    // the device for a pair no bar window fits.
    let (out, inc) = loopmix_pair();
    let plan = plan_from_with_phrase_bars(&out, &inc, 8.0, true, 0, true);
    assert!(!plan.is_loopmix(), "{}", plan.reason);
    assert_eq!(plan.style, TransitionStyle::DjBlend);
}

#[test]
fn loopmix_needs_the_host_switch_on_top_of_the_musical_gates() {
    // The incoming's first downbeat is past the deck's 8 s mix-in bound, so
    // no bar window fits and LoopMix is the candidate.
    let (out, mut inc) = loopmix_pair();
    inc.downbeats.retain(|d| *d >= 12.0);
    let enabled = plan_from_with_phrase_bars(&out, &inc, 8.0, true, 0, true);
    assert!(
        enabled.is_loopmix(),
        "the pair clears every musical gate, so LoopMix should run: {:?} {}",
        enabled.style,
        enabled.reason
    );
    let disabled = plan_from_with_phrase_bars(&out, &inc, 8.0, true, 0, false);
    assert!(
        !disabled.is_loopmix(),
        "LoopMix ran with the host switch off: {}",
        disabled.reason
    );
}
