"""Seed-VC worker (runs in .venv-vc): converts several vocal chunks into one voice, loading the
models once. Called by voice.py under the memory guard.

  vc_run.py jobs.json      jobs.json = {"ref": ref.wav, "steps": 30, "shift": 0, "checkpoint": null,
                                        "config": null, "chunks": [[in.wav, out_dir], ...]}
Prints {"event": "chunk", "done": k, "of": n} per chunk.
"""
import argparse, json, os, sys, warnings

HERE = os.path.dirname(os.path.abspath(__file__))
SEEDVC = os.path.join(HERE, "seed-vc")
warnings.simplefilter("ignore")


def main():
    jobs = json.load(open(sys.argv[1]))
    os.chdir(SEEDVC)                      # its checkpoints/ and hf_cache are relative
    sys.path.insert(0, SEEDVC)
    os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
    import inference as I
    import torch
    cache = {}
    real = I.load_models

    def load(args):
        if "m" not in cache:
            m = list(real(args))
            # BigVGAN in short pieces: on MPS a whole chunk's long convolutions fail ("Output channels >
            # 65536"), and on the CPU a whole chunk peaks at several GB (VC_VOCODER=cpu to force the CPU)
            dev = "mps" if os.environ.get("VC_VOCODER", "mps") == "mps" and torch.backends.mps.is_available() else "cpu"
            voc = m[3].to(dev)

            def vocode(mel, size=96, ov=12, hop=512):   # (96+24)*512 < 65536: MPS conv limit
                # in short overlapping pieces: a whole chunk at once peaks at several GB on the CPU.
                # Each piece keeps only its middle, so the joins are seamless.
                mel = mel.float().to(dev)
                T = mel.size(-1)
                if T <= size + 2 * ov:
                    return voc(mel).cpu()
                outs = []
                for a in range(0, T, size):
                    b = min(T, a + size)
                    lo, hi = max(0, a - ov), min(T, b + ov)
                    w = voc(mel[..., lo:hi])
                    outs.append(w[..., (a - lo) * hop:(a - lo + b - a) * hop].cpu())
                return torch.cat(outs, dim=-1)
            m[3] = vocode
            if torch.backends.mps.is_available():
                torch.mps.empty_cache()
            cache["m"] = tuple(m)
        return cache["m"]
    I.load_models = load
    n = len(jobs["chunks"])
    for k, (src, out) in enumerate(jobs["chunks"]):
        args = argparse.Namespace(source=src, target=jobs["ref"], output=out, diffusion_steps=int(jobs.get("steps", 30)),
                                  length_adjust=1.0, inference_cfg_rate=0.7, f0_condition=True, auto_f0_adjust=False,
                                  semi_tone_shift=int(jobs.get("shift", 0)), checkpoint=jobs.get("checkpoint"),
                                  config=jobs.get("config"), fp16=bool(jobs.get("fp16", True)))
        with torch.no_grad():
            I.main(args)
        import gc
        gc.collect()
        if torch.backends.mps.is_available():
            torch.mps.empty_cache()
        print(json.dumps({"event": "chunk", "done": k + 1, "of": n}), flush=True)


if __name__ == "__main__":
    main()
