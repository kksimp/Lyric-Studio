"""Word timing for the word editor: when is each lyric word sung?

1. Split the take into stems with Demucs (MLX, MIT) so Whisper hears the vocal alone.
2. Run Whisper (mlx-whisper, large-v3-turbo) with word timestamps on the vocal stem.
3. Match Whisper's words to the *known* lyrics (sequence alignment on normalized words), so
   every lyric word gets a time even when Whisper mishears it; unmatched words are spread
   between their matched neighbours.

4. Force-align each line (fa.py), hold long notes (extend_held), snap word starts onto real syllable
   onsets, then score how sure each word is (conf), read its note, and keep words you locked by hand.

Output JSON: {"words": [{"line": i, "index": j, "word": "Woke", "start": 12.31, "end": 12.58,
              "matched": true, "conf": 0.93, "note": 61.2, "snapped": true, "locked": true}, ...],
              "lines": [...], "match_rate": 0.87, "stems": {...},
              "timing_score": 0.97, "timing_detail": {"sure": 61, "total": 62, "median_onset_ms": 4.0}}
(conf, note, snapped, locked, ctc, timing_score, timing_detail are optional: older files lack them.)
"""
import difflib, json, os, re, subprocess, sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
WHISPER = "mlx-community/whisper-large-v3-turbo"


def norm(w):
    return re.sub(r"[^a-z0-9']", "", w.lower().replace("’", "'")).replace("'", "")


def _stutter_parts(w):
    """"J-J-J-Just" -> ["J-", "J-", "J-", "Just"] (a written stutter: each part gets its own timing)."""
    parts = w.split("-")
    if len(parts) >= 2 and all(p and len(norm(p)) <= 3 for p in parts[:-1]) and norm(parts[-1]) \
            and all(norm(parts[-1]).startswith(norm(p)) for p in parts[:-1]):
        return [p + "-" for p in parts[:-1]] + [parts[-1]]
    return [w]


def stutter_prefixes(ref):
    """Short tokens the lyrics stutter: written "J-" (from "J-J-J-Just"), or repeated ("J J J Just"),
    each a prefix of the word that follows."""
    toks = [w for _, _, w in ref]
    out = set()
    for k in range(len(toks) - 1):
        a = norm(toks[k])
        if not a or len(a) > 3:
            continue
        nxt = next((norm(t) for t in toks[k + 1:k + 6] if norm(t) != a), "")
        repeated = norm(toks[k + 1]) == a or (k > 0 and norm(toks[k - 1]) == a)
        if (toks[k].endswith("-") or repeated) and nxt.startswith(a) and len(nxt) > len(a):
            out.add(a)
    return out


def split_stutters(hyp, prefixes):
    """Whisper writes a stutter as one token ("JJJ", "J-J-J-Just" -> "jjjjust"): split it back into
    the stuttered parts (only for stutters the lyrics actually have), times shared out evenly."""
    if not prefixes:
        return hyp
    out = []
    for h in hyp:
        t = h[0]
        done = False
        for p in sorted(prefixes, key=len, reverse=True):
            n = 0
            while t[n * len(p):].startswith(p):
                n += 1
            if n < 2:
                continue
            parts = [p] * n if n * len(p) == len(t) else [p] * (n - 1) + [t[(n - 1) * len(p):]]
            if len(parts) < 2:
                continue
            step = (h[2] - h[1]) / len(parts)
            raw = h[3] if len(h) > 3 else t
            for k, q in enumerate(parts):
                out.append((q, h[1] + k * step, h[1] + (k + 1) * step, q if k < len(parts) - 1 or q == p else raw))
            done = True
            break
        if not done:
            out.append(h)
    return out


def lyric_words(lyrics):
    """(line_index, word_index, word) for sung words: skips [tags], blank lines and (ad-libs)."""
    out, lines = [], []
    for raw in lyrics.splitlines():
        t = raw.strip()
        if not t or (t.startswith("[") and t.endswith("]")):
            continue
        li = len(lines)
        lines.append(t)
        main = re.sub(r"\(.*?\)", " ", t)
        main = re.sub(r"\[[^\]]*\]|\b[x×]\d+\b", " ", main, flags=re.I)   # "[x2]" = sing it twice, not a word
        j = 0
        for w in (w for w in main.split() if norm(w)):
            for part in _stutter_parts(w):
                out.append((li, j, part))
                j += 1
    return out, lines


def adlib_groups(lines):
    """[(line_index, [words])] for each (ad-lib) in each line, in order."""
    out = []
    for li, t in enumerate(lines):
        for m in re.finditer(r"\(([^)]*)\)", t):
            ws = [w for w in m.group(1).split() if norm(w)]
            if ws:
                out.append((li, ws))
    return out


def find_adlibs(lines, words, hyp, duration):
    """Ad-libs are only kept when Whisper actually heard them: for each (ad-lib), look for its
    words, in order, among what Whisper heard from its line's start until shortly after the next
    line starts. Returns word dicts flagged adlib=True."""
    line_start, line_end = {}, {}
    for w in words:
        line_start.setdefault(w["line"], w["start"])
        line_end[w["line"]] = w["end"]
    found = []
    for li, ws in adlib_groups(lines):
        if li not in line_start:
            continue
        nxt = min([line_start[l] for l in line_start if l > li] or [duration])
        # ad-libs come after the main line's words (searching from the line start would match the
        # main line itself, e.g. "took her to the O (I took her to the O)")
        a, b = line_end[li] - 0.05, nxt + 1.0
        cand = [(i, h) for i, h in enumerate(hyp) if a <= h[1] <= b]
        if not cand:
            continue
        ref = [norm(w) for w in ws]
        sm = difflib.SequenceMatcher(a=ref, b=[h[0] for _, h in cand], autojunk=False)
        hits = {}
        for blk in sm.get_matching_blocks():
            for k in range(blk.size):
                hits[blk.a + k] = cand[blk.b + k][1]
        if len(hits) < max(1, int(0.6 * len(ref) + 0.5)):
            continue                                  # not really heard: leave it out
        for j, w in enumerate(ws):
            if j in hits:
                found.append(dict(line=li, index=j, word=w, start=round(hits[j][1], 3), end=round(hits[j][2], 3),
                                  matched=True, adlib=True))
    return found


def extend_held(path, max_hold=3.0):
    """Forced alignment ends a word where its sound *changes*, so a held note ("druuunk") gets
    a short word. Follow each word through the vocal until it actually stops (stays within 14 dB
    of the word's peak), never into the next word."""
    sys.path.insert(0, HERE)
    import vocalfx
    t = json.load(open(path))
    vp = (t.get("stems") or {}).get("vocals")
    if not vp or not os.path.exists(vp):
        return 0
    import wave
    with wave.open(vp) as w:
        sr, ch, n = w.getframerate(), w.getnchannels(), w.getnframes()
        v = np.frombuffer(w.readframes(n), dtype="<i2").astype(np.float32).reshape(-1, ch) / 32768
    main = sorted((w for w in t["words"] if not (w.get("adlib") or w.get("extra") or w.get("skipped"))),
                  key=lambda w: w["start"])
    changed = 0
    left_out = sorted(w["start"] for w in t["words"] if w.get("skipped"))
    for k, w in enumerate(main):
        if w.get("locked"):
            continue                                  # you set this one by hand
        nxt = main[k + 1]["start"] if k + 1 < len(main) else t.get("duration", n / sr)
        if nxt - w["end"] < 0.15:
            continue
        # held over words the AI didn't sing (or to the end of the song): allow a long hold
        long_hold = k + 1 == len(main) or any(w["end"] <= x < nxt for x in left_out)
        se = vocalfx.sung_end(v, sr, w["start"], w["end"], limit=nxt - 0.02, max_hold=6.0 if long_hold else max_hold)
        if se - w["end"] > 0.1:
            w["end"] = round(min(se, nxt - 0.02), 3)
            changed += 1
    json.dump(t, open(path, "w"), indent=1)
    return changed


