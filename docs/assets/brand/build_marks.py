#!/usr/bin/env python3
"""The marks of KRILIKD Kernel, KriSUSFS and KRINTEGRITY, drawn to the level of the KriZygisk mark.

usage: python3 build_marks.py [KRISUSFS_ROOT KRINTEGRITY_ROOT]

Writes icon_kernel.svg, icon_krisusfs.svg and icon_krintegrity.svg here. With the two repositories it also
writes the marks where the modules keep them: webroot/icon.svg, webroot/icon.png and docs/store/icon.svg of
KRINTEGRITY. icon.png (192 px) is the picture webroot/config.json names: KsuWebUI, WebUI X and the like show
it in their module list and in shortcuts, and they cannot decode an SVG. Needs Pillow and node with playwright.
Everything that shows a mark is built from these files. After a change, in this order: build_icons.py;
KRILIKD-KERNEL docs/banner/icon_kernel.svg (a copy) and render.sh, KRINTEGRITY docs/store/*.png;
build_module_covers.py for both modules; build_covers.py; build_stack.py, build_brand.py, build_medals.py;
build_social.py and build_github_social.py, whose pictures are copied to the repositories; build_badges.py.

One family: the frame (dark square, halo, emerald hexagon with a gold rim) is taken from icon_krizygisk.svg,
which KriZygisk docs/banner/build_icon.py draws. Inside it stands one lodge symbol per project:
  kernel       a chip with gold legs around a cut emerald, the raised K on it
  krisusfs      the all-seeing eye in front of the radiant triangle; the iris is the group class="iris",
               behind the lids, so the animated cover can make it look around
  krintegrity  a key with an emerald bow in the gate of the Royal Arch, its keystone above
  krizygisk    square and compasses with the double helix (its own repository)
"""
import io
import math
import pathlib
import random
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
INK = "#02160f"
JADE = ("#033527", "#0c8f6a", "#3ee6b0", "#c9ffec", "#ffffff")      # facets of the emerald, dark to light

_src = (HERE / "icon_krizygisk.svg").read_text(encoding="utf-8")
FRAME = _src[:_src.index("  <!-- dark backing")].rstrip() + "\n"
GRADIENTS = {
    "rod": '<linearGradient id="rod" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#7a5118"/><stop offset=".22" stop-color="#e7bf6a"/><stop offset=".38" stop-color="#fffbea"/><stop offset=".58" stop-color="#e0b45c"/><stop offset="1" stop-color="#6b4512"/></linearGradient>',
    "rodV": '<linearGradient id="rodV" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff3cf"/><stop offset=".35" stop-color="#e7bf6a"/><stop offset="1" stop-color="#7a5118"/></linearGradient>',
    "dark": '<linearGradient id="dark" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#0b4334"/><stop offset="1" stop-color="#021a13"/></linearGradient>',
    "white": '<radialGradient id="white" cx="50%" cy="42%" r="62%"><stop offset="0" stop-color="#ffffff"/><stop offset=".55" stop-color="#dff7ee"/><stop offset="1" stop-color="#5fae97"/></radialGradient>',
    "iris": '<radialGradient id="iris" cx="50%" cy="50%" r="50%"><stop offset="0" stop-color="#ffe9a8"/><stop offset=".5" stop-color="#e2ab43"/><stop offset=".86" stop-color="#96601a"/><stop offset="1" stop-color="#3a2207"/></radialGradient>',
    "pearl": '<linearGradient id="pearl" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#ffffff"/><stop offset=".5" stop-color="#d9f7ec"/><stop offset="1" stop-color="#6fc4a9"/></linearGradient>',
}


def icon(*body):
    """The frame with the gradients the drawing uses, the drawing in it."""
    body = "\n".join("  " + b for b in body)
    used = "".join(f"    {g}\n" for k, g in GRADIENTS.items() if f"url(#{k})" in body)
    head = FRAME.replace("  </defs>", used + "  </defs>")
    assert used and head != FRAME
    return f"{head}{body}\n</svg>\n"


