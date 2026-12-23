//! TransitionFilter (spec §3.5): verbatim port of upstream
//! `TransitionFilterProcessor` — trapezoidal-integrator state-variable
//! Butterworth LP/HP pair (24 dB/oct) with geometrically gliding cutoffs,
//! re-aimed per fade tick for bass hand-off during transitions.
//!
//! All constants are copied verbatim from upstream. The 16-bit PCM gate in the
//! Kotlin is a Media3-sink artifact; this f32 port keeps the clamp behaviour at
//! the unit range instead of int16.

const OPEN_HZ: f32 = 20_000.0;
const OFF_HZ: f32 = 20.0;
const MAX_HIGH_PASS_HZ: f32 = 2_000.0;
const MIN_HZ: f32 = 10.0;
const STAGES: usize = 2;
const BUTTERWORTH_Q: [f32; 2] = [0.54120, 1.30656];
const GLIDE_FRAMES: usize = 64;
const GLIDE_RATE: f32 = 0.05;
const SETTLED_HZ: f32 = 1.0;
const MAX_CUTOFF_FRACTION: f32 = 0.45;
/// Centre and Q of the mid dip: the vocal band (presence and intelligibility
/// sit around 1–3 kHz), broad enough to take a singer back without hollowing
/// the record.
const MID_DIP_HZ: f32 = 1_800.0;
const MID_DIP_Q: f32 = 0.7;
/// Deepest mid dip a caller may ask for.
pub const MAX_MID_DIP_DB: f32 = -12.0;
/// Per-64-frame-block step of the mid gain glide (linear gain), so a dip
/// moves over ~40 ms rather than in one step.
const MID_GLIDE_STEP: f32 = 0.02;

/// One filter instance per stream, driven by the crossfade execution loop —
/// upstream's `TransitionFilters.incoming/outgoing` shape.
pub struct TransitionFilter {
    channels: usize,
    sample_rate: u32,

    target_low_pass_hz: f32,
    target_high_pass_hz: f32,

    current_low_pass_hz: f32,
    current_high_pass_hz: f32,

    /// Two integrator states per second-order section, per channel:
    /// `[ic1, ic2]` pairs flattened as `channel * STAGES * 2 + stage * 2`.
    low_state: Vec<f32>,
    high_state: Vec<f32>,

    low_a1: [f32; STAGES],
    low_a2: [f32; STAGES],
    low_a3: [f32; STAGES],
    high_a1: [f32; STAGES],
    high_a2: [f32; STAGES],
    high_a3: [f32; STAGES],
    high_k: [f32; STAGES],

    /// Mid dip: a peaking cut at [`MID_DIP_HZ`]; linear gain at the centre,
    /// 1.0 meaning off. One TPT state-variable section per channel.
    target_mid_gain: f32,
    current_mid_gain: f32,
    mid_state: Vec<f32>,
    mid_a1: f32,
    mid_a2: f32,
    mid_a3: f32,
}

impl TransitionFilter {
    pub fn new(channels: usize, sample_rate: u32) -> Self {
        let mut filter = Self {
            channels: channels.max(1),
            sample_rate: sample_rate.max(1),
            target_low_pass_hz: OPEN_HZ,
            target_high_pass_hz: OFF_HZ,
            current_low_pass_hz: OPEN_HZ,
            current_high_pass_hz: OFF_HZ,
            low_state: Vec::new(),
            high_state: Vec::new(),
            low_a1: [0.0; STAGES],
            low_a2: [0.0; STAGES],
            low_a3: [0.0; STAGES],
            high_a1: [0.0; STAGES],
            high_a2: [0.0; STAGES],
            high_a3: [0.0; STAGES],
            high_k: [0.0; STAGES],
            target_mid_gain: 1.0,
            current_mid_gain: 1.0,
            mid_state: Vec::new(),
            mid_a1: 0.0,
            mid_a2: 0.0,
            mid_a3: 0.0,
        };
        filter.configure();
        filter.update_mid_coefficients();
        filter
    }

