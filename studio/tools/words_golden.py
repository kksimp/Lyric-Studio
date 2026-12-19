#!/usr/bin/env python3
"""Writes src/words/testdata/golden.json: the Python engine's answers for the word timing
functions that studio/src/words/ ports, on fixed and seeded random inputs. The AIL tests in
src/words/golden.ail compare against it.

    python3 tools/words_golden.py [REV]     (from studio/; REV defaults to the ported commit)

Needs numpy. The engine files are read from git at REV, so the working tree doesn't matter.
"""
import json, os, random, subprocess, sys, tempfile

import numpy as np

REV = sys.argv[1] if len(sys.argv) > 1 else "8461078"
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "src", "words", "testdata", "golden.json")

eng = tempfile.mkdtemp(prefix="engine-")
for name in ("align", "tracks", "resing", "wordedit", "common", "guard", "vocalfx"):
    src = subprocess.run(["git", "show", f"{REV}:engine/{name}.py"], capture_output=True, text=True, check=True,
                         cwd=HERE).stdout
    open(os.path.join(eng, name + ".py"), "w").write(src)
sys.path.insert(0, eng)
import align, resing, tracks, wordedit, common  # noqa: E402

rng = random.Random(16)
nrng = np.random.default_rng(16)
cases = []


def case(fn, inp, out):
    cases.append({"fn": fn, "in": inp, "out": out})


def f(x):
    return float(x)


def q(a):
    """Inputs rounded to 5 decimals before use, so the file stays small and both sides see the same numbers."""
    return np.round(np.asarray(a, np.float64), 5)


# --- text -----------------------------------------------------------------------------------
LYRICS = [
    "[Verse 1]\nTook her to the O (I took her to the O)\nJ-J-J-Just like that x2\n\n[Chorus]\nWe up, we up [x2]\n",
    "Don’t stop, 808s and heartbreak\n(yeah)\n  spaced   out words  \n[Outro]\nlast line (ooh ooh) here",
    "I-I-I can't (uh) stop\nno-no way\nUh uh uh uh\n×3 times x10x\n",
]
for t in LYRICS:
    ref, lines = align.lyric_words(t)
    case("lyric_words", {"text": t}, {"words": [[l, j, w] for l, j, w in ref], "lines": lines,
                                      "stutters": sorted(align.stutter_prefixes(ref)),
                                      "adlibs": [[l, ws] for l, ws in align.adlib_groups(lines)]})
for w in ["Don’t", "808", "J-J-Just", "a-b", "rock-n-roll", "x-x", "I-I", "HEY!!", "co-op"]:
    case("word", {"w": w}, {"norm": align.norm(w), "parts": align._stutter_parts(w),
                            "spell": common.spell_number("".join(c for c in w if c.isdigit())) if any(c.isdigit() for c in w) else ""})
for s in ["21", "808", "007", "100", "1999", "2000", "2024", "12345", "5", "40", "110", "1005"]:
    case("spell", {"s": s}, {"out": common.spell_number(s)})

# --- difflib ratio and similar -----------------------------------------------------------------
VOCAB = ["took", "her", "to", "the", "o", "we", "up", "chillin", "chilling", "pulling", "pullin", "scene", "seen",
         "egg", "nog", "eggnog", "tonight", "tonite", "yeah", "i", "a", "inglewood", "englewood", "just", "j"]
for _ in range(40):
    a, b = rng.choice(VOCAB), rng.choice(VOCAB)
    case("similar", {"a": a, "b": b}, {"similar": align._similar(a, b),
                                       "ratio": __import__("difflib").SequenceMatcher(a=a, b=b).ratio()})

# --- matching ----------------------------------------------------------------------------------
def heard_from(ref, seed):
    r = random.Random(seed)
    t, hyp = 0.3, []
    for (_, _, w) in ref:
        t += r.uniform(0.05, 0.4)
        d = r.uniform(0.1, 0.45)
        x = r.random()
        n = align.norm(w)
        if x < 0.12:
            t += d
            continue                                  # not heard
        if x < 0.22:
            n = r.choice(VOCAB)                       # misheard
        if x > 0.94:
            hyp.append((r.choice(VOCAB), t, t + 0.2, "Extra"))   # an added word
            t += 0.25
        if n:
            hyp.append((n, round(t, 3), round(t + d, 3), w))
        t += d
    return hyp


