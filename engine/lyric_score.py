"""Score how well a generated song follows its lyrics, using Whisper (mlx-whisper, GPU).

Transcribes the audio, then compares it with the lyric text (section tags and
parenthetical ad-libs removed, punctuation/case normalized):
  - WER: word error rate vs the lyrics (lower is better; rap with ad-libs runs high)
  - word recall: share of lyric words that appear in the transcript in order
    (1 - deletions/len), a gentler "did it sing my words" number
usage: python lyric_score.py <request.json with lyrics> <audio> [<audio> ...]
"""
import json, re, sys, time
import jiwer
import mlx_whisper

import ail_whisper

MODEL = "mlx-community/whisper-large-v3-turbo"


def norm(text):
    text = re.sub(r"^\s*\[.*?\]\s*$", " ", text, flags=re.M)
    text = re.sub(r"\(.*?\)", " ", text)
    text = text.lower().replace("'", "")
    text = re.sub(r"[^a-z0-9 ]+", " ", text)
    return re.sub(r"\s+", " ", text).strip()


def main():
    ref = norm(json.load(open(sys.argv[1]))["lyrics"])
    results = []
    for path in sys.argv[2:]:
        t0 = time.time()
        if ail_whisper.enabled():
            out = ail_whisper.transcribe(path)
        else:
            out = mlx_whisper.transcribe(path, path_or_hf_repo=MODEL, language="en",
                                         condition_on_previous_text=False)
        hyp = norm(out["text"])
        m = jiwer.process_words(ref, hyp)
        recall = 1 - (m.deletions + m.substitutions) / max(1, len(ref.split()))
        r = {"file": path, "wer": round(m.wer, 3), "word_recall": round(recall, 3),
             "ref_words": len(ref.split()), "hyp_words": len(hyp.split()),
             "secs": round(time.time() - t0, 1)}
        results.append(r)
        print(json.dumps(r), flush=True)
        open(path.rsplit(".", 1)[0] + ".transcript.txt", "w").write(out["text"].strip() + "\n")
    return results


if __name__ == "__main__":
    main()
