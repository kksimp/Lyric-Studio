"""Chat: turn a plain-English request into concrete edit actions, with the local Qwen3.5 4B.

stdin: {"message": "...", "context": {...song map...}, "history": [{"user": "...", "assistant": "..."}]}
stdout: {"reply": "short sentence", "actions": [ ... ]}

The model only *proposes*; the app shows the steps and nothing happens until you tap "Do it".
"""
import json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
LLM_DIR = os.path.join(HERE, "models", "llm", "Qwen3.5-4B-MLX-4bit")

TOOLS = """You can use these actions (JSON objects). WHERE picks a moment, RANGE picks a stretch of time.

WHERE: {"here": true} (the playhead) | {"time": 76.4} | {"line": 24} (start of lyric line 24)
       | {"section": "Chorus", "occurrence": 2} (start of the 2nd chorus) | {"word": "Kankakee", "occurrence": 1}
RANGE: {"line": 24} | {"lines": [24, 31]} | {"section": "Chorus", "occurrence": 2} | {"here_seconds": 8}
       | {"time": [70.0, 80.0]} | {"whole_song": true}

1. {"type": "add_sound", "sound": S, "pattern": P, "bars": N, "where": WHERE, "volume_db": V}
   S: kick, snare, clap, hihat, openhat, crash, 808, bassdrop, impact, riser
   P: one (a single hit), every-beat, 8ths, 16ths, triplets, trap-rolls, backbeat (2 and 4), offbeat
   A riser ends at WHERE (it builds into it). bars only for patterns (default 4). volume_db optional (default -6).
2. {"type": "add_vocal_effect", "effect": E, "range": RANGE, "amount_db": A, "size": 0..1, "interval": I}
   E: reverb, echo, double, backup (quick pitch copies), ai_harmonies (the AI sings real harmonies; slower)
   size only for reverb; interval for backup: third-up, fifth-up, octave-up, third-down, octave-down.
3. {"type": "stretch_word", "word": "rising", "line": 24, "seconds": 0.3}   (negative = shorter)
4. {"type": "adjust_layer", "layer": "bass drop", "volume_change_db": 3, "move_seconds": 0.5}
5. {"type": "hide_layer" | "show_layer" | "remove_layer", "layer": "hi-hat"}
6. {"type": "hear_mix"}
7. {"type": "bake", "quality": "best" | "fast"}

Rules: use only these actions. Prefer the song map's line numbers and sections. If the request is unclear
or impossible, return no actions and ask a short question in "reply". Keep "reply" to one short sentence
that says what you'll do. Answer with only JSON: {"reply": "...", "actions": [...]}"""

EXAMPLES = [
    ("add a bass drop at the start of chorus 2",
     {"reply": "I'll drop an 808 bass drop where the second chorus starts.",
      "actions": [{"type": "add_sound", "sound": "bassdrop", "pattern": "one", "where": {"section": "Chorus", "occurrence": 2}}]}),
    ("trap hats through verse 2 and some reverb on the hook",
     {"reply": "Trap-roll hi-hats across verse 2, plus reverb on the first chorus.",
      "actions": [{"type": "add_sound", "sound": "hihat", "pattern": "trap-rolls", "bars": 8, "where": {"section": "Verse 2", "occurrence": 1}},
                  {"type": "add_vocal_effect", "effect": "reverb", "range": {"section": "Chorus", "occurrence": 1}, "size": 0.5}]}),
    ("make that drop louder",
     {"reply": "Turning the bass drop up 3 dB.",
      "actions": [{"type": "adjust_layer", "layer": "bass drop", "volume_change_db": 3}]}),
]


def song_map(ctx):
    out = [f"Tempo: {ctx.get('bpm', '?')} BPM. Song length {ctx.get('duration', 0):.1f} s. "
           f"Playhead at {ctx.get('playhead', 0):.1f} s (line {ctx.get('playhead_line', '?')})."]
    if ctx.get("sections"):
        out.append("Sections:")
        out += [f"  {s['name']} #{s['occurrence']}: lines {s['first_line']}-{s['last_line']}, {s['start']:.1f}-{s['end']:.1f} s"
                for s in ctx["sections"]]
    if ctx.get("lines"):
        out.append("Lyric lines (number, start s, text):")
        out += [f"  L{l['n']} {l['start']:.1f} {l['text'][:70]}" for l in ctx["lines"]]
    layers = ctx.get("layers") or []
    out.append("Current layers: " + (", ".join(f"{l['name']} ({'on' if l['visible'] else 'off'})" for l in layers) or "none"))
    return "\n".join(out)


def build_messages(req):
    msgs = [{"role": "system", "content": "You edit songs in a music app by choosing actions.\n" + TOOLS}]
    for q, a in EXAMPLES:
        msgs += [{"role": "user", "content": q}, {"role": "assistant", "content": json.dumps(a)}]
    for h in (req.get("history") or [])[-4:]:
        msgs += [{"role": "user", "content": h["user"]}, {"role": "assistant", "content": h["assistant"]}]
    msgs.append({"role": "user", "content": "SONG MAP\n" + song_map(req.get("context") or {}) + "\n\nREQUEST: " + req["message"]})
    return msgs


def parse(text):
    m = re.search(r"\{.*\}", text, re.S)
    if not m:
        return {"reply": text.strip()[:200] or "Sorry, I didn't get that.", "actions": []}
    try:
        d = json.loads(m.group(0))
    except json.JSONDecodeError:
        return {"reply": "Sorry, I got confused. Could you say that another way?", "actions": []}
    acts = [a for a in d.get("actions") or [] if isinstance(a, dict) and "type" in a]
    return {"reply": str(d.get("reply", ""))[:300], "actions": acts}


def main():
    req = json.loads(sys.stdin.read())
    from mlx_lm import load, generate
    from mlx_lm.sample_utils import make_sampler
    model, tok = load(LLM_DIR)
    prompt = tok.apply_chat_template(build_messages(req), add_generation_prompt=True, tokenize=False, enable_thinking=False)
    text = generate(model, tok, prompt, max_tokens=500, sampler=make_sampler(temp=0.0))
    print(json.dumps(parse(text)))


if __name__ == "__main__":
    main()
