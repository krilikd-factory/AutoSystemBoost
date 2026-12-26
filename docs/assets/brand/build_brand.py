#!/usr/bin/env python3
"""KRILIKD Factory brand headers for the GitHub profile pages.

usage: python3 build_brand.py            (run from this directory)

Writes factory_banner.svg (organization page) and profile_hero.svg (personal page), both with
the five projects in the order of projects.py (the layers of the phone, bottom to top), and
the linked cells of both in links/ (factory5_*.svg, hero5_*.svg; the markup is printed).
The project icons are embedded as data URIs, because GitHub shows these SVGs through
<img>, where an SVG may not load other files. Icons: icon_asb.png (the module icon),
icon_krizygisk.png (rendered from icon_krizygisk.svg), icon_kernel.png (the K chip of
the KRILIKD cover), icon_krintegrity.png and icon_krisufs.png (the modules' own marks, see
build_icons.py) and seal.svg (the KRILIKD FACTORY seal, the same drawing as the avatar; on
these two pages its ring names the five layers).
The seal and the headline use Inter Display and JetBrains Mono, embedded as small WOFF2
subsets, so the text looks the same on every device. Needs Pillow and fontTools (+ brotli).
"""
import base64
import io
import math
import os
import re

from fontTools import subset
from fontTools.ttLib import TTFont
from PIL import Image

from projects import EYEBROW, NAMES_EN, ORDER, ORG, PROJECTS, RAW as RAW_KIT

FONT = "'Segoe UI', Roboto, Helvetica, Arial, sans-serif"
MONO = "'JetBrains Mono', 'Fira Code', Consolas, 'Courier New', monospace"


def data_uri(path, px, fmt="JPEG"):
    im = Image.open(path).convert("RGBA").resize((px, px), Image.LANCZOS)
    buf = io.BytesIO()
    if fmt == "JPEG":
        bg = Image.new("RGB", im.size, (4, 20, 15))
        bg.paste(im, mask=im.split()[3])
        bg.save(buf, "JPEG", quality=88, optimize=True, progressive=True)
        mime = "image/jpeg"
    else:
        im.save(buf, "PNG", optimize=True)
        mime = "image/png"
    return f"data:{mime};base64,{base64.b64encode(buf.getvalue()).decode()}"


ICONS = {k: data_uri(PROJECTS[k]["icon"], 144) for k in ORDER}

INTER = "/usr/share/fonts/opentype/inter/"
JBM = "/usr/share/fonts/truetype/jetbrains-mono/"
DISPLAY = "KFD, 'Inter Display', " + FONT
MONO_K = "KFM, " + MONO
RING3 = "KERNEL ✦ ZYGISK ✦ ASB ✦ " * 5          # the ring of seal.svg, the avatar
RING = (EYEBROW + " ✶ ") * 3                  # the same ring naming the five layers


def font_face(path, family, weight, text):
    """A WOFF2 subset of one font holding only the glyphs of text, as an @font-face rule."""
    opts = subset.Options()
    opts.flavor, opts.layout_features, opts.name_IDs = "woff2", ["kern", "liga"], []
    opts.hinting, opts.desubroutinize, opts.notdef_outline = False, True, True
    font = TTFont(path, recalcTimestamp=False)      # keep the font's own date: the same input gives the same file
    sub = subset.Subsetter(opts)
    sub.populate(text="".join(sorted(set(text + " "))))
    sub.subset(font)
    buf = io.BytesIO()
    font.flavor = "woff2"
    font.save(buf)
    b64 = base64.b64encode(buf.getvalue()).decode()
    return f"@font-face{{font-family:'{family}';font-weight:{weight};src:url(data:font/woff2;base64,{b64}) format('woff2');}}"


def text_width(path, text, size, spacing=0.0):
    font = TTFont(path)
    cmap, hmtx = font.getBestCmap(), font["hmtx"]
    return sum(hmtx[cmap[ord(c)]][0] for c in text) * size / font["head"].unitsPerEm + spacing * len(text)


