# -*- coding: utf-8 -*-
"""Compone la imagen vertical de difusion del mapa (estado de WhatsApp / stories).

Uso:  python difusion/generar-imagenes.py
Toma la paleta directamente de og.png, asi la imagen publicada y la
vista previa del link comparten la misma identidad.

La pieza cuenta las dos mitades del proyecto: reportar el estado del
barrio y pedir ayuda. Lo que pide un vecino queda en el mapa, y de ahi
lo ven los albergues, quien dona y las autoridades.
"""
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

BLUE = (0x25, 0x63, 0xeb)
WHITE = (0xf2, 0xf4, 0xf6)
GREY = (0xc2, 0xc9, 0xd3)
DIM = (0x8b, 0x94, 0xa1)
FAINT = (0x6f, 0x78, 0x85)


def font(path, size):
    return ImageFont.truetype(path, size)


def fit(draw, text, path, size, max_w, min_size=18):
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


def top_bar(draw, W, h):
    seg = W / 3
    for i, c in enumerate((RED, AMBER, GREEN)):
        draw.rectangle([i * seg, 0, (i + 1) * seg, h], fill=c)


def domain_pill(draw, x, y, text, size, padx, h, radius):
    f = font(BOLD, size)
    w = draw.textlength(text, font=f) + padx * 2
    draw.rounded_rectangle([x, y, x + w, y + h], radius=radius, fill=BLUE)
    draw.text((x + padx, y + h / 2), text, font=f, fill=(255, 255, 255), anchor="lm")
    return w


DOM = "spemergencia.org"

# ===================================================================
#  VERTICAL 1080x1920
# ===================================================================
W, H = 1080, 1920
img = Image.new("RGB", (W, H), BG)
d = ImageDraw.Draw(img)
top_bar(d, W, 22)
MAXW = W - 192
PAD = 96

f_title = fit(d, "Mapa de", BOLD, 104, MAXW)
d.text((PAD, 286), "Mapa de", font=f_title, fill=WHITE)
f_title2 = fit(d, "emergencia", BOLD, 104, MAXW)
d.text((PAD, 406), "emergencia", font=f_title2, fill=WHITE)

f_sub = fit(d, "San Pedro de Ycuamandyyú", SEMI, 52, MAXW)
d.text((PAD, 550), "San Pedro de Ycuamandyyú", font=f_sub, fill=GREY)

chips(d, PAD, 668, 128, 72, 18, 18)
f_leg = fit(d, "rojo falta · ámbar complicado · verde bien", REG, 30, MAXW)
d.text((PAD, 772), "rojo falta · ámbar complicado · verde bien", font=f_leg, fill=FAINT)

# --- las dos cosas que se pueden hacer -------------------------------
f_lab = font(BOLD, 40)
f_dsc = fit(d, "Agua, alimentos, abrigo, medicamentos, traslado.", REG, 36, MAXW)

d.text((PAD, 878), "REPORTÁ", font=f_lab, fill=WHITE)
d.text((PAD, 938), "Luz, agua y señal de tu barrio.", font=f_dsc, fill=DIM)

d.text((PAD, 1036), "PEDÍ AYUDA", font=f_lab, fill=WHITE)
d.text((PAD, 1096), "Agua, alimentos, abrigo, medicamentos, traslado.", font=f_dsc, fill=DIM)

# --- por que sirve pedirla desde el mapa -----------------------------
f_s1 = fit(d, "Todo se ve en el mapa: los albergues, quienes donan", REG, 36, MAXW)
d.text((PAD, 1216), "Todo se ve en el mapa: los albergues, quienes donan", font=f_s1, fill=WHITE)
f_s2 = fit(d, "y las autoridades saben a quién llegar.", REG, 36, MAXW)
d.text((PAD, 1268), "y las autoridades saben a quién llegar.", font=f_s2, fill=DIM)

domain_pill(d, PAD, 1380, DOM, 68, 55, 150, 34)

f_small = font(REG, 34)
d.text((PAD, 1566), "Gratis · sin registro · anónimo", font=f_small, fill=DIM)

# El pie va mas arriba que el 10% inferior: en el estado de WhatsApp esa
# franja la tapa la barra de respuesta, y el 911 tiene que quedar visible.
f_foot = font(REG, 28)
d.text((PAD, H - 270), "Iniciativa ciudadana · datos abiertos ·", font=f_foot, fill=FAINT)
d.text((PAD, H - 224), "esto no es un servicio de emergencias:", font=f_foot, fill=FAINT)
d.text((PAD, H - 178), "llamá al 911", font=font(BOLD, 28), fill=GREY)

img.save(os.path.join(OUT, "publicar-historia-1080x1920.png"), optimize=True)
print("vertical OK")
