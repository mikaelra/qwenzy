# Draws the app icon: the Qwen mark in red on black, Noto's fire emoji in its middle, a tiny light-blue shadow.
# Usage: python3 emojiicon.py qwen.svg fire.svg icon-1024.png
#   qwen.svg: github.com/lobehub/lobe-icons, packages/static-svg/icons/qwen.svg (the Qwen mark is Alibaba's trademark)
#   fire.svg: github.com/googlefonts/noto-emoji, 2D/svg/emoji_u1f525.svg (Apache 2.0)
import sys, io, cairosvg, numpy as np
from PIL import Image
logo_svg, fire_svg, out = sys.argv[1:4]
S, L = 2048, 1500
RED, BLUE = (226, 30, 22), (140, 204, 255)
SHADOW = (10, 10)                 # offset in px at 2048 (5 px in the final 1024 icon): down and to the right
FIRE = float(sys.argv[4]) if len(sys.argv) > 4 else 0.27     # emoji size as a share of the logo

svg = open(logo_svg).read().replace('fill="currentColor"', 'fill="#fff"').replace('width="1em"', f'width="{L}"').replace('height="1em"', f'height="{L}"')
logo = Image.open(io.BytesIO(cairosvg.svg2png(bytestring=svg.encode()))).convert("RGBA").split()[3]
lm = Image.new("L", (S, S)); lm.paste(logo, ((S - L)//2, (S - L)//2))
# centre the mark itself (its drawing isn't centred in its own box)
ys, xs = np.nonzero(np.asarray(lm) > 127)
dx, dy = (xs.min() + xs.max()) / 2 - S/2, (ys.min() + ys.max()) / 2 - S/2
lm = lm.transform((S, S), Image.AFFINE, (1, 0, dx, 0, 1, dy))
ys, xs = np.nonzero(np.asarray(lm) > 127)
cx, cy = xs.mean(), ys.mean()     # the middle of the mark, inside its triangle

img = Image.new("RGB", (S, S), (0, 0, 0))
img.paste(BLUE, mask=lm.transform((S, S), Image.AFFINE, (1, 0, -SHADOW[0], 0, 1, -SHADOW[1])))
img.paste(RED, mask=lm)
F = int(L * FIRE)
fire = Image.open(io.BytesIO(cairosvg.svg2png(url=fire_svg, output_width=F, output_height=F))).convert("RGBA")
img.paste(fire, (int(cx - F/2), int(cy - F/2)), fire)
img.resize((1024, 1024), Image.LANCZOS).save(out)
