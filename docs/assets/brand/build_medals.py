#!/usr/bin/env python3
"""Animated honour medals for the personal GitHub profile (owner request 03.12.2026: medals
and awards in a Masonic style, gold with the square and compasses, the all-seeing eye...).

usage: python3 build_medals.py            (run from this directory) -> medals.svg

One SVG, shown on GitHub through <img>: no scripts, no external files or fonts. The motion is
SMIL inside the SVG (a gold shine sweeping each disc, slowly turning rays, the eye's pulse),
staggered so the medals never flash at once. Each medal names a real project: the founder's
medal, one for each of the five projects in the order of the layers (projects.py), and the
reference device. Two rows, four and three. The medals of KRINTEGRITY and KriSUSFS carry the
modules' own marks (icon_<key>.svg), placed as drawn.
"""
import math
import os

from projects import HERE, module_mark

W, H = 1400, 800
ROW = 380        # from one row of medals to the next
SERIF = "'Cinzel', 'Trajan Pro', 'Times New Roman', Georgia, serif"
R = 88           # disc radius
CY = 196         # disc centre of the first row

MEDALS = [
    # (key, emblem, motto on the ring, title, subtitle)
    ("arch", "compass", "ORDO AB CHAO", "GRAND ARCHITECT", "Founder · KRILIKD Factory"),
    ("eye", "eye", "LUX E TENEBRIS", "ALL-SEEING KERNEL", "KRILIKD Kernel · OnePlus 15"),
    ("ward", "krisusfs", "VIDET · NON VIDETUR", "THE WARDED EYE", "KriSUSFS · SUSFS root hiding"),
    ("pill", "pillars", "AUDI · VIDE · TACE", "KEEPER OF THE PILLARS", "KriZygisk · every root manager"),
    ("key", "krintegrity", "CLAVIS AUREA", "KEEPER OF THE KEY", "KRINTEGRITY · Play Integrity"),
    ("star", "star", "FIAT LUX", "MASTER OF LIGHT", "AutoSystemBoost · Smart"),
    ("lodge", "lodge", "SAPIENTIA · VIS · DECOR", "ONEPLUS LODGE", "OnePlus 15 · reference device"),
]
N = len(MEDALS)
FIRST = 4        # medals in the first row; the rest sit in the second, under the gaps of the first
POS = ([(W / (2 * FIRST) + i * W / FIRST, CY) for i in range(FIRST)]
       + [(W / 2 + (i - (N - FIRST - 1) / 2) * W / FIRST, CY + ROW) for i in range(N - FIRST)])


def f(x):
    return f"{x:.1f}".rstrip("0").rstrip(".")


def rays(cx, cy, n, r0, r1, spread):
    out = []
    for i in range(n):
        a = 2 * math.pi * i / n
        a1, a2 = a - spread, a + spread
        out.append(f"M{f(cx + r0 * math.cos(a))} {f(cy + r0 * math.sin(a))}"
                   f"L{f(cx + r1 * math.cos(a1))} {f(cy + r1 * math.sin(a1))}"
                   f"L{f(cx + r1 * math.cos(a2))} {f(cy + r1 * math.sin(a2))}Z")
    return "".join(out)


def dentils(cx, cy, r, n):
    out = []
    for i in range(n):
        a = 360 * i / n
        out.append(f'<rect x="{f(cx - 2.2)}" y="{f(cy - r - 4)}" width="4.4" height="8" rx="1" '
                   f'transform="rotate({f(a)} {f(cx)} {f(cy)})"/>')
    return "".join(out)


