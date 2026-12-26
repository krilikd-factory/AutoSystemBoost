#!/usr/bin/env python3
"""Animated README covers and the "one system" link row of the KRILIKD Factory projects.

usage: python3 build_covers.py ASB_ROOT KRIZYGISK_ROOT KERNEL_ROOT      (run from this directory)
       python3 build_covers.py --row KEY OUT_DIR [--attached]            (the link row alone)

Each cover is the project's own banner (docs/assets/banner.png; KriZygisk: docs/assets/banner-post.png,
the Telegram release banner with the feature pills, written to readme-cover.svg; not the module
card cover banner.png) with light that moves over it. Under it goes one shared strip, "one system":
the five projects as cards in the order of the layers on the phone (projects.py) - KRILIKD Kernel,
KriSUSFS, KriZygisk, KRINTEGRITY, AutoSystemBoost - joined by running arrows, and AutoSystemBoost's
path back to the kernel (wakeup blocker, Re-Kernel, SDP 900), with the project of that README lit.
Writes docs/assets/readme-banner.svg (the banner) and docs/assets/readme-stack-1..5.svg (the strip,
cut into five equal tiles, one per project) in each repository. Links inside an SVG shown through
<img> do nothing on GitHub and image maps are stripped, so the README puts the five tiles side by
side, each 20% wide and wrapped in a link to its project: a tap on a card opens that repository.
The markup of the row is printed.
The README gives every piece align="top" (vertical-align: top): without it each image line keeps
room for text descenders and a gap opens between the banner and the strip. The banner has only its
top corners rounded and the strip only its bottom ones, so the six images read as one cover.

--row writes only the five tiles for project KEY (kernel, krisusfs, krizygisk, krintegrity, asb)
into OUT_DIR: for a repository that keeps its own banner. The strip then stands alone, all four
corners rounded; with --attached it has square top corners and joins a banner of this generator
above it. The covers of KRINTEGRITY and KriSUSFS are built with their strips by build_module_covers.py.
Rename the files when the design changes: GitHub's image proxy may keep serving an old file
(the three-card strip was readme-link-1..3.svg).

GitHub shows README SVGs through <img>: no scripts and no other files, so the banner and the
icons are embedded as data URIs; motion is CSS keyframes and SMIL, both of which work there.
The light follows the banner's own bright pixels (a luminance mask of the picture), so it runs
along the letters, the DNA, the circuit traces and the beam without hand-drawn shapes.
"""
import base64
import io
import sys
from pathlib import Path

from PIL import Image

from projects import NAMES_EN, ORDER, PROJECTS

W, H_BANNER = 1672, 941
N = len(ORDER)
TILE_W = W / N
CARD_W, CARD_H = 296, 172
CARD_Y = H_BANNER + 54
RET_Y = CARD_Y + CARD_H + 40          # ASB's path back to the kernel, under the cards
H = RET_Y + 46
H_RAIL = H - H_BANNER
FONT = "'Segoe UI', Roboto, Helvetica, Arial, sans-serif"
HERE = Path(__file__).resolve().parent


def jpeg_uri(path, size, quality=80, bg=(4, 20, 15)):
    im = Image.open(path).convert("RGBA").resize(size, Image.LANCZOS)
    flat = Image.new("RGB", im.size, bg)
    flat.paste(im, mask=im.split()[3])
    buf = io.BytesIO()
    flat.save(buf, "JPEG", quality=quality, optimize=True, progressive=True, subsampling=0)
    return f"data:image/jpeg;base64,{base64.b64encode(buf.getvalue()).decode()}"


ICONS = {k: jpeg_uri(HERE / PROJECTS[k]["icon"], (160, 160), 86) for k in ORDER}

SUBS = {"kernel": "GKI · KernelSU-Next · SUSFS", "krisusfs": "SUSFS root hiding", "krizygisk": "Zygisk + ZN API · hiding",
        "krintegrity": "Play Integrity · TEE", "asb": "Smart mode · DSP · thermal"}
NODES = tuple((k, TILE_W / 2 + i * TILE_W, PROJECTS[k]["name"], SUBS[k]) for i, k in enumerate(ORDER))  # key, centre x, name, line