def seal(cx, cy, r):
    """seal.svg drawn as a circle of radius r at (cx, cy): ids prefixed, the square backdrop
    cut to a disc, its fonts mapped to the embedded subsets, ✦ (missing in JetBrains Mono) as ✶."""
    with open("seal.svg", encoding="utf-8") as fh:
        src = fh.read()
    body = src[src.index("<defs>"):src.rindex("</svg>")]
    body = re.sub(r'id="([^"]+)"', r'id="av-\1"', body)
    body = re.sub(r"url\(#([^)]+)\)", r"url(#av-\1)", body)
    body = re.sub(r'href="#([^"]+)"', r'href="#av-\1"', body).replace("xlink:href", "href")
    body = body.replace('<rect width="1024" height="1024" fill="url(#av-bg)"/>',
                        '<circle cx="512" cy="512" r="508" fill="url(#av-bg)"/>')
    assert RING3 in body
    body = body.replace(RING3, RING)
    ring_text = '<text font-family="JetBrains Mono" font-weight="700" font-size="25"'      # keep the last space, where the ring closes
    assert ring_text in body
    body = body.replace(ring_text, ring_text.replace("<text", '<text xml:space="preserve"'))
    body = body.replace('font-family="Inter Display"', f'font-family="{DISPLAY}"')
    body = body.replace('font-family="JetBrains Mono"', f'font-family="{MONO_K}"').replace("✦", "✶")
    assert 'r="508" fill="url(#av-bg)"' in body
    s = r / 508
    box = f"{cx - r:g} {cy - r:g} {cx + r:g} {cy + r:g}"  # lets slicer.py drop it from cells it misses
    return f'<!--seal {box}--><g transform="translate({cx - 512 * s:.2f} {cy - 512 * s:.2f}) scale({s:.4f})">{body}</g><!--/seal-->'


SEAL_FACES = "/*seal*/" + (font_face(INTER + "InterDisplay-Black.otf", "KFD", 900, "KRILIKD")
              + font_face(INTER + "InterDisplay-ExtraBold.otf", "KFD", 800, "FACTORY")
              + font_face(JBM + "JetBrainsMono-Bold.ttf", "KFM", 700, RING + "KF")) + "/*/seal*/"

COMMON_DEFS = """
    <filter id="glow" x="-300%" y="-300%" width="700%" height="700%">
      <feGaussianBlur stdDeviation="7" result="b"/>
      <feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge>
    </filter>
    <filter id="soft" x="-60%" y="-60%" width="220%" height="220%"><feGaussianBlur stdDeviation="16"/></filter>
    <linearGradient id="name" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#ecfdf5"/>
      <stop offset=".55" stop-color="#6ee7b7"/>
      <stop offset="1" stop-color="#2dd4bf"/>
    </linearGradient>
    <linearGradient id="ring" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#34d399" stop-opacity=".9"/>
      <stop offset="1" stop-color="#0ea5e9" stop-opacity=".2"/>
    </linearGradient>
    <linearGradient id="pill" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#0e2f26"/>
      <stop offset="1" stop-color="#071a15"/>
    </linearGradient>
    <pattern id="dots" width="28" height="28" patternUnits="userSpaceOnUse">
      <circle cx="2" cy="2" r="1.1" fill="#34d399" fill-opacity=".13"/>
    </pattern>
"""

COMMON_CSS = f"""
      .f {{ font-family: {FONT}; }}
      .m {{ font-family: {MONO}; }}
      .dash {{ stroke-dasharray: 5 9; animation: run 1.4s linear infinite; }}
      .pulse {{ stroke-dasharray: 18 220; animation: pulse 3.2s linear infinite; }}
      @keyframes run {{ to {{ stroke-dashoffset: -28; }} }}
      @keyframes pulse {{ from {{ stroke-dashoffset: 238; }} to {{ stroke-dashoffset: 0; }} }}
      .blink {{ animation: blink 1s step-end infinite; }}
      @keyframes blink {{ 50% {{ opacity: 0; }} }}
      .breathe {{ animation: breathe 3.6s ease-in-out infinite; }}
      @keyframes breathe {{ 0%,100% {{ opacity: .35; }} 50% {{ opacity: .9; }} }}
      /* the entrance only moves: the first frame, which a preview or a still shows, has everything on it */
      .fade {{ animation: fade 1.1s ease-out both; }}
      .d1 {{ animation-delay: .2s; }} .d2 {{ animation-delay: .4s; }} .d3 {{ animation-delay: .6s; }}
      .d4 {{ animation-delay: .8s; }} .d5 {{ animation-delay: 1s; }} .d6 {{ animation-delay: 1.2s; }}
      @keyframes fade {{ from {{ transform: translateY(6px); }} to {{ transform: none; }} }}
"""


