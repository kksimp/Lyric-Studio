#!/usr/bin/env python3
"""Music engine CLI: the one entry point the app calls.

  engine.py render  <song.lyric> --mode draft|final --out <dir> [--style TEXT] [--seed N]
  engine.py suggest <lyrics.txt|->            (section suggestions as JSON on stdout)
  engine.py check                             (are binaries/models in place?)
  engine.py words <take> --lyrics L --stems-dir D --out T.json   (when is each word sung; align.py)
  engine.py words-lock T.json --word I [--start S --end E] [--unlock]   (set a word's time by hand and lock it)
  engine.py clicktest <take> --timing T.json --out X.wav [--start A --end B]   (the vocal with a tick at every word start)
  engine.py wordedit <T.json> --edits E.json --out new.wav       (stretch/move words; wordedit.py)
  engine.py release export|clean|instrumental|art|release ...   (streaming WAVs, album art, Amuse folder; release.py)
  engine.py tiktok <take> --out-dir D ...                       (TikTok hook videos; tiktok.py)
  engine.py tracks split|rows <take> --stems-dir D [--plan P]   (the take as 4 tracks + editor rows; tracks.py)
  engine.py voice prepare|convert|list ...                      (voice copier: your voice; voice.py)
  engine.py reference <song.mp3>                                (tempo, key and feel of a song you like, as style words)
  engine.py resing <take> --line N --timing T --out D --name X   (sing one line again, voice only; resing.py)
  engine.py safety names|allow|close ...                        (artist-name block, "too close" check; safety.py)
  engine.py polish <song.lyric|-> [--fix N | --rhymes WORD]     (flow and rhyme notes; rewrite ideas only when asked)

`render` prints one JSON object per line on stdout, e.g.
  {"event": "progress", "stage": "plan", "fraction": 0.42, "overall": 0.12, "message": "Writing the song plan"}
  {"event": "done", "wav": "...", "mp3": "...", "seconds": 512.3, "peak_gb": 4.55}
  {"event": "error", "message": "..."}

Every model process runs under the memory guard (see guard.py): it is killed when its
phys_footprint passes --limit-gb (default 7). Only one model is resident at a time.
"""
import argparse, os, sys, time, traceback

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
# Each command lives in its own module (split by feature); this file only parses arguments.
# The names below are re-exported because older code and tests import them from `engine`.
from blend import BLEND, BLEND_QUALITY, beatgrid_cmd, blend_cmd, layer_cmd, sound_cmd  # noqa: E402,F401
from common import (MODES, Guarded, _duration, _ff, _mix_add, _to_sr, _wav_read, _wav_write,  # noqa: E402,F401
                    emit, find_ffmpeg)
from compose import _compose, _fx_defaults, _merge_regions, bake_cmd, compose_cmd  # noqa: E402,F401
from harmony import harmonize_cmd  # noqa: E402
from polish import polish_cmd  # noqa: E402
from reference import reference_cmd  # noqa: E402
from render import render  # noqa: E402
from resing import resing_cmd  # noqa: E402
from suggest import heuristic_suggestions, merge_suggestions, suggest  # noqa: E402,F401
from tools import bassnote_cmd, check, master_cmd  # noqa: E402


