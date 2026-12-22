//! Where the outgoing leaves: the mix-out anchor, bass-swap timing, and how
//! much audible music each candidate discards.

use super::analysis::{low_energy_change, low_energy_reference, low_energy_resolution, Analysis};
use super::{
    audio_analysis, AUDIBLE_ENERGY_FRACTION, BASS_SWAP_MAX_SECONDS, DEFAULT_BASS_SWAP_FRACTION,
    HANDOFF_FRACTION, MAX_BASS_SWAP_FRACTION, MAX_DISCARDED_MUSIC_SECONDS,
    MIN_BASS_STRUCTURE_SCORE, MIN_SMART_DURATION_SECONDS,
};

/// Chooses one shared-grid beat for the low-end handoff from the low-energy
/// structure of both tracks (upstream `bassSwapFractionFor`).
pub(super) fn bass_swap_fraction_for(
    outgoing: &Analysis,
    incoming: &Analysis,
    transition_start: f64,
    incoming_cue_time: f64,
    outgoing_beat_seconds: f64,
    incoming_beat_seconds: f64,
    overlap_seconds: f64,
    overlap_beats: usize,
) -> f64 {
    if overlap_seconds <= 0.0 {
        return DEFAULT_BASS_SWAP_FRACTION;
    }
    let latest_fraction =
        (MAX_BASS_SWAP_FRACTION.min(BASS_SWAP_MAX_SECONDS / overlap_seconds)).clamp(0.0, 1.0);
    let prior = DEFAULT_BASS_SWAP_FRACTION.min(latest_fraction);
    if overlap_beats < 2 {
        return prior;
    }

    let earliest_fraction = HANDOFF_FRACTION.min(latest_fraction);
    let earliest_beat = ((earliest_fraction * overlap_beats as f64 - 1e-9).ceil() as usize)
        .clamp(1, overlap_beats - 1);
    let latest_beat = ((latest_fraction * overlap_beats as f64 + 1e-9).floor() as usize)
        .clamp(earliest_beat, overlap_beats - 1);
    let candidates: Vec<usize> = (earliest_beat..=latest_beat).collect();
    // `minWithOrNull`: closest to the prior, then beat-on-a-bar preferred.
    let fallback_beat = match candidates.iter().min_by(|a, b| {
        let da = (**a as f64 / overlap_beats as f64 - prior).abs();
        let db = (**b as f64 / overlap_beats as f64 - prior).abs();
        da.total_cmp(&db).then_with(|| {
            (if **a % 4 == 0 { 0 } else { 1 }).cmp(&(if **b % 4 == 0 { 0 } else { 1 }))
        })
    }) {
        Some(beat) => *beat,
        None => return prior,
    };

    let outgoing_reference = low_energy_reference(&outgoing.low_energy_curve);
    let incoming_reference = low_energy_reference(&incoming.low_energy_curve);
    let outgoing_window =
        outgoing_beat_seconds.max(low_energy_resolution(&outgoing.low_energy_curve) * 1.1);
    let incoming_window =
        incoming_beat_seconds.max(low_energy_resolution(&incoming.low_energy_curve) * 1.1);

    let mut strongest: Option<(usize, f64)> = None;
    for beat in &candidates {
        let outgoing_at = transition_start + *beat as f64 * outgoing_beat_seconds;
        let incoming_at = incoming_cue_time + *beat as f64 * incoming_beat_seconds;
        let incoming_change = low_energy_change(
            &incoming.low_energy_curve,
            incoming_reference,
            incoming_at,
            incoming_window,
        );
        let outgoing_change = low_energy_change(
            &outgoing.low_energy_curve,
            outgoing_reference,
            outgoing_at,
            outgoing_window,
        );
        // Instrument-activity proxy: prefer the beat where outgoing bass falls
        // and incoming bass rises (Music Understanding–style activity masks).
        let out_bass_before = mask_activity_between(
            &outgoing.bass_activity_mask,
            &outgoing.energy_curve,
            outgoing_at - outgoing_window,
            outgoing_at,
        );
        let out_bass_after = mask_activity_between(
            &outgoing.bass_activity_mask,
            &outgoing.energy_curve,
            outgoing_at,
            outgoing_at + outgoing_window,
        );
        let in_bass_before = mask_activity_between(
            &incoming.bass_activity_mask,
            &incoming.energy_curve,
            incoming_at - incoming_window,
            incoming_at,
        );
        let in_bass_after = mask_activity_between(
            &incoming.bass_activity_mask,
            &incoming.energy_curve,
            incoming_at,
            incoming_at + incoming_window,
        );
        let bass_handoff = match (
            out_bass_before,
            out_bass_after,
            in_bass_before,
            in_bass_after,
        ) {
            (Some(ob), Some(oa), Some(ib), Some(ia)) => (ob - oa) + (ia - ib),
            _ => 0.0,
        };
        if incoming_change.is_none() && outgoing_change.is_none() && bass_handoff.abs() < 0.05 {
            continue;
        }
        let score =
            incoming_change.unwrap_or(0.0) - outgoing_change.unwrap_or(0.0) + bass_handoff * 0.35;
        let candidate = (*beat, score);
        strongest = Some(match strongest {
            None => candidate,
            Some(current) => {
                // `maxWithOrNull`: score desc, then beat-on-bar, then closest to prior.
                let mut better = candidate.1 > current.1;
                if candidate.1 == current.1 {
                    let c_bar = if candidate.0 % 4 == 0 { 1 } else { 0 };
                    let s_bar = if current.0 % 4 == 0 { 1 } else { 0 };
                    better = c_bar > s_bar;
                    if c_bar == s_bar {
                        better = (candidate.0 as f64 / overlap_beats as f64 - prior).abs()
                            < (current.0 as f64 / overlap_beats as f64 - prior).abs();
                    }
                }
                if better {
                    candidate
                } else {
                    current
                }
            }
        });
    }

    let chosen_beat = match strongest {
        Some((beat, score)) if score >= MIN_BASS_STRUCTURE_SCORE => beat,
        _ => fallback_beat,
    };
    chosen_beat as f64 / overlap_beats as f64
}