def traces(w, h, seed_y, side):
    """Circuit traces running in from one edge, each with a light pulse."""
    out = []
    for i, (y, bend, dy) in enumerate(seed_y):
        if side == "l":
            d = f"M0 {y} H{bend} l26 {dy} H{bend + 120}"
        else:
            d = f"M{w} {y} H{w - bend} l-26 {dy} H{w - bend - 120}"
        end_x = bend + 120 if side == "l" else w - bend - 120
        out.append(f'<path d="{d}" fill="none" stroke="#10b981" stroke-opacity=".22" stroke-width="1.6"/>')
        out.append(f'<path class="pulse" style="animation-delay:{i * 0.55:.2f}s" d="{d}" fill="none" '
                   f'stroke="#6ee7b7" stroke-width="2.2" stroke-linecap="round"/>')
        out.append(f'<circle cx="{end_x}" cy="{y + dy}" r="3.6" fill="#04140f" stroke="#34d399" stroke-width="1.6"/>')
    return "\n    ".join(out)


# --------------------------------------------------------------------------- organization
FACTORY_CELLS, FACTORY_ROWS = [], []      # filled by factory_banner(): where the linked cells are cut


def factory_banner():
    W, H = 1280, 460
    ecx, ecy = 250, 230
    # five project cards in one row, in the order of the layers: icon, name, one line
    px0, pw, gap, py, ph = 476, 142, 15, 272, 118
    eyebrow = EYEBROW
    tag_en = "Root tools for OnePlus that work as one system"
    tag_ru = "Инструменты для root на OnePlus, которые работают как одна система"
    foot = "❯ open source · CI-built · tested on real devices ▍"
    names = "".join(PROJECTS[k]["name"] for k in ORDER)
    lines = "".join(PROJECTS[k]["pill"] for k in ORDER)
    faces = (font_face(INTER + "InterDisplay-Black.otf", "KFD", 900, "KRILIKD")
             + font_face(INTER + "InterDisplay-ExtraBold.otf", "KFD", 800, "FACTORY" + names)
             + font_face(INTER + "InterDisplay-Medium.otf", "KFD", 500, tag_en + tag_ru + lines)
             + font_face(JBM + "JetBrainsMono-Bold.ttf", "KFM", 700, RING + eyebrow + "KF" + foot))
    hx = 488
    pill_x = hx + text_width(INTER + "InterDisplay-Black.otf", "KRILIKD", 94, 3) + 40
    pill_w = text_width(INTER + "InterDisplay-ExtraBold.otf", "FACTORY", 30, 11) + 34
    pill_svg, cuts = [], []
    for i, key in enumerate(ORDER):
        p = PROJECTS[key]
        x = px0 + i * (pw + gap)
        mid = x + pw / 2
        for text, face, size in ((p["name"], "InterDisplay-ExtraBold.otf", 14), (p["pill"], "InterDisplay-Medium.otf", 11.5)):
            assert text_width(INTER + face, text, size, .2) <= pw - 12, text
        cuts.append(x + pw + gap / 2)
        pill_svg.append(f"""
    <g class="fade d{min(3 + i, 6)}">
      <rect x="{x}" y="{py}" width="{pw}" height="{ph}" rx="18" fill="url(#pill)" stroke="{p["tone"]}" stroke-opacity=".5"/>
      <rect x="{mid - 26}" y="{py + 13}" width="52" height="52" rx="14" fill="{p["tone"]}" opacity=".45" filter="url(#soft)" class="breathe" style="animation-delay:{i * .9:.1f}s"/>
      <clipPath id="pc{i}"><rect x="{mid - 26}" y="{py + 13}" width="52" height="52" rx="12"/></clipPath>
      <image href="{ICONS[key]}" x="{mid - 26}" y="{py + 13}" width="52" height="52" clip-path="url(#pc{i})"/>
      <text class="f" x="{mid}" y="{py + 87}" text-anchor="middle" font-size="13.6" font-weight="800" fill="#ecfdf5" letter-spacing=".1">{p["name"]}</text>
      <text class="f" x="{mid}" y="{py + 105}" text-anchor="middle" font-size="11.5" font-weight="500" fill="#9fd8c2">{p["pill"]}</text>
    </g>""")
        if i < len(ORDER) - 1:
            ax, ay = x + pw + gap / 2, py + ph / 2
            pill_svg.append(f'<path class="breathe" style="animation-delay:{i * .9:.1f}s" d="M{ax - 3} {ay - 6} L{ax + 3} {ay} L{ax - 3} {ay + 6}" '
                            f'fill="none" stroke="{p["tone"]}" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/>')

    left = traces(W, H, [(70, 40, 24), (392, 30, -26), (420, 90, -18)], "l")
    right = traces(W, H, [(48, 60, 22), (110, 20, 30), (430, 50, -24)], "r")

    FACTORY_CELLS[:] = [px0 - 6] + cuts[:-1] + [W]
    FACTORY_ROWS[:] = [py - 8, py + ph + 8, H]
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="KRILIKD FACTORY: root tools for OnePlus that work as one system: {NAMES_EN}">
  <defs>
    <radialGradient id="bg" cx="19%" cy="50%" r="80%">
      <stop offset="0" stop-color="#0e2c23"/>
      <stop offset=".4" stop-color="#061b15"/>
      <stop offset="1" stop-color="#010302"/>
    </radialGradient>{COMMON_DEFS}
    <filter id="glow3" x="-20%" y="-40%" width="140%" height="180%"><feGaussianBlur stdDeviation="3" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge></filter>
    <clipPath id="frame"><rect width="{W}" height="{H}" rx="26"/></clipPath>
    <style>{faces}{COMMON_CSS}
      .f {{ font-family: {DISPLAY}; }}
      .m {{ font-family: {MONO_K}; }}
      .spin {{ transform-origin: {ecx}px {ecy}px; animation: spin 30s linear infinite; }}
      .spinr {{ transform-origin: {ecx}px {ecy}px; animation: spin 46s linear infinite reverse; }}
      @keyframes spin {{ to {{ transform: rotate(360deg); }} }}
      .float {{ animation: float 6s ease-in-out infinite; }}
      @keyframes float {{ 0%,100% {{ transform: translateY(0); }} 50% {{ transform: translateY(-7px); }} }}
      .sweep {{ animation: sweep 7s ease-in-out infinite; }}
      @keyframes sweep {{ 0% {{ transform: translateX(-700px); }} 60%,100% {{ transform: translateX(1400px); }} }}
    </style>
    <linearGradient id="shine" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#fff" stop-opacity="0"/>
      <stop offset=".5" stop-color="#fff" stop-opacity=".07"/>
      <stop offset="1" stop-color="#fff" stop-opacity="0"/>
    </linearGradient>
  </defs>

  <g clip-path="url(#frame)">
    <rect width="{W}" height="{H}" fill="url(#bg)"/>
    <rect width="{W}" height="{H}" fill="url(#dots)"/>
    {left}
    {right}
    <rect class="sweep" x="0" y="0" width="260" height="{H}" fill="url(#shine)" transform="skewX(-18)"/>
  </g>
  <rect x="1" y="1" width="{W - 2}" height="{H - 2}" rx="25" fill="none" stroke="#34d399" stroke-opacity=".25"/>

  <!-- emblem: the seal of the avatar -->
  <circle cx="{ecx}" cy="{ecy}" r="190" fill="#3ee6b0" opacity=".16" filter="url(#soft)" class="breathe"/>
  <g class="spinr">
    <circle cx="{ecx}" cy="{ecy}" r="222" fill="none" stroke="url(#ring)" stroke-width="1.4" stroke-dasharray="3 11"/>
    <circle cx="{ecx + 222}" cy="{ecy}" r="4.5" fill="#5ff0c2" filter="url(#glow)"/>
    <circle cx="{ecx - 157}" cy="{ecy - 157}" r="3.2" fill="#c9fff0" filter="url(#glow)"/>
  </g>
  <g class="fade">{seal(ecx, ecy, 205)}</g>

  <!-- text: KRILIKD and the FACTORY pill, as on the seal -->
  <g class="fade"><text class="m" x="{hx + 6}" y="92" font-size="15" font-weight="700" fill="#7ff6d2" fill-opacity=".85" letter-spacing="5">{eyebrow}</text></g>
  <g class="fade d1">
    <text class="f" x="{hx}" y="178" font-size="94" font-weight="900" fill="url(#av-txt)" letter-spacing="3" filter="url(#glow3)">KRILIKD</text>
    <g transform="translate({pill_x:.1f} 145)">
      <path d="M-22 0h14" stroke="#5ff0c2" stroke-width="2.4" stroke-linecap="round"/><path d="M-30 0l6-6 6 6-6 6Z" fill="#5ff0c2"/>
      <rect x="0" y="-24" width="{pill_w:.1f}" height="48" rx="24" fill="#03100c" stroke="#5ff0c2" stroke-width="2.4" filter="url(#glow3)"/>
      <text class="f" x="{pill_w / 2 + 5.5:.1f}" y="11" text-anchor="middle" font-size="30" font-weight="800" letter-spacing="11" fill="#e6fff8">FACTORY</text>
    </g>
  </g>
  <g class="fade d2">
    <text class="f" x="{hx + 4}" y="222" font-size="22" font-weight="500" fill="#d1fae5">{tag_en}</text>
    <text class="f" x="{hx + 4}" y="252" font-size="16" font-weight="500" fill="#7fb5a3">{tag_ru}</text>
  </g>
  {''.join(pill_svg)}
  <g class="fade d6">
    <text class="m" x="{hx + 6}" y="426" font-size="13" font-weight="700" fill="#5f9a86" letter-spacing="1">{foot[:-2]}<tspan class="blink" fill="#34d399"> ▍</tspan></text>
  </g>
