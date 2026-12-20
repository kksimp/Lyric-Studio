"""Getting a finished take out of the app: streaming WAVs, instrumentals, album art
and a release folder with everything a distributor (Amuse) asks for.

  release.py export       <take> --out X.wav [--bits 16|24] [--lufs -14]   (44.1 kHz, loudness-matched)
  release.py instrumental <take> --out X.wav                                (the beat: mix minus the vocal)
  release.py art          --prompt P --out cover.jpg [--size 3000] [--width W --height H] [--seed N]
  release.py release      <take> --meta meta.json --out-dir D [--cover img] [--bits 16|24]
                          [--instrumental] [--lyric song.lyric]

Lyrics are never censored: no swear is ever muted, removed or starred (Kaleb, 2026-10-18). Swears are
only *detected*, so the release checklist can say to mark the track Explicit.

A take is any of its files (.wav/.mp3); the lossless .wav next to it is always the source, and its
.words.json (word timing + vocal stem) is found next to it. Every command prints JSON lines
({"event": "progress"|"done"|"error", ...}) like engine.py.

Amuse rules (support.amuse.io, checked 2026-10-18): WAV/FLAC stereo, 16 or 24 bit, 44.1-192 kHz
(above 16/44.1 counts as Hi-Res, only delivered on paid plans); cover a perfect square
1400-6000 px, JPG or PNG, sharp, no URLs/handles/logos/dates/QR codes/borders, text only if it is the
exact artist/title. Songwriters by legal name (composer always, lyricist when there are vocals);
lyrics go to Musixmatch, not Amuse. AI releases: at most 10 per 7 days, not sent to Meta or
YouTube Content ID, no imitating real artists.
"""
import argparse, datetime, json, os, re, shutil, subprocess, sys, tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from common import _ff, _wav_read, find_ffmpeg  # noqa: E402

SR = 44100
IMG_PY = os.path.join(HERE, ".venv-img", "bin", "python")
IMG_MODEL = os.path.join(HERE, "models", "image", "flux2-klein-4b-q4")
ESRGAN = os.path.join(HERE, "tools", "realesrgan", "realesrgan-ncnn-vulkan")

# Words that make a track Explicit on the stores (detection only: nothing is ever removed).
PROFANE = ["fuck", "shit", "bitch", "nigga", "nigger", "pussy", "dick", "cock", "cunt", "whore",
           "motherfuck", "hoe", "ho"]
EXACT_ONLY = {"ho", "hoe", "dick", "cock"}   # only as whole words ("hold", "Hollywood", "dickens" stay)


def say(**kw):
    print(json.dumps(kw), flush=True)


# ---------------------------------------------------------------- finding a take's files

def sources(take):
    """(lossless audio, words.json or None) for a take given as any of its files."""
    base = re.sub(r"\.(wav|mp3|words\.json|layers\.json|plan\.json|log)$", "", take)
    wav = base + ".wav" if os.path.exists(base + ".wav") else take
    timing = base + ".words.json" if os.path.exists(base + ".words.json") else None
    return wav, timing


def _float(path, sr=SR):
    """(n, 2) float32 at `sr` from any audio file (via a temp 32-bit wav)."""
    tmp = tempfile.mkdtemp()
    out = os.path.join(tmp, "f.wav")
    _ff("-i", path, "-ar", str(sr), "-ac", "2", "-c:a", "pcm_s32le", out)
    x, _ = _wav_read(out)
    shutil.rmtree(tmp, ignore_errors=True)
    return x


