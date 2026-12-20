"""`engine.py reference <song>`: describe a song you like in words the style box understands.

It measures the tempo, key, loudness and tone of the track (plain signal analysis: no model, no
upload, nothing about the song is kept) and turns them into style words, e.g.
  {"bpm": 128, "key": "A minor", "words": ["128 BPM", "upbeat", "minor key", "dark", "bass-heavy", ...]}
The words describe the sound only; they never name the artist or the song.
"""
import json, os, subprocess

import numpy as np

from common import find_ffmpeg

SR = 22050
HOP = 512
NFFT = 2048

# Krumhansl-Kessler key profiles (C first).
MAJOR = np.array([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88])
MINOR = np.array([6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17])
NOTES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]


def load(path, start=None, seconds=120.0):
    """Mono float audio at SR. Skips into the song a little (intros are often sparse)."""
    ff = find_ffmpeg()
    if not ff:
        raise RuntimeError("ffmpeg not found")
    if start is None:
        probe = subprocess.run([ff, "-hide_banner", "-i", path], capture_output=True, text=True).stderr
        dur = 0.0
        for part in probe.split("Duration: ")[1:2]:
            h, m, s = part.split(",")[0].split(":")
            dur = int(h) * 3600 + int(m) * 60 + float(s)
        start = min(30.0, dur * 0.15) if dur > seconds else 0.0
    raw = subprocess.run([ff, "-v", "error", "-ss", f"{start:.2f}", "-t", f"{seconds:.2f}", "-i", path,
                          "-ac", "1", "-ar", str(SR), "-f", "f32le", "-"], capture_output=True).stdout
    return np.frombuffer(raw, dtype="<f4").astype(np.float32)


def _stft_mag(x, nfft=NFFT, hop=HOP):
    if len(x) < nfft:
        x = np.pad(x, (0, nfft - len(x)))
    n = 1 + (len(x) - nfft) // hop
    idx = np.arange(nfft)[None, :] + hop * np.arange(n)[:, None]
    return np.abs(np.fft.rfft(x[idx] * np.hanning(nfft)[None, :], axis=1))   # frames x bins


def tempo(x):
    """BPM from the autocorrelation of the onset envelope (a fine hop, then a refinement over the
    beat's multiples), kept in 80-160 BPM when a double or half tempo fits as well."""
    hop = 128
    mag = _stft_mag(x, nfft=1024, hop=hop)
    flux = np.maximum(0, np.diff(np.log1p(100 * mag), axis=0)).sum(axis=1)
    flux = np.maximum(flux - np.convolve(flux, np.ones(64) / 64, mode="same"), 0)   # remove the slow swell
    if flux.max() <= 0:
        return None, 0.0
    fps = SR / hop
    ac = np.correlate(flux, flux, mode="full")[len(flux) - 1:]
    ac /= ac[0] + 1e-9
    grid = np.arange(len(ac))

    def strength(bpm, ks=(1, 2, 3, 4)):
        lag = fps * 60.0 / bpm
        return sum(np.interp(k * lag, grid, ac) / k for k in ks)

    bpms = np.arange(60.0, 200.0, 0.5)
    score = np.array([strength(b, (1, 2)) for b in bpms])
    prior = np.exp(-0.5 * (np.log2(bpms / 115.0) / 0.9) ** 2)   # songs cluster around 115 BPM
    best = float(bpms[np.argmax(score * prior)])
    single = lambda b: float(np.interp(fps * 60.0 / b, grid, ac))
    if best < 80 and single(2 * best) > 0.5 * single(best):
        best *= 2
    elif best > 160 and single(best / 2) > 0.5 * single(best):
        best /= 2
    fine = np.arange(best - 2, best + 2, 0.05)
    best = float(fine[np.argmax([strength(b, range(1, 9)) for b in fine])])
    conf = float(np.max(score) / (np.mean(score) + 1e-9))
    return int(round(best)), conf


def key(x):
    """Key name and a 0-1 confidence, from chroma correlated with the major/minor profiles."""
    mag = _stft_mag(x, nfft=8192, hop=2048) ** 2
    freqs = np.fft.rfftfreq(8192, 1 / SR)
    ok = (freqs > 55) & (freqs < 4000)
    pcs = (np.round(12 * np.log2(freqs[ok] / 440.0)) + 9) % 12   # 0 = C
    energy = mag[:, ok].sum(axis=0)
    chroma = np.array([energy[pcs == k].sum() for k in range(12)])
    if chroma.sum() <= 0:
        return None, 0.0
    chroma = chroma / chroma.sum()
    best, scores = None, []
    for tonic in range(12):
        for name, prof in (("major", MAJOR), ("minor", MINOR)):
            r = float(np.corrcoef(chroma, np.roll(prof, tonic))[0, 1])
            scores.append(r)
            if best is None or r > best[0]:
                best = (r, f"{NOTES[tonic]} {name}")
    s = sorted(scores, reverse=True)
    return best[1], round(max(0.0, s[0] - s[1]) * 5, 2)   # margin over the runner-up


def tone(x):
    """Loudness (dBFS), dynamics (dB between loud and quiet parts), bass share and brightness."""
    frame = int(0.4 * SR)
    n = len(x) // frame
    if n == 0:
        return {}
    blocks = x[: n * frame].reshape(n, frame)
    rms_db = 20 * np.log10(np.sqrt((blocks ** 2).mean(axis=1)) + 1e-9)
    loud = rms_db[rms_db > rms_db.max() - 40]   # ignore silence
    mag = _stft_mag(x) ** 2
    freqs = np.fft.rfftfreq(NFFT, 1 / SR)
    spec = mag.sum(axis=0)
    total = spec.sum() + 1e-12
    return {"loudness_db": round(float(np.mean(loud)), 1),
            "dynamics_db": round(float(np.percentile(loud, 95) - np.percentile(loud, 10)), 1),
            "bass_share": round(float(spec[freqs < 150].sum() / total), 3),
            "centroid_hz": round(float((spec * freqs).sum() / total), 0)}


