"""Word edits: stretch, shorten or move sung words, keeping the beat untouched.

Input: the take's timing JSON (from align.py) and the edited word times (same words, new
start/end). The app does the "ripple" (a longer word pushes the rest of its line later and
eats into the pause before the next line), so the engine only has to warp time:

  * anchors old_time -> new_time at every word start/end (plus song start/end)
  * each stretch of the vocal stem between anchors is time-stretched (ffmpeg atempo keeps pitch)
  * in each edited spot: original mix - original vocal + warped vocal (the beat stays the
    original audio); one small window per cluster of changed words
  * everywhere else the original take is kept as-is; short crossfades at the joins

Writes the edited take plus its updated timing JSON (no re-alignment needed).
"""
import json, os, subprocess, tempfile, wave

import numpy as np

SR = 44100  # Demucs stems are 44.1 kHz
JOIN = 0.012  # crossfade between warped pieces (s)


def _read(path):
    with wave.open(path) as w:
        sr, ch, n, sw = w.getframerate(), w.getnchannels(), w.getnframes(), w.getsampwidth()
        raw = w.readframes(n)
    if sw == 2:
        a = np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768
    elif sw == 4:
        a = np.frombuffer(raw, dtype="<i4").astype(np.float32) / 2 ** 31
    else:
        raise ValueError(f"unsupported sample width {sw}")
    return a.reshape(-1, ch), sr


def _write(path, x, sr):
    pcm = (np.clip(x, -1, 1) * 32767).astype("<i2")
    with wave.open(path, "wb") as w:
        w.setnchannels(x.shape[1])
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes(pcm.tobytes())


def _ffmpeg():
    for p in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "ffmpeg"):
        if p == "ffmpeg" or os.path.exists(p):
            return p


def _stretch(seg, ratio, sr, tmp):
    """Time-stretch `seg` so it lasts `ratio` times as long (pitch kept)."""
    if abs(ratio - 1) < 1e-3 or len(seg) < 64:
        n = max(1, int(round(len(seg) * ratio)))
        return seg if n == len(seg) else np.interp(np.linspace(0, len(seg) - 1, n), np.arange(len(seg)), seg.T[0])[:, None].repeat(seg.shape[1], 1)
    src, dst = os.path.join(tmp, "s.wav"), os.path.join(tmp, "d.wav")
    _write(src, seg, sr)
    tempo = 1 / ratio  # atempo speeds up by `tempo`; chain for factors outside 0.5..2
    chain = []
    while tempo < 0.5:
        chain.append("atempo=0.5"); tempo /= 0.5
    while tempo > 2.0:
        chain.append("atempo=2.0"); tempo /= 2.0
    chain.append(f"atempo={tempo:.6f}")
    subprocess.run([_ffmpeg(), "-y", "-loglevel", "error", "-i", src, "-af", ",".join(chain), dst], check=True)
    out, _ = _read(dst)
    want = int(round(len(seg) * ratio))
    if len(out) < want:
        out = np.vstack([out, np.zeros((want - len(out), out.shape[1]), np.float32)])
    return out[:want]


def warp(vocals, sr, anchors):
    """anchors: sorted [(old_t, new_t)] covering 0..end. Returns the warped vocal."""
    tmp = tempfile.mkdtemp()
    pieces = []
    for (o0, n0), (o1, n1) in zip(anchors, anchors[1:]):
        a, b = int(round(o0 * sr)), int(round(o1 * sr))
        seg = vocals[a:b]
        dur_old, dur_new = o1 - o0, n1 - n0
        if dur_old <= 0 or len(seg) == 0:
            if dur_new > 0:  # a gap opened from nothing: silence
                pieces.append(np.zeros((int(round(dur_new * sr)), vocals.shape[1]), np.float32))
            continue
        ratio = dur_new / dur_old
        pieces.append(_stretch(seg, ratio, sr, tmp) if dur_new > 0 else seg[:0])
    # join with tiny crossfades
    k = int(JOIN * sr)
    out = pieces[0] if pieces else vocals[:0]
    for p in pieces[1:]:
        if len(out) > k and len(p) > k:
            fade = np.linspace(0, 1, k, dtype=np.float32)[:, None]
            head = out[:-k]
            mid = out[-k:] * (1 - fade) + p[:k] * fade
            out = np.vstack([head, mid, p[k:]])
        else:
            out = np.vstack([out, p])
    return out


