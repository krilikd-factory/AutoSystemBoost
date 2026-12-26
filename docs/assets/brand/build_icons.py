#!/usr/bin/env python3
"""Kit icons of KRINTEGRITY and KriSUFS, made from the modules' own marks.

usage: python3 build_icons.py [KRINTEGRITY_ROOT KRISUFS_ROOT]     (run from this directory)

The mark of each module is its webroot/icon.svg: an emerald hexagon with a gold rim, a gold key
(KRINTEGRITY) or the gold eye in front of a triangle (KriSUFS), on its own dark square. The file
is copied here byte for byte (icon_krintegrity.svg, icon_krisufs.svg) and rendered to a 256 px
PNG; nothing in the drawing is touched. The PNG gets the rounded corners of icon_krizygisk.png
(its alpha channel), so the five icons are tiles of one size and one corner radius.
Without arguments the SVG copies already in this directory are rendered again.
Needs Pillow and node with playwright (Chromium).
"""
import pathlib
import shutil
import subprocess
import sys
import tempfile

from PIL import Image

HERE = pathlib.Path(__file__).resolve().parent
SIZE = 256
SHOT = r"""
const { chromium } = require('playwright'); const fs = require('fs');
(async () => {
  const [svg, out, size] = process.argv.slice(1);
  const b = await chromium.launch();
  const p = await b.newPage({ viewport: { width: +size, height: +size }, deviceScaleFactor: 1 });
  const uri = 'data:image/svg+xml;base64,' + fs.readFileSync(svg).toString('base64');
  await p.setContent(`<body style="margin:0;background:#03130e"><img src="${uri}" style="display:block;width:${size}px;height:${size}px"></body>`);
  await p.waitForTimeout(200); await p.screenshot({ path: out }); await b.close();
})();"""


def main():
    if len(sys.argv) not in (1, 3):
        raise SystemExit(__doc__)
    if len(sys.argv) == 3:
        for key, root in zip(("krintegrity", "krisufs"), sys.argv[1:]):
            shutil.copyfile(pathlib.Path(root) / "webroot" / "icon.svg", HERE / f"icon_{key}.svg")
    corners = Image.open(HERE / "icon_krizygisk.png").convert("RGBA").split()[3]
    assert corners.size == (SIZE, SIZE)
    with tempfile.TemporaryDirectory() as tmp:
        for key in ("krintegrity", "krisufs"):
            shot = pathlib.Path(tmp) / f"{key}.png"
            subprocess.run(["node", "-e", SHOT, str(HERE / f"icon_{key}.svg"), str(shot), str(SIZE)], check=True)
            im = Image.open(shot).convert("RGBA")
            im.putalpha(corners)
            # transparent pixels carry no colour, so the file packs better
            px = im.load()
            for y in range(SIZE):
                for x in range(SIZE):
                    if px[x, y][3] == 0:
                        px[x, y] = (0, 0, 0, 0)
            out = HERE / f"icon_{key}.png"
            im.save(out, optimize=True)
            print(out.name, f"{SIZE}x{SIZE}", out.stat().st_size // 1024, "KB")


if __name__ == "__main__":
    main()
