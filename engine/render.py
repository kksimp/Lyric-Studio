"""`engine.py render`: a .lyric file -> a full song (planner LM, then the music model)."""
import json, os, re, shutil, signal, subprocess, sys, tempfile, threading, time

from common import BIN, DECODE_SEC_PER_TILE, Guarded, HERE, MODELS, MODES, VAE_ARGS, WEIGHTS, _on_term, emit, find_ffmpeg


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

    rc = g.run([os.path.join(BIN, "ace-lm"), "--models", MODELS, "--request", req_path,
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
    rc = g.run([os.path.join(BIN, "ace-synth"), "--models", MODELS, "--request", plan_path] + VAE_ARGS,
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