def jade(v):
    v = max(0, min(.999, v)) * (len(JADE) - 1)
    a, b, t = JADE[int(v)], JADE[int(v) + 1], v - int(v)
    return "#" + "".join(f"{round(int(a[i:i + 2], 16) * (1 - t) + int(b[i:i + 2], 16) * t):02x}" for i in (1, 3, 5))


def bar(d, w):
    """A gold rod with a dark edge and a light line along it."""
    return (f'<path d="{d}" stroke="#042a1f" stroke-width="{w + 4.5:g}" stroke-opacity=".55"/>'
            f'<path d="{d}" stroke="url(#gold)" stroke-width="{w:g}"/>'
            f'<path d="{d}" stroke="#fff3cf" stroke-width="{w * .24:.1f}" stroke-opacity=".6"/>')


def rods(body):
    return f'<g fill="none" stroke-linecap="round" stroke-linejoin="round">{body}</g>'


def drop(body, move=""):
    return f'<g{move and f" transform={chr(34)}{move}{chr(34)}"} filter="url(#drop)">{body}</g>'


def back(rx, ry, cy=130, op=.5):
    return ("<!-- dark backing for contrast -->\n  "
            f'<ellipse cx="128" cy="{cy}" rx="{rx}" ry="{ry}" fill="#032018" opacity="{op}" filter="url(#soft)"/>')


def polygon(points):
    return "M" + "L".join(f"{x:.1f} {y:.1f}" for x, y in points) + "Z"


def facets(outer, inner, tones):
    """The slanted sides of a cut stone between two outlines, each in its own light."""
    n = len(outer)
    return "".join(f'<path d="{polygon((outer[i], outer[(i + 1) % n], inner[(i + 1) % n], inner[i]))}" fill="{jade(v)}" '
                   'stroke="#d6fff2" stroke-opacity=".3" stroke-width=".8"/>' for i, v in enumerate(tones))


def kernel():
    c, h = 128, 43                       # centre and half the side of the chip
    legs = "".join(f'<g transform="rotate({turn} {c} {c})">'
                   + "".join(f'<rect x="{c + o - 3.6:g}" y="{c - h - 12}" width="7.2" height="16" rx="2.4"/>' for o in (-30, -15, 0, 15, 30))
                   + "</g>" for turn in (0, 90, 180, 270))
    legs = f'<g fill="url(#rod)" stroke="{INK}" stroke-width="1.3">{legs}</g>'
    traces = "".join(bar(d, 2.6) for d in ("M143 73 V64 L128 55 L113 64 V73", "M143 183 V192 L128 201 L113 192 V183"))
    traces += "".join(f'<circle cx="{c}" cy="{y}" r="4.2" fill="url(#gold)" stroke="{INK}" stroke-width="1.3"/><circle cx="{c}" cy="{y}" r="1.6" fill="{INK}"/>' for y in (55, 201))
    plate = f'<rect x="{c - h}" y="{c - h}" width="{2 * h}" height="{2 * h}" rx="13" fill="url(#dark)" '
    body = (plate + f'stroke="{INK}" stroke-width="7"/>' + plate + 'stroke="url(#gold)" stroke-width="4.2"/>'
            f'<path d="M{c - h + 1} {c + 20} V{c - h + 13} A12 12 0 0 1 {c - h + 13} {c - h + 1} H{c + 22}" fill="none" stroke="#fffbea" stroke-width="1.4" stroke-opacity=".8" stroke-linecap="round"/>')
    square = lambda r: ((c - r, c - r), (c + r, c - r), (c + r, c + r), (c - r, c + r))
    b = 24
    body += facets(square(32), square(b), (.66, .34, .16, .46))
    body += (f'<rect x="{c - b}" y="{c - b}" width="{2 * b}" height="{2 * b}" fill="url(#badge)"/>'
             f'<path d="M{c - b} {c - b} H{c + b} L{c - b} {c + b * .55:g} Z" fill="#fff" opacity=".16"/>')
    k = f"M{c - 17} {c - 20} H{c - 6} V{c - 4.5} L{c + 6} {c - 20} H{c + 19} L{c + 4.5} {c - 2.5} L{c + 20} {c + 20} H{c + 7} L{c - 2.6} {c + 5} L{c - 6} {c + 9} V{c + 20} H{c - 17} Z"
    letter = (f'<path d="{k}" transform="translate(2.4 3)" fill="{INK}" opacity=".6"/><path d="{k}" transform="translate(1.1 1.4)" fill="#8a5d1d"/>'
              f'<path d="{k}" fill="url(#pearl)" stroke="url(#gold)" stroke-width="2.4" stroke-linejoin="round" paint-order="stroke"/>'
              f'<path d="M{c - 15.6} {c + 17} V{c - 18.6} H{c - 7.6}" fill="none" stroke="#fff" stroke-width="1.5"/>')
    return icon(back(62, 62), "<!-- traces to the tips of the hexagon, the legs, the chip with its cut emerald, the K -->",
                rods(drop(traces)), drop(legs), drop(body + letter))