def defs(banner_uri):
    return f"""
  <defs>
    <clipPath id="frame"><rect width="{W}" height="{H_BANNER + 80}" rx="28"/></clipPath>
    <clipPath id="railframe"><rect y="{H_BANNER - 80}" width="{W}" height="{H_RAIL + 80}" rx="28"/></clipPath>
    <clipPath id="railalone"><rect y="{H_BANNER}" width="{W}" height="{H_RAIL}" rx="28"/></clipPath>
    {banner_uri and f'<image id="art" href="{banner_uri}" width="{W}" height="{H_BANNER}" preserveAspectRatio="xMidYMid slice"/>' or ''}
    <!-- bright parts of the banner (letters, strands, traces, glass) become the mask for the light -->
    <filter id="bright" x="0" y="0" width="100%" height="100%" color-interpolation-filters="sRGB">
      <feColorMatrix type="matrix" values=".75 1.5 .25 0 -.62  .75 1.5 .25 0 -.62  .75 1.5 .25 0 -.62  0 0 0 1 0"/>
    </filter>
    <mask id="hi" maskUnits="userSpaceOnUse" x="0" y="0" width="{W}" height="{H_BANNER}">
      <use href="#art" filter="url(#bright)"/>
    </mask>
    <linearGradient id="band" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#fff" stop-opacity="0"/>
      <stop offset=".5" stop-color="#f0fff9" stop-opacity=".95"/>
      <stop offset="1" stop-color="#fff" stop-opacity="0"/>
    </linearGradient>
    <linearGradient id="bandv" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#a7f3d0" stop-opacity="0"/>
      <stop offset=".5" stop-color="#d1fae5" stop-opacity=".9"/>
      <stop offset="1" stop-color="#a7f3d0" stop-opacity="0"/>
    </linearGradient>
    <radialGradient id="dot"><stop offset="0" stop-color="#f0fff9"/><stop offset=".35" stop-color="#6ee7b7"/>
      <stop offset="1" stop-color="#10b981" stop-opacity="0"/></radialGradient>
    <linearGradient id="rail" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#03120d"/><stop offset="1" stop-color="#020a08"/>
    </linearGradient>
    <linearGradient id="card" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#0e2f26"/><stop offset="1" stop-color="#071a15"/>
    </linearGradient>
    <linearGradient id="seam" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#34d399" stop-opacity="0"/><stop offset=".5" stop-color="#34d399" stop-opacity=".75"/>
      <stop offset="1" stop-color="#34d399" stop-opacity="0"/>
    </linearGradient>
    <filter id="glow" x="-50%" y="-50%" width="200%" height="200%">
      <feGaussianBlur stdDeviation="6" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge>
    </filter>
    <filter id="blur"><feGaussianBlur stdDeviation="14"/></filter>
    <clipPath id="icon"><rect width="84" height="84" rx="20"/></clipPath>
  </defs>"""