def main():
    # Word editor tools live in their own modules; pass their arguments straight through.
    if len(sys.argv) > 1 and sys.argv[1] == "chat":   # JSON on stdin -> proposed actions on stdout
        import chat
        return chat.main() or 0
    if len(sys.argv) > 1 and sys.argv[1] == "words-lock":   # set a word's time by hand and lock it
        import align
        return align.lock_main(sys.argv[2:])
    if len(sys.argv) > 1 and sys.argv[1] == "clicktest":    # the vocal with a tick at every word start
        import clicktest
        return clicktest.main(sys.argv[2:])
    if len(sys.argv) > 1 and sys.argv[1] in ("words", "wordedit", "release", "tiktok", "voice", "safety", "tracks"):
        mod = __import__({"words": "align", "wordedit": "wordedit", "release": "release", "tiktok": "tiktok",
                          "voice": "voice", "safety": "safety", "tracks": "tracks"}[sys.argv[1]])
        sys.argv = [sys.argv[0]] + sys.argv[2:]
        return mod.main() or 0
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("render")
    r.add_argument("song")
    r.add_argument("--mode", choices=MODES, default="draft")
    r.add_argument("--out", required=True)
    r.add_argument("--style", default="")
    r.add_argument("--seed", type=int, default=-1)
    r.add_argument("--limit-gb", type=float, default=7.0)
    s = sub.add_parser("suggest")
    s.add_argument("lyrics")
    s.add_argument("--fast", action="store_true", help="pattern detector only, no AI model")
    s.add_argument("--limit-gb", type=float, default=7.0)
    sub.add_parser("check")
    so = sub.add_parser("sound", help="synthesize a tunable effect")
    so.add_argument("--kind", default="bassdrop",
                    choices=["kick", "snare", "clap", "hihat", "openhat", "crash", "808", "bassdrop", "impact", "riser"])
    for name in ("pitch", "length", "drop", "punch", "drive"):
        so.add_argument(f"--{name}", type=float)
    so.add_argument("--rhythm", default="one",
                    choices=["one", "every-beat", "half", "whole", "8ths", "16ths", "triplets", "backbeat", "offbeat", "trap-rolls"])
    so.add_argument("--bpm", type=float, default=90.0)
    so.add_argument("--bars", type=int, default=4)
    so.add_argument("--swing", type=float, default=0.0, help="0..0.5")
    so.add_argument("--humanize", type=float, default=0.3, help="0..1")
    so.add_argument("--phase-beats", type=float, default=0.0, help="how far into the bar the pattern starts (beats)")
    so.add_argument("--out", required=True)
    bg = sub.add_parser("beatgrid", help="find the beat grid of a take (and snap a time to it)")
    bg.add_argument("take")
    bg.add_argument("--bpm", type=float, required=True)
    bg.add_argument("--at", type=float)
    bg.add_argument("--division", type=int, default=4, help="grid steps per beat for --at")
    la = sub.add_parser("layer", help="mix a sound into a take (instant, no AI)")
    la.add_argument("take")
    la.add_argument("--sound", required=True)
    la.add_argument("--at", type=float, required=True)
    la.add_argument("--gain", type=float, default=0.0, help="dB")
    la.add_argument("--ends-at-point", action="store_true", help="sound ends at --at (risers)")
    la.add_argument("--out", required=True)
    la.add_argument("--preview", help="also write a short clip around the sound here")
    bl = sub.add_parser("blend", help="AI-blend a layered take around the sound")
    bl.add_argument("layered")
    bl.add_argument("--start", type=float, required=True, help="sound start (s)")
    bl.add_argument("--end", type=float, required=True, help="sound end (s)")
    bl.add_argument("--strength", choices=BLEND, default="medium")
    bl.add_argument("--quality", choices=["fast", "best"], default="best")
    bl.add_argument("--plan", help="the take's .plan.json (tempo/key/caption)")
    bl.add_argument("--style", default="")
    bl.add_argument("--describe", default="", help="what was added, e.g. 'heavy 808 bass drop'")
    bl.add_argument("--name", required=True, help="output file name (no extension)")
    bl.add_argument("--out", required=True)
    bl.add_argument("--seed", type=int, default=5)
    bl.add_argument("--limit-gb", type=float, default=7.0)
    co = sub.add_parser("compose", help="render a take + its layers (no AI)")
    co.add_argument("spec")
    co.add_argument("--out", required=True)
    bk = sub.add_parser("bake", help="compose, then AI-blend every changed spot into a new take")
    bk.add_argument("spec")
    bk.add_argument("--strength", choices=BLEND, default="medium")
    bk.add_argument("--quality", choices=BLEND_QUALITY, default="best", help="best = SFT (default), fast = turbo")
    bk.add_argument("--style", default="")
    bk.add_argument("--name", required=True)
    bk.add_argument("--out", required=True)
    bk.add_argument("--limit-gb", type=float, default=7.0)
    ms = sub.add_parser("master", help="export for streaming: loudness-normalized (-14 LUFS default)")
    ms.add_argument("take")
    ms.add_argument("--out", required=True, help=".mp3 (320k) or .wav")
    ms.add_argument("--lufs", type=float, default=-14.0)
    bn = sub.add_parser("bassnote", help="which bass note is sounding at a moment")
    bn.add_argument("take")
    bn.add_argument("--at", type=float, required=True)
    bn.add_argument("--window", type=float, default=0.6)
    hz = sub.add_parser("harmonize", help="AI backing-vocal harmonies for a range (base model)")
    hz.add_argument("take")
    hz.add_argument("--start", type=float, default=0.0)
    hz.add_argument("--end", type=float, default=0.0)
    hz.add_argument("--words", help='JSON [[start, end], ...]: backing vocals on just these words')
    hz.add_argument("--timing", help="the take's .words.json (lyrics for each stretch)")
    hz.add_argument("--lyrics", help="text file with the lyric lines sung in the range")
    hz.add_argument("--plan")
    hz.add_argument("--style", default="")
    hz.add_argument("--seed", type=int, default=11)
    hz.add_argument("--out", required=True)
    hz.add_argument("--limit-gb", type=float, default=7.0)
    rf = sub.add_parser("reference", help="describe a song you like as style words (tempo, key, feel)")
    rf.add_argument("song")
    rf.add_argument("--deep", action="store_true", help="also vocals (rapped/sung) and instruments/feel (CLAP)")
    rs = sub.add_parser("resing", help="sing one lyric line again: new voice on the original beat, best of a few tries")
    rs.add_argument("take")
    rs.add_argument("--line", type=int, required=True, help="lyric line number as in the timing file (from 0)")
    rs.add_argument("--timing", required=True)
    rs.add_argument("--lyrics", help="unused for now (the timing file has the lines); kept for the editor")
    rs.add_argument("--stems-dir", help="unused for now; kept for the editor")
    rs.add_argument("--out", required=True)
    rs.add_argument("--name", required=True)
    rs.add_argument("--tries", type=int, default=3)
    rs.add_argument("--force", action="store_true", help="use the best try even if the checker doesn't hear it as better")
    rs.add_argument("--plan")
    rs.add_argument("--style", default="")
    rs.add_argument("--seed", type=int, default=-1)
    rs.add_argument("--limit-gb", type=float, default=7.0)
    po = sub.add_parser("polish", help="flow and rhyme notes for the lyrics; --fix/--rhymes ask the local AI")
    po.add_argument("song", help=".lyric file, or - for stdin")
    po.add_argument("--bpm", type=float)
    po.add_argument("--fix", type=int, help="lyric line (from 0) to suggest rewrites for")
    po.add_argument("--goal", choices=["fit", "rhyme"], default="fit")
    po.add_argument("--rhymes", help="a word to find rhymes for")
    po.add_argument("--line", type=int, help="the line that word is on (context for --rhymes)")
    po.add_argument("--limit-gb", type=float, default=7.0)
    a = ap.parse_args()
    if a.cmd == "render" and a.seed < 0:
        a.seed = int(time.time()) % 100000
    cmd = {"render": render, "suggest": suggest, "check": check, "sound": sound_cmd,
           "layer": layer_cmd, "blend": blend_cmd, "beatgrid": beatgrid_cmd,
           "compose": compose_cmd, "bake": bake_cmd, "harmonize": harmonize_cmd,
           "bassnote": bassnote_cmd, "master": master_cmd, "reference": reference_cmd, "polish": polish_cmd,
           "resing": resing_cmd}[a.cmd]
    try:
        return cmd(a)
    except Exception as ex:  # noqa: BLE001 - a crash becomes a plain message, never a stuck progress bar
        tb = traceback.format_exc().strip().splitlines()
        print("\n".join(tb), file=sys.stderr, flush=True)
        if isinstance(ex, ModuleNotFoundError):
            kind, msg = "missing", f"Part of the engine isn't installed ({ex.name}). Run engine/setup.sh again."
        elif isinstance(ex, FileNotFoundError):
            kind, msg = "input", f"A file it needed isn't there any more: {ex.filename or ex}"
        else:
            last = (str(ex).strip().splitlines() or [type(ex).__name__])[-1][:200]
            kind, msg = "crash", f"The engine hit a problem while running “{a.cmd}”: {last}"
        emit(event="error", kind=kind, message=msg, detail=tb[-6:])
        return 1


if __name__ == "__main__":
    sys.exit(main())
