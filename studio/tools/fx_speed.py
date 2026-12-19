#!/usr/bin/env python3
"""Speed: the AIL effects (studio fx ...) against the Python engine on a 60 s vocal.
    python3 tools/fx_speed.py      (from studio/, after ./run.sh build)
AIL times include starting the program and reading and writing the WAV files; Python times
are the function call alone."""
import json, os, subprocess, sys, tempfile, time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fx_parity as P


def main():
    sys.path.insert(0, P.engine_dir())
    import limiter, songfx, vocalfx, vocalpolish
    sr = 48000
    v6, m6 = P.signals(sr)
    vocal, mix = np.tile(v6, (10, 1)), np.tile(m6, (10, 1))
    work = tempfile.mkdtemp()
    vp, mp, out = (os.path.join(work, n) for n in ("v.wav", "m.wav", "o.wav"))
    P.write_wav(vp, vocal, sr)
    P.write_wav(mp, mix, sr)
    psr = 44100
    v44 = np.interp(np.arange(int(len(vocal) * psr / sr)) * sr / psr, np.arange(len(vocal)), vocal[:, 0]).astype(np.float32)
    pp = os.path.join(work, "p.wav")
    P.write_wav(pp, v44, psr)
    loud = (mix * 1.8).astype(np.float32)
    lp = os.path.join(work, "l.wav")
    P.write_wav(lp, loud, sr)
    cases = [
        ("songfx filter_sweep 20 s", lambda: songfx.apply(mix, vocal, sr, [{"kind": "filter_sweep", "start": 5, "end": 25}]),
         ["song", mp, vp, out, json.dumps([{"kind": "filter_sweep", "start": 5, "end": 25}])]),
        ("vocalfx reverb 4 s", lambda: vocalfx.wet_track(vocal, sr, {"kind": "reverb", "start": 10, "end": 14}),
         ["vocal", vp, out, json.dumps({"kind": "reverb", "start": 10, "end": 14})]),
        ("vocalfx backup 10 s", lambda: vocalfx.wet_track(vocal, sr, {"kind": "backup", "start": 10, "end": 20}),
         ["vocal", vp, out, json.dumps({"kind": "backup", "start": 10, "end": 20})]),
        ("track_f0 60 s", lambda: vocalfx.track_f0(vocal, sr), ["f0", vp]),
        ("limiter 60 s", lambda: limiter.limit(loud, sr), ["limit", lp, out]),
        ("dereverb 60 s", lambda: vocalpolish.dereverb(v44, psr), ["polish", "dereverb", pp, out]),
        ("watchdog 60 s", lambda: vocalpolish.watchdog(v44, psr), ["polish", "watchdog", pp, out]),
    ]
    print(f"{'step':26} {'Python':>8} {'AIL':>8}")
    for name, py, args in cases:
        t = time.perf_counter(); py(); tp = time.perf_counter() - t
        t = time.perf_counter(); subprocess.run([P.BIN, "fx", *args], check=True, capture_output=True); ta = time.perf_counter() - t
        print(f"{name:26} {tp:7.2f}s {ta:7.2f}s")


if __name__ == "__main__":
    main()
