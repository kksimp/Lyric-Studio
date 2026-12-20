"""`engine.py harmonize`: AI backing vocals for a range, or on single words."""
import json, os, re, shutil, signal, tempfile, time

import numpy as np

from blend import BLEND_PAD
from common import BIN, Guarded, MODELS, _duration, _ff, _on_term, _to_sr, _wav_read, _wav_write, emit, run_lighter


def _no_names(style):
    import safety
    return safety.clean_caption(style or "")


def _harmonize_window(src, w0, w1, r0, r1, lyrics, plan, style, seed, limit_gb, work, progress):
    """Generate AI backing vocals for region [r0, r1] inside window [w0, w1] of `src` (48 kHz);
    returns (vocals stem for [r0, r1] at 48 kHz, peak bytes) or (None, msg)."""
    import align
    win = os.path.join(work, f"window{int(w0 * 1000)}.wav")
    _ff("-i", src, "-af", f"atrim=start_sample={int(w0 * 48000)}:end_sample={int(w1 * 48000)}", "-c:a", "pcm_s16le", win)
    req = {"synth_model": "acestep-v15-base-Q8_0.gguf", "task_type": "lego", "track": "backing_vocals",
           "caption": ", ".join(x for x in ("backing vocal harmonies, layered backing vocals singing along, same key", _no_names(style)) if x),
           "lyrics": lyrics or "[Instrumental]",
           "repainting_start": round(r0 - w0, 3), "repainting_end": round(r1 - w0, 3),
           "duration": round(w1 - w0, 3), "inference_steps": 50, "guidance_scale": 1.0, "shift": 1.0,
           "seed": seed, "output_format": "wav16"}
    for k in ("bpm", "keyscale", "timesignature", "vocal_language"):   # keep the plan's language too
        if plan.get(k):
            req[k] = plan[k]
    sub = tempfile.mkdtemp(prefix=f"gen{int(w0 * 1000)}-", dir=work)   # fresh per attempt: no cached stems
    req_path = os.path.join(sub, "request.json")
    json.dump(req, open(req_path, "w"), indent=1)
    g = Guarded(limit_gb)

    def on_line(line):
        m = re.search(r"\[DiT\] Step (\d+)/(\d+)", line)
        if m:
            progress(int(m.group(1)) / int(m.group(2)))

    log = open(os.path.join(sub, "engine.log"), "w")
    rc = run_lighter(g, lambda vae: [os.path.join(BIN, "ace-synth"), "--models", MODELS, "--src-audio", win,
                                     "--request", req_path] + vae, on_line, log=log)
    log.close()
    gen = os.path.join(sub, "request0.wav")
    if g.killed_for_memory or rc or not os.path.exists(gen):
        return None, ("The harmonies ran out of memory, even in smaller pieces. Close other apps and try again." if g.killed_for_memory else f"The harmony step failed (exit {rc}).")
    zone = os.path.join(sub, "zone.wav")
    _ff("-i", gen, "-af", f"atrim=start={r0 - w0:.3f}:end={r1 - w0:.3f}", "-c:a", "pcm_s16le", zone)
    stems = align.separate(zone, os.path.join(sub, "stems"))
    v, _ = _wav_read(_to_sr(stems["vocals"], 48000, sub))
    return v, g.peak


def _lyrics_between(timing, a, b):
    if not timing:
        return ""
    seen = []
    for w in timing.get("words", []):
        if w["end"] > a and w["start"] < b and w["line"] not in seen:
            seen.append(w["line"])
    return "\n".join(timing["lines"][l] for l in seen)


