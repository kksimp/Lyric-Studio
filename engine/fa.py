"""Forced alignment of known lyrics (the WhisperX approach, run line by line).

Whisper finds roughly where each line is; then a CTC speech model (wav2vec2 base 960h, MIT
weights via torchaudio) aligns every letter of that line inside the window, which gives word
start/end times accurate to a few hundredths of a second.

Runs in the engine's PyTorch env:  ACE-Step-1.5/.venv/bin/python fa.py timing.json
(rewrites the timing file in place; keeps the old time for any word it can't align, and never
moves a word you locked by hand). Each word it places gets `ctc`: how clearly the model heard its
letters there (0..1), which align.py turns into the word's confidence.
"""
import json, re, sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import spell_number
import numpy as np
import torch, torchaudio
import torchaudio.functional as F

PAD = 0.6  # seconds of context around each line


def load_vocals(path):
    import wave
    with wave.open(path) as w:
        sr, ch, sw = w.getframerate(), w.getnchannels(), w.getsampwidth()
        a = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16 if sw == 2 else np.int32)
    a = a.astype(np.float32).reshape(-1, ch).mean(1) / (32768.0 if sw == 2 else 2 ** 31)
    return torchaudio.functional.resample(torch.from_numpy(a), sr, 16000), 16000


def _clean(word):
    """Letters the model knows; digits spelled out first ("808" -> eight oh eight) so numbers get
    aligned instead of keeping the rough timing."""
    return re.sub(r"[^A-Z']", "", re.sub(r"\d+", lambda m: " " + spell_number(m.group(0)) + " ", word).upper())


def align_window(model, lab, audio, sr, ws, we, idx, words):
    """Force-align the words idx (in order) inside [ws, we] s of the vocal. Returns
    {word index: (start, end, ctc)} for the words it could place; ctc is the mean probability of
    the word's letters (0..1, from torchaudio's per-token scores). Empty when it can't align."""
    clean = [_clean(words[i]["word"]) for i in idx]
    keep = [k for k, c in enumerate(clean) if c]
    if not keep or we - ws < 0.3:
        return {}
    tokens = []
    for k in keep:
        tokens += [lab[c] for c in clean[k]] + [lab["|"]]
    tokens = tokens[:-1]
    seg = audio[int(ws * sr):int(we * sr)]
    with torch.inference_mode():
        em, _ = model(seg.unsqueeze(0))
        em = torch.log_softmax(em, dim=-1)
    frames = em.shape[1]
    if frames < len(tokens) + 2:
        return {}
    try:
        ali, scores = F.forced_align(em, torch.tensor([tokens], dtype=torch.int32), blank=0)
    except Exception:
        return {}
    spans = F.merge_tokens(ali[0], scores[0].exp())
    sec = (we - ws) / frames
    # group letter spans into words (separator tokens are not emitted as spans)
    letters = [s for s in spans if s.token != lab["|"]]
    out, pos = {}, 0
    for k in keep:
        n_ch = len(clean[k])
        chunk = letters[pos:pos + n_ch]
        pos += n_ch
        if len(chunk) != n_ch:
            break
        sc = [float(getattr(c, "score", float("nan"))) for c in chunk]
        sc = [x for x in sc if x == x]
        out[idx[k]] = (round(ws + chunk[0].start * sec, 3), round(ws + chunk[-1].end * sec, 3),
                       round(sum(sc) / len(sc), 3) if sc else None)
    return out


def side_groups(words):
    """Runs of ad-libs (one per bracketed ad-lib) and of added words, as lists of word indices."""
    groups, cur = [], []
    for i in sorted((i for i, w in enumerate(words) if (w.get("adlib") or w.get("extra")) and not w.get("skipped")),
                    key=lambda i: words[i]["start"]):
        w = words[i]
        if cur:
            p = words[cur[-1]]
            same = (bool(p.get("adlib")) == bool(w.get("adlib")) and p["line"] == w["line"]
                    and (w["index"] > p["index"] if w.get("adlib") else w["index"] == p["index"] - 1)
                    and w["start"] - p["end"] < 1.0)
            if not same:
                groups.append(cur)
                cur = []
        cur.append(i)
    if cur:
        groups.append(cur)
    return groups