def emblem(kind, cx, cy, i):
    gs = 'stroke="url(#gold)" stroke-linecap="round" stroke-linejoin="round"'
    g = 'fill="none" ' + gs
    if kind in ("krisusfs", "krintegrity"):
        # the module's own mark, as drawn: the emerald hexagon with the gold rim on the medal's field
        size = 148
        return (f'<svg x="{f(cx - size / 2)}" y="{f(cy - size / 2)}" width="{size}" height="{size}" viewBox="0 0 256 256">'
                f'{module_mark(os.path.join(HERE, f"icon_{kind}.svg"), kind[:4] + "-")}</svg>'
                f'<circle cx="{f(cx)}" cy="{f(cy)}" r="44" fill="url(#eyeglow)" opacity="0">'
                f'<animate attributeName="opacity" values="0;.45;0" dur="6s" begin="{i * 1.1}s" repeatCount="indefinite"/></circle>')
    if kind == "compass":
        top = cy - 50
        return (
            # square: a broad V opening upwards
            f'<path d="M{f(cx - 44)} {f(cy - 6)}L{f(cx)} {f(cy + 38)}L{f(cx + 44)} {f(cy - 6)}" {g} stroke-width="9"/>'
            f'<path d="M{f(cx - 44)} {f(cy - 6)}L{f(cx)} {f(cy + 38)}L{f(cx + 44)} {f(cy - 6)}" fill="none" '
            f'stroke="#04140f" stroke-width="2" stroke-dasharray="3 5"/>'
            # compasses: two legs from the hinge
            f'<path d="M{f(cx)} {f(top + 6)}L{f(cx - 36)} {f(cy + 40)}M{f(cx)} {f(top + 6)}L{f(cx + 36)} {f(cy + 40)}" {g} stroke-width="6.5"/>'
            f'<circle cx="{f(cx)}" cy="{f(top + 2)}" r="7" fill="url(#gold)"/>'
            f'<circle cx="{f(cx)}" cy="{f(top + 2)}" r="2.6" fill="#04140f"/>'
            f'<text x="{f(cx)}" y="{f(cy + 15)}" text-anchor="middle" class="s" font-size="34" '
            f'font-weight="700" fill="url(#gold)">G</text>'
        )
    if kind == "eye":
        ty = cy - 46
        tri = f"M{f(cx)} {f(ty)}L{f(cx - 50)} {f(cy + 38)}L{f(cx + 50)} {f(cy + 38)}Z"
        ey = cy + 10
        return (
            f'<path d="{rays(cx, cy + 6, 16, 52, 70, 0.05)}" fill="url(#gold)" opacity=".55"/>'
            f'<path d="{tri}" fill="#06211a" {gs} stroke-width="5"/>'
            f'<path d="M{f(cx - 26)} {f(ey)}Q{f(cx)} {f(ey - 22)} {f(cx + 26)} {f(ey)}'
            f'Q{f(cx)} {f(ey + 22)} {f(cx - 26)} {f(ey)}Z" fill="#ecfdf5" stroke="url(#gold)" stroke-width="3"/>'
            f'<circle cx="{f(cx)}" cy="{f(ey)}" r="10" fill="#0f766e">'
            f'<animate attributeName="r" values="10;8;10;10" keyTimes="0;.12;.24;1" dur="5s" begin="{i * 1.1}s" repeatCount="indefinite"/></circle>'
            f'<circle cx="{f(cx)}" cy="{f(ey)}" r="4.5" fill="#02130e"/>'
            f'<circle cx="{f(cx + 3)}" cy="{f(ey - 3)}" r="1.8" fill="#ffffff"/>'
            f'<circle cx="{f(cx)}" cy="{f(ey)}" r="30" fill="url(#eyeglow)" opacity="0">'
            f'<animate attributeName="opacity" values="0;.85;0" dur="5s" begin="{i * 1.1}s" repeatCount="indefinite"/></circle>'
        )
    if kind == "pillars":
        def pillar(x, letter):
            return (
                f'<rect x="{f(x - 9)}" y="{f(cy - 30)}" width="18" height="64" fill="url(#goldv)"/>'
                f'<path d="M{f(x - 4)} {f(cy - 28)}V{f(cy + 32)}M{f(x + 4)} {f(cy - 28)}V{f(cy + 32)}" stroke="#7a5a10" stroke-width="1.4"/>'
                f'<rect x="{f(x - 14)}" y="{f(cy - 40)}" width="28" height="10" rx="3" fill="url(#gold)"/>'
                f'<circle cx="{f(x)}" cy="{f(cy - 48)}" r="9" fill="url(#gold)"/>'
                f'<rect x="{f(x - 15)}" y="{f(cy + 34)}" width="30" height="8" rx="2" fill="url(#gold)"/>'
                f'<text x="{f(x)}" y="{f(cy + 9)}" text-anchor="middle" class="s" font-size="15" font-weight="700" fill="#3b2a06">{letter}</text>'
            )
        return (
            f'<path d="M{f(cx - 52)} {f(cy + 48)}H{f(cx + 52)}" {g} stroke-width="4"/>'
            # chequered floor of the lodge
            + "".join(f'<rect x="{f(cx - 48 + k * 12)}" y="{f(cy + 50)}" width="12" height="8" '
                      f'fill="{"#e8c766" if k % 2 == 0 else "#04140f"}" opacity=".9"/>' for k in range(8))
            + f'<path d="M{f(cx - 30)} {f(cy - 56)}Q{f(cx)} {f(cy - 86)} {f(cx + 30)} {f(cy - 56)}" {g} stroke-width="4"/>'
            + pillar(cx - 30, "J") + pillar(cx + 30, "B")
            + f'<path d="M{f(cx)} {f(cy - 30)}L{f(cx - 7)} {f(cy - 12)}L{f(cx + 7)} {f(cy - 12)}Z" fill="url(#gold)"/>'
        )
    if kind == "lodge":
        # the lodge: a temple front (pediment, four columns, three steps) with a radiant 15
        top, base = cy - 44, cy + 30
        cols = "".join(
            f'<rect x="{f(cx - 37 + k * 22)}" y="{f(cy - 12)}" width="8" height="{f(base - cy + 12)}" fill="url(#goldv)"/>'
            for k in range(4))
        steps = "".join(
            f'<rect x="{f(cx - 46 - k * 5)}" y="{f(base + k * 6)}" width="{f(92 + k * 10)}" height="6" rx="1" '
            f'fill="url(#gold)" opacity="{1 - k * .15:.2f}"/>' for k in range(3))
        return (
            f'<path d="{rays(cx, top + 22, 14, 22, 34, 0.07)}" fill="url(#gold)" opacity=".6">'
            f'<animate attributeName="opacity" values=".35;.8;.35" dur="4s" begin="{i * .9}s" repeatCount="indefinite"/></path>'
            f'<path d="M{f(cx)} {f(top)}L{f(cx - 50)} {f(cy - 16)}H{f(cx + 50)}Z" fill="#06211a" {gs} stroke-width="4"/>'
            f'<text x="{f(cx)}" y="{f(cy - 21)}" text-anchor="middle" class="s" font-size="15" font-weight="700" fill="url(#gold)">15</text>'
            f'<rect x="{f(cx - 48)}" y="{f(cy - 16)}" width="96" height="5" fill="url(#gold)"/>'
            + cols + steps
        )
    # blazing star: a five-pointed star in a crown of rays, the light turning slowly
    pts = []
    for k in range(10):
        a = -math.pi / 2 + k * math.pi / 5
        rr = 38 if k % 2 == 0 else 16
        pts.append(f"{f(cx + rr * math.cos(a))} {f(cy + rr * math.sin(a))}")
    return (
        f'<g><path d="{rays(cx, cy, 24, 20, 62, 0.06)}" fill="url(#gold)" opacity=".7"/>'
        f'<animateTransform attributeName="transform" type="rotate" from="0 {f(cx)} {f(cy)}" '
        f'to="360 {f(cx)} {f(cy)}" dur="60s" repeatCount="indefinite"/></g>'
        f'<path d="M{"L".join(pts)}Z" fill="url(#gold)" stroke="#fff7d6" stroke-width="1.5"/>'
        f'<circle cx="{f(cx)}" cy="{f(cy)}" r="7" fill="#04140f"/>'
        f'<circle cx="{f(cx)}" cy="{f(cy)}" r="40" fill="url(#eyeglow)" opacity="0">'
        f'<animate attributeName="opacity" values="0;.7;0" dur="6s" begin="{i * 1.3}s" repeatCount="indefinite"/></circle>'
    )


