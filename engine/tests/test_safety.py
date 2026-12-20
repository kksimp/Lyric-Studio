"""Fast checks for the artist-name block, the too-close check and line re-singing (no models).
Run: .venv-llm/bin/python tests/test_safety.py   (also runs under pytest)"""
import os, sys, tempfile

import numpy as np

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
os.environ["LYRIC_STUDIO_HOME"] = tempfile.mkdtemp(prefix="ls-home-")
import closeness, resing, safety  # noqa: E402

results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(("PASS " if ok else "FAIL ") + name + ("  " + str(detail) if detail is not None and str(detail) else ""), flush=True)


# ---- artist names
N = safety.load_names()
C = lambda t, allow=(): safety.clean(t, allow, N)
check("names: list loads", len(N) > 1000, len(N))
check("names: 'like <artist>' is removed, the style stays",
      C("dark trap, 808s, like Drake, future bass, melodic") == ("dark trap, 808s, future bass, melodic", ["Drake"]), C("dark trap, 808s, like Drake, future bass, melodic"))
check("names: type beat", C("Juice WRLD type beat, emo rap") == ("emo rap", ["Juice WRLD"]), C("Juice WRLD type beat, emo rap"))
check("names: 'in the style of The Weeknd'", C("in the style of The Weeknd, moody")[0] == "moody")
check("names: punctuation and case don't hide a name",
      C("tyler the creator vibes")[1] == ["Tyler, The Creator"] and C("XXXTENTACION")[1] and C("sounds like $uicideboy$ and Lil Peep")[0] == "")
plain = "bass-heavy rock pop rap blend, punchy 808s, distorted guitar, energetic"
check("names: an ordinary style is untouched", C(plain) == (plain, []))
words = "queen of the night, heavy tool sounds, death metal growl, future bass, low voice, jungle style, common time, logic, journey, rush of air"
check("names: everyday words that are also band names are fine without a cue", C(words) == (words, []), C(words))
check("names: ...but count next to a cue", C("like Future, dark")[1] == ["Future"] and C("Tool type beat")[1] == ["Tool"])
check("names: your allow list wins", C("Lil Peep vibes, sad", ["lil peep"])[1] == [])
safety.allow("Polo G")
check("names: 'safety allow' is remembered", safety.find_names("Polo G flow", names=N) == [] and "polo g" in safety.allowed())
cat = tempfile.mkdtemp()
for f in ("Some Unknown Band - Their Song.mp3", "Another Act feat. Third Person - Track.m4a", "untitled.wav", "notes.txt"):
    open(os.path.join(cat, f), "w").close()
cn = safety.catalog_names(cat, tags=False)
check("names: catalog file names add their artists", set(cn) == {"some unknown band", "another act", "third person"}, sorted(cn))
fa = safety.filename_artists(["Jake Hill - F.T.B", "Jake Hill - How It Ends", "Sneaky Link – Midnight Echozz (Official Lyric Video)",
                              "Your High – Midnight Echozz (Official Lyric Video)", "Artemas - Caroline (Lyrics)", "Baby Girl"])
check("names: 'Title – Artist' files are read the right way round",
      fa["Sneaky Link – Midnight Echozz (Official Lyric Video)"] == ["Midnight Echozz"] and fa["Jake Hill - F.T.B"] == ["Jake Hill"]
      and fa["Artemas - Caroline (Lyrics)"] == ["Artemas"] and fa["Baby Girl"] == [], fa)
check("names: a catalog artist is blocked without a cue",
      safety.clean("heavy, some unknown band energy", names={**N, **cn})[1] == ["Some Unknown Band"])
check("names: positions point at the name", [(h["text"]) for h in safety.find_names("x like Drake y", names=N)] == ["Drake"])

# ---- too close
rng = np.random.default_rng(3)


def tune(n):
    out, note = [], 62
    for _ in range(n):
        note = int(np.clip(note + rng.integers(-3, 4), 52, 74))
        out += [float(note) + rng.normal(0, .15)] * int(rng.integers(2, 8)) + [np.nan] * int(rng.integers(0, 3))
    return np.array(out, np.float32)