STYLE = f"""
  <style>
    .t {{ font-family: {FONT}; fill: #ecfdf5; }}
    .name {{ font-size: 27px; font-weight: 800; }}
    .sub {{ font-size: 18px; fill: #9fd8c2; }}
    .lbl {{ font-size: 19px; font-weight: 700; fill: #6ee7b7; letter-spacing: .3px; }}
    .cap {{ font-size: 16px; font-weight: 700; fill: #6ee7b7; letter-spacing: 3px; }}
    .flow {{ stroke-dasharray: 8 10; animation: flow 1.4s linear infinite; }}
    @keyframes flow {{ to {{ stroke-dashoffset: -36; }} }}
    .sweep {{ animation: sweep 6s cubic-bezier(.45,0,.25,1) infinite; }}
    @keyframes sweep {{ 0% {{ transform: translateX(-900px); }} 55%, 100% {{ transform: translateX(1900px); }} }}
    .stream {{ animation: stream 5s linear infinite; }}
    @keyframes stream {{ from {{ transform: translateX(-500px); }} to {{ transform: translateX(2100px); }} }}
    .pulse {{ animation: pulse 2.6s ease-in-out infinite; transform-box: fill-box; transform-origin: center; }}
    @keyframes pulse {{ 0%, 100% {{ opacity: .25; transform: scale(1); }} 50% {{ opacity: .9; transform: scale(1.04); }} }}
    .blink {{ animation: blink 2.5s ease-in-out infinite; }}
    @keyframes blink {{ 0%, 100% {{ opacity: 0; }} 40% {{ opacity: .85; }} 70% {{ opacity: .1; }} }}
    .rise {{ animation: rise 7s linear infinite; }}
    @keyframes rise {{ from {{ transform: translateY(0); opacity: 0; }} 15% {{ opacity: .9; }} to {{ transform: translateY(-420px); opacity: 0; }} }}
    .ring {{ animation: ring 3.6s ease-out infinite; transform-box: fill-box; transform-origin: center; }}
    @keyframes ring {{ from {{ transform: scale(.55); opacity: .9; }} to {{ transform: scale(1.35); opacity: 0; }} }}
    .wave {{ animation: wave 3.6s ease-out infinite; transform-box: fill-box; transform-origin: center; }}   /* a ring that never crosses the mark */
    @keyframes wave {{ from {{ transform: scale(1.02); opacity: .9; }} to {{ transform: scale(1.5); opacity: 0; }} }}
    .halo {{ animation: halo 2.4s ease-in-out infinite; }}
    @keyframes halo {{ 0%, 100% {{ opacity: .35; }} 50% {{ opacity: 1; }} }}
    @media (prefers-reduced-motion: reduce) {{ * {{ animation: none !important; }} }}
  </style>"""


def title_sweep(x, y, w, h, delay=0):
    """A band of light that crosses the title from left to right (only its bright letters)."""
    return (f'<g mask="url(#hi)"><g clip-path="url(#clipT{x})"><rect class="sweep" style="animation-delay:{delay}s" '
            f'x="{x}" y="{y - 40}" width="260" height="{h + 80}" fill="url(#band)" transform="skewX(-18)"/></g></g>'
            f'<clipPath id="clipT{x}"><rect x="{x}" y="{y}" width="{w}" height="{h}"/></clipPath>')


def motion_dot(path, dur, begin=0, r=9):
    return (f'<circle r="{r}" fill="url(#dot)" filter="url(#glow)" opacity="0">'
            f'<animateMotion dur="{dur}s" begin="{begin}s" repeatCount="indefinite" path="{path}"/>'
            f'<animate attributeName="opacity" values="0;1;1;0" keyTimes="0;.1;.85;1" dur="{dur}s" begin="{begin}s" '
            f'repeatCount="indefinite"/></circle>')


def hexagon(cx, cy, height):
    """The outline of a project's mark (153x173 in its own units), `height` px high."""
    h, w = height / 2, height / 2 * 153 / 173
    return (f"M{cx} {cy - h:.1f} L{cx + w:.1f} {cy - h / 2:.1f} V{cy + h / 2:.1f} L{cx} {cy + h:.1f} "
            f"L{cx - w:.1f} {cy + h / 2:.1f} V{cy - h / 2:.1f} Z")


def krizygisk_fx():
    # The cover is the Telegram release banner (docs/assets/banner-post.png: helix and icon raised,
    # six feature pills a side), so the light keeps to the title, the helix and the icon and the
    # particles to the free space between the pills.
    out = [title_sweep(440, 75, 800, 190), title_sweep(540, 250, 600, 60, 1.2)]
    # signal travelling along the double helix (lights the strands and the rungs it passes)
    out.append('<g mask="url(#hi)"><rect class="stream" x="0" y="435" width="340" height="300" fill="url(#band)"/>'
               '<rect class="stream" style="animation-delay:-2.5s" x="0" y="435" width="340" height="300" fill="url(#band)" opacity=".7"/></g>')
    # the icon breathes
    out.append(f'<path class="halo" d="{hexagon(840, 585, 276)}" fill="none" stroke="#5eead4" '
               'stroke-width="5" stroke-linejoin="round" filter="url(#glow)"/>')
    out.append(f'<path class="wave" d="{hexagon(840, 585, 272)}" fill="none" stroke="#34d399" stroke-width="3" stroke-linejoin="round"/>')
    out.append('<circle class="wave" style="animation-delay:-1.8s" cx="840" cy="585" r="175" fill="none" stroke="#34d399" stroke-width="2"/>')
    out += particles(((560, 860), (300, 880), (840, 890), (1120, 860), (1380, 880), (640, 330)))
    return "\n".join(out)


