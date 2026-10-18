"""TikTok hook videos from a finished take: the catchiest parts of the song (choruses first, then the
loudest other sections), each as a 9:16 video with word-timed lyrics over a picture.

  tiktok.py <take> --out-dir D [--count 3] [--clean] [--bg image | --prompt P] [--lyric song.lyric]
            [--artist A] [--title T] [--hook-text "POV: ..."] [--min 15] [--max 30] [--starts 23.0,76.4]
  tiktok.py <take> --list [--lyric song.lyric]        (just the hook candidates, as JSON)

Video: 1080x1920, 30 fps, H.264 High + AAC 192k 44.1 kHz, -14 LUFS. Captions sit in the middle
(y 760-1250), clear of TikTok's top bar, right-hand buttons and bottom caption area.
"""
import argparse, json, os, re, subprocess, sys, tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import release  # noqa: E402
from engine import _ff, _wav_read, find_ffmpeg  # noqa: E402

W, H, FPS = 1080, 1920, 30
FONT = "/System/Library/Fonts/Supplemental/Arial Black.ttf"
FONT_AD = "/System/Library/Fonts/Supplemental/Arial Bold Italic.ttf"
SAFE_X = 130                # sides (right side also has TikTok's buttons)
CAPTION_Y = (760, 1250)     # where the lyric goes
TOP_Y = 300                 # under TikTok's top bar
YELLOW = (255, 214, 10)


def say(**kw):
    print(json.dumps(kw), flush=True)


# ---------------------------------------------------------------- finding hooks

def sections(lyric_path, n_lines):
    """Section name for each lyric line (in words.json line numbering)."""
    names = ["" for _ in range(n_lines)]
    if not lyric_path or not os.path.exists(lyric_path):
        return names
    import lyric2req
    _, body = lyric2req.parse_header(open(lyric_path, encoding="utf-8").read().splitlines())
    cur, li = "", 0
    for raw in body:
        t = raw.strip()
        if not t:
            continue
        if t.startswith("[") and t.endswith("]"):
            cur = t[1:-1].strip()
            continue
        if li < n_lines:
            names[li] = cur
        li += 1
    return names


def candidates(timing, lyric_path, audio, sr):
    """Each section occurrence: start/end of its sung words, its text and how loud it is."""
    words = [w for w in timing["words"] if not w.get("adlib")]
    lines = timing["lines"]
    names = sections(lyric_path, len(lines))
    blocks = []
    for w in words:
        key = names[w["line"]] or "Song"
        if blocks and blocks[-1]["name"] == key and w["line"] - blocks[-1]["last_line"] <= 1:
            b = blocks[-1]
            b["end"] = max(b["end"], w["end"])
            b["last_line"] = w["line"]
        else:
            blocks.append({"name": key, "start": w["start"], "end": w["end"], "first_line": w["line"], "last_line": w["line"]})
    mono = audio.mean(1)
    for b in blocks:
        seg = mono[int(b["start"] * sr):int(b["end"] * sr)]
        b["loud"] = float(20 * np.log10(np.sqrt(np.mean(seg ** 2)) + 1e-9)) if len(seg) else -99.0
        b["text"] = " / ".join(lines[b["first_line"]:b["last_line"] + 1])
        b["hook"] = bool(re.search(r"chorus|hook|refrain|drop", b["name"], re.I))
    return blocks


def pick(blocks, count, min_len, max_len, total):
    """Hooks first (each different chorus text once, its loudest time), then the loudest other parts."""
    seen, out = set(), []
    order = sorted(blocks, key=lambda b: (not b["hook"], -b["loud"]))
    for b in order:
        key = re.sub(r"[^a-z]", "", b["text"].lower())[:120]
        if key in seen or b["end"] - b["start"] < 4:
            continue
        seen.add(key)
        out.append(b)
        if len(out) >= count:
            break
    clips = []
    for b in out:
        s = max(0.0, b["start"] - 0.35)              # catch the breath / pickup before the first word
        e = min(total, max(b["end"] + 0.8, s + min_len))
        e = min(e, s + max_len)
        clips.append({"name": b["name"] or "Hook", "start": round(s, 2), "end": round(e, 2),
                      "text": b["text"], "loud": round(b["loud"], 1)})
    return clips


