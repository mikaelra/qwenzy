# Draws the app icon: the Qwen mark in red and black, in red flames with light-blue edges.
# Usage: python3 fireicon.py qwen.svg icon-1024.png   (qwen.svg from github.com/lobehub/lobe-icons, static-svg/icons/qwen.svg)
import sys, io, numpy as np, cairosvg
from PIL import Image, ImageFilter
svg_path, out = sys.argv[1], sys.argv[2]
S = 1024
rng = np.random.default_rng(7)

def logo_mask(size, color):
    svg = open(svg_path).read().replace('fill="currentColor"', f'fill="{color}"').replace('width="1em"', f'width="{size}"').replace('height="1em"', f'height="{size}"')
    return Image.open(io.BytesIO(cairosvg.svg2png(bytestring=svg.encode()))).convert("RGBA")

def noise(scale, aspect=1.0):
    gw, gh = max(2, int(S / scale)), max(2, int(S / scale / aspect))
    g = Image.fromarray((rng.random((gh, gw)) * 255).astype(np.uint8))
    return np.asarray(g.resize((S, S), Image.BICUBIC), dtype=np.float32) / 255

def fbm(scale, aspect=1.0, octaves=4):
    v, a, t = 0, 1, 0
    for o in range(octaves):
        v = v + a * noise(scale / 2 ** o, aspect); t += a; a *= 0.5
    return v / t

L = 560                                     # logo size
logo = logo_mask(L, "#ffffff")
mask = Image.new("L", (S, S)); off = ((S - L) // 2, (S - L) // 2 + 40)
mask.paste(logo.split()[3], off)
m = np.asarray(mask, dtype=np.float32) / 255

# heat source: a halo around the logo, then smeared upward so it rises like flames
halo = np.asarray(mask.filter(ImageFilter.MaxFilter(81)).filter(ImageFilter.GaussianBlur(34)), dtype=np.float32) / 255
heat = np.zeros_like(halo)
for k in range(0, 420, 3):
    heat = np.maximum(heat, np.roll(halo, -k, axis=0) * (1 - k / 420) ** 1.7)
# a bed of fire along the bottom
yy, xx = np.mgrid[0:S, 0:S].astype(np.float32)

# turbulence: warp sideways and up, then cut into tongues
rise = np.clip(1 - halo, 0, 1)                    # flames sway more the further they are from the logo
dx = (fbm(160, 1.5) - 0.5) * 140 * (0.3 + rise)
dy = (fbm(200, 1.0) - 0.5) * 40
xi = np.clip((xx + dx).round().astype(int), 0, S - 1)
yi = np.clip((yy + dy + 30).round().astype(int), 0, S - 1)
heat = heat[yi, xi]
tongues = fbm(48, 2.2, 4) ** 1.6
f = np.clip(heat * (0.25 + 2.2 * tongues) - 0.42, 0, 1) / 0.58
f = np.clip(f, 0, 1)

# colours: black -> deep red -> red -> hot red-orange core
stops = [(0.0, (0, 0, 0)), (0.12, (60, 0, 0)), (0.35, (150, 6, 4)), (0.6, (225, 22, 12)), (0.85, (245, 38, 22)), (1.0, (255, 80, 55))]
img = np.zeros((S, S, 3), np.float32)
for (a, ca), (b, cb) in zip(stops, stops[1:]):
    t = np.clip((f - a) / (b - a), 0, 1)[..., None]
    sel = ((f >= a) & (f <= b))[..., None]
    img = np.where(sel, np.array(ca) + (np.array(cb) - np.array(ca)) * t, img)

# a little light blue on the outer edges of the flames
edge = np.clip(1 - np.abs(f - 0.05) / 0.05, 0, 1) * np.clip((fbm(60, 2.0, 3) - 0.45) * 6, 0, 1)
blue = np.array((140, 204, 255), np.float32)
img = img * (1 - 0.8 * edge[..., None]) + blue * 0.8 * edge[..., None]

# the logo: red with a black outline so it stands out from the fire
outline = np.asarray(mask.filter(ImageFilter.MaxFilter(17)).filter(ImageFilter.GaussianBlur(3)), dtype=np.float32)[..., None] / 255
img = img * (1 - outline)
grad = np.clip((yy - off[1]) / L, 0, 1)[..., None]
red = np.array((235, 28, 22)) * (1 - grad) + np.array((165, 8, 8)) * grad
img = img * (1 - m[..., None]) + red * m[..., None]

Image.fromarray(np.clip(img, 0, 255).astype(np.uint8)).save(out)