def kernel_fx():
    out = [title_sweep(520, 55, 640, 190)]
    # a pulse leaves the chip and runs out along the circuit traces
    out.append('<g mask="url(#hi)"><circle cx="836" cy="565" r="150" fill="none" stroke="#d1fae5" stroke-width="46" '
               'filter="url(#blur)"><animate attributeName="r" values="150;760" dur="3.2s" repeatCount="indefinite"/>'
               '<animate attributeName="stroke-opacity" values="1;0" dur="3.2s" repeatCount="indefinite"/></circle></g>')
    # the mark glows
    out.append(f'<path class="halo" d="{hexagon(836, 565, 352)}" fill="none" stroke="#6ee7b7" '
               'stroke-width="5" stroke-linejoin="round" filter="url(#glow)"/>')
    # signals on the top and bottom traces, into the slanted edges of the hexagon
    for i, x in enumerate((768, 802, 836, 870, 904)):
        edge = 172 - abs(x - 836) * 172 / 2 / 152
        out.append(motion_dot(f"M{x} 300 L{x} {565 - edge - 8:.0f}", 1.8, i * .35, 7))
        out.append(motion_dot(f"M{x} 830 L{x} {565 + edge + 8:.0f}", 1.8, .9 + i * .35, 7))
    out += particles(((120, 880), (560, 860), (1130, 880), (1500, 880), (260, 560), (1420, 570)))
    return "\n".join(out)


def asb_fx():
    out = [title_sweep(300, 60, 1080, 175)]
    # running lights on the saucer
    for i, (x, y, c) in enumerate(((618, 547, "#fb7185"), (726, 570, "#fcd34d"), (835, 576, "#5eead4"),
                                   (944, 570, "#7dd3fc"), (1052, 547, "#c4b5fd"))):
        out.append(f'<circle class="blink" style="animation-delay:{i * .5}s;mix-blend-mode:screen" cx="{x}" cy="{y}" '
                   f'r="24" fill="{c}" filter="url(#glow)"/>')
    # the beam scans down to the phone, rings spread on the pad
    out.append('<clipPath id="beam"><path d="M756 640 L916 640 L986 850 L686 850 Z"/></clipPath>'
               '<g clip-path="url(#beam)"><rect x="680" y="560" width="320" height="90" fill="url(#bandv)" opacity=".55">'
               '<animate attributeName="y" values="560;850" dur="2.4s" repeatCount="indefinite"/></rect></g>')
    for i in range(3):
        out.append(f'<ellipse class="ring" style="animation-delay:{i * 1.2}s" cx="836" cy="850" rx="300" ry="46" '
                   'fill="none" stroke="#5eead4" stroke-width="3"/>')
    out.append('<g mask="url(#hi)"><rect x="540" y="280" width="600" height="420" fill="#d1fae5">'
               '<animate attributeName="opacity" values="0;.22;0" dur="4s" repeatCount="indefinite"/></rect></g>')
    out += particles(((240, 470), (470, 900), (1210, 900), (1450, 470), (700, 280), (980, 280)))
    return "\n".join(out)


def particles(points):
    return [f'<circle class="rise" style="animation-delay:{-i * 1.1:.1f}s" cx="{x}" cy="{y}" r="3.2" fill="#6ee7b7" '
            'filter="url(#glow)"/>' for i, (x, y) in enumerate(points)]