def medal(i, m):
    key, kind, motto, title, sub = m
    cx, CY = POS[i]
    ring = R - 16
    shine_begin = f"{i * 1.25}s"
    ribbon_top, ribbon_bot = CY - 186, CY - R + 14
    sk = math.tan(math.radians(18)) * (CY - POS[0][1])      # the shine is skewed: keep it on the disc in the second row
    rib = (
        f'<path d="M{f(cx - 50)} {ribbon_top}H{f(cx - 8)}L{f(cx + 14)} {f(ribbon_bot)}H{f(cx - 24)}Z" fill="url(#ribbon)"/>'
        f'<path d="M{f(cx + 50)} {ribbon_top}H{f(cx + 8)}L{f(cx - 14)} {f(ribbon_bot)}H{f(cx + 24)}Z" fill="url(#ribbon2)"/>'
        f'<path d="M{f(cx - 34)} {ribbon_top}L{f(cx - 2)} {f(ribbon_bot)}M{f(cx + 34)} {ribbon_top}L{f(cx + 2)} {f(ribbon_bot)}" '
        f'stroke="#e8c766" stroke-width="2" opacity=".85"/>'
        f'<rect x="{f(cx - 54)}" y="{ribbon_top - 6}" width="108" height="10" rx="3" fill="url(#gold)"/>'
    )
    return f"""
  <g>
    <title>{title.title()}: {sub}</title>
    {rib}
    <g>
      <path d="{rays(cx, CY, 36, R - 6, R + 26, 0.035)}" fill="url(#gold)" opacity=".35"/>
      <animateTransform attributeName="transform" type="rotate" from="0 {f(cx)} {f(CY)}" to="{'-' if i % 2 else ''}360 {f(cx)} {f(CY)}" dur="90s" repeatCount="indefinite"/>
    </g>
    <circle cx="{f(cx)}" cy="{f(CY)}" r="{R + 4}" fill="#02130e" opacity=".7" filter="url(#soft)"/>
    <circle cx="{f(cx)}" cy="{f(CY)}" r="{R}" fill="url(#goldr)"/>
    <g fill="#7a5a10" opacity=".75">{dentils(cx, CY, R - 3, 60)}</g>
    <circle cx="{f(cx)}" cy="{f(CY)}" r="{R - 9}" fill="none" stroke="#fff3c4" stroke-width="1.2" opacity=".8"/>
    <circle cx="{f(cx)}" cy="{f(CY)}" r="{ring + 12}" fill="url(#goldr2)"/>
    <path id="arc{i}" d="M{f(cx - ring)} {f(CY)}A{ring} {ring} 0 1 1 {f(cx + ring)} {f(CY)}" fill="none"/>
    <text class="s" font-size="13" font-weight="700" letter-spacing="3" fill="#3b2a06">
      <textPath href="#arc{i}" startOffset="50%" text-anchor="middle">{motto}</textPath></text>
    <text x="{f(cx)}" y="{f(CY + ring - 4)}" text-anchor="middle" class="s" font-size="11" fill="#3b2a06">★ ★ ★</text>
    <circle cx="{f(cx)}" cy="{f(CY)}" r="{ring - 8}" fill="url(#field)" stroke="#5c430b" stroke-width="2"/>
    {emblem(kind, cx, CY, i)}
    <g clip-path="url(#disc{i})">
      <rect x="{f(cx - R - 60 + sk)}" y="{f(CY - R)}" width="46" height="{2 * R}" fill="url(#shine)" transform="skewX(-18)" opacity="0">
        <animate attributeName="x" values="{f(cx - R - 40 + sk)};{f(cx + R + 90 + sk)}" dur="1.6s" begin="{shine_begin};shine{i}.end+5s" id="shine{i}" fill="freeze"/>
        <animate attributeName="opacity" values="0;.9;.9;0" keyTimes="0;.15;.8;1" dur="1.6s" begin="{shine_begin};shine{i}.end+5s"/>
      </rect>
    </g>
    <text x="{f(cx)}" y="{CY + R + 52}" text-anchor="middle" class="s" font-size="16" font-weight="700" letter-spacing="1.2" fill="url(#goldt)">{title}</text>
    <text x="{f(cx)}" y="{CY + R + 74}" text-anchor="middle" class="u" font-size="12.5" fill="#6ee7b7">{sub}</text>
  </g>"""


