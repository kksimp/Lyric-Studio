"""`engine.py suggest`: section suggestions (repeat finder, then the local Qwen3.5 4B)."""
import json, os, re, sys, tempfile

import lyric2req
from common import Guarded, HERE, LLM_DIR

SECTION_NAMES = ["Intro", "Verse", "Pre-Chorus", "Chorus", "Hook", "Bridge", "Outro"]


def heuristic_suggestions(lines):
    """Instant suggestions from the repeated-hook detector (no model needed)."""
    out = []
    size, starts = lyric2req.find_chorus(lines)
    if size:
        for s in starts:
            out.append(dict(start=s, end=s + size - 1, section="Chorus",
                            reason=f"These {size} lines repeat {len(starts)} times, so they sound like the hook."))
        first = starts[0]
        if 0 < first <= 4:
            out.append(dict(start=0, end=first - 1, section="Intro", reason="Short lead-in before the first hook."))
        prev_end, verse = 0 if first > 4 else first, 1
        for s in starts:
            if s - prev_end >= 4:
                out.append(dict(start=prev_end, end=s - 1, section=f"Verse {verse}",
                                reason="The lines between hooks read like a verse."))
                verse += 1
            prev_end = s + size
        if prev_end < len(lines):
            out.append(dict(start=prev_end, end=len(lines) - 1, section="Outro" if len(lines) - prev_end <= 6 else f"Verse {verse}",
                            reason="What's left after the last hook."))
    return out


def llm_suggestions(lines, limit_gb):
    """Ask the local Qwen3.5 4B for section suggestions. Runs in a guarded child process."""
    if not os.path.isdir(LLM_DIR):
        return []
    numbered = "\n".join(f"{i}: {l}" for i, l in enumerate(lines))
    prompt = (
        "You label song sections. Lines are numbered from 0. Group consecutive lines into sections "
        f"using only these names: {', '.join(SECTION_NAMES)} (verses may be numbered, e.g. 'Verse 2'). "
        "Repeated blocks are usually the Chorus or Hook. Do not change any words. "
        'Answer with only a JSON array like [{"start":0,"end":3,"section":"Intro","reason":"short reason"}].\n\n'
        + numbered)
    code = (
        "import json,sys\n"
        "from mlx_lm import load, generate\n"
        f"m,t=load({LLM_DIR!r})\n"
        "msgs=[{'role':'user','content':sys.stdin.read()}]\n"
        "p=t.apply_chat_template(msgs,add_generation_prompt=True,tokenize=False,enable_thinking=False)\n"
        "print(generate(m,t,p,max_tokens=900))\n")
    py = os.path.join(HERE, ".venv-llm", "bin", "python")
    g = Guarded(limit_gb)
    out_lines = []
    proc_in = tempfile.NamedTemporaryFile("w", delete=False)
    proc_in.write(prompt)
    proc_in.close()
    # stdin via shell redirect keeps Guarded's single pipe for output
    rc = g.run(["/bin/sh", "-c", f'"{py}" -c "$0" < "{proc_in.name}"', code], out_lines.append)
    os.unlink(proc_in.name)
    if rc:
        return []
    text = "\n".join(out_lines)
    m = re.search(r"\[\s*\{.*\}\s*\]", text, re.S)
    if not m:
        return []
    try:
        items = json.loads(m.group(0))
    except json.JSONDecodeError:
        return []
    good = []
    for it in items:
        try:
            s, e, sec = int(it["start"]), int(it["end"]), str(it["section"]).strip()
        except (KeyError, ValueError, TypeError):
            continue
        if 0 <= s <= e < len(lines) and sec.split(" ")[0] in [n.split("-")[0] for n in SECTION_NAMES] + ["Pre"]:
            good.append(dict(start=s, end=e, section=sec, reason=str(it.get("reason", ""))[:160]))
    return good


def merge_suggestions(pattern, ai, n_lines):
    """Repeated-block choruses from the pattern detector are exact, so they win; the AI labels
    the lines in between (it tends to blur where a repeated hook starts and ends)."""
    hooks = [p for p in pattern if p["section"] == "Chorus"]
    if not hooks:
        return ai
    taken = [False] * n_lines
    for h in hooks:
        for i in range(h["start"], h["end"] + 1):
            taken[i] = True
    out = list(hooks)
    leftovers = []  # pieces of an AI "chorus" that missed the real repeat: belong to a neighbour
    for a in ai:
        blurred = a["section"] in ("Chorus", "Hook") and any(taken[i] for i in range(a["start"], a["end"] + 1))
        run = None
        for i in range(a["start"], a["end"] + 2):
            free = i <= a["end"] and not taken[i]
            if free and run is None:
                run = i
            elif not free and run is not None:
                piece = dict(start=run, end=i - 1, section=a["section"], reason=a["reason"])
                if blurred:
                    leftovers.append(piece)
                elif i - run >= 2:
                    if piece["section"] == "Chorus":  # not a repeat, so not really a chorus
                        piece["section"] = "Hook"
                    out.append(piece)
                    for j in range(run, i):
                        taken[j] = True
                run = None
    out.sort(key=lambda s: s["start"])
    for lo in leftovers:
        if any(taken[i] for i in range(lo["start"], lo["end"] + 1)):
            continue
        prev = next((s for s in reversed(out) if s["end"] == lo["start"] - 1 and s["section"] != "Chorus"), None)
        nxt = next((s for s in out if s["start"] == lo["end"] + 1 and s["section"] != "Chorus"), None)
        if prev:
            prev["end"] = lo["end"]
        elif nxt:
            nxt["start"] = lo["start"]
        else:
            out.append(dict(lo, section="Verse"))
        for j in range(lo["start"], lo["end"] + 1):
            taken[j] = True
    out.sort(key=lambda s: s["start"])
    verse = 0
    for s in out:
        if s["section"].split(" ")[0] == "Verse":
            verse += 1
            s["section"] = f"Verse {verse}"
    return out


def suggest(args):
    text = sys.stdin.read() if args.lyrics == "-" else open(args.lyrics, encoding="utf-8").read()
    _, body = lyric2req.parse_header(text.splitlines())
    # Suggestions refer to lyric lines only (no blank lines or existing [tags]).
    lines = [l for l in body if l.strip() and not re.match(r"^\s*\[.+\]\s*$", l)]
    sug = heuristic_suggestions(lines)
    source = "pattern"
    if not args.fast:
        llm = llm_suggestions(lines, args.limit_gb)
        if llm:
            sug, source = merge_suggestions(sug, llm, len(lines)), "ai+pattern"
    for s in sug:
        s["first_line"] = lines[s["start"]]
        s["last_line"] = lines[s["end"]]
    print(json.dumps({"source": source, "lines": len(lines), "suggestions": sug}))
    return 0
