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

# sound profile directions: tempo/key words leave the description, sections get the profile's one direction,
# and a song with a profile keeps its description exactly
TC = lyric2req.tidy_caption
check("tidy_caption drops tempo and key words only",
      TC("117 BPM, dark, minor key, A# minor, 808 bass, major") == "dark, 808 bass"
      and TC("Dark trap in a minor key, hard 808s.") == "Dark trap in a minor key, hard 808s."
      and TC("120 bpm") == "120 bpm")
SS = lyric2req.apply_section_styles
st = lyric2req.parse_section_style("verse=aggressive rap|Hook=melodic sung|junk|bridge=")
check("parse_section_style", st == {"verse": "aggressive rap", "chorus": "melodic sung"}, str(st))
out = SS("[Intro]\n\n[Verse 1]\na\n\n[Pre-Chorus]\nb\n\n[Chorus]\nc\n\n[Verse 2 - whispered]\nd\n\n[Final Chorus]\ne",
         dict(st, **{"pre-chorus": "building"}))
check("apply_section_styles: one direction per tag, the song's own direction wins",
      [l for l in out.split("\n") if l.startswith("[")] == ["[Intro]", "[Verse 1 - aggressive rap]", "[Pre-Chorus - building]", "[Chorus - melodic sung]",
                               "[Verse 2 - whispered]", "[Final Chorus - melodic sung]"] and SS("[Verse]\na", {}) == "[Verse]\na", out)
import subprocess as _sp, tempfile as _tf  # noqa: E402
with _tf.TemporaryDirectory() as _d:
    def _req(head):
        open(os.path.join(_d, "s.lyric"), "w").write(head + "[Verse]\none\ntwo\n")
        _sp.run([sys.executable, os.path.join(os.path.dirname(lyric2req.__file__), "lyric2req.py"),
                 os.path.join(_d, "s.lyric"), os.path.join(_d, "r.json")], check=True, capture_output=True)
        return json.load(open(os.path.join(_d, "r.json")))
    a = _req("#style: dark, 110 BPM\n#profile: Hard\n#section_style: verse=aggressive rap\n")
    b = _req("#style: dark\n")
    c = _req("#style: dark\n#profile: Hard\n#planner_rewrite: on\n")
    check("a song with a profile keeps its description exactly",
          a.get("use_cot_caption") is False and a["caption"] == "dark" and a["lyrics"].startswith("[Verse - aggressive rap]")
          and "use_cot_caption" not in b and "use_cot_caption" not in c, json.dumps(a)[:300])

# Double time switch: only wordy verses go double-time, the chorus drops to half-time, never above 135 BPM
_v1 = ["I came up from nothing now I'm here", "every single night I shed a tear", "they don't know the pain", "walking in the rain"]
_v2 = ["Running through the city with the devil on my back and he keep on telling me to go",
       "never stopping for a second cause the money in the bag and I'm never gonna let it go",
       "everybody wanna talk about it but they never gonna walk about it, never had a clue",
       "double up the pressure on the measure when I'm feeling every letter that I'm putting into you"]
_ch = ["Hold on to me", "I can't let go", "Hold on to me", "nobody knows"]
_lyr = "\n".join(["[Verse 1]"] + _v1 + ["", "[Chorus]"] + _ch + ["", "[Verse 2]"] + _v2 + ["", "[Chorus]"] + _ch)
PD = lyric2req.plan_double_time
check("double time: the wordy verse goes, the plain one doesn't", PD(_lyr, 100)[0] == ["Verse 2"], str(PD(_lyr, 100)))
check("double time: none above 135 BPM or with no wordy verse",
      PD(_lyr, 150)[0] == [] and PD("[Verse 1]\n" + "\n".join(_v1) + "\n[Chorus]\n" + "\n".join(_ch), 90)[0] == [])
check("double time: a verse with its own direction is left alone",
      PD(_lyr.replace("[Verse 2]", "[Verse 2 - whispered]"), 100)[0] == [])