    pub fn active(&self) -> bool {
        self.target_low_pass_hz < OPEN_HZ
            || self.target_high_pass_hz > OFF_HZ
            || self.current_low_pass_hz < OPEN_HZ - 1.0
            || self.current_high_pass_hz > OFF_HZ + 0.01
            || self.target_mid_gain < 1.0
            || self.current_mid_gain < 1.0
    }

    pub fn sample_rate(&self) -> u32 {
        self.sample_rate
    }

    pub fn channels(&self) -> usize {
        self.channels
    }

    pub fn open_hz() -> f32 {
        OPEN_HZ
    }

    pub fn off_hz() -> f32 {
        OFF_HZ
    }

    /// The low-pass the filter is gliding to.
    pub(crate) fn target_low_pass_hz(&self) -> f32 {
        self.target_low_pass_hz
    }

    /// The high-pass the filter is gliding to.
    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn target_high_pass_hz(&self) -> f32 {
        self.target_high_pass_hz
    }

    /// Aims the filter. `low_pass_hz` at or above [`OPEN_HZ`] and
    /// `high_pass_hz` at or below [`OFF_HZ`] mean "not filtering".
    pub fn set_cutoffs(&mut self, low_pass_hz: f32, high_pass_hz: f32) {
        self.target_low_pass_hz = low_pass_hz.clamp(MIN_HZ, OPEN_HZ);
        self.target_high_pass_hz = high_pass_hz.clamp(OFF_HZ, MAX_HIGH_PASS_HZ);
    }

    /// Aims the mid dip, in dB at its centre: 0 is off, clamped to
    /// [`MAX_MID_DIP_DB`]. Glided, like the cutoffs.
    pub fn set_mid_dip_db(&mut self, db: f32) {
        let db = if db.is_finite() { db.clamp(MAX_MID_DIP_DB, 0.0) } else { 0.0 };
        self.target_mid_gain = 10f32.powf(db / 20.0);
    }

    /// Parks every stage — both cutoffs and the mid dip. Glided, not snapped.
    pub fn open(&mut self) {
        self.set_cutoffs(OPEN_HZ, OFF_HZ);
        self.set_mid_dip_db(0.0);
    }

    fn configure(&mut self) {
        self.low_state = vec![0.0; self.channels * STAGES * 2];
        self.high_state = vec![0.0; self.channels * STAGES * 2];
        self.mid_state = vec![0.0; self.channels * 2];
        self.current_low_pass_hz = self.target_low_pass_hz;
        self.current_high_pass_hz = self.target_high_pass_hz;
        self.current_mid_gain = self.target_mid_gain;
    }

    /// Flush — a seek or a fresh source. States zeroed and cutoffs snapped
    /// (not glided): there is no continuous signal for a glide to be
    /// continuous with.
    pub fn flush(&mut self) {
        self.low_state.fill(0.0);
        self.high_state.fill(0.0);
        self.mid_state.fill(0.0);
        self.current_low_pass_hz = self.target_low_pass_hz;
        self.current_high_pass_hz = self.target_high_pass_hz;
        self.current_mid_gain = self.target_mid_gain;
    }

