//! Skip-mix: a short DJ transition from the playhead into the next track when
//! the listener presses Next with Automix on, instead of a cut.
//!
//! The transition starts the moment the press arrives, so the change is heard
//! within a chunk: the outgoing's filter moves and the incoming starts rising
//! at once. What waits for the beat is the *landing*: the incoming is started
//! early by exactly the lead-in, so its chosen downbeat falls on the
//! outgoing's next downbeat (or next beat, when the downbeat is far off), and
//! the blend then runs a whole number of bars with the bass changing hands on
//! one of them. Grids that cannot be trusted, or tempos outside the stretch
//! band, get a fast filter fade instead; albums and podcasts a short plain
//! crossfade, as their planned transitions are; a skip while a skip-mix is
//! still sounding abandons it and fades quickly to the newest target.

use super::state::{MixerState, Phase, RetiringVoice, TransitionState};
use super::types::{TrackInfo, TransitionPlan, TransitionStyle};
use super::voice::{Voice, CHUNK_FRAMES};
use super::{accepts_analyzed_plan, prime_voice};
use crate::analyzer::SkipGrid;
use crate::sound::SoundMode;
use std::time::{Duration, Instant};

/// Every skip-mix plan's reason starts with this; curves and telemetry key
/// on it.
pub(crate) const SKIP_MIX_PREFIX: &str = "skip-mix:";
/// The soonest the landing may be: less than this and there is no pre-roll to
/// speak of, so the next grid point is taken.
pub(super) const SKIP_MIN_LEAD_SECONDS: f64 = 0.15;
/// A downbeat further off than this is not waited for; the next beat is.
pub(super) const SKIP_MAX_DOWNBEAT_WAIT_SECONDS: f64 = 2.0;
/// Beatmatched skip blends: two to four bars, about three to six seconds.
pub(super) const SKIP_MIN_BARS: u32 = 2;
pub(super) const SKIP_MAX_BARS: u32 = 4;
pub(super) const SKIP_MIN_SECONDS: f64 = 3.0;
pub(super) const SKIP_MAX_SECONDS: f64 = 6.0;
/// Fast equal-power filter fade for grids the stretch cannot hold.
pub(super) const SKIP_FILTER_SECONDS: f64 = 2.0;
/// Albums and podcasts: a plain short crossfade, never a DJ move.
pub(super) const SKIP_CROSSFADE_SECONDS: f64 = 2.0;
/// A skip while a skip-mix is still sounding: a quick fade to the newest
/// target, never a second blend stacked on the first.
pub(super) const SKIP_RAPID_SECONDS: f64 = 1.5;
/// Grids under this confidence are not beatmatched (planner's
/// `MIN_BEATMATCH_CONFIDENCE`), and the start is not quantized.
pub(super) const SKIP_MIN_CONFIDENCE: f64 = 0.55;
/// The planner's beatmatch stretch band.
pub(super) const SKIP_MAX_STRETCH: f64 = 0.08;
/// How long a not-yet-decodable incoming is waited for before the skip cuts.
pub(super) const SKIP_READY_WAIT: Duration = Duration::from_millis(1_500);
/// Beats of post-blend glide that walk a stretched incoming home.
const SKIP_GLIDE_BEATS: f64 = 4.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum SkipKind {
    Beatmatched,
    Filter,
    Crossfade,
    Rapid,
}