_dt = lyric2req.apply_double_time(SS(_lyr, {"verse": "aggressive rap", "chorus": "melodic sung"}), ["Verse 2"])
check("double time: tags keep one direction each",
      [l for l in _dt.split("\n") if l.startswith("[")] == ["[Verse 1 - aggressive rap]", "[Chorus - half-time melodic sung]",
                                                          "[Verse 2 - double-time aggressive rap]", "[Chorus - half-time melodic sung]"], _dt)
check("double time: the description says the same as the tags",
      lyric2req.with_note("Dark trap, heavy 808s.", lyric2req.double_time_note(_dt))
      == "Dark trap, heavy 808s. Verse 2 switches to a fast double-time rap flow over the same beat; "
         "the chorus drops into a slower half-time feel."
      and lyric2req.double_time_note(SS(_lyr, {"verse": "rap"})) == "")
check("double time: the song's own [Verse - double time] tag also slows the chorus",
      "[Chorus - half-time]" in lyric2req.apply_double_time(_lyr.replace("[Verse 2]", "[Verse 2 - double time]"), []))
with _tf.TemporaryDirectory() as _d:
    open(os.path.join(_d, "s.lyric"), "w").write("#style: dark\n#bpm: 100\n#double_time: on\n" + _lyr + "\n")
    _sp.run([sys.executable, os.path.join(os.path.dirname(lyric2req.__file__), "lyric2req.py"),
             os.path.join(_d, "s.lyric"), os.path.join(_d, "r.json")], check=True, capture_output=True)
    _r = json.load(open(os.path.join(_d, "r.json")))
    check("double time: the switch reaches the request", "[Verse 2 - double-time rap]" in _r["lyrics"]
          and "double-time rap flow" in _r["caption"] and _r["bpm"] == 100, json.dumps(_r)[:300])
    open(os.path.join(_d, "s.lyric"), "w").write("#style: dark\n#bpm: 100\n#double_time_beat: on\n" + _lyr + "\n")
    _sp.run([sys.executable, os.path.join(os.path.dirname(lyric2req.__file__), "lyric2req.py"),
             os.path.join(_d, "s.lyric"), os.path.join(_d, "r.json")], check=True, capture_output=True)
    _r = json.load(open(os.path.join(_d, "r.json")))
    check("double time bass alone: bass sentence only, verses and chorus unchanged",
          _r["caption"] == "dark. " + lyric2req.BASS_NOTE and "double-time" not in _r["lyrics"] and "half-time" not in _r["lyrics"],
          json.dumps(_r)[:300])
    check("both double time switches: both sentences",
          lyric2req.caption_notes({"double_time_beat": "on"}, _dt).endswith(lyric2req.BASS_NOTE)
          and lyric2req.caption_notes({"double_time_beat": "on"}, _dt).startswith("Verse 2 switches"))

# JSON answer parsing + number spelling
import polish  # noqa: E402
check("_json_list takes the last array", polish._json_list('e.g. ["x","y"]\n["a", "b"]') == ["a", "b"]
      and polish._json_list("none") == [])
import common  # noqa: E402
SN = common.spell_number
check("spell_number", SN("2") == "two" and SN("21") == "twenty one" and SN("808") == "eight oh eight"
      and SN("1999") == "one thousand nine hundred ninety nine" and SN("100") == "one hundred", SN("808"))

# --- exact word timing: onsets, snapping, confidence, notes, locks, words-lock, clicktest ---
import subprocess, wave  # noqa: E402
def syllables(starts, total=4.0, seed=3):
    """A synthetic vocal: a 250 ms 'syllable' (noise or a sung tone) at each start, quiet between."""
    g = np.random.default_rng(seed)
    y = (0.001 * g.standard_normal(int(sr * total))).astype(np.float32)
    for k, s0 in enumerate(starts):
        L = int(0.25 * sr); tt = np.arange(L) / sr
        env = np.minimum(1, tt / 0.005) * np.exp(-tt * 3) * np.minimum(1, (0.25 - tt) / 0.03)
        sig = sum(np.sin(2 * np.pi * h * 220 * tt) / h for h in range(1, 6)) if k % 2 else g.standard_normal(L) * 0.5
        y[int(s0 * sr):int(s0 * sr) + L] += (0.3 * sig * env).astype(np.float32)
    return y
