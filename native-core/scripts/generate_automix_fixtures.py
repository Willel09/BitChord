#!/usr/bin/env python3
"""Generate synthetic Automix fixtures (not checked in — see README).

Two sets:

* ``fixtures/automix/NN-{out,in}.wav`` — the original short pairs (< 45 s,
  so the planner gives them a plain crossfade). Kept for the score smoke test.
* ``fixtures/automix/long/NN-{out,in}.wav`` — three-to-four-minute,
  genre-ish tracks with real arrangement: an instrumental intro, verses and
  choruses with a vocal-band part, a bridge, an instrumental outro and either a
  fade-out or a cold ending. Each has a ``.json`` sidecar with the truth
  (tempo, downbeats, sections, vocal spans), and a panned twin under
  ``long/panned/`` — the outgoing on the left channel only, the incoming on the
  right only — so an offline render keeps the two decks apart and the
  measurement can read each one's kicks separately
  (``cargo run --release --example automix_render -- --measure-dir
  native-core/fixtures/automix/long``).

Pure standard library (no numpy), so it is slow-ish: about a minute.
"""

from __future__ import annotations

import array
import json
import math
import random
import struct
import sys
import wave
from pathlib import Path

RATE = 22_050  # enough for tempo/envelope; keeps fixtures small


# ---- the original short pairs ------------------------------------------------


def write_stereo(path: Path, samples: list[float]) -> None:
    with wave.open(str(path), "w") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(RATE)
        frames = bytearray()
        for s in samples:
            v = max(-1.0, min(1.0, s))
            i = int(v * 32767)
            frames += struct.pack("<hh", i, i)
        w.writeframes(frames)


def synth(
    duration: float,
    bpm: float,
    freq: float,
    amp: float = 0.35,
    fade_out: float = 0.0,
    silence_tail: float = 0.0,
    click: bool = True,
) -> list[float]:
    n = int(duration * RATE)
    beat = 60.0 / bpm
    samples: list[float] = []
    for i in range(n):
        t = i / RATE
        tone = amp * math.sin(2 * math.pi * freq * t)
        tone += amp * 0.25 * math.sin(2 * math.pi * freq * 2 * t)
        tone += amp * 0.4 * math.sin(2 * math.pi * (freq / 4) * t)
        if click and (t % beat) < 0.012:
            tone += 0.55 * math.exp(-((t % beat) * 80))
        if t < 4.0:
            env = 0.35 + 0.65 * (t / 4.0)
        elif t > duration - 8.0:
            env = max(0.15, (duration - t) / 8.0)
        else:
            env = 1.0
        if fade_out > 0 and t > duration - fade_out:
            env *= max(0.0, (duration - t) / fade_out)
        samples.append(tone * env)
    if silence_tail > 0:
        samples.extend([0.0] * int(silence_tail * RATE))
    return samples


def short_pairs(out_dir: Path) -> None:
    write_stereo(out_dir / "01-out.wav", synth(45.0, 120.0, 220.0, fade_out=6.0, silence_tail=2.0))
    write_stereo(out_dir / "01-in.wav", synth(40.0, 122.0, 246.94, amp=0.32))
    write_stereo(out_dir / "02-out.wav", synth(42.0, 96.0, 196.0, fade_out=5.0))
    write_stereo(out_dir / "02-in.wav", synth(38.0, 148.0, 329.63, amp=0.3))
    write_stereo(out_dir / "03-out.wav", synth(50.0, 110.0, 164.81, amp=0.4, fade_out=10.0, silence_tail=4.0))
    write_stereo(out_dir / "03-in.wav", synth(36.0, 112.0, 174.61, amp=0.33))


# ---- long arranged tracks ----------------------------------------------------

