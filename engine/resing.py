"""`engine.py resing`: sing one lyric line again without touching the rest of the song.

  engine.py resing <take> --line N --timing T.words.json --out DIR --name NAME
                   [--tries 3] [--plan P.plan.json] [--style TEXT] [--seed N]

How it keeps the song intact:
  1. Only the line's own stretch is re-made (it starts and ends in the pauses either side of the
     line), with ~10 s of the song around it as context and the real lyrics of that stretch given
     to the model. Same model as the Final render.
  2. Only the new VOICE is kept. The model's new beat is thrown away: the result is
     original mix - old vocal + new vocal, so the beat under the line is the original audio.
  3. The swap fades in and out inside the pauses, and the new vocal is matched in loudness.
  4. Up to --tries versions are made; each is checked by ear (Whisper) against the line's words
     and the best one is used. It stops early when a try is right.
  5. It never makes the line worse: if no try is heard better than the line as it is, nothing is
     written and the done line says kept_original (use --force to take the best try anyway).

Writes a new take (DIR/NAME.wav + .mp3 + .plan.json); the take you started from is untouched.
Prints progress lines, then {"event": "done", "wav", "mp3", "line", "region": [a, b],
"regions": [[a, b]], "score", "words_right", "words", "tries", "heard"}.
"""
import difflib, json, os, re, shutil, signal, tempfile, time

import numpy as np

from common import (BIN, MODELS, MODES, Guarded, _duration, _ff, _on_term, _to_sr, _wav_read, _wav_write,
                    emit, run_lighter)

CONTEXT = 10.0      # seconds of song the model hears on each side of the line
EDGE = 0.35         # how far into a pause the swap may reach
FADE = 0.06         # fade in/out of the swap (inside the region)
ZONE_PAD = 2.0      # extra audio either side of the line given to the vocal splitter
SR = 48000


def _norm(w):
    return re.sub(r"[^a-z0-9]", "", w.lower().replace("’", "'").replace("'", ""))


def line_words(timing, line):
    """The sung words of a lyric line (no ad-libs, no words the AI added)."""
    return [w for w in timing.get("words", []) if w.get("line") == line and not (w.get("adlib") or w.get("extra"))]


def line_region(timing, line, total=None):
    """(start, end) of the stretch to replace for `line`: the line's words plus up to EDGE seconds
    of the pause on each side, never more than half the pause (the neighbour keeps its half)."""
    ws = line_words(timing, line)
    if not ws:
        raise ValueError("I couldn't find that line in this take's word timing.")
    s, e = min(w["start"] for w in ws), max(w["end"] for w in ws)
    others = [w for w in timing["words"] if w.get("line") != line and not w.get("skipped")]
    prev_end = max([w["end"] for w in others if w["start"] < s] + [0.0])
    next_start = min([w["start"] for w in others if w["start"] >= e - 1e-6] + [total if total else e + 2 * EDGE])
    prev_end = min(prev_end, s)             # an ad-lib sung over the line start doesn't push the edge inside the line
    r0 = s - min(EDGE, max(0.02, (s - prev_end) / 2))
    r1 = e + min(EDGE + 0.1, max(0.02, (next_start - e) / 2))
    r0 = max(0.0, r0)
    if total:
        r1 = min(total, r1)
    return round(r0, 3), round(r1, 3)


def window_lyrics(timing, a, b):
    """The lyric lines sung between a and b, in order, one per line (what the model is told)."""
    seen = []
    for w in sorted(timing.get("words", []), key=lambda w: w["start"]):
        if w.get("adlib") or w.get("extra"):
            continue
        if w["end"] > a and w["start"] < b and w["line"] not in seen:
            seen.append(w["line"])
    lines = timing.get("lines", [])
    return "\n".join(lines[l] for l in seen if 0 <= l < len(lines))


def ref_words(text):
    """The words of a lyric line that should be heard: no [tags], no (ad-libs)."""
    text = re.sub(r"\[[^\]]*\]|\([^)]*\)", " ", text)
    return [w for w in (_norm(x) for x in text.split()) if w]