def wav16(path, y):
    with wave.open(path, "wb") as f:
        f.setnchannels(2); f.setsampwidth(2); f.setframerate(sr)
        f.writeframes((np.clip(np.stack([y, y], 1), -1, 1) * 32767).astype("<i2").tobytes())
truth = [0.5, 1.0, 1.5, 2.0, 2.5, 3.0]
vy = syllables(truth)
ons = align.vocal_onsets(vy, sr)
errs = [min(abs(ons - t_)) * 1000 for t_ in truth]
check("onsets: every syllable found within 5 ms", max(errs) < 5 and len(ons) == len(truth), f"{np.round(ons, 3)}")
W_ = lambda i, s, e, **k: dict(line=0, index=i, word=f"w{i}", start=s, end=e, matched=True, **k)
ws_ = [W_(0, 0.46, 0.7), W_(1, 1.04, 1.3), W_(2, 1.7, 1.9), W_(3, 2.04, 2.3, locked=True), W_(4, 2.53, 2.8)]
n_ = align.snap_starts(ws_, ons)
check("snapping: 40 ms off moves onto the onset",
      abs(ws_[0]["start"] - 0.5) < 0.006 and abs(ws_[1]["start"] - 1.0) < 0.006 and ws_[1].get("snapped")
      and abs(ws_[4]["start"] - 2.5) < 0.006, str([w["start"] for w in ws_]))
check("snapping: 200 ms off is left alone, a locked word never moves",
      ws_[2]["start"] == 1.7 and not ws_[2].get("snapped") and ws_[3]["start"] == 2.04 and not ws_[3].get("snapped"), str(ws_))
nb = [W_(0, 0.97, 1.1), W_(1, 1.04, 1.3)]       # the onset at 1.0 would leave the word before 30 ms long
align.snap_starts(nb, ons)
nc = [W_(0, 0.6, 1.03), W_(1, 1.04, 1.3)]       # moving onto 1.0 overlaps the word before: it gets shorter
align.snap_starts(nc, ons)
check("snapping never crosses the word before (and shortens an overlapping one)",
      nb[1]["start"] == 1.04 and not nb[1].get("snapped") and nc[1]["start"] == 1.0 and nc[0]["end"] == 1.0
      and nc[0]["start"] == 0.6, f"{nb} {nc}")
good = dict(matched=True, ctc=0.8)
check("conf: sure when heard, aligned and on an onset; lower when unmatched; low when not aligned",
      align.word_confidence(good, 0.005) >= 0.95
      and align.word_confidence(dict(good, matched=False), 0.005) < align.word_confidence(good, 0.005)
      and align.word_confidence(dict(matched=True), 0.005) < align.SURE
      and align.word_confidence(dict(good, ctc=0.1), 0.2) < align.SURE)
# notes: the tone syllables are A3 (MIDI 57), the noise ones have no note
nw = [W_(k, s0 + 0.01, s0 + 0.2) for k, s0 in enumerate(truth)]
align.word_notes(vy, sr, nw)
check("note: sung tone gives its MIDI note, noise gives none",
      all(abs(w["note"] - 57) < 0.3 for w in nw[1::2]) and all(w["note"] is None for w in nw[0::2]), str([w["note"] for w in nw]))
tsum = align.timing_summary({"words": [dict(W_(0, 0, 1), conf=0.9), dict(W_(1, 1, 2), conf=0.3),
                                        dict(W_(2, 2, 3), conf=0.2, locked=True), dict(W_(3, 3, 4), skipped=True)]}, ons)
check("timing_score: confirmed = conf >= 0.6 or locked, skipped words don't count",
      tsum["timing_score"] == round(2 / 3, 3) and tsum["timing_detail"]["sure"] == 2 and tsum["timing_detail"]["total"] == 3
      and tsum["timing_detail"]["median_onset_ms"] is not None, json.dumps(tsum["timing_detail"]))
