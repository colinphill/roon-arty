"""Render sample screens to PNG files: python3 mockup.py OUTDIR"""
import io, math, sys, time
from PIL import Image, ImageDraw
import render
from render import Now, Picture

def cover(kind):
    """Invented artwork, so nothing here belongs to anyone."""
    im = Image.new("RGB", (800, 800)); d = ImageDraw.Draw(im)
    if kind == 0:
        for y in range(800):
            d.line((0, y, 800, y), fill=(20 + y // 8, 40 + y // 10, 90 + y // 9))
        for i in range(9):
            r = 330 - i * 34
            d.ellipse((400 - r, 380 - r, 400 + r, 380 + r), outline=(240, 190 - i * 14, 90 + i * 9), width=9)
        d.rectangle((0, 640, 800, 800), fill=(14, 18, 38))
    elif kind == 1:
        d.rectangle((0, 0, 800, 800), fill=(196, 62, 44))
        for i in range(14):
            pts = [(x, 90 + i * 48 + 34 * math.sin(x / 90 + i * 0.7)) for x in range(0, 801, 10)]
            d.line(pts, fill=(250, 226, 190) if i % 2 else (90, 22, 34), width=15)
    else:
        d.rectangle((0, 0, 800, 800), fill=(232, 230, 222))
        for i, c in enumerate([(35, 82, 74), (222, 156, 52), (178, 58, 60), (44, 56, 96)]):
            d.pieslice((90 + 60 * i, 90 + 60 * i, 710 - 60 * i, 710 - 60 * i), 40 * i, 200 + 45 * i, fill=c)
    b = io.BytesIO(); im.save(b, "JPEG", quality=92); return b.getvalue()

SCREENS = {
    "playing": (Now("Evening Tide", "The Harbour Quartet", "Lanterns on the Water", "DSD64 5.1", 412, art=cover(0)), 158),
    "paused": (Now("Evening Tide", "The Harbour Quartet", "Lanterns on the Water", "DSD64 5.1", 412, True, cover(0)), 158),
    "long-title": (Now("Symphony No. 7 in A major, Op. 92: II. Allegretto (Live at the Old Town Hall, Remastered 2024)",
                       "Northern Philharmonic Orchestra, Example Chamber Choir, A. Conductor",
                       "The Complete Symphonies, Volume 3: Recordings from the Winter Season",
                       "PCM 192 kHz / 24-bit 7.1", 3911, art=cover(1)), 2987),
    "japanese": (Now("夜の海と灯台のうた", "港の四重奏団", "水面のランタン — 第二集", "PCM 96 kHz / 24-bit stereo", 287, art=cover(2)), 12),
    "no-artwork": (Now("Internet Radio Example", "Morning Programme", "", "PCM 44.1 kHz / 24-bit stereo"), 754),
}
if __name__ == "__main__":
    out = sys.argv[1]
    for name, (now, seek) in SCREENS.items():
        t = time.time(); p = Picture(now); p.progress(seek)
        print(f"{name}: {1000 * (time.time() - t):.0f} ms")
        p.image.save(f"{out}/{name}.png")
    render.message(["Waiting for Roon", "Approve “Arty Now Playing” in Roon: Settings > Extensions"]).save(f"{out}/waiting.png")
