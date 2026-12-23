//! Offline measurement of a rendered Automix handover.
//!
//! The render plays the *panned* fixtures — the outgoing on the left channel,
//! the incoming on the right — so each deck can be read on its own from the
//! mix. The truth sidecars written by `generate_automix_fixtures.py` say where
//! the sections, the vocals and the downbeats are.

use serde::Deserialize;

#[derive(Deserialize, Clone)]
pub struct Section {
    pub name: String,
    pub start: f64,
    pub end: f64,
}

#[derive(Deserialize, Clone)]
pub struct Truth {
    pub bpm: f64,
    pub style: String,
    pub downbeats: Vec<f64>,
    pub sections: Vec<Section>,
    pub vocal_spans: Vec<[f64; 2]>,
    pub music_end: f64,
}

pub fn load_truth(path: &std::path::Path) -> Option<Truth> {
    serde_json::from_str(&std::fs::read_to_string(path).ok()?).ok()
}

#[derive(Debug, Default, Clone)]
pub struct Measurement {
    /// Where, in the outgoing's own time, both decks are audible together.
    pub blend_start_out: f64,
    pub blend_end_out: f64,
    pub blend_seconds: f64,
    pub blend_bars: f64,
    /// Section of the outgoing at the blend start, and bars into it.
    pub out_section: String,
    pub out_bar_in_section: f64,
    /// Outgoing vocal seconds inside the blend.
    pub out_vocal_seconds: f64,
    /// Incoming section at its first audible frame, and incoming vocal seconds
    /// in the blend.
    pub in_section: String,
    pub in_vocal_seconds: f64,
    pub both_vocal_seconds: f64,
    /// Kick-onset offset between the decks inside the blend, in ms.
    pub kick_pairs: usize,
    pub drift_median_ms: f64,
    pub drift_p90_ms: f64,
    /// Grid offset between the decks by full-band onset cross-correlation in
    /// 2 s windows across the blend (1 ms resolution), where both decks are
    /// within 26 dB of their blend maximum: windows, median, worst.
    pub xcorr_windows: usize,
    pub xcorr_median_ms: f64,
    pub xcorr_max_ms: f64,
    /// Seconds in which both decks carry their full low end.
    pub bass_overlap_seconds: f64,
    /// Incoming downbeats' position in the outgoing bar, in beats (0 = on the
    /// outgoing's downbeat), median over the blend.
    pub bar_phase_beats: f64,
}

fn one_pole_lowpass(x: &[f32], rate: f64, hz: f64) -> Vec<f32> {
    let a = (-2.0 * std::f64::consts::PI * hz / rate).exp() as f32;
    let mut y = Vec::with_capacity(x.len());
    let mut s1 = 0.0f32;
    let mut s2 = 0.0f32;
    for &v in x {
        s1 = (1.0 - a) * v + a * s1;
        s2 = (1.0 - a) * s1 + a * s2;
        y.push(s2);
    }
    y
}

fn frames_rms(x: &[f32], frame: usize) -> Vec<f64> {
    x.chunks(frame)
        .map(|c| (c.iter().map(|v| (*v as f64) * (*v as f64)).sum::<f64>() / c.len().max(1) as f64).sqrt())
        .collect()
}

fn percentile(values: &[f64], p: f64) -> f64 {
    let mut v: Vec<f64> = values.iter().copied().filter(|x| x.is_finite()).collect();
    if v.is_empty() {
        return 0.0;
    }
    v.sort_by(|a, b| a.total_cmp(b));
    v[((v.len() - 1) as f64 * p) as usize]
}

