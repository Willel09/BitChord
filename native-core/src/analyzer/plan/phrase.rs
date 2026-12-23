//! Bar-aligned beatmatched windows: where a DJ would actually mix two records
//! that share a tempo.
//!
//! The adaptive planner chose a blend *length* in seconds and then snapped its
//! start to something nearby, and the incoming's cue fell out of
//! `handoff − fade × rate` — a time that is on no particular beat of the
//! incoming record. On the synthetic corpus that put the incoming's kicks half
//! a beat off the outgoing's (220 ms) on a 128 → 126 pair, and every blend
//! started inside the last chorus with the outgoing still singing. A DJ does
//! the reverse: pick the bar the outgoing leaves on, start the next record on
//! its own downbeat, ride a whole number of bars, and hold the tempos together
//! with a stretch measured from the two grids where they will actually play.

use super::analysis::Analysis;
use super::cue::beat_seconds_of;
use super::{MAX_BEATMATCH_STRETCH, MAX_CUE_FRACTION, MAX_CUE_SECONDS, MIN_CLEARANCE_SECONDS};
use super::VOCAL_ACTIVE_THRESHOLD;

/// How far past the anchor a blend's last bar may run, in bars.
const END_TOLERANCE_BARS: f64 = 0.17;

/// A beatmatched blend laid on both grids.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(super) struct BarWindow {
    /// Outgoing downbeat the blend starts on.
    pub(super) start: f64,
    /// Whole bars of the outgoing.
    pub(super) fade: f64,
    pub(super) bars: u32,
    /// Incoming downbeat it starts playing from.
    pub(super) cue: f64,
    /// Incoming track seconds per outgoing second.
    pub(super) rate: f64,
    /// The outgoing's beat across the blend, measured.
    pub(super) beat: f64,
    /// No outgoing vocal inside the blend.
    pub(super) vocal_free: bool,
    /// The start is a phrase boundary.
    pub(super) phrase: bool,
}

/// The beat period across `[from, to]`, by a least-squares fit of the
/// downbeats there (a bar is four beats). `None` with fewer than three
/// downbeats in the window, or a fit that disagrees with the track's tempo by
/// more than 3 % (a grid the window cannot be trusted on).
pub(super) fn local_beat(analysis: &Analysis, from: f64, to: f64) -> Option<f64> {
    let nominal = beat_seconds_of(analysis);
    if nominal <= 0.0 {
        return None;
    }
    let bar = 4.0 * nominal;
    let downbeats: Vec<f64> = analysis
        .downbeats
        .iter()
        .copied()
        .filter(|d| d.is_finite() && *d >= from && *d <= to)
        .collect();
    if downbeats.len() < 3 {
        return None;
    }
    let first = downbeats[0];
    // Bar index of each downbeat, so a missed one does not bend the fit.
    let points: Vec<(f64, f64)> = downbeats
        .iter()
        .map(|d| (((d - first) / bar).round(), *d))
        .collect();
    let n = points.len() as f64;
    let mean_x = points.iter().map(|p| p.0).sum::<f64>() / n;
    let mean_y = points.iter().map(|p| p.1).sum::<f64>() / n;
    let sxx: f64 = points.iter().map(|p| (p.0 - mean_x).powi(2)).sum();
    if sxx <= 0.0 {
        return None;
    }
    let sxy: f64 = points.iter().map(|p| (p.0 - mean_x) * (p.1 - mean_y)).sum();
    let beat = sxy / sxx / 4.0;
    ((beat / nominal - 1.0).abs() <= 0.03).then_some(beat)
}

/// Which of the outgoing's bars carry a voice, as `(downbeat, sung)`.
///
/// Read per bar, against the track's own range rather than one absolute
/// threshold: a DSP mask reads a sung chorus at 0.5–0.6 and a pad-only outro
/// at 0.3, both under the 0.6 frame threshold the vocal-clash checks use for
/// model masks. A bar is sung when its mean mask sits above the midpoint of the
/// track's 20th and 80th percentile bars (kept within 0.35–0.6). An empty or
/// misaligned mask reads as unsung everywhere — no evidence, no penalty.
pub(super) fn sung_bars(analysis: &Analysis) -> Vec<(f64, bool)> {
    let mask = &analysis.vocal_activity_mask;
    let curve = &analysis.energy_curve;
    if mask.is_empty() || mask.len() != curve.len() || analysis.downbeats.len() < 2 {
        return Vec::new();
    }
    let means: Vec<(f64, f64)> = analysis
        .downbeats
        .windows(2)
        .map(|w| (w[0], bar_stats(analysis, w[0], w[1]).0))
        .collect();
    let mut sorted: Vec<f64> = means.iter().map(|m| m.1).filter(|m| m.is_finite()).collect();
    if sorted.len() < 4 {
        return Vec::new();
    }
    sorted.sort_by(|a, b| a.total_cmp(b));
    let at = |q: f64| sorted[((sorted.len() - 1) as f64 * q).round() as usize];
    let threshold = (0.5 * (at(0.2) + at(0.8))).clamp(0.35, VOCAL_ACTIVE_THRESHOLD);
    means.into_iter().map(|(d, m)| (d, m >= threshold)).collect()
}

