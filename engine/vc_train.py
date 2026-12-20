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
    import torchaudio
    real_resample = torchaudio.functional.resample

    def resample(w, orig, new, *a, **k):
        # its sinc kernel is a conv with more than 65536 output channels, which MPS refuses
        # (the CPU-fallback switch doesn't cover that check): resample on the CPU, hand back on the GPU
        if w.device.type == "mps":
            return real_resample(w.cpu(), orig, new, *a, **k).to(w.device)
        return real_resample(w, orig, new, *a, **k)
    T.torchaudio.functional.resample = resample
    # the OpenVoice converter (it makes the "other voice" copies the model learns to undo) decodes whole
    # clips with long convolutions that MPS refuses too; it is small, so it runs on the CPU
    real_build_converter = T.Trainer.build_converter

    def build_converter(self, device, config):
        real_build_converter(self, "cpu", config)
        tc, dev = self.tone_color_converter, device
        real_se, real_convert = tc.extract_se, tc.convert
        tc.extract_se = lambda w, n: real_se(w.cpu(), n.cpu()).to(dev)
        tc.convert = lambda w, n, s, t, **k: real_convert(w.cpu(), n.cpu(), s.cpu(), t.cpu(), **k).to(dev)
    T.Trainer.build_converter = build_converter
    # RMVPE's pitch comes back from numpy as float64, which MPS can't hold
    import numpy as np
    from modules import rmvpe
    real_decode = rmvpe.RMVPE.decode
    rmvpe.RMVPE.decode = lambda self, *a, **k: np.asarray(real_decode(self, *a, **k), dtype=np.float32)
    # the vocoder only turns mels into sound; training never uses it, so don't spend memory on it
    T.Trainer.build_vocoder = lambda self, device, config: None
    out = os.path.abspath(job["out"])
    os.makedirs(out, exist_ok=True)
    cfg = yaml.safe_load(open(CONFIG))
    cfg["log_dir"] = os.path.dirname(out)
    cfg["log_interval"] = 10
    # the trainer copies the config into <out> itself (copying a file onto itself fails), so it is
    # written elsewhere under the same name and lands at <out>/config.yml for inference
    import tempfile
    cfg_path = os.path.join(tempfile.mkdtemp(prefix="vc-train-"), "config.yml")
    yaml.safe_dump(cfg, open(cfg_path, "w"))
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    steps = int(job.get("steps", 600))
    # MPS's convolution backward fails when the gradient coming back is a transposed (non-contiguous)
    # view, which the length regulator's `.transpose(1, 2)` after its conv stack hands it ("view size is
    # not compatible with input tensor's size and stride"): make that gradient contiguous on the way back
    class ContiguousGrad(torch.autograd.Function):
        @staticmethod
        def forward(ctx, x):
            return x.view_as(x)

        @staticmethod
        def backward(ctx, g):
            return g.contiguous()
    real_build_model = T.build_model

    def build_model(*a, **k):
        m = real_build_model(*a, **k)
        for mod in m.length_regulator.modules():
            if isinstance(mod, torch.nn.Conv1d):
                real_fwd = mod.forward
                mod.forward = lambda x, f=real_fwd: ContiguousGrad.apply(f(x))
        return m
    T.build_model = build_model
    t = T.Trainer(config_path=cfg_path, pretrained_ckpt_path=None, data_dir=job["data"],
                  run_name=os.path.basename(out), batch_size=int(job.get("batch", 1)), num_workers=0,
                  steps=steps, save_interval=steps + 1, max_epochs=100000, device=device)
    # 8 GB Macs: training all 188M weights with AdamW peaks past 7 GB. The voice lives mostly in the
    # upper transformer layers and the output head, so only those learn (job "train_layers", default 5 of
    # 17); everything below stays as shipped, which also spares the memory of its gradients and activations
    if device == "mps":
        torch.mps.empty_cache()            # loading leaves ~1 GB of unused GPU cache behind
    est = t.model.cfm.estimator
    layers = est.transformer.layers
    keep = max(1, min(len(layers), int(job.get("train_layers", 5))))
    for prm in t.model.length_regulator.parameters():
        prm.requires_grad_(False)
    for name, prm in est.named_parameters():
        top = name.startswith("transformer.layers.") and int(name.split(".")[2]) >= len(layers) - keep
        head = name.startswith(("transformer.norm", "final_mlp", "skip_in_linear"))
        prm.requires_grad_(top or head)
    real_step = t.train_one_step

    def step(batch):
        loss = real_step(batch)
        if device == "mps":
            torch.mps.empty_cache()        # same-sized buffers next time: don't let the cache grow
        return loss
    t.train_one_step = step
    t.train()
    print(json.dumps({"event": "trained", "model": os.path.join(out, "ft_model.pth")}), flush=True)


if __name__ == "__main__":
    main()