# locks survive a relearn: carried over by (line, index, word), kept by merge_region and extend_held
oldL = [W_(0, 1.0, 1.2), W_(1, 1.6, 1.8, locked=True), dict(W_(0, 2.0, 2.2, adlib=True), word="yeah", locked=True)]
newL = align.carry_locks(oldL, [W_(0, 1.1, 1.3), W_(1, 1.45, 1.7)])
check("relearn carries locks over (and keeps a locked ad-lib it didn't hear)",
      [(w["start"], bool(w.get("locked"))) for w in newL] == [(1.1, False), (1.6, True), (2.0, True)], str(newL))
lp_ = os.path.join(tmpd, "lock.words.json")
json.dump({"words": [W_(0, 1.3, 1.5), W_(1, 1.5, 1.7, locked=True), dict(W_(0, 1.8, 1.9, adlib=True), word="yeah")],
           "lines": ["w0 w1"]}, open(lp_, "w"))
align.merge_region(lp_, oldL, 0.0, 3.0)
mm = json.load(open(lp_))["words"]
check("merge_region: a locked word inside the re-sung part keeps its time",
      [(w["word"], w["start"]) for w in mm] == [("w0", 1.3), ("w1", 1.6), ("yeah", 2.0)], str([(w["word"], w["start"]) for w in mm]))
vp_ = os.path.join(tmpd, "held.wav")
hv = np.zeros(int(sr * 3), np.float32); hv[int(0.5 * sr):int(1.6 * sr)] = 0.3 * np.sin(2 * np.pi * 220 * np.arange(int(1.1 * sr)) / sr)
hv[int(2.0 * sr):int(2.4 * sr)] = 0.3 * np.sin(2 * np.pi * 220 * np.arange(int(0.4 * sr)) / sr)
wav16(vp_, hv)
json.dump({"words": [W_(0, 0.5, 0.7, locked=True), W_(1, 2.0, 2.1)], "stems": {"vocals": vp_}, "duration": 3.0}, open(lp_, "w"))
align.extend_held(lp_)
check("extend_held leaves a locked word alone", json.load(open(lp_))["words"][0]["end"] == 0.7)
json.dump({"words": [W_(0, 0.5, 0.7), W_(1, 2.0, 2.1)], "stems": {"vocals": vp_}, "duration": 3.0}, open(lp_, "w"))
align.extend_held(lp_)
check("extend_held still holds an unlocked word", json.load(open(lp_))["words"][0]["end"] > 1.4, str(json.load(open(lp_))["words"][0]))
# words-lock through the engine CLI
json.dump({"words": [dict(W_(0, 1.0, 1.2), conf=0.3), dict(W_(1, 1.5, 1.7), conf=0.9)], "duration": 4.0}, open(lp_, "w"))
ENG = [sys.executable, os.path.join(HERE, "engine.py")]
r_ = subprocess.run(ENG + ["words-lock", lp_, "--word", "0", "--start", "0.95", "--end", "1.25"], capture_output=True, text=True)
d_ = json.loads(r_.stdout.strip().splitlines()[-1])
tl = json.load(open(lp_))
check("words-lock sets and locks a word", r_.returncode == 0 and d_["event"] == "done" and d_["locked"]
      and tl["words"][0]["start"] == 0.95 and tl["words"][0]["end"] == 1.25 and tl["words"][0]["locked"]
      and tl["timing_score"] == 1.0, r_.stdout + r_.stderr[-300:])
r_ = subprocess.run(ENG + ["words-lock", lp_, "--word", "0", "--unlock"], capture_output=True, text=True)
tl = json.load(open(lp_))
check("words-lock --unlock keeps the time, drops the lock", r_.returncode == 0 and "locked" not in tl["words"][0]
      and tl["words"][0]["start"] == 0.95 and tl["timing_score"] == 0.5, r_.stdout)
r_ = subprocess.run(ENG + ["words-lock", lp_, "--word", "9"], capture_output=True, text=True)
check("words-lock: a bad word number is a plain error", r_.returncode == 1 and json.loads(r_.stdout)["event"] == "error", r_.stdout)
# clicktest: a tick at every shown word start (not on a left-out word), and none outside the stretch
json.dump({"words": [W_(0, 0.5, 0.7), W_(1, 1.25, 1.4), dict(W_(2, 2.0, 2.1), skipped=True), W_(3, 2.75, 2.9)],
           "stems": {"vocals": os.path.join(tmpd, "silent.wav")}}, open(lp_, "w"))