def krisusfs():
    ex, ey = 128, 141                    # the eye
    glory = ""
    for i in range(-5, 6):               # rays from behind the triangle, long and short by turns
        a, reach, w = math.radians(i * 14.5), 71 if i % 2 == 0 else 62, .032
        p = lambda r, d: (128 + r * math.sin(a + d), 130 - r * math.cos(a + d))
        glory += polygon((p(40, -w * .6), p(reach, -w), p(reach + 4, 0), p(reach, w), p(40, w * .6)))
    tri = "M128 66 L184 172 H72 Z"
    triangle = (f'<path d="{tri}" fill="url(#dark)" fill-opacity=".86" stroke="{INK}" stroke-opacity=".7" stroke-width="12" stroke-linejoin="round"/>'
                f'<path d="{tri}" fill="none" stroke="url(#gold)" stroke-width="7.5" stroke-linejoin="round"/>'
                '<path d="M129.6 64.4 L184.6 169.9" stroke="#8a5d1d" stroke-width="2" stroke-opacity=".7"/>'
                '<path d="M72.5 170.2 L126.6 66.2" stroke="#fffbea" stroke-width="2" stroke-opacity=".85" stroke-linecap="round"/>'
                '<path d="M76 174 H180" stroke="#7a5118" stroke-width="1.8" stroke-opacity=".8"/>')
    lid = f"M{ex - 46} {ey + 2} C{ex - 26} {ey - 27} {ex + 22} {ey - 29} {ex + 46} {ey} C{ex + 24} {ey + 23} {ex - 22} {ey + 24} {ex - 46} {ey + 2} Z"
    r, rnd, fibres = 20.5, random.Random(7), {}
    for i in range(72):                  # the fibres of the iris, three tones in turn
        a, r0, r1 = 2 * math.pi * i / 72 + rnd.uniform(-.03, .03), 9 + rnd.uniform(0, 2), r - rnd.uniform(1, 6)
        q = lambda s, t: f"{ex + s * math.cos(t):.1f} {ey - 1 + s * math.sin(t):.1f}"
        fibres.setdefault(i % 3, []).append(f"M{q(r0, a)}L{q(r1, a + .05)}")
    iris = (f'<circle cx="{ex}" cy="{ey - 1}" r="{r + 1.6:g}" fill="#2a1804"/><circle cx="{ex}" cy="{ey - 1}" r="{r:g}" fill="url(#iris)"/>'
            + "".join(f'<path d="{"".join(fibres[k])}" stroke="{c}" stroke-opacity="{o}" stroke-width="{w}"/>'
                      for k, (c, o, w) in enumerate((("#fff6d6", .75, .9), ("#6b3f0c", .6, 1.1), ("#ffd977", .7, .9))))
            + f'<circle cx="{ex}" cy="{ey - 1}" r="9" fill="#020c08"/><circle cx="{ex}" cy="{ey - 1}" r="10.4" fill="none" stroke="#fff0bd" stroke-opacity=".45"/>')
    eye = (f'<clipPath id="lids"><path d="{lid}"/></clipPath><path d="{lid}" fill="{INK}" stroke="{INK}" stroke-width="11" stroke-linejoin="round"/>'
           f'<path d="{lid}" fill="url(#white)"/><g clip-path="url(#lids)"><circle cx="{ex + 42}" cy="{ey + 1}" r="4" fill="#e9a78f" opacity=".55"/><g class="iris">{iris}</g>'
           # the shadow of the upper lid and the light on the wet eye stay where they are when the iris moves
           f'<path d="M{ex - 50} {ey - 34} H{ex + 50} V{ey - 6} C{ex + 22} {ey - 22} {ex - 24} {ey - 20} {ex - 50} {ey + 4} Z" fill="#01140d" opacity=".42"/>'
           f'<ellipse cx="{ex + 6.5}" cy="{ey - 8.5}" rx="4.6" ry="3.8" fill="#fff"/><circle cx="{ex - 6}" cy="{ey + 7.5}" r="1.9" fill="#fff" opacity=".7"/></g>'
           f'<path d="{lid}" fill="none" stroke="url(#gold)" stroke-width="5.2" stroke-linejoin="round"/>'
           f'<path d="M{ex - 43} {ey - 1} C{ex - 25} {ey - 26} {ex + 21} {ey - 28} {ex + 42} {ey - 3}" fill="none" stroke="#fffbea" stroke-width="1.5" stroke-opacity=".85" stroke-linecap="round"/>'
           + rods(bar(f"M{ex - 19} {ey - 32} C{ex - 9} {ey - 37} {ex + 8} {ey - 37} {ex + 19} {ey - 32}", 2.6)))
    return icon(back(58, 58, 126, .42), "<!-- the glory, the triangle, the eye -->",
                f'<path d="{glory}" fill="url(#gold)" opacity=".95" filter="url(#drop)"/>', drop(triangle), drop(eye))


