#!/usr/bin/env python3
"""KRILIKD Factory brand headers for the GitHub profile pages.

usage: python3 build_brand.py            (run from this directory)

Writes factory_banner.svg (organization page) and profile_hero.svg (personal page).
The project icons are embedded as data URIs, because GitHub shows these SVGs through
<img>, where an SVG may not load other files. Icons: icon_asb.png (the module icon),
icon_krizygisk.png (rendered from icon_krizygisk.svg), icon_kernel.png (the K chip of
the KRILIKD cover) and seal.svg (the KRILIKD FACTORY seal, the same drawing as the avatar).
The seal and the headline use Inter Display and JetBrains Mono, embedded as small WOFF2
subsets, so the text looks the same on every device. Needs Pillow and fontTools (+ brotli).
"""
import base64
import io
import os
import re

from fontTools import subset
from fontTools.ttLib import TTFont
from PIL import Image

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


ICONS = {
    "asb": data_uri("icon_asb.png", 192),
    "kz": data_uri("icon_krizygisk.png", 192),
    "kernel": data_uri("icon_kernel.png", 192),
}

INTER = "/usr/share/fonts/opentype/inter/"
JBM = "/usr/share/fonts/truetype/jetbrains-mono/"
DISPLAY = "KFD, 'Inter Display', " + FONT
MONO_K = "KFM, " + MONO
RING = "KERNEL ✶ ZYGISK ✶ ASB ✶ " * 5


def font_face(path, family, weight, text):
    """A WOFF2 subset of one font holding only the glyphs of text, as an @font-face rule."""
    opts = subset.Options()
    opts.flavor, opts.layout_features, opts.name_IDs = "woff2", ["kern", "liga"], []
    opts.hinting, opts.desubroutinize, opts.notdef_outline = False, True, True
    font = TTFont(path)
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
    <filter id="glow" x="-60%" y="-60%" width="220%" height="220%">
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
      .fade {{ animation: fade 1.1s ease-out both; }}
      .d1 {{ animation-delay: .2s; }} .d2 {{ animation-delay: .4s; }} .d3 {{ animation-delay: .6s; }}
      .d4 {{ animation-delay: .8s; }} .d5 {{ animation-delay: 1s; }} .d6 {{ animation-delay: 1.2s; }}
      @keyframes fade {{ from {{ opacity: 0; transform: translateY(8px); }} to {{ opacity: 1; transform: none; }} }}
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
def factory_banner():
    W, H = 1280, 460
    ecx, ecy = 250, 230
    pills = [
        ("kernel", "KRILIKD Kernel", "GKI · KernelSU-Next"),
        ("kz", "KriZygisk", "Zygisk for every root"),
        ("asb", "AutoSystemBoost", "learns how you use it"),
    ]
    px0, pw, gap, py = 470, 236, 34, 292
    eyebrow = "KERNEL ✶ ZYGISK ✶ ASB"
    tag_en = "Root tools for OnePlus that work as one system"
    tag_ru = "Инструменты для root на OnePlus, которые работают как одна система"
    foot = "❯ open source · CI-built · tested on real devices ▍"
    faces = (font_face(INTER + "InterDisplay-Black.otf", "KFD", 900, "KRILIKD")
             + font_face(INTER + "InterDisplay-ExtraBold.otf", "KFD", 800, "FACTORY" + "".join(p[1] for p in pills))
             + font_face(INTER + "InterDisplay-Medium.otf", "KFD", 500, tag_en + tag_ru + "".join(p[2] for p in pills))
             + font_face(JBM + "JetBrainsMono-Bold.ttf", "KFM", 700, RING + eyebrow + "KF" + foot))
    hx = 488
    pill_x = hx + text_width(INTER + "InterDisplay-Black.otf", "KRILIKD", 94, 3) + 40
    pill_w = text_width(INTER + "InterDisplay-ExtraBold.otf", "FACTORY", 30, 11) + 34
    pill_svg = []
    for i, (key, name, sub) in enumerate(pills):
        x = px0 + i * (pw + gap)
        pill_svg.append(f"""
    <g class="fade d{3 + i}">
      <rect x="{x}" y="{py}" width="{pw}" height="78" rx="18" fill="url(#pill)" stroke="#34d399" stroke-opacity=".4"/>
      <rect x="{x + 11}" y="{py + 11}" width="56" height="56" rx="14" fill="#34d399" opacity=".5" filter="url(#soft)" class="breathe" style="animation-delay:{i * 1.2:.1f}s"/>
      <clipPath id="pc{i}"><rect x="{x + 11}" y="{py + 11}" width="56" height="56" rx="13"/></clipPath>
      <image href="{ICONS[key]}" x="{x + 11}" y="{py + 11}" width="56" height="56" clip-path="url(#pc{i})"/>
      <text class="f" x="{x + 80}" y="{py + 35}" font-size="16" font-weight="800" fill="#ecfdf5" letter-spacing=".2">{name}</text>
      <text class="f" x="{x + 80}" y="{py + 57}" font-size="12.5" font-weight="500" fill="#9fd8c2">{sub}</text>
    </g>""")
        if i < 2:
            ax = x + pw + 3
            pill_svg.append(f'<path class="dash" d="M{ax} {py + 39} H{ax + gap - 8}" stroke="#34d399" stroke-width="2.6" fill="none"/>'
                            f'<path d="M{ax + gap - 13} {py + 33} L{ax + gap - 6} {py + 39} L{ax + gap - 13} {py + 45}" fill="none" stroke="#34d399" stroke-width="2.6" stroke-linecap="round"/>')

    left = traces(W, H, [(70, 40, 24), (392, 30, -26), (420, 90, -18)], "l")
    right = traces(W, H, [(48, 60, 22), (110, 20, 30), (430, 50, -24)], "r")

    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="KRILIKD FACTORY: root tools for OnePlus that work as one system: KRILIKD Kernel, KriZygisk and AutoSystemBoost">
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
    <text class="m" x="{hx + 6}" y="414" font-size="13" font-weight="700" fill="#5f9a86" letter-spacing="1">{foot[:-2]}<tspan class="blink" fill="#34d399"> ▍</tspan></text>
  </g>