</svg>
"""


# --------------------------------------------------------------------------- personal
HERO_LINES = (       # the line that types itself under the focus list, one project every four seconds
    ("kernel", "GKI + KernelSU-Next + SUSFS"),
    ("krisufs", "lean SUSFS root hiding for KernelSU"),
    ("krizygisk", "one Zygisk for every root manager"),
    ("krintegrity", "Play Integrity + keystore attestation"),
    ("asb", "a phone that learns your day"),
)
HERO_NODES = {}        # filled by profile_hero(): key -> centre of the icon, for the linked cells


def profile_hero():
    W, H = 1280, 640
    cx, cy, R = 975, 330, 205
    S = 92
    # a point of an orbit; the moving dots start in the gaps between the projects, not on their labels
    at = lambda r, deg: (round(cx + r * math.cos(math.radians(deg)), 1), round(cy + r * math.sin(math.radians(deg)), 1))
    # the five projects on one orbit, clockwise from the lower left in the order of the layers
    nodes = []
    for i, key in enumerate(ORDER):
        a = math.radians(126 + 72 * i)
        nodes.append((key, (round(cx + R * math.cos(a)), round(cy + R * math.sin(a)))))
    HERO_NODES.update(nodes)
    node_svg, links = [], []
    for i, (key, (x, y)) in enumerate(nodes):
        p = PROJECTS[key]
        links.append(f'<path d="M{cx} {cy} L{x} {y}" stroke="#10b981" stroke-opacity=".25" stroke-width="1.6" fill="none"/>'
                     f'<path class="pulse" style="animation-delay:{i * .64:.2f}s" d="M{cx} {cy} L{x} {y}" stroke="#6ee7b7" stroke-width="2.6" stroke-linecap="round" fill="none"/>')
        node_svg.append(f"""
    <rect x="{x - S / 2 - 4}" y="{y - S / 2 - 4}" width="{S + 8}" height="{S + 8}" rx="28" fill="{p["tone"]}" opacity=".6" filter="url(#soft)"/>
    <g class="bob" style="animation-delay:{i * 1.1:.1f}s">
      <clipPath id="ic{i}"><rect x="{x - S / 2}" y="{y - S / 2}" width="{S}" height="{S}" rx="21"/></clipPath>
      <image href="{ICONS[key]}" x="{x - S / 2}" y="{y - S / 2}" width="{S}" height="{S}" clip-path="url(#ic{i})"/>
      <rect x="{x - S / 2}" y="{y - S / 2}" width="{S}" height="{S}" rx="21" fill="none" stroke="{p["tone"]}" stroke-opacity=".6" stroke-width="1.5"/>
      <text class="f tag" x="{x}" y="{y + S / 2 + 22}" text-anchor="middle" font-size="16" font-weight="800" fill="#ecfdf5">{p["name"]}</text>
      <text class="f tag" x="{x}" y="{y + S / 2 + 40}" text-anchor="middle" font-size="12" fill="#8fcab4">{p["sub"]}</text>
    </g>""")

    rows = [
        ("builds", "kernel · hiding · Zygisk · attestation · tuning"),
        ("device", "OnePlus · Android root · GKI kernels"),
        ("rule", "measured on real phones, no made-up numbers"),
        ("based", "Tunisia · Italy"),
    ]
    row_svg = []
    for i, (k, v) in enumerate(rows):
        y = 372 + i * 31
        row_svg.append(f'<g class="fade d{3 + i}"><text class="m" x="66" y="{y}" font-size="16.5" xml:space="preserve">'
                       f'<tspan fill="#34d399">{k:<7}</tspan><tspan fill="#5f9a86">: </tspan><tspan fill="#d1fae5">{v}</tspan></text></g>')

    # the first line stands typed out at the start and in a still; the lines change while the clip is shut
    cycle = "\n      ".join(f'<text class="l{" l0" if i == 0 else ""}" style="animation-delay:{i * 4 - 1.36:.2f}s" x="90" y="543" fill="#ecfdf5">{PROJECTS[k]["name"]} — {t}</text>'
                              for i, (k, t) in enumerate(HERO_LINES))
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="Dima Krylov - founder of KRILIKD Factory: {NAMES_EN} for OnePlus">
  <defs>
    <radialGradient id="bg" cx="76%" cy="52%" r="80%">
      <stop offset="0" stop-color="#0b3a2c"/>
      <stop offset=".45" stop-color="#061a14"/>
      <stop offset="1" stop-color="#020807"/>
    </radialGradient>{COMMON_DEFS}
    <clipPath id="frame"><rect width="{W}" height="{H}" rx="26"/></clipPath>
    <clipPath id="typeclip"><rect x="90" y="520" width="600" height="34">
      <animate attributeName="width" values="600;600;0;0;600;600" keyTimes="0;.46;.6;.68;.96;1" dur="4s" repeatCount="indefinite"/>
    </rect></clipPath>
    <style>{SEAL_FACES}{COMMON_CSS}
      .spin {{ transform-origin: {cx}px {cy}px; animation: spin 34s linear infinite; }}
      .spinr {{ transform-origin: {cx}px {cy}px; animation: spin 52s linear infinite reverse; }}
      @keyframes spin {{ to {{ transform: rotate(360deg); }} }}
      .bob {{ animation: bob 5.5s ease-in-out infinite; }}
      @keyframes bob {{ 0%,100% {{ transform: translateY(0); }} 50% {{ transform: translateY(-4px); }} }}
      .l {{ animation: cyc 20s infinite; opacity: 0; }}
      .l0 {{ opacity: 1; }}
      .tag {{ paint-order: stroke; stroke: #06231a; stroke-width: 6px; stroke-linejoin: round; }}
      @keyframes cyc {{ 0% {{ opacity: 0; }} 1.2% {{ opacity: 1; }} 18.8% {{ opacity: 1; }} 20% {{ opacity: 0; }} 100% {{ opacity: 0; }} }}
    </style>
  </defs>

  <g clip-path="url(#frame)">
    <rect width="{W}" height="{H}" fill="url(#bg)"/>
    <rect width="{W}" height="{H}" fill="url(#dots)"/>
    <!-- window bar -->
    <rect width="{W}" height="46" fill="#03100c" fill-opacity=".85"/>
    <path d="M0 46 H{W}" stroke="#34d399" stroke-opacity=".2"/>
    <circle cx="30" cy="23" r="6.5" fill="#f87171" fill-opacity=".85"/>
    <circle cx="52" cy="23" r="6.5" fill="#fbbf24" fill-opacity=".85"/>
    <circle cx="74" cy="23" r="6.5" fill="#34d399" fill-opacity=".9"/>
    <text class="m" x="{W / 2}" y="28" text-anchor="middle" font-size="13.5" fill="#6b9f8d">krilikd@factory: ~/profile</text>
    <!-- status bar -->
    <rect y="{H - 40}" width="{W}" height="40" fill="#03100c" fill-opacity=".85"/>
    <path d="M0 {H - 40} H{W}" stroke="#34d399" stroke-opacity=".2"/>
    <circle cx="30" cy="{H - 20}" r="4.5" fill="#34d399" class="breathe"/>
    <text class="m" x="44" y="{H - 15}" font-size="13" fill="#7fb5a3">github.com/krilikd-factory   ·   t.me/KRILIKD   ·   5 projects, one system</text>
    <text class="m" x="{W - 26}" y="{H - 15}" text-anchor="end" font-size="13" fill="#4f8a76">UTF-8 · main</text>
  </g>
  <rect x="1" y="1" width="{W - 2}" height="{H - 2}" rx="25" fill="none" stroke="#34d399" stroke-opacity=".25"/>

  <!-- orbit system -->
  <circle cx="{cx}" cy="{cy}" r="150" fill="#10b981" opacity=".16" filter="url(#soft)"/>
  <g class="spinr">
    <circle cx="{cx}" cy="{cy}" r="{R + 46}" fill="none" stroke="url(#ring)" stroke-width="1.3" stroke-dasharray="3 12"/>
    <circle cx="{at(R + 46, 306)[0]}" cy="{at(R + 46, 306)[1]}" r="4.5" fill="#2dd4bf" filter="url(#glow)"/>
    <circle cx="{at(R + 46, 168)[0]}" cy="{at(R + 46, 168)[1]}" r="3.5" fill="#a7f3d0" filter="url(#glow)"/>
  </g>
  <g class="spin">
    <circle cx="{cx}" cy="{cy}" r="{R}" fill="none" stroke="#34d399" stroke-opacity=".26" stroke-width="1.3"/>
    <circle cx="{at(R, 234)[0]}" cy="{at(R, 234)[1]}" r="4" fill="#5eead4" filter="url(#glow)"/>
    <circle cx="{at(R, 90)[0]}" cy="{at(R, 90)[1]}" r="3.5" fill="#a7f3d0" filter="url(#glow)"/>
  </g>
  {''.join(links)}
  {seal(cx, cy, 84)}
  {''.join(node_svg)}

  <!-- left column -->
  <g class="fade"><text class="m" x="66" y="104" font-size="16" fill="#34d399" letter-spacing="1.5">~/krilikd $ whoami</text></g>
  <g class="fade d1"><text class="f" x="62" y="182" font-size="78" font-weight="900" fill="url(#name)" letter-spacing="-1.5">Dima Krylov</text></g>
  <g class="fade d2">
    <text class="f" x="66" y="234" font-size="22" fill="#7fb5a3">Founder of <tspan fill="#6ee7b7" font-weight="800">KRILIKD Factory</tspan> — root tools for OnePlus</text>
  </g>
  <g class="fade d3"><text class="m" x="66" y="326" font-size="15" fill="#34d399" letter-spacing="1">~/krilikd $ cat focus.yml</text></g>
  {''.join(row_svg)}

  <!-- cycling project line -->
  <g class="m" font-size="18">
    <text x="66" y="543" fill="#34d399">❯</text>
    <g clip-path="url(#typeclip)">
      {cycle}
    </g>
    <rect class="blink" x="66" y="556" width="12" height="3" fill="#34d399"/>
  </g>
</svg>
"""