def krintegrity():
    arch = "M84 176 V112 A44 44 0 0 1 172 112 V176"
    stone = f'fill="url(#rodV)" stroke="{INK}" stroke-opacity=".5"'
    gate = f'<path d="{arch}Z" fill="url(#dark)" fill-opacity=".78"/>' + rods(bar(arch, 6))
    gate += "".join(f'<rect x="{x - 9}" y="172" width="18" height="8" rx="2" {stone}/><rect x="{x - 7.5}" y="107" width="15" height="6" rx="2" {stone}/>' for x in (84, 172))
    gate += (f'<path d="M118 60 H138 L134.5 78 H121.5 Z" fill="url(#rodV)" stroke="{INK}" stroke-opacity=".6" stroke-width="1.5" stroke-linejoin="round"/>'
             '<path d="M121 62.5 H135" stroke="#fffbea" stroke-width="1.6"/>')
    cy, r = 110, 25                      # the bow of the key
    ring = lambda s: [(128 + s * math.sin(math.radians(60 * i)), cy - s * math.cos(math.radians(60 * i))) for i in range(6)]
    key = f'<rect x="122.8" y="130" width="10.4" height="58" rx="4.5" fill="url(#rod)" stroke="{INK}" stroke-width="1.6"/>'
    key += "".join(f'<rect x="{128 - w / 2:g}" y="{y}" width="{w}" height="{h}" rx="{h / 2:g}" fill="url(#rod)" stroke="{INK}" stroke-width="1.2"/>'
                   for y, w, h in ((134, 19, 6), (142.5, 15.5, 4), (180, 14, 4.5)))
    key += (f'<path d="M133 155 H153 V162 H147 V166.5 H153 V178 H146.5 V173 H141 V178 H133 Z" fill="url(#rodV)" stroke="{INK}" stroke-width="1.6" stroke-linejoin="round"/>'
            '<path d="M134.5 157 H151" stroke="#fffbea" stroke-width="1.5" stroke-linecap="round"/>'
            f'<path d="{polygon(ring(r))}" fill="none" stroke="{INK}" stroke-width="10.5" stroke-linejoin="round"/>'
            f'<path d="{polygon(ring(r))}" fill="{jade(.3)}" stroke="url(#gold)" stroke-width="7" stroke-linejoin="round"/>')
    key += facets(ring(21.2), ring(13), (.62, .36, .22, .16, .40, .74)) + f'<path d="{polygon(ring(13))}" fill="{jade(.40)}"/>'
    b, c, d = (ring(r + 2.2)[i] for i in (4, 5, 0))
    key += (f'<path d="M{b[0]:.1f} {b[1]:.1f}L{c[0]:.1f} {c[1]:.1f}L{d[0]:.1f} {d[1]:.1f}" fill="none" stroke="#fffbea" stroke-opacity=".75" stroke-width="1.4" stroke-linejoin="round" stroke-linecap="round"/>'
            f'<circle cx="128" cy="{cy - 2.5}" r="5.2" fill="#02130e"/><path d="M128 {cy} L123.6 {cy + 10} H132.4 Z" fill="#02130e"/>'
            f'<path d="M123.8 {cy - 5.2} A5.2 5.2 0 0 1 131 {cy - 6.8}" stroke="#ffe9a8" stroke-width="1.3" fill="none" stroke-linecap="round"/>')
    return icon(back(50, 66), "<!-- the gate with its keystone, the key -->", drop(gate),
                drop(key, "translate(128 134) scale(1.07) translate(-128 -135)"))


