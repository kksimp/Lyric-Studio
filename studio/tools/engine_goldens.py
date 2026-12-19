#!/usr/bin/env python3
"""Goldens for the AIL port of the engine's song scripts (lane 15).

Runs the Python engine (lyric2req, polish, suggest, chat, common, render, compose) on the
songs in src/engine/testdata/songs/ and writes what it gives to src/engine/testdata/golden/.
The AIL tests compare their own output with these files, so the port gives the same bytes.
The model is never run: where the engine would ask the local AI, the prompt it would send is
recorded and a fixed answer is fed back.

usage: python3 tools/engine_goldens.py ENGINE_DIR      (./run.sh goldens does it for you)
"""
import contextlib, io, json, os, shutil, sys, tempfile, types

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "..", "src", "engine", "testdata")
engine = os.path.abspath(sys.argv[1])
sys.path.insert(0, engine)

import chat, common, compose, lyric2req, polish, render, suggest  # noqa: E402


def out(name, obj):
    os.makedirs(os.path.join(DATA, "golden"), exist_ok=True)
    with open(os.path.join(DATA, "golden", name + ".json"), "w") as f:
        json.dump(obj, f, indent=1, ensure_ascii=False)
        f.write("\n")


def captured(fn, *a):
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = fn(*a)
    return rc, buf.getvalue()


# Every prompt the engine would send to the local AI, with the fixed answer it gets here.
ASKED = []
ANSWERS = {"fix": '"Ride through the night and we never fold", "Rolling through the night, never fold" (x), '
                  '"We ride all night and never fold"]',
           "rhymes": 'light", "fight", "all night", "tonight", "bite", "night"]',
           "suggest": 'Here you go:\n[{"start":0,"end":1,"section":"Intro","reason":"lead in"},'
                      '{"start":2,"end":5,"section":"Verse 1","reason":"story"},'
                      '{"start":6,"end":9,"section":"Chorus","reason":"hook"},'
                      '{"start":10,"end":13,"section":"Verse","reason":"more story"},'
                      '{"start":14,"end":17,"section":"Chorus","reason":"hook again"},'
                      '{"start":18,"end":20,"section":"Bridge","reason":"change"},'
                      '{"start":21,"end":25,"section":"Chorus","reason":"last hook"},'
                      '{"start":26,"end":99,"section":"Outro","reason":"out of range"},'
                      '{"start":"x","end":1,"section":"Verse"},'
                      '{"start":3,"end":3,"section":"Solo","reason":"not a section"}]'}


def fake_ask(kind):
    def ask(prompt, limit_gb=7.0, max_tokens=900, sampler=False, system=None, prefill=None):
        ASKED.append({"kind": kind, "prompt": prompt, "limit_gb": limit_gb, "max_tokens": max_tokens,
                      "sampler": sampler, "system": system, "prefill": prefill})
        return (prefill or "") + ANSWERS[kind]
    return ask


def song_goldens(name, text):
    g = {"name": name}
    # lyric2req: the request file and the printed line, for a few seeds and models
    g["requests"] = []
    tmp = tempfile.mkdtemp()
    src = os.path.join(tmp, "song.lyric")
    with open(src, "w", encoding="utf-8", newline="") as f:
        f.write(text)
    for seed, lm, synth in ((42, None, None), (7, None, None), (99999, "acestep-5Hz-lm-4B-Q6_K.gguf",
                                                                  "acestep-v15-sft-Q8_0.gguf")):
        dst = os.path.join(tmp, "req.json")
        argv = ["lyric2req.py", src, dst, "--seed", str(seed)] + (["--lm", lm, "--synth", synth] if lm else [])
        old = sys.argv
        sys.argv = argv
        try:
            _, printed = captured(lyric2req.main)
        finally:
            sys.argv = old
        g["requests"].append({"seed": seed, "lm": lm, "synth": synth, "json": open(dst).read(),
                              "printed": printed.rstrip("\n")})
    shutil.rmtree(tmp)
    meta, body = lyric2req.parse_header(text.splitlines())
    g["meta"] = [[k, v] for k, v in meta.items()]
    g["body"] = body
    lines = [l for l in body if l.strip() and not lyric2req.re.match(r"^\s*\[.+\]\s*$", l)]
    size, starts = lyric2req.find_chorus(lines)
    g["find_chorus"] = [size, starts]
    g["heuristic"] = suggest.heuristic_suggestions(lines)
    nonblank = [l for l in body if l.strip()]
    g["tagged"] = lyric2req.tag_sections(nonblank)
    bpm = float(meta.get("bpm") or 0)
    g["double_plan"] = list(lyric2req.plan_double_time(g["tagged"], bpm))
    # polish notes, as `engine.py polish` prints them (with the file's bpm, and at 120)
    g["polish"] = []
    for b in (None, 120.0):
        args = types.SimpleNamespace(song="-", fix=None, rhymes=None, bpm=b, line=None, goal="fit", limit_gb=7.0)
        old = sys.stdin
        sys.stdin = io.StringIO(text)
        try:
            _, printed = captured(polish.polish_cmd, args)
        finally:
            sys.stdin = old
        g["polish"].append({"bpm": b, "printed": printed.rstrip("\n")})
    # every sung word: syllables and rhyme sound
    words = sorted({w for _, t, _ in polish.parse(text) for w in polish.sung_words(t)})
    g["words"] = [[w, polish.syllables(w), polish.rhyme_key(w)] for w in words]
    return g


