"""Voice match (runs in .venv-vc): how much each file sounds like the reference speaker, using the
CAMPPlus speaker model Seed-VC already ships. Cosine similarity of speaker embeddings, -1..1.

  vc_sim.py ref.wav a.wav [b.wav ...]   -> prints {"sims": [sa, sb, ...]}
"""
import json, os, sys, warnings

HERE = os.path.dirname(os.path.abspath(__file__))
SEEDVC = os.path.join(HERE, "seed-vc")
warnings.simplefilter("ignore")


def main():
    paths = [os.path.abspath(p) for p in sys.argv[1:]]
    os.chdir(SEEDVC)
    sys.path.insert(0, SEEDVC)
    os.environ["HF_HUB_CACHE"] = "./checkpoints/hf_cache"
    import librosa, torch, torchaudio
    from hf_utils import load_custom_model_from_hf
    from modules.campplus.DTDNN import CAMPPlus
    ck = load_custom_model_from_hf("funasr/campplus", "campplus_cn_common.bin", config_filename=None)
    m = CAMPPlus(feat_dim=80, embedding_size=192)
    m.load_state_dict(torch.load(ck, map_location="cpu"))
    m.eval()

    def emb(p):
        w, _ = librosa.load(p, sr=16000)
        w = torch.from_numpy(w).float()[None]
        f = torchaudio.compliance.kaldi.fbank(w, num_mel_bins=80, dither=0, sample_frequency=16000)
        f = f - f.mean(0, keepdim=True)
        with torch.no_grad():
            return m(f[None])[0]
    r = emb(paths[0])
    sims = [float(torch.nn.functional.cosine_similarity(r, emb(p), dim=0)) for p in paths[1:]]
    print(json.dumps({"sims": sims}), flush=True)


if __name__ == "__main__":
    main()