    /// Processes interleaved f32 (`samples.len()` a multiple of `channels`).
    ///
    /// Parked at both ends *and* already settled there: nothing to do but hand
    /// the buffer straight through. The "already settled" half matters — a
    /// transition that has just finished is still gliding back open, and
    /// cutting the filter out from under that glide is the click it exists to
    /// avoid.
    pub fn process(&mut self, samples: &mut [f32]) {
        let ch = self.channels;
        if ch == 0 || samples.is_empty() || samples.len() % ch != 0 {
            return;
        }
        let frame_count = samples.len() / ch;

        let target_low = self.target_low_pass_hz;
        let target_high = self.target_high_pass_hz;
        let target_mid = self.target_mid_gain;
        let parked = target_low >= OPEN_HZ
            && target_high <= OFF_HZ
            && target_mid >= 1.0
            && self.current_mid_gain >= 1.0
            && self.current_low_pass_hz >= OPEN_HZ - SETTLED_HZ
            && self.current_high_pass_hz <= OFF_HZ + SETTLED_HZ;
        if parked {
            // The park threshold is wider than active()'s telemetry threshold.
            // Snap the settled state so it cannot stay "active" forever.
            if self.current_low_pass_hz != target_low || self.current_high_pass_hz != target_high {
                self.flush();
            }
            return;
        }

        let mut remaining = frame_count;
        let mut cursor = 0;
        while remaining > 0 {
            let block = remaining.min(GLIDE_FRAMES);
            self.current_low_pass_hz = Self::glide(self.current_low_pass_hz, target_low);
            self.current_high_pass_hz = Self::glide(self.current_high_pass_hz, target_high);
            let low_on = self.current_low_pass_hz < OPEN_HZ - SETTLED_HZ;
            let high_on = self.current_high_pass_hz > OFF_HZ + SETTLED_HZ;
            self.current_mid_gain = if self.current_mid_gain < target_mid {
                (self.current_mid_gain + MID_GLIDE_STEP).min(target_mid)
            } else {
                (self.current_mid_gain - MID_GLIDE_STEP).max(target_mid)
            };
            let mid_on = self.current_mid_gain < 1.0 || target_mid < 1.0;
            if !mid_on {
                // Fully released: clear the band state so a later dip starts
                // from rest rather than from a stale resonance.
                self.mid_state.fill(0.0);
            }
            if low_on {
                self.update_low_coefficients();
            }
            if high_on {
                self.update_high_coefficients();
            }

            for frame in 0..block {
                for channel in 0..ch {
                    let idx = cursor + frame * ch + channel;
                    let mut value = samples[idx];
                    if low_on {
                        value = self.low_pass(channel, value);
                    }
                    if high_on {
                        value = self.high_pass(channel, value);
                    }
                    if mid_on {
                        value = self.mid_dip(channel, value);
                    }
                    // Headroom preserved, matching upstream's float `process`
                    // path — no clamp here; the output boundary clamps.
                    samples[idx] = value;
                }
            }
            cursor += block * ch;
            remaining -= block;
        }
    }

    fn glide(current: f32, target: f32) -> f32 {
        let from = current.max(MIN_HZ).ln();
        let to = target.max(MIN_HZ).ln();
        (from + (to - from) * GLIDE_RATE).exp()
    }

    /// Highest cutoff the bilinear transform can still represent without warping to infinity.
    fn usable_cutoff(&self, hz: f32) -> f32 {
        hz.clamp(MIN_HZ, self.sample_rate as f32 * MAX_CUTOFF_FRACTION)
    }

    fn update_low_coefficients(&mut self) {
        let g = (core::f64::consts::PI * self.usable_cutoff(self.current_low_pass_hz) as f64
            / self.sample_rate as f64)
            .tan() as f32;
        for stage in 0..STAGES {
            let k = 1.0 / BUTTERWORTH_Q[stage];
            let a1 = 1.0 / (1.0 + g * (g + k));
            self.low_a1[stage] = a1;
            self.low_a2[stage] = g * a1;
            self.low_a3[stage] = g * (g * a1);
        }
    }

    fn update_high_coefficients(&mut self) {
        let g = (core::f64::consts::PI * self.usable_cutoff(self.current_high_pass_hz) as f64
            / self.sample_rate as f64)
            .tan() as f32;
        for stage in 0..STAGES {
            let k = 1.0 / BUTTERWORTH_Q[stage];
            let a1 = 1.0 / (1.0 + g * (g + k));
            self.high_a1[stage] = a1;
            self.high_a2[stage] = g * a1;
            self.high_a3[stage] = g * (g * a1);
            self.high_k[stage] = k;
        }
    }

