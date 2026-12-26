#!/bin/sh
# Rebuilds the module card cover /banner2.png (build_card.py) and the README hero docs/assets/banner.png
# (build_banner.py): Chromium render, then a 256-colour palette (PIL).
# usage: sh docs/banner/render.sh [card|readme]        (both without an argument)
# After the hero changed, rebuild the animated README cover: docs/assets/brand/build_covers.py.
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd); ROOT="$HERE/../.."; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$HERE"
if [ "${1:-card}" = card ]; then
  { printf '<body style="margin:0">'; python3 build_card.py; } > "$T/card.html"; node render.js "$T/card.html" "$T/card.png" 1672 941
  python3 -I - "$T/card.png" "$ROOT/banner2.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
# The background fills most of the picture: the saucer and its five lights are counted again when the
# palette is picked, or they turn grey. Pillow dithers only towards a palette it is given.
part = im.crop((1215, 290, 1495, 460)).resize((840, 510))
sheet = Image.new("RGB", (1672, 941 + 510)); sheet.paste(im, (0, 0)); sheet.paste(part, (0, 941))
for i, light in enumerate(("#ff658d", "#ffd166", "#57f1d0", "#63cfff", "#c38aff")):
    sheet.paste(light, (840 + i * 166, 941, 1006 + i * 166, 1451))
palette = sheet.quantize(colors=256, method=Image.Quantize.MEDIANCUT, kmeans=2)
im.quantize(palette=palette, dither=Image.Dither.FLOYDSTEINBERG).save(sys.argv[2], optimize=True)
PY
  ls -l "$ROOT/banner2.png"
fi
if [ "${1:-readme}" = readme ]; then
  python3 build_banner.py > "$T/readme.html"; node render.js "$T/readme.html" "$T/readme.png" 2560 1440
  python3 -I - "$T/readme.png" "$ROOT/docs/assets/banner.png" <<'PY'
import sys
from PIL import Image
Image.open(sys.argv[1]).convert("RGB").quantize(colors=256, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.FLOYDSTEINBERG).save(sys.argv[2], optimize=True)
PY
  ls -l "$ROOT/docs/assets/banner.png"
fi