# (name, bars, drums, bass, vocal, pad, level)
ARRANGEMENT = [
    ("intro", 8, "light", True, False, True, 0.75),
    ("verse", 16, "full", True, True, True, 0.85),
    ("chorus", 8, "full", True, True, True, 1.0),
    ("verse", 16, "full", True, True, True, 0.85),
    ("chorus", 8, "full", True, True, True, 1.0),
    ("bridge", 8, "light", False, False, True, 0.7),
    ("chorus", 8, "full", True, True, True, 1.0),
    ("outro", 8, "full", True, False, True, 0.85),
]

NOTE = {"C": 0, "C#": 1, "D": 2, "D#": 3, "E": 4, "F": 5, "F#": 6, "G": 7, "G#": 8, "A": 9, "A#": 10, "B": 11}


def midi_hz(m: float) -> float:
    return 440.0 * 2 ** ((m - 69) / 12)


class Track:
    def __init__(self, seconds: float) -> None:
        self.buf = array.array("f", bytes(4 * int(seconds * RATE)))

    def add(self, at: float, samples: list[float], gain: float = 1.0) -> None:
        start = int(at * RATE)
        buf = self.buf
        n = len(buf)
        for k, s in enumerate(samples):
            i = start + k
            if i >= n:
                break
            if i >= 0:
                buf[i] += s * gain


def kick() -> list[float]:
    out = []
    phase = 0.0
    for k in range(int(0.35 * RATE)):
        t = k / RATE
        f = 50 + 90 * math.exp(-t * 30)
        phase += 2 * math.pi * f / RATE
        out.append(math.sin(phase) * math.exp(-t * 9) * 0.9)
    return out


def snare(rng: random.Random) -> list[float]:
    out = []
    for k in range(int(0.22 * RATE)):
        t = k / RATE
        body = math.sin(2 * math.pi * 210 * t) * math.exp(-t * 25) * 0.25
        noise = (rng.random() * 2 - 1) * math.exp(-t * 18) * 0.35
        out.append(body + noise)
    return out


def hat(rng: random.Random) -> list[float]:
    out = []
    prev = 0.0
    for k in range(int(0.05 * RATE)):
        t = k / RATE
        n = rng.random() * 2 - 1
        hp = n - prev  # crude high-pass
        prev = n
        out.append(hp * math.exp(-t * 90) * 0.12)
    return out


def tone(freq: float, seconds: float, partials: list[float], attack: float, decay: float) -> list[float]:
    out = []
    n = int(seconds * RATE)
    for k in range(n):
        t = k / RATE
        env = min(1.0, t / attack) * math.exp(-t * decay)
        tail = min(1.0, (n - k) / (0.01 * RATE))
        s = 0.0
        for h, a in enumerate(partials, start=1):
            s += a * math.sin(2 * math.pi * freq * h * t)
        out.append(s * env * tail)
    return out


def vowel_partials(f0: float, formants: tuple[float, ...]) -> list[float]:
    """Harmonic weights shaped by formant peaks: a vocal-band timbre."""
    weights = []
    for h in range(1, 13):
        f = f0 * h
        w = sum(math.exp(-((f - fm) / 180.0) ** 2) for fm in formants) + 0.15 / h
        weights.append(w * 0.11)
    return weights


def beat_times(bpm: float, total_beats: int, swing: float, drift: float, jitter: float, rng: random.Random, start: float):
    """Quarter-note times. `drift` is a slow tempo wander (fraction), `jitter`
    a per-hit human timing error (seconds)."""
    times = []
    t = start
    for b in range(total_beats + 1):
        times.append(t + (rng.gauss(0, jitter) if jitter else 0.0))
        local = bpm * (1.0 + drift * math.sin(2 * math.pi * b / 96.0))
        t += 60.0 / local
    return times