/// Kick onsets (seconds) from the low band: a sharp rise of 5 ms energy over
/// the preceding 80 ms, with a refractory period.
fn kick_onsets(low: &[f32], rate: f64, from: f64, to: f64, refractory: f64) -> Vec<f64> {
    let frame = (rate * 0.005) as usize;
    let energy = frames_rms(low, frame);
    let frame_s = frame as f64 / rate;
    let lo = (from / frame_s).max(0.0) as usize;
    let hi = ((to / frame_s) as usize).min(energy.len());
    if hi <= lo + 20 {
        return Vec::new();
    }
    let peak = energy[lo..hi].iter().cloned().fold(0.0, f64::max);
    let mut onsets = Vec::new();
    let mut last = f64::NEG_INFINITY;
    for i in lo.max(16)..hi {
        let before = energy[i - 16..i].iter().sum::<f64>() / 16.0;
        let t = i as f64 * frame_s;
        if energy[i] > before * 3.0 && energy[i] > peak * 0.15 && t - last > refractory {
            onsets.push(t);
            last = t;
        }
    }
    onsets
}

fn overlap(a: (f64, f64), b: (f64, f64)) -> f64 {
    (a.1.min(b.1) - a.0.max(b.0)).max(0.0)
}

fn section_at(truth: &Truth, t: f64) -> (String, f64) {
    let beat = 60.0 / truth.bpm;
    for s in &truth.sections {
        if t >= s.start && t < s.end {
            return (s.name.clone(), (t - s.start) / (4.0 * beat));
        }
    }
    if t >= truth.music_end {
        ("ending".into(), 0.0)
    } else {
        ("before".into(), 0.0)
    }
}

