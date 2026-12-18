"""Instrument / sound / mood words for a song (runs in .venv-vc): LAION CLAP general model
(laion/larger_clap_general, Apache-2.0, ~744 MB; the music variant gives the same answer for every input, downloaded once into engine/models/hf) scores the audio
against a list of plain descriptions. Only words come out; no names, nothing of the song is kept.

  clap_tags.py <audio>   -> prints {"tags": [...], "scores": {tag: score}}
"""
import json, os, sys, warnings

HERE = os.path.dirname(os.path.abspath(__file__))
warnings.simplefilter("ignore")

TAGS = [
    # instruments / sounds
    "distorted electric guitar", "clean electric guitar", "acoustic guitar", "piano", "dark piano", "synth pads",
    "synth lead", "808 bass", "sliding 808s", "heavy bass", "bass guitar", "trap hi-hats", "live rock drums",
    "boom bap drums", "punchy kick", "claps", "strings", "orchestral", "choir", "bells", "plucks",
    "vocal chops", "brass", "flute", "organ", "lo-fi texture", "vinyl crackle", "atmospheric pads",
    # vocals
    "aggressive rap vocals", "melodic rap vocals", "sung vocals", "emotional sung chorus", "screamed vocals",
    "auto-tuned vocals", "layered vocal harmonies", "whispered vocals", "ad-libs", "female vocals", "male vocals",
    # feel
    "dark", "aggressive", "energetic", "anthemic", "emotional", "sad", "melancholic", "uplifting", "chill",
    "dreamy", "hard-hitting", "cinematic", "gritty", "bouncy", "epic build-up", "heavy breakdown",
    # genre-feel (sound only)
    "rap rock", "trap", "drill", "emo rap", "pop punk", "alternative rock", "nu metal", "pop", "r&b",
    "hip hop", "edm", "lo-fi hip hop", "rock ballad",
]

# production effects: what CLAP hears -> the app's own effect it maps to (the chat can add those)
EFFECTS = {
    "heavy reverb on the vocals": "reverb", "vocal delay echoes": "echo", "auto-tuned vocals": "autotune",
    "telephone radio filtered vocals": "radio", "stuttered vocal edits": "stutter",
    "reverse reverb swells": "swell", "sidechain pumping": "beat_pump", "the beat drops out": "beat_dropout",
    "filter sweep build-up": "filter_build", "tape stop effect": "tape_stop", "doubled vocals": "double",
    "stacked vocal harmonies": "ai_harmonies", "risers and impacts": "riser", "vocals panning left and right": "pan",
    "distorted vocals": "distorted vocals", "pitched down vocals": "pitched down vocals",
}


def main():
    path = sys.argv[1]
    os.environ.setdefault("HF_HOME", os.path.join(HERE, "models", "hf"))
    import librosa, numpy as np, torch
    from transformers import ClapModel, ClapProcessor
    name = "laion/larger_clap_general"
    model = ClapModel.from_pretrained(name).eval()
    proc = ClapProcessor.from_pretrained(name)
    y, sr = librosa.load(path, sr=48000, mono=True)
    n = len(y)
    win = 10 * sr
    starts = [int(n * f) for f in (0.2, 0.45, 0.7)] if n > 3 * win else [0]
    clips = [y[s:s + win] for s in starts if len(y[s:s + win]) > sr]
    with torch.no_grad():
        names = TAGS + list(EFFECTS)
        t = proc(text=[f"a song with {x}" for x in names], return_tensors="pt", padding=True)
        te = model.get_text_features(**t)
        a = proc(audios=clips, sampling_rate=sr, return_tensors="pt")
        ae = model.get_audio_features(**a)
        te = te / te.norm(dim=-1, keepdim=True)
        ae = ae / ae.norm(dim=-1, keepdim=True)
        s = (ae @ te.T).mean(0).numpy()
    z = (s - s.mean()) / (s.std() + 1e-9)
    nt = len(TAGS)
    order = [i for i in np.argsort(-z) if i < nt]
    tags = [TAGS[i] for i in order[:10] if z[i] > 1.0][:8]
    # effects scored against the same pool; effects are guesses; the catalog profile only keeps ones heard in 3+ songs
    fx_order = [i for i in np.argsort(-z) if i >= nt]
    effects = []
    for i in fx_order:
        e = EFFECTS[names[i]]
        if z[i] > 1.0 and e not in effects:
            effects.append(e)
    print(json.dumps({"tags": tags, "effects": effects[:6],
                      "scores": {names[i]: round(float(z[i]), 2) for i in np.argsort(-z)[:20]}}), flush=True)


if __name__ == "__main__":
    main()
