"""Small engine tools: `master` (streaming loudness), `bassnote`, `check`."""
import json, os, re, subprocess, tempfile

from common import BIN, LLM_DIR, ace_cmd, MODELS, MODES, _ff, _to_sr, find_ffmpeg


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


def check(_args):
    need = sorted({ace_cmd("ace-lm")[0], ace_cmd("ace-synth")[0]}) + \
           [os.path.join(MODELS, m[k]) for m in MODES.values() for k in ("lm", "synth")] + \
           [os.path.join(MODELS, "Qwen3-Embedding-0.6B-Q8_0.gguf"), os.path.join(MODELS, "vae-BF16.gguf")]
    missing = [p for p in sorted(set(need)) if not os.path.exists(p)]
    print(json.dumps({"ok": not missing, "missing": missing, "llm": os.path.isdir(LLM_DIR),
                      "ffmpeg": find_ffmpeg()}))
    return 0 if not missing else 1