/// The outgoing's first unsung downbeat after its last sung bar before
/// `before`: where the singer has finished. `None` without a usable mask or
/// with no sung bar before `before`.
pub(super) fn after_last_vocal(analysis: &Analysis, before: f64) -> Option<f64> {
    let sung = sung_bars(analysis);
    let last = sung.iter().rposition(|(at, v)| *v && *at < before)?;
    sung.get(last + 1).map(|(at, _)| *at).filter(|at| *at <= before)
}

/// Lays a beatmatched blend of `target_bars` (at least `min_bars`) that ends
/// by `mix_end` on the outgoing and starts the incoming at its first downbeat
/// at or after `entry`.
///
/// Placement, in order of preference: the fewest sung outgoing bars inside the
/// blend (so it runs in the outro, past the last chorus), then the longest
/// blend up to `target_bars`, then a start on a phrase boundary. `max_fade` bounds
/// the blend in seconds. `None` when either grid is unusable here, the incoming
/// has no downbeat near its entry, the two tempos are outside the stretch band,
/// or there is no room for `min_bars`.
pub(super) fn bar_window(
    outgoing: &Analysis,
    incoming: &Analysis,
    mix_end: f64,
    entry: f64,
    target_bars: u32,
    min_bars: u32,
    max_fade: f64,
    octave: f64,
) -> Option<BarWindow> {
    if target_bars < min_bars || min_bars == 0 || mix_end <= 0.0 {
        return None;
    }
    let nominal_out = beat_seconds_of(outgoing);
    if nominal_out <= 0.0 {
        return None;
    }
    let horizon = (target_bars as f64 + 8.0) * 4.0 * nominal_out;
    let out_beat = local_beat(outgoing, (mix_end - horizon).max(0.0), mix_end + 0.05)
        .unwrap_or(nominal_out);
    let bar = 4.0 * out_beat;

    // The incoming starts on its own downbeat, inside the mix-in bounds the
    // decks enforce (eight seconds, 6 % of the record).
    let cue_cap = MAX_CUE_SECONDS.min(if incoming.duration > 0.0 {
        incoming.duration * MAX_CUE_FRACTION
    } else {
        MAX_CUE_SECONDS
    });
    let cue = incoming
        .downbeats
        .iter()
        .copied()
        .filter(|d| d.is_finite() && *d >= entry - 0.02)
        .min_by(|a, b| a.total_cmp(b))
        .filter(|d| *d <= entry.max(0.0) + cue_cap.max(0.0) && *d <= cue_cap.max(entry + 0.02))?;
    let nominal_in = beat_seconds_of(incoming);
    if nominal_in <= 0.0 {
        return None;
    }
    let in_span = (target_bars as f64 + 4.0) * 4.0 * nominal_in * octave.max(1e-6);
    let in_beat = local_beat(incoming, cue - 0.05, cue + in_span).unwrap_or(nominal_in);
    // Incoming track seconds per outgoing second: its beat (counted in the
    // outgoing's octave) over the outgoing's.
    let rate = in_beat * octave / out_beat;
    if !rate.is_finite() || (rate - 1.0).abs() > MAX_BEATMATCH_STRETCH + 1e-9 {
        return None;
    }

    // Room on the incoming: the blend plus the clearance after it.
    let in_room = if incoming.duration > 0.0 {
        ((incoming.duration - MIN_CLEARANCE_SECONDS - cue) / rate).max(0.0)
    } else {
        f64::INFINITY
    };
    let max_bars = ((max_fade.min(in_room) / bar) + END_TOLERANCE_BARS).floor().max(0.0) as u32;
    let target = target_bars.min(max_bars);
    if target < min_bars {
        return None;
    }

    let sung = sung_bars(outgoing);
    if log::log_enabled!(log::Level::Debug) {
        let row: Vec<String> = sung
            .iter()
            .filter(|(d, _)| *d >= mix_end - horizon && *d <= mix_end)
            .map(|(d, v)| format!("{d:.0}{}", if *v { "*" } else { "" }))
            .collect();
        log::debug!("bar window: mix_end={mix_end:.2} bars {}", row.join(" "));
    }
    let phrases = &outgoing.phrase_boundaries;
    let earliest = mix_end - target as f64 * bar - out_beat * 0.5;
    let latest = mix_end - (min_bars as f64 - END_TOLERANCE_BARS) * bar + 0.05;
    let mut best: Option<(f64, BarWindow)> = None;
    for &d in outgoing
        .downbeats
        .iter()
        .filter(|d| d.is_finite() && **d >= earliest.max(0.0) && **d <= latest)
    {
        // A blend may overrun the anchor by a sixth of a bar: the content end
        // is a silence gate's reading, a few hundred ms inside the last bar,
        // and losing the whole bar to it cost every outro its eighth bar.
        let bars = (((mix_end - d) / bar) + END_TOLERANCE_BARS).floor().max(0.0) as u32;
        let bars = bars.min(target);
        if bars < min_bars {
            continue;
        }
        let end = d + bars as f64 * bar;
        let sung_inside = sung
            .iter()
            .filter(|(at, v)| *v && *at >= d - 0.1 && *at < end - 0.1)
            .count();
        let vocal_free = sung_inside == 0;
        // The phrase a DJ mixes out on is the one the singer just finished:
        // the first bar after the last sung run. The detector's own phrase
        // boundaries are a weaker cue (they land a bar or two off on the
        // synthetic corpus), worth less than a bar of length.
        let after_vocal = sung
            .iter()
            .position(|(at, _)| (at - d).abs() < 0.1)
            .is_some_and(|i| i > 0 && !sung[i].1 && sung[i - 1].1);
        let detected = phrases.iter().any(|p| (p - d).abs() < 0.15);
        let phrase = after_vocal || detected;
        // Out of the vocals first (a sung bar costs five bars of length);
        // then length, two points a bar; then the phrase.
        let score = -10.0 * sung_inside as f64
            + bars as f64 * 2.0
            + if after_vocal { 3.0 } else { 0.0 }
            + if detected { 1.5 } else { 0.0 };
        let window = BarWindow {
            start: d,
            fade: bars as f64 * bar,
            bars,
            cue,
            rate,
            beat: out_beat,
            vocal_free,
            phrase,
        };
        if best.is_none_or(|(s, _)| score > s) {
            best = Some((score, window));
        }
    }
    // Re-measure both grids over the window itself: a record that pushes or
    // drags (live drums, a DJ edit) has a different tempo across its last
    // sixteen bars than across the forty the search looked at.
    best.map(|(_, w)| refine(outgoing, incoming, w, octave))
}