def main():
    import argparse
    ap = argparse.ArgumentParser()
    ap.add_argument("timing", help="timing JSON of the take (align.py output)")
    ap.add_argument("--edits", required=True, help='JSON: [{"i": word_index, "start": s, "end": e}, ...]')
    ap.add_argument("--out", required=True, help="edited take (.wav)")
    ap.add_argument("--vocal-out", help="also write the warped vocal stem here (for vocal effects)")
    a = ap.parse_args()

    t = json.load(open(a.timing))
    words = t["words"]
    edits = {e["i"]: (float(e["start"]), float(e["end"])) for e in json.load(open(a.edits))}
    new = [edits.get(i, (w["start"], w["end"])) for i, w in enumerate(words)]

    stems = t["stems"]
    vocals, sr = _read(stems["vocals"])
    total = len(vocals) / sr

    changed = [i for i, w in enumerate(words) if abs(new[i][0] - w["start"]) > 1e-3 or abs(new[i][1] - w["end"]) > 1e-3]
    if not changed:
        print(json.dumps({"event": "error", "message": "No word was changed."}))
        return 1
    # anchors at every word boundary, plus the song edges
    anch = [(0.0, 0.0)]
    for w, (s, e) in zip(words, new):
        anch += [(w["start"], s), (w["end"], e)]
    anch.append((total, total))
    # keep strictly increasing old times; new times must be non-decreasing
    clean = []
    for o, n in sorted(anch):
        if clean and o <= clean[-1][0] + 1e-4:
            continue
        n = max(n, clean[-1][1]) if clean else n
        clean.append((o, n))
    if abs(clean[-1][1] - total) > 0.02:
        print(json.dumps({"event": "error", "message": "The edit pushes words past the end of the song."}))
        return 1
    v2 = warp(vocals, sr, clean)

    orig, osr = _read(t["take"]) if t["take"].endswith(".wav") else (None, None)
    if orig is None or osr != sr:
        tmp = tempfile.mkdtemp()
        conv = os.path.join(tmp, "orig.wav")
        subprocess.run([_ffmpeg(), "-y", "-loglevel", "error", "-i", t["take"], "-ar", str(sr), "-ac", "2", conv], check=True)
        orig, _ = _read(conv)
    n = min(len(v2), len(vocals), len(orig))
    # Keep the original mix and only swap the vocal: orig - old vocal + warped vocal. The beat in
    # the edited spot stays the original audio (summing the separated instrument stems loses detail).
    remix = orig[:n] - vocals[:n] + v2[:n]

    # One small window per cluster of changed words (+0.4 s margin, 60 ms crossfades): two edits
    # far apart must not turn everything between them into a re-mix.
    spans = sorted((min(words[i]["start"], new[i][0]) - 0.4, max(words[i]["end"], new[i][1]) + 0.4) for i in changed)
    windows = []
    for s0, s1 in spans:
        if windows and s0 <= windows[-1][1] + 1.0:
            windows[-1] = (windows[-1][0], max(windows[-1][1], s1))
        else:
            windows.append((s0, s1))
    windows = [(max(0.0, a), min(n / sr, b)) for a, b in windows]
    out = orig.copy()
    xf = int(0.06 * sr)
    fade = np.linspace(0, 1, xf, dtype=np.float32)[:, None]
    for w0, w1 in windows:
        a0, a1 = int(w0 * sr), min(int(w1 * sr), n)
        if a1 - a0 < 2 * xf:
            continue
        seg = remix[a0:a1].copy()
        seg[:xf] = out[a0:a0 + xf] * (1 - fade) + seg[:xf] * fade
        seg[-xf:] = seg[-xf:] * fade[::-1] + out[a1 - xf:a1] * (1 - fade[::-1])
        out[a0:a1] = seg
    _write(a.out, out, sr)
    if a.vocal_out:
        _write(a.vocal_out, v2[:n], sr)
    w0, w1 = windows[0][0], windows[-1][1]

    # timing for the new take: same words, new times
    t2 = dict(t)
    t2["words"] = [dict(w, start=round(s, 3), end=round(e, 3)) for w, (s, e) in zip(words, new)]
    t2["take"] = os.path.abspath(a.out)
    t2.pop("stems", None)  # stems belong to the old take; re-split if edited again
    timing_out = os.path.splitext(a.out)[0] + ".words.json"
    json.dump(t2, open(timing_out, "w"), indent=1)
    print(json.dumps({"event": "done", "wav": a.out, "timing": timing_out,
                      "start": round(w0, 3), "end": round(w1, 3), "changed": len(changed),
                      "regions": [[round(x, 3), round(y, 3)] for x, y in windows]}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