def merge_region(path, old_words, start, end, resung=None):
    """After relearning a whole take, keep the old timing everywhere except [start, end] (the part
    that was re-sung): words outside it stay exactly where they were, so edits there don't move.
    A locked word (set by hand) always keeps its old timing, inside the part or not."""
    t = json.load(open(path))
    new = t["words"]
    inside = lambda w: start - 0.05 <= w["start"] <= end + 0.05
    key = lambda w: (w["line"], w["index"])
    new_main = {key(w): w for w in new if not (w.get("adlib") or w.get("extra"))}
    out = []
    for w in old_words:
        if w.get("adlib") or w.get("extra"):
            if not inside(w) or w.get("locked"):
                out.append(w)
            continue
        nw = new_main.get(key(w))
        out.append(nw if (inside(w) or (nw and inside(nw))) and nw and not w.get("locked") else w)
    kept = {_lock_key(w) for w in old_words if w.get("locked")}
    out += [w for w in new if (w.get("adlib") or w.get("extra")) and inside(w) and _lock_key(w) not in kept]
    out.sort(key=lambda w: (w["start"], 1 if w.get("adlib") else 0))
    main = [w for w in out if not (w.get("adlib") or w.get("extra") or w.get("skipped"))]
    t["words"] = out
    t["match_rate"] = round(sum(1 for w in main if w.get("matched")) / max(1, len(main)), 3)
    # this part has been relearned: it's no longer an un-timed re-sung part
    t["resung"] = [r for r in (resung or []) if not (r[0] >= start - 0.5 and r[1] <= end + 0.5)] or None
    timing_summary(t)
    json.dump(t, open(path, "w"), indent=1)


def remap_layers(take, old_words, new_words):
    """Re-finding words changes word numbers (ad-libs are now in the list): move a take's word-edit
    layers onto the new numbering by matching each word's line, text and time."""
    lp = os.path.splitext(take)[0] + ".layers.json"
    if not os.path.exists(lp) or not old_words:
        return
    st = json.load(open(lp))
    def new_index(i):
        if i is None or i >= len(old_words):
            return None
        o = old_words[i]
        best, bd = None, 0.6
        for k, w in enumerate(new_words):
            if w.get("adlib") or w["line"] != o["line"] or norm(w["word"]) != norm(o["word"]):
                continue
            d = abs(w["start"] - o["start"])
            if d < bd:
                best, bd = k, d
        return best
    changed = False
    for key in ("words", "hiddenWords"):
        kept = []
        for c in st.get(key) or []:
            ni = new_index(c["i"])
            if ni is None:
                changed = True
                continue
            g = new_index(c.get("group", c["i"]))
            c2 = dict(c, i=ni, group=g if g is not None else ni)
            changed |= c2 != c
            kept.append(c2)
        if key in st:
            st[key] = kept
    if changed:
        json.dump(st, open(lp, "w"))


def separate(take, out_dir):
    stem_dir = os.path.join(out_dir, os.path.splitext(os.path.basename(take))[0])
    vocals = os.path.join(stem_dir, "vocals.wav")
    # stale if the take was replaced after the stems were made (a re-saved take keeps its name)
    if not os.path.exists(vocals) or os.path.getmtime(vocals) < os.path.getmtime(take):
        import shutil, tempfile
        demucs = os.path.join(HERE, ".venv-llm", "bin", "demucs-mlx")
        os.makedirs(out_dir, exist_ok=True)
        work = tempfile.mkdtemp(dir=out_dir, prefix=".sep-")   # separate aside, then swap in whole:
        made = os.path.join(work, os.path.splitext(os.path.basename(take))[0])
        # AIL_LLM: ail-llm splits with the same model, reading demucs-mlx's own weight file as is (no conversion);
        # until demucs-mlx has fetched that file once, the take goes through demucs-mlx
        cache = os.environ.get("DEMUCS_MLX_CACHE_DIR", "").strip() or os.path.join("~", ".cache", "demucs-mlx")
        weights = os.path.join(os.path.expanduser(cache), "htdemucs.safetensors")
        ail = os.environ.get("AIL_LLM") if os.path.exists(weights) else None
        try:                                                    # a reader never sees half-written stems
            if ail:
                subprocess.run([ail, "demucs", weights, take, "-o", made], check=True, capture_output=True)
            else:
                subprocess.run([demucs, "-n", "htdemucs", "-b", "1", "--seed", "0", "-o", work, take],  # fixed seed: same stems every run
                               check=True, capture_output=True)
            if os.path.isdir(stem_dir):
                shutil.rmtree(stem_dir)
            os.replace(made, stem_dir)
        finally:
            shutil.rmtree(work, ignore_errors=True)
    return {s: os.path.join(stem_dir, f"{s}.wav") for s in ("vocals", "drums", "bass", "other")}


def _whisper_words(path, offset=0.0, **opts):
    import ail_whisper
    # ail-llm decodes greedily with no temperature fallback (what temperature=0.0 asks for); other options use mlx
    if ail_whisper.enabled() and set(opts) <= {"temperature"} and opts.get("temperature", 0.0) == 0.0:
        res = ail_whisper.transcribe(path, words=True, no_speech_threshold=None,
                                     hallucination_silence_threshold=2.0)
    else:
        import mlx_whisper
        # no_speech_threshold=None: stock Whisper drops a whole 30 s window on rap/singing stems (no_speech>0.6 and
        # logprob<=-1); hallucination_silence_threshold skips real silence instead (needs word_timestamps)
        res = mlx_whisper.transcribe(path, path_or_hf_repo=WHISPER, language="en",
                                     word_timestamps=True, condition_on_previous_text=False,
                                     no_speech_threshold=None, hallucination_silence_threshold=2.0, **opts)
    words = []
    for seg in res.get("segments", []):
        for w in seg.get("words", []):
            if norm(w["word"]):
                words.append((norm(w["word"]), float(w["start"]) + offset, float(w["end"]) + offset,
                              w["word"].strip()))
    return words


def _sung_gaps(vocals, words, min_gap=4.0):
    """Stretches of >= min_gap s with no heard word although the vocal is clearly singing there.
    Whisper sometimes skips a whole 30 s window (it once dropped 36 s of a verse)."""
    import wave
    with wave.open(vocals) as w:
        sr, ch, n = w.getframerate(), w.getnchannels(), w.getnframes()
        x = np.frombuffer(w.readframes(n), dtype="<i2").astype(np.float32).reshape(-1, ch).mean(1) / 32768
    hop = int(0.25 * sr)
    k = len(x) // hop
    e = 20 * np.log10(np.sqrt((x[: k * hop].reshape(k, hop) ** 2).mean(1)) + 1e-9)
    loud = e > e.max() - 30
    edges = [0.0] + [t for h in words for t in (h[1], h[2])] + [len(x) / sr]
    stamps = sorted(edges)
    gaps = []
    for a, b in zip(stamps[:-1], stamps[1:]):
        if b - a < min_gap:
            continue
        i0, i1 = int(a / 0.25), int(b / 0.25)
        if i1 > i0 and loud[i0:i1].mean() > 0.5:
            gaps.append((a, b))
    return gaps, sr, x


WHISPER_OPTS = dict(model=WHISPER, language="en", no_speech_threshold=None, hallucination_silence_threshold=2.0,
                    condition_on_previous_text=False)