def _write(path, x, sr=SR, bits=24):
    """Write float audio as a temp 32-bit wav, then let ffmpeg make the final file (dither at 16)."""
    import wave
    tmp = tempfile.mkdtemp()
    raw = os.path.join(tmp, "x.wav")
    with wave.open(raw, "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(4)
        w.setframerate(sr)
        w.writeframes(np.clip(np.asarray(x, np.float64) * 2 ** 31, -2 ** 31, 2 ** 31 - 1).round().astype("<i4").tobytes())
    _ff("-i", raw, *_codec(path, bits), path)
    shutil.rmtree(tmp, ignore_errors=True)


def _codec(path, bits):
    if path.endswith(".mp3"):
        return ["-c:a", "libmp3lame", "-b:a", "320k"]
    if path.endswith(".flac"):
        return ["-c:a", "flac", "-sample_fmt", "s16" if bits == 16 else "s32", "-bits_per_raw_sample", str(bits)]
    if bits == 16:
        return ["-af", "aresample=osf=s16:dither_method=triangular_hp", "-c:a", "pcm_s16le"]
    return ["-c:a", "pcm_s24le"]


# ---------------------------------------------------------------- measuring

def measure(path):
    """Integrated loudness (LUFS) and true peak (dBTP) of a file."""
    ff = find_ffmpeg()
    err = subprocess.run([ff, "-hide_banner", "-nostats", "-i", path, "-af", "ebur128=peak=true", "-f", "null", "-"],
                         capture_output=True, text=True).stderr
    li = re.findall(r"I:\s+(-?[\d.]+) LUFS", err)
    tp = re.findall(r"Peak:\s+(-?[\d.]+|-inf) dBFS", err)
    return (float(li[-1]) if li else None), (float(tp[-1]) if tp and tp[-1] != "-inf" else None)


def wav_info(path):
    ff = find_ffmpeg()
    probe = os.path.join(os.path.dirname(ff), "ffprobe")
    out = subprocess.run([probe, "-v", "error", "-select_streams", "a:0", "-show_entries",
                          "stream=sample_rate,channels,bits_per_sample,codec_name:format=duration",
                          "-of", "json", path], capture_output=True, text=True).stdout
    d = json.loads(out or "{}")
    s = (d.get("streams") or [{}])[0]
    return {"sample_rate": int(s.get("sample_rate", 0)), "channels": s.get("channels"),
            "bits": s.get("bits_per_sample"), "codec": s.get("codec_name"),
            "seconds": round(float(d.get("format", {}).get("duration", 0)), 2)}


def image_info(path):
    out = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "format", "-g", "space", path],
                         capture_output=True, text=True).stdout
    g = dict(re.findall(r"^\s+(\w+): (.+)$", out, re.M))
    return {"width": int(g.get("pixelWidth", 0)), "height": int(g.get("pixelHeight", 0)),
            "format": g.get("format", ""), "space": g.get("space", "")}


# ---------------------------------------------------------------- export

def export(take, out, bits=16, lufs=-14.0, tp=-1.0, audio=None):
    """Streaming master: 44.1 kHz, loudness-normalized to `lufs` (two-pass EBU R128, true peak `tp`).
    `audio` (float, 44.1k) replaces the take's own audio (used for the instrumental)."""
    src, _ = sources(take)
    tmp = tempfile.mkdtemp()
    if audio is not None:
        src = os.path.join(tmp, "in.wav")
        _write(src, audio, SR, 24)
    ff = find_ffmpeg()
    probe = subprocess.run([ff, "-hide_banner", "-i", src, "-af",
                            f"loudnorm=I={lufs}:TP={tp}:LRA=11:print_format=json", "-f", "null", "-"],
                           capture_output=True, text=True).stderr
    m = re.search(r"\{[^{}]*\"input_i\"[^{}]*\}", probe, re.S)
    if not m:
        raise RuntimeError("Couldn't measure the loudness.")
    meas = json.loads(m.group(0))
    af = (f"loudnorm=I={lufs}:TP={tp}:LRA=11:measured_I={meas['input_i']}:measured_TP={meas['input_tp']}:"
          f"measured_LRA={meas['input_lra']}:measured_thresh={meas['input_thresh']}:offset={meas['target_offset']}"
          f":linear=true,aresample={SR}")
    # loudnorm works at 192 kHz internally; render to a 32-bit wav, then to the final format
    mid = os.path.join(tmp, "norm.wav")
    _ff("-i", src, "-af", af, "-ac", "2", "-c:a", "pcm_s32le", mid)
    _ff("-i", mid, *_codec(out, bits), out)
    shutil.rmtree(tmp, ignore_errors=True)
    i, p = measure(out)
    return {"file": out, "lufs_before": float(meas["input_i"]), "lufs": i, "true_peak": p, **wav_info(out)}


# ---------------------------------------------------------------- instrumental

def _vocal(timing_path, n):
    t = json.load(open(timing_path))
    v = (t.get("stems") or {}).get("vocals")
    if not v or not os.path.exists(v):
        raise RuntimeError("This take has no separated vocal yet: open it in Edit mix once to listen for the words.")
    x = _float(v)
    return np.vstack([x, np.zeros((max(0, n - len(x)), 2), np.float32)])[:n], t


