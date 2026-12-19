#!/usr/bin/env python3
"""Music engine CLI: the one entry point the app calls.

  engine.py render  <song.lyric> --mode draft|final --out <dir> [--style TEXT] [--seed N]
  engine.py suggest <lyrics.txt|->            (section suggestions as JSON on stdout)
  engine.py check                             (are binaries/models in place?)
  engine.py words <take> --lyrics L --stems-dir D --out T.json   (when is each word sung; align.py)
  engine.py wordedit <T.json> --edits E.json --out new.wav       (stretch/move words; wordedit.py)
  engine.py release export|clean|instrumental|art|release ...   (streaming WAVs, album art, Amuse folder; release.py)
  engine.py tiktok <take> --out-dir D ...                       (TikTok hook videos; tiktok.py)
  engine.py voice prepare|convert|list ...                      (voice copier: your voice; voice.py)

`render` prints one JSON object per line on stdout, e.g.
  {"event": "progress", "stage": "plan", "fraction": 0.42, "overall": 0.12, "message": "Writing the song plan"}
  {"event": "done", "wav": "...", "mp3": "...", "seconds": 512.3, "peak_gb": 4.55}
  {"event": "error", "message": "..."}

Every model process runs under the memory guard (see guard.py): it is killed when its
phys_footprint passes --limit-gb (default 7). Only one model is resident at a time.
"""
import argparse, json, os, re, shutil, signal, subprocess, sys, tempfile, threading, time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import guard        # noqa: E402  (footprint(), swap_used_mb())
import lyric2req    # noqa: E402

MODELS = os.path.join(HERE, "models", "gguf")
LLM_DIR = os.path.join(HERE, "models", "llm", "Qwen3.5-4B-MLX-4bit")
BIN = os.path.join(HERE, "acestep.cpp", "build")
VAE_ARGS = ["--vae-chunk", "256", "--vae-overlap", "32"]  # default tiles hit Metal OOM on 8 GB
AIL_LLM = os.environ.get("AIL_LLM", "")   # set: the music model and planner run in ail-llm (same flags, files, progress lines)


def ace_cmd(tool):
    """The command that starts acestep.cpp's `tool` (ace-lm, ace-synth), or `$AIL_LLM tool` when AIL_LLM is set."""
    return [AIL_LLM, tool] if AIL_LLM else [os.path.join(BIN, tool)]

# Draft = fast; Final = best quality (Kaleb's picks, 2026-10-17).
MODES = {
    "draft": dict(lm="acestep-5Hz-lm-0.6B-Q8_0.gguf", synth="acestep-v15-turbo-Q8_0.gguf",
                  steps=8, guidance=1.0, shift=3.0),
    "final": dict(lm="acestep-5Hz-lm-4B-Q6_K.gguf", synth="acestep-v15-sft-Q8_0.gguf",
                  steps=50, guidance=7.0, shift=1.0),
}
# Rough share of wall time per stage, used for the overall progress bar.
WEIGHTS = {"draft": {"plan": 0.15, "music": 0.20, "decode": 0.62, "export": 0.03},
           "final": {"plan": 0.27, "music": 0.50, "decode": 0.22, "export": 0.01}}
DECODE_SEC_PER_TILE = 5.3   # measured: 26 tiles of 256 frames in ~138 s


def emit(**kw):
    print(json.dumps(kw), flush=True)


def find_ffmpeg():
    for p in (shutil.which("ffmpeg"), "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"):
        if p and os.path.exists(p):
            return p
    return None


ACTIVE = set()   # running Guarded children: stopped with us when the app cancels


def _on_term(*_):
    for g in list(ACTIVE):
        g.terminate()
    sys.exit(130)


class Guarded:
    """Run a command under the memory guard, feeding each stderr/stdout line to on_line."""

    def __init__(self, limit_gb):
        self.limit = int(limit_gb * 1024 ** 3)
        self.peak = 0
        self.proc = None
        self.killed_for_memory = False

    def run(self, cmd, on_line, env=None, log=None):
        self.proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     env=env, bufsize=1, text=True, errors="replace")
        ACTIVE.add(self)
        stop = threading.Event()

        def watch():
            while not stop.is_set() and self.proc.poll() is None:
                fp = guard.footprint(self.proc.pid) or 0
                self.peak = max(self.peak, fp)
                if fp > self.limit:
                    self.killed_for_memory = True
                    self.proc.send_signal(signal.SIGTERM)
                    try:
                        self.proc.wait(5)
                    except subprocess.TimeoutExpired:
                        self.proc.kill()
                    return
                time.sleep(0.5)

        t = threading.Thread(target=watch, daemon=True)
        t.start()
        for line in self.proc.stdout:
            if log:
                log.write(line)
            on_line(line.rstrip("\n"))
        rc = self.proc.wait()
        ACTIVE.discard(self)
        stop.set()
        t.join(1)
        return rc

    def terminate(self):
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()


