#!/usr/bin/env python3
"""Parity check: the AIL vocal and song effects (studio fx ...) against the Python engine they
were ported from. Runs the Python modules from the app commit named below on the same test
signals and compares sample by sample.

    python3 tools/fx_parity.py            (from studio/, after ./run.sh build)

Needs numpy and pyworld. Auto-tune is checked against tools/psola_ref.py (the PSOLA the app
uses); Rubber Band (engine.py's shifter) is only reported as an A/B. Effects built on random noise (reverb, echo wash, swell) use a different noise
stream in AIL, so for those only the loudness is compared.
"""
import json, os, shutil, struct, subprocess, sys, tempfile

import numpy as np

APP_COMMIT = "84610786fcc580312785a8a516f84a07df9414c7"   # claude/project-thread-iqdd3z
HERE = os.path.dirname(os.path.abspath(__file__))
STUDIO = os.path.dirname(HERE)
REPO = os.path.dirname(STUDIO)
BIN = os.path.join(STUDIO, "build", "studio")


def engine_dir():
    d = tempfile.mkdtemp(prefix="engine-")
    for m in ("limiter", "songfx", "vocalfx", "vocalpolish"):
        src = subprocess.run(["git", "-C", REPO, "show", f"{APP_COMMIT}:engine/{m}.py"],
                             check=True, capture_output=True).stdout
        open(os.path.join(d, m + ".py"), "wb").write(src)
    return d


def write_wav(path, x, sr):
    x = np.asarray(x, np.float32)
    if x.ndim == 1:
        x = x[:, None]
    data = x.astype("<f4").tobytes()
    ch = x.shape[1]
    hdr = b"RIFF" + struct.pack("<I", 36 + len(data)) + b"WAVEfmt " + struct.pack(
        "<IHHIIHH", 16, 3, ch, sr, sr * ch * 4, ch * 4, 32) + b"data" + struct.pack("<I", len(data))
    open(path, "wb").write(hdr + data)


def read_wav(path):
    b = open(path, "rb").read()
    ch = struct.unpack("<H", b[22:24])[0]
    sr = struct.unpack("<I", b[24:28])[0]
    i = b.index(b"data")
    n = struct.unpack("<I", b[i + 4:i + 8])[0]
    return np.frombuffer(b[i + 8:i + 8 + n], "<f4").reshape(-1, ch).astype(np.float64), sr


def signals(sr=48000, secs=6.0):
    """A sung-ish vocal (harmonics, vibrato, phrases with breaths and S sounds) and a mix with a beat."""
    rng = np.random.default_rng(1)
    n = int(sr * secs)
    t = np.arange(n) / sr
    f = 220 * 2 ** (np.round(4 * np.sin(2 * np.pi * 0.4 * t)) / 12) * (1 + 0.006 * np.sin(2 * np.pi * 5.5 * t))
    ph = 2 * np.pi * np.cumsum(f) / sr
    v = sum(np.sin(k * ph) / k for k in range(1, 8))
    env = np.clip(np.sin(2 * np.pi * 0.35 * t) * 1.5, 0, 1) ** 0.5   # phrases with gaps
    v = 0.25 * v * env
    breath = (env == 0) & (np.mod(t, 2.857) > 1.9) & (np.mod(t, 2.857) < 2.3)
    v += 0.01 * rng.standard_normal(n) * breath
    ess = np.abs(np.sin(2 * np.pi * 1.3 * t)) > 0.995
    hp = np.diff(rng.standard_normal(n + 1))
    v += 0.05 * hp * ess
    vocal = np.stack([v, 0.9 * v], 1)
    kick = np.zeros(n)
    beat = 60 / 92
    for k in range(int(secs / beat) + 1):
        a = int(k * beat * sr)
        m = min(n - a, int(0.3 * sr))
        if m > 0:
            tt = np.arange(m) / sr
            kick[a:a + m] += 0.6 * np.sin(2 * np.pi * 55 * tt * (1 + 2 * np.exp(-tt * 30))) * np.exp(-tt * 9)
    hats = 0.05 * rng.standard_normal(n) * (np.mod(t, beat / 2) < 0.03)
    mix = vocal + np.stack([kick + hats, kick + 0.8 * hats], 1)
    return vocal.astype(np.float32), mix.astype(np.float32)


def compare(name, ref, got, loud_only=False, tol=1e-4):
    ref = np.asarray(ref, np.float64)
    got = np.asarray(got, np.float64)
    if ref.ndim == 1:
        ref = ref[:, None]
    if got.ndim == 1:
        got = got[:, None]
    if ref.shape != got.shape:
        print(f"FAIL {name}: shape {got.shape}, Python {ref.shape}")
        return False
    peak = np.abs(ref).max() + 1e-12
    if loud_only:
        r = 20 * np.log10((np.sqrt(np.mean(got ** 2)) + 1e-12) / (np.sqrt(np.mean(ref ** 2)) + 1e-12))
        ok = abs(r) < 1.0
        print(f"{'ok  ' if ok else 'FAIL'} {name}: loudness within {r:+.2f} dB (noise differs by design)")
        return ok
    err = np.abs(ref - got).max() / peak
    ok = err < tol
    print(f"{'ok  ' if ok else 'FAIL'} {name}: max error {err:.2e} of peak")
    return ok