def is_profane(word):
    w = re.sub(r"[^a-z]", "", word.lower())
    if not w:
        return False
    for p in PROFANE:
        if p in EXACT_ONLY:
            if w == p or w == p + "s":
                return True
        elif p in w:
            return True
    return False


def swears(timing):
    return [w for w in timing["words"] if is_profane(w["word"])]


def instrumental(take):
    src, timing = sources(take)
    if not timing:
        raise RuntimeError("This take has no separated vocal yet: open it in Edit mix once to listen for the words.")
    mix = _float(src)
    voc, _ = _vocal(timing, len(mix))
    return mix - voc


# ---------------------------------------------------------------- album art

ART_RULES = ("Textless artwork: absolutely no text, letters, words, numbers, logos, signs or watermarks "
             "anywhere in the image. No border, no frame. Sharp, detailed, professional square album cover art")


def art(prompt, out, size=3000, width=1024, height=1024, seed=None, limit_gb=7.0):
    """Generate an image locally (FLUX.2 klein 4B, Apache-2.0: free for commercial use), upscale it
    (Real-ESRGAN x4) and save it at `size` (square) or width x height scaled up to fit `size`."""
    if not os.path.isdir(IMG_MODEL):
        raise RuntimeError("The image model isn't installed (engine/models/image). See README.md.")
    tmp = tempfile.mkdtemp()
    raw = os.path.join(tmp, "raw.png")
    gen = os.path.join(os.path.dirname(IMG_PY), "mflux-generate-flux2")
    seed = seed if seed is not None else int.from_bytes(os.urandom(2), "big")
    import safety
    prompt = safety.clean_caption(prompt) or "abstract album cover"      # no artist names in art prompts either
    full = prompt.strip().rstrip(".") + ". " + (ART_RULES if width == height else
                                                 "no text, no letters, no logo, no watermark, vertical")
    say(event="progress", stage="art", overall=0.05, message="Painting the picture")
    cmd = [sys.executable, os.path.join(HERE, "guard.py"), "--limit-gb", str(limit_gb), "--",
           gen, "--model", IMG_MODEL, "--base-model", "flux2-klein-4b", "--prompt", full,
           "--steps", "4", "--guidance", "1.0", "--width", str(width), "--height", str(height),
           "--seed", str(seed), "--low-ram", "--output", raw]
    if os.environ.get("AIL_LLM"):
        # the same model folder, steps, size and seed (the same noise) through ail-llm, the same raw.png
        cmd = cmd[:cmd.index("--") + 1] + [
            os.environ["AIL_LLM"], "flux", IMG_MODEL, full, "--steps", "4", "--width", str(width),
            "--height", str(height), "--seed", str(seed), "-o", raw]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode or not os.path.exists(raw):
        tail = (r.stdout + r.stderr).strip().splitlines()[-3:]
        raise RuntimeError("The image model failed: " + " ".join(tail))
    say(event="progress", stage="upscale", overall=0.75, message="Sharpening it up to full size")
    big = raw
    if os.path.exists(ESRGAN):
        up = os.path.join(tmp, "up.png")
        u = subprocess.run([ESRGAN, "-i", raw, "-o", up, "-n", "realesrgan-x4plus"],
                           capture_output=True, text=True, cwd=os.path.dirname(ESRGAN))
        if u.returncode == 0 and os.path.exists(up):
            big = up
    w_out, h_out = (size, size) if width == height else (int(round(size * width / height)), size)
    fmt = "jpeg" if out.lower().endswith((".jpg", ".jpeg")) else "png"
    subprocess.run(["sips", "-z", str(h_out), str(w_out), big, "--out", os.path.join(tmp, "sized.png")],
                   capture_output=True, check=True)
    # 8-bit sRGB, as stores expect
    subprocess.run(["sips", "-m", "/System/Library/ColorSync/Profiles/sRGB Profile.icc",
                    "-s", "format", fmt, "-s", "formatOptions", "92", os.path.join(tmp, "sized.png"), "--out", out],
                   capture_output=True, check=True)
    shutil.rmtree(tmp, ignore_errors=True)
    return {"file": out, "seed": seed, **image_info(out)}