def render(args):
    mode = MODES[args.mode]
    w = WEIGHTS[args.mode]
    os.makedirs(args.out, exist_ok=True)
    work = tempfile.mkdtemp(prefix="render-", dir=args.out)
    t_start = time.time()
    g = Guarded(args.limit_gb)
    signal.signal(signal.SIGTERM, _on_term)
    log = open(os.path.join(work, "engine.log"), "w")

    base = {"plan": 0.0, "music": w["plan"], "decode": w["plan"] + w["music"],
            "export": w["plan"] + w["music"] + w["decode"]}

    def progress(stage, frac, message):
        frac = max(0.0, min(1.0, frac))
        emit(event="progress", stage=stage, fraction=round(frac, 3),
             overall=round(base[stage] + w[stage] * frac, 3), message=message)

    # 1. .lyric -> request
    req_path = os.path.join(work, "request.json")
    conv = [sys.executable, os.path.join(HERE, "lyric2req.py"), args.song, req_path,
            "--lm", mode["lm"], "--synth", mode["synth"], "--seed", str(args.seed)]
    r = subprocess.run(conv, capture_output=True, text=True)
    if r.returncode:
        emit(event="error", message="Couldn't read the lyric file: " + (r.stderr.strip() or r.stdout.strip()))
        return 1
    req = json.load(open(req_path))
    if args.style:
        req["caption"] = args.style
    req.update(inference_steps=mode["steps"], guidance_scale=mode["guidance"], shift=mode["shift"])
    json.dump(req, open(req_path, "w"), indent=1)
    duration = float(req.get("duration") or 120)

    # 2. planner LM (GPU; fp32 activations so the 4B doesn't overflow fp16 on Metal)
    progress("plan", 0, "Planning the song")
    env = dict(os.environ, GGML_METAL_F32_ACT="1")
    codes_total = max(1, int(duration * 5))
    state = {"phase": 1}

    def on_lm(line):
        if "[LM-Phase2] max_tokens" in line:
            state["phase"] = 2
        m = re.search(r"\[LM-Phase2\] Step \d+, \d+ active, (\d+) total codes", line)
        if m:
            progress("plan", 0.15 + 0.85 * int(m.group(1)) / codes_total, "Writing the melody and rhythm")
        elif "[LM-Phase1] Step" in line or "[LM-Phase1] Prefill" in line:
            progress("plan", 0.08, "Reading your lyrics")

    rc = g.run(ace_cmd("ace-lm") + ["--models", MODELS, "--request", req_path,
                "--device", "MTL0", "--max-seq", "4096"], on_lm, env=env, log=log)
    plan_path = os.path.join(work, "request0.json")
    if g.killed_for_memory:
        emit(event="error", message="Stopped: the planner went over the memory limit.")
        return 1
    if rc or not os.path.exists(plan_path) or not json.load(open(plan_path)).get("audio_codes"):
        emit(event="error", message=f"The planner failed (exit {rc}). See {log.name}")
        return 1
    plan = json.load(open(plan_path))
    emit(event="plan", bpm=plan.get("bpm"), key=plan.get("keyscale"), duration=plan.get("duration"),
         caption=plan.get("caption"))

    # 3. music model + audio decode
    progress("music", 0, "Loading the music model")
    st = {"decode_start": None, "tiles": 1}

    def on_synth(line):
        m = re.search(r"\[DiT\] Step (\d+)/(\d+)", line)
        if m:
            progress("music", int(m.group(1)) / int(m.group(2)), f"Making the music (step {m.group(1)} of {m.group(2)})")
            return
        m = re.search(r"\[VAE\] Tiled decode: (\d+) tiles", line)
        if m:
            st["tiles"], st["decode_start"] = int(m.group(1)), time.time()
            progress("decode", 0, "Turning it into audio")

    ticker_stop = threading.Event()

    def ticker():  # the decoder doesn't report per tile; estimate from measured speed
        while not ticker_stop.wait(2):
            if st["decode_start"]:
                frac = (time.time() - st["decode_start"]) / (st["tiles"] * DECODE_SEC_PER_TILE)
                progress("decode", min(0.97, frac), "Turning it into audio")

    tk = threading.Thread(target=ticker, daemon=True)
    tk.start()
    rc = g.run(ace_cmd("ace-synth") + ["--models", MODELS, "--request", plan_path] + VAE_ARGS,
               on_synth, log=log)
    ticker_stop.set()
    wav_tmp = os.path.join(work, "request00.wav")
    if not os.path.exists(wav_tmp):
        cand = [f for f in os.listdir(work) if f.endswith(".wav")]
        wav_tmp = os.path.join(work, cand[0]) if cand else None
    if g.killed_for_memory:
        emit(event="error", message="Stopped: the music model went over the memory limit.")
        return 1
    if rc or not wav_tmp:
        emit(event="error", message=f"The music step failed (exit {rc}). See {log.name}")
        return 1

    # 4. export
    progress("export", 0, "Saving")
    stamp = time.strftime("%Y-%m-%d %H.%M.%S")
    name = f"{args.mode.capitalize()} {stamp}"
    wav = os.path.join(args.out, name + ".wav")
    shutil.move(wav_tmp, wav)
    shutil.move(plan_path, os.path.join(args.out, name + ".plan.json"))
    mp3 = None
    ff = find_ffmpeg()
    if ff:
        mp3 = os.path.join(args.out, name + ".mp3")
        subprocess.run([ff, "-y", "-loglevel", "error", "-i", wav, "-b:a", "192k", mp3])
    log.close()
    shutil.move(log.name, os.path.join(args.out, name + ".log"))
    shutil.rmtree(work, ignore_errors=True)
    progress("export", 1, "Done")
    emit(event="done", wav=wav, mp3=mp3, seconds=round(time.time() - t_start, 1),
         peak_gb=round(g.peak / 1024 ** 3, 2), mode=args.mode)
    return 0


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


# ---------------------------------------------------------------------------------------------
# Sound layers: the app adds a tunable effect (bass drop, impact, riser), then the AI can blend
# it into the mix by re-rendering only a short window around it (cover-nofsq: stays close to the
# source; cover_noise_strength sets how much the AI may change).

BLEND = {"light": 0.7, "medium": 0.4, "strong": 0.0}   # cover_noise_strength (1.0 = no change)
BLEND_PAD = 6.0        # seconds of context on each side of the sound
CROSSFADE = 0.75


def _ff(*args):
    ff = find_ffmpeg()
    if not ff:
        raise RuntimeError("ffmpeg not found")
    r = subprocess.run([ff, "-y", "-hide_banner", "-loglevel", "error", *args], capture_output=True, text=True)
    if r.returncode:
        raise RuntimeError(r.stderr.strip() or "ffmpeg failed")