wav16(os.path.join(tmpd, "silent.wav"), np.zeros(int(sr * 3), np.float32))
ct_ = os.path.join(tmpd, "click.wav")
r_ = subprocess.run(ENG + ["clicktest", tk, "--timing", lp_, "--out", ct_, "--start", "1.0"], capture_output=True, text=True)
import clicktest  # noqa: E402
cy, csr = clicktest.read_wav(ct_)
nz = np.where(np.abs(cy[:, 0]) > 1e-3)[0]
heads = [int(nz[0])] + [int(b) for a_, b in zip(nz[:-1], nz[1:]) if b - a_ > sr * 0.1]
check("clicktest: ticks exactly at the shown word starts in the stretch",
      r_.returncode == 0 and json.loads(r_.stdout)["ticks"] == 2 and len(heads) == 2
      and all(0 <= h - int(round(e * sr)) <= 1 for h, e in zip(heads, (0.25, 1.75)))
      and abs(len(cy) - 2 * sr) <= 1, f"{heads} {r_.stdout} {r_.stderr[-300:]}")
# tracks + rows for the line editor (tracks.py): synthetic drums, bass, vocal; Demucs stubbed out
import tracks  # noqa: E402
trng = np.random.default_rng(7)


def _bp(x, lo, hi):
    return tracks._bands(x, sr, [(lo, hi)])[0]


def _kick():   # low sine thump: 110 -> 55 Hz sweep, 80 ms decay
    tt = np.arange(int(0.3 * sr)) / sr
    return 0.8 * np.sin(2 * np.pi * np.cumsum(55 + 55 * np.exp(-tt / 0.03)) / sr) * np.exp(-tt / 0.08) * np.minimum(1, tt / 0.002)


def _snare():  # noise burst (200 Hz - 5 kHz) with a 200 Hz body
    tt = np.arange(int(0.25 * sr)) / sr
    return (0.5 * _bp(trng.standard_normal(len(tt)), 200, 5000) + 0.3 * np.sin(2 * np.pi * 200 * tt)) * np.exp(-tt / 0.06)


def _hat():    # short high-passed tick
    tt = np.arange(int(0.06 * sr)) / sr
    return 0.3 * _bp(trng.standard_normal(len(tt)), 7000, None) * np.exp(-tt / 0.01)


def _place(buf, snd, t0):
    j = int(round(t0 * sr))
    buf[j:j + len(snd)] += snd[:len(buf) - j]


dr = np.zeros(10 * sr)
truth = []
for i in range(18):
    t0 = 0.25 + i * 0.5
    kind = "kick" if i % 2 == 0 else "snare"
    _place(dr, _kick() if kind == "kick" else _snare(), t0)
    truth.append((t0, kind))
    _place(dr, _hat(), t0 + 0.25)
    truth.append((t0 + 0.25, "hat"))
    if i % 4 == 0:                       # a hat on the same moment as a kick: two hits
        _place(dr, _hat(), t0)
        truth.append((t0, "hat"))
hits = tracks.drum_hits(dr[:, None].repeat(2, 1), sr)
got = [(h["t"], h["kind"]) for h in hits]
miss = [x for x in truth if not any(abs(g[0] - x[0]) <= 0.015 and g[1] == x[1] for g in got)]
extra = [g for g in got if not any(abs(g[0] - x[0]) <= 0.015 and g[1] == x[1] for x in truth)]
check("drum hits: kick/snare/hat found at the right times (15 ms)", not miss and not extra,
      f"{len(truth)} placed, {len(got)} found; missed {miss[:3]} extra {extra[:3]}")
check("drum hits: kick + hat together give two hits", sum(1 for g in got if abs(g[0] - 0.25) <= 0.015) == 2,
      str([g for g in got if g[0] < 0.4]))
check("drum hits: levels 0..1", all(0 < h["level"] <= 1 for h in hits))
check("drum hits: a silent track has none", tracks.drum_hits(np.zeros((sr * 2, 2)), sr) == [])