for k, text in enumerate(LYRICS * 3):
    ref, lines = align.lyric_words(text)
    hyp = heard_from(ref, 100 + k)
    pre = align.stutter_prefixes(ref)
    hyp2 = align.split_stutters([h + ("JJJust",) if False else h for h in hyp + [("jjjust", 0.1, 0.25, "JJJust")]], pre)
    hyp2.sort(key=lambda h: h[1])
    duration = (hyp2[-1][2] if hyp2 else 1.0) + 2.0
    align.align.stutters = pre
    times, matched = align.align(ref, hyp2, duration)
    env = [f(v) for v in q(nrng.normal(-30, 12, int(duration / 0.01)))]
    skipped, extras = align.creative_changes(ref, hyp2, times, matched, lines, align.align.pairs, env=np.array(env))
    words = [dict(line=l, index=j, word=w, start=round(s, 3), end=round(e, 3), matched=m)
             for (l, j, w), (s, e), m in zip(ref, times, matched)]
    adl = align.find_adlibs(lines, words, hyp2, duration)
    case("match", {"text": text, "hyp": [list(h) for h in hyp2], "duration": duration, "env": env},
         {"pairs": [list(p) for p in align.align.pairs], "times": [[f(s), f(e)] for s, e in times], "good": matched,
          "skipped": sorted(skipped), "extras": extras, "adlibs": adl})

# --- exact timing ---------------------------------------------------------------------------------
def rand_words(r, n, t0=0.5):
    out, t = [], t0
    for i in range(n):
        t += r.uniform(0.02, 0.3)
        d = r.uniform(0.06, 0.5)
        w = dict(line=i // 5, index=i % 5, word=r.choice(VOCAB), start=round(t, 3), end=round(t + d, 3),
                 matched=r.random() < 0.8)
        if r.random() < 0.1:
            w["locked"] = True
        if r.random() < 0.1:
            w["adlib"] = True
        if r.random() < 0.05:
            w["skipped"] = True
        if r.random() < 0.6:
            w["ctc"] = round(r.random(), 3)
        out.append(w)
        t += d
    return out


for k in range(6):
    r = random.Random(200 + k)
    ws = rand_words(r, 30)
    ons = sorted(round(w["start"] + r.uniform(-0.08, 0.08), 3) for w in ws if r.random() < 0.8)
    before = json.loads(json.dumps(ws))
    moved = align.snap_starts(ws, ons)
    confs = [align.word_confidence(w, align.onset_distance(w["start"], ons)) for w in ws]
    t = {"words": [dict(w, conf=c) for w, c in zip(ws, confs)]}
    align.timing_summary(t, ons)
    case("snap", {"words": before, "onsets": ons}, {"moved": moved, "words": ws, "conf": confs,
                                                     "timing_score": t["timing_score"], "detail": t["timing_detail"]})
    old = json.loads(json.dumps(before))
    new = json.loads(json.dumps(before))
    for w in new:
        w.pop("locked", None)
        w["start"] = round(w["start"] + r.uniform(-0.2, 0.2), 3)
    if new:
        new.pop(r.randrange(len(new)))
    case("carry_locks", {"old": old, "new": new}, {"out": align.carry_locks(old, json.loads(json.dumps(new)))})

# onset picking on a synthetic strength curve
for k in range(3):
    n = 2000
    s = q(nrng.random(n) * 0.2)
    for j in nrng.integers(10, n - 10, 40):
        s[j] += nrng.uniform(0.5, 1.5)
    s = q(s)
    db = q(nrng.normal(-20, 10, n))
    picked = align.pick_onsets(s, db, 0.032)
    case("pick_onsets", {"s": [f(v) for v in s], "db": [f(v) for v in db]}, {"out": [f(v) for v in picked]})
    sr = 8000
    x = (nrng.normal(0, 0.01, sr)).astype(np.float64)
    hits = sorted(nrng.uniform(0.1, 0.85, 4))
    for h in hits:
        a = int(h * sr)
        x[a:a + 800] += np.sin(np.arange(800) * 0.3) * np.exp(-np.arange(800) / 300)
    x = q(x)
    ref_on = align.refine_onsets(x, sr, np.array(hits) + 0.005)
    case("refine_onsets", {"x": [f(v) for v in x], "sr": sr, "on": [f(v) for v in np.array(hits) + 0.005]},
         {"out": [f(v) for v in ref_on]})