def art_prompt(title, style, lyrics):
    """A cover prompt from the song itself (the user can edit it in the app). The title is left out
    on purpose: named in the prompt, the model paints it as (misspelled) text."""
    body = re.sub(r"\[.*?\]|\(.*?\)", " ", lyrics)
    nouns = re.findall(r"\b(?:the|a|my|her|his|your|this|that)\s+([a-z]{4,})\b", body.lower())
    skip = {"beat", "rules", "news", "first", "same", "other", "store",
            # stores reject nudity, violence and drugs on covers: keep them out of the picture
            "stripper", "glock", "gun", "guns", "blick", "pistol", "dope", "weed", "pills", "blood",
            "body", "naked", "strap", "chopper", "draco", "knife", "corpse"}
    common = {}
    for w in nouns:
        if w not in skip and not is_profane(w):
            common[w] = common.get(w, 0) + 1
    things = [w for w, _ in sorted(common.items(), key=lambda kv: -kv[1])[:5]]
    scene = ("a moody scene with " + ", ".join(things)) if things else "a bold abstract scene"
    return (f"Album cover: {scene}, at night, cinematic lighting, strong colors, gritty texture. "
            f"Fits {style or 'modern'} music. No people's faces in close-up")


TITLE_FONT = "/System/Library/Fonts/Supplemental/Arial Black.ttf"


def add_title(path, artist, title):
    """Exact artist/title lettering on a cover (Amuse only allows text that matches the metadata,
    spelled exactly, so the app writes it instead of the AI). Uses the image tools' Pillow."""
    code = r'''
import sys
from PIL import Image, ImageDraw, ImageFont, ImageFilter
p, artist, title, font = sys.argv[1:5]
im = Image.open(p).convert("RGB")
W, H = im.size
d = ImageDraw.Draw(im)
def fit(text, frac, maxw):
    size = int(H * frac)
    while size > 10:
        f = ImageFont.truetype(font, size)
        if d.textlength(text, font=f) <= maxw:
            return f
        size = int(size * 0.92)
    return ImageFont.truetype(font, 10)
ft = fit(title.upper(), 0.085, W * 0.86)
fa = fit(artist.upper(), 0.045, W * 0.7) if artist else None
# a soft dark band at the bottom so the text reads on any picture
band = Image.new("L", (W, H), 0)
bd = ImageDraw.Draw(band)
top = int(H * 0.70)
for y in range(top, H):
    bd.line([(0, y), (W, y)], fill=int(170 * (y - top) / (H - top)))
im = Image.composite(Image.new("RGB", (W, H), (0, 0, 0)), im, band)
d = ImageDraw.Draw(im)
y = int(H * 0.80)
if fa:
    w = d.textlength(artist.upper(), font=fa)
    d.text(((W - w) / 2, y - fa.size * 1.25), artist.upper(), font=fa, fill=(235, 235, 235),
           stroke_width=max(2, fa.size // 18), stroke_fill=(0, 0, 0))
w = d.textlength(title.upper(), font=ft)
d.text(((W - w) / 2, y), title.upper(), font=ft, fill=(255, 255, 255),
       stroke_width=max(2, ft.size // 16), stroke_fill=(0, 0, 0))
im.save(p, quality=92)
'''
    py = IMG_PY if os.path.exists(IMG_PY) else sys.executable
    r = subprocess.run([py, "-c", code, path, artist or "", title, TITLE_FONT], capture_output=True, text=True)
    if r.returncode:
        raise RuntimeError("Couldn't letter the cover: " + r.stderr.strip().splitlines()[-1])


# ---------------------------------------------------------------- release folder

def shown_words(timing):
    """The words as they should be shown and exported, after the per-word "my lyric / what was sung"
    picks: by default what the AI actually sang (left-out lyrics hidden, added words shown) with your
    spelling for words it sang; use="sung" shows what Whisper heard instead, use="lyric" restores
    a left-out lyric word or hides an added one. Returns copies with "text"."""
    out = []
    for w in sorted(timing["words"], key=lambda w: w["start"]):
        use = w.get("use")
        if w.get("skipped") and use != "lyric":
            continue
        if w.get("extra") and use == "lyric":
            continue
        text = w.get("heard") if use == "sung" and w.get("heard") else w["word"]
        out.append(dict(w, text=text))
    return out


def _join(ws):
    """Words to text; stutter parts ("J-") join the next word: "J-J-J-Just"."""
    out = ""
    for w in ws:
        out += w if (not out or out.endswith("-")) else " " + w
    return out


