"""Fast unit checks (no models, synthetic audio). Run: .venv-llm/bin/python tests/test_units.py"""
import json, os, sys, tempfile

import numpy as np

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
import engine, release, songfx, wordedit  # noqa: E402

results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS " if ok else "FAIL ") + name + ("  " + detail if detail else ""), flush=True)


sr = 44100
rng = np.random.default_rng(0)
v = (rng.standard_normal((sr * 60, 2)) * 0.1).astype(np.float32)

# warp: many joins must not drift (it lost 12 ms per join and ran ~7 s early by 1:16)
anch = [(0.0, 0.0)] + [(t, t) for t in np.arange(0.3, 59.7, 0.05)] + [(60.0, 60.0)]
w = wordedit.warp(v, sr, anch)
check("warp: identity keeps length", len(w) == len(v), f"{len(w)} vs {len(v)}")
check("warp: identity is the same audio", float(np.abs(w - v).max()) < 1e-6)
anch = [(0, 0), (10, 10), (10.5, 11.0), (20, 20.5), (25, 25), (60, 60)]
w = wordedit.warp(v, sr, anch)
check("warp: audio before an edit untouched", float(np.abs(w[:9 * sr] - v[:9 * sr]).max()) == 0)
check("warp: audio after an edit back in place", float(np.abs(w[30 * sr:59 * sr] - v[30 * sr:59 * sr]).max()) == 0)

# song effects on several word spots only touch those spots
mix = (rng.standard_normal((sr * 20, 2)) * 0.1).astype(np.float32)
voc = np.zeros_like(mix)
out = songfx.apply(mix, voc, sr, [{"kind": "beat_mute", "start": 2, "end": 15, "ranges": [[2, 2.5], [14, 14.5]]}])
check("song FX ranges: between spots untouched", float(np.abs(out[4 * sr:13 * sr] - mix[4 * sr:13 * sr]).max()) == 0)
check("song FX ranges: spots changed", float(np.abs(out[int(2.1 * sr):int(2.4 * sr)]).max()) < 0.01)

# merging AI-blend regions
check("merge regions", engine._merge_regions([(1, 2), (3, 4), (40, 41)]) == [(1, 4), (40, 41)])

# swears for the clean version
check("swears found", all(release.is_profane(x) for x in ["shit,", "Bitch", "motherfucker", "ho", "hoes"]))
check("clean words left alone", not any(release.is_profane(x) for x in ["hold", "Hollywood", "show", "damn", "shot"]))

# export: 44.1 kHz, 16-bit, -14 LUFS
tmp = tempfile.mkdtemp()
src = os.path.join(tmp, "take.wav")
t = np.arange(sr * 30) / sr
tone = (0.3 * np.sin(2 * np.pi * 220 * t) * (0.6 + 0.4 * np.sin(2 * np.pi * 0.5 * t)))[:, None].repeat(2, 1)
release._write(src, tone.astype(np.float32), 48000 if False else sr, 24)
r = release.export(src, os.path.join(tmp, "out.wav"), bits=16)
check("export: format", r["sample_rate"] == 44100 and r["bits"] == 16 and r["channels"] == 2, json.dumps(r)[:120])
check("export: loudness", abs(r["lufs"] + 14) < 1.0 and r["true_peak"] <= -0.9, f"{r['lufs']} LUFS, {r['true_peak']} dBTP")

# auto-tune: a voice-like tone 40 cents sharp of A (in D minor) is pulled onto A = 440 Hz
import vocalfx  # noqa: E402
t = np.arange(int(sr * 2.0)) / sr
f = 440 * 2 ** (0.4 / 12) * (1 + 0.004 * np.sin(2 * np.pi * 5 * t))
ph = 2 * np.pi * np.cumsum(f) / sr
tone = sum(np.sin(k * ph) / k for k in range(1, 8)) * 0.2
x = np.stack([tone, tone], 1).astype(np.float32)
def med_hz(y):
    f0, _ = vocalfx.track_f0(y, sr)
    return float(np.median(f0[f0 > 0][10:-10]))
before, after = med_hz(x), med_hz(vocalfx.autotune(x, sr, key="D minor", strength=1.0))
check("pitch tracker hears the tone", abs(before - 450.3) < 3, f"{before:.1f} Hz")
check("auto-tune snaps to the key", abs(1200 * np.log2(after / 440)) < 12, f"{before:.1f} -> {after:.1f} Hz")
check("key parsing", vocalfx.scale_notes("D minor") == [0, 2, 4, 5, 7, 9, 10] and vocalfx.scale_notes("F# major")[0] == 1)

