"""`engine.py tracks split|rows`: a finished take as four tracks, plus ready-to-draw data for the editor.

  engine.py tracks split <take> --stems-dir D [--plan P]   split into vocals/drums/bass/music, write
                                                           tracks.json + rows.json (about a minute, once)
  engine.py tracks rows  <take> --stems-dir D [--plan P]   rebuild rows.json from the tracks on disk (seconds)

The tracks live in D/<take name>/ (docs/plan/09-track-layout.md is the file contract). The split itself
is Demucs (align.separate, cached); everything else here is plain numpy, no AI model:

  env     peak level 0..1 every HOP seconds per track (waveform drawing)
  drums   hits {t, kind: kick|snare|hat, level} from band energy and onset picking
  bass    held notes {start, end, midi} from a pitch track in the bass range
  melody  pieces of steady sung pitch {start, end, midi} from the vocal

The analysis functions take numpy arrays + a sample rate, so they can be tested on synthetic audio.
"""
import argparse, json, os, subprocess, sys, tempfile, time, traceback

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from common import _to_sr, _wav_read, _wav_write, emit  # noqa: E402

SR = 44100
HOP = 0.02                                   # rows.json time step for the waveforms
# file name of each track, by the name the editor uses ("music" is Demucs' "other")
FILES = {"vocals": "vocals.wav", "drums": "drums.wav", "bass": "bass.wav", "music": "other.wav"}
DEMUCS = {"vocals": "vocals", "drums": "drums", "bass": "bass", "music": "other"}


# --- small helpers ----------------------------------------------------------------------------

def _mono(x):
    return x.mean(1) if x.ndim == 2 else x


def _db(x):
    return 20 * np.log10(np.maximum(x, 1e-12))