def _cached_whisper(vocals):
    """Whisper's first pass, cached next to the stem (a relearn with the same stems skips Whisper)."""
    st = os.stat(vocals)
    key = dict(size=st.st_size, mtime=st.st_mtime_ns, opts=WHISPER_OPTS)   # stale when the stem or options change
    cache = os.path.join(os.path.dirname(vocals), "whisper.json")
    try:
        c = json.load(open(cache))
        if c.get("key") == key:
            return [tuple(w) for w in c["words"]]
    except (OSError, ValueError, KeyError, TypeError):
        pass
    words = _whisper_words(vocals)
    try:
        json.dump(dict(key=key, words=words), open(cache, "w"))
    except OSError:
        pass
    return words


def transcribe(vocals):
    words = _cached_whisper(vocals)
    # fill the gaps Whisper skipped: listen to each one on its own
    gaps, sr, x = _sung_gaps(vocals, words)
    if gaps:
        import tempfile, wave
        tmp = tempfile.mkdtemp()
        for a, b in gaps:
            a0, b0 = max(0.0, a - 0.5), min(len(x) / sr, b + 0.5)
            p = os.path.join(tmp, "gap.wav")
            seg = (np.clip(x[int(a0 * sr):int(b0 * sr)], -1, 1) * 32767).astype("<i2")
            with wave.open(p, "wb") as w:
                w.setnchannels(1)
                w.setsampwidth(2)
                w.setframerate(sr)
                w.writeframes(seg.tobytes())
            words += [w_ for w_ in _whisper_words(p, a0) if a - 0.2 <= w_[1] <= b + 0.2]
        words.sort(key=lambda w_: w_[1])
        print(json.dumps({"event": "progress", "stage": "words", "overall": 0.6,
                          "message": f"Listened again to {len(gaps)} part{'s' if len(gaps) > 1 else ''} it missed"}), flush=True)
    return words


def _similar(a, b):
    """Same word, or close enough (misheard ending, "pullin" vs "pulling")."""
    if a == b:
        return True
    if min(len(a), len(b)) >= 3 and (a[:3] == b[:3]):
        return difflib.SequenceMatcher(a=a, b=b).ratio() >= 0.7
    return False


def _global_align(a, b):
    """Edit-distance alignment (Needleman-Wunsch). Unlike greedy matching it can't lock a
    repeated chorus onto the wrong repeat. Returns [(i, j)] pairs of aligned positions."""
    n, m = len(a), len(b)
    INF = 10 ** 9
    # cost: match 0, similar 0.5, substitute 1, gap 1  (scaled x2 to stay integer)
    prev = list(range(0, 2 * m + 1, 2))
    back = [bytearray(m + 1) for _ in range(n + 1)]   # 0 diag, 1 up (skip ref), 2 left (skip hyp)
    for j in range(1, m + 1):
        back[0][j] = 2
    for i in range(1, n + 1):
        cur = [2 * i] + [INF] * m
        back[i][0] = 1
        ai = a[i - 1]
        for j in range(1, m + 1):
            bj = b[j - 1]
            sub = 0 if ai == bj else (1 if _similar(ai, bj) else 2)
            d, u, l = prev[j - 1] + sub, prev[j] + 2, cur[j - 1] + 2
            if d <= u and d <= l:
                cur[j], back[i][j] = d, 0
            elif u <= l:
                cur[j], back[i][j] = u, 1
            else:
                cur[j], back[i][j] = l, 2
        prev = cur
    pairs, i, j = [], n, m
    while i > 0 and j > 0:
        k = back[i][j]
        if k == 0:
            pairs.append((i - 1, j - 1)); i -= 1; j -= 1
        elif k == 1:
            i -= 1
        else:
            j -= 1
    return pairs[::-1]


def align(ref, hyp, duration):
    """ref: [(line, idx, word)], hyp: [(normword, start, end)] -> timed ref words."""
    a = [norm(w) for _, _, w in ref]
    b = [h[0] for h in hyp]
    times = [None] * len(ref)
    good = [False] * len(ref)
    pairs = _global_align(a, b)
    for i, j in pairs:
        if _similar(a[i], b[j]):
            times[i] = (hyp[j][1], hyp[j][2])
            good[i] = True
    # a substituted word squeezed between two matched neighbours keeps Whisper's timing too
    for i, j in pairs:
        if times[i] is None and 0 < i < len(a) - 1 and good[i - 1] and good[i + 1]:
            times[i] = (hyp[j][1], hyp[j][2])
    matched = good
    # fill gaps: spread unmatched words evenly between known neighbours
    i = 0
    while i < len(times):
        if times[i] is not None:
            i += 1
            continue
        j = i
        while j < len(times) and times[j] is None:
            j += 1
        left = times[i - 1][1] if i > 0 else max(0.0, (times[j][0] if j < len(times) else duration) - 0.4 * (j - i))
        right = times[j][0] if j < len(times) else min(duration, left + 0.4 * (j - i))
        step = max(0.05, (right - left) / (j - i))
        for k in range(i, j):
            times[k] = (left + (k - i) * step, left + (k - i + 1) * step)
        i = j
    # a written stutter Whisper didn't hear ("J- J- J- Just"): just before its word, not spread over a gap
    P = getattr(align, "stutters", set())
    for k in range(len(ref) - 1, -1, -1):
        if good[k] or a[k] not in P:
            continue
        nxt = next((q for q in range(k + 1, min(len(ref), k + 6)) if a[q] != a[k]), None)
        if nxt is not None and a[nxt].startswith(a[k]):
            n_before = nxt - k
            slot = min(0.2, max(0.08, (times[nxt][0] - (times[k - 1][1] if k > 0 else 0)) / (n_before + 1)))
            s0 = times[nxt][0] - slot * n_before
            times[k] = (s0, s0 + slot * 0.9)
    # Words are sung in order: never let a word start before the one before it.
    for k in range(1, len(times)):
        s, e = times[k]
        s = max(s, times[k - 1][0] + 0.01)
        times[k] = (s, max(e, s + 0.05))
    align.pairs = pairs        # for creative_changes()
    return times, matched


# --- second listen: backup and echo vocals ------------------------------------------------------

VOCABLES = {"yeah", "yea", "ya", "uh", "huh", "ooh", "oh", "ohh", "ay", "ayy", "aye", "hey", "woo", "whoa", "skrrt",
            "skrt", "what", "nah", "na", "la", "mm", "mmm", "hmm", "ah", "ahh", "okay", "ok", "go", "brr", "grr",
            "yo", "ha", "haha", "damn", "lets", "come", "on", "no", "woah", "ooo", "oo", "eh", "ugh", "bah", "pow"}


SMALL_WORDS = {"the", "a", "an", "i", "im", "and", "to", "so", "she", "shes", "he", "hes", "you", "now", "it", "its",
               "in", "on", "of", "my", "me", "is", "that", "this", "but", "we", "they", "at", "for", "by", "there"}

# off-centre, only sounds that are never ordinary lyric words
WIDE_VOCABLES = {"yeah", "yea", "uh", "huh", "ooh", "oh", "ohh", "ay", "ayy", "aye", "hey", "woo", "whoa", "woah",
                 "skrrt", "skrt", "brr", "grr", "ha", "haha", "mm", "mmm", "ooo"}


def uncovered_stretches(env, words, hop=0.01, min_len=0.25, join=0.2, floor_db=28.0):
    """Stretches (start, end) in seconds where the vocal track is clearly sounding but no found word
    sits: the places backup vocals, echoes and ad-libs hide. `env` is the vocal level in dB per `hop`."""
    env = np.asarray(env, dtype=np.float64)
    if len(env) == 0:
        return []
    top = np.percentile(env, 95)
    active = env > max(top - floor_db, -55.0)
    for w in words:
        if w.get("skipped"):
            continue
        a, b = int(max(0.0, w["start"] - 0.06) / hop), int((w["end"] + 0.10) / hop) + 1
        active[a:b] = False
    out, i, n = [], 0, len(active)
    while i < n:
        if not active[i]:
            i += 1
            continue
        j = i
        while j < n and active[j]:
            j += 1
        a, b = i * hop, j * hop
        if out and a - out[-1][1] <= join:
            out[-1][1] = b
        else:
            out.append([a, b])
        i = j
    return [(round(a, 3), round(b, 3)) for a, b in out if b - a >= min_len]