# backing vocals
for k in range(4):
    r = random.Random(300 + k)
    ws = rand_words(r, 25)
    for w in ws:
        w.pop("locked", None)
    lines = [" ".join(w["word"] for w in ws[i:i + 5]) + " (yeah uh)" for i in range(0, 25, 5)]
    dur = ws[-1]["end"] + 3
    env = [f(v) for v in q(nrng.normal(-25, 15, int(dur / 0.01)))]
    st = align.uncovered_stretches(np.array(env), ws)
    heard = []
    t = 0.3
    while t < dur:
        tok = r.choice(VOCAB + ["yeah", "uh", "ooh", "skrrt", "the", "and"])
        heard.append((tok, round(t, 3), round(t + r.uniform(0.05, 0.9), 3), tok.title() + r.choice(["", ",", "!"])))
        t += r.uniform(0.1, 0.8)
    lab = align.label_backing(heard, st, ws, lines)
    wide = align.label_backing(heard, [], ws, lines, wide=True)
    case("backing", {"words": ws, "lines": lines, "env": env, "heard": [list(h) for h in heard]},
         {"stretches": [list(s) for s in st], "label": lab, "wide": wide,
          "faint": align.drop_faint(lab, np.array(env), ws), "faint75": align.drop_faint(wide, np.array(env), ws, peak=False),
          "syll": [align.syllable_onsets(np.array(env), w["start"], w["end"] + 0.5) for w in ws]})

# --- re-sing ----------------------------------------------------------------------------------
for k in range(30):
    r = random.Random(400 + k)
    ref = [r.choice(VOCAB) for _ in range(r.randint(1, 8))]
    heard = [w if r.random() < 0.7 else r.choice(VOCAB) for w in ref]
    if r.random() < 0.3 and len(heard) > 1:
        heard[0:2] = [heard[0] + heard[1]]
    if r.random() < 0.3:
        heard.insert(r.randrange(len(heard) + 1), r.choice(VOCAB))
    sc, right = resing.score_line(ref, heard)
    case("score_line", {"ref": ref, "heard": heard}, {"score": sc, "right": right})
case("ref_words", {"text": "Took [x2] her (to the) O, don't!"}, {"out": resing.ref_words("Took [x2] her (to the) O, don't!")})
for k in range(5):
    r = random.Random(500 + k)
    ws = rand_words(r, 20)
    lines = [f"line {i}" for i in range(4)]
    li = r.randrange(4)
    try:
        reg = list(resing.line_region({"words": ws}, li, ws[-1]["end"] + 1))
    except ValueError:
        reg = None
    a, b = ws[3]["start"], ws[9]["end"]
    case("line_region", {"words": ws, "line": li, "total": ws[-1]["end"] + 1, "lines": lines, "a": a, "b": b},
         {"region": reg, "lyrics": resing.window_lyrics({"words": ws, "lines": lines}, a, b)})
sr = 1000
mix = q(nrng.uniform(-0.6, 0.6, (3000, 2)))
old = q(nrng.uniform(-0.3, 0.3, (3000, 2)))
new = q(nrng.uniform(-0.9, 0.9, (3000, 2)))
out, gain = resing.swap_vocal(mix, old, new, 500, 2200, sr)
case("swap_vocal", {"mix": mix.T.tolist(), "old": old.T.tolist(), "new": new.T.tolist(), "a": 500, "b": 2200, "sr": sr},
     {"out": out.T.tolist(), "gain": gain})

# --- word edits -------------------------------------------------------------------------------
for k in range(4):
    r = random.Random(600 + k)
    ws = rand_words(r, 12)
    total = ws[-1]["end"] + 1.0
    edits = {}
    for i in r.sample(range(12), 3):
        s = ws[i]["start"] + r.uniform(-0.1, 0.1)
        edits[i] = (round(s, 3), round(s + r.uniform(0.1, 0.6), 3))
    new = [edits.get(i, (w["start"], w["end"])) for i, w in enumerate(ws)]
    anch = [(0.0, 0.0)]
    for w, (s, e) in zip(ws, new):
        anch += [(w["start"], s), (w["end"], e)]
    anch.append((total, total))
    clean = []
    for o, n in sorted(anch):
        if clean and o <= clean[-1][0] + 1e-4:
            continue
        n = max(n, clean[-1][1]) if clean else n
        clean.append((o, n))
    ok = abs(clean[-1][1] - total) <= 0.02
    changed = [i for i, w in enumerate(ws) if abs(new[i][0] - w["start"]) > 1e-3 or abs(new[i][1] - w["end"]) > 1e-3]
    spans = sorted((min(ws[i]["start"], new[i][0]) - 0.4, max(ws[i]["end"], new[i][1]) + 0.4) for i in changed)
    windows = []
    for s0, s1 in spans:
        if windows and s0 <= windows[-1][1] + 1.0:
            windows[-1] = (windows[-1][0], max(windows[-1][1], s1))
        else:
            windows.append((s0, s1))
    windows = [(max(0.0, a), min(total, b)) for a, b in windows]
    case("wordedit", {"words": ws, "edits": [{"i": i, "start": s, "end": e} for i, (s, e) in edits.items()], "total": total},
         {"anchors": [list(x) for x in clean] if ok else None, "changed": changed, "windows": [list(x) for x in windows]})