def main():
    sys.path.insert(0, engine_dir())
    import limiter, songfx, vocalfx, vocalpolish
    if not os.path.exists(BIN):
        sys.exit("build first: ./run.sh build")
    sr = 48000
    vocal, mix = signals(sr)
    work = tempfile.mkdtemp(prefix="fxparity-")
    vp, mp = os.path.join(work, "vocal.wav"), os.path.join(work, "mix.wav")
    write_wav(vp, vocal, sr)
    write_wav(mp, mix, sr)
    out = os.path.join(work, "out.wav")
    ok = True

    def ail(*args):
        r = subprocess.run([BIN, "fx", *args], capture_output=True, text=True)
        if r.returncode:
            raise SystemExit(f"studio fx {' '.join(args)} failed: {r.stdout}{r.stderr}")
        return r.stdout

    # song effects
    song_cases = [
        {"kind": "beat_mute", "start": 1.0, "end": 2.5},
        {"kind": "filter_sweep", "start": 0.5, "end": 4.0},
        {"kind": "filter_sweep", "start": 1.0, "end": 3.0, "from_hz": 12000, "to_hz": 500},
        {"kind": "tape_stop", "start": 3.0, "end": 5.0},
        {"kind": "fade_in", "start": 0.0, "end": 1.5},
        {"kind": "fade_out", "start": 4.0, "end": 6.0},
        {"kind": "beat_pump", "start": 0.5, "end": 5.0, "bpm": 92, "phase": 0.0},
        {"kind": "volume", "start": 1.0, "end": 2.0, "gain_db": -6, "part": "beat"},
        {"kind": "volume", "start": 2.0, "end": 3.0, "gain_db": 4},
        {"kind": "volume", "ranges": [[0.5, 0.9], [2.0, 2.4]], "gain_db": 3},
    ]
    for fx in song_cases:
        ref = songfx.apply(mix, vocal, sr, [fx])
        ail("song", mp, vp, out, json.dumps([fx]))
        ok &= compare(f"songfx {fx['kind']} {fx.get('start', 'ranges')}", ref, read_wav(out)[0])

    # vocal effects (wet tracks)
    vocal_cases = [
        ({"kind": "echo", "start": 1.0, "end": 1.6, "bpm": 92, "note": "8th"}, False),
        ({"kind": "echo", "start": 1.0, "end": 1.6, "delay_ms": 120, "feedback": 0.3}, False),
        ({"kind": "double", "start": 0.5, "end": 2.0}, False),
        ({"kind": "backup", "start": 0.5, "end": 2.0, "interval": "fifth-up"}, False),
        ({"kind": "radio", "start": 1.0, "end": 2.5}, False),
        ({"kind": "vocal_gain", "start": 1.0, "end": 2.0, "gain_db": -4}, False),
        ({"kind": "stutter", "start": 1.0, "end": 2.0, "bpm": 92}, False),
        ({"kind": "pan", "start": 0.5, "end": 2.0, "position": -0.6}, False),
        ({"kind": "pan", "start": 0.5, "end": 3.0, "auto": True, "bpm": 92}, False),
        ({"kind": "tone", "start": 0.5, "end": 2.0, "bass": 4, "treble": -3}, False),
        ({"kind": "echo", "ranges": [[1.0, 1.2], [3.9, 4.1, 4.5]], "bpm": 92}, False),
        ({"kind": "reverb", "start": 1.0, "end": 2.0, "size": 0.5}, True),
        ({"kind": "echo", "start": 1.0, "end": 1.6, "bpm": 92, "wash": 0.6}, True),
        ({"kind": "swell", "start": 3.0, "end": 3.5}, True),
    ]
    for fx, noisy in vocal_cases:
        ref = vocalfx.wet_track(vocal, sr, dict(fx))
        ail("vocal", vp, out, json.dumps(fx))
        ok &= compare(f"vocalfx {fx['kind']} {json.dumps({k: v for k, v in fx.items() if k != 'kind'})}",
                      ref, read_wav(out)[0], loud_only=noisy, tol=1e-3)

    # auto-tune: the AIL app shifts with PSOLA (std.audio.pitch.retune) where engine.py ran Rubber
    # Band. The reference is engine.py's autotune with its shifter swapped for tools/psola_ref.py
    # (the same PSOLA in NumPy); Rubber Band, when installed, is only reported as an A/B.
    import psola_ref
    rubberband_map, rubberband = vocalfx._rubberband_map, vocalfx.RUBBERBAND or shutil.which("rubberband")

    def psola_map(x, sr_, semis, period):
        f0_, _ = vocalfx._pitch_track(x.mean(1), sr_)
        return psola_ref.retune(x, sr_, f0_, semis, period).astype(np.float32)

    for fx in [{"kind": "autotune", "start": 0.0, "end": 6.0, "key": "A minor", "strength": 0.8},
               {"kind": "autotune", "start": 0.0, "end": 6.0, "key": "C major", "strength": 1.0}]:
        vocalfx._rubberband_map, vocalfx.RUBBERBAND = psola_map, "psola"
        ref = vocalfx.wet_track(vocal, sr, dict(fx))
        ail("vocal", vp, out, json.dumps(fx))
        got = read_wav(out)[0]
        ok &= compare(f"vocalfx autotune (PSOLA) {fx['key']} {fx['strength']}", ref, got, tol=1e-3)
        vocalfx._rubberband_map, vocalfx.RUBBERBAND = rubberband_map, rubberband
        if rubberband:
            rb = vocalfx.wet_track(vocal, sr, dict(fx))
            n = min(len(rb), len(got))
            d = np.sqrt(np.mean((rb[:n] - got[:n]) ** 2)) / max(np.sqrt(np.mean(rb[:n] ** 2)), 1e-9)
            print(f"   A/B   vocalfx autotune {fx['key']} {fx['strength']}: AIL PSOLA vs Rubber Band, "
                  f"relative RMS difference {d:.3f} (different shifters; judge by ear, ail-port/pitch-ab)")

    # pitch tracking and word ends
    f0, _ = vocalfx.track_f0(vocal, sr)
    got = np.array(json.loads(ail("f0", vp)))
    voiced_same = np.mean((f0 > 0) == (got > 0))
    both = (f0 > 0) & (got > 0)
    cents = np.abs(1200 * np.log2(got[both] / f0[both])).max() if both.any() else 0
    good = voiced_same > 0.99 and cents < 1
    ok &= good
    print(f"{'ok  ' if good else 'FAIL'} track_f0: voicing agrees on {voiced_same:.1%} of frames, pitch within {cents:.3f} cents")
    try:
        import pyworld as pw
        m = vocal.mean(1).astype(np.float64)
        d0, t = pw.dio(m, sr, f0_floor=60.0, f0_ceil=1000.0, frame_period=5.0)
        ref = pw.stonemask(m, d0, t, sr)
        got = np.array(json.loads(ail("dio", vp)))
        both = (ref > 0) & (got > 0)
        rel = np.abs(got[both] - ref[both]).max() / ref[both].min() if both.any() else 0
        good = len(ref) == len(got) and np.array_equal(ref > 0, got > 0) and rel < 1e-9
        ok &= good
        print(f"{'ok  ' if good else 'FAIL'} WORLD dio + stonemask: same voiced frames, max error {rel:.1e}")
    except ImportError:
        print("note: no pyworld, WORLD dio + stonemask not compared")
    for s, e in ((0.3, 0.5), (1.0, 1.2), (3.2, 3.3)):
        ref = vocalfx.sung_end(vocal, sr, s, e)
        got = float(ail("sung-end", vp, str(s), str(e)))
        good = abs(ref - got) < 1e-6
        ok &= good
        print(f"{'ok  ' if good else 'FAIL'} sung_end({s}, {e}): {got} (Python {ref})")

    # limiter
    loud = mix * 1.8
    lp = os.path.join(work, "loud.wav")
    write_wav(lp, loud, sr)
    ail("limit", lp, out)
    got = read_wav(out)[0]
    # two deliberate differences: the AIL limiter holds a steady reduction where the Python one
    # ripples by up to ~0.6%, and it limits peaks in the first 5 ms, which the Python let
    # through (so the first half second, its release included, is not compared)
    skip = sr // 2
    ok &= compare("limiter (after 0.5 s)", limiter.limit(loud.astype(np.float32), sr)[skip:], got[skip:], tol=1e-2)
    good = np.abs(got).max() <= 0.94 + 1e-6
    ok &= good
    print(f"{'ok  ' if good else 'FAIL'} limiter peak {np.abs(got).max():.6f} (ceiling 0.94)")

    # polish steps (mono at 44.1 kHz, as voice conversion runs them)
    psr = 44100
    v44 = np.interp(np.arange(int(len(vocal) * psr / sr)) * sr / psr, np.arange(len(vocal)), vocal[:, 0]).astype(np.float32)
    src = (v44 * 0.8 + 0.02 * np.sin(np.arange(len(v44)) * 0.001)).astype(np.float32)
    pp, sp = os.path.join(work, "p.wav"), os.path.join(work, "s.wav")
    write_wav(pp, v44, psr)
    write_wav(sp, src, psr)
    steps = {
        "dereverb": lambda: vocalpolish.dereverb(v44, psr),
        "deess": lambda: vocalpolish.deess_eq(v44, psr),
        "compress": lambda: vocalpolish.compress(v44, psr),
        "tape": lambda: vocalpolish.tape(v44),
        "follow": lambda: vocalpolish.follow_dynamics(v44, src, psr),
        "protect": lambda: vocalpolish.protect(v44, src, psr),
        "polish": lambda: vocalpolish.polish(v44, psr, {}),
        "watchdog": lambda: vocalpolish.watchdog(v44, psr)[0],
    }
    for name, fn in steps.items():
        ref = fn()
        ail("polish", name, pp, out, sp)
        ok &= compare(f"vocalpolish {name}", ref, read_wav(out)[0][:, 0], tol=1e-4)

    print("all match" if ok else "MISMATCH")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
