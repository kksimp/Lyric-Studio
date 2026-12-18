"""`engine.py safety close <take>`: is this song too close to a song in your catalog?

The rule is "build the vibe, never copy". Sharing a tempo, a key, a mood or a common chord loop
with a song you like is the vibe. Copying is a tune or a recording that is recognisably the same.
So this checks two things against every song in <library>/My Catalog:

  melody     the sung tune (pitch of the vocal over time), compared in any key and at slightly
             different speeds: the longest stretch where the two tunes move the same way
  recording  whether a stretch of the mix is the same audio (a lifted sample or loop)

and reports, in plain words, the closest catalog song for each with a verdict:
  clear      nothing close
  look       one stretch is similar enough to listen to side by side (times are given)
  too_close  a long stretch matches: change that part before releasing

Only numbers about each catalog song are cached (<library>/Safety/catalog-cache), never audio.
Rapped parts have no tune to copy, so they are left out of the melody check (words are yours).

  {"event": "done", "verdict": "clear", "songs": 10, "closest": {...}, "results": [...]}
"""
import hashlib, json, os, shutil, subprocess, sys, tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
FPS = 10                 # melody frames per second
WIN = 10.0               # seconds of tune compared at a time
HOP = 2.0
MELODY_LOOK, MELODY_CLOSE = 0.72, 0.85      # share of a WIN-second stretch sung on the same notes
AUDIO_LOOK, AUDIO_CLOSE = 0.955, 0.985      # how alike two stretches of the mix are (1 = identical)
SHIFT_LOOK, SHIFT_CLOSE = 0.93, 0.97        # the same, after trying every key and a few speeds
MIN_VOICED = 0.3          # share of a stretch that must be sung for its tune to be compared
CHROMA_FPS = 2
TOL = 0.6                 # semitones two notes may differ and still count as the same note
VERSION = 3


def emit(**kw):
    print(json.dumps(kw), flush=True)


# ------------------------------------------------------------------ features

def _mono(path, sr=22050, seconds=None):
    from common import find_ffmpeg
    cmd = [find_ffmpeg(), "-v", "error", "-i", path]
    if seconds:
        cmd += ["-t", str(seconds)]
    raw = subprocess.run(cmd + ["-ac", "1", "-ar", str(sr), "-f", "f32le", "-"], capture_output=True).stdout
    return np.frombuffer(raw, dtype="<f4").astype(np.float32)


def chroma(x, sr=22050):
    """12 pitch-class energies per 1/CHROMA_FPS s of a mono signal, each frame scaled to length 1."""
    nfft, hop = 4096, 2205
    if len(x) < nfft:
        return np.zeros((0, 12), np.float32)
    n = 1 + (len(x) - nfft) // hop
    freqs = np.fft.rfftfreq(nfft, 1 / sr)
    ok = (freqs > 60) & (freqs < 3000)
    pcs = ((np.round(12 * np.log2(freqs[ok] / 440.0)) + 9) % 12).astype(int)
    M = np.zeros((int(ok.sum()), 12), np.float32)
    M[np.arange(len(pcs)), pcs] = 1
    win = np.hanning(nfft).astype(np.float32)
    out = np.zeros((n, 12), np.float32)
    for a in range(0, n, 512):                               # batches keep memory small
        idx = np.arange(nfft)[None, :] + hop * np.arange(a, min(n, a + 512))[:, None]
        mag = np.abs(np.fft.rfft(x[idx] * win, axis=1))[:, ok] ** 2
        out[a:a + len(mag)] = mag @ M
    per = max(1, int(round(sr / hop / CHROMA_FPS)))          # ~10 fps -> CHROMA_FPS
    k = len(out) // per
    out = np.log1p(1000 * out[: k * per].reshape(k, per, 12).mean(1))
    out -= out.mean(1, keepdims=True)                        # flat (noise, drums-only) frames go to ~0
    norm = np.linalg.norm(out, axis=1, keepdims=True)
    return (out / np.maximum(norm, 1e-6)).astype(np.float32)


