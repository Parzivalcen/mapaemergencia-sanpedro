# -*- coding: utf-8 -*-
"""Compone las imagenes de difusion del mapa (cuadrada y vertical)."""
import os
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "difusion")
os.makedirs(OUT, exist_ok=True)

FONTS = r"C:\Windows\Fonts"
BOLD = os.path.join(FONTS, "segoeuib.ttf")
SEMI = os.path.join(FONTS, "seguisb.ttf")
REG = os.path.join(FONTS, "segoeui.ttf")

# --- paleta tomada del og.png oficial -------------------------------
og = Image.open(os.path.join(ROOT, "og.png")).convert("RGB")
RED = og.getpixel((140, 390))
AMBER = og.getpixel((276, 390))
GREEN = og.getpixel((415, 390))
BG = og.getpixel((1150, 560))
print("paleta:", RED, AMBER, GREEN, BG)

BLUE = (0x25, 0x63, 0xeb)
WHITE = (0xf2, 0xf4, 0xf6)
GREY = (0xc2, 0xc9, 0xd3)
DIM = (0x8b, 0x94, 0xa1)
FAINT = (0x6f, 0x78, 0x85)


def font(path, size):
    return ImageFont.truetype(path, size)


def fit(draw, text, path, size, max_w, min_size=20):
    """Achica la tipografia hasta que el texto entre en max_w."""
    while size > min_size:
        f = font(path, size)
        if draw.textlength(text, font=f) <= max_w:
            return f
        size -= 2
    return font(path, min_size)


def chips(draw, x, y, w, h, gap, radius):
    for i, c in enumerate((RED, AMBER, GREEN)):
        draw.rounded_rectangle([x + i * (w + gap), y, x + i * (w + gap) + w, y + h],
                               radius=radius, fill=c)


def bar(draw, W, top=True, h=18):
    seg = W / 3
    y0, y1 = (0, h) if top else (0, h)
    for i, c in enumerate((RED, AMBER, GREEN)):
        draw.rectangle([i * seg, 0, (i + 1) * seg, h], fill=c)


# ===================================================================
#  1) CUADRADA 1080x1080  (WhatsApp, Facebook, Instagram)
# ===================================================================
W = H = 1080
img = Image.new("RGB", (W, H), BG)
d = ImageDraw.Draw(img)
bar(d, W, h=20)

PAD = 90
# titulo
f_title = fit(d, "Mapa de emergencia", BOLD, 92, W - 2 * PAD)
d.text((PAD, 132), "Mapa de emergencia", font=f_title, fill=WHITE)

f_sub = fit(d, "San Pedro de Ycuamandyyú", SEMI, 50, W - 2 * PAD)
d.text((PAD, 262), "San Pedro de Ycuamandyyú", font=f_sub, fill=GREY)

chips(d, PAD, 366, 132, 72, 18, 18)

f_l1 = fit(d, "Reportá si tenés luz, agua y señal", REG, 44, W - 2 * PAD)
d.text((PAD, 496), "Reportá si tenés luz, agua y señal", font=f_l1, fill=WHITE)
f_l2 = fit(d, "y mirá cómo está tu barrio.", REG, 44, W - 2 * PAD)
d.text((PAD, 556), "y mirá cómo está tu barrio.", font=f_l2, fill=DIM)

# pastilla con el dominio
f_dom = font(BOLD, 58)
dom = "spemergencia.org"
tw = d.textlength(dom, font=f_dom)
px, py = PAD, 672
pw, ph = tw + 96, 128
d.rounded_rectangle([px, py, px + pw, py + ph], radius=28, fill=BLUE)
d.text((px + 48, py + ph / 2), dom, font=f_dom, fill=(255, 255, 255), anchor="lm")

f_small = font(REG, 30)
d.text((PAD, py + ph + 36), "Gratis · sin registro · anónimo", font=f_small, fill=DIM)

# pie
f_foot = font(REG, 26)
d.text((PAD, H - 128), "Iniciativa ciudadana · datos abiertos ·", font=f_foot, fill=FAINT)
d.text((PAD, H - 90), "esto no es un servicio de emergencias: llamá al 911",
       font=f_foot, fill=FAINT)

img.save(os.path.join(OUT, "publicar-cuadrada-1080.png"), optimize=True)
print("cuadrada OK")

# ===================================================================
#  2) VERTICAL 1080x1920  (estado de WhatsApp / stories)
# ===================================================================
W, H = 1080, 1920
img = Image.new("RGB", (W, H), BG)
d = ImageDraw.Draw(img)
bar(d, W, h=22)

PAD = 96
f_title = fit(d, "Mapa de", BOLD, 104, W - 2 * PAD)
d.text((PAD, 372), "Mapa de", font=f_title, fill=WHITE)
f_title2 = fit(d, "emergencia", BOLD, 104, W - 2 * PAD)
d.text((PAD, 492), "emergencia", font=f_title2, fill=WHITE)

f_sub = fit(d, "San Pedro de Ycuamandyyú", SEMI, 54, W - 2 * PAD)
d.text((PAD, 644), "San Pedro de Ycuamandyyú", font=f_sub, fill=GREY)

chips(d, PAD, 776, 150, 84, 20, 20)
f_leg = fit(d, "rojo falta · ámbar complicado · verde bien", REG, 30, W - 2 * PAD)
d.text((PAD, 892), "rojo falta · ámbar complicado · verde bien", font=f_leg, fill=FAINT)

f_l1 = fit(d, "Reportá si tenés luz, agua y señal", REG, 48, W - 2 * PAD)
d.text((PAD, 1010), "Reportá si tenés luz, agua y señal", font=f_l1, fill=WHITE)
f_l2 = fit(d, "y mirá cómo está tu barrio.", REG, 48, W - 2 * PAD)
d.text((PAD, 1078), "y mirá cómo está tu barrio.", font=f_l2, fill=DIM)

f_dom = font(BOLD, 72)
dom = "spemergencia.org"
tw = d.textlength(dom, font=f_dom)
px, py = PAD, 1240
pw, ph = tw + 110, 158
d.rounded_rectangle([px, py, px + pw, py + ph], radius=34, fill=BLUE)
d.text((px + 55, py + ph / 2), dom, font=f_dom, fill=(255, 255, 255), anchor="lm")

f_small = font(REG, 34)
d.text((PAD, py + ph + 52), "Gratis · sin registro · anónimo", font=f_small, fill=DIM)

f_foot = font(REG, 28)
d.text((PAD, H - 210), "Iniciativa ciudadana · datos abiertos ·", font=f_foot, fill=FAINT)
d.text((PAD, H - 164), "esto no es un servicio de emergencias:", font=f_foot, fill=FAINT)
d.text((PAD, H - 118), "llamá al 911", font=font(BOLD, 28), fill=GREY)

img.save(os.path.join(OUT, "publicar-historia-1080x1920.png"), optimize=True)
print("vertical OK")