def lyrics_sung(timing, lyric_path=None):
    """Lyrics.txt from what was sung: lines in the order they were sung (a repeated chorus twice),
    a blank line between sections, ad-libs in parentheses."""
    sections = {}
    if lyric_path and os.path.exists(lyric_path):
        import lyric2req
        _, body = lyric2req.parse_header(open(lyric_path, encoding="utf-8").read().splitlines())
        cur, li = "", 0
        for raw in body:
            t = raw.strip()
            if not t:
                continue
            if t.startswith("[") and t.endswith("]"):
                cur = t
                continue
            sections[li] = cur
            li += 1
    words = shown_words(timing)
    runs = []          # consecutive words of one sung line
    for w in words:
        if runs and runs[-1]["line"] == w["line"] and w["start"] - runs[-1]["end"] < 6.0:
            runs[-1]["words"].append(w)
            runs[-1]["end"] = max(runs[-1]["end"], w["end"])
        else:
            runs.append({"line": w["line"], "words": [w], "end": w["end"]})
    out, prev_sec, prev_end = [], None, None
    for r in runs:
        main = _join([x["text"] for x in r["words"] if not x.get("adlib")])
        ad = _join([x["text"] for x in r["words"] if x.get("adlib")])
        text = (main + (" (" + ad.strip("()") + ")" if ad else "")).strip()
        if not text:
            continue
        sec = sections.get(r["line"])
        start = r["words"][0]["start"]
        if out and (sec != prev_sec or (prev_end is not None and start - prev_end > 4.0)):
            out.append("")
        out.append(text)
        prev_sec, prev_end = sec, r["end"]
    return "\n".join(out).strip() + "\n"


def _lyrics_plain(lyric_path):
    import lyric2req
    _, body = lyric2req.parse_header(open(lyric_path, encoding="utf-8").read().splitlines())
    out, blank = [], False
    for line in body:
        t = line.strip()
        if t.startswith("[") and t.endswith("]"):
            if out and not blank:
                out.append("")
                blank = True
            continue
        if not t:
            if out and not blank:
                out.append("")
                blank = True
            continue
        out.append(t)
        blank = False
    return "\n".join(out).strip() + "\n"


def _safe(s):
    return re.sub(r"[/:\\]", "-", s).strip() or "Untitled"


# The day the Amuse rules in the docstring above were last read on support.amuse.io. Bump it only after
# actually re-reading them; the checklist shows it, and goes red once it is older than the limit.
AMUSE_RULES_CHECKED = "2026-10-18"
AMUSE_RULES_MAX_AGE_DAYS = 30


def amuse_rules_age(today=None):
    """Whole days since the Amuse rules were last checked."""
    today = today or datetime.date.today()
    return (today - datetime.date.fromisoformat(AMUSE_RULES_CHECKED)).days


def amuse_rules_check(today=None):
    """(detail, up_to_date) for the checklist row about the Amuse rules this app was built on."""
    age = amuse_rules_age(today)
    when = "today" if age <= 0 else ("yesterday" if age == 1 else f"{age} days ago")
    detail = f"The rules this app checks were last read on support.amuse.io on {AMUSE_RULES_CHECKED} ({when})"
    if age > AMUSE_RULES_MAX_AGE_DAYS:
        return detail + f". That is over {AMUSE_RULES_MAX_AGE_DAYS} days: re-read Amuse's audio, artwork and AI rules before uploading", False
    return detail + ". Skim Amuse's audio, artwork and AI pages once more before the first real upload", True


def name_check(check, meta, artist):
    """Checklist item: no other artist's name in the release info (your own names are fine)."""
    try:
        import safety
        own = [artist, meta.get("performer"), meta.get("producer"), meta.get("label"), meta.get("composer"),
               meta.get("lyricist")] + list(meta.get("songwriters", []))
        own = [o for o in own if o]
        fields = {"title": meta.get("title") or "", "featured artists": ", ".join(meta.get("featured", []) or []),
                  "genre": f"{meta.get('genre', '')} {meta.get('subgenre', '')}", "style": meta.get("style") or "",
                  "cover prompt": meta.get("art_prompt") or ""}
        hits, found = [], []
        for label, text in fields.items():
            # a cue isn't needed in a "featured" box: any listed name there is a name
            names = safety.find_names(("feat " + text) if label == "featured artists" and text else text, own)
            hits += [f"{h['name']} (in the {label})" for h in names]
            found += [h["name"] for h in names if h["name"] not in found]
        if hits:
            check("No artist names", False, "Found: " + "; ".join(hits) + ". Your rule is no other artist's name "
                  "anywhere. Remove it, or if it's your own name or not an artist, tap “That's not an artist”.", todo=True)
        else:
            check("No artist names", True, "No other artist's name in the title, style or release info")
        return found
    except Exception as ex:  # noqa: BLE001 - a broken check is said, not hidden
        check("No artist names", False, f"Couldn't run the check ({str(ex)[:120]})", todo=True)
        return []


