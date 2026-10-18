"""Lean ACE-Step 1.5 text-to-music run for an 8 GB Apple Silicon Mac.

Memory plan (stock ACE-Step loads everything fp32 on MPS, ~9+ GB):
  - PyTorch parts (condition encoder, text encoder) load in fp16 on the GPU (MPS).
  - The 1.6B DiT decoder runs on MLX (Apple's GPU framework), read lazily from the
    safetensors file on SSD (mx.load is mmap-backed) and quantized to 8-bit.
  - The PyTorch copy of the decoder is dropped before anything moves to the GPU.
  - Audio decode uses the MLX VAE in fp16; the PyTorch VAE copy is dropped.
  - After diffusion, the DiT and text encoder are freed before the VAE decode spike.
  - Hard GPU allocator caps make MPS/MLX raise OOM instead of swapping.
"""
import sys, time, os, glob, gc
os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")
os.environ.setdefault("ACESTEP_MLX_VAE_FP16", "1")  # MLX VAE decode in fp16 (default fp32)
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))  # engine/
ACE = os.path.join(ROOT, "ACE-Step-1.5")
sys.path.insert(0, ACE)
import torch
import mlx.core as mx
import mlx.nn as nn
from acestep.handler import AceStepHandler
from acestep.inference import GenerationParams, GenerationConfig, generate_music

dur = int(sys.argv[1]); tag = sys.argv[2]
QBITS = int(os.environ.get("MET_QBITS", "8"))          # 0 = keep bf16
GPU_CAP_GB = float(os.environ.get("MET_GPU_CAP_GB", "6.5"))  # whole Metal device: torch + MLX
MLX_CAP_GB = float(os.environ.get("MET_MLX_CAP_GB", "3.0"))
LYRICS = """[verse - rap]
Woke up with a vision, nothing in my hands
Turning every setback into master plans
[chorus - sung]
We keep rising, rising through the noise
Every heartbeat louder, this is our voice"""
STYLE = "bass-heavy rock pop rap blend, punchy 808s, distorted guitar, energetic, 95 bpm"

# Caps: MPS fraction is relative to recommendedMaxWorkingSetSize and counts MLX's
# allocations too (shared Metal device); MLX limit is absolute and MLX-only.
rec = torch.mps.recommended_max_memory()
torch.mps.set_per_process_memory_fraction(GPU_CAP_GB * 1024**3 / rec)  # may exceed 1.0; torch default is 1.7
mx.set_memory_limit(int(MLX_CAP_GB * 1024**3))
mx.set_cache_limit(256 * 1024**2)

# Half-precision type for the PyTorch parts. bf16 matmul trips an MPS assertion on
# macOS 27 ("Destination NDArray and Accumulator NDArray cannot have different datatype").
TDT = {"bf16": torch.bfloat16, "fp16": torch.float16}[os.environ.get("MET_TORCH_DTYPE", "bf16")]

def gb(x): return f"{x/1024**3:.2f}G"
def mem(label):
    print(f"MEM {label}: mps_alloc={gb(torch.mps.current_allocated_memory())} "
          f"mps_driver={gb(torch.mps.driver_allocated_memory())} mlx_active={gb(mx.get_active_memory())}", flush=True)

def _lean_load(self, model_checkpoint_path, device, use_flash_attention=False,
               compile_model=False, quantization=None):
    """Replaces upstream loader, which builds the whole model on CPU and then copies it
    to MPS (two full copies at once). Here the DiT decoder is dropped before the move,
    since MLX runs it straight from the safetensors file."""
    from transformers import AutoModel
    self.dtype = TDT
    model = AutoModel.from_pretrained(model_checkpoint_path, trust_remote_code=True,
                                      attn_implementation="sdpa", dtype=self.dtype)
    model.decoder = torch.nn.Identity()
    gc.collect()
    model.config._attn_implementation = "sdpa"
    self.model, self.config = model, model.config
    self._sync_alignment_config()
    self.model = self.model.to(device).eval()
    gc.collect()
    sl = torch.load(os.path.join(model_checkpoint_path, "silence_latent.pt"), weights_only=True)
    self.silence_latent = sl.transpose(1, 2).to(device).to(self.dtype)
    return "sdpa"
AceStepHandler._load_main_model_from_checkpoint = _lean_load

_orig_te = AceStepHandler._load_text_encoder_and_tokenizer
def _lean_te(self, **k):
    """Upstream loads the Qwen3 text encoder in fp32 on CPU first (2.4 GB); load it in half precision."""
    import transformers
    orig = transformers.AutoModel.from_pretrained
    transformers.AutoModel.from_pretrained = lambda *a, **kw: orig(*a, **{"dtype": TDT, **kw})
    try:
        return _orig_te(self, **k)
    finally:
        transformers.AutoModel.from_pretrained = orig
        gc.collect()