def main():
    songs = sorted(f for f in os.listdir(os.path.join(DATA, "songs")) if f.endswith(".lyric"))
    for f in songs:
        with open(os.path.join(DATA, "songs", f), encoding="utf-8", newline="") as fh:
            text = fh.read()
        out(f[:-6], song_goldens(f[:-6], text))

    misc = {}
    # common
    misc["spell_number"] = [[s, common.spell_number(s)] for s in
                            [str(n) for n in list(range(0, 130)) + [200, 305, 808, 999, 1000, 1999, 2024, 9999]]
                            + ["007", "05", "12345", "1.5", "x9y"]]
    log = os.path.join(tempfile.mkdtemp(), "engine.log")
    with open(log, "w") as f:
        f.write("loading\n[DiT] Step 3/8\n  \nfootprint=1.2G\n" + "\n".join(f"line {i} " + "x" * (i * 40) for i in range(12))
                + "\n[LM-Phase2] Step 4, 1 active, 30 total codes\ndone\n")
    misc["log_tail"] = {"text": open(log).read(), "tail": common.log_tail(log), "tail3": common.log_tail(log, 3)}
    # render
    misc["planner_attempts"] = {m: render.planner_attempts(m) for m in common.MODES}
    misc["music_attempts"] = {m: render.music_attempts(m) for m in common.MODES}
    # compose
    misc["merge_regions"] = [[r, compose._merge_regions(r)] for r in
                             [[(10.0, 12.0), (1.0, 2.0), (2.5, 3.0), (30.0, 31.5), (31.0, 40.0)], [], [(5.0, 5.0)]]]
    # suggest with the AI: its prompt, and how its answer merges with the repeat finder
    polish.ask_llm = fake_ask("fix")
    hook = open(os.path.join(DATA, "songs", "hook.lyric"), encoding="utf-8").read()
    lines = polish.parse(hook)
    misc["fix_line"] = [polish.fix_line(lines, n, goal, 7.0, "chicago drill") for n, goal in ((4, "fit"), (5, "rhyme"), (0, "rhyme"))]
    polish.ask_llm = fake_ask("rhymes")
    misc["rhymes_for"] = [polish.rhymes_for(lines, "night", 6, 7.0), polish.rhymes_for(lines, "show", None, 7.0)]
    suggest.ask_llm = fake_ask("suggest")
    suggest.LLM_DIR = engine
    _, body = lyric2req.parse_header(hook.splitlines())
    slines = [l for l in body if l.strip() and not lyric2req.re.match(r"^\s*\[.+\]\s*$", l)]
    ai = suggest.llm_suggestions(slines, 7.0)
    misc["llm_suggestions"] = ai
    misc["merged"] = suggest.merge_suggestions(suggest.heuristic_suggestions(slines), ai, len(slines))
    args = types.SimpleNamespace(lyrics="-", fast=False, limit_gb=7.0)
    old = sys.stdin
    sys.stdin = io.StringIO(hook)
    try:
        _, printed = captured(suggest.suggest, args)
    finally:
        sys.stdin = old
    misc["suggest_printed"] = printed.rstrip("\n")
    misc["asked"] = ASKED
    misc["json_list"] = [[t, polish._json_list(t)] for t in [
        '["a", "b", "a"]', 'Sure: ["x"] then ["light", "fight (slang)", 3, {"a": 1}]', '[\\"buck up\\", ""fuck off""]',
        'no list here', '', '["one" (x)]']]
    # chat: the messages sent to the model, and how its answers are read
    req = {"message": "add a bass drop at 1:16", "history": [{"user": f"q{i}", "assistant": f"a{i}"} for i in range(6)],
           "context": {"bpm": 92, "duration": 187.25, "playhead": 76.44, "playhead_line": 24,
                       "sections": [{"name": "Chorus", "occurrence": 1, "first_line": 4, "last_line": 7, "start": 20.0, "end": 31.55}],
                       "lines": [{"n": 24, "start": 76.4, "text": "Took her to the O, yeah, took her to the O " * 3}],
                       "take": "Final 2026-12-01 + drop", "liked_effects": ["echo", "stutter"], "presets": ["Big hook"],
                       "layers": [{"name": "808 at 1:16", "visible": True}, {"name": "hi-hat", "visible": False}]}}
    lreq = {"mode": "lyrics", "message": "make line 2 rhyme", "history": [],
            "context": {"title": "T", "style": "drill", "lyrics": "[Verse]\nline one\n\n  line two  \n[Chorus]\nhook"}}
    misc["chat_messages"] = chat.build_messages(req)
    misc["chat_messages_empty"] = chat.build_messages({"message": "hi", "context": {}})
    misc["chat_lyric_messages"] = chat.build_lyric_messages(lreq)
    misc["chat_parse"] = [[t, chat.parse(t)] for t in [
        '{"reply": "ok", "actions": [{"type": "hear_mix"}, {"no": 1}, 5]}', 'nothing', '',
        'x {"reply": bad} y', 'Sure {"reply": "' + "r" * 400 + '", "actions": null}']]
    out("misc", misc)


if __name__ == "__main__":
    main()
