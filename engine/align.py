"""Word timing for the word editor: when is each lyric word sung?

1. Split the take into stems with Demucs (MLX, MIT) so Whisper hears the vocal alone.
2. Run Whisper (mlx-whisper, large-v3-turbo) with word timestamps on the vocal stem.
3. Match Whisper's words to the *known* lyrics (sequence alignment on normalized words), so
   every lyric word gets a time even when Whisper mishears it; unmatched words are spread
   between their matched neighbours.

Output JSON: {"words": [{"line": i, "index": j, "word": "Woke", "start": 12.31, "end": 12.58,
              "matched": true}, ...], "lines": [...], "match_rate": 0.87, "stems": {...}}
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
    that was re-sung): words outside it stay exactly where they were, so edits there don't move."""
    t = json.load(open(path))
    new = t["words"]
    inside = lambda w: start - 0.05 <= w["start"] <= end + 0.05
    key = lambda w: (w["line"], w["index"])
    new_main = {key(w): w for w in new if not (w.get("adlib") or w.get("extra"))}
    out = []
    for w in old_words:
        if w.get("adlib") or w.get("extra"):
            if not inside(w):
                out.append(w)
            continue
        nw = new_main.get(key(w))
        out.append(nw if (inside(w) or (nw and inside(nw))) and nw else w)
    out += [w for w in new if (w.get("adlib") or w.get("extra")) and inside(w)]
    out.sort(key=lambda w: (w["start"], 1 if w.get("adlib") else 0))
    main = [w for w in out if not (w.get("adlib") or w.get("extra") or w.get("skipped"))]
    t["words"] = out
    t["match_rate"] = round(sum(1 for w in main if w.get("matched")) / max(1, len(main)), 3)
    # this part has been relearned: it's no longer an un-timed re-sung part
    t["resung"] = [r for r in (resung or []) if not (r[0] >= start - 0.5 and r[1] <= end + 0.5)] or None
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


def _whisper_words(path, offset=0.0):
    import ail_whisper
    if ail_whisper.enabled():
        res = ail_whisper.transcribe(path, words=True, no_speech_threshold=None,
                                     hallucination_silence_threshold=2.0)
    else:
        import mlx_whisper
        # no_speech_threshold=None: stock Whisper drops a whole 30 s window on rap/singing stems (no_speech>0.6 and
        # logprob<=-1); hallucination_silence_threshold skips real silence instead (needs word_timestamps)
        res = mlx_whisper.transcribe(path, path_or_hf_repo=WHISPER, language="en",
                                     word_timestamps=True, condition_on_previous_text=False,
                                     no_speech_threshold=None, hallucination_silence_threshold=2.0)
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
    if a.region and old_words:
        merge_region(a.out, old_words, *a.region, resung=old_resung)
    # word numbers changed (ad-libs are in the list now): move existing word-edit layers over
    remap_layers(a.take, old_words, json.load(open(a.out))["words"])
    print(json.dumps({"event": "done", "timing": a.out, "match_rate": round(rate, 3), "words": len(words),
                      "skipped": len(skipped), "extra": len(extras)}), flush=True)


if __name__ == "__main__":
    main()
