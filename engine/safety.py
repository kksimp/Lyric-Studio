"""Safety rails for "never copy, no artist names".

  engine.py safety names --text "dark trap like Drake" [--text ...] [--allow NAME ...]
      -> {"event": "done", "found": [{"name": "Drake", "text": "Drake", "field": 0}], "clean": ["dark trap"]}
  engine.py safety allow NAME        (remember "this is not an artist name / it's my own name")
  engine.py safety close <take> [--catalog DIR]     (see closeness.py)

Names come from data/artist_names.txt (well-known artists), the artist tags and "Artist - Title"
file names of the songs in your catalog folder, and are matched as whole words, ignoring case,
accents and punctuation. Names that are also everyday words ("Future", "Tool", "Queen") only count
next to a cue such as "like", "style of" or "type beat", so "future bass" stays fine.
Your own allow list lives in <library>/Safety/allowed-names.txt, one name per line.
"""
import json, os, re, subprocess, sys, unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
NAMES_FILE = os.path.join(HERE, "data", "artist_names.txt")
AUDIO_EXT = (".mp3", ".m4a", ".wav", ".flac", ".aif", ".aiff", ".aac", ".ogg", ".opus")

CUES_BEFORE = ("like", "style of", "sounds like", "sound of", "inspired by", "similar to", "a la", "ala",
               "feat", "ft", "featuring", "vs", "meets", "clone", "imitate", "imitating", "voice of")
CUES_AFTER = ("type beat", "type", "esque", "inspired", "feat", "ft")


def home():
    """The Lyric Studio library folder (songs, profiles, catalog)."""
    return os.environ.get("LYRIC_STUDIO_HOME") or os.path.expanduser("~/Music/Lyric Studio")


def catalog_dir():
    return os.path.join(home(), "My Catalog")


def allow_file():
    return os.path.join(home(), "Safety", "allowed-names.txt")


def norm(s):
    s = unicodedata.normalize("NFKD", s)
    s = "".join(c for c in s if not unicodedata.combining(c)).lower().replace("$", "s")
    return re.sub(r"\s+", " ", re.sub(r"[^\w]+", " ", s)).strip()


def _tokens(text):
    """[(normalized token, start, end)] with positions in the original text."""
    out = []
    for m in re.finditer(r"[^\W_]+(?:[$'’][^\W_]+)*\$?|\$[^\W_]+\$?", text):
        for part in norm(m.group()).split() or []:
            out.append((part, m.start(), m.end()))
    return out


def load_names(path=NAMES_FILE):
    """{normalized name: (display name, needs_cue)}"""
    names = {}
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError:
        return names
    for line in lines:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        cue = line.startswith("?")
        display = line.lstrip("?").strip()
        k = norm(display)
        if k:
            names[k] = (display, cue)
            if k.startswith("the ") and len(k) > 6:        # "The Weeknd" also as "Weeknd" (next to a cue only)
                names.setdefault(k[4:], (display, True))
    return names


def allowed(extra=()):
    out = {norm(a) for a in extra if a and norm(a)}
    try:
        out |= {norm(l) for l in open(allow_file(), encoding="utf-8").read().splitlines() if norm(l)}
    except OSError:
        pass
    return out


def allow(name):
    os.makedirs(os.path.dirname(allow_file()), exist_ok=True)
    have = allowed()
    if norm(name) and norm(name) not in have:
        with open(allow_file(), "a", encoding="utf-8") as f:
            f.write(name.strip() + "\n")


def _tag_artists(path):
    """Artist names in a song file's tags (ffprobe), if any."""
    from common import find_ffmpeg
    ff = find_ffmpeg()
    probe = os.path.join(os.path.dirname(ff), "ffprobe") if ff else None
    if not probe or not os.path.exists(probe):
        return []
    try:
        r = subprocess.run([probe, "-v", "error", "-show_entries", "format_tags=artist,album_artist",
                            "-of", "json", path], capture_output=True, text=True, timeout=20)
        tags = (json.loads(r.stdout or "{}").get("format") or {}).get("tags") or {}
    except Exception:  # noqa: BLE001 - tags are a bonus; the file name is still read
        return []
    return [v for k, v in tags.items() if k.lower() in ("artist", "album_artist") and v]


