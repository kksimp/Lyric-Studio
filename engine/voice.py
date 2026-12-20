"""Voice copier: sing a take's vocal in your own voice, from recordings of you *talking*.

  voice.py prepare <voice dir>          clips/*.wav (your recordings) -> ref.wav (best ~20 s) + voice.json
  voice.py convert <take> --voice <voice dir> --out-dir D --name N [--shift auto|0|12|-12] [--steps 30]
                                        -> D/N.wav + .mp3 + .words.json + .plan.json (a new take)
           [--preview]                  -> D/N.wav only: ~20 s of the song's busiest singing, for a quick listen
  voice.py train <voice dir> [--steps 600]
                                        -> <voice dir>/model/ft_model.pth: the singing model taught your voice
                                           from all your clean clips (convert then uses it automatically)
  voice.py list <voices folder>

Model: Seed-VC v1, the 44.1 kHz singing model with pitch (f0) conditioning (engine/seed-vc, its own
.venv-vc). GPL-3.0 code and weights: the songs you make are yours to sell; only redistributing
Seed-VC itself carries GPL terms. Zero-shot: it copies the voice from ~20 s of reference audio, so
the best ~10 s of your recordings are picked as the reference; the rest are kept for fine-tuning later.

Memory on 8 GB: the model's attention covers reference + chunk together, so the reference is ~10 s and
the vocal goes in ≤12 s pieces (peak ~6.4 GB); its vocoder runs in short pieces (see vc_run.py).
About 7x real time: a 3-minute song takes ~20 minutes at 30 steps.

The melody and timing come from the take (the AI's vocal), the voice from you. auto-f0-adjust is
never used (it would drag the melody down to talking pitch); --shift is 0 or a whole octave so the
vocal stays in key with the beat.
"""
import argparse, glob, json, os, re, shutil, subprocess, sys, tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from common import Guarded, _ff, _wav_read, emit  # noqa: E402

VC_PY = os.path.join(HERE, ".venv-vc", "bin", "python")
TRAIN_CLIP_SECONDS = 6.0   # every training piece exactly this long: memory grows with length, and on
                           # Apple GPUs same-sized steps reuse the same buffers instead of piling up new ones
SR = 44100
REF_SECONDS = 10.0      # reference + chunk share the model's attention (memory grows with the square)
CHUNK_SECONDS = 12.0


def _read(path, sr=SR):
    tmp = tempfile.mkdtemp()
    out = os.path.join(tmp, "x.wav")
    _ff("-i", path, "-ar", str(sr), "-ac", "1", "-c:a", "pcm_s32le", out)
    x, _ = _wav_read(out)
    shutil.rmtree(tmp, ignore_errors=True)
    return x[:, 0].astype(np.float32)


def _write(path, x, sr=SR):
    import wave
    with wave.open(path, "wb") as w:
        w.setnchannels(1 if x.ndim == 1 else x.shape[1])
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes((np.clip(x, -1, 1) * 32767).round().astype("<i2").tobytes())


def _env_db(x, sr, hop=0.02):
    h = int(hop * sr)
    n = len(x) // h
    return 20 * np.log10(np.sqrt((x[: n * h].reshape(n, h) ** 2).mean(1)) + 1e-9)


def _speech_parts(x, sr):
    """[(a, b)] sample ranges where someone is talking (quiet gaps >= 0.35 s split them)."""
    e = _env_db(x, sr)
    on = e > max(e.max() - 40, np.percentile(e, 30) + 6)
    parts, start, quiet = [], None, 0
    for i, v in enumerate(on):
        if v:
            if start is None:
                start = i
            quiet = 0
        elif start is not None:
            quiet += 1
            if quiet >= 18:
                parts.append((start, i - quiet + 1))
                start, quiet = None, 0
    if start is not None:
        parts.append((start, len(on)))
    h = int(0.02 * sr)
    return [(max(0, a * h - int(0.08 * sr)), min(len(x), b * h + int(0.12 * sr))) for a, b in parts if b - a >= 10]


# ---------------------------------------------------------------- prepare

