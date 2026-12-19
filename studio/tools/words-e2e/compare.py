#!/usr/bin/env python3
"""Compares two word timing files (Python's, then the AIL port's); prints the differences."""
import json, sys

py, ail = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
bad = 0
KEYS = ("line", "index", "word", "start", "end", "matched", "adlib", "extra", "skipped", "locked", "snapped",
        "backing", "wide", "echo", "heard", "use", "conf")


def show(w):
    return {k: w.get(k) for k in KEYS if w.get(k) not in (None, False)}


if len(py["words"]) != len(ail["words"]):
    print(f"word count: Python {len(py['words'])}, AIL {len(ail['words'])}")
    bad += 1
for i, (a, b) in enumerate(zip(py["words"], ail["words"])):
    for k in KEYS:
        va, vb = a.get(k), b.get(k)
        same = abs(va - vb) <= 0.0015 if isinstance(va, float) and isinstance(vb, (int, float)) else (va or None) == (vb or None)
        if not same:
            print(f"word {i} {k}: Python {va!r}, AIL {vb!r}\n  Python {show(a)}\n  AIL    {show(b)}")
            bad += 1
            break
    na, nb = a.get("note"), b.get("note")
    if (na is None) != (nb is None) or (na is not None and abs(na - nb) > 0.01):
        print(f"word {i} note: Python {na}, AIL {nb}")
        bad += 1
for k in ("lines", "match_rate", "duration", "timing_score", "timing_detail", "backing"):
    if py.get(k) != ail.get(k):
        print(f"{k}: Python {py.get(k)!r}, AIL {ail.get(k)!r}")
        bad += 1
last = lambda p: json.loads(open(p).read().strip().splitlines()[-1])
dp, da = last(sys.argv[3]), last(sys.argv[4])
for k in ("match_rate", "words", "skipped", "extra", "timing_score", "sure"):
    if dp.get(k) != da.get(k):
        print(f"done.{k}: Python {dp.get(k)!r}, AIL {da.get(k)!r}")
        bad += 1
print("all match" if not bad else f"{bad} differences", f"({len(py['words'])} words)")
sys.exit(1 if bad else 0)