    fn update_mid_coefficients(&mut self) {
        let g = (core::f64::consts::PI * self.usable_cutoff(MID_DIP_HZ) as f64
            / self.sample_rate as f64)
            .tan() as f32;
        let k = 1.0 / MID_DIP_Q;
        let a1 = 1.0 / (1.0 + g * (g + k));
        self.mid_a1 = a1;
        self.mid_a2 = g * a1;
        self.mid_a3 = g * (g * a1);
    }

    /// Peaking cut: the input less `(1 − gain)` of its unity-peak band-pass.
    fn mid_dip(&mut self, channel: usize, input: f32) -> f32 {
        let i = channel * 2;
        let ic1 = self.mid_state[i];
        let ic2 = self.mid_state[i + 1];
        let v3 = input - ic2;
        let v1 = self.mid_a1 * ic1 + self.mid_a2 * v3;
        let v2 = ic2 + self.mid_a2 * ic1 + self.mid_a3 * v3;
        self.mid_state[i] = 2.0 * v1 - ic1;
        self.mid_state[i + 1] = 2.0 * v2 - ic2;
        let band = v1 / MID_DIP_Q;
        input - (1.0 - self.current_mid_gain) * band
    }

    fn low_pass(&mut self, channel: usize, input: f32) -> f32 {
        let mut value = input;
        for stage in 0..STAGES {
            let i = (channel * STAGES + stage) * 2;
            let ic1 = self.low_state[i];
            let ic2 = self.low_state[i + 1];
            let v3 = value - ic2;
            let v1 = self.low_a1[stage] * ic1 + self.low_a2[stage] * v3;
            let v2 = ic2 + self.low_a2[stage] * ic1 + self.low_a3[stage] * v3;
            self.low_state[i] = 2.0 * v1 - ic1;
            self.low_state[i + 1] = 2.0 * v2 - ic2;
            value = v2;
        }
        value
    }

