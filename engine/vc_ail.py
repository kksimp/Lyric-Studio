"""Voice worker through ail-llm (runs in .venv-vc): what vc_run.py does, when AIL_LLM is set.

  vc_ail.py jobs.json      the same jobs.json as vc_run.py; prints the same {"event": "chunk", ...} lines
                           and writes the same out_dir/vc_*.wav files, through `$AIL_LLM seedvc run`.

ail-llm reads the five networks (the converter's checkpoint, the speaker encoder, the vocoder, the
pitch tracker and the content encoder) from one single-precision safetensors file. The first run with a
checkpoint converts its PyTorch files into <checkpoint>.ail.safetensors next to it (a few seconds, 2.0 GB),
with ail-llm's own tools/media/seedvc_convert.py; later runs reuse it until the checkpoint changes (a
voice trained again). The source files are the ones inference.py loads, from the same caches.
"""
import json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
SEEDVC = os.path.join(HERE, "seed-vc")
DIT = ("DiT_seed_v2_uvit_whisper_base_f0_44k_bigvgan_pruned_ft_ema_v2.pth", "config_dit_mel_seed_uvit_whisper_base_f0_44k.yml")


def sources(ck, cf):
    """The checkpoint, its config and the four other networks' files, as inference.py finds them."""
    os.chdir(SEEDVC)                                   # its checkpoints/ and hf_cache are relative
    os.environ["HF_HUB_CACHE"] = os.path.abspath("./checkpoints/hf_cache")   # as inference.py sets it
    sys.path.insert(0, SEEDVC)
    import yaml
    from hf_utils import load_custom_model_from_hf
    from huggingface_hub import hf_hub_download, snapshot_download
    if not ck:
        ck, cf = load_custom_model_from_hf("Plachta/Seed-VC", *DIT)
    p = yaml.safe_load(open(cf))["model_params"]
    return {
        "dit": os.path.abspath(ck),
        "speaker": os.path.abspath(load_custom_model_from_hf("funasr/campplus", "campplus_cn_common.bin", config_filename=None)),
        "vocoder": hf_hub_download(p["vocoder"]["name"], "bigvgan_generator.pt"),
        "pitch": os.path.abspath(load_custom_model_from_hf("lj1995/VoiceConversionWebUI", "rmvpe.pt", None)),
        "content": snapshot_download(p["speech_tokenizer"]["name"], allow_patterns=["config.json", "model.safetensors"]),
    }


def weights(ail, src):
    """<checkpoint>.ail.safetensors, converted now if it is missing or older than the checkpoint."""
    out = src["dit"] + ".ail.safetensors"
    if os.path.exists(out) and os.path.getmtime(out) >= os.path.getmtime(os.path.realpath(src["dit"])):
        return out
    conv = os.environ.get("AIL_LLM_CONVERT") or os.path.join(
        os.path.dirname(os.path.dirname(os.path.realpath(ail))), "tools", "media", "seedvc_convert.py")
    if not os.path.exists(conv):
        raise SystemExit(f"ail-llm's converter is not at {conv} (set AIL_LLM_CONVERT to tools/media/seedvc_convert.py)")
    tmp = out + ".part"
    subprocess.run([sys.executable, conv, tmp] + [a for k in ("dit", "speaker", "vocoder", "pitch", "content")
                                                  for a in ("--" + k, src[k])], check=True, stdout=sys.stderr)
    os.replace(tmp, out)
    return out


def main():
    ail = os.environ["AIL_LLM"]
    jp = os.path.abspath(sys.argv[1])
    jobs = json.load(open(jp))
    w = weights(ail, sources(jobs.get("checkpoint"), jobs.get("config")))
    sys.stdout.flush()
    os.execv(ail, [ail, "seedvc", "run", w, jp])     # same process: the memory guard keeps watching it


if __name__ == "__main__":
    main()
