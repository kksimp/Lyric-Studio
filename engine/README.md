# Music engine

Local lyrics-to-song engine for an 8 GB M2, used by the Lyric Studio app (`../app`).
It runs [acestep.cpp](https://github.com/ServeurpersoCom/acestep.cpp) (ACE-Step 1.5, MIT) on Metal,
with only one model in memory at a time, and every model run goes through a memory guard.

Set up from scratch: `./setup.sh` (about 13 GB on disk). It builds the patched engine and downloads the checksummed models.

## Modes
| Mode | Planner (5Hz LM) | Music model | Time for a 3-min song | Peak memory |
|---|---|---|---|---|
| Draft | 0.6B Q8 | 2B turbo Q8, 8 steps | ~3 min | ~2.6 GB |
| Final | 4B Q6_K | 2B SFT Q8, 50 steps, CFG 7 | ~10 min | ~4.6 GB |

In Kaleb's listening tests, Final was "by far the best, especially the beat". Its Whisper lyric match was 94% of words.
For instrument edits like "add a bass drop here", there's the 2B base model with lego mode. See `../docs/engine-results.md`.

## CLI (what the app calls)
```
.venv-llm/bin/python engine.py render song.lyric --mode draft|final --out DIR [--style TEXT]
.venv-llm/bin/python engine.py suggest song.lyric|-        # section suggestions, JSON
.venv-llm/bin/python engine.py check                       # binaries + models present?
```
`render` streams JSON lines (`progress`, `plan`, `done`, `error`) on stdout.
`suggest` runs an instant repeat-finder, then Qwen3.5 4B (local, ~25 s, ~3 GB). Repeated blocks found by the repeat-finder always win for choruses.

## .lyric files
Plain text. `#key: value` header lines (`title`, `status`, `style`, `bpm`, `duration`, `key`) come first, then the lyrics.
`[Section]` lines mark sections. Untagged lyrics get sections inferred: the most-repeated block becomes the chorus.
`lyric2req.py` converts a .lyric file into an acestep.cpp request.

## Patches we carry (`patches/`)
- `ggml-metal-f32-act.patch`: setting `GGML_METAL_F32_ACT=1` keeps mat-mul activations in fp32. Stock Metal kernels cast them to fp16, which overflows in the 1.7B/4B planners, so they output garbage. The engine sets this for the planner only.
- `acestep.cpp-lego-region.patch`: lego with a time range never computed its frame range, so the output was the input unchanged.

Other rules: always pass `--vae-chunk 256 --vae-overlap 32`, because default tiles run out of Metal memory in both encode and decode. The planner runs with `--max-seq 4096`.

## Files
- `engine.py`: CLI. `guard.py`: memory guard (phys_footprint watchdog, default 7 GB). `lyric2req.py`: .lyric to request. `lyric_score.py`: Whisper lyric-match scoring (needs the `ACE-Step-1.5/.venv`).
- `experiments/`: scripts from the 2026-10-17 tests. `gen.py` is the old Python/MPS pipeline; its checkpoints were deleted, so it won't run without re-downloading them.
- Not in git: `models/`, `outputs/`, `acestep.cpp/` (rebuilt by setup.sh), `.venv-llm/`, `ACE-Step-1.5/`.
