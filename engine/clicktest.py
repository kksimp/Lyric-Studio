"""Click test: hear whether the word timing is right.

  engine.py clicktest <take> --timing T.words.json --out X.wav [--start A --end B]

Writes the vocal alone with a short tick (about 2 kHz, 6 ms) at every word start the app shows. If
the timing is right, each tick lands exactly on the start of a word. Only numpy and the wave module.
"""
import argparse, json, os, sys, wave

import numpy as np

TICK_HZ = 2000.0
TICK_S = 0.006
TICK_LEVEL = 0.5


def read_wav(path):
    """(float32 samples (n, channels) in -1..1, sample rate). 16, 24 or 32 bit PCM."""
    with wave.open(path) as w:
        sr, ch, sw, n = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
        raw = w.readframes(n)
    if sw == 3:
        b = np.frombuffer(raw, np.uint8).reshape(-1, 3).astype(np.int32)
        a = b[:, 0] | (b[:, 1] << 8) | (b[:, 2] << 16)
        a = np.where(a >= 1 << 23, a - (1 << 24), a).astype(np.float32) / (1 << 23)
    elif sw == 4:
        a = np.frombuffer(raw, "<i4").astype(np.float32) / 2 ** 31
    else:
        a = np.frombuffer(raw, "<i2").astype(np.float32) / 32768
    return a.reshape(-1, ch), sr


def write_wav(path, x, sr):
    y = (np.clip(x, -1, 1) * 32767).astype("<i2")
    with wave.open(path, "wb") as w:
        w.setnchannels(y.shape[1])
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes(y.tobytes())


def shown_starts(timing):
    """Start times of the words the app shows (same rules as release.shown_words: a left-out
    lyric word only when you restored it, an added word unless you hid it)."""
    out = []
    for w in timing.get("words", []):
        use = w.get("use")
        if (w.get("skipped") and use != "lyric") or (w.get("extra") and use == "lyric"):
            continue
        out.append(float(w["start"]))
    return sorted(out)


def tick(sr):
    t = np.arange(int(TICK_S * sr)) / sr
    return (TICK_LEVEL * np.sin(2 * np.pi * TICK_HZ * t) * np.exp(-t / (TICK_S / 4))).astype(np.float32)


def click_track(vocal, sr, starts, a=0.0, b=None):
    """The vocal from a to b (s) at 70% level with a tick starting exactly at every start time
    inside it. Returns (audio, number of ticks)."""
    b = len(vocal) / sr if b is None else min(b, len(vocal) / sr)
    i0, i1 = max(0, int(round(a * sr))), max(0, int(round(b * sr)))
    out = vocal[i0:i1] * 0.7
    k = tick(sr)
    n = 0
    for s in starts:
        p = int(round(s * sr)) - i0
        if 0 <= p < len(out):
            m = min(len(k), len(out) - p)
            out[p:p + m] += k[:m, None]
            n += 1
    return out, n


def find_vocal(take, timing):
    """The current vocal: the track folder's vocals.wav, else the stem the timing was made from,
    else the take itself."""
    for p in ([os.path.join(timing["tracks"], "vocals.wav")] if timing.get("tracks") else []) + \
             [(timing.get("stems") or {}).get("vocals"), take]:
        if p and os.path.exists(p):
            return p
    return None


def main(argv=None):
    ap = argparse.ArgumentParser(prog="engine.py clicktest", description="the vocal with a tick at every word start")
    ap.add_argument("take")
    ap.add_argument("--timing", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--start", type=float, default=0.0)
    ap.add_argument("--end", type=float)
    a = ap.parse_args(argv)
    try:
        timing = json.load(open(a.timing))
    except (OSError, ValueError) as ex:
        print(json.dumps({"event": "error", "message": f"Couldn't read the word timing file: {ex}"}), flush=True)
        return 1
    vp = find_vocal(a.take, timing)
    if not vp:
        print(json.dumps({"event": "error", "message": "The vocal for this take isn't there. Use “Relearn words” first."}), flush=True)
        return 1
    try:
        x, sr = read_wav(vp)
    except (OSError, wave.Error, EOFError) as ex:
        print(json.dumps({"event": "error", "message": f"Couldn't read the vocal: {ex}"}), flush=True)
        return 1
    if a.end is not None and a.end <= a.start:
        print(json.dumps({"event": "error", "message": "The end of the stretch has to be after its start."}), flush=True)
        return 1
    out, n = click_track(x, sr, shown_starts(timing), a.start, a.end)
    write_wav(a.out, out, sr)
    print(json.dumps({"event": "done", "wav": a.out, "ticks": n, "start": round(a.start, 3),
                      "end": round(a.start + len(out) / sr, 3), "vocal": vp}), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