a, b = tune(400), tune(400)
seg = closeness._rescale(a[300:450] + 3, 1.06)
b2 = np.concatenate([b[:500], seg + rng.normal(0, .2, len(seg)).astype(np.float32), b[500:]])
m_diff, m_copy = closeness.melody_match(a, b), closeness.melody_match(a, b2, closeness.tempo_ratios(106, 100))
check("close: two different tunes are clear", m_diff["score"] < closeness.MELODY_LOOK, m_diff)
check("close: a copied tune in another key and speed is too close", m_copy["score"] >= closeness.MELODY_CLOSE, m_copy)
check("close: it says where", 28 <= m_copy["at"] <= 36 and 48 <= m_copy["there"] <= 56, m_copy)
rap = np.where(rng.random(2000) < .7, 60 + rng.normal(0, .6, 2000), np.nan).astype(np.float32)
check("close: rapping (no tune) is never a melody match", closeness.melody_match(rap, rap)["score"] == 0)
sr = 22050


def song(seed, secs=50):
    r = np.random.default_rng(seed)
    x, t = np.zeros(sr * secs, np.float32), np.arange(sr // 2) / sr
    for k in range(secs * 2):
        f = 440 * 2 ** (r.integers(-12, 12) / 12)
        x[k * sr // 2:(k + 1) * sr // 2] = np.sin(2 * np.pi * f * t) + .5 * np.sin(3 * np.pi * f * t)
    return x + r.normal(0, .05, len(x)).astype(np.float32)


s1, s3 = song(1), song(3)
s3[sr * 20:sr * 35] = s1[sr * 5:sr * 20]
A, B, L = closeness.chroma(s1), closeness.chroma(song(2)), closeness.chroma(s3)
check("close: different recordings are clear", closeness.audio_match(A, B)["score"] < closeness.AUDIO_LOOK, closeness.audio_match(A, B))
lifted = closeness.audio_match(A, L)
check("close: a lifted stretch of audio is too close, with its place",
      lifted["score"] >= closeness.AUDIO_CLOSE and abs(lifted["at"] - 5) <= 5 and abs(lifted["there"] - 20) <= 5, lifted)
v, res = closeness.compare({"contour": a, "chroma": A, "bpm": 106}, [("One.mp3", {"contour": b, "chroma": B, "bpm": 100}),
                                                                      ("Two.mp3", {"contour": b2, "chroma": B, "bpm": 100})])
msg = closeness.explain(v, res)
check("close: verdict + plain sentence name the song", v == "too_close" and "“Two”" in msg and "One" not in msg, msg)
v, res = closeness.compare({"contour": a, "chroma": A, "bpm": 106}, [("One.mp3", {"contour": b, "chroma": B, "bpm": 100})])
check("close: clear says so", v == "clear" and closeness.explain(v, res).startswith("Not close"), closeness.explain(v, res))
check("close: no catalog is said plainly", "No catalog songs" in closeness.explain("clear", []))
t = np.arange(44100 * 6) / 44100
x = np.sin(2 * np.pi * np.cumsum(np.repeat([220, 247, 262, 294, 330, 294], 44100)) / 44100).astype(np.float32)
c = closeness.contour(np.stack([x, x], 1), 44100)
check("close: the tune of a sung scale is read right", np.allclose(c[[5, 15, 25, 35, 45]], [57, 59, 60, 62, 64], atol=.3), np.round(c[::5], 1))

# ---- sing a line again
T = {"lines": ["[Verse]", "hello there my friend", "(yeah) second line here", "last one"], "words": [
    {"line": 1, "index": 0, "word": "hello", "start": 1.0, "end": 1.3}, {"line": 1, "index": 3, "word": "friend", "start": 1.3, "end": 2.0},
    {"line": 2, "index": 0, "word": "yeah", "start": 2.05, "end": 2.15, "adlib": True},
    {"line": 2, "index": 0, "word": "second", "start": 2.2, "end": 2.5}, {"line": 2, "index": 2, "word": "here", "start": 2.6, "end": 3.0},
    {"line": 3, "index": 0, "word": "last", "start": 6.0, "end": 6.4}]}
r0, r1 = resing.line_region(T, 1, 10)
check("resing: region reaches into the pause before, not past it", r0 == 0.65 and 2.0 < r1 <= 2.05, (r0, r1))
r0, r1 = resing.line_region(T, 2, 10)
check("resing: a tight join keeps to its half of the gap; a long pause gives at most ~0.45 s", abs(r0 - 2.1) < 1e-6 and abs(r1 - 3.45) < 1e-6, (r0, r1))
check("resing: last line never runs past the song end", resing.line_region(T, 3, 6.5)[1] <= 6.5 and resing.line_region(T, 3, 6.41)[1] == 6.41)
try:
    resing.line_region(T, 9, 10)
    check("resing: unknown line is a plain error", False)
except ValueError:
    check("resing: unknown line is a plain error", True)
check("resing: the model gets the lyrics of the stretch only", resing.window_lyrics(T, 0.5, 3.2) == "hello there my friend\n(yeah) second line here")
S = resing.score_line
check("resing: all words heard = 1.0", S(resing.ref_words("hello there my friend (yo)"), "Hello, there my friend!".split()) == (1.0, 4))
wrong = S(["hello", "there", "my", "friend"], ["hello", "bear", "my", "friend"])
check("resing: a wrong word lowers the score", wrong[1] == 3 and 0.7 < wrong[0] < 0.95, wrong)
check("resing: chillin/chilling is the same word", S(["we", "chillin"], ["we", "chilling"])[1] == 2)
check("resing: added words cost a little", S(["a", "b"], ["a", "b", "c", "d"])[0] < 0.8 and S(["a"], [])[0] == 0)
line = resing.ref_words("It's Charlie Scene got egg nog in my flask")
t1, t2, t3 = (S(line, x.split()) for x in ("Charlie Seen got eggnog getting in my flesh", "It's Charlie Senior at Egg. We all get more flax.",
                                           "They see you got it! Get off left!"))
was = S(line, "It's Charlie Scene got eggnog in my flags".split())
check("resing: 'egg nog' heard as 'eggnog' is both words", was[1] == 8 and t1[1] == 6, (was, t1))
check("resing: real tries rank the way a person would", was[0] > t1[0] > t2[0] > t3[0] and t3[0] < 0.4, (was, t1, t2, t3))
import wave  # noqa: E402
d = tempfile.mkdtemp()
pcm = (rng.integers(-30000, 30000, (4800, 2))).astype("<i2")
with wave.open(os.path.join(d, "a.wav"), "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000); w.writeframes(pcm.tobytes())
resing.write_keeping_rest(os.path.join(d, "a.wav"), os.path.join(d, "b.wav"), np.zeros((4800, 2), np.float32), 1000, 2000)
with wave.open(os.path.join(d, "b.wav")) as w:
    got = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").reshape(-1, 2)
check("resing: the written file is sample-for-sample the original outside the line",
      np.array_equal(got[:1000], pcm[:1000]) and np.array_equal(got[2000:], pcm[2000:]) and not got[1000:2000].any())
sr = 48000
mix = (rng.standard_normal((sr * 3, 2)) * .1).astype(np.float32)
old = (rng.standard_normal((sr * 3, 2)) * .05).astype(np.float32)
new = (rng.standard_normal((sr * 3, 2)) * .02).astype(np.float32)
out, g = resing.swap_vocal(mix, old, new, sr, 2 * sr, sr)
check("resing: everything outside the line is bit-identical", np.array_equal(out[:sr], mix[:sr]) and np.array_equal(out[2 * sr:], mix[2 * sr:]))
mid = slice(sr + sr // 4, 2 * sr - sr // 4)
check("resing: inside it is mix - old vocal + new vocal, loudness matched",
      np.allclose(out[mid], (mix + g * new - old)[mid], atol=1e-6) and 1.9 < g <= 2.0, g)
check("resing: the swap fades in from the untouched song", float(np.abs(out[sr] - mix[sr]).max()) < 1e-6)
out, g = resing.swap_vocal(mix, old * 0, new, sr, 2 * sr, sr)
check("resing: no old vocal to match = no gain change", g == 1.0)
hot = np.full((sr * 3, 2), .9, np.float32)
out, _ = resing.swap_vocal(hot, old * 0, np.full((sr * 3, 2), .5, np.float32), sr, 2 * sr, sr, match=False)
check("resing: never clips", float(np.abs(out).max()) <= 1.0)

print(f"\n{sum(results)}/{len(results)} passed")


def test_safety_checks():
    assert all(results)


if __name__ == "__main__":
    sys.exit(0 if all(results) else 1)
