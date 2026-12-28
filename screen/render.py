"""Draws the now-playing picture. No Roon or hardware knowledge in here."""
import glob
import io
import os
from dataclasses import dataclass, replace
from functools import lru_cache
from typing import Optional

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

W, H = 1280, 720
ART = 560                                   # artwork is square
ART_X, ART_Y = 64, (H - ART) // 2
TEXT_X = ART_X + ART + 56
TEXT_W = W - 64 - TEXT_X
BAR_Y = ART_Y + ART - 62                    # progress bar, near the artwork's foot
SHIFT = 6                                   # largest layout shift, pixels

WHITE, SOFT, FAINT = (240, 240, 240), (190, 190, 190), (140, 140, 140)

FONT_DIRS = [os.path.join(os.path.dirname(os.path.abspath(__file__)), "fonts"),
             "/usr/share/fonts/truetype/noto", "/usr/share/fonts/opentype/noto"]
# Tried in this order for each character
FAMILIES = ["NotoSans", "NotoSansCJK", "NotoSansArabic", "NotoSansHebrew", "NotoSansThai",
            "NotoSansDevanagari", "NotoSansSymbols", "NotoSansSymbols2", "NotoSansMath"]


@dataclass(frozen=True)
class Now:
    """Everything the picture depends on."""
    title: str = ""
    artist: str = ""
    album: str = ""
    signal: str = ""                        # "DSD64 5.1"
    length: Optional[int] = None            # seconds
    paused: bool = False
    art: Optional[bytes] = None             # JPEG or PNG
    shift: tuple = (0, 0)


# ---- Text ------------------------------------------------------------------
@lru_cache(None)
def _path(family, bold):
    for weight in ("Bold", "Regular") if bold else ("Regular",):
        for d in FONT_DIRS:
            if (hit := glob.glob(f"{d}/{family}-{weight}.tt[fc]")):
                return hit[0]
    return None


@lru_cache(64)
def _font(family, bold, size):
    path = _path(family, bold)
    return ImageFont.truetype(path, size) if path else None


@lru_cache(4096)
def _family(ch):
    """First family with a glyph for this character."""
    for family in FAMILIES:
        font = _font(family, False, 24)
        if font is None:
            continue
        mask, missing = font.getmask(ch), font.getmask("\U0010fffe")
        if (mask.size, bytes(mask)) != (missing.size, bytes(missing)):
            return family
    return FAMILIES[0]


def _runs(text):
    """Split into (family, text) runs. Marks and spaces stay with their run."""
    out = []
    for ch in text:
        if out and (ch.isspace() or not ch.isprintable() or 0x300 <= ord(ch) < 0x370
                    or ord(ch) in (0x200C, 0x200D) or 0xFE00 <= ord(ch) <= 0xFE0F):
            family = out[-1][0]
        else:
            family = _family(ch)
        if out and out[-1][0] == family:
            out[-1][1] += ch
        else:
            out.append([family, ch])
    return out


def text_width(text, size, bold=False):
    return sum(_font(f, bold, size).getlength(t) for f, t in _runs(text))


def draw_text(draw, x, baseline, text, size, fill, bold=False):
    for family, part in _runs(text):
        font = _font(family, bold, size)
        draw.text((x, baseline), part, font=font, fill=fill, anchor="ls")
        x += font.getlength(part)
    return x


def _clip(text, size, bold, width):
    if text_width(text, size, bold) <= width:
        return text
    lo, hi = 0, len(text)
    while lo < hi:
        mid = (lo + hi + 1) // 2
        if text_width(text[:mid].rstrip() + "…", size, bold) <= width:
            lo = mid
        else:
            hi = mid - 1
    return text[:lo].rstrip() + "…"


def _is_wide(ch):
    return 0x2E80 <= ord(ch) <= 0x9FFF or 0xAC00 <= ord(ch) <= 0xD7AF or 0xF900 <= ord(ch) <= 0xFAFF