def clip_quality(x, sr=SR):
    """How a recording sounds, before any level change: peak, clipping, loudness of talking, room noise."""
    peak = float(np.abs(x).max()) if len(x) else 0.0
    clipped = float(np.mean(np.abs(x) >= 0.985)) if len(x) else 0.0
    e = _env_db(x, sr)
    if len(e) == 0:
        return {"peak": peak, "clipped": clipped, "voice_db": -120.0, "noise_db": -120.0, "snr_db": 0.0}
    voice = float(np.percentile(e, 95))
    noise = float(np.percentile(e, 10))
    return {"peak": peak, "clipped": clipped, "voice_db": voice, "noise_db": noise, "snr_db": voice - noise}


def _low_cut(x, sr, hz=70.0):
    """Remove rumble under ~70 Hz (desk bumps, air conditioning): it isn't voice, and the copier would copy it."""
    X = np.fft.rfft(x)
    f = np.fft.rfftfreq(len(x), 1 / sr)
    X *= np.clip((f - hz * 0.6) / (hz * 0.4), 0, 1)     # smooth ramp from 42 to 70 Hz
    return np.fft.irfft(X, len(x)).astype(np.float32)


def prepare(vdir):
    """Pick the reference: the most lively ~10 s of clean talking (loud, varied pitch), cleanly joined.
    Clipped (distorted) and noisy recordings are left out when there is enough clean talking."""
    import vocalfx
    clips = sorted(glob.glob(os.path.join(vdir, "clips", "*.wav")))
    if not clips:
        raise RuntimeError("No recordings yet: record a few lines first.")
    pieces, total, skipped = [], 0.0, {"clipped": 0, "noisy": 0, "quiet": 0}
    for c in clips:
        x = _read(c)
        q = clip_quality(x)
        if q["peak"] < 1e-3:
            skipped["quiet"] += 1
            continue
        bad = "clipped" if q["clipped"] > 0.0005 else "noisy" if q["snr_db"] < 25 else None
        x = x / q["peak"] * 0.7
        for a, b in _speech_parts(x, SR):
            seg = x[a:b]
            if len(seg) < 0.8 * SR:
                continue
            f0, _ = vocalfx.track_f0(seg, SR)
            v = f0[f0 > 0]
            if len(v) < 20:
                continue
            semis = 12 * np.log2(v / np.median(v))
            loud = float(np.median(_env_db(seg, SR)))
            pieces.append({"clip": c, "a": a, "b": b, "len": (b - a) / SR, "spread": float(np.std(semis)),
                           "loud": loud, "median_hz": float(np.median(v)), "audio": seg, "bad": bad,
                           "snr": q["snr_db"], "voiced": len(v) / max(1, len(f0))})
            total += (b - a) / SR
    if not pieces:
        raise RuntimeError("Couldn't hear clear talking in the recordings. Try again closer to the mic.")
    clean = [p for p in pieces if not p["bad"]]
    if sum(p["len"] for p in clean) >= REF_SECONDS:
        for p in pieces:
            if p["bad"]:
                skipped[p["bad"]] += 1
        pieces = clean
    # lively = varied pitch and strong level, and clean (ranked within this voice)
    sp = np.array([p["spread"] for p in pieces])
    ld = np.array([p["loud"] for p in pieces])
    sn = np.array([p["snr"] for p in pieces])
    z = lambda a: (a - a.mean()) / (a.std() + 1e-9)
    vo = np.array([p["voiced"] for p in pieces])
    # held vowels (mostly voiced) carry the tone of sung notes, so they count too
    score = z(sp) + z(ld) + 0.5 * z(sn) + 0.5 * z(vo)
    order = np.argsort(-score)
    ref, length = [], 0.0
    gap = np.zeros(int(0.25 * SR), np.float32)
    for i in order:
        if length >= REF_SECONDS:
            break
        ref += [pieces[i]["audio"], gap]
        length += pieces[i]["len"] + 0.25
    ref = np.concatenate(ref)[: int(REF_SECONDS * SR)]
    ref = _low_cut(ref, SR)
    ref = ref / (np.abs(ref).max() + 1e-9) * 0.8
    _write(os.path.join(vdir, "ref.wav"), ref)
    notes = []
    if skipped["clipped"]:
        notes.append(f"Left out {skipped['clipped']} distorted part(s) (too loud for the mic).")
    if skipped["noisy"]:
        notes.append(f"Left out {skipped['noisy']} part(s) with background noise.")
    if total < 60:
        notes.append("Record a minute or more for a closer copy.")
    info = {"file": os.path.join(vdir, "ref.wav"), "name": os.path.basename(vdir.rstrip("/")), "clips": len(clips), "talking_seconds": round(total, 1),
            "ref_seconds": round(len(ref) / SR, 1), "speaking_hz": round(float(np.median([p["median_hz"] for p in pieces])), 1),
            "notes": notes}
    p = os.path.join(vdir, "voice.json")
    try:
        if "trained" in (old := json.load(open(p))):    # a trained model stays trained
            info["trained"] = old["trained"]
    except (OSError, ValueError):
        pass
    json.dump(info, open(p, "w"), indent=2)
    return info