</svg>
"""


# --------------------------------------------------------------------------- personal
def profile_hero():
    W, H = 1280, 640
    cx, cy, R = 975, 330, 200
    nodes = [  # key, angle position, name, line
        ("asb", (cx, cy - R), "AutoSystemBoost", "Smart mode · DSP · thermal"),
        ("kz", (cx + 173, cy + 100), "KriZygisk", "Zygisk API v5 + ZN v4"),
        ("kernel", (cx - 173, cy + 100), "KRILIKD Kernel", "GKI · KernelSU-Next · SUSFS"),
    ]
    S = 104
    node_svg, links = [], []
    for i, (key, (x, y), name, sub) in enumerate(nodes):
        links.append(f'<path d="M{cx} {cy} L{x} {y}" stroke="#10b981" stroke-opacity=".25" stroke-width="1.6" fill="none"/>'
                     f'<path class="pulse" style="animation-delay:{i * 1.05:.2f}s" d="M{cx} {cy} L{x} {y}" stroke="#6ee7b7" stroke-width="2.6" stroke-linecap="round" fill="none"/>')
        node_svg.append(f"""
    <g class="bob" style="animation-delay:{i * 1.3:.1f}s">
      <rect x="{x - S / 2 - 4}" y="{y - S / 2 - 4}" width="{S + 8}" height="{S + 8}" rx="30" fill="#34d399" opacity=".45" filter="url(#soft)" class="breathe" style="animation-delay:{i * 1.2:.1f}s"/>
      <clipPath id="ic{i}"><rect x="{x - S / 2}" y="{y - S / 2}" width="{S}" height="{S}" rx="24"/></clipPath>
      <image href="{ICONS[key]}" x="{x - S / 2}" y="{y - S / 2}" width="{S}" height="{S}" clip-path="url(#ic{i})"/>
      <rect x="{x - S / 2}" y="{y - S / 2}" width="{S}" height="{S}" rx="24" fill="none" stroke="#6ee7b7" stroke-opacity=".55" stroke-width="1.5"/>
      <text class="f" x="{x}" y="{y + S / 2 + 24}" text-anchor="middle" font-size="16" font-weight="800" fill="#ecfdf5">{name}</text>
      <text class="f" x="{x}" y="{y + S / 2 + 43}" text-anchor="middle" font-size="12" fill="#8fcab4">{sub}</text>
    </g>""")

    rows = [
        ("builds", "a module · a Zygisk · a kernel — one system"),
        ("device", "OnePlus · Android root · GKI kernels"),
        ("rule", "measured on real phones, no made-up numbers"),
        ("based", "Tunisia · Italy"),
    ]
    row_svg = []
    for i, (k, v) in enumerate(rows):
        y = 372 + i * 31
        row_svg.append(f'<g class="fade d{3 + i}"><text class="m" x="66" y="{y}" font-size="16.5" xml:space="preserve">'
                       f'<tspan fill="#34d399">{k:<7}</tspan><tspan fill="#5f9a86">: </tspan><tspan fill="#d1fae5">{v}</tspan></text></g>')

    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="Dima Krylov - founder of KRILIKD Factory: AutoSystemBoost, KriZygisk and KRILIKD Kernel for OnePlus">
  <defs>
    <radialGradient id="bg" cx="76%" cy="52%" r="80%">
      <stop offset="0" stop-color="#0b3a2c"/>
      <stop offset=".45" stop-color="#061a14"/>
      <stop offset="1" stop-color="#020807"/>
    </radialGradient>{COMMON_DEFS}
    <clipPath id="frame"><rect width="{W}" height="{H}" rx="26"/></clipPath>
    <clipPath id="typeclip"><rect x="90" y="520" width="0" height="34">
      <animate attributeName="width" values="0;600;600;0;0" keyTimes="0;.28;.8;.94;1" dur="4s" repeatCount="indefinite"/>
    </rect></clipPath>
    <style>{SEAL_FACES}{COMMON_CSS}
      .spin {{ transform-origin: {cx}px {cy}px; animation: spin 34s linear infinite; }}
      .spinr {{ transform-origin: {cx}px {cy}px; animation: spin 52s linear infinite reverse; }}
      @keyframes spin {{ to {{ transform: rotate(360deg); }} }}
      .bob {{ animation: bob 5.5s ease-in-out infinite; }}
      @keyframes bob {{ 0%,100% {{ transform: translateY(0); }} 50% {{ transform: translateY(-6px); }} }}
      .l1 {{ animation: cyc 12s infinite; }} .l2 {{ animation: cyc 12s infinite 4s; opacity: 0; }} .l3 {{ animation: cyc 12s infinite 8s; opacity: 0; }}
      @keyframes cyc {{ 0% {{ opacity: 0; }} 2% {{ opacity: 1; }} 31% {{ opacity: 1; }} 33% {{ opacity: 0; }} 100% {{ opacity: 0; }} }}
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
    <text class="m" x="44" y="{H - 15}" font-size="13" fill="#7fb5a3">github.com/krilikd-factory   ·   t.me/KRILIKD   ·   3 projects, one system</text>
    <text class="m" x="{W - 26}" y="{H - 15}" text-anchor="end" font-size="13" fill="#4f8a76">UTF-8 · main</text>
  </g>
  <rect x="1" y="1" width="{W - 2}" height="{H - 2}" rx="25" fill="none" stroke="#34d399" stroke-opacity=".25"/>

  <!-- orbit system -->
  <circle cx="{cx}" cy="{cy}" r="150" fill="#10b981" opacity=".16" filter="url(#soft)"/>
  <g class="spinr">
    <circle cx="{cx}" cy="{cy}" r="{R + 46}" fill="none" stroke="url(#ring)" stroke-width="1.3" stroke-dasharray="3 12"/>
    <circle cx="{cx + R + 46}" cy="{cy}" r="4.5" fill="#2dd4bf" filter="url(#glow)"/>
    <circle cx="{cx - 174}" cy="{cy - 174}" r="3.5" fill="#a7f3d0" filter="url(#glow)"/>
  </g>
  <g class="spin">
    <circle cx="{cx}" cy="{cy}" r="{R}" fill="none" stroke="#34d399" stroke-opacity=".26" stroke-width="1.3"/>
    <circle cx="{cx + R}" cy="{cy}" r="4" fill="#5eead4" filter="url(#glow)"/>
    <circle cx="{cx - R}" cy="{cy}" r="3.5" fill="#a7f3d0" filter="url(#glow)"/>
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
      <text class="l1" x="90" y="543" fill="#ecfdf5">AutoSystemBoost — a phone that learns your day</text>
      <text class="l2" x="90" y="543" fill="#ecfdf5">KriZygisk — one Zygisk for every root manager</text>
      <text class="l3" x="90" y="543" fill="#ecfdf5">KRILIKD Kernel — GKI + KernelSU-Next + SUSFS</text>
    </g>
    <rect class="blink" x="66" y="556" width="12" height="3" fill="#34d399"/>
  </g>
</svg>
"""