def _tokens(text):
    """Words, or single characters for scripts written without spaces."""
    word = ""
    for ch in text:
        if _is_wide(ch) or ch == " ":
            if word:
                yield word
            word = ""
            yield ch
        else:
            word += ch
    if word:
        yield word


def wrap(text, size, bold, width, max_lines):
    """Returns (lines, everything_fitted)."""
    lines, line = [], ""
    for tok in _tokens(" ".join(text.split())):
        if text_width((line + tok).rstrip(), size, bold) <= width:
            line += tok if line or tok != " " else ""
            continue
        if line.strip():
            lines.append(line.strip())
        line = "" if tok == " " else tok
    if line.strip():
        lines.append(line.strip())
    fits = len(lines) <= max_lines and all(text_width(l, size, bold) <= width for l in lines)
    if len(lines) > max_lines:
        lines = lines[:max_lines - 1] + [" ".join(lines[max_lines - 1:])]
    return [_clip(l, size, bold, width) for l in lines], fits


def fit(text, bold, width, choices):
    """Largest (size, max_lines) choice that holds the text, else the last, cut short."""
    for size, max_lines in choices:
        lines, ok = wrap(text, size, bold, width, max_lines)
        if ok:
            break
    return size, lines


# ---- Picture ---------------------------------------------------------------
def clock(sec):
    sec = max(0, int(sec))
    h, m, s = sec // 3600, sec // 60 % 60, sec % 60
    return f"{h}:{m:02}:{s:02}" if h else f"{m}:{s:02}"


def load_art(data):
    """Square RGB artwork, or None if the data is unusable."""
    if not data:
        return None
    try:
        im = Image.open(io.BytesIO(data))
        im.draft("RGB", (ART, ART))
        im = im.convert("RGB")
        im.thumbnail((ART, ART), Image.LANCZOS)
        if max(im.size) < ART:                       # small originals: scale up
            k = ART / max(im.size)
            im = im.resize((max(1, round(im.width * k)), max(1, round(im.height * k))), Image.BICUBIC)
        return im
    except Exception:                                # any broken file: go without
        return None


