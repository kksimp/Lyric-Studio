"""Whisper through ail-llm (opt-in: env AIL_LLM = path to the ail-llm binary).

transcribe(path, words) runs `$AIL_LLM whisper MODEL_DIR path --json` on the same MLX model
mlx-whisper loads (its Hugging Face cache directory) with mlx-whisper's defaults as the engine
calls it (language en, condition_on_previous_text False; no_speech_threshold and
hallucination_silence_threshold as the caller passes them), and returns
mlx_whisper.transcribe's shape: {"text", "segments": [{"start", "end", "text", "words":
[{"word", "start", "end", "probability"}]}]}.
"""
import importlib.util, json, os, subprocess

MODEL = "mlx-community/whisper-large-v3-turbo"


def enabled():
    return bool(os.environ.get("AIL_LLM"))


def _model_dir():
    from huggingface_hub import snapshot_download
    try:
        return snapshot_download(MODEL, local_files_only=True)
    except Exception:
        return snapshot_download(MODEL)


def _vocab():
    # The byte-pair vocabulary ships in the mlx_whisper package (found without importing MLX).
    spec = importlib.util.find_spec("mlx_whisper")
    return os.path.join(os.path.dirname(spec.origin), "assets", "multilingual.tiktoken")


def transcribe(path, words=False, no_speech_threshold=0.6, hallucination_silence_threshold=None):
    """The same options as mlx_whisper.transcribe's (None: off)."""
    cmd = [os.environ["AIL_LLM"], "whisper", _model_dir(), path, "--json", "--vocab", _vocab(),
           "--language", "en", "--no-condition"]
    if no_speech_threshold is not None:
        cmd += ["--no-speech-threshold", str(no_speech_threshold)]
    if hallucination_silence_threshold is not None:
        cmd += ["--hallucination-silence", str(hallucination_silence_threshold)]
    if words:
        cmd.append("--words")
    p = subprocess.run(cmd, capture_output=True, text=True)
    if p.returncode != 0:
        raise RuntimeError(f"ail-llm whisper failed: {p.stderr.strip()[-500:]}")
    r = json.loads(p.stdout)
    return {"text": r["text"], "segments": [
        {"start": s["start"], "end": s["end"], "text": s["text"],
         "words": [{"word": w[0], "start": w[1], "end": w[2], "probability": w[3]} for w in s.get("words", [])]}
        for s in r["segments"]]}