def _block_peak(a, n):
    """Peak of |a| over consecutive blocks of n samples (the last, short block padded with zeros)."""
    k = -(-len(a) // n)
    pad = np.zeros(k * n, np.float32)
    pad[:len(a)] = np.abs(a)
    return pad.reshape(k, n).max(1)


def _block_power(a, n):
    k = -(-len(a) // n)
    pad = np.zeros(k * n, np.float32)
    pad[:len(a)] = a
    return (pad.reshape(k, n) ** 2).mean(1)


def _slide_max(a, w):
    """Centered running maximum over w frames (w odd or even; the window is a[i-w//2 : i-w//2+w])."""
    if w <= 1:
        return a.copy()
    p = np.pad(a, (w // 2, w - 1 - w // 2), mode="edge")
    return np.lib.stride_tricks.sliding_window_view(p, w).max(1)


def _trail_max(a, w):
    """Running maximum over the last w frames (never looks ahead, so an onset is never found early)."""
    if w <= 1:
        return a.copy()
    return np.lib.stride_tricks.sliding_window_view(np.pad(a, (w - 1, 0), mode="edge"), w).max(1)


def _bands(x, sr, edges, block_s=30.0):
    """Zero-phase FFT band-passes of a long mono signal, one per (lo, hi) in edges (Hz; None = open).
    Soft 8th-order edges; done in 30 s blocks with overlap so memory stays small."""
    out = [np.empty(len(x), np.float32) for _ in edges]
    blk, pad = int(block_s * sr), int(0.5 * sr)
    for i in range(0, len(x), blk):
        a, b = max(0, i - pad), min(len(x), i + blk + pad)
        X = np.fft.rfft(x[a:b])
        f = np.maximum(np.fft.rfftfreq(b - a, 1 / sr), 1e-3)
        keep = min(blk, len(x) - i)
        for o, (lo, hi) in zip(out, edges):
            g = np.ones_like(f)
            if lo:
                g /= 1 + (lo / f) ** 8
            if hi:
                g /= 1 + (f / hi) ** 8
            o[i:i + keep] = np.fft.irfft(X * g, n=b - a)[i - a:i - a + keep]
    return out


# --- waveforms --------------------------------------------------------------------------------

ENV_SILENT_DB = -60.0   # a track whose loud parts stay under -60 dBFS is drawn flat (only split leftovers)


def envelope(x, sr, hop=HOP):
    """Peak level per hop, 0..1, scaled to the track's own loud level (99.5th percentile of the hop
    peaks = 1.0), so a quiet bass line still draws as clearly as a loud vocal. Length = ceil(len/hop)."""
    pk = _block_peak(np.abs(x).max(1) if x.ndim == 2 else x, max(1, int(round(hop * sr))))
    ref = float(np.percentile(pk, 99.5)) if len(pk) else 0.0
    if ref <= 10 ** (ENV_SILENT_DB / 20):
        return np.zeros(len(pk), np.float32)
    return np.clip(pk / ref, 0, 1).astype(np.float32)


# --- drums ------------------------------------------------------------------------------------
# Bands (Hz). Kick lives under 150 Hz; snare has body + noise 150-5000 Hz; hats sit above ~6 kHz.
# "upper" (1-5 kHz) is what tells a snare's rattle from a hat: a kick's pitch sweep never reaches it.
DRUM_BANDS = {"low": (30, 150), "mid": (150, 5000), "upper": (1000, 5000), "high": (6000, 16000)}
MS = 0.001                 # analysis step: 1 ms blocks
SMOOTH_MS = {"low": 12, "mid": 4, "high": 3}        # running max before the dB curve (a 40 Hz half period)
LAG_MS = {"low": 15, "mid": 8, "high": 8}           # an onset = level now vs. this long ago
RISE_DB = {"low": 9.0, "mid": 8.0, "high": 8.0}     # how sharp a rise must be to count as a hit
GAP_MS = {"low": 60, "mid": 40, "high": 40}         # at most one hit per band in this window
BAND_FLOOR_DB = -30.0      # a band more than 30 dB under the drum track's loudest band counts as absent
LOUD_DB = -30.0            # a hit must reach within 30 dB of its band's loud level (99.5th percentile)
KICK_SHARE = 0.5           # kick: at least half of the new energy is under 150 Hz
MERGE_MS = 25              # mid/high onsets this close are one hit
HAT_RATIO = 1.5            # hat: energy above 6 kHz >= 1.5x the 1-5 kHz energy ...
HAT_SHORT = 0.15           # ... and short: 50-100 ms after the hit under 15% of the first 30 ms
HAT_PURE = 6.0             # ... or almost nothing in 1-5 kHz at all (open hats ring longer)
WITH_KICK_DB = -24.0       # a snare/hat on top of a kick must be loud on its own band's scale
WITH_KICK_SUSTAIN = 0.1    # and last past 10 ms (a kick's beater click dies within a few ms)


def _band_onsets(env, lag, rise_db, gap, loud_floor, floor):
    """Frames where the band's level (dB) jumps by >= rise_db versus `lag` frames earlier, picked as
    local maxima at least `gap` frames apart, loud enough on the band's own scale."""
    L = _db(env + floor)
    rise = np.zeros_like(L)
    rise[lag:] = L[lag:] - L[:-lag]
    loud_after = _slide_max(L, 2 * lag)[np.minimum(np.arange(len(L)) + lag, len(L) - 1)]
    peak = (rise >= rise_db) & (rise >= _slide_max(rise, 2 * gap + 1)) & (loud_after >= loud_floor)
    picks, last = [], -10 ** 9
    for f in np.flatnonzero(peak):
        if f - last >= gap:
            picks.append(int(f))
            last = f
    return picks


def _refine(env, f, lag):
    """Move an onset back to where the level first climbed a quarter of the way from the quiet
    just before to the hit's peak (1 ms steps). env is a trailing running max (never early)."""
    a = max(0, f - lag - 20)
    pre = env[a:max(a + 1, f - lag + 1)].min()
    peak = env[f:f + 15].max() if f < len(env) else env[-1]
    thr = pre + 0.25 * (peak - pre)
    seg = env[a:f + 1]
    below = np.flatnonzero(seg < thr)
    return a + (int(below[-1]) + 1 if len(below) else 0)


def drum_hits(x, sr):
    """Drum hits in a drum track: [{t, kind, level}], sorted by time. kind is kick, snare or hat;
    level 0..1 on that kind's band scale. A kick and a hat at the same moment give two hits.
    Tuned to miss a faint ghost note rather than draw noise."""
    mono = _mono(x).astype(np.float32)
    names = list(DRUM_BANDS)
    sig = dict(zip(names, _bands(mono, sr, [DRUM_BANDS[k] for k in names])))
    n = max(1, int(round(MS * sr)))
    pk = {k: _block_peak(s, n) for k, s in sig.items()}
    pw = {k: _block_power(s, n) for k, s in sig.items()}
    del sig
    env = {k: _slide_max(pk[k], SMOOTH_MS.get(k, 3)) for k in pk}         # for finding hits
    trail = {k: _trail_max(pk[k], SMOOTH_MS.get(k, 3)) for k in pk}       # for timing them
    ref = {k: float(np.percentile(env[k], 99.5)) for k in env}
    top = max(ref[k] for k in ("low", "mid", "high"))
    if top < 1e-3:                                     # a silent drum track (-60 dBFS): nothing to draw
        return []
    eff = {k: max(ref[k], top * 10 ** (BAND_FLOOR_DB / 20)) for k in ref}
    T = len(pk["low"])

    def mean(k, a, b):
        a, b = max(0, a), min(T, b)
        return float(pw[k][a:b].mean()) if b > a else 0.0

    def rise(k, t):
        return max(0.0, mean(k, t, t + 30) - mean(k, t - 35, t - 5))

    def level(k, t):
        return float(np.clip(env[k][t:t + 30].max() / eff[k], 0, 1))

    found = {}
    for k in ("low", "mid", "high"):
        floor = eff[k] * 10 ** (-45 / 20)
        loud = _db(eff[k]) + LOUD_DB
        picks = _band_onsets(env[k], LAG_MS[k], RISE_DB[k], GAP_MS[k], loud, floor)
        found[k] = sorted({_refine(trail[k], f, LAG_MS[k]) for f in picks})

    hits = []
    kicks = []
    for t in found["low"]:
        r = {k: rise(k, t) for k in ("low", "mid", "high")}
        if r["low"] >= KICK_SHARE * (sum(r.values()) + 1e-12):
            kicks.append(t)
            hits.append((t, "kick", level("low", t)))
    ups = sorted([(t, "mid") for t in found["mid"]] + [(t, "high") for t in found["high"]])
    events = []
    for t, k in ups:                                    # mid and high onsets close together = one hit
        if events and t - events[-1][0] <= MERGE_MS:
            continue
        events.append((t, k))
    kicks_a = np.array(kicks) if kicks else np.zeros(0, int)
    for t, _ in events:
        H, U, M = rise("high", t), rise("upper", t), rise("mid", t)
        with_kick = len(kicks_a) and np.abs(kicks_a - t).min() <= MERGE_MS
        if with_kick:
            # the kick's own sweep and beater click show up here too: keep only a hit that is loud in
            # the 1-5 kHz or 6+ kHz band and still sounding 10-30 ms later
            own = max(level("upper", t), level("high", t))
            band = "high" if H >= U else "upper"
            sustain = mean(band, t + 10, t + 30) / (mean(band, t, t + 8) + 1e-12)
            if own < 10 ** (WITH_KICK_DB / 20) or sustain < WITH_KICK_SUSTAIN:
                continue
        late = mean("high", t + 50, t + 100) / (mean("high", t, t + 30) + 1e-12)
        if H >= HAT_RATIO * U and (late < HAT_SHORT or H >= HAT_PURE * U):
            hits.append((t, "hat", level("high", t)))
        elif not with_kick or U > 0.1 * H:
            hits.append((t, "snare", level("mid", t)))
    hits.sort()
    step = n / sr
    return [{"t": round(t * step, 3), "kind": k, "level": round(lv, 2)} for t, k, lv in hits]


# --- notes (bass and melody) ------------------------------------------------------------------

def notes_from_f0(f0, hop, t0=0.0, tol=0.6, min_len=0.08, digits=None, voiced=None):
    """Group a pitch track (Hz per frame, 0 = no pitch) into notes of steady pitch:
    [{start, end, midi}]. A note ends when the pitch leaves the note's average by more than `tol`
    semitones or stops; notes shorter than min_len are dropped. digits=None rounds midi to a whole
    note number, otherwise to that many decimals. Frame k is at t0 + k * hop."""
    f0 = np.asarray(f0, np.float64)
    ok = f0 > 0
    if voiced is not None:
        ok &= voiced[:len(f0)]
    midi = np.full(len(f0), np.nan)
    midi[ok] = 69 + 12 * np.log2(f0[ok] / 440.0)
    if len(midi) >= 3:                                  # a 3-frame median drops one-frame glitches
        st = np.stack([np.roll(midi, 1), midi, np.roll(midi, -1)])
        st[0, 0] = st[2, -1] = np.nan
        with np.errstate(all="ignore"):
            import warnings
            with warnings.catch_warnings():
                warnings.simplefilter("ignore", RuntimeWarning)
                med = np.nanmedian(st, 0)
        midi = np.where(np.isnan(midi), np.nan, med)
    notes, cur = [], []

    def close():
        if cur and len(cur) * hop >= min_len - 1e-9:
            m = float(np.median([v for _, v in cur]))
            notes.append({"start": round(t0 + cur[0][0] * hop, 3), "end": round(t0 + (cur[-1][0] + 1) * hop, 3),
                          "midi": int(round(m)) if digits is None else round(m, digits)})
        cur.clear()

    total = 0.0
    for i, m in enumerate(midi):                       # frames, not samples: ~10k steps for a song
        if np.isnan(m):
            close()
            total = 0.0
            continue
        if cur and abs(m - total / len(cur)) > tol:
            close()
            total = 0.0
        cur.append((i, m))
        total += m
    close()
    return notes


def _gate(x, sr, hop, n, below_db, win_s=0.064):
    """Per pitch frame: is the track within `below_db` of its loud level (so leakage in quiet parts
    doesn't turn into notes)? Frame k covers [k*hop, k*hop + win_s]."""
    mono = _mono(x)
    h = int(round(hop * sr))
    p = _block_power(mono, h)
    win = max(1, int(round(win_s / hop)))
    p = np.convolve(p, np.ones(win) / win, mode="full")[win - 1:]       # forward window
    rms = np.sqrt(p)
    ref = float(np.percentile(rms, 99)) if len(rms) else 0.0
    g = rms >= max(ref, 1e-4) * 10 ** (below_db / 20)
    out = np.zeros(n, bool)
    out[:min(n, len(g))] = g[:n]
    return out


BASS_HOP = 0.02
BASS_RANGE = (30.0, 250.0)        # B0..B3
BASS_SR = 4000                    # the bass is analysed at 4 kHz (after a 400 Hz low-pass)
BASS_WIN = 0.1                    # 100 ms comparison window: three periods of a 30 Hz note
BASS_MIN = 0.08                   # notes under 80 ms are dropped (slides, finger noise)


def bass_f0(x, sr, hop=BASS_HOP, fmin=BASS_RANGE[0], fmax=BASS_RANGE[1], thresh=0.15):
    """YIN pitch (Hz per frame, 0 = none) for low notes. vocalfx.track_f0 can't go under ~60 Hz (its
    64 ms window), so this one uses a fixed 100 ms comparison window at 4 kHz. Frame k starts at k*hop."""
    mono = _bands(_mono(x).astype(np.float32), sr, [(None, 400)])[0]
    m = np.interp(np.arange(0, len(mono) - 1, sr / BASS_SR), np.arange(len(mono)), mono).astype(np.float32)
    W, tmin, tmax = int(BASS_WIN * BASS_SR), int(BASS_SR / fmax), int(np.ceil(BASS_SR / fmin)) + 1
    h = int(round(hop * BASS_SR))
    n = (len(m) - W - tmax) // h + 1
    if n <= 0:
        return np.zeros(0, np.float32)
    F = m[np.arange(W + tmax)[None, :] + h * np.arange(n)[:, None]]
    d = np.empty((n, tmax), np.float32)
    d[:, 0] = 0
    for tau in range(1, tmax):                            # lags, not samples: ~130 vector steps
        diff = F[:, :W] - F[:, tau:tau + W]
        d[:, tau] = np.einsum("ij,ij->i", diff, diff)
    cm = d[:, 1:] * np.arange(1, tmax) / np.maximum(np.cumsum(d[:, 1:], 1), 1e-12)
    cm = np.concatenate([np.ones((n, 1), np.float32), cm], 1)
    seg = cm[:, tmin:]
    below = seg < thresh
    has = below.any(1)
    first = np.argmax(below, 1)
    # walk down to the bottom of that dip (vectorised: the dip's minimum before it rises above thresh)
    idx = np.arange(seg.shape[1])[None, :]
    in_dip = below & (idx >= first[:, None]) & (np.cumsum(~below & (idx >= first[:, None]), 1) == 0)
    T = np.argmin(np.where(in_dip, seg, np.inf), 1) + tmin
    Tc = np.clip(T, 1, tmax - 2)
    r = np.arange(n)
    a_, b_, c_ = cm[r, Tc - 1], cm[r, Tc], cm[r, Tc + 1]
    den = a_ - 2 * b_ + c_
    Tf = Tc + np.where(np.abs(den) > 1e-9, 0.5 * (a_ - c_) / np.where(den == 0, 1, den), 0)
    f0 = np.where(has, BASS_SR / Tf, 0).astype(np.float32)
    return f0


def bass_notes(x, sr):
    """Held bass notes: [{start, end, midi}] (whole MIDI numbers)."""
    f0 = bass_f0(x, sr)
    return notes_from_f0(f0, BASS_HOP, t0=BASS_WIN / 2, tol=0.6, min_len=BASS_MIN,
                         voiced=_gate(x, sr, BASS_HOP, len(f0), -30.0, BASS_WIN))


MELODY_HOP = 0.01
MELODY_MIN = 0.06


def melody_notes(x, sr):
    """Sung pitch from the vocal, in pieces of steady pitch: [{start, end, midi}] (midi to 0.1)."""
    import vocalfx
    f0, hop = vocalfx.track_f0(x, sr, hop_s=MELODY_HOP)
    return notes_from_f0(f0, hop, t0=0.032, tol=0.7, min_len=MELODY_MIN, digits=1,
                         voiced=_gate(x, sr, hop, len(f0), -35.0))


# --- the split ---------------------------------------------------------------------------------

def fold_leftover(take, stems):
    """Make vocals + drums + bass + other add back up to the take: whatever the split left out goes
    into other ("music"). take: (n, 2) array; stems: dict of (m, 2) arrays (padded/trimmed to n).
    Returns (stems with the new other, residual_db before rounding to 16 bit)."""
    n = len(take)
    fit = {}
    for k, s in stems.items():
        s = s[:n]
        if len(s) < n:
            s = np.concatenate([s, np.zeros((n - len(s), s.shape[1]), s.dtype)])
        fit[k] = s.astype(np.float32)
    rest = take.astype(np.float32) - fit["vocals"] - fit["drums"] - fit["bass"] - fit["other"]
    fit["other"] = fit["other"] + rest
    return fit, residual_db(take, fit)


def residual_db(take, stems):
    """How far the tracks' sum is from the take, in dB relative to the take (-120 = identical)."""
    total = sum(stems[k][:len(take)] for k in ("vocals", "drums", "bass", "other"))
    err = float(np.sqrt(np.mean((take[:len(total)] - total) ** 2))) if len(total) else 0.0
    ref = float(np.sqrt(np.mean(take ** 2))) if len(take) else 0.0
    if err <= 0 or ref <= 0:
        return -120.0
    return round(max(-120.0, 20 * np.log10(err / ref)), 1)


def _mtime(p):
    try:
        return os.path.getmtime(p)
    except OSError:
        return 0.0


def _write_json(path, obj):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, separators=(",", ":"))
    os.replace(tmp, path)               # readers never see half a file


def _plan_bpm(plan):
    try:
        return float(json.load(open(plan)).get("bpm") or 0) or None
    except (OSError, ValueError, TypeError, AttributeError):
        return None


def _measure_bpm(mono, sr):
    """Tempo from the take itself (reference.tempo: onset autocorrelation), on up to 60 s of the
    middle of the song. None when it can't tell."""
    import reference
    if sr != reference.SR:
        idx = np.arange(0, len(mono) - 1, sr / reference.SR)
        mono = np.interp(idx, np.arange(len(mono)), mono).astype(np.float32)
    s = reference.SR
    dur = len(mono) / s
    a = int(min(30.0, dur * 0.15) * s) if dur > 60 else 0
    bpm, _ = reference.tempo(mono[a:a + 60 * s])
    return float(bpm) if bpm else None


def tracks_folder(take, stems_dir):
    return os.path.join(stems_dir, os.path.splitext(os.path.basename(take))[0])


def _progress(stage, overall, message):
    emit(event="progress", stage=stage, fraction=round(overall, 3), overall=round(overall, 3), message=message)


def build_rows(folder, progress=_progress):
    """rows.json from the four tracks in `folder`. Returns its path."""
    rows = {"version": 1, "hop": HOP, "env": {}}
    for i, (name, fn) in enumerate(FILES.items()):
        path = os.path.join(folder, fn)
        if not os.path.exists(path):
            raise FileNotFoundError(path)
        progress("rows", 0.6 + 0.1 * i, {"vocals": "Following the vocal", "drums": "Finding the drum hits",
                                          "bass": "Following the bass notes", "music": "Drawing the music"}[name])
        x, sr = _wav_read(path)
        rows["env"][name] = [round(float(v), 2) for v in envelope(x, sr)]
        if name == "drums":
            rows["drums"] = drum_hits(x, sr)
        elif name == "bass":
            rows["bass"] = bass_notes(x, sr)
        elif name == "vocals":
            rows["melody"] = melody_notes(x, sr)
        del x
    out = os.path.join(folder, "rows.json")
    _write_json(out, {k: rows[k] for k in ("version", "hop", "env", "drums", "bass", "melody")})
    return out


def split(take, stems_dir, plan=None, separate=None, progress=_progress):
    """Split a take into its four tracks (cached), fold the leftover into other.wav, write tracks.json
    and rows.json. separate(take, stems_dir) -> {vocals, drums, bass, other: path} is align.separate
    unless given (tests pass a stub). Returns the done event."""
    if not os.path.exists(take):
        raise FileNotFoundError(take)
    if plan is None:
        guess = os.path.splitext(take)[0] + ".plan.json"
        plan = guess if os.path.exists(guess) else None
    folder = tracks_folder(take, stems_dir)
    tj, rj = os.path.join(folder, "tracks.json"), os.path.join(folder, "rows.json")
    wavs = [os.path.join(folder, f) for f in FILES.values()]
    resung = os.path.exists(os.path.join(folder, "original", "vocals.wav"))
    sources = [take] + wavs + ([plan] if plan else [])
    if all(os.path.exists(p) for p in wavs + [tj, rj]) and \
            _mtime(rj) >= _mtime(tj) >= max(_mtime(p) for p in sources):
        meta = json.load(open(tj))
        return dict(event="done", tracks=folder, tracks_json=tj, rows_json=rj, bpm=meta.get("bpm"),
                    residual_db=meta.get("residual_db"), resung=meta.get("resung", resung), skipped=True)

    if resung:
        # a line was re-sung: vocals.wav is the current vocal and must not be split again or refolded
        progress("split", 0.3, "Using the tracks this take already has")
    else:
        progress("split", 0.05, "Splitting the song into vocal, drums, bass and music (about a minute)")
        if separate is None:
            from align import separate
        try:
            got = separate(take, stems_dir)
        except (OSError, subprocess.CalledProcessError) as ex:
            if isinstance(ex, FileNotFoundError) and ex.filename == take:
                raise
            raise RuntimeError("The track splitter (Demucs) couldn't run. Run engine/setup.sh again, "
                               f"then try once more. ({type(ex).__name__})") from ex
        folder = os.path.dirname(got["vocals"])
        wavs = [got[DEMUCS[k]] for k in FILES]
    old = {}
    try:
        old = json.load(open(tj))
    except (OSError, ValueError):
        pass

    progress("fold", 0.4, "Checking the four tracks add back up to the song")
    work = tempfile.mkdtemp(prefix="tracks-")
    try:
        x, _ = _wav_read(_to_sr(take, SR, work))
        folded = old.get("residual_db") is not None and _mtime(tj) >= max(_mtime(p) for p in [take] + wavs)
        if resung or folded:
            res = old.get("residual_db")
        else:
            stems = {DEMUCS[k]: _wav_read(_to_sr(p, SR, work))[0] for k, p in zip(FILES, wavs)}
            fit, _ = fold_leftover(x, stems)
            del stems
            for k, p in zip(FILES, wavs):
                _wav_write(p, fit[DEMUCS[k]], SR)
            del fit
            res = residual_db(x, {DEMUCS[k]: _wav_read(p)[0] for k, p in zip(FILES, wavs)})   # as saved (16 bit)

        progress("beat", 0.5, "Finding the beat grid")
        bpm = _plan_bpm(plan) if plan else None
        if bpm is None:
            bpm = _measure_bpm(_mono(x), SR)
        grid = dict(beat=None, beat_phase=None, bar_phase=None)
        if bpm:
            import sounds
            tmp = os.path.join(work, "take44.wav")
            _wav_write(tmp, x, SR)
            ph = sounds.beat_phase(tmp, bpm)
            grid = dict(beat=round(60.0 / bpm, 4), beat_phase=round(ph, 4),
                        bar_phase=round(sounds.bar_phase(tmp, bpm, ph), 4))
        meta = {"version": 1, "take": os.path.abspath(take), "sample_rate": SR, "duration": round(len(x) / SR, 3),
                "tracks": dict(FILES), "bpm": round(bpm, 2) if bpm else None, **grid, "beats_per_bar": 4,
                "residual_db": res, "resung": resung}
        del x
    finally:
        import shutil
        shutil.rmtree(work, ignore_errors=True)
    _write_json(tj, meta)
    if not (os.path.exists(rj) and _mtime(rj) >= max(_mtime(p) for p in wavs)):
        build_rows(folder, progress)
    os.utime(rj)          # rows.json is newest: the next split can skip everything
    return dict(event="done", tracks=folder, tracks_json=tj, rows_json=rj, bpm=meta["bpm"],
                residual_db=res, resung=resung, skipped=False)


def rows(take, stems_dir, progress=_progress):
    folder = tracks_folder(take, stems_dir)
    if not all(os.path.exists(os.path.join(folder, f)) for f in FILES.values()):
        raise RuntimeError("This take hasn't been split into tracks yet. Split it first (tracks split).")
    out = build_rows(folder, progress)
    return dict(event="done", tracks=folder, rows_json=out)


def main():
    ap = argparse.ArgumentParser(prog="engine.py tracks")
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("split", "rows"):
        p = sub.add_parser(name)
        p.add_argument("take")
        p.add_argument("--stems-dir", required=True, help="the take's .stems folder; tracks go in <it>/<take name>/")
        p.add_argument("--plan", help="the take's .plan.json (tempo); found next to the take if left out")
    a = ap.parse_args()
    t0 = time.time()
    try:
        if a.cmd == "split":
            done = split(a.take, a.stems_dir, a.plan)
        else:
            done = rows(a.take, a.stems_dir)
        done["seconds"] = round(time.time() - t0, 1)
        emit(**done)
        return 0
    except Exception as ex:  # noqa: BLE001 - a crash becomes a plain message
        tb = traceback.format_exc().strip().splitlines()
        print("\n".join(tb), file=sys.stderr, flush=True)
        if isinstance(ex, ModuleNotFoundError):
            msg = f"Part of the engine isn't installed ({ex.name}). Run engine/setup.sh again."
        elif isinstance(ex, FileNotFoundError):
            msg = f"A file it needed isn't there: {ex.filename or ex}"
        elif isinstance(ex, RuntimeError):
            msg = str(ex)
        else:
            last = (str(ex).strip().splitlines() or [type(ex).__name__])[-1][:200]
            msg = f"Splitting the song into tracks hit a problem: {last}"
        emit(event="error", message=msg, detail=tb[-6:])
        return 1


if __name__ == "__main__":
    sys.exit(main())