# word spots without an end limit stop at the next sung word (the echo on "shit" at 0:49 grabbed
# "she got two minutes" too)
tmpd = tempfile.mkdtemp()
tk = os.path.join(tmpd, "take.wav")
json.dump({"words": [{"start": 1.0, "end": 1.2, "word": "a"}, {"start": 1.3, "end": 1.5, "word": "b"},
                     {"start": 1.25, "end": 1.6, "word": "(x)", "adlib": True}]}, open(os.path.join(tmpd, "take.words.json"), "w"))
sp = {"take": tk, "vocal_fx": [{"kind": "echo", "ranges": [[1.0, 1.2], [1.3, 1.5, 1.45]]}]}
engine._fx_defaults(sp, tmpd)
check("word spots stop at the next word", sp["vocal_fx"][0]["ranges"] == [[1.0, 1.2, 1.3], [1.3, 1.5, 1.45]],
      str(sp["vocal_fx"][0]["ranges"]))

# relearning one re-sung part keeps every other word (and other re-sung parts) as it was
import align  # noqa: E402
oldw = [{"line": 0, "index": 0, "word": "a", "start": 1.0, "end": 1.2, "matched": True},
        {"line": 0, "index": 1, "word": "b", "start": 5.0, "end": 5.2, "matched": True},
        {"line": 0, "index": 2, "word": "(x)", "start": 1.5, "end": 1.6, "matched": True, "adlib": True}]
newp = os.path.join(tmpd, "new.words.json")
json.dump({"words": [dict(oldw[0], start=1.3, end=1.5), dict(oldw[1], start=5.4, end=5.6)], "lines": ["a b"]}, open(newp, "w"))
align.merge_region(newp, oldw, 0.0, 2.0, resung=[[0.0, 2.0], [4.0, 6.0]])
m = json.load(open(newp))
check("relearn a part: inside re-timed, outside kept",
      [w["start"] for w in m["words"]] == [1.3, 5.0] and m["resung"] == [[4.0, 6.0]], str([w["start"] for w in m["words"]]))

# the AI's own choices: an added line, a left-out word, a written stutter
lyr = "one two three\nfour five six"
ref_, lines_ = align.lyric_words(lyr)
def H(ws, t0=0.0, d=0.4):
    return [(align.norm(w), t0 + k * d, t0 + k * d + 0.3, w) for k, w in enumerate(ws)]
hyp_ = H(["one", "two", "three", "yeah", "come", "on", "four", "five", "six"])
tm, mt = align.align(ref_, hyp_, 10.0)
sk, ex = align.creative_changes(ref_, hyp_, tm, mt, lines_, align.align.pairs)
check("added words are found", [x["word"] for x in ex] == ["yeah", "come", "on"], str([x["word"] for x in ex]))
hyp_ = H(["one", "three", "four", "five", "six"])
tm, mt = align.align(ref_, hyp_, 10.0)
sk, ex = align.creative_changes(ref_, hyp_, tm, mt, lines_, align.align.pairs)
check("a left-out word is marked skipped", [ref_[k][2] for k in sk] == ["two"] and not ex, str(sk))
hyp_ = H(["one", "two", "tree", "four", "fife", "six"])
tm, mt = align.align(ref_, hyp_, 10.0)
sk, ex = align.creative_changes(ref_, hyp_, tm, mt, lines_, align.align.pairs)
check("misheard lyrics are not 'added'", not ex and not sk, f"{ex} {sk}")
ref_, _ = align.lyric_words("J-J-J-Just a little story")
align.align.stutters = align.stutter_prefixes(ref_)
check("written stutter splits", [w for _, _, w in ref_][:4] == ["J-", "J-", "J-", "Just"] and align.align.stutters == {"j"})
sp_ = align.split_stutters([("jjjjust", 1.0, 2.0, "J-J-J-Just")], {"j"})
check("heard stutter splits", [h[0] for h in sp_] == ["j", "j", "j", "just"], str(sp_))
check("no false stutters", align.stutter_prefixes(align.lyric_words("in Inglewood we went west")[0]) == set())

# held note vs sung syllables: attacks counted on the level envelope (10 ms frames)
held = np.full(400, -15.0)
sung = np.tile(np.r_[np.full(10, -40.0), np.full(20, -15.0)], 14)[:400]
check("a held note has no syllables, a sung line has many",
      align.syllable_onsets(held, 0, 4) == 0 and align.syllable_onsets(sung, 0, 4) >= 10,
      f"{align.syllable_onsets(held, 0, 4)} vs {align.syllable_onsets(sung, 0, 4)}")

