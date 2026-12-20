"""Convert a .lyric file into an acestep.cpp request JSON.

A .lyric file is plain text, one lyric line per line. Optional header lines at the
top set metadata, e.g.:
    #style: chicago drill, dark piano, sliding 808s
    #bpm: 0            (0 = let the planner LM choose)
    #duration: 190     (seconds; 0 = planner chooses)
    #key: F# minor
    #key_choices: A# minor|C minor (from the profile: with no key, each take picks one by seed)
    #bpm_range: 107-125 (from the song's sound profile: with bpm 0, each take picks a tempo in it by seed)
    #profile: Kaleb's Hard Mix (a song with a profile keeps its description exactly: the planner doesn't rewrite it)
    #planner_rewrite: on  (let the planner rewrite the description anyway)
    #section_style: verse=aggressive rap|chorus=melodic sung (from the profile: how each kind of part is performed)
    #double_time: on   (the Double time lyrics switch: wordy verses go double-time rap, the chorus drops to half-time)
    #double_time_beat: on (the Double time bass switch: drums and 808s at double speed, vocals at normal pace)
Lines already tagged like "[Chorus]" are kept as-is. Untagged files get sections
inferred: the most-repeated block of >= 4 consecutive lines becomes [Chorus], text
before the first chorus is [Intro], between choruses [Verse N], after the last [Outro].

usage: python3 lyric2req.py <file.lyric> <out.json> [--synth MODEL] [--lm MODEL] [--seed N]
"""
import json, re, sys

DEFAULT_STYLE = ("chicago drill rap, storytelling male rapper, dark menacing piano, "
                 "sliding 808 bass, hard hi-hats, ad-libs, gritty energetic delivery")


def parse_header(lines):
    meta, body = {}, []
    for ln in lines:
        m = re.match(r"^#\s*(\w+)\s*:\s*(.*)$", ln)
        if m and not body:
            meta[m.group(1).lower()] = m.group(2).strip()
        else:
            body.append(ln)
    return meta, expand_repeats(body)


# repeat markers (the app writes them out the same way when you type them: LyricFile.expandRepeats)
_END = re.compile(r"\s*(?:[\[(]\s*[x×]\s*(\d+)\s*[\])]|\s[x×](\d+))\s*$", re.I)        # "line [x2]", "line x2"
_ALONE = re.compile(r"^\s*[\[(]?\s*[x×]\s*(\d+)\s*[\])]?\s*$", re.I)                  # "[x2]" on its own line
_HEAD = re.compile(r"^\s*\[([^\]]*?)\s*(?:[x×]\s*(\d+))?\s*\](?:\s*[\[(]?\s*[x×]\s*(\d+)\s*[\])]?)?\s*$", re.I)


def expand_repeats(lines):
    """Writes out repeat markers so the AI and the word finder know exactly what is sung:
      "Lets get drunk [x5]"   -> that line 5 times
      "[Chorus x2]" header    -> the whole section twice (header repeated)
      "[x2]" on its own line  -> the section (or block) above it twice
    Counts are capped at 8."""
    out = []
    sec_start = 0            # index in `out` where the current section/block starts
    pending = None           # (header, count) of a "[Chorus x2]" section being collected
    def close_section():
        nonlocal pending
        if pending:
            head, n = pending
            trail = 0
            while len(out) > sec_start + 1 and not out[-1].strip():
                out.pop()
                trail += 1
            body = out[sec_start + 1:]
            for _ in range(n - 1):
                out.append("")
                out.append(head)
                out.extend(body)
            out.extend([""] * trail)
            pending = None
    for ln in lines:
        m = _HEAD.match(ln)
        if m and m.group(1).strip() and not _ALONE.match(ln):
            close_section()
            n = int(m.group(2) or m.group(3) or 1)
            head = "[" + m.group(1).strip() + "]"
            sec_start = len(out)
            out.append(head)
            if n > 1:
                pending = (head, min(n, 8))
            continue
        m = _ALONE.match(ln)
        if m:
            n = min(int(m.group(1)), 8)
            block = out[sec_start:]
            # the block above: from the section header (or after the last blank line)
            if not (block and block[0].startswith("[")):
                k = len(out)
                while k > sec_start and out[k - 1].strip():
                    k -= 1
                block = out[k:]
            while block and not block[-1].strip():
                block.pop()
            for _ in range(n - 1):
                out.append("")
                out.extend(block)
            continue
        if not ln.strip():
            out.append(ln)
            continue
        m = _END.search(ln)
        if m:
            n = min(int(m.group(1) or m.group(2)), 8)
            text = ln[:m.start()].rstrip()
            if text:
                out.extend([text] * n)
                continue
        out.append(ln)
    close_section()
    return out


