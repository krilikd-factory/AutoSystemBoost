#!/usr/bin/env python3
"""The PNG icons of the kit, made from the marks.

usage: python3 build_icons.py [KRIZYGISK_ROOT]     (run from this directory)

Renders icon_kernel.svg, icon_krisusfs.svg, icon_krizygisk.svg and icon_krintegrity.svg to 256 px PNGs with
the rounded corners of icon_asb.png (its alpha channel), so the five icons are tiles of one size and one
corner radius. With KRIZYGISK_ROOT its module/src/webroot/icon.svg is copied here first; the other three
marks are drawn by build_marks.py.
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
    if len(sys.argv) not in (1, 2):
        raise SystemExit(__doc__)
    if len(sys.argv) == 2:
        shutil.copyfile(pathlib.Path(sys.argv[1]) / "module/src/webroot/icon.svg", HERE / "icon_krizygisk.svg")
    corners = Image.open(HERE / "icon_asb.png").convert("RGBA").split()[3]
    assert corners.size == (SIZE, SIZE)
    with tempfile.TemporaryDirectory() as tmp:
        for key in ("kernel", "krisusfs", "krizygisk", "krintegrity"):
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