def label_backing(heard, stretches, words, lines, wide=False):
    """Turn what a second listen heard in the uncovered stretches into word dicts. A heard word is
    only kept when it is believable there: a written (ad-lib) of a nearby line that wasn't found yet,
    an echo of a lyric word sung nearby, or a common ad-lib sound ("yeah", "ooh"). Anything else is
    probably the listener guessing at leftover music, and is dropped."""
    main = sorted((w for w in words if not (w.get("adlib") or w.get("extra") or w.get("skipped"))),
                  key=lambda w: w["start"])
    if not main:
        return []
    have_adlib = {(w["line"], w["index"]) for w in words if w.get("adlib")}
    groups = adlib_groups(lines)                      # [(line, [words])]
    lyric = {}
    for w in main:
        lyric.setdefault(w["line"], []).append(norm(w["word"]))
    order = sorted(lyric)
    last_sung = main[-1]["end"]

    def line_at(t):
        cur = main[0]["line"]
        for w in main:
            if w["start"] <= t:
                cur = w["line"]
            else:
                break
        return cur

    H = sorted(heard, key=lambda h: h[1])
    if wide:
        # heard off-centre over the whole song: the lead voice leaks in a little, so a heard word
        # that is just a found word at the same moment is not a backup vocal. Taken out first, so
        # a leaked word can't make its neighbour look like part of a run.
        H = [h for h in H if not any(abs(w["start"] - h[1]) < (0.6 if w.get("backing") else 0.3)
                                     and _similar(norm(w["word"]), h[0]) for w in words if not w.get("skipped"))]
    # Off-centre, single small words ("the", "a", "I") are heard everywhere, so there a lyric echo or
    # a written ad-lib only counts as part of a run: two heard words in a row that are two words in
    # a row of a nearby line (or of its ad-lib).
    lyric_run, adlib_run = set(), set()
    lyric_pair, adlib_pair = set(), set()
    if wide:
        for n in range(len(H) - 1):
            x, y = H[n], H[n + 1]
            if y[1] - x[2] > 0.8:
                continue
            li = line_at(x[1])
            pos = order.index(li) if li in order else 0
            near = order[max(0, pos - 2):pos + 2]
            for l in near:
                lw = lyric.get(l, [])
                if any(_similar(lw[i], x[0]) and _similar(lw[i + 1], y[0]) for i in range(len(lw) - 1)):
                    lyric_pair.add(n)
            for gl, ws in groups:
                if gl in near and any(_similar(norm(ws[i]), x[0]) and _similar(norm(ws[i + 1]), y[0])
                                      for i in range(len(ws) - 1)):
                    adlib_pair.add(n)
        # a run only counts when it holds a real word: "and I" or "to the" alone is heard anywhere
        for pairs, run in ((lyric_pair, lyric_run), (adlib_pair, adlib_run)):
            n = 0
            while n < len(H):
                m = n
                while m in pairs:
                    m += 1
                if m > n and any(H[q][0] not in SMALL_WORDS for q in range(n, m + 1)):
                    run.update(range(n, m + 1))
                n = m + 1
    out, run_line, run_k = [], None, 0
    for n, h in enumerate(H):
        tok, a, b = h[0], h[1], h[2]
        if wide and b - a > 0.75:                     # a "word" that long off-centre is smeared guessing
            continue
        b = min(b, a + 0.8)                           # a backup word never spans a whole phrase
        raw = h[3] if len(h) > 3 else h[0]
        mid = (a + b) / 2
        if not tok or b - a < 0.04:
            continue
        if wide:
            pass
        elif not any(s - 0.15 <= mid <= e + 0.15 for s, e in stretches):
            continue
        li = line_at(a)
        pos = order.index(li) if li in order else 0
        near = order[max(0, pos - 2):pos + 2]         # the two lines before, this one, the next
        # 1. a written ad-lib of this line or the one before that the first listen missed
        hit = None
        for gl, ws in groups:
            if gl not in near[-3:]:
                continue
            for j, w in enumerate(ws):
                if (gl, j) not in have_adlib and _similar(norm(w), tok) and (not wide or len(ws) == 1 or n in adlib_run):
                    hit = (gl, j, w)
                    break
            if hit:
                break
        if hit:
            have_adlib.add((hit[0], hit[1]))
            out.append(dict(line=hit[0], index=hit[1], word=hit[2], start=round(a, 3), end=round(b, 3),
                            matched=True, adlib=True, backing=True, **({"wide": True} if wide else {})))
            continue
        echo = any(_similar(x, tok) for l in near for x in lyric.get(l, [])) and (not wide or n in lyric_run)
        if not echo and not (tok in (WIDE_VOCABLES if wide else VOCABLES) and a < last_sung + 6.0):
            continue
        if run_line != li or (out and a - out[-1]["end"] > 1.0):
            run_line, run_k = li, 0
        out.append(dict(line=li, index=-101 - run_k, word=raw.strip(" ,.!?-") or tok, start=round(a, 3),
                        end=round(b, 3), matched=True, extra=True, backing=True, **({"echo": True} if echo else {}),
                        **({"wide": True} if wide else {})))
        run_k += 1
    return out


