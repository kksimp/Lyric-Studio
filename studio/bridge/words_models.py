#!/usr/bin/env python3
"""The model and FFT steps of word timing that still run in the Python engine, for
`studio words` (studio/src/words/). Each reuses the engine's own function, so the
results are the same as before the port:

  words_models.py ENGINE whisper WAV [--offset S] [--temperature T]
      align._whisper_words: [[tok, start, end, raw], ...]          (mlx-whisper; lane 20 moves it)
  words_models.py ENGINE transcribe AUDIO
      lyric_score's Whisper pass: {"text": ...}                      (mlx-whisper; lane 20)
  words_models.py ENGINE fa-serve VOCALS
      fa.align_window, one window per stdin line {"ws", "we", "words": [...]};
      answers {"placed": [[k, start, end, ctc|null], ...]} per line   (wav2vec2 CTC; lane 20)
  words_models.py ENGINE onsets WAV
      align.vocal_onsets: [t, ...]                                  (needs std.audio.fft, lane 13)
  words_models.py ENGINE notes WAV TIMING.json
      align.word_notes: [note|null per word]                       (needs std.audio.pitch, lane 13)
  words_models.py ENGINE held TIMING.json
      align.extend_held in place; {"changed": n}                   (needs vocalfx.sung_end, lane 17)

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
    elif cmd == "fa-serve":
        import fa
        import torchaudio
        bundle = torchaudio.pipelines.WAV2VEC2_ASR_BASE_960H
        model = bundle.get_model().eval()
        lab = {c: i for i, c in enumerate(bundle.get_labels())}
        audio, sr = fa.load_vocals(args[0])
        print(json.dumps({"ready": True, "total": len(audio) / sr}), flush=True)
        for line in sys.stdin:
            if not line.strip():
                continue
            req = json.loads(line)
            words = [{"word": w} for w in req["words"]]
            try:
                got = fa.align_window(model, lab, audio, sr, req["ws"], req["we"], list(range(len(words))), words)
            except Exception:  # noqa: BLE001 - keep the rough timing for this window
                got = {}
            print(json.dumps({"placed": [[k, s, e, c] for k, (s, e, c) in sorted(got.items())]}), flush=True)
    elif cmd == "onsets":
        import align
        x, sr = align.load_mono(args[0])
        print(json.dumps([float(t) for t in align.vocal_onsets(x, sr)]))
    elif cmd == "notes":
        import align
        x, sr = align.load_mono(args[0])
        t = json.load(open(args[1]))
        align.word_notes(x, sr, t["words"])
        print(json.dumps([w.get("note") for w in t["words"]]))
    elif cmd == "held":
        import align
        print(json.dumps({"changed": align.extend_held(args[0])}))
    else:
        print(f"unknown command {cmd}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