LINKS_RAW = RAW_KIT + "/links"
LINKS_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "links")


def hero_links(svg):
    """profile_hero.svg cut so each project icon on the orbit opens its repository."""
    import slicer
    n = HERO_NODES
    top = ORDER[2]                                   # the one at the top of the orbit
    left, right = ORDER[1], ORDER[3]                 # the two at the sides
    low_l, low_r = ORDER[0], ORDER[4]                # the two at the bottom
    # The cells of two rows differ in width by a fraction of a pixel, so a cut through a line of text
    # on the left shifts its halves against each other. Both cuts pass between the lines.
    # Every cell also starts its animations on its own, so nothing that moves may cross a cut: the icons
    # float 4px, below the first cut at their highest, and their halos, which reach over it, stand still.
    y1 = n[top][1] + 92 / 2 + 45                     # under the top label, above the side icons and "Founder of"
    y2 = n[left][1] + 92 / 2 + 70                    # under the side labels, between "builds" and "device"
    assert y1 < n[left][1] - 92 / 2 - 4 and y2 < n[low_l][1] - 92 / 2 - 4
    assert 372 + 8 < y2 < 403 - 16
    cell = lambda key: (n[key][0] - 112, n[key][0] + 112)
    (t0, t1), (l0, l1), (r0, r1) = cell(top), cell(left), cell(right)
    mid = (n[low_l][0] + n[low_r][0]) / 2
    who, fac = "Dima Krylov, founder of KRILIKD Factory", "KRILIKD Factory"
    link = lambda name, key: (name, PROJECTS[key]["repo"], PROJECTS[key]["name"])
    return slicer.write(svg, [
        (0, y1, [(0, t0, "a1", ORG, who), (t0, t1, *link("a2", top)), (t1, 1280, "a3", ORG, fac)]),
        (y1, y2, [(0, l0, "b1", ORG, fac), (l0, l1, *link("b2", left)), (l1, r0, "b3", ORG, fac),
                  (r0, 1280, *link("b4", right))]),
        (y2, 640, [(0, mid - 236, "c1", ORG, fac), (mid - 236, mid, *link("c2", low_l)),
                   (mid, mid + 236, *link("c3", low_r)), (mid + 236, 1280, "c4", ORG, fac)]),
    ], LINKS_DIR, "hero5", LINKS_RAW)


def factory_links(svg):
    """factory_banner.svg cut so each project card opens its repository."""
    import slicer
    y0, y1, y2 = FACTORY_ROWS
    xs = FACTORY_CELLS
    name = {"krizygisk": "kz"}
    return slicer.write(svg, [
        (0, y0, [(0, 1280, "top", ORG, "KRILIKD FACTORY: root tools for OnePlus that work as one system")]),
        (y0, y1, [(0, xs[0], "l", ORG, "KRILIKD FACTORY")]
                 + [(xs[i], xs[i + 1], name.get(k, k), PROJECTS[k]["repo"], PROJECTS[k]["name"]) for i, k in enumerate(ORDER)]),
        (y1, y2, [(0, 1280, "foot", ORG, "KRILIKD FACTORY")]),
    ], LINKS_DIR, "factory5", LINKS_RAW)


if __name__ == "__main__":
    for name, fn in (("factory_banner.svg", factory_banner), ("profile_hero.svg", profile_hero)):
        svg = fn()
        with open(name, "w", encoding="utf-8") as fh:
            fh.write(svg)
        print(name)
        if name == "profile_hero.svg":
            print(hero_links(svg))
        if name == "factory_banner.svg":
            print(factory_links(svg))