def close_check(check, take, timing_path):
    """Checklist item: the song isn't too close to a song in My Catalog (closeness.py)."""
    try:
        import closeness
        vocals = None
        if timing_path:
            vocals = (json.load(open(timing_path)).get("stems") or {}).get("vocals")
        res = closeness.check(take, vocals=vocals, bpm=closeness.take_bpm(take),
                              progress=lambda f, m: say(event="progress", stage="release", overall=0.9, message=m))
        check("Not too close to a catalog song", res["verdict"] != "too_close", res["message"],
              todo=res["verdict"] != "clear" or not res["songs"])
        return res
    except Exception as ex:  # noqa: BLE001
        check("Not too close to a catalog song", False, f"Couldn't run the check ({str(ex)[:120]})", todo=True)
        return None


def release(take, meta, out_dir, cover=None, bits=16, with_instrumental=False, lyric=None):
    """Everything for an Amuse upload in one folder, plus a checklist of what's done and what's left."""
    title = meta.get("title") or "Untitled"
    artist = meta.get("artist") or ""
    os.makedirs(out_dir, exist_ok=True)
    checks, files = [], {}

    def check(name, ok, detail, todo=False):
        checks.append({"name": name, "ok": bool(ok), "detail": detail, "todo": todo})

    steps = 2 + with_instrumental
    done = 0

    def progress(msg):
        say(event="progress", stage="release", overall=round(0.05 + 0.85 * done / steps, 3), message=msg)

    progress("Mastering the song")
    main = export(take, os.path.join(out_dir, f"{_safe(title)}.wav"), bits=bits)
    files["audio"] = os.path.basename(main["file"])
    done += 1
    check("Audio format", main["sample_rate"] == SR and main["channels"] == 2 and main["bits"] in (16, 24),
          f"WAV, {main['sample_rate'] / 1000:g} kHz, {main['bits']}-bit, stereo"
          + (" (Hi-Res: only delivered on Amuse paid plans)" if main["bits"] == 24 else ""))
    check("Loudness", main["lufs"] is not None and abs(main["lufs"] + 14) < 1.0,
          f"{main['lufs']} LUFS (Spotify/Apple target -14)")
    check("True peak", main["true_peak"] is not None and main["true_peak"] <= -0.9,
          f"{main['true_peak']} dBTP (max -1)")
    check("Length", 30 <= main["seconds"] <= 900, f"{int(main['seconds'] // 60)}:{int(main['seconds'] % 60):02d}")

    _, timing = sources(take)
    explicit = None
    if timing:
        hits = swears(json.load(open(timing)))
        explicit = bool(hits)
        found = sorted({re.sub(r'[^a-z]', '', h['word'].lower()) for h in hits})
        check("Explicit", True, ("Mark the track EXPLICIT in Amuse (heard: " + ", ".join(found) + ")") if hits
              else "No swears heard: you can leave Explicit off")
    if with_instrumental and timing:
        progress("Making the instrumental")
        c = export(take, os.path.join(out_dir, f"{_safe(title)} (Instrumental).wav"), bits=bits,
                   audio=instrumental(take))
        files["instrumental"] = os.path.basename(c["file"])
        check("Instrumental", True, "For TikTok, sync licensing or a separate instrumental release")
        done += 1

    progress("Checking the cover")
    if cover and os.path.exists(cover):
        dest = os.path.join(out_dir, "Cover.jpg")
        info = image_info(cover)
        size = min(max(info["width"], 1400), 6000) if info["width"] == info["height"] else 3000
        subprocess.run(["sips", "-z", str(size), str(size), "-m", "/System/Library/ColorSync/Profiles/sRGB Profile.icc",
                        "-s", "format", "jpeg", "-s", "formatOptions", "92", cover, "--out", dest],
                       capture_output=True, check=True)
        info = image_info(dest)
        files["cover"] = "Cover.jpg"
        check("Cover art", info["width"] == info["height"] and 1400 <= info["width"] <= 6000,
              f"{info['width']}x{info['height']} JPG, sRGB"
              + ("" if info["width"] >= 3000 else " (3000x3000 recommended)"))
        check("Cover content", True, "Look it over: no URLs, @handles, logos, dates, QR codes, borders or "
              "real people; any text must be exactly the artist/title", todo=True)
    else:
        check("Cover art", False, "No cover yet: use \"Make album art\" or add a 3000x3000 JPG", todo=True)
    done += 1

    if (lyric and os.path.exists(lyric)) or timing:
        with open(os.path.join(out_dir, "Lyrics.txt"), "w") as f:
            # what was actually sung (with your per-word picks), else the lyric sheet
            f.write(lyrics_sung(json.load(open(timing)), lyric) if timing else _lyrics_plain(lyric))
        files["lyrics"] = "Lyrics.txt"
        check("Lyrics", True, "Lyrics.txt: the words as sung, for Musixmatch (Amuse doesn't take lyrics; "
              "Spotify/Apple get them from Musixmatch)", todo=True)

    writers = [w for w in meta.get("songwriters", []) if w.strip()]
    check("Artist name", bool(artist), artist or "Missing", todo=not artist)
    check("Songwriters (legal names)", bool(writers), ", ".join(writers) if writers else
          "Missing: Amuse needs the legal First Last name of the composer and lyricist", todo=not writers)
    check("Credits for Apple Music", True, f"Performer: {meta.get('performer') or artist or '?'}; "
          f"Producer: {meta.get('producer') or artist or '?'} (at least one of each per track)", todo=True)
    check("ISRC", True, meta.get("isrc") or "Amuse assigns one (keep it if you ever re-upload this song)")
    check("AI music rules", True, "Amuse takes AI music: max 10 releases a week, no Meta (Instagram/Facebook) "
          "or YouTube Content ID delivery, nothing imitating a real artist", todo=True)
    names = name_check(check, meta, artist)
    if names:
        checks[-1]["names"] = names
    progress("Checking it isn't too close to a catalog song")
    close_check(check, take, timing)
    rules_detail, rules_fresh = amuse_rules_check()
    check("Amuse rules check", rules_fresh, rules_detail, todo=True)

    info = {
        "title": title, "artist": artist, "featured": meta.get("featured", []),
        "genre": meta.get("genre", ""), "subgenre": meta.get("subgenre", ""),
        "language": meta.get("language", "English"), "explicit": explicit if explicit is not None else meta.get("explicit"),
        "songwriters": writers, "composer": meta.get("composer") or (writers[0] if writers else ""),
        "lyricist": meta.get("lyricist") or (writers[0] if writers else ""),
        "producer": meta.get("producer") or artist, "performer": meta.get("performer") or artist,
        "label": meta.get("label", ""), "release_date": meta.get("release_date", ""),
        "isrc": meta.get("isrc", ""), "ai_generated": True,
        "audio": main, "files": files,
    }
    json.dump(info, open(os.path.join(out_dir, "release.json"), "w"), indent=2)
    with open(os.path.join(out_dir, "Release info.txt"), "w") as f:
        f.write(_release_text(info, checks))
    say(event="progress", stage="release", overall=1.0, message="Release folder ready")
    return {"folder": out_dir, "checks": checks, "files": files, "explicit": info["explicit"]}