PNG_SIZE, PNG_ZOOM = 192, 1.2
SHOT = """const { chromium } = require('playwright'); const fs = require('fs'); (async () => {
  const [svg, size, zoom] = process.argv.slice(1); const b = await chromium.launch();
  const p = await b.newPage({ viewport: { width: +size, height: +size } });
  await p.setContent(`<body style="margin:0;background:#03130e;overflow:hidden"><img src="data:image/svg+xml;base64,${fs.readFileSync(svg).toString('base64')}" style="display:block;width:${size}px;height:${size}px;transform:scale(${zoom})"></body>`);
  await p.waitForTimeout(200); process.stdout.write(await p.screenshot()); await b.close(); })();"""


def write_png(svg):
    """webroot/icon.png next to webroot/icon.svg: full-bleed, the apps cut a circle or a tile out of it. The mark is
    drawn PNG_ZOOM larger than in the SVG: in a list the picture is only 40-50 dp wide."""
    from PIL import Image
    shot = subprocess.run(["node", "-e", SHOT, str(svg), str(PNG_SIZE), str(PNG_ZOOM)], check=True, capture_output=True).stdout
    png = svg.with_suffix(".png")
    Image.open(io.BytesIO(shot)).convert("RGB").quantize(256, dither=Image.Dither.FLOYDSTEINBERG).save(png, optimize=True)
    print(png, png.stat().st_size, "bytes")


def main():
    if len(sys.argv) not in (1, 3):
        raise SystemExit(__doc__)
    roots = [pathlib.Path(p).resolve() for p in sys.argv[1:]]
    out = {HERE / "icon_kernel.svg": kernel(), HERE / "icon_krisusfs.svg": krisusfs(), HERE / "icon_krintegrity.svg": krintegrity()}
    if roots:
        out |= {roots[0] / "webroot/icon.svg": krisusfs(), roots[1] / "webroot/icon.svg": krintegrity(), roots[1] / "docs/store/icon.svg": krintegrity()}
    for path, svg in out.items():
        if not path.parent.is_dir():
            raise SystemExit(f"no such directory: {path.parent}")
    for path, svg in out.items():
        path.write_text(svg, encoding="utf-8")
        print(path, len(svg.encode()), "bytes")
    for root in roots:
        write_png(root / "webroot/icon.svg")


if __name__ == "__main__":
    main()