    fn high_pass(&mut self, channel: usize, input: f32) -> f32 {
        let mut value = input;
        for stage in 0..STAGES {
            let i = (channel * STAGES + stage) * 2;
            let ic1 = self.high_state[i];
            let ic2 = self.high_state[i + 1];
            let v3 = value - ic2;
            let v1 = self.high_a1[stage] * ic1 + self.high_a2[stage] * v3;
            let v2 = ic2 + self.high_a2[stage] * ic1 + self.high_a3[stage] * v3;
            self.high_state[i] = 2.0 * v1 - ic1;
            self.high_state[i + 1] = 2.0 * v2 - ic2;
            value -= self.high_k[stage] * v1 + v2;
        }
        value
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine(freq: f32, rate: u32, frames: usize) -> Vec<f32> {
        (0..frames * 2)
            .map(|i| {
                let t = (i / 2) as f32 / rate as f32;
                (2.0 * core::f32::consts::PI * freq * t).sin() * 0.5
            })
            .collect()
    }

    fn rms(buf: &[f32]) -> f32 {
        (buf.iter().map(|v| v * v).sum::<f32>() / buf.len() as f32).sqrt()
    }

    #[test]
    fn parked_state_is_an_exact_buffer_copy() {
        let mut filter = TransitionFilter::new(2, 48_000);
        let input = sine(1000.0, 48_000, 1024);
        let mut buf = input.clone();
        filter.process(&mut buf);
        assert_eq!(buf, input);
    }

    #[test]
    fn opening_a_used_filter_retires_its_active_state() {
        let mut filter = TransitionFilter::new(2, 48_000);
        filter.set_cutoffs(OPEN_HZ, 200.0);
        filter.flush();
        filter.open();
        for _ in 0..300 {
            filter.process(&mut vec![0.1; 512]);
        }
        assert!(
            !filter.active(),
            "The open filter remained marked active indefinitely"
        );
        let mut pcm = sine(100.0, 48_000, 512);
        let dry = pcm.clone();
        filter.process(&mut pcm);
        assert_eq!(pcm, dry);
    }

    #[test]
    fn low_pass_attenuates_above_cutoff_and_passes_below() {
        let mut filter = TransitionFilter::new(2, 48_000);
        // 24 dB/oct at cutoff: a tone at 8× cutoff should be crushed.
        filter.set_cutoffs(500.0, OFF_HZ);
        // Prime the glide to land at the target before measuring.
        for _ in 0..200 {
            let mut warm = sine(4000.0, 48_000, 64);
            filter.process(&mut warm);
        }
        let mut high = sine(4000.0, 48_000, 4096);
        filter.process(&mut high);
        let high_rms = rms(&high);

        filter.flush();
        filter.set_cutoffs(OPEN_HZ, OFF_HZ);
        for _ in 0..200 {
            let mut warm = sine(250.0, 48_000, 64);
            filter.process(&mut warm);
        }
        let mut low = sine(250.0, 48_000, 4096);
        filter.process(&mut low);
        let low_rms = rms(&low);

        // 4 kHz through a 500 Hz 4th-order LP: ≈ (4000/500)^-4.8 magnitude
        // vs the 250 Hz tone well inside the passband.
        assert!(
            low_rms > high_rms * 20.0,
            "passband {low_rms} should far exceed stopband {high_rms}"
        );
    }

    #[test]
    fn the_mid_dip_cuts_the_vocal_band_and_leaves_bass_and_air() {
        let rate = 48_000;
        let level = |freq: f32, db: f32| {
            let mut filter = TransitionFilter::new(2, rate);
            filter.set_mid_dip_db(db);
            for _ in 0..200 {
                filter.process(&mut sine(freq, rate, 64));
            }
            let mut tone = sine(freq, rate, 8192);
            filter.process(&mut tone);
            20.0 * (rms(&tone) / rms(&sine(freq, rate, 8192))).log10()
        };
        let centre = level(1_800.0, -6.0);
        assert!((-6.6..=-5.4).contains(&centre), "centre {centre:.2} dB");
        assert!(level(80.0, -6.0) > -0.6, "bass {:.2} dB", level(80.0, -6.0));
        assert!(level(14_000.0, -6.0) > -1.2, "air {:.2} dB", level(14_000.0, -6.0));
        // Off is an exact copy, and a released dip parks again.
        let mut filter = TransitionFilter::new(2, rate);
        filter.set_mid_dip_db(-6.0);
        for _ in 0..50 {
            filter.process(&mut sine(1_000.0, rate, 64));
        }
        filter.open();
        for _ in 0..200 {
            filter.process(&mut sine(1_000.0, rate, 64));
        }
        assert!(!filter.active());
        let mut pcm = sine(1_000.0, rate, 512);
        let dry = pcm.clone();
        filter.process(&mut pcm);
        assert_eq!(pcm, dry);
    }

    #[test]
    fn geometric_glide_travels_monotonically_toward_target() {
        let mut filter = TransitionFilter::new(2, 48_000);
        filter.flush();
        filter.set_cutoffs(1_000.0, OFF_HZ);
        // The private current cutoff is observable through behaviour: drive
        // single 64-frame blocks with the parked detection defeated by a
        // target below open — the glide must never jump discontinuously to
        // the target (that is the zipper-noise failure the glide exists to
        // prevent). Feed a block right after aiming and confirm it was
        // filtered (current cutoff still below 20000 - SETTLED after one
        // 30 ms-scale glide step).
        let mut block = sine(100.0, 48_000, 64);
        let before = block.clone();
        filter.process(&mut block);
        // After one GLIDE step from 20 kHz, the cutoff is far above 1 kHz, so
        // attenuation on a 100 Hz tone is negligible — but the parked
        // short-circuit must NOT have fired, i.e. state must have advanced.
        assert!(filter.current_low_pass_hz < OPEN_HZ - SETTLED_HZ);
        assert!(filter.current_low_pass_hz > 1_000.0);
        assert_ne!(block, before);
    }
}