def find_chorus(lines, min_len=4):
    """Longest block (>= min_len lines) that occurs at least twice; returns its start indices."""
    # compare without parenthetical ad-libs, which vary between repeats of a hook
    norm = [re.sub(r"\W+", " ", re.sub(r"\(.*?\)", "", l).lower()).strip() for l in lines]
    best = (0, [])
    n = len(norm)
    for size in range(min_len, n // 2 + 1):
        seen = {}
        for i in range(n - size + 1):
            seen.setdefault(tuple(norm[i:i + size]), []).append(i)
        for key, starts in seen.items():
            # keep non-overlapping occurrences
            occ = []
            for s in starts:
                if not occ or s >= occ[-1] + size:
                    occ.append(s)
            # prefer the block covering the most lines overall, then the longer block
            if len(occ) >= 2 and (size * len(occ), size) > (best[0] * len(best[1]), best[0]):
                best = (size, occ)
    return best


def tag_sections(lines):
    if any(re.match(r"^\s*\[.+\]\s*$", l) for l in lines):
        out, seen_tag = [], False
        for l in lines:   # ACE-Step lyrics put a blank line before each section tag
            if re.match(r"^\s*\[.+\]\s*$", l):
                if seen_tag and out and out[-1] != "":
                    out.append("")
                seen_tag = True
            out.append(l)
        return "\n".join(out)
    size, starts = find_chorus([l for l in lines])
    if not size:
        return "[Verse]\n" + "\n".join(lines)
    out, i, verse = [], 0, 1
    for s in starts:
        if s > i:
            label = "[Intro]" if i == 0 and s - i <= 4 else f"[Verse {verse}]"
            if label != "[Intro]":
                verse += 1
            out += [label] + lines[i:s] + [""]
        out += ["[Chorus]"] + lines[s:s + size] + [""]
        i = s + size
    if i < len(lines):
        out += ["[Outro]"] + lines[i:]
    return "\n".join(out).strip()


def tempo_from_range(text, seed):
    """'107-125' -> a whole BPM in that range, the same for the same seed (0 when there's no range)."""
    m = re.match(r"^\s*(\d+)\s*[-–]\s*(\d+)\s*$", text or "")
    if not m:
        return 0
    lo, hi = sorted((int(m.group(1)), int(m.group(2))))
    lo, hi = max(50, lo), min(200, hi)
    if lo > hi:
        return 0
    import random
    return random.Random(seed).randint(lo, hi)


def key_from_choices(text, seed):
    """'A# minor|C minor' -> one of them, the same for the same seed ('' when there are none)."""
    keys = [k.strip() for k in (text or "").split("|") if k.strip()]
    if not keys:
        return ""
    import random
    return random.Random(seed * 7 + 1).choice(keys)


_TEMPO_KEY = re.compile(r"^(?:\d{2,3}\s*bpm|(?:[a-g][#b]?\s+)?(?:minor|major)(?:\s+key)?)$", re.I)


def tidy_caption(text):
    """Tempo and key go to the model as numbers, never as words in the description (they can fight each
    other there): drops "117 BPM", "minor key", "A# minor" items from a comma list. Sentences are left alone."""
    parts = [w.strip() for w in (text or "").split(",")]
    kept = [w for w in parts if w and not _TEMPO_KEY.match(w)]
    return ", ".join(kept) if kept else (text or "").strip()


_KINDS = {"verse": "verse", "chorus": "chorus", "hook": "chorus", "refrain": "chorus", "pre-chorus": "pre-chorus",
          "prechorus": "pre-chorus", "pre": "pre-chorus", "bridge": "bridge", "intro": "intro", "outro": "outro"}


def parse_section_style(text):
    """'verse=aggressive rap|chorus=melodic sung' -> {'verse': 'aggressive rap', 'chorus': 'melodic sung'}"""
    out = {}
    for part in (text or "").split("|"):
        k, _, v = part.partition("=")
        k, v = _KINDS.get(k.strip().lower()), re.sub(r"[\[\]\n]", " ", v).strip()
        if k and v:
            out[k] = v
    return out


def apply_section_styles(lyrics, styles):
    """Adds the profile's one short direction to each section tag: [Verse 1] -> [Verse 1 - aggressive rap].
    A tag that already has its own direction ([Verse 2 - whispered]) is left alone: the song wins."""
    if not styles:
        return lyrics
    out = []
    for ln in lyrics.split("\n"):
        m = re.match(r"^\s*\[([^\]]+)\]\s*$", ln)
        if m and " - " not in m.group(1):
            name = m.group(1).strip()
            kind = section_kind(name)
            if kind in styles:
                ln = f"[{name} - {styles[kind]}]"
        out.append(ln)
    return "\n".join(out)


# Double time: the beat keeps its tempo; a double-time verse raps on the 16ths (about twice the syllables per
# bar) and the chorus drops to a half-time feel. Words make the speed, so only verses written wordy get it.
DT_MAX_BPM = 135          # above this a double-time verse is faster than the model can sing clearly
DT_DENSE = 13             # syllables a line that reads as a double-time verse (a 16th-note bar is 16)
DT_FALLBACK = 10          # with nothing that wordy, the wordiest verse still goes if it has at least this


def _sections(lyrics):
    """[(tag row, name, own direction or '', kind, [lyric lines])] from tagged lyrics."""
    out = []
    for i, ln in enumerate(lyrics.split("\n")):
        m = re.match(r"^\s*\[([^\]]+)\]\s*$", ln)
        if m:
            name, _, own = m.group(1).partition(" - ")
            out.append([i, name.strip(), own.strip(), section_kind(name), []])
        elif ln.strip() and out:
            out[-1][4].append(ln)
    return out


def section_kind(name):
    """'Verse 2' -> 'verse', 'Pre-Chorus' -> 'pre-chorus', 'Final Chorus' -> 'chorus', unknown -> None."""
    words = re.sub(r"[\d]+", " ", name.lower()).split()
    if not words:
        return None
    kind = _KINDS.get("-".join(words[:2])) if words[0] == "pre" and len(words) > 1 else None
    return kind or _KINDS.get(words[0]) or (_KINDS.get(words[-1]) if words[0] in ("final", "last") else None)


def _median_syllables(lines):
    from polish import line_syllables
    import statistics
    counts = [line_syllables(l) for l in lines]
    counts = [c for c in counts if c]
    return statistics.median(counts) if counts else 0


def plan_double_time(lyrics, bpm=0):
    """Which verses the Double time switch makes double-time: (verse names, why).
    Tasteful, not every verse: a verse goes when its lines are wordy (DT_DENSE syllables a line or more and
    clearly wordier than the chorus). With none that wordy, the single wordiest verse goes if it has at least
    DT_FALLBACK. Never above DT_MAX_BPM. A verse with its own direction ([Verse 2 - whispered]) is left alone."""
    if bpm and bpm > DT_MAX_BPM:
        return [], f"{int(bpm)} BPM is too fast for double time (it works up to {DT_MAX_BPM})"
    secs = _sections(lyrics)
    chorus = [l for s in secs if s[3] == "chorus" for l in s[4]]
    chorus_d = _median_syllables(chorus) if chorus else 0
    verses = [(s[1], _median_syllables(s[4])) for s in secs if s[3] == "verse" and not s[2] and s[4]]
    if not verses:
        return [], "no verses to speed up"
    picked = [n for n, d in verses if d >= DT_DENSE and (not chorus_d or d >= chorus_d * 1.25)]
    if picked:
        return picked, "wordy verses"
    name, d = max(verses, key=lambda v: (v[1], verses.index(v)))   # ties: the later verse
    if d >= DT_FALLBACK and (not chorus_d or d > chorus_d):
        return [name], "the wordiest verse"
    return [], f"no verse is wordy enough (write about {DT_DENSE}-16 syllables a line for a double-time verse)"


def is_double(direction):
    return bool(re.search(r"double[- ]?time", direction or "", re.I))


def apply_double_time(lyrics, verses):
    """[Verse 2 - aggressive rap] -> [Verse 2 - double-time aggressive rap] for the picked verses, and when any
    verse is double-time, [Chorus - melodic sung] -> [Chorus - half-time melodic sung] (one direction per tag still).
    Tags the song wrote itself are not in `verses`, so they stay as written."""
    if not verses and not double_time_note(lyrics):     # the song's own [Verse - double time] also slows the chorus
        return lyrics
    out = []
    for ln in lyrics.split("\n"):
        m = re.match(r"^\s*\[([^\]]+)\]\s*$", ln)
        if m:
            name, _, d = m.group(1).partition(" - ")
            name, d = name.strip(), d.strip()
            kind = section_kind(name)
            if kind == "verse" and name in verses:
                d = "double-time " + (d if "rap" in d.lower() else "rap")
            elif kind == "chorus" and "half" not in d.lower():
                d = ("half-time " + d).strip()
            ln = f"[{name} - {d}]" if d else f"[{name}]"
        out.append(ln)
    return "\n".join(out)


def double_time_note(lyrics):
    """One sentence for the description that matches the double-time tags (caption and tags must agree), '' with none."""
    secs = _sections(lyrics)
    fast = [s[1] for s in secs if s[3] == "verse" and is_double(s[2])]
    if not fast:
        return ""
    who = fast[0] if len(fast) == 1 else ", ".join(fast[:-1]) + " and " + fast[-1]
    slow = any(s[3] == "chorus" and "half" in s[2].lower() for s in secs)
    return (f"{who} {'switches' if len(fast) == 1 else 'switch'} to a fast double-time rap flow over the same beat"
            + ("; the chorus drops into a slower half-time feel." if slow else "."))


BASS_NOTE = ("The drums and 808 bass run at double speed under vocals at a normal pace: fast rolling hi-hats and "
             "busy, rapid sliding 808 hits.")


def is_on(value):
    return (value or "").strip().lower() in ("on", "yes", "true", "1", "auto")


def caption_notes(meta, lyrics):
    """Every sentence the switches add to the description: double-time lyrics (from the tags) and double-time bass."""
    return " ".join(n for n in (double_time_note(lyrics), BASS_NOTE if is_on(meta.get("double_time_beat")) else "") if n)


def with_note(caption, note):
    caption = (caption or "").strip()
    if not note or note in caption:
        return caption
    return f"{caption.rstrip('.,; ')}. {note}" if caption else note


def main():
    a = sys.argv[1:]
    src, dst = a[0], a[1]
    opts = dict(zip(a[2::2], a[3::2]))
    raw = [l.rstrip() for l in open(src, encoding="utf-8").read().splitlines()]
    meta, body = parse_header(raw)
    body = [l for l in body if l.strip()]
    seed = int(opts.get("--seed", 42))
    bpm = int(meta.get("bpm", 0) or 0) or tempo_from_range(meta.get("bpm_range", ""), seed)
    tagged = tag_sections(body)
    lyrics = apply_section_styles(tagged, parse_section_style(meta.get("section_style", "")))
    dt_note = ""
    if is_on(meta.get("double_time")):
        verses, why = plan_double_time(tagged, bpm)     # before the profile's directions: those aren't the song's own
        lyrics = apply_double_time(lyrics, verses)
        dt_note = f"double time: {', '.join(verses)} ({why})" if verses else f"double time: none ({why})"
    dur = float(meta.get("duration", 0) or 0)
    if not dur:  # rough rap pacing: ~3 s per line, plus intro/outro room
        dur = min(600, max(30, round(len(body) * 3.0 + 10)))
    req = {
        "caption": with_note(tidy_caption(meta.get("style", DEFAULT_STYLE)), caption_notes(meta, lyrics)),
        "lyrics": lyrics,
        "bpm": bpm,
        "duration": dur,
        "keyscale": meta.get("key", ""),
        "timesignature": meta.get("timesig", ""),
        "vocal_language": meta.get("language", "en"),
        "seed": seed,
        "inference_steps": 8, "guidance_scale": 1.0, "shift": 3.0,
        "lm_model": opts.get("--lm", "acestep-5Hz-lm-0.6B-Q8_0.gguf"),
        "synth_model": opts.get("--synth", "acestep-v15-xl-turbo-Q6_K.gguf"),
        "output_format": "wav16",
    }
    if not req["keyscale"]:
        req["keyscale"] = key_from_choices(meta.get("key_choices", ""), req["seed"])
    # a song with a sound profile keeps its description word for word: left alone, the planner swaps it
    # for its own paragraph and the profile never reaches the music model
    if meta.get("profile", "").strip() and meta.get("planner_rewrite", "").strip().lower() not in ("on", "yes", "true", "1"):
        req["use_cot_caption"] = False
    json.dump(req, open(dst, "w"), indent=1)
    secs = re.findall(r"^\[(.+)\]$", lyrics, re.M)
    print(f"{len(body)} lines -> sections {secs}; duration {dur}s; bpm {req['bpm'] or 'planner'}"
          + (f"; {dt_note}" if dt_note else "") + ("; double-time beat" if is_on(meta.get("double_time_beat")) else ""))


if __name__ == "__main__":
    main()