def split_artists(s):
    """"A feat. B & C" -> ["A", "B", "C"]"""
    parts = re.split(r"\s*(?:,|;|/|&|\bfeat\.?|\bft\.?|\bfeaturing\b|\bwith\b|\bx\b|\band\b)\s*", s, flags=re.I)
    return [p.strip() for p in parts if len(norm(p)) >= 2]


def _name_sides(stem):
    """("Artist", "Title") halves of a file name split on a spaced dash (-, – or —), with
    "(Official Video)"-style endings dropped; None when there is no dash."""
    parts = re.split(r"\s+[-–—]\s+", stem, maxsplit=1)
    if len(parts) != 2:
        return None
    tidy = lambda t: re.sub(r"\s*[\(\[][^\)\]]*[\)\]]\s*$", "", t).strip()
    return tidy(parts[0]), tidy(parts[1])


def filename_artists(stems):
    """{file stem: [artist names]} from "Artist - Title" file names. Some files are named
    "Title – Artist" instead: a half that repeats across files is the artist; otherwise the left."""
    sides = {s: _name_sides(s) for s in stems}
    left, right = {}, {}
    for pair in sides.values():
        if pair:
            left[norm(pair[0])] = left.get(norm(pair[0]), 0) + 1
            right[norm(pair[1])] = right.get(norm(pair[1]), 0) + 1
    out = {}
    for s, pair in sides.items():
        if not pair:
            out[s] = []
            continue
        l, r = pair
        pick = r if right.get(norm(r), 0) > 1 and left.get(norm(l), 0) <= 1 else l
        out[s] = split_artists(pick)
    return out


def catalog_names(folder=None, tags=True):
    """Artist names found in your catalog folder: file tags plus "Artist - Title" file names.
    Tag reads are cached next to the allow list (by file name, size and date): ffprobe runs once per song."""
    folder = folder or catalog_dir()
    if not os.path.isdir(folder):
        return {}
    cache_path = os.path.join(home(), "Safety", "catalog-artists.json")
    try:
        cache = json.load(open(cache_path))
    except (OSError, ValueError):
        cache = {}
    files = sorted(f for f in os.listdir(folder) if f.lower().endswith(AUDIO_EXT) and not f.startswith("."))
    by_name = filename_artists([os.path.splitext(f)[0] for f in files])
    out, fresh, report = {}, {}, {}
    for f in files:
        p = os.path.join(folder, f)
        st = os.stat(p)
        key = f"tags|{f}|{st.st_size}|{int(st.st_mtime)}"
        if key in cache:
            tagged = cache[key]
        else:
            tagged = [x for a in (_tag_artists(p) if tags else []) for x in split_artists(a)]
        fresh[key] = tagged
        found = by_name[os.path.splitext(f)[0]] + tagged
        report[f] = found
        for a in found:
            if norm(a):
                out[norm(a)] = (a, len(norm(a).split()) == 1 and len(norm(a)) <= 3)
    fresh["names"] = report          # for a person to read: which names came from which file
    if fresh != cache:
        try:
            os.makedirs(os.path.dirname(cache_path), exist_ok=True)
            json.dump(fresh, open(cache_path, "w"), indent=1)
        except OSError:
            pass
    return out


_NAMES = None


def all_names(catalog=None):
    global _NAMES
    if _NAMES is None or catalog:
        n = load_names()
        try:
            n.update(catalog_names(catalog))        # catalog artists always count, cue or not
        except Exception:  # noqa: BLE001 - an unreadable catalog must not stop a render
            pass
        if catalog:
            return n
        _NAMES = n
    return _NAMES