def _release_text(info, checks):
    L = [f"{info['artist'] or '(artist)'} - {info['title']}", "=" * 50, "",
         "Copy these into the Amuse release builder:", ""]
    rows = [("Release title", info["title"]), ("Track title", info["title"]), ("Main artist", info["artist"]),
            ("Featured artists", ", ".join(info["featured"])), ("Genre", info["genre"]),
            ("Subgenre", info["subgenre"]), ("Language", info["language"]),
            ("Explicit", {True: "Yes", False: "No", None: "?"}[info["explicit"]]),
            ("Composer (legal name)", info["composer"]), ("Lyricist (legal name)", info["lyricist"]),
            ("Producer", info["producer"]), ("Performer", info["performer"]), ("Label", info["label"]),
            ("Release date", info["release_date"]), ("ISRC", info["isrc"] or "(Amuse assigns)")]
    L += [f"  {k + ':':24}{v}" for k, v in rows]
    L += ["", "Files:", ""] + [f"  {k:13}{v}" for k, v in info["files"].items()]
    L += ["", "Checklist:", ""]
    for c in checks:
        mark = "[x]" if c["ok"] and not c["todo"] else ("[ ]" if c["todo"] or not c["ok"] else "[x]")
        L.append(f"  {mark} {c['name']}: {c['detail']}")
    L += ["", "Made with Lyric Studio (local AI: ACE-Step 1.5 music, FLUX.2 klein art)."]
    return "\n".join(L) + "\n"


