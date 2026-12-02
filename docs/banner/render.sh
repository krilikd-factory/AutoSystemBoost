#!/bin/sh
# Rebuilds banner2.png (module card) and docs/assets/banner.png (README) from build_banner.py:
# Chromium render, then a 256-colour octree palette (keeps the saucer lights) with Floyd-Steinberg dithering (PIL).
# usage: sh docs/banner/render.sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd); ROOT="$HERE/../.."; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$HERE"
python3 build_banner.py card > "$T/card.html"; node render.js "$T/card.html" "$T/card.png" 1672 941
python3 build_banner.py readme > "$T/readme.html"; node render.js "$T/readme.html" "$T/readme.png" 2560 1440
python3 -I - "$T/card.png" "$ROOT/banner2.png" "$T/readme.png" "$ROOT/docs/assets/banner.png" <<'PY'
import sys
from PIL import Image
for src, dst in ((sys.argv[1], sys.argv[2]), (sys.argv[3], sys.argv[4])):
    Image.open(src).convert("RGB").quantize(colors=256, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.FLOYDSTEINBERG).save(dst, optimize=True)
PY
ls -l "$ROOT/banner2.png" "$ROOT/docs/assets/banner.png"