def _background(art):
    if art is None:
        return Image.new("RGB", (W, H), (16, 17, 20))
    small = art.resize((32, 18), Image.BOX).filter(ImageFilter.GaussianBlur(4))
    grey = small.convert("L").convert("RGB")
    # Four times too bright, then noise and a division by 4: hides the steps
    small = Image.blend(grey, small, 0.8).point(lambda v: 24 + v * 168 // 255)
    return ImageChops.add(small.resize((W, H), Image.BICUBIC), _noise(), scale=4)


@lru_cache(None)
def _noise():
    tile = Image.frombytes("L", (256, 256), bytes(b & 3 for b in os.urandom(65536)))
    im = Image.new("L", (W, H))
    for y in range(0, H, 256):
        for x in range(0, W, 256):
            im.paste(tile, (x, y))
    return Image.merge("RGB", (im, im, im))


def _placeholder():
    im = Image.new("RGB", (ART, ART), (34, 36, 41))
    d = ImageDraw.Draw(im)
    c, col = ART // 2, (78, 82, 92)
    d.ellipse((c - 110, c + 50, c - 30, c + 114), fill=col)
    d.ellipse((c + 50, c + 20, c + 130, c + 84), fill=col)
    d.rectangle((c - 46, c - 120, c - 30, c + 82), fill=col)
    d.rectangle((c + 114, c - 150, c + 130, c + 52), fill=col)
    d.polygon([(c - 46, c - 120), (c + 130, c - 150), (c + 130, c - 106), (c - 46, c - 76)], fill=col)
    return im


class Picture:
    """A finished screen. progress() changes only the strip it returns."""

    def __init__(self, now: Now):
        self.now = now
        dx, dy = now.shift
        self.x, self.bar_y = TEXT_X + dx, BAR_Y + dy
        art = load_art(now.art)
        im = _background(art)
        pic = art or _placeholder()
        im.paste(pic, (ART_X + dx + (ART - pic.width) // 2, ART_Y + dy + (ART - pic.height) // 2))
        self._words(ImageDraw.Draw(im), dy)
        if now.paused:
            im = im.point(lambda v: v * 40 // 100)
        self.strip = (self.x - 8, self.bar_y - 10, min(W, self.x + TEXT_W + 8), self.bar_y + 62)
        self.under = im.crop(self.strip)
        self.image = im
        self.last = None

    def _words(self, draw, dy):
        n, x = self.now, self.x
        blocks = []                                   # (lines, size, bold, colour, gap above)
        if n.title:
            size, lines = fit(n.title, True, TEXT_W, [(56, 2), (46, 3), (38, 4)])
            blocks.append((lines, size, True, WHITE, 0))
        if n.artist:
            size, lines = fit(n.artist, False, TEXT_W, [(34, 2), (28, 2)])
            blocks.append((lines, size, False, WHITE, 26))
        if n.album:
            size, lines = fit(n.album, False, TEXT_W, [(28, 2), (24, 2)])
            blocks.append((lines, size, False, SOFT, 14))
        y = ART_Y + dy + 6
        for lines, size, bold, colour, gap in blocks:
            y += gap
            for line in lines:
                y += round(size * 1.24)
                draw_text(draw, x, y - round(size * 0.24), line, size, colour, bold)
        if n.signal:
            self._badge(draw, n.signal)

    def _badge(self, draw, text):
        w, y = text_width(text, 22, True), self.bar_y - 62
        draw.rounded_rectangle((self.x, y, self.x + w + 28, y + 38), 8, outline=FAINT, width=2)
        draw_text(draw, self.x + 14, y + 27, text, 22, SOFT, True)

    def progress(self, seek):
        """Redraw the bar for this position. Returns the changed box, or None."""
        n = self.now
        if seek is None and not n.paused:
            return None
        fill = None
        if n.length and seek is not None:
            fill = round(TEXT_W * min(1.0, max(0.0, seek / n.length)))
        state = (fill, None if seek is None else int(seek))
        if state == self.last:
            return None
        self.last = state
        strip = self.under.copy()
        d = ImageDraw.Draw(strip)
        k = 0.45 if n.paused else 1.0
        tone = lambda c: tuple(round(v * k) for v in c)
        x0, y0 = 8, 10
        if fill is not None:
            d.rounded_rectangle((x0, y0, x0 + TEXT_W - 1, y0 + 5), 3, fill=tone((84, 84, 88)))
            if fill >= 6:
                d.rounded_rectangle((x0, y0, x0 + fill - 1, y0 + 5), 3, fill=tone(WHITE))
        if seek is not None:
            draw_text(d, x0, y0 + 42, clock(seek), 24, tone(SOFT))
        if n.length:
            end = clock(n.length)
            draw_text(d, x0 + TEXT_W - text_width(end, 24), y0 + 42, end, 24, tone(SOFT))
        if n.paused:                                  # two bars, centred
            c = x0 + TEXT_W // 2
            d.rectangle((c - 9, y0 + 22, c - 4, y0 + 43), fill=SOFT)
            d.rectangle((c + 4, y0 + 22, c + 9, y0 + 43), fill=SOFT)
        self.image.paste(strip, self.strip[:2])
        return self.strip


def message(lines):
    """A plain notice, for example while waiting for approval in Roon."""
    im = Image.new("RGB", (W, H), (0, 0, 0))
    d = ImageDraw.Draw(im)
    y = H // 2 - 22 * (len(lines) - 1)
    for i, line in enumerate(lines):
        line = _clip(line, 32 if i == 0 else 26, i == 0, W - 160)
        size = 32 if i == 0 else 26
        draw_text(d, (W - text_width(line, size, i == 0)) / 2, y, line, size, SOFT if i == 0 else FAINT, i == 0)
        y += 48
    return im