# ---------------------------------------------------------------- drawing

class Captions:
    """Draws the lyric for a moment: the current line, sung words white, the word being sung
    yellow, the rest dimmed; an active ad-lib in small italics underneath."""

    def __init__(self, timing, clean=False):
        from PIL import ImageFont
        self.words = sorted(timing["words"], key=lambda w: w["start"])
        if clean:   # radio edit: swears shown as f***
            self.words = [dict(w, word=_mask(w["word"])) if release.is_profane(w["word"]) else w for w in self.words]
        self.main = [w for w in self.words if not w.get("adlib")]
        self.ad = [w for w in self.words if w.get("adlib")]
        self.lines = {}
        for w in self.main:
            self.lines.setdefault(w["line"], []).append(w)
        self.font = ImageFont.truetype(FONT, 78)
        self.font_ad = ImageFont.truetype(FONT_AD, 54)
        self.cache = {}

    def line_at(self, t):
        best = None
        for li, ws in self.lines.items():
            a, b = ws[0]["start"], ws[-1]["end"]
            if a - 0.5 <= t <= b + 0.4:                 # shown a little before, held a little after
                if best is None or a > self.lines[best][0]["start"]:
                    best = li
        return best

    def state(self, t):
        li = self.line_at(t)
        cur = -1
        if li is not None:
            for k, w in enumerate(self.lines[li]):
                if w["start"] <= t:
                    cur = k
        ad = next((i for i, w in enumerate(self.ad) if w["start"] - 0.05 <= t <= max(w["end"], w["start"] + 0.5) + 0.3), None)
        if ad is not None and li is not None and self.ad[ad]["line"] not in (li, li - 1):
            ad = None        # an ad-lib only shows with its own line (or just after it)
        if ad is not None:   # show the whole ad-lib group (consecutive ad-lib words of that line)
            line = self.ad[ad]["line"]
            grp = [w for w in self.ad if w["line"] == line and abs(w["start"] - self.ad[ad]["start"]) < 3]
            ad = (line, tuple(w["word"] for w in grp))
        return li, cur, ad

    def layer(self, t):
        from PIL import Image, ImageDraw
        key = self.state(t)
        if key in self.cache:
            return self.cache[key]
        li, cur, ad = key
        im = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        d = ImageDraw.Draw(im)
        if li is not None:
            ws = self.lines[li]
            rows, row, x = [], [], 0
            space = d.textlength(" ", font=self.font)
            for k, w in enumerate(ws):
                text = w["word"]
                tw = d.textlength(text, font=self.font)
                if row and x + space + tw > W - 2 * SAFE_X:
                    rows.append(row)
                    row, x = [], 0
                row.append((k, text, tw))
                x += (space if len(row) > 1 else 0) + tw
            if row:
                rows.append(row)
            lh = 98
            y = (CAPTION_Y[0] + CAPTION_Y[1]) / 2 - len(rows) * lh / 2
            for r in rows:
                width = sum(tw for _, _, tw in r) + space * (len(r) - 1)
                x = (W - width) / 2
                for k, text, tw in r:
                    if k == cur:
                        fill = YELLOW + (255,)
                    elif k < cur:
                        fill = (255, 255, 255, 255)
                    else:
                        fill = (255, 255, 255, 120)
                    d.text((x, y), text, font=self.font, fill=fill, stroke_width=7, stroke_fill=(0, 0, 0, 255))
                    x += tw + space
                y += lh
            if ad:
                text = "(" + " ".join(ad[1]).strip("()") + ")"
                tw = d.textlength(text, font=self.font_ad)
                d.text(((W - tw) / 2, y + 20), text, font=self.font_ad, fill=(215, 190, 255, 255),
                       stroke_width=5, stroke_fill=(0, 0, 0, 255))
        elif ad:
            text = "(" + " ".join(ad[1]).strip("()") + ")"
            tw = d.textlength(text, font=self.font_ad)
            d.text(((W - tw) / 2, (CAPTION_Y[0] + CAPTION_Y[1]) / 2), text, font=self.font_ad,
                   fill=(215, 190, 255, 255), stroke_width=5, stroke_fill=(0, 0, 0, 255))
        if len(self.cache) > 400:
            self.cache.clear()
        self.cache[key] = im
        return im