def build():
    clips = "".join(f'<clipPath id="disc{i}"><circle cx="{f(x)}" cy="{y}" r="{R}"/></clipPath>' for i, (x, y) in enumerate(POS))
    body = "".join(medal(i, m) for i, m in enumerate(MEDALS))
    label = "; ".join(f"{m[3].title()}: {m[4]}" for m in MEDALS)
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="Honours of KRILIKD Factory - {label}">
  <!-- generated by AutoSystemBoost docs/assets/brand/build_medals.py; edit the script, not this file -->
  <defs>
    <style>.s {{ font-family: {SERIF}; }} .u {{ font-family: 'Segoe UI', Roboto, Helvetica, Arial, sans-serif; }}</style>
    <radialGradient id="bg" cx="50%" cy="45%" r="75%">
      <stop offset="0" stop-color="#0a2e23"/><stop offset=".6" stop-color="#051811"/><stop offset="1" stop-color="#020807"/>
    </radialGradient>
    <linearGradient id="gold" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#fff3c4"/><stop offset=".35" stop-color="#f2c94c"/>
      <stop offset=".7" stop-color="#c9971c"/><stop offset="1" stop-color="#8a6510"/>
    </linearGradient>
    <linearGradient id="goldv" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#8a6510"/><stop offset=".45" stop-color="#ffe9a3"/><stop offset="1" stop-color="#9c7414"/>
    </linearGradient>
    <linearGradient id="goldt" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#fff3c4"/><stop offset="1" stop-color="#d4a02a"/>
    </linearGradient>
    <radialGradient id="goldr" cx="38%" cy="32%" r="80%">
      <stop offset="0" stop-color="#fff6d0"/><stop offset=".35" stop-color="#f0c247"/>
      <stop offset=".75" stop-color="#b8860b"/><stop offset="1" stop-color="#6e4f0a"/>
    </radialGradient>
    <radialGradient id="goldr2" cx="40%" cy="35%" r="75%">
      <stop offset="0" stop-color="#ffe79a"/><stop offset=".6" stop-color="#d8a628"/><stop offset="1" stop-color="#93690e"/>
    </radialGradient>
    <radialGradient id="field" cx="45%" cy="40%" r="70%">
      <stop offset="0" stop-color="#0d3b2e"/><stop offset=".7" stop-color="#062019"/><stop offset="1" stop-color="#031210"/>
    </radialGradient>
    <radialGradient id="eyeglow">
      <stop offset="0" stop-color="#fff7d6" stop-opacity=".9"/><stop offset="1" stop-color="#f2c94c" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="ribbon" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#03231b"/><stop offset=".5" stop-color="#0f766e"/><stop offset="1" stop-color="#053b30"/>
    </linearGradient>
    <linearGradient id="ribbon2" x1="1" y1="0" x2="0" y2="0">
      <stop offset="0" stop-color="#021a14"/><stop offset=".5" stop-color="#0d5f55"/><stop offset="1" stop-color="#04302a"/>
    </linearGradient>
    <linearGradient id="shine" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#ffffff" stop-opacity="0"/><stop offset=".5" stop-color="#ffffff" stop-opacity=".75"/>
      <stop offset="1" stop-color="#ffffff" stop-opacity="0"/>
    </linearGradient>
    <filter id="soft" x="-40%" y="-40%" width="180%" height="180%"><feGaussianBlur stdDeviation="9"/></filter>
    <pattern id="dots" width="26" height="26" patternUnits="userSpaceOnUse"><circle cx="2" cy="2" r="1" fill="#34d399" opacity=".12"/></pattern>
    {clips}
  </defs>
  <rect width="{W}" height="{H}" rx="26" fill="url(#bg)"/>
  <rect width="{W}" height="{H}" rx="26" fill="url(#dots)"/>
  <rect x="1" y="1" width="{W - 2}" height="{H - 2}" rx="25" fill="none" stroke="#c9971c" stroke-opacity=".35"/>{body}
</svg>
"""


if __name__ == "__main__":
    with open("medals.svg", "w") as out:
        out.write(build())