def words_for(bpm, key_name, t):
    """Style-box words for the measurements (sound only: no names)."""
    w = []
    if bpm:
        w.append(f"{bpm} BPM")
        w.append("slow" if bpm < 80 else "laid-back" if bpm < 95 else "mid-tempo" if bpm < 115
                 else "upbeat" if bpm < 140 else "fast")
    minor = bool(key_name and key_name.endswith("minor"))
    if key_name:
        w.append("minor key" if minor else "major key")
    c = t.get("centroid_hz")
    if c:
        if c < 1300:
            w.append("dark" if minor else "warm")
        elif c > 2600:
            w.append("bright")
        elif minor:
            w.append("moody")
    b = t.get("bass_share")
    if b is not None:
        if b > 0.45:
            w.append("bass-heavy")
        elif b < 0.12:
            w.append("light low end")
    loud, dyn = t.get("loudness_db"), t.get("dynamics_db")
    if loud is not None:
        if loud > -12:
            w.append("loud punchy mix")
        elif loud < -22:
            w.append("quiet, intimate")
    if dyn is not None:
        if dyn > 12:
            w.append("big dynamic build-ups")
        elif dyn < 4 and (loud or -99) > -16:
            w.append("high energy all the way through")
    return w


def delivery(vocals, sr):
    """Rapped, sung or both, from the vocal stem: how much of the singing sits on held notes
    (pitch steady for 150 ms or more) versus syllables that slide around."""
    import vocalfx
    e = 20 * np.log10(np.sqrt(np.mean(vocals ** 2)) + 1e-9)
    if e < -45:
        return None, 0.0
    f0, hop_s = vocalfx.track_f0(vocals, sr)
    voiced = f0 > 0
    if voiced.sum() < 100:
        return None, 0.0
    m = 12 * np.log2(np.maximum(f0, 1) / 440)
    steady = voiced & (np.abs(np.gradient(m)) < 0.08)
    held, run = 0, 0
    need = int(0.15 / hop_s)
    for v in steady:
        run = run + 1 if v else 0
        if run == need:
            held += need
        elif run > need:
            held += 1
    ratio = held / voiced.sum()
    word = "rapped vocals" if ratio < 0.2 else "sung vocals" if ratio > 0.45 else "rapped verses with sung melodic parts"
    return word, round(float(ratio), 2)


def deep(path):
    """The slow part: split out the vocals (Demucs) for delivery, and CLAP for instruments and feel.
    Everything is made in a temporary folder and deleted."""
    import shutil, sys, tempfile
    here = os.path.dirname(os.path.abspath(__file__))
    out = {}
    tmp = tempfile.mkdtemp(prefix="profile-")
    try:
        print(json.dumps({"event": "progress", "overall": 0.2, "message": "Listening to the vocals"}), flush=True)
        try:
            import align
            clip = os.path.join(tmp, "song.wav")
            subprocess.run([find_ffmpeg(), "-v", "error", "-i", path, "-ac", "2", "-ar", "44100", clip], check=True)
            stems = align.separate(clip, os.path.join(tmp, "stems"))
            from common import _wav_read
            v, sr = _wav_read(stems["vocals"])
            v = v.mean(1) if v.ndim > 1 else v
            word, ratio = delivery(v, sr)
            out["delivery"], out["held_ratio"] = word, ratio
        except Exception as ex:  # noqa: BLE001
            out["delivery_error"] = str(ex)
        print(json.dumps({"event": "progress", "overall": 0.6, "message": "Naming the instruments and feel (first time downloads ~780 MB)"}), flush=True)
        vc = os.path.join(here, ".venv-vc", "bin", "python")
        if os.path.exists(vc):
            r = subprocess.run([vc, os.path.join(here, "clap_tags.py"), path], capture_output=True, text=True)
            lines = [l for l in r.stdout.splitlines() if l.startswith("{")]
            if lines:
                out.update(json.loads(lines[-1]))
            else:
                out["tags_error"] = (r.stderr.strip().splitlines() or ["CLAP failed"])[-1]
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    return out


def analyze(path, deep_listen=False):
    if not os.path.exists(path):
        raise ValueError("That file isn't there any more.")
    x = load(path)
    if len(x) < SR * 5:
        raise ValueError("I couldn't hear at least 5 seconds of audio in that file.")
    bpm, bconf = tempo(x)
    k, kconf = key(x)
    t = tone(x)
    words = words_for(bpm, k if kconf >= 0.1 else None, t)
    extra = deep(path) if deep_listen else {}
    if extra.get("delivery"):
        words.append(extra["delivery"])
    words += [w for w in extra.get("tags", []) if w not in words]
    words += [w for w in extra.get("effects", []) if " " in w and w not in words]   # sound words, not app effects
    return {"event": "done", "bpm": bpm, "bpm_confidence": round(bconf, 2), "key": k, "key_confidence": kconf,
            **t, **extra, "words": words, "file": os.path.basename(path)}


def reference_cmd(args):
    try:
        res = analyze(args.song, getattr(args, "deep", False))
    except ValueError as e:
        res = {"event": "error", "kind": "input", "message": str(e)}
    print(json.dumps(res))
    return 0 if res["event"] == "done" else 1