def score_line(ref, heard):
    """(score 0-1, words right): how much of the line was heard, in order. Spelling isn't singing:
    "egg nog" heard as "eggnog" counts as both words, and the score also looks at the line letter by
    letter, so "Scene" heard as "Seen" costs little. Extra words the AI added cost a little."""
    ref, heard = [_norm(w) for w in ref if _norm(w)], [_norm(w) for w in heard if _norm(w)]
    if not ref:
        return 0.0, 0
    # split a heard word that is two lyric words run together, and the other way round
    lyric_pairs = {ref[i] + ref[i + 1]: (ref[i], ref[i + 1]) for i in range(len(ref) - 1)}
    h2 = []
    for h in heard:
        h2 += list(lyric_pairs[h]) if h in lyric_pairs and h not in ref else [h]
    heard, k, h3 = h2, 0, []
    while k < len(heard):
        if k + 1 < len(heard) and heard[k] + heard[k + 1] in ref and heard[k] not in ref:
            h3.append(heard[k] + heard[k + 1])
            k += 2
        else:
            h3.append(heard[k])
            k += 1
    heard = h3
    sm = difflib.SequenceMatcher(a=ref, b=heard, autojunk=False)
    blocks = sm.get_matching_blocks()
    right = sum(b.size for b in blocks)
    used_a = {b.a + k for b in blocks for k in range(b.size)}
    used_b = {b.b + k for b in blocks for k in range(b.size)}
    spare = [h for j, h in enumerate(heard) if j not in used_b]
    for i, r in enumerate(ref):                       # near misses ("chillin" / "chilling") count as right
        if i in used_a:
            continue
        for h in spare:
            if r + "g" == h or h + "g" == r or (len(r) > 3 and difflib.SequenceMatcher(a=r, b=h).ratio() >= 0.85):
                right += 1
                spare.remove(h)
                break
    extra = max(0, len(heard) - len(ref))
    by_word = max(0.0, right / len(ref) - 0.25 * extra / len(ref))
    by_letter = difflib.SequenceMatcher(a="".join(ref), b="".join(heard), autojunk=False).ratio()
    return round(0.5 * by_word + 0.5 * by_letter, 3), right


