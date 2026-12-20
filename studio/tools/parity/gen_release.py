"""Writes src/release/testdata/: the app's engine/release.py on a made-up take (words, lyric
sheet, swears, release info, an exported WAV), so the AIL port is checked against it.
  python3 tools/parity/gen_release.py APP_CHECKOUT      (from studio/)"""
import datetime, json, os, sys, tempfile, wave

import numpy as np

sys.path.insert(0, os.path.join(sys.argv[1], "engine"))
os.environ["LYRIC_STUDIO_HOME"] = tempfile.mkdtemp(prefix="ls-home-")
import release, safety  # noqa: E402

D = "src/release/testdata"
os.makedirs(D, exist_ok=True)
LYRIC = """#title: Night Drive
#status: in-progress
#style: dark trap, 808s

[Verse 1]
I take the car out when the city sleeps
Shit gets heavy but I keep it neat
[Chorus x2]
Ride with me, ride with me
J-J-J-Just ride
"""
open(os.path.join(D, "take.lyric"), "w").write(LYRIC)
W = lambda line, word, s, e, **kw: dict(line=line, word=word, start=s, end=e, **kw)
timing = {"lines": ["I take the car out when the city sleeps", "Shit gets heavy but I keep it neat",
                    "Ride with me, ride with me", "J-J-J-Just ride", "Ride with me, ride with me", "J-J-J-Just ride"],
          "words": [W(0, "I", 1.0, 1.2), W(0, "take", 1.2, 1.5), W(0, "the", 1.5, 1.6), W(0, "car", 1.6, 2.0),
                    W(0, "out", 2.0, 2.3, skipped=True), W(0, "yeah", 2.3, 2.5, adlib=True), W(0, "sleeps", 2.6, 3.0, heard="sleep", use="sung"),
                    W(1, "Shit", 3.5, 3.8), W(1, "gets", 3.8, 4.0), W(1, "heavy", 4.0, 4.4), W(1, "uh", 4.4, 4.5, extra=True),
                    W(1, "neat", 4.6, 5.0), W(1, "hoes", 5.0, 5.2), W(1, "Hollywood", 5.2, 5.6),
                    W(2, "Ride", 11.0, 11.3), W(2, "with", 11.3, 11.5), W(2, "me", 11.5, 11.8), W(3, "J-", 12.0, 12.1),
                    W(3, "J-", 12.1, 12.2), W(3, "Just", 12.2, 12.5), W(3, "ride", 12.5, 13.0), W(3, "word", 13.0, 13.2, extra=True, use="lyric"),
                    W(4, "Ride", 20.0, 20.3), W(5, "ride", 20.4, 20.9), W(5, "(let's go)", 21.0, 21.5, adlib=True)]}
json.dump(timing, open(os.path.join(D, "take.words.json"), "w"), indent=1)
out = {}
out["swears"] = [w["word"] for w in release.swears(timing)]
out["profane"] = {w: release.is_profane(w) for w in ["fuck", "Fuckin'", "ho", "hoes", "hold", "Hollywood", "dickens", "dick", "MOTHERFUCKER", "shiitake", ""]}
out["shown"] = [w["text"] for w in release.shown_words(timing)]
out["lyrics_sung"] = release.lyrics_sung(timing, os.path.join(D, "take.lyric"))
out["lyrics_sung_no_sheet"] = release.lyrics_sung(timing)
out["lyrics_plain"] = release._lyrics_plain(os.path.join(D, "take.lyric"))
out["join"] = release._join(["J-", "J-", "Just", "ride", "it"])
out["art_prompt"] = release.art_prompt("Night Drive", "dark trap", LYRIC + "\nthe glock in the night, my city lights, the city lights, a drive, my heart [the hook] (the noise)")
out["art_prompt_empty"] = release.art_prompt("x", "", "hello")
out["safe"] = [release._safe(s) for s in ["AC/DC: Live", "  ", "a\\b"]]
out["rules"] = {str(d): release.amuse_rules_check(datetime.date.fromisoformat(d)) for d in ["2026-10-18", "2026-10-19", "2026-11-10", "2026-12-19"]}
meta = {"title": "Night Drive", "artist": "Fearful Avoidant", "featured": ["Drake"], "genre": "Hip-Hop", "subgenre": "Trap",
        "style": "dark trap like Travis Scott", "songwriters": ["Kaleb Simpson"], "art_prompt": "city at night"}
checks = []
release.name_check(lambda n, ok, d, todo=False: checks.append({"name": n, "ok": ok, "detail": d, "todo": todo}), meta, meta["artist"])
out["name_check"] = checks
info = {"title": "Night Drive", "artist": "Fearful Avoidant", "featured": ["Drake"], "genre": "Hip-Hop", "subgenre": "Trap",
        "language": "English", "explicit": True, "songwriters": ["Kaleb Simpson"], "composer": "Kaleb Simpson", "lyricist": "Kaleb Simpson",
        "producer": "Fearful Avoidant", "performer": "Fearful Avoidant", "label": "", "release_date": "", "isrc": "",
        "files": {"audio": "Night Drive.wav", "lyrics": "Lyrics.txt"}}
out["release_text"] = release._release_text(info, [{"name": "Loudness", "ok": True, "detail": "-14.0 LUFS", "todo": False},
                                                   {"name": "Lyrics", "ok": True, "detail": "x", "todo": True},
                                                   {"name": "Cover art", "ok": False, "detail": "none", "todo": True}])
# an exported master of a made-up take
sr = 48000
t = np.arange(sr * 35) / sr
x = 0.3 * np.sin(2 * np.pi * 110 * t) * (0.6 + 0.4 * np.sin(2 * np.pi * 0.5 * t)) + 0.1 * np.sin(2 * np.pi * 1760 * t)
pcm = (np.stack([x, 0.8 * x], 1) * 32767).round().astype("<i2")
tmp = tempfile.mkdtemp()
with wave.open(os.path.join(tmp, "take.wav"), "wb") as w:      # release_test.ail makes the same file
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(sr); w.writeframes(pcm.tobytes())
e = release.export(os.path.join(tmp, "take.wav"), os.path.join(tmp, "master.wav"), bits=16)
out["export"] = {k: e[k] for k in ("lufs_before", "lufs", "true_peak", "sample_rate", "channels", "bits", "codec", "seconds")}
json.dump(out, open(os.path.join(D, "release.json"), "w"), indent=1, ensure_ascii=False)
print(json.dumps({k: out[k] for k in ("swears", "shown", "art_prompt", "name_check", "export")}, indent=1))
print(out["lyrics_sung"])