def _mask(word):
    m = re.search(r"[A-Za-z]", word)
    if not m:
        return word
    i = m.start()
    return word[:i + 1] + re.sub(r"[A-Za-z]", "*", word[i + 1:])


def _background(path):
    """The picture filling 9:16, a little larger than the frame so it can slowly zoom."""
    from PIL import Image, ImageEnhance
    im = Image.open(path).convert("RGB")
    scale = max(W / im.width, H / im.height) * 1.12
    im = im.resize((int(im.width * scale) + 1, int(im.height * scale) + 1), Image.LANCZOS)
    return ImageEnhance.Brightness(im).enhance(0.62)   # darker: the lyric must read on anything


def _top_text(d, text, font, y):
    tw = d.textlength(text, font=font)
    if tw > W - 2 * SAFE_X:
        return
    d.text(((W - tw) / 2, y), text, font=font, fill=(255, 255, 255, 235), stroke_width=5, stroke_fill=(0, 0, 0, 255))


def render(clip, timing, audio_path, bg, out, artist="", title="", hook_text="", clean=False):
    from PIL import Image, ImageDraw, ImageFont
    dur = clip["end"] - clip["start"]
    n = int(round(dur * FPS))
    base = _background(bg)
    cap = Captions(timing, clean)
    small = ImageFont.truetype(FONT, 46)
    big = ImageFont.truetype(FONT, 70)
    over = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    od = ImageDraw.Draw(over)
    tag = " - ".join(x for x in (artist, title) if x)
    if tag:
        _top_text(od, tag, small, TOP_Y)
    hook = None
    if hook_text:
        hook = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        _top_text(ImageDraw.Draw(hook), hook_text, big, TOP_Y + 80)

    ff = find_ffmpeg()
    cmd = [ff, "-y", "-hide_banner", "-loglevel", "error",
           "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
           "-i", audio_path, "-map", "0:v", "-map", "1:a",
           "-c:v", "libx264", "-profile:v", "high", "-preset", "medium", "-crf", "18",
           "-maxrate", "8M", "-bufsize", "12M", "-pix_fmt", "yuv420p",
           "-c:a", "aac", "-b:a", "192k", "-ar", "44100", "-shortest", "-movflags", "+faststart", out]
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    bw, bh = base.size
    for f in range(n):
        t = clip["start"] + f / FPS
        z = 1.0 + 0.10 * f / max(1, n - 1)                # slow push in
        ch = H * 1.12 / z
        cw = ch * W / H
        x0, y0 = (bw - cw) / 2, (bh - ch) / 2
        frame = base.resize((W, H), Image.BILINEAR, box=(x0, y0, x0 + cw, y0 + ch)).convert("RGBA")
        frame.alpha_composite(over)
        if hook is not None and f < FPS * 3:
            frame.alpha_composite(hook)
        frame.alpha_composite(cap.layer(t))
        p.stdin.write(frame.convert("RGB").tobytes())
        if f % 60 == 0:
            say(event="progress", stage="video", fraction=round(f / n, 3), message=f"Drawing {clip['name']}")
    p.stdin.close()
    if p.wait():
        raise RuntimeError("ffmpeg couldn't make the video")


def clip_audio(master, start, end, out):
    dur = end - start
    _ff("-ss", f"{start:.3f}", "-t", f"{dur:.3f}", "-i", master,
        "-af", f"afade=t=in:d=0.04,afade=t=out:st={max(0, dur - 1.2):.3f}:d=1.2", "-ar", "44100", "-c:a", "pcm_s16le", out)


