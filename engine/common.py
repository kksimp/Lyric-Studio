"""Shared engine plumbing: paths and model choices, JSON events, the memory-guarded child
process runner, ffmpeg and plain WAV helpers. Every feature module builds on these."""
import json, os, re, shutil, signal, subprocess, sys, tempfile, threading, time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import guard        # noqa: E402  (footprint(), swap_used_mb())

MODELS = os.path.join(HERE, "models", "gguf")
LLM_DIR = os.path.join(HERE, "models", "llm", "Qwen3.5-4B-MLX-4bit")
BIN = os.path.join(HERE, "acestep.cpp", "build")
AIL_LLM = os.environ.get("AIL_LLM", "")   # set: the music model and planner run in ail-llm (same flags, files, progress lines)


def ace_cmd(tool, bin_dir=None):
    """The command that starts acestep.cpp's `tool` (ace-lm, ace-synth) from bin_dir (default BIN),
    or `$AIL_LLM tool` when AIL_LLM is set."""
    return [AIL_LLM, tool] if AIL_LLM else [os.path.join(bin_dir or BIN, tool)]

VAE_ARGS = ["--vae-chunk", "256", "--vae-overlap", "32"]  # default tiles hit Metal OOM on 8 GB
# After a memory-guard kill, jobs retry once with half-size decode tiles (less memory, a little slower).
LIGHT_VAE_ARGS = ["--vae-chunk", "128", "--vae-overlap", "16"]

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


def log_tail(path, n=8):
    """The last few lines of a log worth showing a person (no per-step progress spam)."""
    try:
        with open(path, errors="replace") as f:
            lines = f.read().splitlines()
    except (OSError, TypeError):
        return []
    keep = [l.strip() for l in lines if l.strip() and not re.search(r"\[(DiT|LM-Phase\d)\] Step|footprint=", l)]
    return [l[:300] for l in keep[-n:]]


def fail(message, log=None, kind="crash", **extra):
    """Report a failure the app shows as-is: one plain sentence, plus the log's last lines and where
    the log is. kind: memory (the guard stopped it), crash, missing (setup incomplete), input (bad file)."""
    path = getattr(log, "name", log)
    if hasattr(log, "flush"):
        log.flush()
    emit(event="error", message=message, kind=kind, log=path, detail=log_tail(path), **extra)
    return 1


def run_lighter(g, make_cmd, on_line, log=None, env=None, on_retry=None):
    """g.run(make_cmd(VAE_ARGS)); after a memory-guard kill, once more with half-size decode tiles.
    on_retry() is called before the second try (to tell the app)."""
    rc = g.run(make_cmd(VAE_ARGS), on_line, env=env, log=log)
    if g.killed_for_memory:
        if on_retry:
            on_retry()
        rc = g.run(make_cmd(LIGHT_VAE_ARGS), on_line, env=env, log=log)
    return rc


_ONES = "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen".split()
_TENS = "_ _ twenty thirty forty fifty sixty seventy eighty ninety".split()


def spell_number(s):
    """'21' -> 'twenty one', '808' -> 'eight oh eight' (digit strings read out), '2' -> 'two'. For forced alignment."""
    if not s.isdigit() or len(s) > 4:
        return " ".join(_ONES[int(c)] for c in s if c.isdigit())   # long strings: digit by digit
    if (len(s) == 3 and s[1] == "0" and s[2] != "0") or (len(s) > 1 and s[0] == "0"):
        return " ".join("oh" if c == "0" else _ONES[int(c)] for c in s)   # 808, 007: read out
    n = int(s)
    if n < 20:
        return _ONES[n]
    if n < 100:
        return _TENS[n // 10] + (" " + _ONES[n % 10] if n % 10 else "")
    if n < 1000:
        return _ONES[n // 100] + " hundred" + (" " + spell_number(str(n % 100)) if n % 100 else "")
    return _ONES[n // 1000] + " thousand" + (" " + spell_number(str(n % 1000)) if n % 1000 else "")


ANS_MARK = "<<<ANS>>>"   # the child prints this before the answer: Guarded merges stderr, so warnings can precede it


def ask_llm(prompt, limit_gb=7.0, max_tokens=900, sampler=False, system=None, prefill=None):
    """One answer from the local Qwen3.5 4B (~25 s, ~3 GB), in a memory-guarded child process.
    sampler=True samples (temp 0.7, top_p 0.8, top_k 20, presence penalty 1.2) for varied options; default is greedy.
    system: an optional system prompt (the 4B model soft-refuses swear words without one; polish sets it).
    prefill: text the answer starts with, e.g. "[" for a JSON list: the model then continues the list instead of
    writing a refusal paragraph (tested: rhymes for "shit" went from a refusal to a list).
    Returns the text, or None when the model isn't installed or the run failed."""
    if not os.path.isdir(LLM_DIR):
        return None
    extra = ""
    if sampler:
        extra = ",sampler=make_sampler(temp=0.7,top_p=0.8,top_k=20),logits_processors=make_logits_processors(presence_penalty=1.2)"
    code = (
        "import sys\n"
        "from mlx_lm import load, generate\n"
        "from mlx_lm.sample_utils import make_sampler, make_logits_processors\n"
        f"m,t=load({LLM_DIR!r})\n"
        f"msgs=([{{'role':'system','content':{system!r}}}] if {system!r} else [])+[{{'role':'user','content':sys.stdin.read()}}]\n"
        "p=t.apply_chat_template(msgs,add_generation_prompt=True,tokenize=False,enable_thinking=False)\n"
        f"p=p+{(prefill or '')!r}\n"
        f"print({ANS_MARK!r})\n"
        f"print({(prefill or '')!r}+generate(m,t,p,max_tokens={int(max_tokens)}{extra}))\n")
    py = os.path.join(HERE, ".venv-llm", "bin", "python")
    g = Guarded(limit_gb)
    out_lines = []
    with tempfile.NamedTemporaryFile("w", delete=False) as f:
        f.write(prompt)
    # stdin via shell redirect keeps Guarded's single pipe for output
    rc = g.run(["/bin/sh", "-c", f'"{py}" -c "$0" < "{f.name}"', code], out_lines.append)
    os.unlink(f.name)
    if rc:
        return None
    text = "\n".join(out_lines)
    return text.split(ANS_MARK, 1)[1].strip("\n") if ANS_MARK in text else text   # only what follows the marker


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
        self.killed_for_memory = False   # per run: a retry starts clean (peak keeps the max)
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
