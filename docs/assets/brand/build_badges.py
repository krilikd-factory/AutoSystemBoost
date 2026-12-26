#!/usr/bin/env python3
"""The marks on the project badges (shields.io, logo=data:...) of the READMEs.

usage: python3 build_badges.py REPO_ROOT ...       (after build_icons.py)

In README.md and docs/README.ru.md of every root the logo of a badge named after one of the four projects
with a mark is replaced by that mark: icon_<key>.svg without its dark square and halo, cropped to the hexagon, a
64 px PNG in as many colours as keep the whole address under LIMIT characters - the image proxy of GitHub
and shields.io take no longer ones safely. Nothing else in a README is touched.
Needs Pillow and node with playwright (Chromium).
"""
import base64
import io
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import urllib.parse

from PIL import Image

from projects import module_mark

HERE = pathlib.Path(__file__).resolve().parent
SIZE, LIMIT = 64, 2700
BADGES = {"KRILIKD_Kernel": "kernel", "KriSUSFS": "krisusfs", "KriZygisk": "krizygisk", "KRINTEGRITY": "krintegrity"}
HALO = re.compile(r'<circle [^>]*fill="url\(#mk-halo\)"[^>]*/>')      # its soft light would eat the colours of a small picture
SHOT = """const { chromium } = require('playwright'); (async () => { const [jobs, n] = JSON.parse(process.argv[1]);
  const b = await chromium.launch(); const p = await b.newPage({ viewport: { width: n, height: n } });
  for (const [html, png] of jobs) { await p.goto('file://' + html); await p.screenshot({ path: png, omitBackground: true }); }
  await b.close(); })();"""


def encode(im):
    for colours in range(96, 15, -4):
        buf = io.BytesIO()
        im.quantize(colors=colours, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE).save(buf, "PNG", optimize=True)
        uri = "data:image/png;base64," + urllib.parse.quote(base64.b64encode(buf.getvalue()).decode(), safe="")
        if len(uri) <= LIMIT:
            return uri, colours
    raise SystemExit("the mark does not fit a badge")


def logos():
    out = {}
    with tempfile.TemporaryDirectory() as tmp:
        jobs = []
        for key in BADGES.values():
            html = pathlib.Path(tmp) / f"{key}.html"
            html.write_text(f'<body style="margin:0"><svg width="{SIZE}" height="{SIZE}" viewBox="40 40 176 176" style="display:block">'
                            f'{HALO.sub("", module_mark(HERE / f"icon_{key}.svg"))}</svg>', encoding="utf-8")
            jobs.append((str(html), str(html.with_suffix(".png"))))
        subprocess.run(["node", "-e", SHOT, json.dumps([jobs, SIZE])], check=True)
        for key, (_, png) in zip(BADGES.values(), jobs):
            out[key], colours = encode(Image.open(png).convert("RGBA"))
            print(f"{key}: {colours} colours, {len(out[key])} characters")
    return out


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    logo = logos()
    for root in sys.argv[1:]:
        for path in (pathlib.Path(root) / "README.md", pathlib.Path(root) / "docs/README.ru.md"):
            text, n = re.subn(r"(img\.shields\.io/badge/(" + "|".join(BADGES) + r")-[^\"\s)]*?[?&]logo=)data[^&\"\s)]+",
                              lambda m: m.group(1) + logo[BADGES[m.group(2)]], path.read_text(encoding="utf-8"))
            path.write_text(text, encoding="utf-8")
            print(path, n, "badges")


if __name__ == "__main__":
    main()