/// What the skip knows when it is pressed.
#[derive(Clone, Debug, Default)]
pub(super) struct SkipContext {
    /// Outgoing playhead (track seconds, next emitted sample).
    pub(super) now: f64,
    pub(super) out_remaining: Option<f64>,
    pub(super) out_grid: Option<SkipGrid>,
    pub(super) in_grid: Option<SkipGrid>,
    /// The incoming's chosen in-point: its first downbeat after any silent
    /// intro, as the pair's plan put it.
    pub(super) in_cue: f64,
    pub(super) in_duration: f64,
    /// The pair's planned (end-of-track) transition.
    pub(super) natural: TransitionPlan,
    /// A skip-mix was already sounding.
    pub(super) rapid: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub(super) struct SkipPlan {
    pub(super) kind: SkipKind,
    /// Where the incoming's in-point downbeat lands, outgoing seconds.
    pub(super) land_at: f64,
    /// From the press to the end of the blend.
    pub(super) fade_seconds: f64,
    pub(super) bars: u32,
    /// Where the incoming starts playing, its seconds.
    pub(super) incoming_start: f64,
    /// Incoming seconds per outgoing second.
    pub(super) rate: f64,
    pub(super) bass_swap_fraction: f64,
    pub(super) beat_seconds: f64,
}

fn trusted(grid: Option<&SkipGrid>) -> Option<&SkipGrid> {
    grid.filter(|g| {
        g.confidence >= SKIP_MIN_CONFIDENCE
            && g.beat_seconds.is_finite()
            && (0.25..=1.5).contains(&g.beat_seconds)
            && !g.downbeats.is_empty()
    })
}

/// The beat measured from the downbeats around `at` (a bar is four beats),
/// or the grid's own beat when there are too few of them there.
fn local_beat(grid: &SkipGrid, at: f64) -> f64 {
    let bar = 4.0 * grid.beat_seconds;
    let near: Vec<f64> = grid
        .downbeats
        .iter()
        .copied()
        .filter(|d| d.is_finite() && (d - at).abs() <= 8.0 * bar)
        .collect();
    if near.len() < 3 {
        return grid.beat_seconds;
    }
    let bars = ((near[near.len() - 1] - near[0]) / bar).round();
    if bars < 2.0 {
        return grid.beat_seconds;
    }
    let beat = (near[near.len() - 1] - near[0]) / bars / 4.0;
    if (beat / grid.beat_seconds - 1.0).abs() <= 0.03 {
        beat
    } else {
        grid.beat_seconds
    }
}

/// The outgoing grid point the skip lands on: the next downbeat when it is at
/// most a bar and [`SKIP_MAX_DOWNBEAT_WAIT_SECONDS`] away, else the next beat;
/// `now` itself without a trusted grid. Never sooner than
/// [`SKIP_MIN_LEAD_SECONDS`] after `now` when quantized.
pub(super) fn quantize_start(now: f64, grid: Option<&SkipGrid>) -> f64 {
    let Some(grid) = trusted(grid) else {
        return now;
    };
    let beat = local_beat(grid, now);
    let bar = 4.0 * beat;
    let earliest = now + SKIP_MIN_LEAD_SECONDS;
    // Phase from the last downbeat at or before the playhead; extrapolate
    // past the list's ends on the measured bar.
    let anchor = grid
        .downbeats
        .iter()
        .copied()
        .filter(|d| *d <= now)
        .fold(None, |_: Option<f64>, d| Some(d))
        .unwrap_or_else(|| {
            let first = grid.downbeats[0];
            first - ((first - now) / bar).ceil() * bar
        });
    let listed = grid.downbeats.iter().copied().find(|d| *d >= earliest - 1e-9);
    let extrapolated = anchor + ((earliest - anchor) / bar).ceil() * bar;
    let downbeat = listed
        .filter(|d| *d - now <= bar + SKIP_MIN_LEAD_SECONDS)
        .unwrap_or(extrapolated);
    if downbeat - now <= bar + 1e-9 && downbeat - now <= SKIP_MAX_DOWNBEAT_WAIT_SECONDS {
        return downbeat;
    }
    anchor + ((earliest - anchor) / beat).ceil() * beat
}

/// The tempo fold that puts the incoming beat in the outgoing's octave.
fn octave(out_beat: f64, in_beat: f64) -> f64 {
    let mut ratio = out_beat / in_beat; // incoming tempo over outgoing
    let mut fold = 1.0;
    // `fold` multiplies the incoming beat: an incoming at double time has
    // half the beat, so its beat is doubled to count in the outgoing's.
    while ratio > 1.5 {
        ratio /= 2.0;
        fold *= 2.0;
    }
    while ratio < 0.67 {
        ratio *= 2.0;
        fold /= 2.0;
    }
    fold
}

fn plain(kind: SkipKind, ctx: &SkipContext, seconds: f64) -> SkipPlan {
    let room = ctx.out_remaining.unwrap_or(f64::INFINITY).max(0.0);
    SkipPlan {
        kind,
        land_at: ctx.now,
        fade_seconds: seconds.min(room).max(0.25),
        bars: 0,
        incoming_start: ctx.in_cue.max(0.0),
        rate: 1.0,
        bass_swap_fraction: 0.5,
        beat_seconds: 0.0,
    }
}

/// The pair's own plan asks for no DJ move: an album played in order or a
/// podcast/live recording.
pub(super) fn natural_is_plain(plan: &TransitionPlan) -> bool {
    plan.style == TransitionStyle::Gapless
        || (plan.style == TransitionStyle::EqualPower
            && plan.reason.starts_with(crate::analyzer::SPOKEN_REASON))
}

/// The one-word mode a skip took, for the diagnostics log.
pub(super) fn kind_label(kind: SkipKind) -> &'static str {
    match kind {
        SkipKind::Beatmatched => "beatmatched",
        SkipKind::Filter => "filter-fade",
        SkipKind::Crossfade => "crossfade",
        SkipKind::Rapid => "rapid-fade",
    }
}

