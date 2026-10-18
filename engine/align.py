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
        for j, w in enumerate(w for w in main.split() if norm(w)):
            out.append((li, j, w))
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
    main = sorted((w for w in t["words"] if not w.get("adlib")), key=lambda w: w["start"])
    changed = 0
    for k, w in enumerate(main):
        nxt = main[k + 1]["start"] if k + 1 < len(main) else t.get("duration", n / sr)
        if nxt - w["end"] < 0.15:
            continue
        se = vocalfx.sung_end(v, sr, w["start"], w["end"], limit=nxt - 0.02, max_hold=max_hold)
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
    new_main = {key(w): w for w in new if not w.get("adlib")}
    out = []
    for w in old_words:
        if w.get("adlib"):
            if not inside(w):
                out.append(w)
            continue
        nw = new_main.get(key(w))
        out.append(nw if (inside(w) or (nw and inside(nw))) and nw else w)
    out += [w for w in new if w.get("adlib") and inside(w)]
    out.sort(key=lambda w: (w["start"], 1 if w.get("adlib") else 0))
    main = [w for w in out if not w.get("adlib")]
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
        try:                                                    # a reader never sees half-written stems
            subprocess.run([demucs, "-n", "htdemucs", "-b", "1", "--seed", "0", "-o", work, take],  # fixed seed: same stems every run
                           check=True, capture_output=True)
            made = os.path.join(work, os.path.splitext(os.path.basename(take))[0])
            if os.path.isdir(stem_dir):
                shutil.rmtree(stem_dir)
            os.replace(made, stem_dir)
        finally:
            shutil.rmtree(work, ignore_errors=True)
    return {s: os.path.join(stem_dir, f"{s}.wav") for s in ("vocals", "drums", "bass", "other")}


def _whisper_words(path, offset=0.0):
    import mlx_whisper
    res = mlx_whisper.transcribe(path, path_or_hf_repo=WHISPER, language="en",
                                 word_timestamps=True, condition_on_previous_text=False)
    words = []
    for seg in res.get("segments", []):
        for w in seg.get("words", []):
            if norm(w["word"]):
                words.append((norm(w["word"]), float(w["start"]) + offset, float(w["end"]) + offset))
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
    edges = [0.0] + [t for _, a, b in words for t in (a, b)] + [len(x) / sr]
    stamps = sorted(edges)
    gaps = []
    for a, b in zip(stamps[:-1], stamps[1:]):
        if b - a < min_gap:
            continue
        i0, i1 = int(a / 0.25), int(b / 0.25)
        if i1 > i0 and loud[i0:i1].mean() > 0.5:
            gaps.append((a, b))
    return gaps, sr, x


def transcribe(vocals):
    words = _whisper_words(vocals)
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
    b = [w for w, _, _ in hyp]
    times = [None] * len(ref)
    good = [False] * len(ref)
    for i, j in _global_align(a, b):
        if _similar(a[i], b[j]):
            times[i] = (hyp[j][1], hyp[j][2])
            good[i] = True
    # a substituted word squeezed between two matched neighbours keeps Whisper's timing too
    for i, j in _global_align(a, b):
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
    # Words are sung in order: never let a word start before the one before it.
    for k in range(1, len(times)):
        s, e = times[k]
        s = max(s, times[k - 1][0] + 0.01)
        times[k] = (s, max(e, s + 0.05))
    return times, matched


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
    hyp = transcribe(stems["vocals"])
    import wave
    with wave.open(stems["vocals"]) as w:
        duration = w.getnframes() / w.getframerate()
    times, matched = align(ref, hyp, duration)
    words = [dict(line=l, index=j, word=w, start=round(s, 3), end=round(e, 3), matched=m)
             for (l, j, w), (s, e), m in zip(ref, times, matched)]
    adlibs = find_adlibs(lines, words, hyp, duration)
    words = sorted(words + adlibs, key=lambda w: (w["start"], 1 if w.get("adlib") else 0))
    old = json.load(open(a.out)) if os.path.exists(a.out) else {}
    old_words, old_resung = old.get("words"), old.get("resung")
    rate = sum(matched) / max(1, len(matched))   # main lyric words only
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
    print(json.dumps({"event": "done", "timing": a.out, "match_rate": round(rate, 3), "words": len(words)}), flush=True)


if __name__ == "__main__":
    main()
