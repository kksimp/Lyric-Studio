#!/usr/bin/env python3
"""The model steps of word timing that still run in the Python engine, for
`studio words` (studio/src/words/). Each reuses the engine's own function, so the
results are the same as before the port:

  words_models.py ENGINE whisper WAV [--offset S] [--temperature T]
      align._whisper_words: [[tok, start, end, raw], ...]          (mlx-whisper; lane 20 moves it)
  words_models.py ENGINE transcribe AUDIO
      lyric_score's Whisper pass: {"text": ...}                      (mlx-whisper; lane 20)

ENGINE is the engine folder (engine.py, align.py, fa.py, vocalfx.py ...).
"""
import json, sys


def main():
    engine, cmd, args = sys.argv[1], sys.argv[2], sys.argv[3:]
    sys.path.insert(0, engine)
    if cmd == "whisper":
        import align
        opts = {}
        offset = 0.0
        if "--offset" in args:
            offset = float(args[args.index("--offset") + 1])
        if "--temperature" in args:
            opts["temperature"] = float(args[args.index("--temperature") + 1])
        print(json.dumps([list(w) for w in align._whisper_words(args[0], offset, **opts)]))
    elif cmd == "transcribe":
        import mlx_whisper
        out = mlx_whisper.transcribe(args[0], path_or_hf_repo="mlx-community/whisper-large-v3-turbo", language="en",
                                     condition_on_previous_text=False)
        print(json.dumps({"text": out["text"]}))
    else:
        print(f"unknown command {cmd}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