/// Plans the skip from `ctx`.
pub(super) fn plan_skip(ctx: &SkipContext) -> SkipPlan {
    if ctx.rapid {
        return plain(SkipKind::Rapid, ctx, SKIP_RAPID_SECONDS);
    }
    // An album played through (gapless) or spoken material (the planner's
    // `spoken:` fade): a plain crossfade, never a DJ move — but still an
    // audible one. Any other equal-power plan is the early safety overlap or
    // a no-grid fallback, i.e. analysis that has not landed: those are music,
    // and get the filter fade (or a beatmatch, when the cache has grids).
    if natural_is_plain(&ctx.natural) {
        return plain(SkipKind::Crossfade, ctx, SKIP_CROSSFADE_SECONDS);
    }
    let filter = plain(SkipKind::Filter, ctx, SKIP_FILTER_SECONDS);
    let (Some(out), Some(inc)) = (trusted(ctx.out_grid.as_ref()), trusted(ctx.in_grid.as_ref()))
    else {
        return filter;
    };
    let out_beat = local_beat(out, ctx.now);
    let in_beat = local_beat(inc, ctx.in_cue);
    let fold = octave(out_beat, in_beat);
    // Incoming seconds per outgoing second.
    let rate = in_beat * fold / out_beat;
    if !rate.is_finite() || (rate - 1.0).abs() > SKIP_MAX_STRETCH + 1e-9 {
        return filter;
    }
    let rate = if (rate - 1.0).abs() < 3e-4 { 1.0 } else { rate };
    let land_at = quantize_start(ctx.now, Some(out));
    let lead_in = (land_at - ctx.now).max(0.0);
    let bar = 4.0 * out_beat;
    // Bars count from the landing (the lead-in before it is the press being
    // answered, not the blend): the longest of 4..2 inside six seconds, two
    // for a record too slow for that, and one more for a fast one that would
    // be over in under three.
    let mut bars = (SKIP_MIN_BARS..=SKIP_MAX_BARS)
        .rev()
        .find(|n| *n as f64 * bar <= SKIP_MAX_SECONDS + 0.05)
        .unwrap_or(SKIP_MIN_BARS);
    while bars < SKIP_MAX_BARS && lead_in + bars as f64 * bar < SKIP_MIN_SECONDS {
        bars += 1;
    }
    let fade_seconds = lead_in + bars as f64 * bar;
    if ctx
        .out_remaining
        .is_some_and(|room| room < fade_seconds + 0.1)
    {
        return filter;
    }
    // The incoming's in-point downbeat lands on `land_at`; it starts early by
    // the lead-in at its matched rate. A cue too near the file start for
    // that takes the next incoming downbeat.
    let in_bar = 4.0 * in_beat * fold;
    let pre_roll = lead_in * rate;
    let mut landing = inc
        .downbeats
        .iter()
        .copied()
        .filter(|d| *d >= ctx.in_cue - 0.02)
        .collect::<Vec<_>>();
    if landing.is_empty() {
        landing.push(ctx.in_cue);
    }
    let mut target = landing[0];
    let mut step = 1;
    while target - pre_roll < 0.0 {
        target = landing
            .get(step)
            .copied()
            .unwrap_or(target + in_bar);
        step += 1;
    }
    if ctx.in_duration > 0.0 && target + bars as f64 * bar * rate > ctx.in_duration - 1.0 {
        return filter;
    }
    // The bass changes hands on the outgoing downbeat nearest the middle.
    let end = ctx.now + fade_seconds;
    let swap = out
        .downbeats
        .iter()
        .copied()
        .chain((0..=bars).map(|k| land_at + k as f64 * bar))
        .filter(|d| *d > ctx.now + 0.05 && *d < end - 0.05)
        .map(|d| (d - ctx.now) / fade_seconds)
        .min_by(|a, b| (a - 0.5).abs().total_cmp(&(b - 0.5).abs()))
        .unwrap_or(0.5);
    SkipPlan {
        kind: SkipKind::Beatmatched,
        land_at,
        fade_seconds,
        bars,
        incoming_start: target - pre_roll,
        rate,
        bass_swap_fraction: swap,
        beat_seconds: out_beat,
    }
}