ORG = "https://github.com/krilikd-factory"
REPO = {"asb": ORG + "/AutoSystemBoost", "kz": ORG + "/KriZygisk", "kernel": ORG + "/KRILIKD-KERNEL"}
RAW = "https://raw.githubusercontent.com/krilikd-factory/AutoSystemBoost/main/docs/assets/brand/links"


def hero_links(svg):
    """profile_hero.svg cut so each project icon in the orbit opens its repository."""
    import slicer
    return slicer.write(svg, [
        (0, 300, [(0, 832, "a1", ORG, "Dima Krylov, founder of KRILIKD Factory"),
                  (832, 1120, "a2", REPO["asb"], "AutoSystemBoost"),
                  (1120, 1280, "a3", ORG, "KRILIKD Factory")]),
        (300, 640, [(0, 704, "b1", ORG, "KRILIKD Factory"),
                    (704, 896, "b2", REPO["kernel"], "KRILIKD Kernel"),
                    (896, 1056, "b3", ORG, "KRILIKD Factory"),
                    (1056, 1280, "b4", REPO["kz"], "KriZygisk")]),
    ], os.path.join(os.path.dirname(os.path.abspath(__file__)), "links"), "hero", RAW)


def factory_links(svg):
    """factory_banner.svg cut so each project pill opens its repository."""
    import slicer
    return slicer.write(svg, [
        (0, 286, [(0, 1280, "top", ORG, "KRILIKD FACTORY: root tools for OnePlus that work as one system")]),
        (286, 376, [(0, 470, "l", ORG, "KRILIKD FACTORY"),
                    (470, 723, "kernel", REPO["kernel"], "KRILIKD Kernel"),
                    (723, 993, "kz", REPO["kz"], "KriZygisk"),
                    (993, 1280, "asb", REPO["asb"], "AutoSystemBoost")]),
        (376, 460, [(0, 1280, "foot", ORG, "KRILIKD FACTORY")]),
    ], os.path.join(os.path.dirname(os.path.abspath(__file__)), "links"), "factory", RAW)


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
