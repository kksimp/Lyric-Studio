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
RANGE: {"word": "shit", "occurrence": "all"} (just that word, every time it's sung; or a number for one time)
       | {"phrase": "took her to the O", "word": "O", "occurrence": "all"} (only the word "O" inside that
         phrase, every time the phrase is sung; leave out "word" to cover the whole phrase)
       | {"line": 24} | {"lines": [24, 31]} | {"section": "Chorus", "occurrence": 2} | {"here_seconds": 8}
       | {"time": [70.0, 80.0]} | {"whole_song": true} | {"from": WHERE, "to": WHERE}
         (e.g. {"from": {"time": 76.4}, "to": {"section": "Verse 2", "occurrence": 1}} = from 76.4 s until verse 2 starts)

1. {"type": "add_sound", "sound": S, "pattern": P, "bars": N, "where": WHERE, "range": RANGE, "volume_db": V,
    "fade_out_seconds": F, "match_bass_at": WHERE}
   S: kick, snare, clap, hihat, openhat, crash, 808, bassdrop, impact, riser
   P: one (a single hit), every-beat, half (boom ... boom, every 2 beats), whole (once per bar), 8ths, 16ths,
      triplets, trap-rolls, backbeat (2 and 4), offbeat
   Use "where" for a start point (patterns then run for "bars", default 4), or "range" to fill a stretch
   (e.g. "from the drop until the next verse" = {"from": {"time": <drop>}, "to": {"section": <next verse>, "occurrence": 1}}).
   fade_out_seconds fades the end. match_bass_at tunes an 808/kick/bassdrop to the bass note heard at that moment.
   A riser ends at WHERE (it builds into it). volume_db optional (default -6).
2. {"type": "add_vocal_effect", "effect": E, "range": RANGE, "amount_db": A, "size": 0..1, "interval": I}
   E: reverb, echo, double, ai_harmonies (the AI sings real backing vocals; use this for "backup vocals"),
      backup (quick pitch-shifted copies; only if the user asks for quick/robotic/pitch-shifted ones),
      radio (thin telephone/radio voice), vocal_gain (turn the vocal up/down: "gain_db": +4 or -4),
      autotune ("style": "hard" = robotic T-Pain, "natural" = subtle pitch fix; or "strength": 0..1),
      stutter (repeats the start of the range: "s-s-s-stop"; "note": 32nd | 16th | 8th),
      swell (reverse-reverb rush building INTO the range; "size": 0..1),
      pan ("side": left | right | center | sweep, or "position": -1..1; sweep = auto-pan side to side),
      tone ("bass_db": -12..12, "treble_db": -12..12; warmer = more bass/less treble, brighter = more treble)
   echo timing: "note": 16th | 8th-triplet | 8th | dotted-8th | quarter, or "delay_ms": 150 for an exact time
   ("faster/tighter echo" = 16th or a smaller delay_ms; "slower" = quarter).
   A word RANGE puts the effect on just that word (an echo then repeats only that word).
   echo can take "wash": 0..1 = reverb on the echoes (delay into reverb, "washed" or "spacey" echo):
   use it for "reverb on the echo", "echo that blooms", "echo into reverb"; it's one action, not two.
   size only for reverb; interval for backup: third-up, fifth-up, octave-up, third-down, octave-down.
2b. {"type": "add_song_effect", "effect": F, "range": RANGE, "direction": "up" | "down", "depth_db": -60}
   F: beat_dropout (the beat cuts out, vocal stays, e.g. "drop the beat before the chorus"),
      filter_build (muffled beat opening up over the range = a build-up; direction "down" closes it),
      tape_stop (everything slows to a stop at the end of the range), fade_in, fade_out,
      beat_pump (the beat ducks on every beat, sidechain pumping; "depth_db": -8),
      volume (turn the whole song up/down over the range: "gain_db": +3 or -3; "part": "beat" to change only the beat)
2c. {"type": "apply_preset", "preset": NAME, "range": RANGE}: a saved set of effects in one go. Use it when the
    request names a preset or clearly matches one in the song map's "Presets" list.
3. {"type": "stretch_word", "word": "rising", "line": 24, "seconds": 0.3}   (negative = shorter)
   An explicit tone: add "pitch_hz": 30 (the note's frequency; for 808/kick/bassdrop/impact).
4. {"type": "adjust_layer", "layer": "bass drop", "volume_change_db": 3, "move_seconds": 0.5,
    "pitch_hz": 30, "pitch_change_semitones": -12}   (use only the fields that change)
   For an effect layer you can also change: "note" (echo timing: 16th, 8th-triplet, 8th, dotted-8th, quarter),
   "delay_ms", "wash" (0..1), "repeats" (0..1), "size" (reverb 0..1), "amount_db" (new level).
4b. {"type": "duplicate_layer", "layer": "808", "pitch_hz": 30, "volume_change_db": 0, "move_seconds": 0}
    = an exact copy of a layer, with only the given fields changed (e.g. a second 808 an octave lower).
5. {"type": "hide_layer" | "show_layer" | "remove_layer", "layer": "hi-hat"}
6. {"type": "hear_mix"}
7. {"type": "bake", "quality": "best" | "fast"}

Several things at once: one action per effect or sound. "reverb and echo" = two add_vocal_effect actions
(reverb and echo) on the same RANGE; but "reverb on the echo" / "reverb echo" = one echo with "wash". Never drop part of a request.

Timing: everything you add lands on the song's beat by default (patterns start on the first beat of a bar,
single hits on a beat). Only if the user asks for exact or off-beat timing ("exactly at 1:16.2", "off the
beat", "between beats") add "free_timing": true to that action.

Layers: only the layers listed in the song map can be adjusted, hidden or removed. Sounds that are already in
the take's audio (e.g. a bass drop that was baked in earlier) are NOT layers: to build on them, add new layers
(use match_bass_at to match their note). Never adjust a layer that isn't listed.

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
    ("around 1:16 when the bass drop hits, keep that deep bass going as heavy hits for the rest of the chorus and fade it out when the next verse starts",
     {"reply": "I'll add heavy 808 hits in the drop's note from 1:16 to the next verse, fading out as it starts.",
      "actions": [{"type": "add_sound", "sound": "808", "pattern": "half",
                   "range": {"from": {"time": 76.4}, "to": {"section": "Verse 2", "occurrence": 1}},
                   "match_bass_at": {"time": 76.4}, "fade_out_seconds": 2.0, "volume_db": -4}]}),
    ("every time I say damn, add a backup vocal or an echo repeating it in the background",
     {"reply": "I'll have the AI sing a backing vocal on every \"damn\" and add an echo on just that word.",
      "actions": [{"type": "add_vocal_effect", "effect": "ai_harmonies", "range": {"word": "damn", "occurrence": "all"}, "amount_db": -6},
                  {"type": "add_vocal_effect", "effect": "echo", "range": {"word": "damn", "occurrence": "all"}, "amount_db": -8}]}),
    ("whenever I say 'keep it moving', put reverb on the echo of 'moving'",
     {"reply": "A washed echo (reverb on the repeats) on \"moving\" every time you say \"keep it moving\".",
      "actions": [{"type": "add_vocal_effect", "effect": "echo", "wash": 0.7,
                   "range": {"phrase": "keep it moving", "word": "moving", "occurrence": "all"}}]}),
    ("add reverb and echo on the last line",
     {"reply": "Reverb and echo on the last line.",
      "actions": [{"type": "add_vocal_effect", "effect": "reverb", "range": {"line": 62}},
                  {"type": "add_vocal_effect", "effect": "echo", "range": {"line": 62}}]}),
    ("for the 808 you added around 1:16, layer an exact duplicate but at 30 hz",
     {"reply": "I'll copy the 1:16 808 layer and tune the copy to 30 Hz.",
      "actions": [{"type": "duplicate_layer", "layer": "808 at 1:16", "pitch_hz": 30}]}),
    ("cut the beat out for the last line before chorus 2, then build it back in",
     {"reply": "The beat drops out on line 23, then a filter build-up leads into chorus 2.",
      "actions": [{"type": "add_song_effect", "effect": "beat_dropout", "range": {"line": 23}},
                  {"type": "add_song_effect", "effect": "filter_build", "range": {"line": 22}, "direction": "up"}]}),
    ("hard autotune on the chorus and pan the ad-libs on line 9 to the right",
     {"reply": "Hard auto-tune on the first chorus, and line 9 panned right.",
      "actions": [{"type": "add_vocal_effect", "effect": "autotune", "style": "hard", "range": {"section": "Chorus", "occurrence": 1}},
                  {"type": "add_vocal_effect", "effect": "pan", "side": "right", "range": {"line": 9}}]}),
    ("make the beat pump through verse 2 and turn the whole song down 2 dB in the outro",
     {"reply": "Sidechain pumping on the beat through verse 2, and the outro 2 dB quieter.",
      "actions": [{"type": "add_song_effect", "effect": "beat_pump", "range": {"section": "Verse 2", "occurrence": 1}},
                  {"type": "add_song_effect", "effect": "volume", "gain_db": -2, "range": {"section": "Outro", "occurrence": 1}}]}),
    ("use my big hook preset on the last chorus",
     {"reply": "The Big hook preset on the last chorus.",
      "actions": [{"type": "apply_preset", "preset": "Big hook", "range": {"section": "Chorus", "occurrence": 3}}]}),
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
    if ctx.get("take"):
        out.append(f"Take: {ctx['take']}  (anything after '+' in the name is already baked into its audio)")
    if ctx.get("liked_effects"):
        out.append("Effects the user likes (from their sound profile): " + ", ".join(ctx["liked_effects"]) + ". "
                   "Lean on these when they ask for effects, flavor or 'make it hit', but use them TASTEFULLY: "
                   "only where they serve the moment (hooks, transitions, a single standout word or line), at most "
                   "one or two per section, never stacked all together and never over the whole song unless asked.")
    if ctx.get("presets"):
        out.append("Presets: " + ", ".join(ctx["presets"]))
    layers = ctx.get("layers") or []
    out.append("Current layers: " + (", ".join(f"{l['name']} ({'on' if l['visible'] else 'off'})" for l in layers)
                                     or "none (this take has no layers yet)"))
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


# ---------------------------------------------------------------- lyric editing (step 1 chat)

LYRIC_TOOLS = """You help write song lyrics. You see the lyric sheet with numbered lines (section tags like
[Chorus] are not numbered). Suggest concrete edits as actions (JSON objects):

1. {"type": "replace_line", "line": 12, "text": "the new line"}
2. {"type": "insert_after", "line": 12, "lines": ["new line", "another new line"]}   (line 0 = at the top)
3. {"type": "delete_line", "line": 12}
4. {"type": "add_section", "before_line": 5, "section": "Chorus"}

Keep the writer's voice, slang, rhyme scheme and syllable count (count syllables; a replacement should have
about the same number unless asked otherwise). Keep explicit words: the writer chose them, never censor.
For a request for ideas ("give me a rhyme for line 4", "3 options for the hook"), give up to 3 alternatives as
separate replace_line actions on the same line. Only touch the lines the request is about. If it's unclear
which line, ask a short question with no actions. Keep "reply" to one or two short sentences.
Answer with only JSON: {"reply": "...", "actions": [...]}"""

LYRIC_EXAMPLES = [
    ("make line 2 rhyme with line 1",
     {"reply": "Line 2 now ends on a rhyme for \"night\".",
      "actions": [{"type": "replace_line", "line": 2, "text": "Pull up in the whip and we ride till it's light"}]}),
    ("give me 3 options for line 5, more aggressive",
     {"reply": "Three harder takes on line 5, same flow.",
      "actions": [{"type": "replace_line", "line": 5, "text": "Run up on me wrong and you're gone in a flash"},
                  {"type": "replace_line", "line": 5, "text": "Talk that talk again and I'm taking your stash"},
                  {"type": "replace_line", "line": 5, "text": "Step in my lane and you crash in a flash"}]}),
    ("add a 4 line pre-chorus before the chorus",
     {"reply": "A 4-line pre-chorus to build into the chorus.",
      "actions": [{"type": "add_section", "before_line": 9, "section": "Pre-Chorus"},
                  {"type": "insert_after", "line": 8, "lines": ["Feel it coming up", "Turn it up, turn it up",
                                                                 "Hands high, can't stop", "Here it comes, let it drop"]}]}),
]


def lyric_sheet(ctx):
    out = [f"Title: {ctx.get('title', '')}", f"Style: {ctx.get('style', '')}", "Lyric sheet:"]
    n = 0
    for raw in (ctx.get("lyrics") or "").splitlines():
        t = raw.strip()
        if not t:
            out.append("")
        elif t.startswith("[") and t.endswith("]"):
            out.append(t)
        else:
            n += 1
            out.append(f"{n}: {t}")
    return "\n".join(out)


def build_lyric_messages(req):
    msgs = [{"role": "system", "content": LYRIC_TOOLS}]
    for q, a in LYRIC_EXAMPLES:
        msgs += [{"role": "user", "content": q}, {"role": "assistant", "content": json.dumps(a)}]
    for h in (req.get("history") or [])[-4:]:
        msgs += [{"role": "user", "content": h["user"]}, {"role": "assistant", "content": h["assistant"]}]
    msgs.append({"role": "user", "content": lyric_sheet(req.get("context") or {}) + "\n\nREQUEST: " + req["message"]})
    return msgs


def main():
    req = json.loads(sys.stdin.read())
    from mlx_lm import load, generate
    from mlx_lm.sample_utils import make_sampler
    model, tok = load(LLM_DIR)
    lyrics = req.get("mode") == "lyrics"
    msgs = build_lyric_messages(req) if lyrics else build_messages(req)
    prompt = tok.apply_chat_template(msgs, add_generation_prompt=True, tokenize=False, enable_thinking=False)
    # lyric ideas get a little variety; mix edits stay deterministic
    sampler = make_sampler(temp=0.7, top_p=0.9) if lyrics else make_sampler(temp=0.0)
    # 800 for both modes: mix edits were cut off at 500
    text = generate(model, tok, prompt, max_tokens=800, sampler=sampler)
    print(json.dumps(parse(text)))


if __name__ == "__main__":
    main()