/// The transition plan the mixer rides for `skip`.
pub(super) fn transition_plan(skip: &SkipPlan, now: f64, outgoing_duration: f64) -> TransitionPlan {
    let (style, filter_sweep, bass_swap) = match skip.kind {
        SkipKind::Beatmatched => (TransitionStyle::DjBlend, 0.0, true),
        SkipKind::Filter => (TransitionStyle::DjFilter, 1.0, true),
        SkipKind::Crossfade | SkipKind::Rapid => (TransitionStyle::EqualPower, 0.0, false),
    };
    let label = match skip.kind {
        SkipKind::Beatmatched => "beatmatched",
        SkipKind::Filter => "filter",
        SkipKind::Crossfade => "crossfade",
        SkipKind::Rapid => "rapid",
    };
    TransitionPlan {
        style,
        bass_swap,
        bass_swap_fraction: skip.bass_swap_fraction,
        filter_sweep,
        fade_seconds: skip.fade_seconds,
        transition_end_seconds: now + skip.fade_seconds,
        cue_seconds: skip.incoming_start,
        playback_rate: skip.rate,
        post_glide_seconds: if (skip.rate - 1.0).abs() > 1e-4 {
            SKIP_GLIDE_BEATS * skip.beat_seconds
        } else {
            0.0
        },
        outgoing_duration_seconds: outgoing_duration,
        beat_seconds: skip.beat_seconds,
        reason: format!(
            "{SKIP_MIX_PREFIX} {label} {:.2}s, {} bars, lands at {:.2}s",
            skip.fade_seconds, skip.bars, skip.land_at
        ),
        ..TransitionPlan::default()
    }
}

/// The outgoing's low-pass on a skip-mix: it starts moving at the press, so
/// the skip is heard within the first chunk even when the landing waits for
/// a downbeat — 20 kHz to 4 kHz over the first third of a second, then down
/// to 700 Hz by the end.
pub(super) fn skip_out_low_pass(progress: f64, fade_seconds: f64) -> f32 {
    let open = crate::transition_filter::TransitionFilter::open_hz() as f64;
    let early = if fade_seconds > 0.0 {
        (0.35 / fade_seconds).min(0.5)
    } else {
        0.5
    };
    let glide = |from: f64, to: f64, amount: f64| from * (to / from).powf(amount.clamp(0.0, 1.0));
    if progress <= early {
        glide(open, 4_000.0, progress / early) as f32
    } else {
        glide(4_000.0, 700.0, (progress - early) / (1.0 - early)) as f32
    }
}

/// A skip whose incoming could not be decoded yet.
pub(super) struct PendingSkip {
    pub(super) deadline: Instant,
}

/// What a waiting skip does next.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum SkipWait {
    Wait,
    Start,
    Cut,
}

pub(super) fn skip_wait(ready: bool, now: Instant, deadline: Instant) -> SkipWait {
    if ready {
        SkipWait::Start
    } else if now >= deadline {
        SkipWait::Cut
    } else {
        SkipWait::Wait
    }
}

fn has_audio(voice: &Voice) -> bool {
    voice.pending_dev.len().saturating_sub(voice.pending_dev_cursor) >= CHUNK_FRAMES * 2
}

impl MixerState {
    /// Records the mode a skip took where the app's diagnostics read it.
    pub(super) fn record_skip_mode(&self, mode: String) {
        log::info!("automix: skip mode {mode}");
        if let Ok(mut nerd) = self.nerd.lock() {
            nerd.last_skip_mode = mode;
        }
    }

    /// Mixes from the playhead into the next track. Returns the incoming
    /// track's info once the skip is under way (sounding, or waiting for its
    /// audio), `None` when there is nothing to mix into and the caller should
    /// take its existing skip path. Records the mode either way.
    pub(super) fn skip_with_mix(&mut self) -> Option<TrackInfo> {
        match self.try_skip_with_mix() {
            Ok(info) => Some(info),
            Err(reason) => {
                self.record_skip_mode(format!("cut ({reason})"));
                None
            }
        }
    }

