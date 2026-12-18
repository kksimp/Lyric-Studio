"""Sound layers and AI blends: synthesize a sound, find the beat grid, mix it in, and re-render a
short window around it with the AI (`sound`, `beatgrid`, `layer`, `blend`)."""
import json, os, shutil, signal, tempfile, time

from common import BIN, Guarded, MODELS, MODES, _duration, _ff, _mix_add, _on_term, _to_sr, emit, run_lighter


# ---------------------------------------------------------------------------------------------
# Sound layers: the app adds a tunable effect (bass drop, impact, riser), then the AI can blend
# it into the mix by re-rendering only a short window around it (cover-nofsq: stays close to the
# source; cover_noise_strength sets how much the AI may change).

BLEND = {"light": 0.7, "medium": 0.4, "strong": 0.0}   # cover_noise_strength (1.0 = no change)
BLEND_PAD = 6.0        # seconds of context on each side of the sound
CROSSFADE = 0.75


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
    import safety
    style, describe = safety.clean_caption(style or ""), safety.clean_caption(describe or "")
    req = {"synth_model": q["synth"], "task_type": "cover-nofsq",
           "caption": ", ".join(x for x in (style or plan.get("caption", ""), describe) if x)
                      or "same song, same style and mix",  # ace-synth refuses an empty caption
           "lyrics": "", "duration": round(w1 - w0, 3),
           "audio_cover_strength": 1.0, "cover_noise_strength": BLEND[strength],
           "inference_steps": q["steps"], "guidance_scale": q["guidance"], "shift": q["shift"],
           "seed": seed, "output_format": "wav16"}
    for k in ("bpm", "keyscale", "timesignature", "vocal_language"):   # keep the plan's language too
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

    rc = run_lighter(g, lambda vae: [os.path.join(BIN, "ace-synth"), "--models", MODELS, "--src-audio", win,
                                     "--ref-audio", win, "--request", req_path] + vae, on_line, log=log,
                     on_retry=lambda: progress(0.3, "Out of memory: blending again in smaller pieces"))
    blended = os.path.join(work, "request0.wav")
    if g.killed_for_memory:
        return False, "The AI blend ran out of memory, even in smaller pieces. Close other apps and try again.", g.peak
    if rc or not os.path.exists(blended):
        return False, f"The AI blend stopped before it finished (exit {rc}). Its log: {log.name}", g.peak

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