def _hear(y, sr):
    """Whisper on a float mono signal (written to a scratch file)."""
    import shutil, tempfile, wave
    tmp = tempfile.mkdtemp()
    p = os.path.join(tmp, "backing.wav")
    try:
        with wave.open(p, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(sr)
            w.writeframes((np.clip(y, -1, 1) * 32767).astype("<i2").tobytes())
        # temperature 0 only: no random retries, so the same take always gives the same backup words
        return _whisper_words(p, temperature=0.0)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def drop_faint(found, env, words, hop=0.01, below=15.0, peak=True):
    """Leave out found backup words that are barely there: more than `below` dB under the usual
    level of the song's main words (those are the listener guessing at bleed, not a voice)."""
    def level(w):
        seg = env[int(w["start"] / hop):max(int(w["start"] / hop) + 1, int(w["end"] / hop))]
        if not len(seg):
            return -120.0
        return float(np.max(seg)) if peak else float(np.percentile(seg, 75))
    main = [level(w) for w in words if not (w.get("adlib") or w.get("extra") or w.get("skipped"))]
    if not main:
        return found
    usual = float(np.median(main))
    return [w for w in found if level(w) >= usual - below]


def second_listen(path, vocals):
    """Listen again for backup vocals, echoes and missed ad-libs, two ways, and add what is found
    to the word timing file. (1) Gaps: everything the found words explain is muted and the leftover
    vocal is turned up. (2) Off-centre: the lead voice sits in the middle of the stereo picture and
    backups and echoes are usually spread wide, so left minus right keeps them and removes most of
    the lead, even while the lead is singing. Returns how many words were added."""
    t = json.load(open(path))
    x, sr = load_mono(vocals)
    hop = int(0.01 * sr)
    k = len(x) // hop
    if k < 10:
        return 0
    env = 20 * np.log10(np.sqrt((x[: k * hop].reshape(k, hop) ** 2).mean(1)) + 1e-9)
    # words found by an earlier second listen are found afresh
    words = [w for w in t["words"] if not (w.get("backing") and not w.get("locked"))]
    lines = t.get("lines") or []
    info = {}
    # (1) the gaps
    stretches = uncovered_stretches(env, words)
    found = []
    info["stretches"] = len(stretches)
    if stretches:
        y = np.zeros_like(x)
        fade = int(0.02 * sr)
        for a, b in stretches:
            i, j = max(0, int((a - 0.08) * sr)), min(len(x), int((b + 0.08) * sr))
            seg = x[i:j].copy()
            peak = float(np.abs(seg).max()) or 1.0
            seg *= min(16.0, 0.5 / peak)              # quiet echoes are turned up so they can be heard
            f = min(fade, len(seg) // 2)
            if f > 0:
                ramp = np.linspace(0, 1, f, dtype=seg.dtype)
                seg[:f] *= ramp
                seg[-f:] *= ramp[::-1]
            y[i:j] = seg
        heard = _hear(y, sr)
        found = drop_faint(label_backing(heard, stretches, words, lines), env, words)
        info["heard"] = len(heard)
    # (2) off-centre
    sd, _ = load_mono(vocals, side=True)
    mid_rms = float(np.sqrt(np.mean(x ** 2))) or 1e-9
    side_rms = float(np.sqrt(np.mean(sd ** 2)))
    info["side_db"] = round(20 * np.log10(side_rms / mid_rms + 1e-9), 1)
    if info["side_db"] >= -22.0:                       # a (nearly) mono voice has nothing off-centre
        peak = float(np.percentile(np.abs(sd), 99.9)) or 1.0
        heard2 = _hear(sd * min(40.0, 0.5 / peak), sr)
        ks = len(sd) // hop
        senv = 20 * np.log10(np.sqrt((sd[: ks * hop].reshape(ks, hop) ** 2).mean(1)) + 1e-9)
        wide = label_backing(heard2, [], words + found, lines, wide=True)
        # faint is judged in the off-centre signal itself: against its own loud moments
        top = float(np.percentile(senv, 95))
        wide = [w for w in wide if float(np.max(senv[int(w["start"] / 0.01):int(w["end"] / 0.01) + 1])) >= top - 18]
        info["side_heard"], info["side_found"] = len(heard2), len(wide)
        wide = drop_faint(wide, env, words, peak=False)   # and it must be audible in the voice itself
        found += wide
    info["found"] = len(found)
    t["words"] = sorted(words + found, key=lambda w: (w["start"], 1 if w.get("adlib") or w.get("extra") else 0))
    t["backing"] = info
    json.dump(t, open(path, "w"), indent=1)
    return len(found)


def _vocal_env(vocals):
    """Vocal level in dB per 10 ms."""
    import wave
    with wave.open(vocals) as w:
        sr, ch, n = w.getframerate(), w.getnchannels(), w.getnframes()
        x = np.frombuffer(w.readframes(n), dtype="<i2").astype(np.float32).reshape(-1, ch).mean(1) / 32768
    hop = int(0.01 * sr)
    k = len(x) // hop
    return 20 * np.log10(np.sqrt((x[: k * hop].reshape(k, hop) ** 2).mean(1)) + 1e-9)


def syllable_onsets(env, a, b):
    """How many syllable attacks (the level jumping > 6 dB within 30 ms) there are in [a, b] s.
    A sung line has about one per syllable; a held note or an "ooh" has almost none."""
    seg = env[int(a / 0.01):int(b / 0.01)]
    if len(seg) < 4:
        return 0
    top = seg.max()
    c, armed = 0, True
    for i in range(3, len(seg)):
        rise = seg[i] - seg[i - 3]
        if rise > 6 and armed and seg[i] > top - 25:
            c += 1
            armed = False
        if rise < 1:
            armed = True
    return c


# ---------------------------------------------------------------------------------------------
# Exact word timing: snap word starts onto real syllable onsets, confidence, notes, locks.
# Everything here works on plain numpy arrays and word dicts, so it is tested without models.
# ---------------------------------------------------------------------------------------------
SNAP_MAX = 0.06        # a word start moves at most this far onto an onset (s)
MIN_WORD = 0.05        # shortest a word may become (s)
SURE = 0.6             # conf at or above this = "sure" (the editor shows the rest yellow)


def load_mono(path, side=False):
    """A WAV file as (mono float32 in -1..1, sample rate). 16, 24 or 32 bit PCM.
    side=True gives left minus right instead: what sits off-centre (zeros for a mono file)."""
    import wave
    with wave.open(path) as w:
        sr, ch, sw, n = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
        raw = w.readframes(n)
    if sw == 3:
        b = np.frombuffer(raw, np.uint8).reshape(-1, 3)
        a = (b[:, 0].astype(np.int32) | (b[:, 1].astype(np.int32) << 8) | (b[:, 2].astype(np.int32) << 16))
        a = np.where(a >= 1 << 23, a - (1 << 24), a).astype(np.float32) / (1 << 23)
    elif sw == 4:
        a = np.frombuffer(raw, "<i4").astype(np.float32) / 2 ** 31
    else:
        a = np.frombuffer(raw, "<i2").astype(np.float32) / 32768
    if side:
        a = a.reshape(-1, ch)
        return ((a[:, 0] - a[:, 1]) / 2 if ch >= 2 else np.zeros(len(a), np.float32)), sr
    return a.reshape(-1, ch).mean(1), sr


def onset_strength(x, sr, hop_s=0.005, win=1024):
    """How sharply the sound starts something new, every hop_s seconds: spectral flux (the rise of
    the log spectrum, good for rap consonants inside a running vocal) or the rise in level over
    10 ms (good for a soft vowel after a breath), whichever is stronger, each scaled to about 0..1.
    Returns (strength, level_db, time of frame 0)."""
    x = np.asarray(x, np.float32)
    hop = max(1, int(round(hop_s * sr)))
    n = max(0, (len(x) - win) // hop + 1)
    flux, db = np.zeros(n, np.float32), np.full(n, -120.0, np.float32)
    t0 = (win / 2) / sr                              # frame k is centred on t0 + k * hop_s
    if n < 3:
        return flux, db, t0
    w = np.hanning(win).astype(np.float32)
    prev = None
    for s in range(0, n, 2048):                      # batches keep memory small on a long song
        e = min(n, s + 2048)
        fr = x[(np.arange(s, e) * hop)[:, None] + np.arange(win)[None, :]]
        db[s:e] = 10 * np.log10((fr ** 2).mean(1) + 1e-12)
        mag = np.log1p(1000 * np.abs(np.fft.rfft(fr * w, axis=1)))
        d = np.diff(mag, axis=0, prepend=(mag[:1] if prev is None else prev[None, :]))
        flux[s:e] = np.maximum(d, 0).sum(1)
        prev = mag[-1]
    pos = flux[flux > 0]
    fn = flux / (np.percentile(pos, 99) if len(pos) else 1.0)
    rise = np.maximum(0, db - np.r_[np.full(2, db[0]), db[:-2]]) / 12
    return np.maximum(fn, rise).astype(np.float32), db, t0


def pick_onsets(strength, db, t0, hop_s=0.005, floor_db=35.0, min_gap=0.04):
    """Peaks of the onset strength that stand out from their surroundings (1.5x the local average
    plus a little), ignoring anything more than floor_db below the loud parts. Times in seconds."""
    n = len(strength)
    if n < 3:
        return np.zeros(0)
    f = np.where(db > np.percentile(db, 95) - floor_db, strength, 0)
    k = max(1, int(0.25 / hop_s))
    c = np.cumsum(np.r_[0.0, f])
    i = np.arange(n)
    lo, hi = np.clip(i - k, 0, n), np.clip(i + k + 1, 0, n)
    thr = 1.5 * (c[hi] - c[lo]) / (hi - lo) + 0.1 * (np.percentile(f[f > 0], 99) if (f > 0).any() else 0)
    g = max(1, int(min_gap / hop_s / 2))
    out = []
    for j in np.where((f > thr) & (f > np.r_[0, f[:-1]]))[0]:
        if f[j] == f[max(0, j - g):j + g + 1].max() and (not out or j - out[-1] >= 2 * g):
            out.append(j)
    return t0 + np.array(out, float) * hop_s


def refine_onsets(x, sr, onsets, back=0.03, fwd=0.01):
    """Move each detected onset onto the attack itself: on a 1 ms level curve, the first point
    where the level is half way (in dB) from the quiet before it to the peak after it."""
    hop, W = max(1, int(0.001 * sr)), max(2, int(0.004 * sr))
    out = []
    for t in onsets:
        a, b = max(0, int((t - back) * sr) - W // 2), min(len(x) - W, int((t + fwd) * sr))
        if b - a < 3 * hop:
            out.append(float(t))
            continue
        st = np.arange(a, b, hop)
        db = 10 * np.log10((x[st[:, None] + np.arange(W)[None, :]] ** 2).mean(1) + 1e-12)
        ip = int(np.argmax(db))
        im = int(np.argmin(db[:ip + 1]))
        half = db[im] + 0.5 * (db[ip] - db[im])
        j = im + int(np.argmax(db[im:ip + 1] >= half))
        out.append((st[j] + W / 2) / sr)
    return np.array(out, float)


def vocal_onsets(x, sr):
    """Syllable onsets of a (mono) vocal, in seconds, sorted."""
    s, db, t0 = onset_strength(x, sr)
    return np.sort(refine_onsets(x, sr, pick_onsets(s, db, t0)))


def _sung(w):
    return not w.get("skipped")


def snap_starts(words, onsets, max_shift=SNAP_MAX, min_len=MIN_WORD):
    """Move each sung word's start onto the nearest onset within max_shift (in place). Never moves a
    locked word, never before the previous word's start (it keeps at least min_len) or into a locked
    one, never past the word's own end (minus min_len) or the next word's start. Lyric words and
    added words form one stream, ad-libs another (they are sung over the line). A word that moves
    gets snapped=True; the word before it is shortened if it now overlaps. Returns how many moved."""
    on = np.asarray(sorted(onsets), float)
    if not len(on):
        return 0
    moved = 0
    for stream in ([w for w in words if _sung(w) and not w.get("adlib")],
                   [w for w in words if _sung(w) and w.get("adlib")]):
        stream.sort(key=lambda w: w["start"])
        for k, w in enumerate(stream):
            if w.get("locked"):
                continue
            prev = stream[k - 1] if k else None
            nxt = stream[k + 1] if k + 1 < len(stream) else None
            s = w["start"]
            lo = s - max_shift
            if prev:
                lo = max(lo, prev["start"] + min_len, prev["end"] if prev.get("locked") else -1e9)
            hi = min(s + max_shift, w["end"] - min_len, nxt["start"] - 0.01 if nxt else 1e9)
            j = np.searchsorted(on, lo)
            cand = on[j:np.searchsorted(on, hi, side="right")]
            if not len(cand):
                continue
            c = round(float(cand[np.argmin(np.abs(cand - s))]), 3)
            if abs(c - s) < 0.001:
                continue
            w["start"], w["snapped"] = c, True
            if prev and prev["end"] > c and not prev.get("locked"):
                prev["end"] = round(max(c, prev["start"] + min_len), 3)
            moved += 1
    return moved


def onset_distance(t, onsets):
    """Seconds from t to the nearest onset (inf when there are none)."""
    on = np.asarray(onsets, float)
    if not len(on):
        return float("inf")
    j = np.searchsorted(on, t)
    return float(min(abs(on[i] - t) for i in (j - 1, j) if 0 <= i < len(on)))


def word_confidence(w, onset_dist):
    """How sure the word's timing is, 0..1 (under SURE = "not sure"). Three pieces of evidence:
      0.41 x how well the fine aligner heard the word's letters there: ctc = mean letter
           probability from fa.py, counted full from 0.25 up; 0 when fa.py did not align it
           (rough first-guess timing), so such a word can never reach SURE on its own
      0.25 if the word was matched (the listener heard this word, not something else)
      0.34 x how close the start is to a real syllable onset: full within 20 ms, none past 80 ms
    Calibrated on a real rap take (2026-12-18): the aligner was trained on read speech, so on rap
    its letter scores are low even for well-placed words (a third of all words score under 0.5,
    short words like "a" and "the" lowest). Counting ctc in full only from 0.5 flagged 18% of the
    song; from 0.25 a heard word with a fair score is sure without also needing an onset.
    """
    ctc = w.get("ctc")
    c_part = min(1.0, max(0.0, ctc / 0.25)) if isinstance(ctc, (int, float)) else 0.0
    o_part = min(1.0, max(0.0, (0.08 - onset_dist) / 0.06))
    return round(0.41 * c_part + 0.25 * (1.0 if w.get("matched") else 0.0) + 0.34 * o_part, 3)


def word_notes(x, sr, words, min_voiced=0.5, max_spread=1.0):
    """Median pitch of each sung word as a (fractional) MIDI number, or None when the word is mostly
    unvoiced or its pitch wanders more than max_spread semitones (spoken / rapped). In place, as
    w["note"]. The pitch tracker runs only over the stretches where words are sung."""
    sys.path.insert(0, HERE)
    import vocalfx
    sung = sorted((w for w in words if _sung(w)), key=lambda w: w["start"])
    groups, cur = [], []
    for w in sung:                                  # one pitch-track call per run of close words (<= ~20 s)
        if cur and (w["start"] - max(c["end"] for c in cur) > 0.5 or w["end"] - cur[0]["start"] > 20):
            groups.append(cur)
            cur = []
        cur.append(w)
    if cur:
        groups.append(cur)
    for g in groups:
        a = max(0.0, min(w["start"] for w in g) - 0.05)
        b = min(len(x) / sr, max(w["end"] for w in g) + 0.1)
        f0, hop = vocalfx.track_f0(x[int(a * sr):int(b * sr)], sr)
        tc = a + 0.032 + np.arange(len(f0)) * hop          # frame centres (64 ms window at 16 kHz)
        for w in g:
            f = f0[(tc >= w["start"]) & (tc < w["end"])]
            v = f[f > 0]
            if not len(f) or len(v) < min_voiced * len(f) or len(v) < 3:
                w["note"] = None
                continue
            m = 69 + 12 * np.log2(v / 440.0)
            q1, q3 = np.percentile(m, [25, 75])
            w["note"] = round(float(np.median(m)), 2) if q3 - q1 <= max_spread else None
    return words


def confirmed(w):
    return bool(w.get("locked")) or (w.get("conf") or 0) >= SURE


def timing_summary(t, onsets=None):
    """Top-level timing_score (share of sung words that are confirmed) and timing_detail
    {"sure", "total", "median_onset_ms"} (in place)."""
    # the score is about your lyrics: backup words found by the second listen don't count in it
    sung = [w for w in t.get("words", []) if _sung(w) and not w.get("backing")]
    sure = sum(1 for w in sung if confirmed(w))
    t["timing_score"] = round(sure / len(sung), 3) if sung else None
    d = dict(sure=sure, total=len(sung))
    if onsets is not None and len(onsets) and sung:
        d["median_onset_ms"] = round(float(np.median([onset_distance(w["start"], onsets) for w in sung])) * 1000, 1)
    else:
        d["median_onset_ms"] = (t.get("timing_detail") or {}).get("median_onset_ms")
    t["timing_detail"] = d
    return t


def finish_timing(t, x, sr, onsets):
    """conf, note and the timing score for a timing dict, from the vocal (mono) and its onsets."""
    for w in t["words"]:
        if _sung(w):
            w["conf"] = word_confidence(w, onset_distance(w["start"], onsets))
        else:
            w.pop("conf", None)
    try:
        word_notes(x, sr, t["words"])
    except Exception as ex:  # noqa: BLE001 - a missing note is fine; timing must still be written
        print(json.dumps({"event": "progress", "stage": "words", "overall": 0.97,
                          "message": f"Couldn't read the notes of the words ({ex})"}), flush=True)
    return timing_summary(t, onsets)


def _lock_key(w):
    """Same key the "my lyric / what was sung" picks use: lyric words by place, added words by time."""
    return (w["line"], w["index"], norm(w["word"])) if not w.get("extra") else ("x", round(w["start"], 1), norm(w["word"]))


def carry_locks(old_words, words):
    """A relearn keeps every word you locked exactly where you put it: a new word with the same
    line, place and text takes the locked start/end; a locked ad-lib or added word the listener
    didn't hear this time is kept as it was. Returns the new list (sorted by start)."""
    locked = {_lock_key(w): w for w in old_words or [] if w.get("locked")}
    if not locked:
        return words
    used = set()
    for w in words:
        k = _lock_key(w)
        o = locked.get(k)
        if o is None and w.get("adlib"):         # an ad-lib may be heard a little off: same line + text
            o = next((v for kk, v in locked.items() if v.get("adlib") and kk not in used and v["line"] == w["line"]
                      and norm(v["word"]) == norm(w["word"]) and abs(v["start"] - w["start"]) < 1.0), None)
            k = _lock_key(o) if o else k
        if o is not None and k not in used:
            w.update(start=o["start"], end=o["end"], locked=True)
            w.pop("snapped", None)
            used.add(k)
    for k, o in locked.items():
        if k not in used and (o.get("adlib") or o.get("extra")):
            words.append(dict(o))
    words.sort(key=lambda w: (w["start"], 1 if w.get("adlib") or w.get("extra") else 0))
    return words


def lock_word(t, i, start=None, end=None, unlock=False):
    """Set word i's time by hand and lock it (or unlock it). Word numbers don't change. In place."""
    words = t["words"]
    if not 0 <= i < len(words):
        raise IndexError(f"There is no word number {i} (this song has {len(words)} words).")
    w = words[i]
    if unlock:
        w.pop("locked", None)
    else:
        dur = t.get("duration") or 1e9
        s = w["start"] if start is None else float(start)
        e = w["end"] if end is None else float(end)
        if end is None and e - s < MIN_WORD:      # only the start moved: keep the word's length
            e = s + max(MIN_WORD, w["end"] - w["start"])
        if not (0 <= s < dur) or e <= s:
            raise ValueError(f"That time doesn't fit: a word has to start between 0 and {dur:.2f} s and end after it starts.")
        w.update(start=round(s, 3), end=round(min(e, dur), 3), locked=True)
        w.pop("snapped", None)
    timing_summary(t)
    return w


def lock_main(argv=None):
    """engine.py words-lock T --word I [--start S --end E] [--unlock]"""
    import argparse
    ap = argparse.ArgumentParser(prog="engine.py words-lock",
                                 description="set a word's time by hand and lock it (or unlock it)")
    ap.add_argument("timing")
    ap.add_argument("--word", type=int, required=True, help="word number in the timing file (from 0)")
    ap.add_argument("--start", type=float)
    ap.add_argument("--end", type=float)
    ap.add_argument("--unlock", action="store_true")
    a = ap.parse_args(argv)
    try:
        t = json.load(open(a.timing))
        w = lock_word(t, a.word, a.start, a.end, a.unlock)
    except (OSError, ValueError, IndexError, KeyError) as ex:
        bad_file = isinstance(ex, (OSError, KeyError, json.JSONDecodeError))
        msg = f"Couldn't read the word timing file: {ex}" if bad_file else str(ex)
        print(json.dumps({"event": "error", "message": msg}), flush=True)
        return 1
    tmp = a.timing + ".tmp"
    json.dump(t, open(tmp, "w"), indent=1)
    os.replace(tmp, a.timing)
    print(json.dumps({"event": "done", "timing": a.timing, "word": a.word, "start": w["start"], "end": w["end"],
                      "locked": bool(w.get("locked")), "timing_score": t.get("timing_score")}), flush=True)
    return 0


def creative_changes(ref, hyp, times, matched, lines, pairs, env=None):
    """Where the AI didn't sing the lyrics as written.
    skipped: lyric words it left out (no sound for them between the words around them).
    extras:  words it sang that aren't in the lyrics (a repeated line, an added word), as word dicts
             with extra=True, placed on the lyric line they best resemble."""
    paired_ref = {i for i, _ in pairs}
    paired_hyp = {j for i, j in pairs if _similar(norm(ref[i][2]), hyp[j][0])}
    # skipped: an unpaired run of lyric words squeezed into almost no time
    skipped = set()
    i = 0
    while i < len(ref):
        if matched[i] or i in paired_ref:
            i += 1
            continue
        j = i
        while j < len(ref) and not matched[j] and j not in paired_ref:
            j += 1
        left = times[i - 1][1] if i > 0 else 0.0
        right = times[j][0] if j < len(ref) else left
        if (right - left) / (j - i) < 0.12:
            skipped.update(range(i, j))
        i = j
    # lyric words Whisper didn't hear, sitting on audio with (almost) no syllables in it: the AI held
    # a note or sang "ooh" instead of those words (the last line of a song is a common spot)
    if env is not None:
        i = 0
        while i < len(ref):
            if matched[i] or i in skipped:
                i += 1
                continue
            j = i
            while j < len(ref) and not matched[j] and j not in skipped:
                j += 1
            if j - i >= 2 and syllable_onsets(env, times[i][0], times[j - 1][1]) < max(1, 0.3 * (j - i)):
                skipped.update(range(i, j))
            i = j
    # extras: runs of heard words that no lyric word could account for. A run only counts when no
    # lyric word sits between the lyric words matched on either side of it (otherwise Whisper probably
    # just misheard those lyrics), or when it repeats a lyric line. Nothing after the last sung lyric
    # (fade-out hallucinations like "Thank you").
    lyric_lines = [[norm(w) for w in re.sub(r"\(.*?\)|\[[^\]]*\]", " ", l).split() if norm(w)] for l in lines]
    good_pairs = sorted((j, i) for i, j in pairs if _similar(norm(ref[i][2]), hyp[j][0]))
    last_sung = max((hyp[j][2] for j, _ in good_pairs), default=0.0)
    extras, run = [], []

    def flush():
        if len(run) < 2 or run[-1][1][2] - run[0][1][1] < 0.4:
            run.clear()
            return
        toks = [h[0] for _, h in run]
        best, br = None, 0.0
        for li, lw in enumerate(lyric_lines):
            r = difflib.SequenceMatcher(a=toks, b=lw, autojunk=False).ratio() if lw else 0
            if r > br:
                best, br = li, r
        j0, j1 = run[0][0], run[-1][0]
        before = [i for j, i in good_pairs if j < j0]
        after = [i for j, i in good_pairs if j > j1]
        between = (after[0] - before[-1] - 1) if before and after else 0
        repeat = br >= 0.7 and len(run) >= 3
        if (between == 0 and run[0][1][1] < last_sung) or repeat:
            if not repeat:   # an added word: on the line sung just before it
                best = ref[before[-1]][0] if before else 0
            for k, (_, h) in enumerate(run):
                extras.append(dict(line=best, index=-1 - k, word=h[3] if len(h) > 3 else h[0], start=round(h[1], 3),
                                   end=round(h[2], 3), matched=True, extra=True))
        run.clear()

    paired_any = {j for _, j in pairs}
    for j, h in enumerate(hyp):
        if j in paired_hyp or j in paired_any:
            flush()
        else:
            run.append((j, h))
    flush()
    return skipped, extras


def main():
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("take")
    ap.add_argument("--lyrics", required=True, help=".lyric file or plain text")
    ap.add_argument("--stems-dir", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--region", nargs=2, type=float, metavar=("START", "END"),
                    help="relearn only the words sung in this stretch (a re-sung part); the rest keep their timing")
    a = ap.parse_args()

    sys.path.insert(0, HERE)
    import lyric2req
    text = open(a.lyrics, encoding="utf-8").read()
    _, body = lyric2req.parse_header(text.splitlines())
    ref, lines = lyric_words("\n".join(body))

    print(json.dumps({"event": "progress", "stage": "stems", "overall": 0.05, "message": "Separating the vocals"}), flush=True)
    stems = separate(a.take, a.stems_dir)
    print(json.dumps({"event": "progress", "stage": "words", "overall": 0.45, "message": "Listening for each word"}), flush=True)
    align.stutters = stutter_prefixes(ref)
    hyp = split_stutters(transcribe(stems["vocals"]), align.stutters)
    import wave
    with wave.open(stems["vocals"]) as w:
        duration = w.getnframes() / w.getframerate()
    times, matched = align(ref, hyp, duration)
    words = [dict(line=l, index=j, word=w, start=round(s, 3), end=round(e, 3), matched=m)
             for (l, j, w), (s, e), m in zip(ref, times, matched)]
    # what Whisper heard for each lyric word, when it differs ("Englewood" for "Inglewood"): the app
    # lets you pick, per word, your lyric or what was sung
    for i, j in align.pairs:
        raw = hyp[j][3] if len(hyp[j]) > 3 else hyp[j][0]
        a_, b_ = norm(ref[i][2]), norm(raw)
        # only a near-sounding word is a real alternative ("Englewood"); a pairing between unrelated
        # words is just the alignment filling a gap, and g-dropping ("chillin") is the same word
        if b_ and b_ != a_ and difflib.SequenceMatcher(a=a_, b=b_).ratio() >= 0.5 \
                and a_ + "g" != b_ and b_ + "g" != a_:
            words[i]["heard"] = raw.strip(" ,.!?-")
    skipped, extras = creative_changes(ref, hyp, times, matched, lines, align.pairs, env=_vocal_env(stems["vocals"]))
    for k in skipped:
        words[k]["skipped"] = True
        words[k].pop("heard", None)
    adlibs = find_adlibs(lines, words, hyp, duration)
    # an "extra" that is really a heard ad-lib is the ad-lib
    taken = [(w["start"], w["end"]) for w in adlibs]
    extras = [x for x in extras if not any(a - 0.1 <= x["start"] <= b + 0.1 for a, b in taken)]
    words = sorted(words + adlibs + extras, key=lambda w: (w["start"], 1 if w.get("adlib") or w.get("extra") else 0))
    old = json.load(open(a.out)) if os.path.exists(a.out) else {}
    old_words, old_resung = old.get("words"), old.get("resung")
    # keep your per-word "my lyric / what was sung" picks
    picks = {}
    for w in old_words or []:
        if w.get("use"):
            picks[(w["line"], w["index"], norm(w["word"])) if not w.get("extra") else ("x", round(w["start"], 1), norm(w["word"]))] = w["use"]
    for w in words:
        k = (w["line"], w["index"], norm(w["word"])) if not w.get("extra") else ("x", round(w["start"], 1), norm(w["word"]))
        if k in picks:
            w["use"] = picks[k]
    # words you locked by hand keep their timing (fa.py, extend_held and snapping leave them alone)
    words = carry_locks(old_words, words)
    sung = [m for k, m in enumerate(matched) if k not in skipped]
    rate = sum(sung) / max(1, len(sung))   # lyric words that were sung
    if skipped or extras:
        print(json.dumps({"event": "progress", "stage": "words", "overall": 0.8,
                          "message": f"The AI left out {len(skipped)} lyric words and added {len(extras)}"}), flush=True)
    out = dict(words=words, lines=lines, match_rate=round(rate, 3), duration=round(duration, 3), stems=stems,
               take=os.path.abspath(a.take))
    json.dump(out, open(a.out, "w"), indent=1)
    # Whisper only knows roughly where words are (often ~0.25 s early). Forced alignment of the
    # known lyrics, line by line, puts each word on its syllables. Needs PyTorch (fa.py).
    print(json.dumps({"event": "progress", "stage": "words", "overall": 0.85, "message": "Lining up every word"}), flush=True)
    for py in (os.path.join(HERE, "ACE-Step-1.5", ".venv", "bin", "python"), os.path.join(HERE, ".venv-fa", "bin", "python")):
        if os.path.exists(py):
            r = subprocess.run([py, os.path.join(HERE, "fa.py"), a.out], capture_output=True, text=True)
            if r.returncode != 0:
                print(json.dumps({"event": "progress", "stage": "words", "overall": 0.95,
                                  "message": "Fine alignment failed; using rough timing"}), flush=True)
            break
    extend_held(a.out)
    # backup vocals, echoes and ad-libs the first listen missed: listen again to only what is left over
    try:
        print(json.dumps({"event": "progress", "stage": "words", "overall": 0.9,
                          "message": "Listening again for backup and echo vocals"}), flush=True)
        nb = second_listen(a.out, stems["vocals"])
        if nb:
            print(json.dumps({"event": "progress", "stage": "words", "overall": 0.93,
                              "message": f"Found {nb} backup or echo word{'s' if nb != 1 else ''}"}), flush=True)
    except Exception as ex:  # noqa: BLE001 - an extra: the main words are already found
        print(json.dumps({"event": "progress", "stage": "words", "overall": 0.93,
                          "message": f"Couldn't listen again for backup vocals ({ex})"}), flush=True)
    # snap every word start onto the syllable onset it belongs to (the last few hundredths)
    vox = onsets = None
    try:
        vox, vsr = load_mono(stems["vocals"])
        onsets = vocal_onsets(vox, vsr)
        t = json.load(open(a.out))
        snap_starts(t["words"], onsets)
        t["words"].sort(key=lambda w: (w["start"], 1 if w.get("adlib") or w.get("extra") else 0))
        json.dump(t, open(a.out, "w"), indent=1)
    except Exception as ex:  # noqa: BLE001 - snapping is a refinement: keep the timing we have
        print(json.dumps({"event": "progress", "stage": "words", "overall": 0.96,
                          "message": f"Couldn't fine-tune the word starts; using the timing as found ({ex})"}), flush=True)
    if a.region and old_words:
        merge_region(a.out, old_words, *a.region, resung=old_resung)
    # how sure each word is, the note it's sung on, and the song's timing score
    t = json.load(open(a.out))
    if vox is not None and onsets is not None:
        try:
            finish_timing(t, vox, vsr, onsets)
        except Exception as ex:  # noqa: BLE001
            print(json.dumps({"event": "progress", "stage": "words", "overall": 0.97,
                              "message": f"Couldn't score the timing ({ex})"}), flush=True)
            timing_summary(t)
    else:
        timing_summary(t)
    json.dump(t, open(a.out, "w"), indent=1)
    # word numbers changed (ad-libs are in the list now): move existing word-edit layers over
    remap_layers(a.take, old_words, t["words"])
    print(json.dumps({"event": "done", "timing": a.out, "match_rate": round(rate, 3), "words": len(words),
                      "skipped": len(skipped), "extra": len(extras), "timing_score": t.get("timing_score"),
                      "sure": (t.get("timing_detail") or {}).get("sure")}), flush=True)


if __name__ == "__main__":
    main()
