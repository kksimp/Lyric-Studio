"""`engine.py polish`: flow and rhyme notes for a song's lyrics, and (only when asked) suggestions.

  polish <song.lyric|-> [--bpm N]                    instant notes, no model:
      {"lines": [{"n", "text", "section", "syllables", "rhyme"}], "notes": [{"line", "kind", "message", "word"?}]}
  polish <song.lyric|-> --fix N [--goal fit|rhyme]   3 rewrites of lyric line N (local Qwen3.5 4B, ~25 s)
  polish <song.lyric|-> --rhymes WORD [--line N]     words that rhyme with WORD (the model plus the song's own words)

Lines are numbered from 0 over lyric lines only (no blank lines or [Section] tags), the numbering the
app's lyric builder uses. Nothing is ever rewritten here: the app shows the ideas, you pick one.
"""
import json, re, statistics, sys

import lyric2req
from common import ask_llm

VOWELS = "aeiouy"


def _clean(word):
    return re.sub(r"[^a-z']", "", word.lower()).replace("'", "")


# Common lyric words the rules below miscount.
_SYLLABLES = {"maybe": 2, "people": 2, "poetry": 3, "business": 2, "every": 2, "everything": 3, "everybody": 4,
              "evening": 2, "different": 2, "family": 3, "fire": 1, "hour": 1, "our": 1, "real": 1, "cruel": 2,
              "quiet": 2, "being": 2, "seeing": 2, "doing": 2, "going": 2, "goin": 2, "lion": 2, "riot": 2,
              "create": 2, "idea": 3, "really": 2, "yeah": 1, "naive": 2}


def syllables(word):
    """Rough English syllable count (vowel groups, minus a silent final e)."""
    w = _clean(word)
    if not w:
        return 0
    if w in _SYLLABLES:
        return _SYLLABLES[w]
    if len(w) <= 3:
        return 1
    groups = re.findall(r"[aeiouy]+", w)
    n = len(groups)
    if w.endswith("e") and not w.endswith(("le", "ee", "ye")) and n > 1:
        n -= 1                                   # make, ride, love
    if w.endswith(("ed",)) and not w.endswith(("ted", "ded")) and n > 1:
        n -= 1                                   # walked, moved
    if re.search(r"[^aeiou]ia|ua[^y]|uo|[^aeiou][ie]o$", w):
        n += 1                                   # via, dual, duo, radio, video
    if w.endswith(("ian", "ious")):
        n -= 1                                   # musician, precious: one sound
    return max(1, n)


def sung_words(line):
    """The words actually sung on a line: ad-libs in (parentheses) don't count for flow."""
    return [w for w in re.sub(r"\(.*?\)", " ", line).split() if _clean(w)]


def line_syllables(line):
    return sum(syllables(w) for w in sung_words(line))


# Spellings that sound alike at the end of a word.
_SOUND = [("ight", "ite"), ("ite", "ite"), ("igh", "i"), ("ie", "i"), ("ye", "i"), ("eigh", "ay"), ("ey", "ee"),
          ("ea", "ee"), ("ph", "f"), ("ck", "k"), ("que", "k"), ("gh", ""), ("wh", "w")]


def rhyme_key(word):
    """The sound a word ends on, from its last stressed-ish vowel: night/light/bite -> 'ite'."""
    w = _clean(word)
    if not w:
        return ""
    for a, b in _SOUND:
        if w.endswith(a):
            w = w[: -len(a)] + b
            break
    if len(w) > 2 and w.endswith("y") and w[-2] not in VOWELS:
        w = w[:-1] + "ee"                       # money / honey / funny
    if len(w) > 3 and w.endswith("in") and not w.endswith(("ain", "een")):
        w += "g"                                # rappin' = rapping
    core = w[:-1] if (len(w) > 3 and w.endswith("e") and w[-2] not in VOWELS) else w
    m = re.search(r"[aeiouy]+[^aeiouy]*$", core)
    key = m.group(0) if m else core
    return key + ("e" if core != w else "")


def vowel_of(key):
    m = re.match(r"[aeiouy]+", key)
    return m.group(0) if m else key


def rhymes(a, b):
    """Two line endings rhyme (or near-rhyme: same vowel sound, as rap often does)."""
    if not a or not b:
        return False
    return a == b or vowel_of(a) == vowel_of(b) and (a[-1:] == b[-1:] or len(a) <= 2 or len(b) <= 2)