# warp with unchanged lengths only (stretching is ffmpeg's)
v = q(nrng.uniform(-0.5, 0.5, (4000, 1)))
anchors = [(0.0, 0.0), (0.03, 0.05), (1.0, 1.02), (1.05, 1.05), (2.0, 2.0), (2.04, 2.06), (3.94, 3.96), (4.0, 4.0)]   # stretched pieces under 64 samples
case("warp", {"v": v[:, 0].tolist(), "sr": 1000, "anchors": anchors},
     {"out": wordedit.warp(v, 1000, anchors)[:, 0].tolist()})

# --- tracks ------------------------------------------------------------------------------------
for k in range(3):
    f0 = []
    for _ in range(40):
        hz = nrng.choice([0.0, 110.0, 220.0, 146.8, 98.0])
        f0 += [float(hz * 2 ** (nrng.normal(0, 0.01)) if hz else 0.0) for _ in range(int(nrng.integers(1, 15)))]
    voiced = [bool(nrng.random() < 0.9) for _ in f0]
    case("notes", {"f0": f0, "voiced": voiced},
         {"whole": tracks.notes_from_f0(f0, 0.02, t0=0.05, tol=0.6, min_len=0.08, voiced=np.array(voiced)),
          "tenth": tracks.notes_from_f0(f0, 0.01, t0=0.032, tol=0.7, min_len=0.06, digits=1)})
x = q(nrng.normal(0, 0.1, 8000) * np.repeat(nrng.uniform(0, 1, 40), 200))
case("envelope", {"x": x.tolist(), "sr": 1000}, {"env": [f(v) for v in tracks.envelope(x, 1000)],
                                                  "gate": tracks._gate(x, 1000, 0.01, 790, -30.0).tolist(),
                                                  "slide": tracks._slide_max(x[:500], 6).tolist(),
                                                  "trail": tracks._trail_max(x[:500], 5).tolist()})
# bass pitch from a low-passed signal (the band-pass is std.audio.fft's)
sr = 4000
t = np.arange(sr * 2) / sr
low = (0.5 * np.sin(2 * np.pi * 55 * t) * (t < 1) + 0.4 * np.sin(2 * np.pi * 82.4 * t) * (t >= 1.1)).astype(np.float32)
low += nrng.normal(0, 0.003, len(low)).astype(np.float32)
mono = q(tracks._bands(low, sr, [(None, 400)])[0])
orig = tracks._bands
tracks._bands = lambda x, sr, edges: [mono]
case("bass_f0", {"low": [f(v) for v in mono], "raw": [f(v) for v in q(low)], "sr": sr},
     {"f0": [f(v) for v in tracks.bass_f0(low, sr)],
      "notes": tracks.bass_notes(q(low), sr)})
tracks._bands = orig
# drum hits from band signals
sr = 4000
n = sr * 2
low = nrng.normal(0, 0.002, n)
mid = nrng.normal(0, 0.002, n)
up = nrng.normal(0, 0.002, n)
high = nrng.normal(0, 0.002, n)
for j, t0 in enumerate(np.arange(0.2, 1.8, 0.2)):
    a = int(t0 * sr)
    m = np.arange(1200)
    if j % 4 == 0:
        low[a:a + 1200] += 0.8 * np.sin(m * 0.05) * np.exp(-m / 400)
    elif j % 4 == 2:
        mid[a:a + 1200] += 0.5 * nrng.normal(0, 1, 1200) * np.exp(-m / 200)
        up[a:a + 1200] += 0.3 * nrng.normal(0, 1, 1200) * np.exp(-m / 200)
    else:
        high[a:a + 400] += 0.3 * nrng.normal(0, 1, 400) * np.exp(-np.arange(400) / 60)
bands = [q(low), q(mid), q(up), q(high)]
orig = tracks._bands
tracks._bands = lambda x, sr, edges: bands
hits = tracks.drum_hits(np.zeros(n, np.float32), sr)
tracks._bands = orig
case("drums", {"bands": [b.tolist() for b in bands], "sr": sr}, {"hits": hits})
take = q(nrng.uniform(-0.5, 0.5, (300, 2)))
stems = {k: q(nrng.uniform(-0.2, 0.2, (280 + 10 * i, 2))) for i, k in enumerate(("vocals", "drums", "bass", "other"))}
fit, res = tracks.fold_leftover(take, stems)
stems2 = {k: (v[:300] * 0.9) for k, v in fit.items()}
case("fold", {"take": take.T.tolist(), "stems": [stems[k].T.tolist() for k in ("vocals", "drums", "bass", "other")]},
     {"other": fit["other"].T.tolist(), "residual": res, "residual2": tracks.residual_db(take, stems2)})

json.dump({"rev": REV, "cases": cases}, open(OUT, "w"))
print(f"{len(cases)} cases -> {os.path.relpath(OUT)}")