def find_names(text, allow_list=(), names=None):
    """Artist names in `text`: [{"name": display, "text": as written, "start": i, "end": j}], longest first."""
    names = all_names() if names is None else names
    ok = allowed(allow_list)
    toks = _tokens(text or "")
    words = [t[0] for t in toks]
    longest = max((len(k.split()) for k in names), default=0)
    hits, i = [], 0
    while i < len(words):
        hit = None
        for n in range(min(longest, len(words) - i), 0, -1):
            k = " ".join(words[i:i + n])
            if k in names and k not in ok:
                display, cue = names[k]
                if norm(display) in ok:
                    continue
                if cue:
                    before = " ".join(words[max(0, i - 2):i])
                    after = " ".join(words[i + n:i + n + 2])
                    if not (any(before == c or before.endswith(" " + c) for c in CUES_BEFORE)
                            or any(after == c or after.startswith(c + " ") for c in CUES_AFTER)):
                        continue
                hit = (n, display)
                break
        if hit:
            n, display = hit
            s, e = toks[i][1], toks[i + n - 1][2]
            hits.append({"name": display, "text": text[s:e], "start": s, "end": e})
            i += n
        else:
            i += 1
    return hits


def clean(text, allow_list=(), names=None):
    """(`text` without artist names and the cue words that pointed at them, the names removed)."""
    hits = find_names(text, allow_list, names)
    if not hits:
        return text, []
    out = text
    for h in sorted(hits, key=lambda h: -h["start"]):
        out = out[:h["start"]] + out[h["end"]:]
    cue = r"(?:in the style of|style of|sounds? like|inspired by|similar to|featuring|feat\.?|ft\.?|like|by)"
    out = re.sub(rf"\b{cue}(?:\s+(?:and|or|&))*\s*(?=[,;.]|$)", "", out, flags=re.I)   # "…, like ," -> "…, ,"
    out = re.sub(r"(^|[,;])\s*(?:and|or|&)\s*(?=[,;]|$)", r"\1", out, flags=re.I)
    out = re.sub(r"(^|[,;])\s*-?\s*(?:type beat|type|esque|style|vibes?)\b", r"\1", out, flags=re.I)
    out = re.sub(r"\s+", " ", out)
    out = re.sub(r"\s*([,;])(\s*[,;])+", r"\1", out)
    out = re.sub(r"\s+([,;.])", r"\1", out).strip(" ,;")
    return out, [h["name"] for h in hits]


def clean_caption(text):
    """`text` with artist names taken out (never raises: a broken list must not stop a render)."""
    try:
        return clean(text)[0]
    except Exception:  # noqa: BLE001
        return text


def main(argv=None):
    import argparse
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    n = sub.add_parser("names")
    n.add_argument("--text", action="append", default=[])
    n.add_argument("--allow", action="append", default=[])
    n.add_argument("--catalog")
    a = sub.add_parser("allow")
    a.add_argument("name")
    c = sub.add_parser("close")
    c.add_argument("take")
    c.add_argument("--catalog")
    c.add_argument("--vocals", help="the take's vocal stem, if it's already split")
    c.add_argument("--stems-dir")
    c.add_argument("--bpm", type=float)
    cal = sub.add_parser("calibrate", help="test the too-close check on your own catalog")
    cal.add_argument("--catalog")
    args = ap.parse_args(argv)
    if args.cmd == "names":
        names = all_names(args.catalog)
        found, cleaned = [], []
        for k, t in enumerate(args.text):
            c_, _ = clean(t, args.allow, names)
            cleaned.append(c_)
            found += [{"name": h["name"], "text": h["text"], "field": k} for h in find_names(t, args.allow, names)]
        print(json.dumps({"event": "done", "found": found, "clean": cleaned}))
        return 0
    if args.cmd == "allow":
        allow(args.name)
        print(json.dumps({"event": "done", "allowed": sorted(allowed())}))
        return 0
    import closeness
    if args.cmd == "calibrate":
        return closeness.calibrate(args.catalog)
    return closeness.main_close(args)


if __name__ == "__main__":
    sys.path.insert(0, HERE)
    sys.exit(main())