AceStepHandler._load_text_encoder_and_tokenizer = _lean_te

def fix_fsq_dtype(model):
    """vector_quantize_pytorch's FSQ computes in fp32, then feeds fp32 into project_out's
    half-precision Linear. On MPS that mixed-dtype matmul aborts the process with a Metal
    assertion instead of raising. Cast the input to the layer's dtype."""
    from vector_quantize_pytorch import ResidualFSQ
    for m in model.modules():
        if isinstance(m, ResidualFSQ) and isinstance(m.project_out, torch.nn.Linear):
            lin = m.project_out
            lin.forward = (lambda f, w: (lambda x: f(x.to(w.dtype))))(lin.forward, lin.weight)

def attach_mlx_decoder(h):
    from acestep.models.mlx.dit_model import MLXDiTDecoder
    st = os.path.join(ACE, "checkpoints", "acestep-v15-turbo", "model.safetensors")
    raw = mx.load(st)  # lazy: tensors are read from SSD only when evaluated
    w = []
    for k, v in raw.items():
        if not k.startswith("decoder.") or "rotary_emb" in k:
            continue
        k = k[len("decoder."):]
        if k.startswith("proj_in.1."):
            k = k.replace("proj_in.1.", "proj_in.")
            if k.endswith(".weight"): v = v.swapaxes(1, 2)
        elif k.startswith("proj_out.1."):
            k = k.replace("proj_out.1.", "proj_out.")
            if k.endswith(".weight"): v = v.transpose(1, 2, 0)
        w.append((k, v))
    del raw
    dec = MLXDiTDecoder.from_config(h.config)
    dec.set_dtype(mx.bfloat16)
    dec.load_weights(w)
    del w
    if QBITS:
        nn.quantize(dec, group_size=64, bits=QBITS,
                    class_predicate=lambda p, m: isinstance(m, nn.Linear) and m.weight.shape[-1] % 64 == 0)
    mx.eval(dec.parameters())
    dec.materialize_static_buffers()
    h.mlx_decoder, h.use_mlx_dit, h.mlx_dit_compiled = dec, True, False
    # Decode runs on the MLX VAE; drop the duplicate PyTorch VAE weights (keeps its dtype attr).
    if getattr(h, "mlx_vae", None) is not None:
        h.vae.to_empty(device="meta")
    gc.collect(); torch.mps.empty_cache()

_orig_decode = AceStepHandler._decode_generate_music_pred_latents
def _decode_lean(self, *a, **k):
    """Sequential unload: once diffusion is done, the DiT and text encoder are not needed
    for VAE decode, so free them first (one-shot run; reload per song)."""
    if os.environ.get("MET_SEQUENTIAL", "1") == "1":
        self.mlx_decoder = None
        self.text_encoder.to_empty(device="meta")
        gc.collect(); mx.clear_cache(); torch.mps.empty_cache()
        mem("before VAE decode (after unload)")
    return _orig_decode(self, *a, **k)
AceStepHandler._decode_generate_music_pred_latents = _decode_lean

t0 = time.time()
h = AceStepHandler()
status, ok = h.initialize_service(project_root=ACE, config_path="acestep-v15-turbo", device="mps",
                                  use_mlx_dit=False)
print("INIT", ok, "dtype", h.dtype, flush=True)
if not ok:
    print(status); sys.exit(1)
mem("after torch load")
fix_fsq_dtype(h.model)
attach_mlx_decoder(h)
mem("after mlx decoder attach")
t1 = time.time()
p = GenerationParams(caption=STYLE, lyrics=LYRICS, bpm=95, duration=dur, vocal_language="en",
                     inference_steps=8, shift=3.0, seed=42, thinking=False)  # turbo: 8 steps, shift 3 (INFERENCE.md)
c = GenerationConfig(batch_size=1, audio_format="wav", use_random_seed=False, seeds=[42])
out = os.path.join(ROOT, "outputs", tag); os.makedirs(out, exist_ok=True)
r = generate_music(h, None, p, c, save_dir=out)
t2 = time.time()
mem("after generate")
print("SUCCESS", r.success, getattr(r, "error", None))
print(f"TIMES load={t1-t0:.1f}s gen={t2-t1:.1f}s total={t2-t0:.1f}s")
print("FILES", glob.glob(out + "/**/*.*", recursive=True))