def swap_vocal(mix, old_v, new_v, a, b, sr, fade=FADE, match=True):
    """mix - old vocal + new vocal between samples a and b, faded in and out inside [a, b].
    Everything outside [a, b] is returned bit-identical. Returns (new mix, gain applied to the new vocal)."""
    out = mix.copy()
    n = b - a
    if n <= 0:
        return out, 1.0
    o, v = old_v[a:b], new_v[a:b]
    gain = 1.0
    if match:
        ro, rv = float(np.sqrt((o ** 2).mean())), float(np.sqrt((v ** 2).mean()))
        if ro > 0.003 and rv > 0.003:                     # both really singing: match loudness, gently
            gain = float(np.clip(ro / rv, 0.5, 2.0))
    k = min(int(fade * sr), n // 2)
    env = np.ones(n, np.float32)
    if k > 0:
        ramp = 0.5 - 0.5 * np.cos(np.linspace(0, np.pi, k, dtype=np.float32))
        env[:k], env[-k:] = ramp, ramp[::-1]
    out[a:b] = mix[a:b] + env[:, None] * (gain * v - o)
    peak = float(np.abs(out[a:b]).max())
    if peak > 0.98:                                       # never clip: turn just the new vocal's share down
        over = (peak - 0.98) / max(1e-6, float(np.abs(env[:, None] * gain * v).max()))
        out[a:b] = mix[a:b] + env[:, None] * (gain * (1 - min(0.9, over)) * v - o)
        np.clip(out[a:b], -1, 1, out=out[a:b])
    return out, gain


def write_keeping_rest(src_wav, out_wav, new, a, b):
    """Write `out_wav` as a copy of the 16-bit `src_wav` in which only samples a..b come from the
    float array `new`: every sample outside the line is the very same number as before."""
    import wave
    with wave.open(src_wav) as w:
        ch, sr, n = w.getnchannels(), w.getframerate(), w.getnframes()
        pcm = np.frombuffer(w.readframes(n), dtype="<i2").reshape(-1, ch).copy()
    a, b = max(0, a), min(len(pcm), b, len(new))
    pcm[a:b] = (np.clip(new[a:b, :ch], -1, 1) * 32767).round().astype("<i2")
    with wave.open(out_wav, "wb") as w:
        w.setnchannels(ch)
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes(pcm.tobytes())


def _separate_vocal(clip, work, tag):
    """The vocal of a short clip, at SR (Demucs)."""
    import align
    stems = align.separate(clip, os.path.join(work, "stems-" + tag))
    v, _ = _wav_read(_to_sr(stems["vocals"], SR, work))
    return v


def _hear(vocal, sr, work, tag):
    """What Whisper hears in a vocal clip: list of words."""
    import align
    p = os.path.join(work, f"hear-{tag}.wav")
    _wav_write(p, vocal, sr)
    return [h[3] if len(h) > 3 else h[0] for h in align._whisper_words(p)]


def resing_cmd(args):
    t_start = time.time()
    signal.signal(signal.SIGTERM, _on_term)
    timing = json.load(open(args.timing))
    os.makedirs(args.out, exist_ok=True)
    work = tempfile.mkdtemp(prefix="resing-", dir=args.out)

    def progress(f, m):
        emit(event="progress", stage="resing", fraction=round(f, 3), overall=round(f, 3), message=m)

    try:
        progress(0.02, "Finding the line")
        src = os.path.join(work, "source.wav")
        _ff("-i", args.take, "-ar", str(SR), "-ac", "2", "-c:a", "pcm_s16le", src)
        mix, _ = _wav_read(src)
        total = len(mix) / SR
        try:
            r0, r1 = line_region(timing, args.line, total)
        except ValueError as ex:
            emit(event="error", kind="input", message=str(ex))
            return 1
        lines = timing.get("lines", [])
        ref = ref_words(lines[args.line]) if 0 <= args.line < len(lines) else [_norm(w["word"]) for w in line_words(timing, args.line)]
        w0, w1 = max(0.0, r0 - CONTEXT), min(total, r1 + CONTEXT)
        W0, W1 = int(round(w0 * SR)), int(round(w1 * SR))
        R0, R1 = int(round(r0 * SR)), int(round(r1 * SR))
        z0, z1 = max(W0, R0 - int(ZONE_PAD * SR)), min(W1, R1 + int(ZONE_PAD * SR))
        win = os.path.join(work, "window.wav")
        _wav_write(win, mix[W0:W1], SR)

        plan = json.load(open(args.plan)) if args.plan and os.path.exists(args.plan) else {}
        import safety
        caption, _ = safety.clean(args.style or plan.get("caption", "") or "same song, same style and mix")
        mode = MODES["final"]
        base_req = {"synth_model": mode["synth"], "task_type": "repaint",
                    "caption": caption or "same song, same style and mix",
                    "lyrics": window_lyrics(timing, w0, w1) or (lines[args.line] if 0 <= args.line < len(lines) else ""),
                    "repainting_start": round(r0 - w0, 3), "repainting_end": round(r1 - w0, 3),
                    "duration": round(w1 - w0, 3), "inference_steps": mode["steps"],
                    "guidance_scale": mode["guidance"], "shift": mode["shift"], "output_format": "wav16"}
        for k in ("bpm", "keyscale", "timesignature", "vocal_language"):
            if plan.get(k):
                base_req[k] = plan[k]

        # the old vocal of the stretch, split the same way the new one will be (so they subtract cleanly)
        progress(0.06, "Listening to the line as it is now")
        zone_old = os.path.join(work, "zone-old.wav")
        _wav_write(zone_old, mix[z0:z1], SR)
        old_zone_v = _separate_vocal(zone_old, work, "old")
        old_v = np.zeros_like(mix)
        n = min(len(old_zone_v), z1 - z0)                 # the splitter can hand back a sample more or less
        old_v[z0:z0 + n] = old_zone_v[:n]

        try:
            was_heard = _hear(old_v[R0:R1], SR, work, "old")
        except Exception:  # noqa: BLE001
            was_heard = []
        was_score, was_right = score_line(ref, was_heard)
        tries = max(1, args.tries)
        seed = args.seed if args.seed is not None and args.seed >= 0 else int(time.time()) % 100000
        best, results, peak = None, [], 0
        log = open(os.path.join(work, "engine.log"), "w")
        for k in range(tries):
            f0, span = 0.1 + 0.8 * k / tries, 0.8 / tries
            label = f"try {k + 1} of {tries}" if tries > 1 else "one try"
            progress(f0, f"Singing the line again ({label})")
            sub = tempfile.mkdtemp(prefix=f"try{k}-", dir=work)
            req_path = os.path.join(sub, "request.json")
            json.dump(dict(base_req, seed=seed + k), open(req_path, "w"), indent=1)
            g = Guarded(args.limit_gb)

            def on_line(line, f0=f0, span=span, label=label):
                m = re.search(r"\[DiT\] Step (\d+)/(\d+)", line)
                if m:
                    progress(f0 + span * 0.6 * int(m.group(1)) / int(m.group(2)), f"Singing the line again ({label})")

            rc = run_lighter(g, lambda vae: [os.path.join(BIN, "ace-synth"), "--models", MODELS, "--src-audio", win,
                                             "--ref-audio", win, "--request", req_path] + vae, on_line, log=log,
                             on_retry=lambda: emit(event="retry", stage="resing",
                                                   message="Out of memory: singing it again in smaller pieces."))
            peak = max(peak, g.peak)
            gen_path = os.path.join(sub, "request0.wav")
            if g.killed_for_memory:
                emit(event="error", kind="memory",
                     message="Singing the line again ran out of memory, even in smaller pieces. Close other apps and try again.")
                return 1
            if rc or not os.path.exists(gen_path):
                emit(event="error", kind="crash", message=f"The AI stopped before the line was sung (exit {rc}).")
                return 1
            gen, _ = _wav_read(_to_sr(gen_path, SR, sub))
            if len(gen) < W1 - W0:                                   # whole 40 ms frames: pad to the window
                gen = np.concatenate([gen, np.zeros((W1 - W0 - len(gen), 2), np.float32)])
            progress(f0 + span * 0.7, "Keeping just the new voice")
            zone_new = os.path.join(sub, "zone-new.wav")
            _wav_write(zone_new, gen[z0 - W0:z1 - W0], SR)
            nz = _separate_vocal(zone_new, sub, "new")
            new_v = np.zeros_like(mix)
            n = min(len(nz), z1 - z0)
            new_v[z0:z0 + n] = nz[:n]
            progress(f0 + span * 0.85, "Checking the words")
            try:
                heard = _hear(new_v[R0:R1], SR, sub, "line")
            except Exception as ex:  # noqa: BLE001 - no checker: still usable, just unscored
                heard = []
                emit(event="progress", stage="resing", fraction=round(f0 + span * 0.9, 3), overall=round(f0 + span * 0.9, 3),
                     message=f"Couldn't check the words ({str(ex)[:80]})")
            score, right = score_line(ref, heard)
            results.append({"seed": seed + k, "score": score, "words_right": right, "heard": " ".join(heard)})
            if best is None or score > best[0]:
                best = (score, right, new_v, " ".join(heard), k)
            shutil.rmtree(sub, ignore_errors=True)
            if ref and (right >= len(ref) or score >= 0.92):
                break
        log.close()

        score, right, new_v, heard, pick = best
        if not args.force and was_heard and score <= was_score:
            # never make it worse: none of the tries beat the line as it is, so nothing is written
            emit(event="progress", stage="resing", fraction=1, overall=1, message="Done")
            emit(event="done", kept_original=True, file=args.take, line=args.line, region=[r0, r1], score=score, words_right=right,
                 words=len(ref), tries=len(results), heard=heard, results=results, was_score=was_score,
                 was_right=was_right, was_heard=" ".join(was_heard), seconds=round(time.time() - t_start, 1),
                 peak_gb=round(peak / 1024 ** 3, 2))
            return 0
        progress(0.93, "Putting the new voice on the original beat")
        out, gain = swap_vocal(mix, old_v, new_v, R0, R1, SR)
        out_wav = os.path.join(args.out, args.name + ".wav")
        write_keeping_rest(src, out_wav, out, R0, R1)
        mp3 = os.path.join(args.out, args.name + ".mp3")
        _ff("-i", out_wav, "-b:a", "192k", mp3)
        if args.plan and os.path.exists(args.plan):
            shutil.copy(args.plan, os.path.join(args.out, args.name + ".plan.json"))
        emit(event="progress", stage="resing", fraction=1, overall=1, message="Done")
        emit(event="done", wav=out_wav, mp3=mp3, line=args.line, region=[r0, r1], regions=[[r0, r1]],
             score=score, words_right=right, words=len(ref), tries=len(results), picked=pick + 1, heard=heard,
             was_score=was_score, was_right=was_right, was_heard=" ".join(was_heard),
             results=results, gain=round(gain, 2), seconds=round(time.time() - t_start, 1),
             peak_gb=round(peak / 1024 ** 3, 2))
        return 0
    finally:
        shutil.rmtree(work, ignore_errors=True)
