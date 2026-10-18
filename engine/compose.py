"""Layers: a take plus a stack of rough, switchable changes. `compose` renders them in seconds
without AI; `bake` composes and then AI-blends every changed spot."""
import json, os, re, shutil, signal, sys, tempfile, time

import numpy as np

from blend import BLEND_PAD, _blend_window
from common import _duration, _ff, _mix_add, _on_term, _to_sr, _wav_read, _wav_write, emit


# ---------------------------------------------------------------------------------------------
# Layers: a take plus a stack of rough, switchable changes (word edits + sound layers), like
# layers in Photoshop. `compose` renders them in seconds without AI; `bake` composes and then
# AI-blends every changed spot (nearby spots share one blend window).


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