def pick_shift(vocal_hz, speaking_hz):
    """Octave to move the take's melody so it sits where this voice can sound like itself.
    Sung notes are naturally well above talking pitch, so only a big gap (a high singer copied by a low
    talker, or the reverse) moves a whole octave; the vocal stays in key with the beat either way."""
    if not vocal_hz or not speaking_hz:
        return 0
    r = vocal_hz / speaking_hz
    return -12 if r > 3.0 else 12 if r < 0.8 else 0


def _busiest(pieces, v, sr, most=24.0):
    """The run of neighbouring pieces (at most `most` s) with the most singing in it: the preview."""
    e = _env_db(v, sr)
    floor = e.max() - 30
    hop = int(0.02 * sr)
    sung = [int((e[a // hop: b // hop] > floor).sum()) for a, b in pieces]
    best, best_k = (0, 0), -1
    for i in range(len(pieces)):
        tot, j = 0, i
        while j < len(pieces) and (pieces[j][1] - pieces[i][0]) / sr <= most:
            tot += sung[j]
            j += 1
        j = max(j, i + 1)
        if tot > best_k:
            best, best_k = (i, j), tot
    return best


# ---------------------------------------------------------------- convert

def _chunks(v, sr, target=CHUNK_SECONDS):
    """Split a vocal stem at its quietest moments into pieces of at most ~`target` s."""
    e = _env_db(v, sr)
    hop = int(0.02 * sr)
    n = len(v)
    cuts, pos = [0], 0
    while n - pos > target * sr:
        lo, hi = pos + int(target * 0.6 * sr), pos + int(target * sr)
        a, b = lo // hop, min(len(e), hi // hop)
        k = a + int(np.argmin(e[a:b])) if b > a else hi // hop
        pos = k * hop
        cuts.append(pos)
    cuts.append(n)
    return list(zip(cuts[:-1], cuts[1:]))


def _similarity(ref, work):
    """similarity(raw, polished) -> how much each sounds like ref (CAMPPlus speaker model, vc_sim.py),
    or None when the voice copier's Python isn't there."""
    if not os.path.exists(VC_PY):
        return None

    def sim(raw, y):
        live = np.where(np.abs(raw) > 1e-4)[0]
        a, b = (live[0], live[-1] + 1) if len(live) else (0, len(raw))
        pa, pb = os.path.join(work, "sim-raw.wav"), os.path.join(work, "sim-new.wav")
        _write(pa, raw[a:b])
        _write(pb, y[a:b])
        r = subprocess.run([VC_PY, os.path.join(HERE, "vc_sim.py"), ref, pa, pb], capture_output=True, text=True, timeout=600)
        line = [l for l in r.stdout.splitlines() if l.startswith("{")][-1]
        s = json.loads(line)["sims"]
        return s[0], s[1]
    return sim


def convert(take, vdir, out_dir, name, shift=0, steps=30, limit_gb=7.5, preview=False, model="trained", polish=True):
    import align
    if not os.path.exists(VC_PY):
        raise RuntimeError("The voice copier isn't installed (engine/.venv-vc). See README.md.")
    ref = os.path.join(vdir, "ref.wav")
    if not os.path.exists(ref):
        prepare(vdir)
    base = re.sub(r"\.(wav|mp3)$", "", take)
    src = base + ".wav" if os.path.exists(base + ".wav") else take
    emit(event="progress", stage="voice", overall=0.03, message="Finding the vocal")
    stems = align.separate(src, os.path.join(os.path.dirname(src), ".stems"))
    os.makedirs(out_dir, exist_ok=True)
    work = tempfile.mkdtemp(prefix="voice-", dir=out_dir)
    try:
        v = _read(stems["vocals"])
        pieces = _chunks(v, SR)
        if shift == "auto":
            import vocalfx
            f0, _ = vocalfx.track_f0(v, SR)
            sung = f0[f0 > 0]
            try:
                speak = json.load(open(os.path.join(vdir, "voice.json"))).get("speaking_hz")
            except (OSError, ValueError):
                speak = None
            shift = pick_shift(float(np.median(sung)) if len(sung) > 50 else None, speak)
        shift = int(shift)
        span = (0, len(pieces))
        if preview:
            span = _busiest(pieces, v, SR)
        if polish:   # converting the AI singer's reverb is what sounds metallic: take it off first
            import vocalpolish
            emit(event="progress", stage="voice", overall=0.05, message="Taking the reverb off the AI vocal")
            # only the part being sung (the model takes ~1.5x real time on the CPU), with a little room each side
            a0 = max(0, pieces[span[0]][0] - 2 * SR)
            b0 = min(len(v), pieces[span[1] - 1][1] + SR)
            dry = vocalpolish.neural_dereverb(v[a0:b0], SR)          # the dereverb model, if installed
            v = v.copy()
            v[a0:b0] = dry if dry is not None else vocalpolish.dereverb(v[a0:b0], SR)
        ck, cf = trained_model(vdir) if model == "trained" else (None, None)
        jobs = {"ref": ref, "steps": steps, "shift": shift, "chunks": [], "checkpoint": ck, "config": cf}
        keep = []
        e_all = _env_db(v, SR)
        floor = e_all.max() - 45
        for k, (a, b) in enumerate(pieces):
            seg = v[a:b]
            if not span[0] <= k < span[1] or _env_db(seg, SR).max() < floor:   # nothing sung (or not in the preview)
                keep.append(None)
                continue
            p = os.path.join(work, f"in{k:03d}.wav")
            # every piece exactly CHUNK_SECONDS long (silence-padded): same-sized GPU buffers each time,
            # so the memory cache reuses them instead of growing past the guard
            _write(p, np.concatenate([seg, np.zeros(max(0, int(CHUNK_SECONDS * SR) - len(seg)), np.float32)]))
            od = os.path.join(work, f"out{k:03d}")
            jobs["chunks"].append([p, od])
            keep.append(od)
        jp = os.path.join(work, "jobs.json")
        json.dump(jobs, open(jp, "w"))
        g = Guarded(limit_gb)
        n = max(1, len(jobs["chunks"]))

        def on_line(line):
            if line.startswith("{"):
                try:
                    d = json.loads(line)
                except ValueError:
                    return
                if d.get("event") == "chunk":
                    emit(event="progress", stage="voice", overall=round(0.1 + 0.8 * d["done"] / n, 3),
                         message=f"Singing it in your voice ({d['done']} of {n})")
        emit(event="progress", stage="voice", overall=0.08, message="Loading the voice model")
        env = dict(os.environ, PYTORCH_ENABLE_MPS_FALLBACK="1")
        log = open(os.path.join(work, "vc.log"), "w")
        # AIL_LLM set: the same jobs through ail-llm (vc_ail.py: same chunk lines and output files)
        worker = "vc_ail.py" if os.environ.get("AIL_LLM") else "vc_run.py"
        rc = g.run([VC_PY, os.path.join(HERE, worker), jp], on_line, env=env, log=log)
        log.close()
        if g.killed_for_memory:
            raise RuntimeError("Stopped: the voice model went over the memory limit.")
        if rc:
            tail = open(os.path.join(work, "vc.log")).read().strip().splitlines()[-3:]
            raise RuntimeError("The voice model failed: " + " ".join(tail))
        # put the converted pieces back where they were, matched to the original's level
        emit(event="progress", stage="voice", overall=0.92, message="Putting it back in the song")
        out = np.zeros_like(v)
        fade = int(0.01 * SR)
        for (a, b), od in zip(pieces, keep):
            if od is None:
                continue
            f = (glob.glob(os.path.join(od, "*.wav")) or [None])[0]
            if not f:
                continue
            y = _read(f)[: b - a]
            if len(y) < b - a:
                y = np.concatenate([y, np.zeros(b - a - len(y), np.float32)])
            ro, rn = np.sqrt(np.mean(v[a:b] ** 2)) + 1e-9, np.sqrt(np.mean(y ** 2)) + 1e-9
            y *= ro / rn
            y[:fade] *= np.linspace(0, 1, fade)
            y[-fade:] *= np.linspace(1, 0, fade)
            out[a:b] += y
        notes, n_breaths = [], 0
        if polish:
            emit(event="progress", stage="voice", overall=0.94, message="Making it sound human (breaths, dynamics, polish)")
            out = vocalpolish.follow_dynamics(out, v, SR)
            out = vocalpolish.protect(out, v, SR)
            out, n_breaths = vocalpolish.add_breaths(out, v, SR, vocalpolish.breath_bank(vdir, SR, _read))
            out, _, notes = vocalpolish.watchdog(out, SR, similarity=_similarity(ref, work))
        conv = os.path.join(work, "voice.wav")
        _write(conv, out)
        # the take with its vocal swapped: mix - AI vocal + your voice (beat untouched)
        mix48 = os.path.join(work, "mix48.wav")
        _ff("-i", src, "-ar", "48000", "-ac", "2", "-c:a", "pcm_s16le", mix48)
        voc48 = os.path.join(work, "voc48.wav")
        _ff("-i", stems["vocals"], "-ar", "48000", "-ac", "2", "-c:a", "pcm_s16le", voc48)
        new48 = os.path.join(work, "new48.wav")
        _ff("-i", conv, "-ar", "48000", "-ac", "2", "-c:a", "pcm_s16le", new48)
        m, _ = _wav_read(mix48)
        ov, _ = _wav_read(voc48)
        nv, _ = _wav_read(new48)
        if polish:   # a little clean room back on the dry vocal, so it sits in the beat
            import vocalfx
            nv = nv + vocalfx.reverb(nv, 48000, size=0.2)[: len(nv)] * 10 ** (-18 / 20)
        L = len(m)
        pad = lambda z: np.vstack([z, np.zeros((max(0, L - len(z)), 2), np.float32)])[:L]
        res = m - pad(ov) + pad(nv)
        import limiter
        res = limiter.limit(res, 48000)
        os.makedirs(out_dir, exist_ok=True)
        from common import _wav_write
        if preview:
            a48 = int(pieces[span[0]][0] * 48000 / SR)
            b48 = min(len(res), int(pieces[span[1] - 1][1] * 48000 / SR))
            clip = res[a48:b48].copy()
            f = min(len(clip) // 4, int(0.3 * 48000))
            if f:
                clip[:f] *= np.linspace(0, 1, f)[:, None]
                clip[-f:] *= np.linspace(1, 0, f)[:, None]
            wav = os.path.join(out_dir, name + ".wav")
            _wav_write(wav, clip, 48000)
            return {"wav": wav, "preview": True, "shift": shift, "trained": bool(ck), "watchdog": notes, "breaths": n_breaths, "start": round(pieces[span[0]][0] / SR, 1),
                    "peak_gb": round(g.peak / 1024 ** 3, 2), "chunks": n}
        wav = os.path.join(out_dir, name + ".wav")
        _wav_write(wav, res, 48000)
        mp3 = os.path.join(out_dir, name + ".mp3")
        _ff("-i", wav, "-c:a", "libmp3lame", "-b:a", "320k", mp3)
        # same words at the same times; the new take needs its own vocal split
        if os.path.exists(base + ".words.json"):
            t = json.load(open(base + ".words.json"))
            t["take"] = wav
            t.pop("stems", None)
            json.dump(t, open(os.path.join(out_dir, name + ".words.json"), "w"))
        if os.path.exists(base + ".plan.json"):
            shutil.copyfile(base + ".plan.json", os.path.join(out_dir, name + ".plan.json"))
        shutil.copyfile(conv, os.path.join(out_dir, name + ".voice.wav"))   # your-voice vocal alone
        return {"wav": wav, "mp3": mp3, "shift": shift, "trained": bool(ck), "watchdog": notes, "breaths": n_breaths, "peak_gb": round(g.peak / 1024 ** 3, 2), "chunks": n}
    finally:
        shutil.rmtree(work, ignore_errors=True)


# ---------------------------------------------------------------- train

def training_set(vdir, out):
    """Clean training clips from a voice's recordings: distorted/noisy ones left out (when enough clean
    talking remains), rumble cut, S sounds tamed, silences trimmed, all cut into equal TRAIN_CLIP_SECONDS pieces."""
    import vocalpolish
    clips = sorted(glob.glob(os.path.join(vdir, "clips", "*.wav")))
    if not clips:
        raise RuntimeError("No recordings yet: record a few lines first.")
    good, bad = [], []
    for c in clips:
        x = _read(c)
        q = clip_quality(x)
        if q["peak"] < 1e-3:
            continue
        (bad if q["clipped"] > 0.0005 or q["snr_db"] < 25 else good).append(x)
    use = good if sum(len(x) for x in good) / SR >= 60 else good + bad
    os.makedirs(out, exist_ok=True)
    # the talking from every clip (silences trimmed, rumble cut, levelled), joined with short breaths,
    # then cut into equal pieces; the last piece ends at the end so nothing is padded with silence
    gap = np.zeros(int(0.2 * SR), np.float32)
    stream = []
    for x in use:
        for a, b in _speech_parts(x, SR):
            seg = _low_cut(x[a:b], SR)
            seg = vocalpolish.deess_eq(seg, SR, deess=1.0, harsh=0.0)   # so the model doesn't learn harsh S sounds
            stream += [seg / (np.abs(seg).max() + 1e-9) * 0.8, gap]
    x = np.concatenate(stream) if stream else np.zeros(0, np.float32)
    L = int(TRAIN_CLIP_SECONDS * SR)
    starts = list(range(0, len(x) - L + 1, L))
    if len(x) >= L and len(x) - (starts[-1] + L) >= 1.5 * SR:
        starts.append(len(x) - L)
    n, total = 0, 0.0
    for a in starts:
        n += 1
        _write(os.path.join(out, f"{n:04d}.wav"), x[a:a + L])
        total += TRAIN_CLIP_SECONDS
    if total < 20:
        raise RuntimeError("Record at least a minute of clear talking before training.")
    return {"pieces": n, "seconds": round(total, 1), "left_out": len(bad) if use is good else 0}


def train(vdir, steps=200, limit_gb=7.5):
    if not os.path.exists(VC_PY):
        raise RuntimeError("The voice copier isn't installed (engine/.venv-vc). See README.md.")
    vdir = os.path.abspath(vdir)
    if not os.path.exists(os.path.join(vdir, "ref.wav")):
        prepare(vdir)
    data = os.path.join(vdir, "train-data")
    shutil.rmtree(data, ignore_errors=True)
    emit(event="progress", stage="train", overall=0.02, message="Getting your recordings ready")
    ds = training_set(vdir, data)
    model = os.path.join(vdir, "model")
    new = os.path.join(vdir, "model-new")                  # the old model stays until the new one is done
    shutil.rmtree(new, ignore_errors=True)
    job = os.path.join(vdir, "train-job.json")
    json.dump({"data": data, "out": new, "steps": int(steps)}, open(job, "w"))
    g = Guarded(limit_gb)
    step_re = re.compile(r"step (\d+), loss")
    import time
    t0 = [None]

    def on_line(line):
        m = step_re.search(line)
        if not m:
            return
        s = int(m.group(1))
        if t0[0] is None:
            t0[0] = (time.time(), s)
        left = ""
        t, s0 = t0[0]
        if s > s0:
            mins = (time.time() - t) / (s - s0) * (steps - s) / 60
            left = f", about {max(1, round(mins))} min left"
        emit(event="progress", stage="train", overall=round(0.1 + 0.85 * s / steps, 3),
             message=f"Learning your voice (step {s} of {steps}{left})")
    emit(event="progress", stage="train", overall=0.05, message="Loading the voice model (first time downloads ~150 MB)")
    env = dict(os.environ, PYTORCH_ENABLE_MPS_FALLBACK="1")
    logp = os.path.join(vdir, "train.log")
    log = open(logp, "w")
    try:
        rc = g.run([VC_PY, os.path.join(HERE, "vc_train.py"), job], on_line, env=env, log=log)
    finally:
        log.close()
        shutil.rmtree(data, ignore_errors=True)
        if os.path.exists(job):
            os.remove(job)
    if g.killed_for_memory:
        shutil.rmtree(new, ignore_errors=True)
        raise RuntimeError("Stopped: training went over the memory limit. Close other apps and try again.")
    if rc or not os.path.exists(os.path.join(new, "ft_model.pth")):
        shutil.rmtree(new, ignore_errors=True)
        tail = open(logp).read().strip().splitlines()[-3:]
        raise RuntimeError("Training failed: " + " ".join(tail))
    shutil.rmtree(model, ignore_errors=True)
    os.rename(new, model)
    info_p = os.path.join(vdir, "voice.json")
    info = json.load(open(info_p)) if os.path.exists(info_p) else {}
    info["trained"] = {"steps": int(steps), "seconds": ds["seconds"], "pieces": ds["pieces"],
                       "when": time.strftime("%Y-%m-%d %H:%M")}
    json.dump(info, open(info_p, "w"), indent=2)
    size = os.path.getsize(os.path.join(model, "ft_model.pth"))
    return {"file": os.path.join(model, "ft_model.pth"), "trained": info["trained"],
            "model_mb": round(size / 1024 ** 2), "peak_gb": round(g.peak / 1024 ** 3, 2)}


def trained_model(vdir):
    """(checkpoint, config) of this voice's trained model, or (None, None)."""
    ck, cf = os.path.join(vdir, "model", "ft_model.pth"), os.path.join(vdir, "model", "config.yml")
    return (ck, cf) if os.path.exists(ck) and os.path.exists(cf) else (None, None)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("prepare")
    p.add_argument("voice")
    c = sub.add_parser("convert")
    c.add_argument("take")
    c.add_argument("--voice", required=True)
    c.add_argument("--out-dir", required=True)
    c.add_argument("--name", required=True)
    c.add_argument("--shift", choices=("auto", "-12", "0", "12"), default="auto")
    c.add_argument("--preview", action="store_true")
    c.add_argument("--model", choices=("trained", "base"), default="trained")   # base: the untrained copier
    c.add_argument("--no-polish", action="store_true")   # skip dereverb, breaths, dynamics, polish (to compare)
    t = sub.add_parser("train")
    t.add_argument("voice")
    t.add_argument("--steps", type=int, default=200)   # ~6 s a step on an M2 8 GB
    t.add_argument("--limit-gb", type=float, default=7.5)
    c.add_argument("--steps", type=int, default=30)
    c.add_argument("--limit-gb", type=float, default=7.5)   # measured peak 6.3 GB
    ls = sub.add_parser("list")
    ls.add_argument("folder")
    a = ap.parse_args()
    try:
        if a.cmd == "prepare":
            emit(event="done", **prepare(a.voice))
        elif a.cmd == "convert":
            emit(event="done", **convert(a.take, a.voice, a.out_dir, a.name, a.shift, a.steps, a.limit_gb, a.preview, a.model, not a.no_polish))
        elif a.cmd == "train":
            emit(event="done", **train(a.voice, a.steps, a.limit_gb))
        elif a.cmd == "list":
            out = []
            for d in sorted(glob.glob(os.path.join(a.folder, "*", ""))):
                info = os.path.join(d, "voice.json")
                n = len(glob.glob(os.path.join(d, "clips", "*.wav")))
                out.append(dict(json.load(open(info)) if os.path.exists(info) else {}, path=d.rstrip("/"), recordings=n))
            emit(event="done", voices=out)
    except Exception as ex:  # noqa: BLE001
        emit(event="error", message=str(ex))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