// ---- Mix-out anchor ranking (upstream `rankMixOutCandidates`) ---------------

pub(super) fn mix_out_type_score(kind: &str) -> f64 {
    match kind {
        "energy_cliff" | "interior_mix_out" => 0.95,
        "fade_out" => 0.92,
        "outro_start" => 0.9,
        "section_boundary" => 0.88,
        "content_end" => 0.75,
        _ => 0.0,
    }
}

/// Audible seconds (energy ≥ 10 % of the track reference) between `start` and
/// `end`, measured on the energy curve (upstream `audibleSecondsBetween`).
pub(super) fn audible_seconds_between(
    curve: &[audio_analysis::EnergyPoint],
    start: f64,
    end: f64,
) -> Option<f64> {
    if curve.len() < 2 || end <= start {
        return None;
    }
    let mut energies: Vec<f64> = curve
        .iter()
        .map(|p| p.energy)
        .filter(|e| e.is_finite() && *e >= 0.0)
        .collect();
    if energies.is_empty() {
        return None;
    }
    energies.sort_by(|a, b| a.total_cmp(b));
    let reference = energies[((energies.len() - 1) as f64 * 0.85) as usize];
    if reference <= 0.0 {
        return Some(0.0);
    }
    let threshold = reference * AUDIBLE_ENERGY_FRACTION;
    let first = curve.first().unwrap().time;
    let last = curve.last().unwrap().time;
    if !first.is_finite() || !last.is_finite() || last <= first {
        return None;
    }
    let sample_seconds = (last - first) / (curve.len() - 1) as f64;
    let mut audible = 0.0;
    for point in curve {
        if !point.time.is_finite() || point.time < start || point.time > end {
            continue;
        }
        if point.energy >= threshold {
            audible += sample_seconds;
        }
    }
    Some(audible)
}

/// Mean of a parallel activity mask over `start`..`end` (same grid as energy).
pub(super) fn mask_activity_between(
    mask: &[f64],
    curve: &[audio_analysis::EnergyPoint],
    start: f64,
    end: f64,
) -> Option<f64> {
    if mask.is_empty() || mask.len() != curve.len() || end <= start {
        return None;
    }
    let mut sum = 0.0;
    let mut count = 0usize;
    for index in 0..mask.len() {
        let time = curve[index].time;
        if !time.is_finite() || time < start || time > end {
            continue;
        }
        let value = mask[index];
        if !value.is_finite() {
            continue;
        }
        sum += value;
        count += 1;
    }
    if count > 0 {
        Some(sum / count as f64)
    } else {
        None
    }
}

/// Bonus when pace drops across a candidate mix-out (structure + novelty cue).
pub(super) fn pace_drop_bonus(analysis: &Analysis, time: f64) -> f64 {
    if analysis.pace_curve.len() < 4 {
        return 0.0;
    }
    let before = analysis
        .pace_curve
        .iter()
        .filter(|p| p.time >= time - 4.0 && p.time < time)
        .map(|p| p.energy)
        .collect::<Vec<_>>();
    let after = analysis
        .pace_curve
        .iter()
        .filter(|p| p.time >= time && p.time <= time + 4.0)
        .map(|p| p.energy)
        .collect::<Vec<_>>();
    if before.is_empty() || after.is_empty() {
        return 0.0;
    }
    let mean = |vals: &[f64]| vals.iter().sum::<f64>() / vals.len() as f64;
    let drop = mean(&before) - mean(&after);
    if drop > 0.08 {
        0.06
    } else if drop > 0.03 {
        0.03
    } else {
        0.0
    }
}

