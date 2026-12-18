"""Seed-VC fine-tuning worker (runs in .venv-vc): teaches the singing model one voice from its clips.
Called by voice.py train under the memory guard.

  vc_train.py job.json     job.json = {"data": dir of wavs, "out": dir, "steps": 600}
Writes <out>/ft_model.pth (weights only) and <out>/config.yml (for inference --checkpoint/--config).
Prints the trainer's "epoch E, step S, loss: L" lines (every 10 steps).
"""
import json, os, sys, warnings

HERE = os.path.dirname(os.path.abspath(__file__))
SEEDVC = os.path.join(HERE, "seed-vc")
CONFIG = "configs/presets/config_dit_mel_seed_uvit_whisper_base_f0_44k.yml"   # the singing model
warnings.simplefilter("ignore")


def main():
    job = json.load(open(sys.argv[1]))
    os.chdir(SEEDVC)                      # its checkpoints/ and hf_cache are relative
    sys.path.insert(0, SEEDVC)
    os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
    import torch, yaml
    import train as T
    # the vocoder only turns mels into sound; training never uses it, so don't spend memory on it
    T.Trainer.build_vocoder = lambda self, device, config: None
    out = os.path.abspath(job["out"])
    os.makedirs(out, exist_ok=True)
    cfg = yaml.safe_load(open(CONFIG))
    cfg["log_dir"] = os.path.dirname(out)
    cfg["log_interval"] = 10
    cfg_path = os.path.join(out, "config.yml")
    yaml.safe_dump(cfg, open(cfg_path, "w"))
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    steps = int(job.get("steps", 600))
    t = T.Trainer(config_path=cfg_path, pretrained_ckpt_path=None, data_dir=job["data"],
                  run_name=os.path.basename(out), batch_size=int(job.get("batch", 1)), num_workers=0,
                  steps=steps, save_interval=steps + 1, max_epochs=100000, device=device)
    t.train()
    print(json.dumps({"event": "trained", "model": os.path.join(out, "ft_model.pth")}), flush=True)


if __name__ == "__main__":
    main()
