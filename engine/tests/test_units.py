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

print(f"\n{sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)