def main():
    path = sys.argv[1]
    t = json.load(open(path))
    words = t["words"]
    bundle = torchaudio.pipelines.WAV2VEC2_ASR_BASE_960H
    model = bundle.get_model().eval()
    labels = bundle.get_labels()           # ('-', '|', 'E', 'T', ...): '-' is blank, '|' word sep
    lab = {c: i for i, c in enumerate(labels)}
    audio, sr = load_vocals(t["stems"]["vocals"])
    total = len(audio) / sr
    for w in words:
        if not w.get("locked"):
            w.pop("ctc", None)             # set again below for every word this pass places

    def place(i, r):
        """Use an aligned time unless you locked the word by hand."""
        if not words[i].get("locked"):
            words[i]["start"], words[i]["end"] = r[0], r[1]
            if r[2] is not None:
                words[i]["ctc"] = r[2]

    by_line = {}
    for i, w in enumerate(words):
        if w.get("adlib") or w.get("extra") or w.get("skipped"):
            continue          # ad-libs and added words get their own pass below; skipped ones aren't sung
        by_line.setdefault(w["line"], []).append(i)
    lines = sorted(by_line)
    aligned = 0
    for n, li in enumerate(lines):
        idx = by_line[li]
        prev_end = words[by_line[lines[n - 1]][-1]]["end"] if n > 0 else 0.0
        next_start = words[by_line[lines[n + 1]][0]]["start"] if n + 1 < len(lines) else total
        ws = max(0.0, words[idx[0]]["start"] - PAD, (prev_end + words[idx[0]]["start"]) / 2 - 0.15)
        we = min(total, words[idx[-1]]["end"] + PAD, (words[idx[-1]]["end"] + next_start) / 2 + 0.15)
        for i, r in align_window(model, lab, audio, sr, ws, we, idx, words).items():
            place(i, r)
            aligned += 1
    # ad-libs and added words: the same fine pass, inside a window around their rough time. Their
    # rough time is a guess from the listener, so only accept a result that stays near it.
    main_idx = sorted((i for l in lines for i in by_line[l]), key=lambda i: words[i]["start"])
    for g in side_groups(words):
        try:
            ws = max(0.0, words[g[0]]["start"] - 0.35)
            we = min(total, max(words[i]["end"] for i in g) + 0.35)
            if words[g[0]].get("extra"):   # sung between lyric words: stay between them
                before = [words[i]["end"] for i in main_idx if words[i]["start"] < words[g[0]]["start"]]
                after = [words[i]["start"] for i in main_idx if words[i]["start"] > words[g[-1]]["start"]]
                ws = max(ws, before[-1] - 0.05) if before else ws
                we = min(we, after[0] + 0.05) if after else we
            for i, r in align_window(model, lab, audio, sr, ws, we, g, words).items():
                if abs(r[0] - words[i]["start"]) <= 0.4 and (r[2] is None or r[2] >= 0.1):
                    place(i, r)
                    aligned += 1
        except Exception:  # noqa: BLE001 - keep the rough timing for this group
            continue
    # trim silent edges: CTC hands leading/trailing silence to the first/last word of a line
    a = audio.numpy()
    hop = int(0.005 * sr)
    nfr = len(a) // hop
    env = 20 * np.log10(np.sqrt((a[: nfr * hop].reshape(nfr, hop) ** 2).mean(1)) + 1e-6)
    voiced = env > np.percentile(env, 95) - 30
    for w in words:
        if w.get("locked"):
            continue
        s0, e0 = int(w["start"] / 0.005), int(w["end"] / 0.005)
        if e0 - s0 < 4:
            continue
        v = np.where(voiced[s0:e0])[0]
        if len(v) and v[-1] - v[0] >= 6:
            w["start"] = round((s0 + v[0]) * 0.005, 3)
            w["end"] = round((s0 + v[-1] + 1) * 0.005, 3)
    # a line's first word can still swallow ad-libs right before it: cap it at 2.5x the
    # line's typical word length (pull its start later)
    for li, idx in by_line.items():
        if len(idx) < 3:
            continue
        lens = sorted(words[i]["end"] - words[i]["start"] for i in idx[1:])
        cap = max(0.35, 2.5 * lens[len(lens) // 2])
        f = words[idx[0]]
        if f["end"] - f["start"] > cap and not f.get("locked"):
            f["start"] = round(f["end"] - cap, 3)
    # order + minimum length (main words only; then keep the list sorted by start)
    main = [i for i, w in enumerate(words) if not (w.get("adlib") or w.get("extra") or w.get("skipped"))]
    for p_, i in zip(main, main[1:]):
        if words[i]["start"] <= words[p_]["start"] and not words[i].get("locked"):
            words[i]["start"] = round(words[p_]["start"] + 0.03, 3)
    words.sort(key=lambda w: (w["start"], 1 if w.get("adlib") or w.get("extra") else 0))
    for w in words:
        if not w.get("locked"):
            w["end"] = max(w["end"], round(w["start"] + 0.05, 3))
    t["words"] = words
    t["aligned"] = round(aligned / max(1, len(words)), 3)
    json.dump(t, open(path, "w"), indent=1)
    print(json.dumps({"event": "aligned", "words": aligned, "of": len(words)}))


if __name__ == "__main__":
    main()
