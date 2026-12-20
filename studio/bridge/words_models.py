#!/usr/bin/env python3
"""The model steps of word timing that still run in the Python engine, for
`studio words` (studio/src/words/). Each reuses the engine's own function, so the
results are the same as before the port (Whisper runs on ail-llm now, src/words/whisper.ail):

  words_models.py ENGINE fa-serve VOCALS
      fa.align_window, one window per stdin line {"ws", "we", "words": [...]};
      answers {"placed": [[k, start, end, ctc|null], ...]} per line   (wav2vec2 CTC; lane 20)

ENGINE is the engine folder (engine.py, align.py, fa.py, vocalfx.py ...).
"""
import json, sys


def main():
    engine, cmd, args = sys.argv[1], sys.argv[2], sys.argv[3:]
    sys.path.insert(0, engine)
    if cmd == "fa-serve":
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
    else:
        print(f"unknown command {cmd}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
