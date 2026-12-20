"""Lyric polish: syllables, rhymes and flow notes (no models).
Run: python3 tests/test_polish.py   (or pytest)"""
import json, os, subprocess, sys

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
import polish  # noqa: E402

SONG = """#title: Test
#bpm: 90

[Verse 1]
I been working all night
Every window full of light
Money coming in slow
Watch the city start to glow
I keep my circle real small and I never let a stranger in my business at all
Ride
Back to the start of the fight
Nobody told me it was right

[Chorus]
Rising (yeah, yeah)
Rising up
"""


def test_syllables():
    counts = {"night": 1, "money": 2, "window": 2, "beautiful": 3, "video": 3, "maybe": 2, "people": 2,
              "situation": 4, "make": 1, "walked": 1, "wanted": 2}
    got = {w: polish.syllables(w) for w in counts}
    assert got == counts, got


def test_adlibs_dont_count():
    assert polish.line_syllables("Rising (yeah, yeah)") == polish.line_syllables("Rising")


def test_rhymes():
    k = polish.rhyme_key
    assert k("night") == k("light") == k("bite")
    assert polish.rhymes(k("slow"), k("glow")) and polish.rhymes(k("money"), k("honey"))
    assert polish.rhymes(k("ride"), k("night"))          # near rhyme: same vowel and ending
    assert not polish.rhymes(k("all"), k("night")) and not polish.rhymes(k("back"), k("slow"))


def test_numbering_matches_the_app():
    lines = polish.parse(SONG)
    assert [n for n, _, _ in lines] == list(range(10))
    assert lines[0] == (0, "I been working all night", "Verse 1") and lines[8][2] == "Chorus"


def test_flow_and_rhyme_notes():
    _, notes = polish.notes_for(polish.parse(SONG))
    kinds = {(x["line"], x["kind"]) for x in notes}
    assert (4, "long") in kinds and (5, "short") in kinds and (4, "rhyme") in kinds, kinds
    assert not any(x["line"] in (0, 1, 2, 3, 6, 7) for x in notes), notes   # good lines are left alone


def test_cli_without_model():
    r = subprocess.run([sys.executable, os.path.join(HERE, "engine.py"), "polish", "-"], input=SONG,
                       capture_output=True, text=True)
    out = json.loads(r.stdout)
    assert r.returncode == 0 and out["event"] == "done" and len(out["lines"]) == 10 and out["notes"]


def test_ideas_use_the_model_but_never_change_the_line():
    asked = []

    def fake(prompt, limit_gb=7.0, max_tokens=900, sampler=False, system=None, **_):
        asked.append(prompt)
        return 'Sure: ["Kept it small, never let a stranger near at all", "I keep my circle small"]'
    old = polish.ask_llm
    polish.ask_llm = fake
    try:
        lines = polish.parse(SONG)
        fix = polish.fix_line(lines, 4, "fit", 7.0)
        rh = polish.rhymes_for(lines, "night", 0, 7.0)
    finally:
        polish.ask_llm = old
    assert len(fix["options"]) == 2 and fix["original"] == lines[4][1] and fix["options"][0]["syllables"] > 0
    assert "swear" in asked[0] and "artist" in asked[0]
    assert "light" in rh["in_song"] and "fight" in rh["in_song"] and "night" not in rh["in_song"]


def test_no_model_installed_means_no_ideas():
    old = polish.ask_llm
    polish.ask_llm = lambda *a, **k: None
    try:
        fix = polish.fix_line(polish.parse(SONG), 4, "rhyme", 7.0)
    finally:
        polish.ask_llm = old
    assert fix["options"] == []


if __name__ == "__main__":
    fails = 0
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            try:
                fn()
                print("PASS", name)
            except Exception as e:  # noqa: BLE001
                fails += 1
                print("FAIL", name, repr(e))
    sys.exit(1 if fails else 0)