def rail(current, alone=False, tile=None):
    """The strip. tile: draw only that card's icon (the other cards lie outside that tile)."""
    out = [f'<rect y="{H_BANNER}" width="{W}" height="{H - H_BANNER}" fill="url(#rail)"/>']
    if not alone:
        out += [f'<rect y="{H_BANNER}" width="{W}" height="2" fill="url(#seam)"/>',
                motion_dot(f"M0 {H_BANNER + 1} L{W} {H_BANNER + 1}", 4.5, 0, 8)]
    out.append(f'<text class="t cap" x="{W / 2}" y="{H_BANNER + 34}" text-anchor="middle">ONE SYSTEM · ОДНА СИСТЕМА</text>')
    xs = {k: x for k, x, *_ in NODES}
    link_y = CARD_Y + CARD_H / 2
    # the layers in their order: an arrow from each card to the next
    for i in range(N - 1):
        a, b = xs[ORDER[i]] + CARD_W / 2, xs[ORDER[i + 1]] - CARD_W / 2
        path = f"M{a + 4:.1f} {link_y} L{b - 9:.1f} {link_y}"
        out.append(f'<path d="{path}" stroke="#34d399" stroke-width="3" fill="none" class="flow"/>')
        out.append(f'<path d="M{b - 14:.1f} {link_y - 7} l10 7 l-10 7" stroke="#34d399" stroke-width="3" '
                   'fill="none" stroke-linecap="round" stroke-linejoin="round"/>')
        out.append(motion_dot(path, 1.2, i * .3, 7))
    # AutoSystemBoost -> kernel, under the cards
    back = (f"M{xs['asb']:.1f} {CARD_Y + CARD_H + 4} L{xs['asb']:.1f} {RET_Y} L{xs['kernel']:.1f} {RET_Y} "
            f"L{xs['kernel']:.1f} {CARD_Y + CARD_H + 10}")
    out.append(f'<path d="{back}" stroke="#34d399" stroke-opacity=".8" stroke-width="3" fill="none" class="flow"/>')
    out.append(f'<path d="M{xs["kernel"] - 7:.1f} {CARD_Y + CARD_H + 16} l7 -10 l7 10" stroke="#34d399" stroke-width="3" '
               'fill="none" stroke-linecap="round" stroke-linejoin="round"/>')
    out.append(motion_dot(back, 3.6, .4))
    pill = "wakeup blocker · Re-Kernel · SDP 900 mA"
    out.append(f'<rect x="{W / 2 - 250}" y="{RET_Y - 21}" width="500" height="42" rx="21" fill="#071a15" stroke="#34d399" '
               'stroke-opacity=".7" stroke-width="2"/>')
    out.append(f'<text class="t lbl" x="{W / 2}" y="{RET_Y + 7}" text-anchor="middle">{pill}</text>')
    for key, x, name, sub in NODES:
        on = key == current
        x0 = x - CARD_W / 2
        if on:
            out.append(f'<rect class="halo" x="{x0 - 6:.1f}" y="{CARD_Y - 6}" width="{CARD_W + 12}" height="{CARD_H + 12}" '
                       'rx="26" fill="none" stroke="#5eead4" stroke-width="4" filter="url(#glow)"/>')
        out.append(f'<rect x="{x0:.1f}" y="{CARD_Y}" width="{CARD_W}" height="{CARD_H}" rx="22" fill="url(#card)" '
                   f'stroke="{"#6ee7b7" if on else "#1f5a48"}" stroke-width="{3 if on else 2}"/>')
        if tile is None or ORDER[tile] == key:
            out.append(f'<g transform="translate({x - 42:.1f} {CARD_Y + 16})"><g clip-path="url(#icon)">'
                       f'<image href="{ICONS[key]}" x="-10" y="-10" width="104" height="104"/></g></g>')
        out.append(f'<text class="t name" x="{x:.1f}" y="{CARD_Y + 131}" text-anchor="middle"{" fill=\"#a7f3d0\"" if on else ""}>{name}</text>')
        out.append(f'<text class="t sub" x="{x:.1f}" y="{CARD_Y + 157}" text-anchor="middle">{sub}</text>')
        if not on:  # "opens another repository"
            ax, ay = x0 + CARD_W - 34, CARD_Y + 18
            out.append(f'<path d="M{ax:.1f} {ay + 16} l14 -14 m-9 0 h9 v9" stroke="#6ee7b7" stroke-opacity=".75" '
                       'stroke-width="3" fill="none" stroke-linecap="round" stroke-linejoin="round"/>')
        if on:
            out.append(f'<circle cx="{x0 + CARD_W - 26:.1f}" cy="{CARD_Y + 26}" r="7" fill="#34d399" filter="url(#glow)">'
                       '<animate attributeName="opacity" values="1;.25;1" dur="1.6s" repeatCount="indefinite"/></circle>')
    return "\n".join(out)