def _duration(path):
    import wave
    if path.endswith(".wav"):
        with wave.open(path) as w:
            return w.getnframes() / w.getframerate()
    ff = find_ffmpeg()
    probe = os.path.join(os.path.dirname(ff), "ffprobe")
    out = subprocess.run([probe, "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path],
                         capture_output=True, text=True).stdout
    return float(out.strip() or 0)


def sound_cmd(args):
    import sounds
    params = {k: v for k, v in dict(pitch=args.pitch, length=args.length, drop=args.drop,
                                    punch=args.punch, drive=args.drive).items() if v is not None}
    if args.kind not in ("bassdrop", "808"):
        params.pop("drop", None)
    if args.rhythm != "one":
        params.update(bpm=args.bpm, bars=args.bars, swing=args.swing, humanize=args.humanize, phase_beats=args.phase_beats)
    sounds.write_wav(args.out, sounds.render(args.kind, args.rhythm, **params))
    print(json.dumps({"event": "done", "wav": args.out, "seconds": round(_duration(args.out), 3),
                      "ends_at_point": args.kind in sounds.ENDS_AT_POINT and args.rhythm == "one"}))
    return 0


def beatgrid_cmd(args):
    """Where the beats fall in a take: grid phase, plus --at snapped to the nearest grid point."""
    import sounds
    src = args.take
    if not src.endswith(".wav"):
        src = os.path.join(tempfile.mkdtemp(), "take.wav")
        _ff("-i", args.take, "-ac", "1", "-ar", "24000", src)
    phase = sounds.beat_phase(src, args.bpm)
    bar = sounds.bar_phase(src, args.bpm, phase)
    res = {"bpm": args.bpm, "phase": round(phase, 4), "beat": round(60.0 / args.bpm, 4), "bar_phase": round(bar, 4)}
    if args.at is not None:
        res["snapped"] = round(sounds.snap(args.at, args.bpm, phase, args.division), 4)
    print(json.dumps(res))
    return 0


def layer_cmd(args):
    """Mix the sound into the take at --at (instant, no AI). With --preview, also write a short clip."""
    snd_len = _duration(args.sound)
    start = max(0.0, args.at - snd_len) if args.ends_at_point else args.at
    work = tempfile.mkdtemp(prefix="layer-")
    _mix_add(_to_sr(args.take, 48000, work), args.sound, start, args.gain, args.out, work)
    shutil.rmtree(work, ignore_errors=True)
    res = {"event": "done", "wav": args.out, "sound_start": round(start, 3), "sound_end": round(start + snd_len, 3)}
    if args.preview:
        p0 = max(0.0, start - 4.0)
        _ff("-ss", f"{p0:.3f}", "-t", f"{snd_len + 7.0:.3f}", "-i", args.out, "-c:a", "pcm_s16le", args.preview)
        res["preview"] = args.preview
        res["preview_start"] = round(p0, 3)
    print(json.dumps(res))
    return 0


# Blend models: fast = 2B turbo (8 steps, ~45 s per spot); best = 2B SFT, the Final-render model
# (50 steps, ~55 s per spot at medium strength; measured on the Von take).
BLEND_QUALITY = {
    "fast": dict(synth=MODES["draft"]["synth"], steps=8, guidance=1.0, shift=3.0),
    "best": dict(synth=MODES["final"]["synth"], steps=50, guidance=1.0, shift=1.0),  # CFG off: keeps the vocal (CFG 7 pulled it down ~3 dB)
}


def _blend_window(layered, start, end, strength, plan_path, style, describe, out_wav, seed=5, limit_gb=7.0,
                  progress=lambda f, m: None, quality="fast"):
    """Re-render [start - pad, end + pad] of `layered` with the AI and splice it back into a copy
    written to out_wav. Returns (ok, message_or_window, peak_bytes)."""
    work = tempfile.mkdtemp(prefix="blend-", dir=os.path.dirname(out_wav) or ".")
    # Work on a 48 kHz copy so every cut below lands on the same sample grid.
    src = os.path.join(work, "source.wav")
    _ff("-i", layered, "-ar", "48000", "-ac", "2", "-c:a", "pcm_s16le", src)
    layered = src
    sr = 48000
    total_n = int(round(_duration(layered) * sr))
    total = total_n / sr
    w0 = max(0.0, start - BLEND_PAD)
    w1 = min(total, end + BLEND_PAD)
    if w1 - w0 < 4:
        shutil.rmtree(work, ignore_errors=True)
        return False, "The change is too close to the edge of the song to blend.", 0
    W0, W1 = int(round(w0 * sr)), int(round(w1 * sr))
    # too close to an edge to crossfade there: take the window to the edge (else the splice would
    # drop the song's head or tail and shift everything after it)
    CFn = int(round(CROSSFADE * sr))
    if W0 <= CFn:
        W0 = 0
    if W1 >= total_n - CFn:
        W1 = total_n
    w0, w1 = W0 / sr, W1 / sr
    log = open(os.path.join(work, "engine.log"), "w")
    win = os.path.join(work, "window.wav")
    progress(0.02, "Cutting out the section")
    _ff("-i", layered, "-af", f"atrim=start_sample={W0}:end_sample={W1}", "-c:a", "pcm_s16le", win)

    plan = json.load(open(plan_path)) if plan_path and os.path.exists(plan_path) else {}
    q = BLEND_QUALITY[quality]
    req = {"synth_model": q["synth"], "task_type": "cover-nofsq",
           "caption": ", ".join(x for x in (style or plan.get("caption", ""), describe) if x)
                      or "same song, same style and mix",  # ace-synth refuses an empty caption
           "lyrics": "", "duration": round(w1 - w0, 3),
           "audio_cover_strength": 1.0, "cover_noise_strength": BLEND[strength],
           "inference_steps": q["steps"], "guidance_scale": q["guidance"], "shift": q["shift"],
           "seed": seed, "output_format": "wav16"}
    for k in ("bpm", "keyscale", "timesignature"):
        if plan.get(k):
            req[k] = plan[k]
    req_path = os.path.join(work, "request.json")
    json.dump(req, open(req_path, "w"), indent=1)

    g = Guarded(limit_gb)

    def on_line(line):
        if "[Store] Load DiT" in line:
            progress(0.3, "Blending with the AI")
        if "[VAE] Tiled decode:" in line:
            progress(0.6, "Turning it into audio")

    rc = g.run(ace_cmd("ace-synth") + ["--models", MODELS, "--src-audio", win, "--ref-audio", win,
                "--request", req_path] + VAE_ARGS, on_line, log=log)
    blended = os.path.join(work, "request0.wav")
    if g.killed_for_memory:
        return False, "Stopped: the blend went over the memory limit.", g.peak
    if rc or not os.path.exists(blended):
        return False, f"The blend failed (exit {rc}). See {log.name}", g.peak

    # Splice at exact samples: layered[0 : W0+CF] x blended x layered[W1-CF : end], crossfaded,
    # so everything outside the window stays bit-identical.
    progress(0.95, "Stitching it back in")
    CF = int(round(CROSSFADE * sr))
    fmt = "aformat=sample_rates=48000:channel_layouts=stereo"
    # (the model returns whole 40 ms latent frames; pad/trim to the exact window so nothing shifts)
    filt = [f"[1:a]{fmt},apad,atrim=end_sample={W1 - W0}[b]"]
    if W0 > CF:
        filt.append(f"[0:a]atrim=end_sample={W0 + CF},asetpts=N/SR/TB,{fmt}[h]")
        filt.append(f"[h][b]acrossfade=ns={CF}:c1=tri:c2=tri[hb]")
        mid = "[hb]"
    else:
        mid = "[b]"
    if W1 < total_n - CF:
        filt.append(f"[0:a]atrim=start_sample={W1 - CF},asetpts=N/SR/TB,{fmt}[t]")
        filt.append(f"{mid}[t]acrossfade=ns={CF}:c1=tri:c2=tri[out]")
        mid = "[out]"
    _ff("-i", layered, "-i", blended, "-filter_complex", ";".join(filt), "-map", mid, "-c:a", "pcm_s16le", out_wav)
    log.close()
    shutil.rmtree(work, ignore_errors=True)
    return True, [round(w0, 2), round(w1, 2)], g.peak


def blend_cmd(args):
    """Re-render [sound - pad, sound + pad] of a layered take with the AI and splice it back."""
    t_start = time.time()
    signal.signal(signal.SIGTERM, _on_term)
    out_wav = os.path.join(args.out, args.name + ".wav")
    ok, info, peak = _blend_window(
        args.layered, args.start, args.end, args.strength, args.plan, args.style, args.describe, out_wav,
        seed=args.seed, limit_gb=args.limit_gb, quality=args.quality,
        progress=lambda f, m: emit(event="progress", stage="blend", fraction=f, overall=f, message=m))
    if not ok:
        emit(event="error", message=info)
        return 1
    mp3 = os.path.join(args.out, args.name + ".mp3")
    _ff("-i", out_wav, "-b:a", "192k", mp3)
    if args.plan and os.path.exists(args.plan):
        shutil.copy(args.plan, os.path.join(args.out, args.name + ".plan.json"))
    emit(event="progress", stage="blend", fraction=1, overall=1, message="Done")
    emit(event="done", wav=out_wav, mp3=mp3, seconds=round(time.time() - t_start, 1),
         peak_gb=round(peak / 1024 ** 3, 2), window=info)
    return 0


# ---------------------------------------------------------------------------------------------
# Layers: a take plus a stack of rough, switchable changes (word edits + sound layers), like
# layers in Photoshop. `compose` renders them in seconds without AI; `bake` composes and then
# AI-blends every changed spot (nearby spots share one blend window).


def _wav_read(path):
    import wave
    with wave.open(path) as w:
        sr, ch, sw, n = w.getframerate(), w.getnchannels(), w.getsampwidth(), w.getnframes()
        raw = w.readframes(n)
    a = np.frombuffer(raw, dtype="<i2" if sw == 2 else "<i4").astype(np.float32) / (32768.0 if sw == 2 else 2 ** 31)
    a = a.reshape(-1, ch)
    return (np.repeat(a, 2, 1) if ch == 1 else a[:, :2]), sr


def _wav_write(path, x, sr):
    import wave
    with wave.open(path, "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes((np.clip(x, -1, 1) * 32767).round().astype("<i2").tobytes())


def _to_sr(path, sr, work):
    """Path of a `sr` Hz stereo 16-bit copy of `path` (the file itself if it already is one)."""
    try:
        _, have = _wav_read(path)
        if have == sr:
            return path
    except Exception:  # noqa: BLE001 - not a wav ffmpeg-free reader understands
        pass
    out = os.path.join(work, f"conv{abs(hash(path)) % 10 ** 8}.wav")
    _ff("-i", path, "-ar", str(sr), "-ac", "2", "-c:a", "pcm_s16le", out)
    return out


def _mix_add(base_path, layer, offset_s, gain_db, out_path, work):
    """base + gain * layer (placed at offset_s), by plain addition: samples the layer doesn't touch
    stay bit-identical (an ffmpeg limiter over the whole song delayed everything by a few ms).
    Only stretches that would clip are turned down (look-ahead limiter, limiter.py)."""
    base, sr = _wav_read(base_path)
    if isinstance(layer, str):
        layer, lsr = _wav_read(_to_sr(layer, sr, work))
    out = base.copy()
    i0 = int(round(offset_s * sr))
    seg = layer[: max(0, len(out) - i0)] * (10 ** (gain_db / 20))
    if len(seg):
        mixed = out[i0:i0 + len(seg)] + seg
        if np.abs(mixed).max() > 0.94:  # a clean look-ahead limiter (a soft knee distorted the vocal)
            import limiter
            # only where the layer adds sound (plus the limiter's release): the take's own hot peaks
            # elsewhere are left exactly as they were
            act = (np.abs(seg).max(1) > 1e-6).astype(np.float32)
            w = int(0.45 * sr)   # covers the limiter's release (80 ms) several times over
            c = np.concatenate([[0.0], np.cumsum(act, dtype=np.float64)])   # running window via cumsum
            idx = np.arange(len(act))
            near = (c[np.minimum(len(act), idx + w + 1)] - c[np.maximum(0, idx - w)]) > 0
            if near.any():
                lim = limiter.limit(np.where(near[:, None], mixed, 0.0).astype(mixed.dtype), sr)
                mixed = np.where(near[:, None], lim, mixed)
        out[i0:i0 + len(seg)] = mixed
    _wav_write(out_path, out, sr)


def _compose(spec, out_wav):
    """spec: {"take", "timing"?, "words": [{i,start,end}], "sounds": [{...sound params, at, gain}]}
    Returns the changed regions [(start, end)]."""
    import sounds
    work = tempfile.mkdtemp(prefix="compose-")
    cur = os.path.join(work, "base.wav")
    _ff("-i", spec["take"], "-ar", "48000", "-ac", "2", "-c:a", "pcm_s16le", cur)
    regions = []
    vocal_stem = None  # the vocal as it sounds in `cur` (warped if words were edited)
    timing = json.load(open(spec["timing"])) if spec.get("timing") and os.path.exists(spec["timing"]) else {}
    if timing.get("stems", {}).get("vocals") and os.path.exists(timing["stems"]["vocals"]):
        vocal_stem = timing["stems"]["vocals"]
    words = [w for w in spec.get("words") or []]
    if words and spec.get("timing"):
        import wordedit
        ed = os.path.join(work, "edits.json")
        json.dump(words, open(ed, "w"))
        edited = os.path.join(work, "words.wav")
        argv = sys.argv
        buf = __import__("io").StringIO()
        try:
            warped = os.path.join(work, "vocals_warped.wav")
            sys.argv = ["wordedit", spec["timing"], "--edits", ed, "--out", edited, "--vocal-out", warped]
            import contextlib
            with contextlib.redirect_stdout(buf):
                rc = wordedit.main()
        finally:
            sys.argv = argv
        res = json.loads(buf.getvalue().strip().splitlines()[-1])
        if rc or res.get("event") != "done":
            raise RuntimeError(res.get("message", "word edit failed"))
        cur2 = os.path.join(work, "base2.wav")
        _ff("-i", edited, "-ar", "48000", "-ac", "2", "-c:a", "pcm_s16le", cur2)
        cur = cur2
        vocal_stem = warped
        regions += [tuple(r) for r in res.get("regions") or [(res["start"], res["end"])]]
    _fx_defaults(spec, work)
    fx_list = [f for f in spec.get("vocal_fx") or []]
    if fx_list:
        import vocalfx, wordedit as we
        if not vocal_stem and any(f["kind"] != "stem" for f in fx_list):  # split vocals now (cached)
            import align
            stems_dir = spec.get("stems_dir") or os.path.join(os.path.dirname(spec["take"]), ".stems")
            vocal_stem = align.separate(spec["take"], stems_dir)["vocals"]
        v, vsr = we._read(vocal_stem) if vocal_stem else (np.zeros((1, 2), np.float32), 48000)
        wet = None
        for fx in [f for f in fx_list if f["kind"] == "stem"]:   # AI harmonies: a ready-made vocal stem
            if os.path.exists(fx["path"]):
                nxt = os.path.join(work, f"stem{abs(hash(fx['path'])) % 10 ** 6}.wav")
                _mix_add(cur, fx["path"], fx.get("offset", 0.0), fx.get("amount", -6.0), nxt, work)
                cur = nxt
                spots = fx.get("ranges") or [(fx.get("offset", 0.0), fx.get("offset", 0.0) + _duration(fx["path"]))]
                regions += [(r_[0], r_[1] + 0.3, "fx") for r_ in spots]
        fx_list = [f for f in fx_list if f["kind"] != "stem"]
        for fx in fx_list:
            w = vocalfx.wet_track(v, vsr, fx)
            wet = w if wet is None else wet + w
            tail = 3.5 if fx["kind"] in ("reverb", "echo") else 0.2
            # tagged "fx": audio effects already sound natural, so bake doesn't AI-blend them
            for r_ in fx.get("ranges") or [(fx.get("start", 0.0), fx.get("end") or len(v) / vsr)]:
                regions.append((r_[0], r_[1] + tail, "fx"))
        if wet is not None:
            wet_path = os.path.join(work, "vocal_fx.wav")
            _wav_write(wet_path, wet, vsr)
            nxt = os.path.join(work, "fx_mix.wav")
            _mix_add(cur, wet_path, 0.0, 0.0, nxt, work)  # resampled to the mix rate inside
            cur = nxt
    for k, snd in enumerate(spec.get("sounds") or []):
        params = {p: snd[p] for p in ("pitch", "length", "drop", "punch", "drive") if snd.get(p) is not None}
        if snd["kind"] not in ("bassdrop", "808"):
            params.pop("drop", None)
        rhythm = snd.get("rhythm", "one")
        if rhythm != "one":
            params.update(bpm=snd.get("bpm", 90), bars=snd.get("bars", 4), swing=snd.get("swing", 0.0),
                          phase_beats=snd.get("phase_beats", 0.0))
        sw = os.path.join(work, f"sound{k}.wav")
        audio = sounds.render(snd["kind"], rhythm, **params)
        # optional total length (e.g. "until the next verse") and fades
        span, fade_in, fade_out = snd.get("span"), snd.get("fade_in") or 0, snd.get("fade_out") or 0
        if span:
            audio = audio[: int(span * sounds.SR)]
        if fade_in > 0:
            k_ = min(len(audio), int(fade_in * sounds.SR))
            audio[:k_] *= np.linspace(0, 1, k_)[:, None]
        if fade_out > 0:
            k_ = min(len(audio), int(fade_out * sounds.SR))
            audio[len(audio) - k_:] *= np.linspace(1, 0, k_)[:, None] ** 1.5
        sounds.write_wav(sw, audio)
        length = _duration(sw)
        start = max(0.0, snd["at"] - length) if (snd["kind"] in sounds.ENDS_AT_POINT and rhythm == "one") else snd["at"]
        nxt = os.path.join(work, f"mix{k}.wav")
        _mix_add(cur, sw, start, snd.get("gain", 0), nxt, work)
        cur = nxt
        regions.append((start, start + length))
    song_list = [f for f in spec.get("song_fx") or []]
    if song_list:  # beat drop-outs, filter build-ups, tape stops, fades: on the finished mix
        import songfx
        if not vocal_stem:
            import align
            stems_dir = spec.get("stems_dir") or os.path.join(os.path.dirname(spec["take"]), ".stems")
            vocal_stem = align.separate(spec["take"], stems_dir)["vocals"]
        mix, msr = _wav_read(cur)
        voc, _ = _wav_read(_to_sr(vocal_stem, msr, work))
        n = min(len(mix), len(voc))
        voc = np.vstack([voc[:n], np.zeros((len(mix) - n, 2), np.float32)])
        mixed = songfx.apply(mix, voc, msr, song_list)
        nxt = os.path.join(work, "song_fx.wav")
        _wav_write(nxt, mixed, msr)
        cur = nxt
        for f in song_list:
            for r_ in f.get("ranges") or [(f.get("start", 0.0), f.get("end", len(mix) / msr))]:
                regions.append((r_[0], r_[1], "fx"))
    shutil.move(cur, out_wav)
    shutil.rmtree(work, ignore_errors=True)
    return regions


def _fx_defaults(spec, work):
    """Fill in what an effect needs from the song itself: the key for auto-tune, the tempo for
    tempo-synced ones, and where the beats fall for the beat pump (from the take's plan)."""
    base = re.sub(r"\.(wav|mp3)$", "", spec.get("take", ""))
    try:
        plan = json.load(open(base + ".plan.json"))
    except (OSError, ValueError):
        plan = {}
    bpm = float(plan.get("bpm") or 0) or None
    phase = None
    # word spots without an end limit (layers made before spots carried one): a held word is followed
    # until the vocal falls quiet, which in fast rap runs straight into the next words. Stop each spot
    # at the next sung word instead.
    starts = []
    try:
        tpath = spec.get("timing") or base + ".words.json"   # the take's own timing, if the spec has none
        starts = sorted(w["start"] for w in json.load(open(tpath))["words"] if not w.get("adlib"))
    except (KeyError, OSError, ValueError, TypeError):
        pass
    if starts:
        import bisect
        for fx in spec.get("vocal_fx") or []:
            rs = fx.get("ranges")
            if not rs:
                continue
            out = []
            for r in rs:
                r = list(r)
                if len(r) < 3 or not r[2]:
                    k = bisect.bisect_right(starts, r[0] + 0.03)
                    nxt = starts[k] if k < len(starts) else None
                    r = r[:2] + [nxt]
                out.append(r)
            fx["ranges"] = out
    for fx in (spec.get("vocal_fx") or []) + (spec.get("song_fx") or []):
        if fx.get("kind") == "autotune" and not fx.get("key") and plan.get("keyscale"):
            fx["key"] = plan["keyscale"]
        if bpm and not fx.get("bpm"):
            fx["bpm"] = bpm
        if fx.get("kind") == "beat_pump" and fx.get("phase") is None and fx.get("bpm"):
            if phase is None:
                import sounds
                mono = os.path.join(work, "grid.wav")
                _ff("-i", spec["take"], "-ac", "1", "-ar", "24000", "-c:a", "pcm_s16le", mono)
                phase = sounds.beat_phase(mono, float(fx["bpm"]))
            fx["phase"] = phase


def _merge_regions(regions, gap=2 * BLEND_PAD):
    out = []
    for s, e in sorted(regions):
        if out and s - out[-1][1] <= gap:
            out[-1] = (out[-1][0], max(out[-1][1], e))
        else:
            out.append((s, e))
    return out


def compose_cmd(args):
    spec = json.load(open(args.spec))
    try:
        regions = _compose(spec, args.out)
    except Exception as e:  # noqa: BLE001 - report any failure to the app
        emit(event="error", message=f"Couldn't build the mix: {e}")
        return 1
    emit(event="done", wav=args.out, regions=[[round(r[0], 3), round(r[1], 3)] for r in regions])
    return 0


def bake_cmd(args):
    t_start = time.time()
    signal.signal(signal.SIGTERM, _on_term)
    spec = json.load(open(args.spec))
    os.makedirs(args.out, exist_ok=True)
    emit(event="progress", stage="bake", fraction=0.01, overall=0.01, message="Building the mix")
    work = tempfile.mkdtemp(prefix="bake-", dir=args.out)
    cur = os.path.join(work, "mix.wav")
    try:
        regions = _merge_regions([r[:2] for r in _compose(spec, cur) if len(r) < 3 or r[2] != "fx"])
    except Exception as e:  # noqa: BLE001
        emit(event="error", message=f"Couldn't build the mix: {e}")
        return 1
    peak = 0
    if not regions:
        emit(event="progress", stage="bake", fraction=0.9, overall=0.9, message="Only audio effects: nothing to blend")
    for n, (s, e) in enumerate(regions):
        base, span = n / max(1, len(regions)), 1 / max(1, len(regions))
        nxt = os.path.join(work, f"baked{n}.wav")

        def prog(f, m, base=base, span=span, n=n):
            frac = 0.03 + 0.95 * (base + span * f)
            emit(event="progress", stage="bake", fraction=round(frac, 3), overall=round(frac, 3),
                 message=f"{m} (spot {n + 1} of {len(regions)})")
        ok, info, pk = _blend_window(cur, s, e, args.strength, spec.get("plan"), args.style, spec.get("describe", ""),
                                     nxt, limit_gb=args.limit_gb, progress=prog, quality=args.quality)
        peak = max(peak, pk)
        if not ok:
            emit(event="error", message=info)
            return 1
        cur = nxt
    out_wav = os.path.join(args.out, args.name + ".wav")
    shutil.move(cur, out_wav)
    mp3 = os.path.join(args.out, args.name + ".mp3")
    _ff("-i", out_wav, "-b:a", "192k", mp3)
    if spec.get("plan") and os.path.exists(spec["plan"]):
        shutil.copy(spec["plan"], os.path.join(args.out, args.name + ".plan.json"))
    shutil.rmtree(work, ignore_errors=True)
    emit(event="progress", stage="bake", fraction=1, overall=1, message="Done")
    emit(event="done", wav=out_wav, mp3=mp3, seconds=round(time.time() - t_start, 1),
         peak_gb=round(peak / 1024 ** 3, 2), regions=[[round(s, 2), round(e, 2)] for s, e in regions])
    return 0


def _harmonize_window(src, w0, w1, r0, r1, lyrics, plan, style, seed, limit_gb, work, progress):
    """Generate AI backing vocals for region [r0, r1] inside window [w0, w1] of `src` (48 kHz);
    returns (vocals stem for [r0, r1] at 48 kHz, peak bytes) or (None, msg)."""
    import align
    win = os.path.join(work, f"window{int(w0 * 1000)}.wav")
    _ff("-i", src, "-af", f"atrim=start_sample={int(w0 * 48000)}:end_sample={int(w1 * 48000)}", "-c:a", "pcm_s16le", win)
    req = {"synth_model": "acestep-v15-base-Q8_0.gguf", "task_type": "lego", "track": "backing_vocals",
           "caption": ", ".join(x for x in ("backing vocal harmonies, layered backing vocals singing along, same key", style) if x),
           "lyrics": lyrics or "[Instrumental]",
           "repainting_start": round(r0 - w0, 3), "repainting_end": round(r1 - w0, 3),
           "duration": round(w1 - w0, 3), "inference_steps": 50, "guidance_scale": 1.0, "shift": 1.0,
           "seed": seed, "output_format": "wav16"}
    for k in ("bpm", "keyscale", "timesignature"):
        if plan.get(k):
            req[k] = plan[k]
    sub = tempfile.mkdtemp(prefix=f"gen{int(w0 * 1000)}-", dir=work)   # fresh per attempt: no cached stems
    req_path = os.path.join(sub, "request.json")
    json.dump(req, open(req_path, "w"), indent=1)
    g = Guarded(limit_gb)

    def on_line(line):
        m = re.search(r"\[DiT\] Step (\d+)/(\d+)", line)
        if m:
            progress(int(m.group(1)) / int(m.group(2)))

    log = open(os.path.join(sub, "engine.log"), "w")
    rc = g.run(ace_cmd("ace-synth") + ["--models", MODELS, "--src-audio", win, "--request", req_path] + VAE_ARGS,
               on_line, log=log)
    log.close()
    gen = os.path.join(sub, "request0.wav")
    if g.killed_for_memory or rc or not os.path.exists(gen):
        return None, ("Stopped: over the memory limit." if g.killed_for_memory else f"The harmony step failed (exit {rc}).")
    zone = os.path.join(sub, "zone.wav")
    _ff("-i", gen, "-af", f"atrim=start={r0 - w0:.3f}:end={r1 - w0:.3f}", "-c:a", "pcm_s16le", zone)
    stems = align.separate(zone, os.path.join(sub, "stems"))
    v, _ = _wav_read(_to_sr(stems["vocals"], 48000, sub))
    return v, g.peak


def _lyrics_between(timing, a, b):
    if not timing:
        return ""
    seen = []
    for w in timing.get("words", []):
        if w["end"] > a and w["start"] < b and w["line"] not in seen:
            seen.append(w["line"])
    return "\n".join(timing["lines"][l] for l in seen)


def harmonize_cmd(args):
    """AI backing-vocal harmonies for [start, end]: the base model's lego mode generates a
    backing_vocals layer over a window around the range (it returns a re-generated section, not a
    clean stem), Demucs keeps only its vocals, and the result is saved as a stem placed at --start."""
    import align
    t_start = time.time()
    signal.signal(signal.SIGTERM, _on_term)
    work = tempfile.mkdtemp(prefix="harm-", dir=os.path.dirname(args.out) or ".")
    src = _to_sr(args.take, 48000, work)
    if args.words:
        return _harmonize_words(args, src, work, t_start)
    total = _duration(src)
    w0, w1 = max(0.0, args.start - BLEND_PAD), min(total, args.end + BLEND_PAD)
    win = os.path.join(work, "window.wav")
    _ff("-i", src, "-af", f"atrim=start_sample={int(w0 * 48000)}:end_sample={int(w1 * 48000)}", "-c:a", "pcm_s16le", win)
    plan = json.load(open(args.plan)) if args.plan and os.path.exists(args.plan) else {}
    lyrics = open(args.lyrics, encoding="utf-8").read().strip() if args.lyrics and os.path.exists(args.lyrics) else ""
    style = args.style or plan.get("caption", "")
    req = {"synth_model": "acestep-v15-base-Q8_0.gguf", "task_type": "lego", "track": "backing_vocals",
           "caption": ", ".join(x for x in ("backing vocal harmonies, layered backing vocals singing along, same key", style) if x),
           "lyrics": lyrics or "[Instrumental]",
           "repainting_start": round(args.start - w0, 3), "repainting_end": round(args.end - w0, 3),
           "duration": round(w1 - w0, 3), "inference_steps": 50, "guidance_scale": 1.0, "shift": 1.0,
           "seed": args.seed, "output_format": "wav16"}
    for k in ("bpm", "keyscale", "timesignature"):
        if plan.get(k):
            req[k] = plan[k]
    req_path = os.path.join(work, "request.json")
    json.dump(req, open(req_path, "w"), indent=1)
    emit(event="progress", stage="harmony", fraction=0.05, overall=0.05, message="Writing harmonies with the AI")
    g = Guarded(args.limit_gb)

    def on_line(line):
        m = re.search(r"\[DiT\] Step (\d+)/(\d+)", line)
        if m:
            f = 0.1 + 0.6 * int(m.group(1)) / int(m.group(2))
            emit(event="progress", stage="harmony", fraction=round(f, 3), overall=round(f, 3),
                 message=f"Writing harmonies (step {m.group(1)} of {m.group(2)})")

    log = open(os.path.join(work, "engine.log"), "w")
    rc = g.run(ace_cmd("ace-synth") + ["--models", MODELS, "--src-audio", win, "--request", req_path] + VAE_ARGS,
               on_line, log=log)
    gen = os.path.join(work, "request0.wav")
    if g.killed_for_memory or rc or not os.path.exists(gen):
        emit(event="error", message="Stopped: over the memory limit." if g.killed_for_memory else f"The harmony step failed (exit {rc}).")
        return 1
    emit(event="progress", stage="harmony", fraction=0.75, overall=0.75, message="Keeping just the voices")
    zone = os.path.join(work, "zone.wav")
    _ff("-i", gen, "-af", f"atrim=start={args.start - w0:.3f}:end={args.end - w0:.3f}", "-c:a", "pcm_s16le", zone)
    stems = align.separate(zone, os.path.join(work, "stems"))
    v, vsr = _wav_read(_to_sr(stems["vocals"], 48000, work))
    k = min(len(v) // 2, int(0.12 * 48000))
    if k:
        v[:k] *= np.linspace(0, 1, k)[:, None]
        v[-k:] *= np.linspace(1, 0, k)[:, None]
    _wav_write(args.out, v, 48000)
    log.close()
    shutil.rmtree(work, ignore_errors=True)
    emit(event="progress", stage="harmony", fraction=1, overall=1, message="Done")
    emit(event="done", wav=args.out, offset=round(args.start, 3), seconds=round(time.time() - t_start, 1),
         peak_gb=round(g.peak / 1024 ** 3, 2))
    return 0


def master_cmd(args):
    """Export for streaming: loudness-normalize to --lufs (two-pass EBU R128, true peak -1 dB)."""
    ff = find_ffmpeg()
    probe = subprocess.run([ff, "-hide_banner", "-i", args.take, "-af",
                            f"loudnorm=I={args.lufs}:TP=-1.0:LRA=11:print_format=json", "-f", "null", "-"],
                           capture_output=True, text=True).stderr
    m = re.search(r"\{[^{}]*\"input_i\"[^{}]*\}", probe, re.S)
    if not m:
        print(json.dumps({"event": "error", "message": "Couldn't measure the loudness."}))
        return 1
    meas = json.loads(m.group(0))
    af = (f"loudnorm=I={args.lufs}:TP=-1.0:LRA=11:measured_I={meas['input_i']}:measured_TP={meas['input_tp']}:"
          f"measured_LRA={meas['input_lra']}:measured_thresh={meas['input_thresh']}:offset={meas['target_offset']}:linear=true")
    codec = ["-c:a", "libmp3lame", "-b:a", "320k"] if args.out.endswith(".mp3") else ["-c:a", "pcm_s16le"]
    _ff("-i", args.take, "-af", af + ",aresample=48000", *codec, args.out)
    check = subprocess.run([ff, "-hide_banner", "-i", args.out, "-af", "ebur128=peak=true", "-f", "null", "-"],
                           capture_output=True, text=True).stderr
    li = re.findall(r"I:\s+(-?[\d.]+) LUFS", check)
    print(json.dumps({"event": "done", "wav": args.out, "lufs_before": float(meas["input_i"]),
                      "lufs_after": float(li[-1]) if li else None}))
    return 0


def bassnote_cmd(args):
    import sounds
    src = _to_sr(args.take, 48000, tempfile.mkdtemp())
    r = sounds.bass_note(src, args.at, args.window)
    print(json.dumps(r or {"error": "no clear bass note there"}))
    return 0 if r else 1


def _harmonize_words(args, src, work, t_start):
    """AI backing vocals on single words (e.g. every "shit"): the model only sings backing vocals
    when it has ~10 s of context, so it sings over a >=10 s stretch around each group of nearby
    words, and only a short slice on each word (plus a little tail) is kept. One full-length stem."""
    words = sorted(tuple(w) for w in json.loads(args.words))  # (start, end[, next word start])
    plan = json.load(open(args.plan)) if args.plan and os.path.exists(args.plan) else {}
    timing = json.load(open(args.timing)) if args.timing and os.path.exists(args.timing) else None
    total = _duration(src)
    groups = []
    for w_ in words:
        s_, e_ = w_[0], w_[1]
        if groups and s_ - groups[-1][0][0] <= 8.0:
            groups[-1].append((s_, e_))
        else:
            groups.append([(s_, e_)])
    out = np.zeros((int(round(total * 48000)), 2), np.float32)
    # word timing marks where a word starts; held words keep sounding: extend each to its sung end
    lead = (timing or {}).get("stems", {}).get("vocals")
    if lead and os.path.exists(lead):
        import vocalfx
        lv, lsr = _wav_read(lead)
        ext = []
        for k, w_ in enumerate(words):
            s_, e_ = w_[0], w_[1]
            nxt = words[k + 1][0] if k + 1 < len(words) else None
            if len(w_) > 2 and w_[2]:
                nxt = min(nxt, w_[2]) if nxt else w_[2]
            ext.append((s_, vocalfx.sung_end(lv, lsr, s_, e_, limit=nxt)))
        words = ext
        groups = []
        for s_, e_ in words:
            if groups and s_ - groups[-1][0][0] <= 8.0:
                groups[-1].append((s_, e_))
            else:
                groups.append([(s_, e_)])
    peak = 0
    for gi, grp in enumerate(groups):
        first, last = grp[0][0], grp[-1][1]
        mid = (first + last) / 2
        r0 = max(0.0, min(first - 1.5, mid - 5.0))
        r1 = min(total, max(last + 1.5, r0 + 10.0))
        r0 = max(0.0, min(r0, r1 - 10.0))
        w0, w1 = max(0.0, r0 - BLEND_PAD), min(total, r1 + BLEND_PAD)

        def prog(f, gi=gi):
            frac = 0.05 + 0.9 * (gi + f) / len(groups)
            emit(event="progress", stage="harmony", fraction=round(frac, 3), overall=round(frac, 3),
                 message=f"Writing backing vocals ({gi + 1} of {len(groups)})")
        prog(0.0)

        def word_level(v):
            lv = []
            for s_, e_ in grp:
                seg = v[max(0, int((s_ - r0) * 48000)):int((e_ + 0.2 - r0) * 48000)]
                lv.append(20 * np.log10(np.sqrt(np.mean(seg ** 2)) + 1e-12) if len(seg) else -240)
            return min(lv)

        # the model sometimes decides not to sing in a spot: try other seeds (max 2 more)
        v = None
        for attempt in range(3):
            got, pk = _harmonize_window(src, w0, w1, r0, r1, _lyrics_between(timing, r0, r1), plan, args.style,
                                        args.seed + 101 * attempt, args.limit_gb, work, prog)
            if got is None:
                emit(event="error", message=pk)
                return 1
            peak = max(peak, pk)
            if v is None or word_level(got) > word_level(v):
                v = got
            if word_level(v) > -40:
                break
            emit(event="progress", stage="harmony", fraction=round(0.05 + 0.9 * gi / len(groups), 3),
                 overall=round(0.05 + 0.9 * gi / len(groups), 3), message=f"Trying again for a fuller take ({gi + 1} of {len(groups)})")
        for s_, e_ in grp:  # keep just the word: start a hair early, let it ring a little
            a = max(0, int((s_ - 0.03 - r0) * 48000))
            b = min(len(v), int((e_ + 0.28 - r0) * 48000))
            if b - a < 480:
                continue
            seg = v[a:b].copy()
            fi, fo = min(len(seg) // 3, 960), min(len(seg) // 2, 3840)
            seg[:fi] *= np.linspace(0, 1, fi)[:, None]
            seg[-fo:] *= np.linspace(1, 0, fo)[:, None]
            o = int(round((r0 * 48000))) + a
            out[o:o + len(seg)] += seg[: len(out) - o]
    _wav_write(args.out, out, 48000)
    shutil.rmtree(work, ignore_errors=True)
    emit(event="progress", stage="harmony", fraction=1, overall=1, message="Done")
    emit(event="done", wav=args.out, offset=0.0, seconds=round(time.time() - t_start, 1),
         peak_gb=round(peak / 1024 ** 3, 2), groups=len(groups))
    return 0


def check(_args):
    need = ([AIL_LLM] if AIL_LLM else [os.path.join(BIN, "ace-lm"), os.path.join(BIN, "ace-synth")]) + \
           [os.path.join(MODELS, m[k]) for m in MODES.values() for k in ("lm", "synth")] + \
           [os.path.join(MODELS, "Qwen3-Embedding-0.6B-Q8_0.gguf"), os.path.join(MODELS, "vae-BF16.gguf")]
    missing = [p for p in sorted(set(need)) if not os.path.exists(p)]
    print(json.dumps({"ok": not missing, "missing": missing, "llm": os.path.isdir(LLM_DIR),
                      "ffmpeg": find_ffmpeg()}))
    return 0 if not missing else 1


def main():
    # Word editor tools live in their own modules; pass their arguments straight through.
    if len(sys.argv) > 1 and sys.argv[1] == "chat":   # JSON on stdin -> proposed actions on stdout
        import chat
        return chat.main() or 0
    if len(sys.argv) > 1 and sys.argv[1] in ("words", "wordedit", "release", "tiktok", "voice"):
        mod = __import__({"words": "align", "wordedit": "wordedit", "release": "release", "tiktok": "tiktok",
                          "voice": "voice"}[sys.argv[1]])
        sys.argv = [sys.argv[0]] + sys.argv[2:]
        return mod.main() or 0
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("render")
    r.add_argument("song")
    r.add_argument("--mode", choices=MODES, default="draft")
    r.add_argument("--out", required=True)
    r.add_argument("--style", default="")
    r.add_argument("--seed", type=int, default=-1)
    r.add_argument("--limit-gb", type=float, default=7.0)
    s = sub.add_parser("suggest")
    s.add_argument("lyrics")
    s.add_argument("--fast", action="store_true", help="pattern detector only, no AI model")
    s.add_argument("--limit-gb", type=float, default=7.0)
    sub.add_parser("check")
    so = sub.add_parser("sound", help="synthesize a tunable effect")
    so.add_argument("--kind", default="bassdrop",
                    choices=["kick", "snare", "clap", "hihat", "openhat", "crash", "808", "bassdrop", "impact", "riser"])
    for name in ("pitch", "length", "drop", "punch", "drive"):
        so.add_argument(f"--{name}", type=float)
    so.add_argument("--rhythm", default="one",
                    choices=["one", "every-beat", "half", "whole", "8ths", "16ths", "triplets", "backbeat", "offbeat", "trap-rolls"])
    so.add_argument("--bpm", type=float, default=90.0)
    so.add_argument("--bars", type=int, default=4)
    so.add_argument("--swing", type=float, default=0.0, help="0..0.5")
    so.add_argument("--humanize", type=float, default=0.3, help="0..1")
    so.add_argument("--phase-beats", type=float, default=0.0, help="how far into the bar the pattern starts (beats)")
    so.add_argument("--out", required=True)
    bg = sub.add_parser("beatgrid", help="find the beat grid of a take (and snap a time to it)")
    bg.add_argument("take")
    bg.add_argument("--bpm", type=float, required=True)
    bg.add_argument("--at", type=float)
    bg.add_argument("--division", type=int, default=4, help="grid steps per beat for --at")
    la = sub.add_parser("layer", help="mix a sound into a take (instant, no AI)")
    la.add_argument("take")
    la.add_argument("--sound", required=True)
    la.add_argument("--at", type=float, required=True)
    la.add_argument("--gain", type=float, default=0.0, help="dB")
    la.add_argument("--ends-at-point", action="store_true", help="sound ends at --at (risers)")
    la.add_argument("--out", required=True)
    la.add_argument("--preview", help="also write a short clip around the sound here")
    bl = sub.add_parser("blend", help="AI-blend a layered take around the sound")
    bl.add_argument("layered")
    bl.add_argument("--start", type=float, required=True, help="sound start (s)")
    bl.add_argument("--end", type=float, required=True, help="sound end (s)")
    bl.add_argument("--strength", choices=BLEND, default="medium")
    bl.add_argument("--quality", choices=["fast", "best"], default="best")
    bl.add_argument("--plan", help="the take's .plan.json (tempo/key/caption)")
    bl.add_argument("--style", default="")
    bl.add_argument("--describe", default="", help="what was added, e.g. 'heavy 808 bass drop'")
    bl.add_argument("--name", required=True, help="output file name (no extension)")
    bl.add_argument("--out", required=True)
    bl.add_argument("--seed", type=int, default=5)
    bl.add_argument("--limit-gb", type=float, default=7.0)
    co = sub.add_parser("compose", help="render a take + its layers (no AI)")
    co.add_argument("spec")
    co.add_argument("--out", required=True)
    bk = sub.add_parser("bake", help="compose, then AI-blend every changed spot into a new take")
    bk.add_argument("spec")
    bk.add_argument("--strength", choices=BLEND, default="medium")
    bk.add_argument("--quality", choices=BLEND_QUALITY, default="best", help="best = SFT (default), fast = turbo")
    bk.add_argument("--style", default="")
    bk.add_argument("--name", required=True)
    bk.add_argument("--out", required=True)
    bk.add_argument("--limit-gb", type=float, default=7.0)
    ms = sub.add_parser("master", help="export for streaming: loudness-normalized (-14 LUFS default)")
    ms.add_argument("take")
    ms.add_argument("--out", required=True, help=".mp3 (320k) or .wav")
    ms.add_argument("--lufs", type=float, default=-14.0)
    bn = sub.add_parser("bassnote", help="which bass note is sounding at a moment")
    bn.add_argument("take")
    bn.add_argument("--at", type=float, required=True)
    bn.add_argument("--window", type=float, default=0.6)
    hz = sub.add_parser("harmonize", help="AI backing-vocal harmonies for a range (base model)")
    hz.add_argument("take")
    hz.add_argument("--start", type=float, default=0.0)
    hz.add_argument("--end", type=float, default=0.0)
    hz.add_argument("--words", help='JSON [[start, end], ...]: backing vocals on just these words')
    hz.add_argument("--timing", help="the take's .words.json (lyrics for each stretch)")
    hz.add_argument("--lyrics", help="text file with the lyric lines sung in the range")
    hz.add_argument("--plan")
    hz.add_argument("--style", default="")
    hz.add_argument("--seed", type=int, default=11)
    hz.add_argument("--out", required=True)
    hz.add_argument("--limit-gb", type=float, default=7.0)
    a = ap.parse_args()
    if a.cmd == "render" and a.seed < 0:
        a.seed = int(time.time()) % 100000
    return {"render": render, "suggest": suggest, "check": check, "sound": sound_cmd,
            "layer": layer_cmd, "blend": blend_cmd, "beatgrid": beatgrid_cmd,
            "compose": compose_cmd, "bake": bake_cmd, "harmonize": harmonize_cmd,
            "bassnote": bassnote_cmd, "master": master_cmd}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