/// `samples` is the interleaved capture, `start_at` where it starts in the
/// outgoing track; `cue`/`rate` are the plan's incoming cue and stretch, and
/// `in_start_out` the outgoing time at which the incoming started playing.
pub fn measure(
    samples: &[f32],
    device_rate: u32,
    start_at: f64,
    cue: f64,
    playback_rate: f64,
    out_truth: &Truth,
    in_truth: &Truth,
) -> Measurement {
    let rate = device_rate as f64;
    let left: Vec<f32> = samples.chunks_exact(2).map(|p| p[0]).collect();
    let right: Vec<f32> = samples.chunks_exact(2).map(|p| p[1]).collect();
    let frame = (rate * 0.05) as usize;
    let lrms = frames_rms(&left, frame);
    let rrms = frames_rms(&right, frame);
    let lref = percentile(&lrms, 0.9);
    let rref = percentile(&rrms, 0.9);
    let floor = 10f64.powf(-30.0 / 20.0);
    let frame_s = frame as f64 / rate;
    let both: Vec<bool> = lrms
        .iter()
        .zip(&rrms)
        .map(|(l, r)| *l > lref * floor && *r > rref * floor)
        .collect();
    let first = both.iter().position(|b| *b);
    let last = both.iter().rposition(|b| *b);
    let mut m = Measurement::default();
    let (Some(first), Some(last)) = (first, last) else {
        return m;
    };
    let t0 = first as f64 * frame_s;
    let t1 = (last + 1) as f64 * frame_s;
    // The incoming starts where its channel first sounds; its track time at
    // output time t is cue + (t - in_t0) * rate.
    let in_t0 = rrms.iter().position(|r| *r > rref * floor).unwrap_or(first) as f64 * frame_s;
    let to_in = |t: f64| cue + (t - in_t0) * playback_rate;
    m.blend_start_out = start_at + t0;
    m.blend_end_out = start_at + t1;
    m.blend_seconds = t1 - t0;
    let out_beat = 60.0 / out_truth.bpm;
    m.blend_bars = m.blend_seconds / (4.0 * out_beat);
    let (section, bar) = section_at(out_truth, m.blend_start_out);
    m.out_section = section;
    m.out_bar_in_section = bar;
    let out_window = (m.blend_start_out, m.blend_end_out);
    m.out_vocal_seconds = out_truth
        .vocal_spans
        .iter()
        .map(|s| overlap(out_window, (s[0], s[1])))
        .sum();
    let in_window = (to_in(t0), to_in(t1));
    m.in_section = section_at(in_truth, to_in(in_t0).max(cue)).0;
    m.in_vocal_seconds = in_truth
        .vocal_spans
        .iter()
        .map(|s| overlap(in_window, (s[0], s[1])) / playback_rate)
        .sum();
    // Both singing: sample the blend every 50 ms.
    let mut both_vocal = 0.0;
    let mut t = t0;
    while t < t1 {
        let o = start_at + t;
        let i = to_in(t);
        let out_sings = out_truth.vocal_spans.iter().any(|s| o >= s[0] && o < s[1]);
        let in_sings = in_truth.vocal_spans.iter().any(|s| i >= s[0] && i < s[1]);
        if out_sings && in_sings {
            both_vocal += 0.05;
        }
        t += 0.05;
    }
    m.both_vocal_seconds = both_vocal;

    // Kick phase.
    let llow = one_pole_lowpass(&left, rate, 100.0);
    let rlow = one_pole_lowpass(&right, rate, 100.0);
    let refractory = out_beat * 0.4;
    let lk = kick_onsets(&llow, rate, t0, t1, refractory);
    let rk = kick_onsets(&rlow, rate, t0, t1, refractory);
    if std::env::var("AUTOMIX_DEBUG_ONSETS").is_ok() {
        let fmt = |v: &[f64]| v.iter().map(|t| format!("{:.3}", start_at + t)).collect::<Vec<_>>().join(" ");
        eprintln!("L kicks (out time): {}", fmt(&lk));
        eprintln!("R kicks (out time): {}", fmt(&rk));
    }
    // Only kicks both decks are actually playing can flam: a kick 30 dB down
    // under a high-pass is an onset to the detector and silence to a listener.
    let low_l = frames_rms(&llow, frame);
    let low_r = frames_rms(&rlow, frame);
    let blend = first..(last + 1).min(low_l.len()).min(low_r.len());
    let max_l = low_l[blend.clone()].iter().cloned().fold(0.0, f64::max);
    let max_r = low_r[blend].iter().cloned().fold(0.0, f64::max);
    let audible = |t: f64| {
        let i = ((t / frame_s) as usize).min(low_l.len().min(low_r.len()).saturating_sub(1));
        let near = i.saturating_sub(1)..(i + 2).min(low_l.len().min(low_r.len()));
        let l = near.clone().map(|k| low_l[k]).fold(0.0, f64::max);
        let r = near.map(|k| low_r[k]).fold(0.0, f64::max);
        l > max_l * 0.1 && r > max_r * 0.1
    };
    let mut offsets: Vec<f64> = Vec::new();
    for l in lk.iter().filter(|l| audible(**l)) {
        if let Some(r) = rk
            .iter()
            .copied()
            .min_by(|a, b| (a - l).abs().total_cmp(&(b - l).abs()))
        {
            if (r - l).abs() <= out_beat / 2.0 {
                offsets.push(((r - l) * 1000.0).abs());
            }
        }
    }
    m.kick_pairs = offsets.len();
    m.drift_median_ms = percentile(&offsets, 0.5);
    m.drift_p90_ms = percentile(&offsets, 0.9);

    // Bass overlap: both low bands within 10 dB of their own blend maximum.
    let llb = frames_rms(&one_pole_lowpass(&left, rate, 120.0), frame);
    let rlb = frames_rms(&rlow, frame);
    let (a, b) = (first, last + 1);
    let lmax = llb[a..b].iter().cloned().fold(0.0, f64::max);
    let rmax = rlb[a..b].iter().cloned().fold(0.0, f64::max);
    let g = 10f64.powf(-10.0 / 20.0);
    m.bass_overlap_seconds = (a..b)
        .filter(|i| llb[*i] > lmax * g && rlb[*i] > rmax * g)
        .count() as f64
        * frame_s;

    // Bar phase: incoming downbeats inside the blend, placed on the outgoing
    // timeline, against the nearest outgoing downbeat at or before.
    let mut phases = Vec::new();
    for d in &in_truth.downbeats {
        let out_t = start_at + in_t0 + (d - cue) / playback_rate;
        if out_t < m.blend_start_out || out_t > m.blend_end_out {
            continue;
        }
        if let Some(prev) = out_truth.downbeats.iter().copied().filter(|x| *x <= out_t + 0.05).last() {
            let beats = (out_t - prev) / out_beat;
            phases.push(if beats > 3.5 { beats - 4.0 } else { beats });
        }
    }
    m.bar_phase_beats = percentile(&phases, 0.5);

    // Grid offset by cross-correlation.
    let ms = (rate * 0.001) as usize;
    let onset = |low: &[f32]| -> Vec<f64> {
        let env = frames_rms(low, ms);
        let mut out = vec![0.0; env.len()];
        for i in 1..env.len() {
            out[i] = (env[i] - env[i - 1]).max(0.0);
        }
        out
    };
    // Full band: the bass swap keeps the two low ends apart by design, but
    // both decks' hats and snares play through the whole blend.
    let (ol, or) = (onset(&left), onset(&right));
    let (el, er) = (frames_rms(&left, ms * 50), frames_rms(&right, ms * 50));
    let to_ms = |t: f64| (t * 1000.0) as usize;
    let (b0, b1) = (to_ms(t0) / 50, (to_ms(t1) / 50).min(el.len()).min(er.len()));
    let (ml, mr) = (
        el[b0..b1].iter().cloned().fold(0.0, f64::max),
        er[b0..b1].iter().cloned().fold(0.0, f64::max),
    );
    let mut lags = Vec::new();
    let mut w = t0;
    while w + 2.0 <= t1 {
        let (a, b) = (to_ms(w), to_ms(w + 2.0));
        let loud = |e: &[f64], max: f64| {
            let s = &e[(a / 50).min(e.len())..(b / 50).min(e.len())];
            !s.is_empty() && s.iter().sum::<f64>() / s.len() as f64 > max * 0.05
        };
        if std::env::var("AUTOMIX_DEBUG_ONSETS").is_ok() {
            eprintln!("xcorr window {w:.1}: L {} R {}", loud(&el, ml), loud(&er, mr));
        }
        if loud(&el, ml) && loud(&er, mr) && b + 60 < ol.len().min(or.len()) && a >= 60 {
            let mut best = (0i64, f64::NEG_INFINITY);
            for lag in -60i64..=60 {
                let mut acc = 0.0;
                for i in a..b {
                    acc += ol[i] * or[(i as i64 + lag) as usize];
                }
                if acc > best.1 {
                    best = (lag, acc);
                }
            }
            if std::env::var("AUTOMIX_DEBUG_LAGS").is_ok() {
                eprintln!("lag {w:.1}s {:+}ms", best.0);
            }
            lags.push(best.0.unsigned_abs() as f64);
        }
        w += 1.0;
    }
    m.xcorr_windows = lags.len();
    m.xcorr_median_ms = percentile(&lags, 0.5);
    m.xcorr_max_ms = lags.iter().cloned().fold(0.0, f64::max);
    m
}

pub fn line(label: &str, style: &str, m: &Measurement) -> String {
    format!(
        "{label}\t{style}\tblend={:.1}s ({:.1} bars) out={:.1}-{:.1}s [{} bar {:.1}] in=[{}] \
         vocals out={:.1}s in={:.1}s both={:.1}s kicks={} drift med={:.0}ms p90={:.0}ms \
         bar_phase={:+.2} beats bass_overlap={:.1}s grid={}w med={:.0}ms max={:.0}ms",
        m.blend_seconds,
        m.blend_bars,
        m.blend_start_out,
        m.blend_end_out,
        m.out_section,
        m.out_bar_in_section,
        m.in_section,
        m.out_vocal_seconds,
        m.in_vocal_seconds,
        m.both_vocal_seconds,
        m.kick_pairs,
        m.drift_median_ms,
        m.drift_p90_ms,
        m.bar_phase_beats,
        m.bass_overlap_seconds,
        m.xcorr_windows,
        m.xcorr_median_ms,
        m.xcorr_max_ms,
    )
}