def _f0(vocals, sr):
    """(pitch in Hz per 20 ms, 0 = nothing sung). WORLD's tracker when it's installed (it hears rap
    and breathy singing far better than plain YIN), else the built-in YIN."""
    import vocalfx
    mono = vocals.mean(1) if vocals.ndim == 2 else vocals
    try:
        f0, period = vocalfx._pitch_track(mono, sr, period=20.0)
        return np.asarray(f0, np.float32), period / 1000.0
    except Exception:  # noqa: BLE001 - pyworld missing or unhappy: the simpler tracker still works
        return vocalfx.track_f0(vocals, sr, hop_s=0.02)


def contour(vocals, sr):
    """The sung tune: MIDI note per 1/FPS s (NaN where nothing clear is sung)."""
    f0, hop_s = _f0(vocals, sr)
    midi = np.where(f0 > 0, 69 + 12 * np.log2(np.maximum(f0, 1e-6) / 440.0), np.nan)
    per = max(1, int(round(1 / FPS / hop_s)))
    k = len(midi) // per
    blocks = midi[: k * per].reshape(k, per)
    voiced = (~np.isnan(blocks)).sum(1)
    med = np.full(k, np.nan, np.float32)
    ok = voiced >= max(2, per // 2)
    if ok.any():
        med[ok] = np.nanmedian(blocks[ok], axis=1)
    return med


def _vocals_of(path, work):
    """Path of the vocal stem of a song (Demucs), made inside `work`."""
    import align
    clip = os.path.join(work, "song.wav")
    from common import _ff
    _ff("-i", path, "-ac", "2", "-ar", "44100", "-c:a", "pcm_s16le", clip)
    return align.separate(clip, os.path.join(work, "stems"))["vocals"]


def features(path, vocals=None):
    """{"chroma", "contour", "bpm"} of a song. `vocals`: its vocal stem if already split."""
    import reference
    from common import _wav_read
    x = _mono(path)
    work = None
    try:
        if not vocals or not os.path.exists(vocals):
            work = tempfile.mkdtemp(prefix="close-")
            vocals = _vocals_of(path, work)
        v, vsr = _wav_read(vocals)
        c = contour(v, vsr)
    finally:
        if work:
            shutil.rmtree(work, ignore_errors=True)
    bpm, _ = reference.tempo(x[: 22050 * 120]) if len(x) > 22050 * 5 else (None, 0)
    return {"chroma": chroma(x), "contour": c, "bpm": float(bpm or 0)}


def catalog_features(folder, progress=lambda i, n, name: None):
    """[(file name, features)] for every song in the catalog folder, cached by name, size and date."""
    import safety
    cache = os.path.join(safety.home(), "Safety", "catalog-cache")
    os.makedirs(cache, exist_ok=True)
    files = sorted(f for f in os.listdir(folder) if f.lower().endswith(safety.AUDIO_EXT) and not f.startswith("."))
    out, keep = [], set()
    for i, f in enumerate(files):
        p = os.path.join(folder, f)
        st = os.stat(p)
        key = hashlib.sha1(f"{VERSION}|{f}|{st.st_size}|{int(st.st_mtime)}".encode()).hexdigest()[:20] + ".npz"
        keep.add(key)
        cp = os.path.join(cache, key)
        if os.path.exists(cp):
            z = np.load(cp)
            out.append((f, {"chroma": z["chroma"], "contour": z["contour"], "bpm": float(z["bpm"])}))
            continue
        progress(i, len(files), f)
        try:
            ft = features(p)
        except Exception as ex:  # noqa: BLE001 - one unreadable song must not stop the check
            emit(event="progress", stage="close", overall=0.1, message=f"Couldn't read “{f}” ({str(ex)[:80]}); skipping it")
            continue
        np.savez_compressed(cp, chroma=ft["chroma"], contour=ft["contour"], bpm=ft["bpm"])
        out.append((f, ft))
    for old in os.listdir(cache):                            # songs removed from the catalog
        if old.endswith(".npz") and old not in keep:
            os.remove(os.path.join(cache, old))
    return out


# ------------------------------------------------------------------ comparing

def _rescale(seq, ratio):
    """`seq` played `ratio` times faster (nearest frame; works for 1-D contours and 2-D chroma)."""
    if abs(ratio - 1) < 1e-3 or len(seq) < 2:
        return seq
    idx = np.round(np.arange(0, len(seq) - 1, ratio)).astype(int)
    return seq[idx]


def tempo_ratios(bpm_a, bpm_b):
    """Speed-ups of song B worth trying so it lines up with song A (always includes 1)."""
    out = [1.0, 0.94, 1.06]
    if bpm_a and bpm_b:
        for r in (bpm_a / bpm_b, 2 * bpm_a / bpm_b, bpm_a / (2 * bpm_b)):
            if 0.75 <= r <= 1.33 and all(abs(r - o) > 0.015 for o in out):
                out.append(float(r))
    return out


def melody_match(a, b, ratios=(1.0,)):
    """Longest-agreeing stretch between two tunes. Returns {"score": share of a WIN-second stretch of
    `a` sung on the same notes as some stretch of `b` (in any key), "at": s in a, "there": s in b}."""
    L, hop = int(WIN * FPS), int(HOP * FPS)
    best = {"score": 0.0, "at": 0.0, "there": 0.0, "ratio": 1.0}
    if len(a) < L or len(b) < L:
        return best
    wins = []
    for i in range(0, len(a) - L + 1, hop):
        w = a[i:i + L]
        ok = ~np.isnan(w)
        if ok.sum() < MIN_VOICED * L:
            continue                                         # mostly silence
        q = np.percentile(w[ok], [10, 90])
        if q[1] - q[0] < 3.0:
            continue                                         # rapped / one note: no tune to copy
        wins.append((i, w, int(ok.sum())))
    if not wins:
        return best
    for r in ratios:
        bb = _rescale(b, r)
        if len(bb) < L:
            continue
        X = np.lib.stride_tricks.sliding_window_view(bb, L)
        for i, w, voiced in wins:
            D = X - w[None, :]
            both = ~np.isnan(D)
            enough = both.sum(1) >= 0.6 * voiced
            if not enough.any():
                continue
            Dk, bk = D[enough], both[enough]
            with np.errstate(all="ignore"):
                shift = np.nanmedian(Dk, axis=1, keepdims=True)
            d = np.abs(Dk - shift)
            same = ((d <= TOL) & bk).sum(1) / voiced
            j = int(np.argmax(same))
            if same[j] > best["score"]:
                rows = np.where(enough)[0]
                best = {"score": float(round(same[j], 3)), "at": round(i / FPS, 1),
                        "there": round(float(rows[j] * r / FPS), 1), "ratio": round(r, 3)}
    return best


def audio_match(a, b, seconds=10.0):
    """How alike the most similar `seconds`-long stretches of two mixes are (1 = the same audio).
    Same key and speed only: this looks for a lifted recording, not a similar chord loop."""
    L = int(seconds * CHROMA_FPS)
    best = {"score": 0.0, "at": 0.0, "there": 0.0}
    if len(a) < L or len(b) < L:
        return best
    S = a @ b.T                                              # frames of a x frames of b
    n, m = S.shape
    for off in range(-(n - L), m - L + 1):                   # every diagonal long enough
        d = np.diagonal(S, off)
        if len(d) < L:
            continue
        cs = np.concatenate([[0.0], np.cumsum(d)])
        run = (cs[L:] - cs[:-L]) / L
        k = int(np.argmax(run))
        if run[k] > best["score"]:
            i, j = (k, k + off) if off >= 0 else (k - off, k)
            best = {"score": float(round(run[k], 3)), "at": round(i / CHROMA_FPS, 1), "there": round(j / CHROMA_FPS, 1)}
    return best


def shifted_match(a, b, ratios=(1.0,), seconds=10.0):
    """audio_match after trying song `b` in all 12 keys and at each speed in `ratios`: catches a
    stretch that was lifted and then pitched or sped up. Returns the best, with "key" (semitones) and "ratio"."""
    best = {"score": 0.0, "at": 0.0, "there": 0.0, "key": 0, "ratio": 1.0}
    for r in ratios:
        br = _rescale(b, r)
        for k in range(12):
            m = audio_match(a, np.roll(br, k, axis=1), seconds)
            if m["score"] > best["score"]:
                best = dict(m, there=round(m["there"] * r, 1), key=k if k <= 6 else k - 12, ratio=round(r, 3))
    return best


def usable_windows(c):
    """How many stretches of a tune can be compared (enough singing, more than one note)."""
    L, hop, n = int(WIN * FPS), int(HOP * FPS), 0
    for i in range(0, len(c) - L + 1, hop):
        w = c[i:i + L]
        ok = ~np.isnan(w)
        if ok.sum() >= MIN_VOICED * L:
            q = np.percentile(w[ok], [10, 90])
            n += q[1] - q[0] >= 3.0
    return int(n)


def _level(score, look, close):
    return "too_close" if score >= close else "look" if score >= look else "clear"


def compare(take_ft, cat):
    """Results per catalog song plus the overall verdict."""
    order = {"clear": 0, "look": 1, "too_close": 2}
    results = []
    for name, ft in cat:
        mel = melody_match(take_ft["contour"], ft["contour"], tempo_ratios(take_ft.get("bpm"), ft.get("bpm")))
        ratios = tempo_ratios(take_ft.get("bpm"), ft.get("bpm"))
        aud = audio_match(take_ft["chroma"], ft["chroma"])
        shf = shifted_match(take_ft["chroma"], ft["chroma"], ratios)
        lv_m, lv_a = _level(mel["score"], MELODY_LOOK, MELODY_CLOSE), _level(aud["score"], AUDIO_LOOK, AUDIO_CLOSE)
        lv_s = _level(shf["score"], SHIFT_LOOK, SHIFT_CLOSE)
        if order[lv_s] > order[lv_a]:                        # report the stronger of the two audio findings
            aud, lv_a = shf, lv_s
        results.append({"song": os.path.splitext(name)[0], "melody": mel, "recording": aud, "shifted": shf["score"],
                        "melody_verdict": lv_m, "recording_verdict": lv_a,
                        "verdict": max(lv_m, lv_a, key=order.get)})
    verdict = max([r["verdict"] for r in results] or ["clear"], key=order.get)
    return verdict, results


def _clock(t):
    return f"{int(t) // 60}:{int(t) % 60:02d}"


def explain(verdict, results):
    """One plain sentence for the release checklist."""
    if not results:
        return "No catalog songs to compare with yet (put songs in “My Catalog” to turn this check on)."
    worst = [r for r in results if r["verdict"] == verdict]
    if verdict == "clear":
        top = max(results, key=lambda r: r["melody"]["score"])
        return (f"Not close to any of your {len(results)} catalog songs. Closest tune: “{top['song']}”, "
                f"{int(top['melody']['score'] * 100)}% alike over its most similar {int(WIN)} seconds (under {int(MELODY_LOOK * 100)}% is fine).")
    parts = []
    for r in worst[:3]:
        if r["melody_verdict"] == verdict:
            parts.append(f"the tune at {_clock(r['melody']['at'])} is {int(r['melody']['score'] * 100)}% like "
                         f"“{r['song']}” at {_clock(r['melody']['there'])}")
        if r["recording_verdict"] == verdict:
            how = " (pitched or sped up)" if r["recording"].get("key") or abs(r["recording"].get("ratio", 1) - 1) > .01 else ""
            parts.append(f"the sound at {_clock(r['recording']['at'])} is nearly the same audio as "
                         f"“{r['song']}” at {_clock(r['recording']['there'])}{how}")
    lead = "Too close: " if verdict == "too_close" else "Worth a listen: "
    tail = " Change that part before releasing." if verdict == "too_close" else " Listen to both; if they don't sound alike to you, it's fine."
    return lead + "; ".join(parts) + "." + tail


def check(take, catalog=None, vocals=None, bpm=None, progress=lambda f, m: None):
    import safety
    folder = catalog or safety.catalog_dir()
    if not os.path.isdir(folder):
        return {"verdict": "clear", "songs": 0, "results": [], "message": explain("clear", [])}
    progress(0.05, "Listening to your catalog songs (first time only)")
    cat = catalog_features(folder, lambda i, n, name: progress(0.05 + 0.6 * i / max(1, n), f"Listening to catalog song {i + 1} of {n} (first time only)"))
    # a take that is itself in the catalog folder isn't compared with itself
    cat = [(n, f) for n, f in cat if os.path.abspath(os.path.join(folder, n)) != os.path.abspath(take)]
    progress(0.7, "Listening to this song")
    ft = features(take, vocals)
    if bpm:
        ft["bpm"] = float(bpm)
    progress(0.85, "Comparing tunes")
    verdict, results = compare(ft, cat)
    results.sort(key=lambda r: -max(r["melody"]["score"], r["recording"]["score"] - 0.2))
    return {"verdict": verdict, "songs": len(cat), "results": results, "message": explain(verdict, results)}


def take_vocals(take):
    """The take's vocal stem if the word finder already made one."""
    t = os.path.splitext(take)[0] + ".words.json"
    try:
        v = (json.load(open(t)).get("stems") or {}).get("vocals")
        return v if v and os.path.exists(v) and os.path.getmtime(v) >= os.path.getmtime(take) else None
    except (OSError, ValueError):
        return None


def take_bpm(take):
    name = os.path.splitext(take)[0]
    for _ in range(8):
        p = name + ".plan.json"
        if os.path.exists(p):
            try:
                return float(json.load(open(p)).get("bpm") or 0) or None
            except (OSError, ValueError):
                return None
        if " + " not in os.path.basename(name):
            break
        name = name.rsplit(" + ", 1)[0]
    return None


def calibrate(folder=None):
    """How the check behaves on your own catalog: every pair of different songs should come out
    clear, and each song against a copy of itself in another key and speed should be too_close."""
    import safety
    from common import _ff
    folder = folder or safety.catalog_dir()
    cat = catalog_features(folder, lambda i, n, name: emit(event="progress", overall=round(0.5 * i / max(1, n), 3),
                                                            message=f"Listening to catalog song {i + 1} of {n}"))
    pairs = []
    for i, (na, fa) in enumerate(cat):
        for nb, fb in cat[i + 1:]:
            v, res = compare(fa, [(nb, fb)])
            pairs.append({"a": na, "b": nb, "melody": res[0]["melody"]["score"], "recording": res[0]["recording"]["score"],
                          "shifted": res[0]["shifted"], "verdict": v})
    selfs = []
    for name, ft in cat:
        work = tempfile.mkdtemp(prefix="calib-")
        try:
            alt = os.path.join(work, "alt.wav")      # +2 semitones and 5% faster, 60 s from 0:30
            _ff("-ss", "30", "-t", "60", "-i", os.path.join(folder, name), "-af",
                "asetrate=44100*1.12246,aresample=44100,atempo=0.9354", "-ac", "2", alt)
            v, res = compare(features(alt), [(name, ft)])
            selfs.append({"song": name, "melody": res[0]["melody"]["score"], "recording": res[0]["recording"]["score"],
                          "shifted": res[0]["shifted"], "verdict": v})
        finally:
            shutil.rmtree(work, ignore_errors=True)
    mel = sorted(p["melody"] for p in pairs)
    sh = sorted(p["shifted"] for p in pairs)
    emit(event="done", songs=len(cat), pairs=pairs, shifted_copies=selfs,
         tune_windows={n: [usable_windows(f["contour"]), round(float((~np.isnan(f["contour"])).mean()), 3)] for n, f in cat},
         different_shifted_max=sh[-1] if sh else None, different_shifted_p90=sh[int(len(sh) * .9)] if sh else None,
         copies_shifted_min=min([x["shifted"] for x in selfs] or [0]),
         different_melody_max=mel[-1] if mel else None, different_melody_median=mel[len(mel) // 2] if mel else None,
         different_recording_max=max([p["recording"] for p in pairs] or [0]),
         flagged_pairs=[p for p in pairs if p["verdict"] != "clear"])
    return 0


def main_close(args):
    sys.path.insert(0, HERE)
    try:
        res = check(args.take, args.catalog, args.vocals or take_vocals(args.take), args.bpm or take_bpm(args.take),
                    progress=lambda f, m: emit(event="progress", stage="close", overall=round(f, 3), message=m))
    except Exception as ex:  # noqa: BLE001
        emit(event="error", message=f"Couldn't run the “too close” check: {str(ex)[:200]}")
        return 1
    emit(event="done", **res)
    return 0