def harmonize_cmd(args):
    """AI backing-vocal harmonies for [start, end]: the base model's lego mode generates a
    backing_vocals layer over a window around the range (it returns a re-generated section, not a
    clean stem), Demucs keeps only its vocals, and the result is saved as a stem placed at --start."""
    import align
    t_start = time.time()
    signal.signal(signal.SIGTERM, _on_term)
    work = tempfile.mkdtemp(prefix="harm-", dir=os.path.dirname(args.out) or ".")
    src = _to_sr(args.take, 48000, work)
    if args.words:
        return _harmonize_words(args, src, work, t_start)
    total = _duration(src)
    w0, w1 = max(0.0, args.start - BLEND_PAD), min(total, args.end + BLEND_PAD)
    win = os.path.join(work, "window.wav")
    _ff("-i", src, "-af", f"atrim=start_sample={int(w0 * 48000)}:end_sample={int(w1 * 48000)}", "-c:a", "pcm_s16le", win)
    plan = json.load(open(args.plan)) if args.plan and os.path.exists(args.plan) else {}
    lyrics = open(args.lyrics, encoding="utf-8").read().strip() if args.lyrics and os.path.exists(args.lyrics) else ""
    style = args.style or plan.get("caption", "")
    req = {"synth_model": "acestep-v15-base-Q8_0.gguf", "task_type": "lego", "track": "backing_vocals",
           "caption": ", ".join(x for x in ("backing vocal harmonies, layered backing vocals singing along, same key", _no_names(style)) if x),
           "lyrics": lyrics or "[Instrumental]",
           "repainting_start": round(args.start - w0, 3), "repainting_end": round(args.end - w0, 3),
           "duration": round(w1 - w0, 3), "inference_steps": 50, "guidance_scale": 1.0, "shift": 1.0,
           "seed": args.seed, "output_format": "wav16"}
    for k in ("bpm", "keyscale", "timesignature", "vocal_language"):   # keep the plan's language too
        if plan.get(k):
            req[k] = plan[k]
    req_path = os.path.join(work, "request.json")
    json.dump(req, open(req_path, "w"), indent=1)
    emit(event="progress", stage="harmony", fraction=0.05, overall=0.05, message="Writing harmonies with the AI")
    g = Guarded(args.limit_gb)

    def on_line(line):
        m = re.search(r"\[DiT\] Step (\d+)/(\d+)", line)
        if m:
            f = 0.1 + 0.6 * int(m.group(1)) / int(m.group(2))
            emit(event="progress", stage="harmony", fraction=round(f, 3), overall=round(f, 3),
                 message=f"Writing harmonies (step {m.group(1)} of {m.group(2)})")

    log = open(os.path.join(work, "engine.log"), "w")
    rc = run_lighter(g, lambda vae: [os.path.join(BIN, "ace-synth"), "--models", MODELS, "--src-audio", win,
                                     "--request", req_path] + vae, on_line, log=log,
                     on_retry=lambda: emit(event="retry", stage="harmony",
                                           message="Out of memory: writing the harmonies again in smaller pieces."))
    gen = os.path.join(work, "request0.wav")
    if g.killed_for_memory or rc or not os.path.exists(gen):
        emit(event="error", message="The harmonies ran out of memory, even in smaller pieces. Close other apps and try again." if g.killed_for_memory else f"The harmony step failed (exit {rc}).")
        return 1
    emit(event="progress", stage="harmony", fraction=0.75, overall=0.75, message="Keeping just the voices")
    zone = os.path.join(work, "zone.wav")
    _ff("-i", gen, "-af", f"atrim=start={args.start - w0:.3f}:end={args.end - w0:.3f}", "-c:a", "pcm_s16le", zone)
    stems = align.separate(zone, os.path.join(work, "stems"))
    v, vsr = _wav_read(_to_sr(stems["vocals"], 48000, work))
    k = min(len(v) // 2, int(0.12 * 48000))
    if k:
        v[:k] *= np.linspace(0, 1, k)[:, None]
        v[-k:] *= np.linspace(1, 0, k)[:, None]
    _wav_write(args.out, v, 48000)
    log.close()
    shutil.rmtree(work, ignore_errors=True)
    emit(event="progress", stage="harmony", fraction=1, overall=1, message="Done")
    emit(event="done", wav=args.out, offset=round(args.start, 3), seconds=round(time.time() - t_start, 1),
         peak_gb=round(g.peak / 1024 ** 3, 2))
    return 0


def _harmonize_words(args, src, work, t_start):
    """AI backing vocals on single words (e.g. every "shit"): the model only sings backing vocals
    when it has ~10 s of context, so it sings over a >=10 s stretch around each group of nearby
    words, and only a short slice on each word (plus a little tail) is kept. One full-length stem."""
    words = sorted(tuple(w) for w in json.loads(args.words))  # (start, end[, next word start])
    plan = json.load(open(args.plan)) if args.plan and os.path.exists(args.plan) else {}
    timing = json.load(open(args.timing)) if args.timing and os.path.exists(args.timing) else None
    total = _duration(src)
    groups = []
    for w_ in words:
        s_, e_ = w_[0], w_[1]
        if groups and s_ - groups[-1][0][0] <= 8.0:
            groups[-1].append((s_, e_))
        else:
            groups.append([(s_, e_)])
    out = np.zeros((int(round(total * 48000)), 2), np.float32)
    # word timing marks where a word starts; held words keep sounding: extend each to its sung end
    lead = (timing or {}).get("stems", {}).get("vocals")
    if lead and os.path.exists(lead):
        import vocalfx
        lv, lsr = _wav_read(lead)
        ext = []
        for k, w_ in enumerate(words):
            s_, e_ = w_[0], w_[1]
            nxt = words[k + 1][0] if k + 1 < len(words) else None
            if len(w_) > 2 and w_[2]:
                nxt = min(nxt, w_[2]) if nxt else w_[2]
            ext.append((s_, vocalfx.sung_end(lv, lsr, s_, e_, limit=nxt)))
        words = ext
        groups = []
        for s_, e_ in words:
            if groups and s_ - groups[-1][0][0] <= 8.0:
                groups[-1].append((s_, e_))
            else:
                groups.append([(s_, e_)])
    peak = 0
    for gi, grp in enumerate(groups):
        first, last = grp[0][0], grp[-1][1]
        mid = (first + last) / 2
        r0 = max(0.0, min(first - 1.5, mid - 5.0))
        r1 = min(total, max(last + 1.5, r0 + 10.0))
        r0 = max(0.0, min(r0, r1 - 10.0))
        w0, w1 = max(0.0, r0 - BLEND_PAD), min(total, r1 + BLEND_PAD)

        def prog(f, gi=gi):
            frac = 0.05 + 0.9 * (gi + f) / len(groups)
            emit(event="progress", stage="harmony", fraction=round(frac, 3), overall=round(frac, 3),
                 message=f"Writing backing vocals ({gi + 1} of {len(groups)})")
        prog(0.0)

        def word_level(v):
            lv = []
            for s_, e_ in grp:
                seg = v[max(0, int((s_ - r0) * 48000)):int((e_ + 0.2 - r0) * 48000)]
                lv.append(20 * np.log10(np.sqrt(np.mean(seg ** 2)) + 1e-12) if len(seg) else -240)
            return min(lv)

        # the model sometimes decides not to sing in a spot: try other seeds (max 2 more)
        v = None
        for attempt in range(3):
            got, pk = _harmonize_window(src, w0, w1, r0, r1, _lyrics_between(timing, r0, r1), plan,
                                        args.style or plan.get("caption", ""),   # fall back to the plan's style
                                        args.seed + 101 * attempt, args.limit_gb, work, prog)
            if got is None:
                emit(event="error", message=pk)
                return 1
            peak = max(peak, pk)
            if v is None or word_level(got) > word_level(v):
                v = got
            if word_level(v) > -40:
                break
            emit(event="progress", stage="harmony", fraction=round(0.05 + 0.9 * gi / len(groups), 3),
                 overall=round(0.05 + 0.9 * gi / len(groups), 3), message=f"Trying again for a fuller take ({gi + 1} of {len(groups)})")
        for s_, e_ in grp:  # keep just the word: start a hair early, let it ring a little
            a = max(0, int((s_ - 0.03 - r0) * 48000))
            b = min(len(v), int((e_ + 0.28 - r0) * 48000))
            if b - a < 480:
                continue
            seg = v[a:b].copy()
            fi, fo = min(len(seg) // 3, 960), min(len(seg) // 2, 3840)
            seg[:fi] *= np.linspace(0, 1, fi)[:, None]
            seg[-fo:] *= np.linspace(1, 0, fo)[:, None]
            o = int(round((r0 * 48000))) + a
            out[o:o + len(seg)] += seg[: len(out) - o]
    _wav_write(args.out, out, 48000)
    shutil.rmtree(work, ignore_errors=True)
    emit(event="progress", stage="harmony", fraction=1, overall=1, message="Done")
    emit(event="done", wav=args.out, offset=0.0, seconds=round(time.time() - t_start, 1),
         peak_gb=round(peak / 1024 ** 3, 2), groups=len(groups))
    return 0