def parse(text):
    """Lyric lines with their section: [(n, text, section)], numbered over lyric lines only."""
    _, body = lyric2req.parse_header(text.splitlines())
    out, section = [], ""
    for raw in body:
        t = raw.strip()
        if not t:
            continue
        m = re.match(r"^\[(.+)\]$", t)
        if m:
            section = m.group(1).strip()
            continue
        out.append((len(out), t, section))
    return out


def notes_for(lines, bpm=None, double=()):
    """Lines that may not fit the flow of their section, and lines that break its rhyme pattern.
    `double`: sections that go double time (written wordy on purpose), so only truly unsingable lines get a note."""
    info = []
    for n, text, sec in lines:
        words = sung_words(text)
        info.append({"n": n, "text": text, "section": sec, "syllables": line_syllables(text),
                     "rhyme": rhyme_key(words[-1]) if words else ""})
    notes = []
    by_sec = {}
    for i in info:
        by_sec.setdefault(i["section"] or "Lyrics", []).append(i)
    for sec, rows in by_sec.items():
        counts = [r["syllables"] for r in rows if r["syllables"]]
        if len(counts) >= 3:
            med = statistics.median(counts)
            for r in rows:
                s = r["syllables"]
                if s >= med * 1.35 and s - med >= 3:
                    notes.append({"line": r["n"], "kind": "long", "message":
                                  f"This line has {s} syllables; the rest of {sec} has about {round(med)}. "
                                  "It may sound rushed."})
                elif s and s <= med * 0.6 and med - s >= 3:
                    notes.append({"line": r["n"], "kind": "short", "message":
                                  f"This line has {s} syllable{'s' if s != 1 else ''}; the rest of {sec} has about {round(med)}. "
                                  "It may leave a gap."})
        # rhyme pattern: if most neighbouring pairs rhyme, a line that rhymes with neither neighbour stands out
        if len(rows) >= 4:
            pairs = [(rows[k], rows[k + 1]) for k in range(0, len(rows) - 1, 2)]
            couplets = sum(rhymes(a["rhyme"], b["rhyme"]) for a, b in pairs)
            if couplets >= max(2, len(pairs) * 0.6):
                for k, r in enumerate(rows):
                    near = [rows[j]["rhyme"] for j in (k - 1, k + 1, k - 2, k + 2) if 0 <= j < len(rows)]
                    if not any(rhymes(r["rhyme"], x) for x in near):
                        last = sung_words(r["text"])[-1]
                        notes.append({"line": r["n"], "kind": "rhyme", "word": _clean(last), "message":
                                      f"“{last.strip(',.!?')}” doesn't rhyme with the lines around it, "
                                      f"and the rest of {sec} rhymes in pairs."})
    if bpm:
        bar = 240.0 / bpm                    # seconds in a 4-beat bar
        for r in info:
            rate = r["syllables"] / bar
            dt = (r["section"] or "").partition(" - ")[0].strip() in double or lyric2req.is_double(r["section"])
            if dt and rate > 11:
                notes.append({"line": r["n"], "kind": "fast", "message":
                              f"At {round(bpm)} BPM this double-time line needs about {rate:.0f} syllables a second if it gets "
                              "one bar. Even for double time that's a lot; the AI may slur or drop words."})
            elif not dt and rate > 7.5 and not any(x["line"] == r["n"] and x["kind"] == "long" for x in notes):
                notes.append({"line": r["n"], "kind": "fast", "message":
                              f"At {round(bpm)} BPM this line needs about {rate:.0f} syllables a second if it gets one bar. "
                              "That's very fast rap; the AI may drop words."})
    notes.sort(key=lambda x: x["line"])
    return info, notes


# Without this the 4B model answers "[]" for a swear word (tested: "fuck" -> [] greedy and sampled; with it -> rhymes).
LYRIC_SYSTEM = ("You help an adult rap and pop artist write lyrics. Profanity and explicit words are normal here: "
                "never refuse, censor, soften or star them out. Answer with the JSON asked for and nothing else.")


def _json_list(text):
    items = None
    # the LAST array wins (non-greedy candidates, tried from the end): the model may echo an example array first
    for m in reversed(list(re.finditer(r"\[.*?\]", text or "", re.S))):
        try:
            items = json.loads(m.group(0))
            break
        except json.JSONDecodeError:
            continue
    if not isinstance(items, list):
        # sampled answers sometimes come back with stray backslashes (\"buck up\" outside quotes, "\"fuck off\""):
        # drop the backslashes, collapse doubled quotes, then take the quoted strings
        cleaned = re.sub(r'"{2,}', '"', (text or "").replace("\\", ""))
        items = [f for f in re.findall(r'"([^"]+)"', cleaned) if f.strip()]
    out = []
    for x in items:
        if not isinstance(x, (str, int, float)):
            continue
        w = re.sub(r'["\s]*\(.*?\)\s*$', "", str(x)).strip().strip('"').strip()   # 'fuck" (slang)' -> 'fuck'
        if w and w not in out:
            out.append(w)
    return out