/// `window` with its beat, length and stretch fitted to the bars it covers.
fn refine(outgoing: &Analysis, incoming: &Analysis, window: BarWindow, octave: f64) -> BarWindow {
    let end = window.start + window.fade;
    let Some(beat) = local_beat(outgoing, window.start - 0.05, end + 0.05) else {
        return window;
    };
    let in_end = window.cue + window.fade * window.rate;
    let in_beat = local_beat(incoming, window.cue - 0.05, in_end + 0.05)
        .unwrap_or(window.rate * window.beat / octave.max(1e-6));
    let rate = in_beat * octave / beat;
    if !rate.is_finite() || (rate - 1.0).abs() > MAX_BEATMATCH_STRETCH + 1e-9 {
        return window;
    }
    BarWindow {
        fade: window.bars as f64 * 4.0 * beat,
        rate,
        beat,
        ..window
    }
}

/// The bass swap for a bar-aligned blend: the planner's chosen fraction moved
/// to the nearest bar line, kept inside the middle of the blend (a quarter to
/// seven eighths), so the low end changes hands on a downbeat.
pub(super) fn swap_on_a_bar(fraction: f64, bars: u32) -> f64 {
    if bars < 2 {
        return fraction.clamp(0.3, 0.85);
    }
    let b = bars as f64;
    let lowest = (b * 0.25).ceil().max(1.0);
    let highest = (b * 0.875).floor().max(lowest).min(b - 1.0);
    let bar = (fraction * b).round().clamp(lowest, highest);
    bar / b
}

/// Mean vocal mask and mean energy over `[from, to)`.
fn bar_stats(analysis: &Analysis, from: f64, to: f64) -> (f64, f64) {
    let mut mask = 0.0;
    let mut energy = 0.0;
    let mut n = 0.0;
    for (index, point) in analysis.energy_curve.iter().enumerate() {
        if point.time >= from && point.time < to {
            energy += point.energy;
            mask += analysis.vocal_activity_mask.get(index).copied().unwrap_or(0.0);
            n += 1.0;
        }
    }
    if n > 0.0 {
        (mask / n, energy / n)
    } else {
        (0.0, 0.0)
    }
}