def build(spec: dict, rng: random.Random):
    bpm = spec["bpm"]
    lead = spec.get("silent_intro", 0.0)
    bars = sum(s[1] for s in ARRANGEMENT)
    total_beats = bars * 4
    beats = beat_times(bpm, total_beats, spec.get("swing", 0.5), spec.get("drift", 0.0), spec.get("jitter", 0.0), rng, lead)
    ending = spec.get("ending", "fade")
    tail = 10.0
    seconds = beats[-1] + tail
    track = Track(seconds)
    root = NOTE[spec["key"].split()[0]] + 36
    minor = spec["key"].endswith("minor")
    prog = [0, 5, 7, 3] if not minor else [0, 8, 3, 10]  # scale-degree semitones of the 4-bar loop
    k_s, s_s, h_s = kick(), snare(rng), hat(rng)
    style = spec["style"]
    sections = []
    vocal_spans = []
    downbeats = []
    beat_index = 0
    for name, nbars, drums, bass, vocal, pad, level in ARRANGEMENT:
        sec_start = beats[beat_index]
        for bar in range(nbars):
            b0 = beat_index + bar * 4
            downbeats.append(round(beats[b0], 4))
            chord = prog[(bar // 1) % 4]
            for q in range(4):
                bi = b0 + q
                t = beats[bi]
                beat_len = beats[bi + 1] - beats[bi]
                eighth = t + beat_len * spec.get("swing", 0.5)
                # Drums
                if drums == "full":
                    if style == "four":
                        track.add(t, k_s, level)
                    elif style == "hiphop":
                        if q == 0 or (q == 2 and bar % 2 == 0) or (q == 1 and bar % 2 == 1):
                            track.add(t, k_s, level)
                        if q == 2:
                            track.add(eighth, k_s, level * 0.7)
                    else:  # rock: kick 1 and 3
                        if q in (0, 2):
                            track.add(t, k_s, level)
                    if q in (1, 3):
                        track.add(t, s_s, level)
                    track.add(t, h_s, level)
                    track.add(eighth, h_s, level * 0.8)
                elif drums == "light":
                    if q == 0:
                        track.add(t, k_s, level * 0.8)
                    track.add(t, h_s, level)
                    track.add(eighth, h_s, level * 0.7)
                # Bass: one note per beat on the chord root.
                if bass:
                    f = midi_hz(root + chord)
                    track.add(t, tone(f, beat_len * 0.85, [0.5, 0.2, 0.08], 0.005, 3.0), level * 0.9)
                # Vocal syllables on most beats.
                if vocal and rng.random() < 0.85:
                    f0 = midi_hz(root + 24 + chord + rng.choice([0, 2, 4, 7]))
                    formants = rng.choice([(700, 1200, 2600), (400, 2000, 2800), (500, 900, 2400)])
                    syl = tone(f0, beat_len * 0.8, vowel_partials(f0, formants), 0.02, 1.5)
                    track.add(t, syl, level * (1.25 if name == "chorus" else 1.0))
            # Pad per bar.
            if pad:
                bar_len = beats[b0 + 4] - beats[b0]
                third = 3 if minor else 4
                for iv in (0, third, 7):
                    f = midi_hz(root + 12 + chord + iv)
                    track.add(beats[b0], tone(f, bar_len, [0.06, 0.02], 0.05, 0.3), level)
        beat_index += nbars * 4
        sections.append({"name": name, "start": round(sec_start, 4), "end": round(beats[beat_index], 4)})
        if vocal:
            vocal_spans.append([round(sec_start, 4), round(beats[beat_index], 4)])
    music_end = beats[total_beats]
    # Ending: cold (the last downbeat rings out a beat) or a fade over the outro.
    buf = track.buf
    if ending == "fade":
        fade_from = sections[-1]["start"]
        span = music_end + 4.0 - fade_from
        for i in range(int(fade_from * RATE), len(buf)):
            t = i / RATE
            x = (t - fade_from) / span
            buf[i] *= 10 ** (-30 * min(1.0, x) / 20) if x < 1.0 else 0.0
    else:
        track.add(music_end, k_s, 0.9)
        for iv in (0, 4, 7):
            track.add(music_end, tone(midi_hz(root + 12 + iv), 2.5, [0.1, 0.03], 0.005, 1.5), 1.0)
        cut = int((music_end + 2.6) * RATE)
        for i in range(cut, len(buf)):
            buf[i] = 0.0
    peak = max(abs(v) for v in buf) or 1.0
    scale = 0.8 / peak
    for i in range(len(buf)):
        buf[i] *= scale
    truth = {
        "bpm": bpm,
        "key": spec["key"],
        "style": style,
        "swing": spec.get("swing", 0.5),
        "drift": spec.get("drift", 0.0),
        "jitter": spec.get("jitter", 0.0),
        "ending": ending,
        "silent_intro": lead,
        "duration": len(buf) / RATE,
        "music_end": round(music_end, 4),
        "downbeats": downbeats,
        "sections": sections,
        "vocal_spans": vocal_spans,
    }
    return buf, truth


def write_pcm(path: Path, buf, channels: str) -> None:
    """`channels`: "both", "left" or "right"."""
    frames = array.array("h")
    for v in buf:
        i = int(max(-1.0, min(1.0, v)) * 32767)
        frames.append(i if channels != "right" else 0)
        frames.append(i if channels != "left" else 0)
    if sys.byteorder != "little":
        frames.byteswap()
    with wave.open(str(path), "w") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(frames.tobytes())


# Pairs: the genres the owner listens to.
LONG_PAIRS = [
    # 01 pop/dance, close tempos, four on the floor
    ("01", {"bpm": 128, "key": "A minor", "style": "four", "ending": "fade"},
           {"bpm": 126, "key": "C major", "style": "four"}),
    # 02 pop at 120 into 124 (3.3 %), silent intro on the incoming
    ("02", {"bpm": 120, "key": "G major", "style": "four", "ending": "cold"},
           {"bpm": 124, "key": "E minor", "style": "four", "silent_intro": 2.5}),
    # 03 hip-hop 90 → 95 with swing (5.6 %)
    ("03", {"bpm": 90, "key": "D minor", "style": "hiphop", "swing": 0.62, "ending": "cold"},
           {"bpm": 95, "key": "F major", "style": "hiphop", "swing": 0.6}),
    # 04 live rock: tempo drift and human timing, 120 → 112 (7 %)
    ("04", {"bpm": 120, "key": "E major", "style": "rock", "drift": 0.015, "jitter": 0.012, "ending": "fade"},
           {"bpm": 112, "key": "A major", "style": "rock", "drift": 0.012, "jitter": 0.012}),
    # 05 hip-hop 92 into a four-on-the-floor pop record at 95 (3 %)
    ("05", {"bpm": 92, "key": "C minor", "style": "hiphop", "swing": 0.58, "ending": "fade"},
           {"bpm": 95, "key": "D# major", "style": "four"}),
]


def main() -> None:
    root = Path(__file__).resolve().parents[1] / "fixtures" / "automix"
    root.mkdir(parents=True, exist_ok=True)
    if "--long-only" not in sys.argv:
        short_pairs(root)
    long_dir = root / "long"
    panned = long_dir / "panned"
    panned.mkdir(parents=True, exist_ok=True)
    only = [a for a in sys.argv[1:] if not a.startswith("--")]
    for label, out_spec, in_spec in LONG_PAIRS:
        if only and label not in only:
            continue
        for side, spec, pan in (("out", out_spec, "left"), ("in", in_spec, "right")):
            rng = random.Random(f"{label}-{side}")
            buf, truth = build(spec, rng)
            write_pcm(long_dir / f"{label}-{side}.wav", buf, "both")
            write_pcm(panned / f"{label}-{side}.wav", buf, pan)
            (long_dir / f"{label}-{side}.json").write_text(json.dumps(truth, indent=1))
            print(f"wrote {label}-{side} ({truth['duration']:.0f}s, {spec['bpm']} BPM {spec['style']})", flush=True)
    print(f"fixtures under {root}")


if __name__ == "__main__":
    main()