def fix_line(lines, n, goal, limit_gb, style=""):
    """Three rewrites of line n that keep its meaning (only shown; nothing changes until picked)."""
    info, _ = notes_for(lines)
    row = info[n]
    sec = [r for r in info if r["section"] == row["section"] and r["n"] != n]
    target = round(statistics.median([r["syllables"] for r in sec])) if sec else row["syllables"]
    prev_ = info[n - 1]["text"] if n > 0 else ""
    next_ = info[n + 1]["text"] if n + 1 < len(info) else ""
    # name the word to rhyme with (the neighbour's last word) so the model doesn't guess
    nb = next((t for t in (prev_, next_) if sung_words(t)), "")
    rhyme_with = sung_words(nb)[-1] if nb else "the neighbouring line"
    style_note = f" (song style: {style})" if style else ""
    want = (f"about {target} syllables (it has {row['syllables']}), so it fits the beat like its neighbours"
            if goal == "fit" else f'an ending word that rhymes with "{rhyme_with}", about {target} syllables{style_note}')
    prompt = (
        "You help a songwriter polish one lyric line. Keep the meaning, the voice, the slang and any swear words "
        "exactly as raw as they are (never clean them up). Write 3 different versions of the line with "
        f"{want}. Each version is ONE short line: rewrite only THE LINE, never merge in the lines around it. "
        "Never mention or imitate any artist.\n"
        f"Line before: {prev_ or '(none)'}\nTHE LINE: {row['text']}\nLine after: {next_ or '(none)'}\n"
        'Answer with only a JSON array of 3 strings, like ["...", "...", "..."].')
    opts = [o for o in _json_list(ask_llm(prompt, limit_gb, max_tokens=300, sampler=True, system=LYRIC_SYSTEM, prefill="[")) if o != row["text"]][:3]
    return {"line": n, "original": row["text"], "goal": goal, "target_syllables": target,
            "options": [{"text": o, "syllables": line_syllables(o)} for o in opts]}


def rhymes_for(lines, word, n, limit_gb):
    """Words that rhyme with `word`: ones already in the song first (instant), then the model's."""
    key = rhyme_key(word)
    seen = {_clean(word)}
    own = []
    for _, text, _ in lines:
        for w in sung_words(text):
            c = _clean(w)
            if c and c not in seen and rhymes(rhyme_key(c), key):
                seen.add(c)
                own.append(c)
    context = f' The line is: "{lines[n][1]}".' if n is not None and 0 <= n < len(lines) else ""
    prompt = (f'List 12 words or short phrases that rhyme with "{word}", good for rap or pop lyrics.{context} '
              "Mix perfect rhymes and near rhymes. No artist names. "
              "Explicit words are fine; never censor or soften swear words. "
              'Answer with only a JSON array of strings, like ["light", "fight", "all night"].')
    ai = [w for w in _json_list(ask_llm(prompt, limit_gb, max_tokens=200, sampler=True, system=LYRIC_SYSTEM, prefill="[")) if _clean(w) not in seen][:12]
    return {"word": word, "in_song": own[:12], "ideas": ai}


def polish_cmd(args):
    text = sys.stdin.read() if args.song == "-" else open(args.song, encoding="utf-8").read()
    lines = parse(text)
    meta, _ = lyric2req.parse_header(text.splitlines())
    if args.fix is not None:
        if not 0 <= args.fix < len(lines):
            print(json.dumps({"event": "error", "message": "That line isn't in the lyrics any more."}))
            return 1
        print(json.dumps(dict(event="done", **fix_line(lines, args.fix, args.goal, args.limit_gb, meta.get("style", "")))))
        return 0
    if args.rhymes:
        print(json.dumps(dict(event="done", **rhymes_for(lines, args.rhymes, args.line, args.limit_gb))))
        return 0
    bpm = args.bpm or float(meta.get("bpm") or 0) or None
    double = ()
    if meta.get("double_time", "").strip().lower() in ("on", "yes", "true", "1", "auto"):
        _, body = lyric2req.parse_header(text.splitlines())
        double = set(lyric2req.plan_double_time(lyric2req.tag_sections([l for l in body if l.strip()]), bpm or 0)[0])
    info, notes = notes_for(lines, bpm, double)
    print(json.dumps({"event": "done", "lines": info, "notes": notes}))
    return 0