    fn try_skip_with_mix(&mut self) -> Result<TrackInfo, &'static str> {
        if self.bit_perfect {
            return Err("bit-perfect output");
        }
        if !self.playing {
            return Err("paused");
        }
        if self.current.is_none() {
            return Err("nothing playing");
        }
        if self.hold_end {
            return Err("held at end");
        }
        let sounding = self
            .transition
            .as_ref()
            .is_some_and(|t| !accepts_analyzed_plan(t.phase, t.swap));
        let swap = self.transition.as_ref().is_some_and(|t| t.swap);
        if swap {
            return Err("source swap in flight");
        }
        let mut rapid = false;
        if sounding {
            // A blend is already audible. With a newer track queued, abandon
            // it — the outgoing ramps away, its incoming becomes the record
            // the new skip leaves from — and fade quickly to the newest
            // target. Without one, the caller completes the blend.
            if self.pending_next.is_none() {
                return Err("blend sounding, nothing newer queued");
            }
            self.pending_skip = None;
            self.bail();
            rapid = true;
        }
        let (mut voice, natural, cue) = if self
            .transition
            .as_ref()
            .is_some_and(|t| t.phase == Phase::Arming && !t.swap)
            && self.incoming.is_some()
        {
            let plan = self.transition.take().map(|t| t.plan).unwrap_or_default();
            let cue = plan.cue_seconds.max(0.0);
            (self.incoming.take().ok_or("no incoming")?, plan, cue)
        } else {
            let request = self.pending_next.take().ok_or("next track not armed")?;
            match Voice::open(
                &request,
                self.spatial_enabled && self.sound_mode == SoundMode::Enhanced,
                self.head_yaw,
                self.device_rate,
                self.playback_speed,
                self.pitch_semitones,
                self.skip_silence && self.sound_mode == SoundMode::Enhanced,
                true,
            ) {
                Ok(voice) => {
                    let cue = request.start_seconds.max(0.0);
                    (voice, request.plan.clone(), cue)
                }
                Err(e) => {
                    log::warn!("skip-mix could not open {}: {e}", request.title);
                    self.pending_next = Some(request);
                    return Err("incoming could not be opened");
                }
            }
        };
        let current = self.current.as_ref().ok_or("nothing playing")?;
        let ctx = SkipContext {
            now: current.emitted_position_seconds(),
            out_remaining: current.audible_remaining_seconds(),
            out_grid: crate::analyzer::cached_grid(&current.info.source),
            in_grid: crate::analyzer::cached_grid(&voice.info.source),
            in_cue: cue,
            in_duration: voice
                .known_duration
                .unwrap_or(voice.info.duration_seconds),
            natural,
            rapid,
        };
        let skip = plan_skip(&ctx);
        let plan = transition_plan(
            &skip,
            ctx.now,
            current.known_duration.unwrap_or(current.info.duration_seconds),
        );
        // Place the incoming where the plan starts it, at its matched rate.
        voice.gain = 0.0;
        voice.applied_gain = 0.0;
        voice.normalization_mode = self.loudness_mode;
        voice.dynamic = self.sound_mode == SoundMode::Dynamic;
        voice.base_plan_rate = skip.rate;
        voice.post_glide_seconds = plan.post_glide_seconds;
        voice.base_position = 0.0;
        voice.reset_processing();
        if let Err(e) = voice.decoder.seek_seconds(skip.incoming_start) {
            log::warn!("skip-mix could not seek to {:.2}s: {e}", skip.incoming_start);
        }
        voice.set_plan_rate(skip.rate);
        voice.arm_transition_match(self.current.as_ref(), self.loudness_enabled);
        prime_voice(&mut voice, self.device_rate);
        let info = voice.info.clone();
        let ready = has_audio(&voice);
        log::info!(
            "automix: skip-mix {:?} fade={:.2}s bars={} land_at={:.2}s incoming_start={:.2}s \
             rate={:.4} ready={ready}",
            skip.kind,
            skip.fade_seconds,
            skip.bars,
            skip.land_at,
            skip.incoming_start,
            skip.rate,
        );
        self.incoming = Some(voice);
        self.transition = Some(TransitionState {
            phase: Phase::Arming,
            fade_frames: (skip.fade_seconds * self.device_rate.max(1) as f64).round() as u64,
            handed_off: false,
            plan,
            arm_deadline: Instant::now() + SKIP_READY_WAIT + Duration::from_secs(1),
            swap: false,
            fx: None,
            effect_start_frame: 0,
            effect_input_gain: None,
        });
        let grids = match (ctx.out_grid.is_some(), ctx.in_grid.is_some()) {
            (true, true) => "both grids",
            (true, false) => "no incoming grid",
            (false, true) => "no outgoing grid",
            (false, false) => "no analysis",
        };
        self.record_skip_mode(format!(
            "{} {:.1}s ({grids}{}{})",
            kind_label(skip.kind),
            skip.fade_seconds,
            if skip.bars > 0 { format!(", {} bars", skip.bars) } else { String::new() },
            if ready { "" } else { ", waiting for audio" },
        ));
        if ready {
            self.start_fade();
        } else {
            self.pending_skip = Some(PendingSkip {
                deadline: Instant::now() + SKIP_READY_WAIT,
            });
        }
        Ok(info)
    }

    /// Drives a skip that is waiting for its incoming's first audio: starts a
    /// fast filter fade from wherever the playhead is once audio arrives, or
    /// cuts over when it has not within [`SKIP_READY_WAIT`]. Returns true
    /// while a skip is waiting (the ordinary fade start must not run).
    pub(super) fn poll_pending_skip(&mut self) -> bool {
        let Some(pending) = &self.pending_skip else {
            return false;
        };
        let deadline = pending.deadline;
        let armed = self
            .transition
            .as_ref()
            .is_some_and(|t| t.phase == Phase::Arming && !t.swap);
        if !armed || self.incoming.is_none() {
            self.pending_skip = None;
            return false;
        }
        let device_rate = self.device_rate;
        let ready = self.incoming.as_mut().is_some_and(|voice| {
            prime_voice(voice, device_rate);
            has_audio(voice)
        });
        match skip_wait(ready, Instant::now(), deadline) {
            SkipWait::Wait => true,
            SkipWait::Start => {
                self.pending_skip = None;
                // The landing the plan aimed at has passed; the grid is no
                // longer the point. A fast filter fade from here.
                let now = self
                    .current
                    .as_ref()
                    .map(|c| c.emitted_position_seconds())
                    .unwrap_or(0.0);
                let room = self.current.as_ref().and_then(|c| c.audible_remaining_seconds());
                let duration = self
                    .current
                    .as_ref()
                    .and_then(|c| c.known_duration)
                    .unwrap_or(0.0);
                let ctx = SkipContext {
                    now,
                    out_remaining: room,
                    ..SkipContext::default()
                };
                let skip = plain(SkipKind::Filter, &ctx, SKIP_FILTER_SECONDS);
                let mut plan = transition_plan(&skip, now, duration);
                if let Some(t) = &self.transition {
                    plan.cue_seconds = t.plan.cue_seconds;
                }
                if let Some(voice) = &mut self.incoming {
                    voice.base_plan_rate = 1.0;
                    voice.post_glide_seconds = 0.0;
                    voice.release_plan_stretch(self.playback_speed, self.device_rate);
                }
                if let Some(t) = &mut self.transition {
                    t.fade_frames = (skip.fade_seconds * device_rate.max(1) as f64).round() as u64;
                    t.plan = plan;
                }
                self.record_skip_mode(format!(
                    "filter-fade {:.1}s (incoming audio arrived late)",
                    skip.fade_seconds
                ));
                self.start_fade();
                false
            }
            SkipWait::Cut => {
                self.pending_skip = None;
                self.record_skip_mode("cut (incoming not ready after 1.5 s)".into());
                log::info!("automix: skip-mix incoming not ready after 1.5 s; cutting");
                self.cut_to_incoming();
                false
            }
        }
    }

    /// The incoming takes over now; the outgoing ramps away over the bail
    /// window rather than stopping on a sample.
    pub(super) fn cut_to_incoming(&mut self) {
        if let Some(mut current) = self.current.take() {
            let from_gain = current.gain;
            current.filter.open();
            self.retiring.push(RetiringVoice {
                voice: current,
                from_gain,
                started_at: Instant::now(),
            });
        }
        self.promote_incoming();
    }
}
