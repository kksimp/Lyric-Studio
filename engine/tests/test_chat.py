"""Chat understanding checks: typical requests -> the right actions (runs the local model,
~25 s per request). Run:  .venv-llm/bin/python tests/test_chat.py"""
import json, os, subprocess, sys

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PY = os.path.join(HERE, ".venv-llm", "bin", "python")
R = os.path.expanduser("~/Music/Lyric Studio/Renders/von test/")
t = json.load(open(R + "Final 2026-10-17 20.15.00.words.json"))
lines = []
for n, txt in enumerate(t["lines"]):
    ws = [w for w in t["words"] if w["line"] == n]
    if ws:
        lines.append({"n": n + 1, "start": ws[0]["start"], "text": txt})
secs = [("Intro", 1, 3), ("Chorus", 4, 11), ("Verse 1", 12, 23), ("Chorus", 24, 31), ("Verse 2", 32, 49), ("Chorus", 50, 57), ("Outro", 58, 62)]
occ, sections = {}, []
for name, a, b in secs:
    occ[name] = occ.get(name, 0) + 1
    st = [l["start"] for l in lines if l["n"] == a][0]
    en = [l["start"] for l in lines if l["n"] == b][0] + 3
    sections.append({"name": name, "occurrence": occ[name], "first_line": a, "last_line": b, "start": st, "end": en})
PRESETS = ["Hard auto-tune (T-Pain)", "Natural pitch fix", "Big hook", "Spacey ad-lib", "Phone call", "Stutter drop",
           "Swell in", "Club pump", "Warm vocal", "Bright vocal"]
CTX = {"presets": PRESETS, "bpm": 81, "duration": 195.4, "playhead": 60.0, "playhead_line": 20, "sections": sections, "lines": lines,
       "take": "Final 2026-10-17 20.15.00",
       "layers": [{"name": "808 Half notes at 1:16.0, 52 Hz, -3 dB", "visible": True},
                  {"name": "Echo 0:23.0", "visible": True}]}

CASES = [
    # (request, check(actions) -> bool, what we expect)
    ("put auto-tune on the second chorus, the robotic kind",
     lambda a: any(x.get("effect") == "autotune" for x in a), "autotune"),
    ("stutter the word 'Kankakee' every time",
     lambda a: any(x.get("effect") == "stutter" for x in a), "stutter"),
    ("give me a reverse reverb swell into the first chorus",
     lambda a: any(x.get("effect") == "swell" for x in a), "swell"),
    ("pan line 12 hard left",
     lambda a: any(x.get("effect") == "pan" and (x.get("side") == "left" or float(x.get("position", 0)) < 0) for x in a), "pan left"),
    ("make the vocal brighter on verse 1",
     lambda a: any(x.get("effect") == "tone" and float(x.get("treble_db", 0)) > 0 for x in a), "tone brighter"),
    ("sidechain pump the beat in the last chorus",
     lambda a: any(x.get("effect") == "beat_pump" or "pump" in str(x.get("preset", "")).lower() for x in a), "beat_pump"),
    ("turn just the beat down 3 dB on line 40",
     lambda a: any(x.get("effect") == "volume" and float(x.get("gain_db", 0)) < 0 for x in a), "volume down"),
    ("use the spacey ad-lib preset on line 6",
     lambda a: any(x.get("type") == "apply_preset" and "spacey" in str(x.get("preset", "")).lower() for x in a), "apply_preset"),
    ("drop the beat out for line 23 right before the chorus",
     lambda a: any(x.get("type") == "add_song_effect" and x.get("effect") == "beat_dropout" for x in a), "beat_dropout"),
    ("add a filter build up over verse 2's last line into the chorus",
     lambda a: any(x.get("effect") == "filter_build" for x in a), "filter_build"),
    ("tape stop at the very end of the song",
     lambda a: any(x.get("effect") == "tape_stop" for x in a), "tape_stop"),
    ("fade the song out over the outro",
     lambda a: any(x.get("effect") == "fade_out" for x in a), "fade_out"),
    ("make the vocals on line 30 sound like they're on a phone",
     lambda a: any(x.get("effect") == "radio" or "phone" in str(x.get("preset", "")).lower() for x in a), "radio"),
    ("turn the vocal up a few dB on the first chorus",
     lambda a: any(x.get("effect") == "vocal_gain" and float(x.get("gain_db", x.get("amount_db", 0))) > 0 for x in a), "vocal_gain up"),
    ("make the echo on 0:23 faster, it takes too long to repeat",
     lambda a: any(x.get("type") in ("adjust_layer", "add_vocal_effect", "remove_layer") for x in a)
     and any((x.get("note") or x.get("echo_timing")) in ("16th", "8th-triplet") or (x.get("delay_ms") or 999) < 300 for x in a),
     "faster echo"),
    ("put reverb on the echo of 'Kankakee' every time",
     lambda a: any(x.get("effect") == "echo" and x.get("wash") for x in a) and not any(x.get("effect") == "reverb" for x in a),
     "washed echo, one action"),
    ("add backup vocals on the second chorus",
     lambda a: any(x.get("effect") == "ai_harmonies" for x in a), "AI backup vocals"),
    ("duplicate the 808 an octave lower",
     lambda a: any(x.get("type") == "duplicate_layer" and (x.get("pitch_change_semitones") == -12 or x.get("pitch_hz")) for x in a),
     "duplicate_layer an octave down"),
]

ok_n = 0
for req, check, what in CASES:
    r = subprocess.run([PY, os.path.join(HERE, "engine.py"), "chat"], input=json.dumps({"message": req, "context": CTX, "history": []}),
                       capture_output=True, text=True)
    try:
        out = json.loads(r.stdout.strip().splitlines()[-1])
    except Exception:  # noqa: BLE001
        out = {"actions": []}
    ok = check(out.get("actions") or [])
    ok_n += ok
    print(("PASS " if ok else "FAIL ") + f"{req!r} -> expect {what}" + ("" if ok else f"\n     got {json.dumps(out)[:400]}"), flush=True)
print(f"\n{ok_n}/{len(CASES)} passed")
sys.exit(0 if ok_n == len(CASES) else 1)