# ---------------------------------------------------------------- CLI

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    e = sub.add_parser("export")
    e.add_argument("take")
    e.add_argument("--out", required=True)
    e.add_argument("--bits", type=int, choices=(16, 24), default=16)
    e.add_argument("--lufs", type=float, default=-14.0)
    e.add_argument("--version", choices=("main", "instrumental"), default="main")
    i = sub.add_parser("instrumental")
    i.add_argument("take")
    i.add_argument("--out", required=True)
    i.add_argument("--bits", type=int, choices=(16, 24), default=16)
    a = sub.add_parser("art")
    a.add_argument("--prompt")
    a.add_argument("--song", help=".lyric file: build the prompt from the song if --prompt is missing")
    a.add_argument("--out", required=True)
    a.add_argument("--size", type=int, default=3000)
    a.add_argument("--width", type=int, default=1024)
    a.add_argument("--height", type=int, default=1024)
    a.add_argument("--seed", type=int)
    a.add_argument("--limit-gb", type=float, default=7.0)
    a.add_argument("--letter", nargs=2, metavar=("ARTIST", "TITLE"), help="write the exact artist and title on it")
    lt = sub.add_parser("letter", help="write the exact artist/title on an existing cover")
    lt.add_argument("image")
    lt.add_argument("--artist", default="")
    lt.add_argument("--title", required=True)
    p = sub.add_parser("prompt", help="suggested album-art prompt for a .lyric file")
    p.add_argument("song")
    r = sub.add_parser("release")
    r.add_argument("take")
    r.add_argument("--meta", required=True)
    r.add_argument("--out-dir", required=True)
    r.add_argument("--cover")
    r.add_argument("--bits", type=int, choices=(16, 24), default=16)
    r.add_argument("--instrumental", action="store_true")
    r.add_argument("--lyric")
    s = sub.add_parser("swears", help="the swears heard in a take")
    s.add_argument("take")
    a_ = ap.parse_args()
    try:
        if a_.cmd == "export":
            audio = None
            if a_.version == "instrumental":
                audio = instrumental(a_.take)
            say(event="done", **export(a_.take, a_.out, a_.bits, a_.lufs, audio=audio))
        elif a_.cmd == "instrumental":
            say(event="done", **export(a_.take, a_.out, a_.bits, audio=instrumental(a_.take)))
        elif a_.cmd in ("art", "prompt"):
            song = a_.song
            prompt = getattr(a_, "prompt", None)
            if not prompt and song:
                import lyric2req
                hdr, body = lyric2req.parse_header(open(song, encoding="utf-8").read().splitlines())
                title = hdr.get("title") or os.path.splitext(os.path.basename(song))[0]
                prompt = art_prompt(title, hdr.get("style", ""), "\n".join(body))
            if a_.cmd == "prompt":
                say(event="done", prompt=prompt)
            else:
                res = art(prompt or "abstract album cover", a_.out, a_.size, a_.width, a_.height, a_.seed, a_.limit_gb)
                if a_.letter:   # keep the plain picture too (TikTok backgrounds, re-lettering)
                    plain = os.path.splitext(a_.out)[0] + " (no text)" + os.path.splitext(a_.out)[1]
                    shutil.copyfile(a_.out, plain)
                    add_title(a_.out, *a_.letter)
                    res["plain"] = plain
                say(event="done", prompt=prompt, **res)
        elif a_.cmd == "letter":
            add_title(a_.image, a_.artist, a_.title)
            say(event="done", file=a_.image)
        elif a_.cmd == "release":
            meta = json.load(open(a_.meta))
            say(event="done", **release(a_.take, meta, a_.out_dir, a_.cover, a_.bits,
                                        a_.instrumental, a_.lyric))
        elif a_.cmd == "swears":
            _, timing = sources(a_.take)
            hits = swears(json.load(open(timing))) if timing else []
            say(event="done", swears=[{"word": h["word"], "start": h["start"]} for h in hits])
    except Exception as ex:  # noqa: BLE001 - report every failure to the app as JSON
        say(event="error", message=str(ex))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