// ---- Fade-out endings --------------------------------------------------------

/// Where a fade-out counts as begun: the last point at about −3 dB of the
/// record's loud level.
const FADE_OUT_START_LEVEL: f64 = 0.7;
/// Where the outgoing should be gone by on a fade-out: about −10.5 dB of its
/// loud level. Still clearly audible, so the incoming takes over from a record
/// that is leaving rather than from one that has already left.
const FADE_OUT_ANCHOR_LEVEL: f64 = 0.3;
/// A fade has to take at least this long to reach the anchor level. A faster
/// drop is a cliff or a cold ending, which have their own handling.
const MIN_FADE_OUT_SECONDS: f64 = 6.0;
/// How far back from the content end a fade may start.
const FADE_OUT_SEARCH_SECONDS: f64 = 45.0;
/// Anchoring less than this before the content end gains nothing.
const MIN_FADE_TAIL_SECONDS: f64 = 1.5;
/// Half-width of the smoothing window the fade is read through. The energy
/// curve is point-sampled (one RMS window every ~1 s on a full track), so a
/// single loud or quiet sample must not move the fade.
const FADE_SMOOTH_SECONDS: f64 = 1.0;
/// Inside the fade the level may wobble back up by this ratio over the lowest
/// level so far and still count as one fade; more is a breakdown, not a fade.
const FADE_RECOVERY_RATIO: f64 = 1.3;
/// Wall-clock seconds a fade-out anchor may leave unplayed (the rest of the
/// fade). Its audible part is still held to `MAX_DISCARDED_MUSIC_SECONDS`.
const MAX_DISCARDED_FADE_SECONDS: f64 = 20.0;
/// Each quarter of a fade must be at least this much quieter than the last
/// (about −0.5 dB).
const FADE_QUARTER_DECLINE: f64 = 0.94;

/// The record's own fade-out, as `(fade_start, anchor)`: where the level
/// starts falling for good and where it reaches [`FADE_OUT_ANCHOR_LEVEL`].
///
/// The problem it answers: `content_end` is set by a silence gate about 24 dB
/// down, and on a radio-style fade-out that is deep in the fade. A blend that
/// ends there plays out entirely over the quiet tail, so the next record
/// arrives into near silence and the set loses its energy for 10–20 seconds —
/// the "waited for the song to fade out" transition. A DJ mixes out *during*
/// the fade. `None` for every other ending (cold, cliff, sustained quiet outro,
/// breakdown and return), which keeps the existing anchors.
pub(super) fn fade_out_span(analysis: &Analysis) -> Option<(f64, f64)> {
    if analysis.keep_fade {
        return None;
    }
    let curve = &analysis.energy_curve;
    if curve.len() < 8 {
        return None;
    }
    let end = if analysis.content_end > 0.0 {
        analysis.content_end
    } else {
        analysis.duration
    };
    // Short material gets a plain crossfade at its end; an early fade anchor
    // there would leave the fade nowhere to start.
    if end < MIN_SMART_DURATION_SECONDS
        || (analysis.duration > 0.0 && analysis.duration < MIN_SMART_DURATION_SECONDS)
    {
        return None;
    }
    let resolution = low_energy_resolution(curve);
    if resolution <= 0.0 || resolution > 2.0 {
        return None;
    }
    let reference = super::technique::loud_reference(analysis)?;
    let window = FADE_SMOOTH_SECONDS.max(resolution);
    let smoothed = |t: f64| super::choose::energy_between(analysis, t - window, t + window);
    let points: Vec<f64> = curve
        .iter()
        .map(|p| p.time)
        .filter(|t| t.is_finite() && *t >= end - FADE_OUT_SEARCH_SECONDS && *t <= end)
        .collect();
    if points.len() < 4 {
        return None;
    }
    // The last point still at the loud level. None inside the search window
    // means the whole tail is quiet: a quiet outro, not a fade.
    let start_index = points
        .iter()
        .rposition(|t| smoothed(*t).is_some_and(|e| e >= reference * FADE_OUT_START_LEVEL))?;
    let fade_start = points[start_index];
    let mut lowest = f64::INFINITY;
    let mut anchor = None;
    for &t in &points[start_index + 1..] {
        let level = smoothed(t)?;
        if level > lowest * FADE_RECOVERY_RATIO && level > reference * 0.15 {
            // It came back: a breakdown, not a fade.
            return None;
        }
        lowest = lowest.min(level);
        if level <= reference * FADE_OUT_ANCHOR_LEVEL {
            anchor = Some(t);
            break;
        }
    }
    let anchor = anchor?;
    if anchor - fade_start < MIN_FADE_OUT_SECONDS || end - anchor < MIN_FADE_TAIL_SECONDS {
        return None;
    }
    if !declines_progressively(analysis, fade_start, anchor) {
        return None;
    }
    // Terminal: nothing after the anchor climbs back toward the music.
    let recovers = points
        .iter()
        .filter(|t| **t > anchor)
        .any(|t| smoothed(*t).is_some_and(|e| e > reference * 0.5));
    if recovers {
        return None;
    }
    Some((fade_start, anchor))
}