# per-word picks: what shows in captions and the exported Lyrics.txt
tm_ = {"words": [
    {"line": 0, "index": 0, "word": "J-", "start": 0.0, "end": 0.1},
    {"line": 0, "index": 1, "word": "Just", "start": 0.2, "end": 0.5},
    {"line": 0, "index": 2, "word": "Inglewood", "start": 0.6, "end": 1.0, "heard": "Englewood"},
    {"line": 0, "index": 3, "word": "for", "start": 1.1, "end": 1.2, "skipped": True},
    {"line": 0, "index": -1, "word": "yeah", "start": 1.3, "end": 1.5, "extra": True},
    {"line": 1, "index": 0, "word": "next", "start": 9.0, "end": 9.5}]}
check("default export = what was sung, your spelling", release.lyrics_sung(tm_) == "J-Just Inglewood yeah\n\nnext\n",
      repr(release.lyrics_sung(tm_)))
tm_["words"][2]["use"] = "sung"; tm_["words"][3]["use"] = "lyric"; tm_["words"][4]["use"] = "lyric"
check("picks: heard word, restored lyric, hidden extra", release.lyrics_sung(tm_) == "J-Just Englewood for\n\nnext\n",
      repr(release.lyrics_sung(tm_)))

# the release checklist dates the Amuse rules check and goes red when it gets old
import datetime  # noqa: E402
d0 = datetime.date.fromisoformat(release.AMUSE_RULES_CHECKED)
detail, fresh = release.amuse_rules_check(d0 + datetime.timedelta(days=3))
check("Amuse rules check: dated and fresh", fresh and release.AMUSE_RULES_CHECKED in detail and "3 days ago" in detail, detail)
detail, fresh = release.amuse_rules_check(d0 + datetime.timedelta(days=release.AMUSE_RULES_MAX_AGE_DAYS + 1))
check("Amuse rules check: old after the limit", not fresh and "re-read" in detail, detail)
check("Amuse rules check: same day", release.amuse_rules_check(d0)[0].endswith("(today). Skim Amuse's audio, artwork and AI pages once more before the first real upload"))

# repeat markers are written out (same rules as the app's LyricFile.expandRepeats)
import lyric2req  # noqa: E402
E = lyric2req.expand_repeats
check("repeats: line, header, standalone, none",
      E(["Lets get drunk [x3]"]) == ["Lets get drunk"] * 3
      and E(["[Chorus x2]", "a", "b", "", "[Verse]", "c"]) == ["[Chorus]", "a", "b", "", "[Chorus]", "a", "b", "", "[Verse]", "c"]
      and E(["[Chorus]", "a", "b", "[x2]", "[Verse]", "c"]) == ["[Chorus]", "a", "b", "", "[Chorus]", "a", "b", "[Verse]", "c"]
      and E(["Max2 is my name", "Six x six", "[Intro]"]) == ["Max2 is my name", "Six x six", "[Intro]"])

# blank line before every section tag (but not before the first); untagged path unchanged in shape
T = lyric2req.tag_sections
check("tag_sections: tagged input gets blank lines between sections",
      T(["[Verse]", "a", "b", "[Chorus]", "c", "", "[Outro]", "d"]) == "[Verse]\na\nb\n\n[Chorus]\nc\n\n[Outro]\nd"
      and T(["[Verse]", "a"]) == "[Verse]\na")
u = T(["a", "b", "c", "d", "x", "y", "z", "w", "e", "f", "c", "d", "x", "y", "z", "w", "g"])
check("tag_sections: untagged has blank before each tag", "\n\n[Chorus]" in u and u.startswith("["), u)
TR = lyric2req.tempo_from_range
picks = {TR("107-125", s) for s in range(40)}
check("tempo_from_range stays in range and varies by seed", min(picks) >= 107 and max(picks) <= 125 and len(picks) > 5, str(sorted(picks)))
check("tempo_from_range: same seed same tempo, none without range",
      TR("107-125", 7) == TR("107-125", 7) and TR("", 7) == 0 and TR("junk", 7) == 0)
KC = lyric2req.key_from_choices
ks = {KC("A# minor|C minor|E minor", s) for s in range(40)}
check("key_from_choices picks from the list by seed", ks == {"A# minor", "C minor", "E minor"}
      and KC("A# minor|C minor", 3) == KC("A# minor|C minor", 3) and KC("", 3) == "", str(sorted(ks)))

# JSON answer parsing + number spelling
import polish  # noqa: E402
check("_json_list takes the last array", polish._json_list('e.g. ["x","y"]\n["a", "b"]') == ["a", "b"]
      and polish._json_list("none") == [])
import common  # noqa: E402
SN = common.spell_number
check("spell_number", SN("2") == "two" and SN("21") == "twenty one" and SN("808") == "eight oh eight"
      and SN("1999") == "one thousand nine hundred ninety nine" and SN("100") == "one hundred", SN("808"))

print(f"\n{sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
