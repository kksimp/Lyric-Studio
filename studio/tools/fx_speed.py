#!/usr/bin/env python3
"""Speed: the AIL effects (studio fx ...) against the Python engine on a 60 s vocal.
    python3 tools/fx_speed.py      (from studio/, after ./run.sh build)
Three times per step: the Python function call alone; Python as a program that starts, imports
the engine, reads the WAV files, runs the step and writes the result (what a command costs); and
the AIL program doing the same."""
import json, os, subprocess, sys, tempfile, time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fx_parity as P

SR, PSR = 48000, 44100


def cases(work):
    vp, mp, out, pp, lp = (os.path.join(work, n) for n in ("v.wav", "m.wav", "o.wav", "p.wav", "l.wav"))
    sweep = [{"kind": "filter_sweep", "start": 5, "end": 25}]
    # name, Python step on the loaded signals d, the files it reads, AIL arguments
    return [
        ("songfx filter_sweep 20 s", lambda m, d: m["songfx"].apply(d["m"], d["v"], SR, sweep), "mv",
         ["song", mp, vp, out, json.dumps(sweep)]),
        ("vocalfx reverb 4 s", lambda m, d: m["vocalfx"].wet_track(d["v"], SR, {"kind": "reverb", "start": 10, "end": 14}), "v",
         ["vocal", vp, out, json.dumps({"kind": "reverb", "start": 10, "end": 14})]),
        ("vocalfx backup 10 s", lambda m, d: m["vocalfx"].wet_track(d["v"], SR, {"kind": "backup", "start": 10, "end": 20}), "v",
         ["vocal", vp, out, json.dumps({"kind": "backup", "start": 10, "end": 20})]),
        ("track_f0 60 s", lambda m, d: m["vocalfx"].track_f0(d["v"], SR), "v", ["f0", vp]),
        ("limiter 60 s", lambda m, d: m["limiter"].limit(d["l"], SR), "l", ["limit", lp, out]),
        ("dereverb 60 s", lambda m, d: m["vocalpolish"].dereverb(d["p"], PSR), "p", ["polish", "dereverb", pp, out]),
        ("watchdog 60 s", lambda m, d: m["vocalpolish"].watchdog(d["p"], PSR), "p", ["polish", "watchdog", pp, out]),
    ]


def engine():
    sys.path.insert(0, P.engine_dir())
    import limiter, songfx, vocalfx, vocalpolish
    return {"limiter": limiter, "songfx": songfx, "vocalfx": vocalfx, "vocalpolish": vocalpolish}


def load(work, which):
    out = {}
    for k in which:
        x = P.read_wav(os.path.join(work, k + ".wav"))[0]
        out[k] = x[:, 0].astype(np.float32) if x.shape[1] == 1 else x   # the vocal-polish takes are mono
    return out


def one(work, i):
    """The Python step as a command: import, read, run, write."""
    m = engine()
    _, step, which, _ = cases(work)[i]
    y = step(m, load(work, which))
    if isinstance(y, np.ndarray) and y.ndim >= 1 and len(y) > 1000:
        P.write_wav(os.path.join(work, "py_o.wav"), y.astype(np.float32), SR)


def main():
    m = engine()
    v6, m6 = P.signals(SR)
    vocal, mix = np.tile(v6, (10, 1)), np.tile(m6, (10, 1))
    work = tempfile.mkdtemp()
    P.write_wav(os.path.join(work, "v.wav"), vocal, SR)
    P.write_wav(os.path.join(work, "m.wav"), mix, SR)
    v44 = np.interp(np.arange(int(len(vocal) * PSR / SR)) * SR / PSR, np.arange(len(vocal)), vocal[:, 0]).astype(np.float32)
    P.write_wav(os.path.join(work, "p.wav"), v44, PSR)
    P.write_wav(os.path.join(work, "l.wav"), (mix * 1.8).astype(np.float32), SR)
    print(f"{'step':26} {'Py call':>8} {'Py cmd':>8} {'AIL cmd':>8}")
    for i, (name, step, which, args) in enumerate(cases(work)):
        d = load(work, which)
        t = time.perf_counter(); step(m, d); tp = time.perf_counter() - t
        t = time.perf_counter(); subprocess.run([sys.executable, __file__, "--one", work, str(i)], check=True, capture_output=True); tc = time.perf_counter() - t
        t = time.perf_counter(); subprocess.run([P.BIN, "fx", *args], check=True, capture_output=True); ta = time.perf_counter() - t
        print(f"{name:26} {tp:7.2f}s {tc:7.2f}s {ta:7.2f}s")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "--one":
        one(sys.argv[2], int(sys.argv[3]))
    else:
        main()
