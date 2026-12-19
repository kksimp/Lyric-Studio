"""Writes src/release/testdata/letter_in.png and letter_pillow.png: the engine's add_title
(engine/release.py, 8461078) run by Pillow on a made-up cover with the Lora test font, so
release/letter.ail is checked against it.   python3 tools/parity/gen_letter.py   (from studio/)"""
from PIL import Image, ImageDraw, ImageFont

D = "src/release/testdata"
font = D + "/lora-ascii.ttf"
W, H = 640, 640
im = Image.new("RGB", (W, H))
px = im.load()
for y in range(H):
    for x in range(W):
        px[x, y] = ((x * 255) // W, (y * 255) // H, ((x + y) * 97) % 256)
im.save(D + "/letter_in.png")
artist, title = "Night Owl", "Night Drive"
# --- the engine's LETTER code, unchanged from here on
d = ImageDraw.Draw(im)
def fit(text, frac, maxw):
    size = int(H * frac)
    while size > 10:
        f = ImageFont.truetype(font, size)
        if d.textlength(text, font=f) <= maxw:
            return f
        size = int(size * 0.92)
    return ImageFont.truetype(font, 10)
ft = fit(title.upper(), 0.085, W * 0.86)
fa = fit(artist.upper(), 0.045, W * 0.7) if artist else None
band = Image.new("L", (W, H), 0)
bd = ImageDraw.Draw(band)
top = int(H * 0.70)
for y in range(top, H):
    bd.line([(0, y), (W, y)], fill=int(170 * (y - top) / (H - top)))
im = Image.composite(Image.new("RGB", (W, H), (0, 0, 0)), im, band)
d = ImageDraw.Draw(im)
y = int(H * 0.80)
if fa:
    w = d.textlength(artist.upper(), font=fa)
    d.text(((W - w) / 2, y - fa.size * 1.25), artist.upper(), font=fa, fill=(235, 235, 235),
           stroke_width=max(2, fa.size // 18), stroke_fill=(0, 0, 0))
w = d.textlength(title.upper(), font=ft)
d.text(((W - w) / 2, y), title.upper(), font=ft, fill=(255, 255, 255),
       stroke_width=max(2, ft.size // 16), stroke_fill=(0, 0, 0))
im.save(D + "/letter_pillow.png")
print("title", ft.size, "artist", fa.size)