/// A fade is a level that keeps falling: split `fade_start..anchor` into
/// quarters and every quarter must be quieter than the one before. A stepped
/// outro (full, then a sustained half level, then a quieter section) passes
/// the start and anchor levels but sits flat between its steps, and is an
/// arrangement the record means to play, not a fade to mix out of.
fn declines_progressively(analysis: &Analysis, fade_start: f64, anchor: f64) -> bool {
    let quarter = (anchor - fade_start) / 4.0;
    let mut previous = f64::INFINITY;
    for index in 0..4 {
        let from = fade_start + index as f64 * quarter;
        let Some(level) = super::choose::energy_between(analysis, from, from + quarter) else {
            return false;
        };
        if level > previous * FADE_QUARTER_DECLINE {
            return false;
        }
        previous = level;
    }
    true
}

/// Where the outgoing track's transition ends: the best-ranked mix-out
/// candidate inside the discarded-music budget, or the content end. Returns
/// `(time, discarded_music_seconds)` (upstream `resolveMixOutAnchor`).
///
/// A record that ends on a long fade-out offers a `fade_out` candidate (see
/// [`fade_out_span`]), ranked above the outro and the content end and below an
/// interior energy cliff — unless the analysis carries the `keep_fade` policy.
pub(super) fn resolve_mix_out_anchor(outgoing: &Analysis) -> (f64, f64) {
    let (time, discarded, _) = mix_out_anchor_with_kind(outgoing);
    (time, discarded)
}

/// Whether a mix-out kind is a genuine interior cliff: the record itself
/// changes there, so leaving at it is not cutting an ending short.
pub(super) fn is_interior_cliff(kind: &str) -> bool {
    matches!(kind, "energy_cliff" | "interior_mix_out")
}

/// [`resolve_mix_out_anchor`], with the kind of the winning candidate.
pub(super) fn mix_out_anchor_with_kind(outgoing: &Analysis) -> (f64, f64, String) {
    let end = if outgoing.content_end > 0.0 {
        outgoing.content_end
    } else {
        outgoing.duration
    };
    if end <= 0.0 {
        return (0.0, 0.0, String::new());
    }
    let mut candidates = outgoing.mix_out_candidates.clone();
    if !candidates.iter().any(|c| (c.time - end).abs() < 0.05) {
        candidates.push(audio_analysis::MixCuePoint {
            time: end,
            score: 0.75,
            kind: "content_end".into(),
        });
    }
    if let Some((_, anchor)) = fade_out_span(outgoing) {
        candidates.push(audio_analysis::MixCuePoint {
            time: anchor,
            score: 0.92,
            kind: "fade_out".into(),
        });
    }

    let mut best: Option<(f64, f64, f64, &str)> = None; // (rank_score, time, discarded, kind)
    for candidate in &candidates {
        let measured = audible_seconds_between(&outgoing.energy_curve, candidate.time, end);
        let discarded = measured.unwrap_or((end - candidate.time).max(0.0));
        let discarded_duration = (end - candidate.time).max(0.0);
        // What a fade-out anchor leaves behind is the fade's own tail, most of
        // it already well down, so its wall-clock allowance is longer. The
        // audible-music budget still applies to it unchanged.
        let wall_clock_budget = if candidate.kind == "fade_out" {
            MAX_DISCARDED_FADE_SECONDS
        } else {
            MAX_DISCARDED_MUSIC_SECONDS
        };
        if discarded > MAX_DISCARDED_MUSIC_SECONDS
            || discarded_duration > wall_clock_budget
        {
            continue;
        }
        let rank_score = candidate.score
            + mix_out_type_score(&candidate.kind)
            + pace_drop_bonus(outgoing, candidate.time);
        let entry = (rank_score, candidate.time, discarded, candidate.kind.as_str());
        best = Some(match best {
            None => entry,
            Some(current) => {
                if rank_score > current.0 || (rank_score == current.0 && candidate.time > current.1)
                {
                    entry
                } else {
                    current
                }
            }
        });
    }
    match best {
        Some((_, time, discarded, kind)) => (time, discarded, kind.to_string()),
        None => (end, 0.0, "content_end".into()),
    }
}

// ---- Harmonic key routing (upstream TransitionPlanner key helpers) ----------