# ---------------------------------------------------------------- CLI

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("take")
    ap.add_argument("--out-dir")
    ap.add_argument("--count", type=int, default=3)
    ap.add_argument("--bg", help="background picture (else one is generated)")
    ap.add_argument("--prompt", help="what to paint for the background")
    ap.add_argument("--lyric", help=".lyric file (section names: choruses become hooks first)")
    ap.add_argument("--artist", default="")
    ap.add_argument("--title", default="")
    ap.add_argument("--hook-text", default="", help="big text for the first 3 s")
    ap.add_argument("--min", type=float, default=15.0)
    ap.add_argument("--max", type=float, default=30.0)
    ap.add_argument("--starts", help="comma-separated start times to use instead of picking hooks")
    ap.add_argument("--clean", action="store_true", help="radio edit: swears muted (and starred in the lyrics)")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--limit-gb", type=float, default=7.0)
    a = ap.parse_args()
    try:
        src, timing_path = release.sources(a.take)
        if not timing_path:
            raise RuntimeError("This take has no word timing yet: open it in Edit mix once to listen for the words.")
        timing = json.load(open(timing_path))
        audio = release._float(src, 22050)
        total = len(audio) / 22050
        blocks = candidates(timing, a.lyric, audio, 22050)
        if a.starts:
            clips = []
            for k, s in enumerate(float(x) for x in a.starts.split(",") if x.strip()):
                clips.append({"name": f"Clip {k + 1}", "start": s, "end": min(total, s + a.min), "text": ""})
        else:
            clips = pick(blocks, a.count, a.min, a.max, total)
        if a.list:
            say(event="done", clips=clips)
            return 0
        if not a.out_dir:
            raise RuntimeError("--out-dir is needed")
        os.makedirs(a.out_dir, exist_ok=True)
        work = tempfile.mkdtemp(prefix="tiktok-")
        bg = a.bg
        if not bg:
            bg = os.path.join(a.out_dir, "Background.jpg")
            prompt = a.prompt
            if not prompt and a.lyric:
                import lyric2req
                hdr, body = lyric2req.parse_header(open(a.lyric, encoding="utf-8").read().splitlines())
                prompt = release.art_prompt(a.title, hdr.get("style", ""), "\n".join(body))
            release.art((prompt or "moody night city, neon, cinematic") + ". Vertical phone wallpaper",
                        bg, size=1920, width=576, height=1024, limit_gb=a.limit_gb)
        say(event="progress", stage="master", overall=0.3, message="Matching streaming loudness")
        master = os.path.join(work, "master.wav")
        release.export(a.take, master, bits=16, audio=release.clean(a.take)[0] if a.clean else None)
        base = os.path.splitext(os.path.basename(src))[0]
        made = []
        for k, c in enumerate(clips):
            say(event="progress", stage="video", overall=round(0.35 + 0.6 * k / len(clips), 3),
                message=f"Making video {k + 1} of {len(clips)} ({c['name']})")
            wav = os.path.join(work, f"clip{k}.wav")
            clip_audio(master, c["start"], c["end"], wav)
            m, s_ = divmod(int(c["start"]), 60)
            out = os.path.join(a.out_dir, f"{base} - Hook {k + 1} ({c['name']} {m}.{s_:02d}).mp4")
            render(c, timing, wav, bg, out, a.artist, a.title, a.hook_text, a.clean)
            made.append(out)
        with open(os.path.join(a.out_dir, "Post captions.txt"), "w") as f:
            tag = re.sub(r"\W+", "", a.title.lower()) if a.title else "newmusic"
            for k, c in enumerate(clips):
                first = (c["text"].split(" / ")[0] if c["text"] else "").strip()
                f.write(f"Hook {k + 1}: \"{first}\" 🔊 {a.artist + ' - ' if a.artist else ''}{a.title or ''}\n"
                        f"#newmusic #{tag} #rap #fyp\n\n")
        import shutil
        shutil.rmtree(work, ignore_errors=True)
        say(event="done", folder=a.out_dir, videos=made, clips=clips, background=bg)
    except Exception as ex:  # noqa: BLE001
        say(event="error", message=str(ex))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