def cover(banner, current, fx, label):
    uri = jpeg_uri(banner, (W, H_BANNER), 82)
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H_BANNER}" viewBox="0 0 {W} {H_BANNER}" role="img" aria-label="{label}">
  <!-- generated by AutoSystemBoost docs/assets/brand/build_covers.py; edit the script, not this file -->{defs(uri)}{STYLE}
  <g clip-path="url(#frame)">
    <use href="#art"/>
    {fx}
  </g>
  <rect x="1" y="1" width="{W - 2}" height="{H_BANNER + 80}" rx="27" fill="none" stroke="#34d399" stroke-opacity=".28" stroke-width="2"/>
</svg>
"""


def rail_tile(current, i, alone=False):
    """One fifth of the strip: the whole strip is drawn, the viewBox shows tile i (0..4)."""
    key, _, name, _ = NODES[i]
    frame = (f'<rect x="1" y="{H_BANNER + 1}" width="{W - 2}" height="{H_RAIL - 2}" rx="27"' if alone else
             f'<rect x="1" y="{H_BANNER - 80}" width="{W - 2}" height="{H_RAIL + 79}" rx="27"')
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{TILE_W:.2f}" height="{H_RAIL}" viewBox="{i * TILE_W:.2f} {H_BANNER} {TILE_W:.2f} {H_RAIL}" role="img" aria-label="{name}: open the repository">
  <!-- generated by AutoSystemBoost docs/assets/brand/build_covers.py; edit the script, not this file -->{defs("")}{STYLE}
  <g clip-path="url(#{"railalone" if alone else "railframe"})">
    {rail(current, alone, i)}
  </g>
  {frame} fill="none" stroke="#34d399" stroke-opacity=".28" stroke-width="2"/>
</svg>
"""


def write_row(current, outdir, alone=False, src="docs/assets"):
    """The five tiles of the strip for one project; returns the README markup of the row."""
    outdir.mkdir(parents=True, exist_ok=True)
    cells = []
    for i, key in enumerate(ORDER):
        tile = outdir / f"readme-stack-{i + 1}.svg"
        tile.write_text(rail_tile(current, i, alone), encoding="utf-8")
        print(f"{tile}: {tile.stat().st_size // 1024} KB")
        cells.append(f'<a href="{PROJECTS[key]["repo"]}"><img src="{src}/{tile.name}" alt="{PROJECTS[key]["name"]}" '
                     f'width="{100 / N:g}%" align="top"></a>')
    return "".join(cells)


SYSTEM = "one system of five: " + NAMES_EN


def main():
    args = sys.argv[1:]
    if args[:1] == ["--row"] and len(args) in (3, 4) and args[1] in ORDER and args[3:] in ([], ["--attached"]):
        print(write_row(args[1], Path(args[2]).resolve(), alone=not args[3:]))
        return
    if len(args) != 3:
        raise SystemExit(__doc__)
    asb, kz, kernel = (Path(p).resolve() for p in args)
    jobs = ((asb / "docs/assets/banner.png", asb / "docs/assets/readme-banner.svg", "asb", asb_fx(),
             "AutoSystemBoost for OnePlus: " + SYSTEM),
            (kz / "docs/assets/banner-post.png", kz / "docs/assets/readme-cover.svg", "krizygisk", krizygisk_fx(),
             "KriZygisk: " + SYSTEM),
            (kernel / "docs/assets/banner.png", kernel / "docs/assets/readme-banner.svg", "kernel", kernel_fx(),
             "KRILIKD Kernel for OnePlus: " + SYSTEM))
    for banner, out, key, fx, label in jobs:
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(cover(banner, key, fx, label), encoding="utf-8")
        print(f"{out}: {out.stat().st_size // 1024} KB")
        print(write_row(key, out.parent))


if __name__ == "__main__":
    main()