tt = np.arange(sr) / sr
bs = np.concatenate([np.zeros(sr // 2), 0.5 * np.sin(2 * np.pi * 55 * tt), np.zeros(sr // 4),
                     0.5 * np.sin(2 * np.pi * 82.41 * tt), np.zeros(sr // 2)])
bn = tracks.bass_notes(bs[:, None].repeat(2, 1), sr)
check("bass notes: 55 Hz then 82 Hz = MIDI 33 then 40", [n["midi"] for n in bn] == [33, 40]
      and abs(bn[0]["start"] - 0.5) < 0.05 and abs(bn[0]["end"] - 1.5) < 0.05 and abs(bn[1]["start"] - 1.75) < 0.05, str(bn))

tm = np.arange(int(0.5 * sr)) / sr
mel = np.concatenate([0.3 * np.sin(2 * np.pi * np.cumsum(f * (1 + 0.01 * np.sin(2 * np.pi * 5.5 * tm))) / sr)
                      for f in (261.63, 293.66, 329.63)])
mn = tracks.melody_notes(mel, sr)
check("melody: three sung notes C D E (with vibrato)", [round(n["midi"]) for n in mn] == [60, 62, 64], str(mn))

ev = tracks.envelope(bs[:, None].repeat(2, 1), sr)
check("env: one value per 20 ms, 0..1, silence 0, notes near 1",
      len(ev) == int(np.ceil(len(bs) / (0.02 * sr))) and ev.min() >= 0 and ev.max() <= 1 and ev[:20].max() == 0
      and ev[40:60].min() > 0.9, f"{len(ev)} values, {ev.min()}..{ev.max()}")
check("env: a very quiet track still draws full height", tracks.envelope(bs * 0.01, sr).max() == 1.0)

# split with a stubbed Demucs: the stems miss a little of the take; the leftover goes into other.wav
tdir = tempfile.mkdtemp()
dur = 10 * sr
voc_ = np.zeros(dur)
voc_[2 * sr:4 * sr] = mel[:2 * sr] if len(mel) >= 2 * sr else np.resize(mel, 2 * sr)
stems_ = {"vocals": voc_, "drums": dr[:dur] * 0.7, "bass": np.resize(bs, dur) * 0.5,
          "other": 0.05 * np.sin(2 * np.pi * 440 * np.arange(dur) / sr)}
leftover = 0.01 * trng.standard_normal(dur)                  # what a real split would lose
take_ = sum(stems_.values()) + leftover
take_path = os.path.join(tdir, "Take.wav")
common._wav_write(take_path, np.repeat((take_ * 0.9)[:, None], 2, 1), sr)
plan_path = os.path.join(tdir, "Take.plan.json")
json.dump({"bpm": 120}, open(plan_path, "w"))
stems_dir = os.path.join(tdir, ".stems")
calls = []


def fake_separate(take, out_dir):
    calls.append(take)
    d = os.path.join(out_dir, "Take")
    os.makedirs(d, exist_ok=True)
    for k, a in stems_.items():
        common._wav_write(os.path.join(d, k + ".wav"), np.repeat((a * 0.9)[:, None], 2, 1), sr)
    return {k: os.path.join(d, k + ".wav") for k in stems_}


done = tracks.split(take_path, stems_dir, plan_path, separate=fake_separate, progress=lambda *a: None)
tk = json.load(open(os.path.join(done["tracks"], "tracks.json")))
rw = json.load(open(os.path.join(done["tracks"], "rows.json")))
tsum = sum(common._wav_read(os.path.join(done["tracks"], f))[0] for f in tracks.FILES.values())
tkw = common._wav_read(take_path)[0]
resid = 20 * np.log10(np.sqrt(np.mean((tsum - tkw) ** 2)) / np.sqrt(np.mean(tkw ** 2)))
check("split: the four tracks add back up to the take (< -60 dB)", resid < -60 and tk["residual_db"] < -60,
      f"{resid:.1f} dB, tracks.json says {tk['residual_db']}")
check("split: tracks.json has the documented keys",
      set(tk) >= {"version", "take", "sample_rate", "duration", "tracks", "bpm", "beat", "beat_phase", "bar_phase",
                  "beats_per_bar", "residual_db", "resung"}
      and tk["tracks"] == {"vocals": "vocals.wav", "drums": "drums.wav", "bass": "bass.wav", "music": "other.wav"}
      and tk["bpm"] == 120 and tk["beat"] == 0.5 and tk["sample_rate"] == 44100 and abs(tk["duration"] - 10) < 0.01
      and tk["resung"] is False, json.dumps(tk)[:200])
check("split: beat grid lines up with the kicks", abs(((tk["beat_phase"] - 0.25 + 0.25) % 0.5) - 0.25) < 0.02,
      f"phase {tk['beat_phase']}, bars from {tk['bar_phase']}")
check("rows.json has the documented keys",
      set(rw) == {"version", "hop", "env", "drums", "bass", "melody"} and set(rw["env"]) == {"vocals", "drums", "bass", "music"}
      and all(len(v) == 500 for v in rw["env"].values()) and rw["drums"] and set(rw["drums"][0]) == {"t", "kind", "level"}
      and rw["bass"] and set(rw["bass"][0]) == {"start", "end", "midi"} and len(rw["melody"]) > 0, json.dumps(rw)[:200])
again = tracks.split(take_path, stems_dir, plan_path, separate=fake_separate, progress=lambda *a: None)
check("split: a second run skips work that is up to date", again["skipped"] and len(calls) == 1, str(again))
os.remove(os.path.join(done["tracks"], "rows.json"))
check("rows: rebuilt from the tracks on disk", tracks.rows(take_path, stems_dir, progress=lambda *a: None)["event"] == "done"
      and json.load(open(os.path.join(done["tracks"], "rows.json"))) == rw)

# --- second listen for backup and echo vocals ---
benv = np.full(1000, -60.0)
benv[100:200] = -10      # a found word, 1.0-2.0 s
benv[230:290] = -22      # an echo after it, 2.3-2.9 s (no word there)
benv[500:510] = -15      # too short to count
bwords = [dict(line=0, index=0, word="go", start=1.0, end=2.0, matched=True),
          dict(line=1, index=0, word="home", start=6.0, end=6.5, matched=True)]
bst = align.uncovered_stretches(benv, bwords)
check("second listen: finds the sounding stretch no word explains", len(bst) == 1 and abs(bst[0][0] - 2.3) < 0.03
      and abs(bst[0][1] - 2.9) < 0.03, str(bst))
blines = ["go (let's ride)", "home"]
bheard = [("go", 2.35, 2.6, "go"), ("ride", 2.62, 2.85, "ride"), ("banana", 2.4, 2.5, "banana"),
          ("yeah", 8.0, 8.3, "yeah")]
bfound = align.label_backing(bheard, bst, bwords, blines)
check("second listen: keeps an echo of the lyric and a written ad-lib, drops guesses and words outside",
      [(w["word"], bool(w.get("adlib")), bool(w.get("echo"))) for w in bfound] == [("go", False, True), ("ride", True, False)]
      and all(w["backing"] for w in bfound) and bfound[1]["line"] == 0 and bfound[1]["index"] == 1, str(bfound))

bwide = align.label_backing([("go", 1.05, 1.3, "go"), ("lets", 1.2, 1.4, "let's"), ("ride", 1.42, 1.7, "ride"),
                             ("go", 3.0, 3.2, "go"), ("yeah", 3.5, 3.8, "yeah"), ("home", 4.0, 4.2, "home")],
                            [], bwords, blines, wide=True)
check("second listen, off-centre: a written ad-lib run under the lead and a real ad-lib sound are kept; the lead "
      "leaking in and lone lyric words are dropped",
      [(w["word"], round(w["start"], 2)) for w in bwide] == [("let's", 1.2), ("ride", 1.42), ("yeah", 3.5)]
      and all(w["wide"] for w in bwide), str(bwide))
bf = align.drop_faint([dict(word="a", start=2.3, end=2.9), dict(word="b", start=8.0, end=8.3)], benv, bwords)
check("second listen: barely-there finds are left out", [w["word"] for w in bf] == ["a"], str(bf))

print(f"\n{sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
