"""`engine.py render`: a .lyric file -> a full song (planner LM, then the music model)."""
import json, os, re, shutil, signal, subprocess, sys, tempfile, threading, time

from common import (BIN, DECODE_SEC_PER_TILE, LIGHT_VAE_ARGS, Guarded, HERE, MODELS, MODES, VAE_ARGS, WEIGHTS, _on_term,
                    emit, fail, find_ffmpeg)


def planner_attempts(mode_name):
    """Planner models to try, best first: after a memory-guard kill the next, lighter one runs."""
    lms = [MODES[mode_name]["lm"]]
    if MODES["draft"]["lm"] not in lms:
        lms.append(MODES["draft"]["lm"])
    return lms


def music_attempts(mode_name):
    """(settings, what changed) for the music step, best first. A memory-guard kill moves to the next:
    half-size decode tiles first (same sound, a little slower), then the Draft music model."""
    mode = MODES[mode_name]
    out = [(dict(synth=mode["synth"], steps=mode["steps"], guidance=mode["guidance"], shift=mode["shift"], vae=VAE_ARGS), ""),
           (dict(synth=mode["synth"], steps=mode["steps"], guidance=mode["guidance"], shift=mode["shift"], vae=LIGHT_VAE_ARGS),
            "smaller audio-decode pieces (same sound, a little slower)")]
    d = MODES["draft"]
    if d["synth"] != mode["synth"]:
        out.append((dict(synth=d["synth"], steps=d["steps"], guidance=d["guidance"], shift=d["shift"], vae=LIGHT_VAE_ARGS),
                    "the quicker Draft music model (less detailed)"))
    return out


def render(args):
    mode = MODES[args.mode]
    w = WEIGHTS[args.mode]
    missing = [b for b in ("ace-lm", "ace-synth") if not os.path.exists(os.path.join(BIN, b))]
    if missing:
        return fail("The music engine isn't built yet (missing " + ", ".join(missing) + "). Run engine/setup.sh.",
                    kind="missing")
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
        return fail("Couldn't read the lyric file: " + (r.stderr.strip() or r.stdout.strip())[-300:], kind="input")
    req = json.load(open(req_path))
    if args.style:
        import lyric2req
        # the double-time sentences: lyrics follow the tags lyric2req wrote (caption and tags must agree), bass the switch
        song_meta, _ = lyric2req.parse_header(open(args.song, encoding="utf-8").read().splitlines())
        req["caption"] = lyric2req.with_note(lyric2req.tidy_caption(args.style), lyric2req.caption_notes(song_meta, req["lyrics"]))
    # no artist names ever reach the model ("like <artist>" is dropped, the rest of the style stays)
    import safety
    try:
        req["caption"], removed_names = safety.clean(req["caption"])
    except Exception:  # noqa: BLE001 - the check must never stop a render
        removed_names = []
    if removed_names:
        if not req["caption"].strip():
            return fail("The style was only an artist's name (" + ", ".join(removed_names) + "). Describe the sound "
                        "in words instead, like “dark melodic trap, heavy 808s”.", kind="input")
        emit(event="progress", stage="plan", fraction=0, overall=0,
             message="Left out of the style (artist names aren't used): " + ", ".join(removed_names))
    style = req["caption"]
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

    plan_path = os.path.join(work, "request0.json")
    retried = []   # what was made lighter after a memory-guard kill (told to the app with "done")
    lms = planner_attempts(args.mode)
    for k, lm in enumerate(lms):
        if k:
            note = "a smaller planner (the melody may be a bit simpler)"
            retried.append(note)
            emit(event="retry", stage="plan", message=f"The planner ran out of memory, so I'm trying again with {note}.")
            req["lm_model"] = lm
            json.dump(req, open(req_path, "w"), indent=1)
            progress("plan", 0, "Planning the song again (lighter)")
        rc = g.run([os.path.join(BIN, "ace-lm"), "--models", MODELS, "--request", req_path,
                    "--device", "MTL0", "--max-seq", "4096"], on_lm, env=env, log=log)
        if not g.killed_for_memory:
            break
    if g.killed_for_memory:
        return fail("The planner ran out of memory, even with the smaller planner. Close other apps and try again.",
                    log, kind="memory", retried=retried)
    if rc or not os.path.exists(plan_path) or not json.load(open(plan_path)).get("audio_codes"):
        return fail(f"The planner stopped without writing a song plan (exit {rc}).", log,
                    kind="missing" if rc == 127 else "crash")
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
    wav_tmp = None
    for k, (s, note) in enumerate(music_attempts(args.mode)):
        if k:
            retried.append(note)
            emit(event="retry", stage="music", message=f"The music step ran out of memory, so I'm trying again with {note}.")
            plan.update(synth_model=s["synth"], inference_steps=s["steps"], guidance_scale=s["guidance"], shift=s["shift"])
            json.dump(plan, open(plan_path, "w"), indent=1)
            st["decode_start"] = None
            progress("music", 0, "Making the music again (lighter)")
        rc = g.run([os.path.join(BIN, "ace-synth"), "--models", MODELS, "--request", plan_path] + s["vae"],
                   on_synth, log=log)
        wav_tmp = os.path.join(work, "request00.wav")
        if not os.path.exists(wav_tmp):
            cand = [f for f in os.listdir(work) if f.endswith(".wav")]
            wav_tmp = os.path.join(work, cand[0]) if cand else None
        if not g.killed_for_memory:
            break
    ticker_stop.set()
    if g.killed_for_memory:
        return fail("The music step ran out of memory, even with lighter settings. Close other apps and try again.",
                    log, kind="memory", retried=retried)
    if rc or not wav_tmp:
        return fail(f"The music step stopped before the song was finished (exit {rc}).", log, kind="crash")

    # 4. export
    progress("export", 0, "Saving")
    stamp = time.strftime("%Y-%m-%d %H.%M.%S")
    name = f"{args.mode.capitalize()} {stamp}"
    wav = os.path.join(args.out, name + ".wav")
    shutil.move(wav_tmp, wav)
    plan["style"] = style   # the words you typed (the planner may rewrite "caption"); the taste index reads it
    json.dump(plan, open(os.path.join(args.out, name + ".plan.json"), "w"), indent=1)
    os.remove(plan_path)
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
         peak_gb=round(g.peak / 1024 ** 3, 2), mode=args.mode, retried=retried,
         removed_names=removed_names)
    return 0
