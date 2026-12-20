"""Writes src/safety/testdata/names.json: what the app's engine/safety.py says for a set of
phrases, so the AIL port can be checked against it.
  python3 tools/parity/gen_safety.py APP_CHECKOUT      (from studio/)"""
import json, os, sys, tempfile

app = sys.argv[1]
sys.path.insert(0, os.path.join(app, "engine"))
os.environ["LYRIC_STUDIO_HOME"] = tempfile.mkdtemp(prefix="ls-home-")
import safety  # noqa: E402

PHRASES = [
    "dark trap, 808s, like Drake, future bass, melodic", "Juice WRLD type beat, emo rap",
    "in the style of The Weeknd, moody", "tyler the creator vibes", "XXXTENTACION",
    "sounds like $uicideboy$ and Lil Peep", "bass-heavy rock pop rap blend, punchy 808s, distorted guitar, energetic",
    "queen of the night, heavy tool sounds, death metal growl, future bass, low voice, jungle style, common time, logic, journey, rush of air",
    "like Future, dark", "Tool type beat", "x like Drake y", "Beyoncé-esque power ballad", "BEYONCE ballad",
    "weeknd type", "like weeknd", "Kendrick Lamar, Eminem and Drake", "inspired by Pink Floyd; spacey",
    "feat. Travis Scott, auto-tune", "a la Daft Punk, french house", "", "   ", "Fearful Avoidant, emo",
    "Lil Wayne-style punchlines", "don't stop, Linkin Park vibes, nu metal", "Billie Eilish whisper pop, sad",
    "dark piano like Metro Boomin and 21 Savage", "Ye", "like Ye", "Gorillaz-like, Coldplay",
    "lofi chill, similar to Nujabes, rainy", "chicago drill, dark piano, sliding 808s", "Post Malone vs Juice WRLD",
    "Mac Miller, Jazz, sounds like mac miller", "the beatles, the rolling stones", "Radiohead esque, glitchy",
]
N = safety.load_names()
out = {"count": len(N), "phrases": []}
for p in PHRASES:
    c, found = safety.clean(p, (), N)
    hits = [{"name": h["name"], "text": h["text"], "start": h["start"], "end": h["end"]} for h in safety.find_names(p, (), N)]
    out["phrases"].append({"text": p, "clean": c, "names": found, "hits": hits, "norm": safety.norm(p)})
stems = ["Jake Hill - F.T.B", "Jake Hill - How It Ends", "Sneaky Link – Midnight Echozz (Official Lyric Video)",
         "Your High – Midnight Echozz (Official Lyric Video)", "Artemas - Caroline (Lyrics)", "Baby Girl",
         "Another Act feat. Third Person - Track", "A & B x C - Song [Remix]"]
out["filename_artists"] = {"stems": stems, "artists": safety.filename_artists(stems)}
out["split"] = {s: safety.split_artists(s) for s in ["A feat. B & C", "X, Y; Z / W", "Tom and Jerry with Spike", "ft. Solo"]}
os.makedirs("src/safety/testdata", exist_ok=True)
json.dump(out, open("src/safety/testdata/names.json", "w"), indent=1, ensure_ascii=False)
print("wrote", len(PHRASES), "phrases")
