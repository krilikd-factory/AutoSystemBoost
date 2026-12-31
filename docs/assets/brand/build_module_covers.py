#!/usr/bin/env python3
"""Animated README covers of KRINTEGRITY and KriSUSFS, in the look of the ASB, KriZygisk and kernel covers.

usage: python3 build_module_covers.py KEY REPO_ROOT [--frames DIR | --card]      (KEY: krintegrity or krisusfs)
--card writes only banner.png and docs/banner/card-zones.txt.

Writes into the repository of the module:
  docs/assets/readme-cover.svg      1672x941, animated, shown on top of the README
  docs/assets/readme-stack-1..5.svg the "one system" row that joins it from below (build_covers.py)
  banner.png                        1672x941, still: the card cover the root manager loads through
                                    banner= in module.prop
and prints the README markup of the row. --frames also saves a few moments of the animation there.

One still picture (background, traces, pills, title) is rendered by Chromium and embedded; all that
moves is drawn over it as vectors, so it stays sharp at any width:
  KRINTEGRITY  the mark in a vault lock: three verdicts are sealed one after another, BASIC, DEVICE,
               STRONG, and each one shoots a pair of bolts home.
  KriSUSFS      the mark watches four traces of root; its look passes over them and each one fades
               into an empty outline.
The mark is icon_<key>.svg (the same file as the module's webroot/icon.svg, both written by build_marks.py)
and is never redrawn; the iris of KriSUSFS is a group of its own there, so that the eye can look around.
SukiSU Nova draws banner.png behind the whole module card, cropped around its centre, under a veil that is
92% opaque on the left, 78% in the middle and 45% on the right. So the mark stands in the free top between
the author line and the switch, and the name in the free row between the buttons (CARD_*; the boxes are in
docs/banner/card-zones.txt of the module). Check a change with KriZygisk docs/banner/preview.js, a mock of
that card in both of its looks.
The words come from the README of each module: change them here when the README changes.

GitHub shows the file through <img>: no scripts, no other files, no web fonts. So the lettering of the
moving parts is turned into outlines. Without animation (prefers-reduced-motion) every part rests in
its final state. Needs: Node with playwright, the fonts Inter Display, DejaVu Sans Mono and Noto Color
Emoji, Python with Pillow and fontTools.
"""
import json
import math
import re
import subprocess
import sys
import tempfile
from pathlib import Path

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.ttLib import TTFont
from PIL import Image

from build_covers import H_BANNER, STYLE, SYSTEM, W, defs, jpeg_uri, motion_dot, particles, title_sweep, write_row
from projects import module_mark

H = H_BANNER
CX, CY = 836, 545                 # the centre of the mark and of its rings
R = 236                           # the outer ring
MARK = 1.48                       # the mark is 256 units wide, its hexagon 84 units from centre to tip
# The card covers of the four modules share one grid (KriZygisk docs/banner/build_svg.py repeats it):
CARD_AXIS = 864                   # the mark and the name share one axis, a hair right of the middle: the free row starts after two buttons
CARD_NAME = (CARD_AXIS - 293, 586)  # x and width of the slot of the name, between the buttons of the card
CARD_STRETCH, CARD_CAP = 1.45, 126  # the letters are taller than in the font, at most this tall
CARD_BASE, CARD_SUB = 680, (730, 38)  # baseline of the name; baseline and font size of the line under it
CARD_MARK = (CARD_AXIS, 296, 194 / 173)  # centre and scale of the mark, between the author line and the switch: a hexagon 194 px high
CARD_ART = 704                    # centre line of the drawing under the description
LANE = 852                        # centre line of the seals (KRINTEGRITY) and of the traces (KriSUSFS)
FLOOR = 884
PILL_Y = (266, 360, 454, 548, 642, 736)
CYCLE = 10                        # seconds, one round of the story

HERE = Path(__file__).resolve().parent

COVERS = {
    "krintegrity": {
        "title": "KRINTEGRITY", "card": "for Play Integrity", "spacing": 6, "sub": "PLAY INTEGRITY · TEE · KEYSTORE",
        "label": "KRINTEGRITY, Play Integrity and keystore attestation in one module: ",
        "ring": "PLAY INTEGRITY · ATTESTATION · KEYSTORE · KEYBOX · TEE · ",
        "left": ("🏅 <b>BASIC</b> · DEVICE · STRONG", "🔐 <b>Software TEE</b> built in", "🗝️ <b>Keybox</b> · catalog + checks",
                 "📱 <b>Pixel profile</b> · your pick", "🎬 <b>Widevine L1</b> · Qualcomm", "🧷 <b>Known conflicts</b> handled"),
        "right": ("🧩 <b>Four backends</b> · bundled", "🔁 <b>Two engines</b> · one active", "🎯 <b>Target list</b> · automatic",
                  "🔎 <b>Readiness</b> in WebUI", "📲 <b>KSU</b> · APatch · Magisk", "🤝 <b>KriSUSFS</b> yields props"),
    },
    "krisusfs": {
        "title": "KriSUSFS", "card": "for KernelSU", "spacing": 4, "sub": "SUSFS · root hiding for KernelSU",
        "label": "KriSUSFS, lean SUSFS root hiding for KernelSU: ",
        "ring": "MOUNTS · PATHS · MAPS · UNAME · SELINUX · AVC LOG · ",
        "left": ("🗂️ <b>Mounts</b> · kernel umount", "📁 <b>/data/adb</b> · per app", "🗺️ <b>Maps</b> · on-disk .so files",
                 "🧬 <b>uname</b> · matches the KMI", "🛡️ <b>SELinux</b> · AVC log", "🔌 <b>adb socket</b> · per app"),
        "right": ("🪶 <b>No idle polling</b> · inotify", "🧼 <b>/sdcard</b> cleaned at boot", "📝 <b>Your own</b> path lists",
                  "🎛️ <b>WebUI</b> · three themes", "🧹 <b>Uninstall</b> removes its data", "🤝 <b>Yields</b> to KRINTEGRITY"),
    },
}


# ---- lettering as outlines
def font_file(name):
    out = subprocess.run(["fc-match", "-f", "%{family}|%{file}", name], capture_output=True, text=True, check=True).stdout
    family, path = out.split("|")
    if name.split(":")[0] not in family:
        raise SystemExit(f"font not installed: {name} (found {family})")
    return path


class Letters:
    def __init__(self, name):
        self.font = TTFont(font_file(name))
        self.glyphs, self.cmap = self.font.getGlyphSet(), self.font.getBestCmap()
        self.em = self.font["head"].unitsPerEm

    def run(self, text, size, spacing=0):
        """[(outline, offset, advance)] and the width of the line, in px."""
        k, x, out = size / self.em, 0, []
        for ch in text:
            g = self.glyphs[self.cmap[ord(ch)]]
            pen = SVGPathPen(self.glyphs, ntos=lambda v: f"{v:.0f}")
            g.draw(pen)
            out.append((pen.getCommands(), x, g.width * k))
            x += g.width * k + spacing
        return out, x - spacing

    def line(self, text, size, x, y, attrs="", spacing=0, anchor=.5):
        run, w = self.run(text, size, spacing)
        k = size / self.em
        return (f'<g {attrs}>' + "".join(f'<path transform="translate({x - w * anchor + dx:.1f} {y}) scale({k:.5f} {-k:.5f})" d="{d}"/>'
                                         for d, dx, _ in run if d) + "</g>")

    def circle(self, text, size, r, attrs=""):
        """The text once around a circle at 0,0, the letters standing on the radius r; spread evenly."""
        run, w = self.run(text, size)
        gap = (2 * math.pi * r - w) / len(run)
        k, s, out = size / self.em, 0, []
        for d, _, adv in run:
            a = (s + adv / 2) / r
            if d:
                out.append(f'<path transform="rotate({math.degrees(a):.2f}) translate({-adv / 2:.1f} {-r}) scale({k:.5f} {-k:.5f})" d="{d}"/>')
            s += adv + gap
        return f"<g {attrs}>" + "".join(out) + "</g>"


# ---- the still picture under the motion
def scene(c):
    rays = []
    for i in range(56):
        a = -math.pi / 2 + (i - 27.5) / 27.5 * math.pi
        op = .04 + .09 * (.5 + .5 * math.sin(i * 1.7))
        rays.append(f'<line x1="{CX}" y1="{CY}" x2="{CX + math.cos(a) * 2000:.0f}" y2="{CY + math.sin(a) * 2000:.0f}" '
                    f'stroke="#00f0b4" stroke-opacity="{op:.3f}" stroke-width="{.8 + i % 3 * .5:.1f}"/>')
    lines = "".join(
        f'<path d="{d}" fill="none" stroke="#00f0b4" stroke-opacity=".5" stroke-width="2.2" filter="url(#glow)"/>'
        f'<circle cx="{nx:.0f}" cy="{ny:.0f}" r="5" fill="#04140e" stroke="#65efc9" stroke-width="2"/>'
        for d, (nx, ny) in traces())
    rings = "".join(f'<ellipse cx="{CX}" cy="{FLOOR}" rx="{r}" ry="{r * .1:.0f}" fill="none" stroke="#00f0b4" '
                    f'stroke-opacity="{o}" stroke-width="{w}"/>' for r, o, w in ((330, .4, 2.6), (440, .24, 2), (570, .14, 1.4), (720, .08, 1)))
    pills = "".join(f'<div class="chip" style="{side}:64px;top:{y}px">{t}</div>'
                    for side in ("left", "right") for y, t in zip(PILL_Y, c[side]))
    t1 = f'top:50px;padding-left:{c["spacing"]}px;font-size:132px;font-weight:900;letter-spacing:{c["spacing"]}px;--fs:132px;--sw:1.4px'
    t2 = "top:190px;font-size:40px;font-weight:700;letter-spacing:5px;--fs:40px;--sw:.9px"
    return f'''<!doctype html><html><head><meta charset="utf-8"><style>
html,body{{margin:0;width:{W}px;height:{H}px;overflow:hidden;background:#010805}}
svg{{position:absolute;inset:0}}
.t{{position:absolute;left:0;right:0;text-align:center;font-family:"Inter Display";white-space:nowrap;line-height:1}}
.g{{color:transparent;background:linear-gradient(180deg,rgba(255,255,255,.98) 0%,rgba(236,255,248,.88) 40%,rgba(160,255,220,.66) 72%,rgba(0,240,180,.55) 100%);-webkit-background-clip:text;background-clip:text;
  -webkit-text-stroke:var(--sw) rgba(255,255,255,.6);filter:drop-shadow(0 1px 0 rgba(255,255,255,.35)) drop-shadow(0 calc(var(--fs)*.05) calc(var(--fs)*.14) rgba(0,0,0,.6)) drop-shadow(0 0 calc(var(--fs)*.22) rgba(0,240,180,.32))}}
.hl{{color:transparent;background:linear-gradient(180deg,rgba(255,255,255,.9),rgba(255,255,255,0) 40%);-webkit-background-clip:text;background-clip:text;mix-blend-mode:screen}}
.chip{{position:absolute;padding:14px 26px;border-radius:26px;font:600 26px "Inter Display";letter-spacing:1px;color:#eafff8;white-space:nowrap;
  backdrop-filter:blur(14px) saturate(160%);background:linear-gradient(180deg,rgba(255,255,255,.14),rgba(255,255,255,.04)),rgba(2,16,11,.35);
  box-shadow:inset 0 2px 0 rgba(255,255,255,.45),inset 0 0 0 1.5px rgba(255,255,255,.2),0 16px 40px rgba(0,0,0,.45)}}
.chip b{{color:#00f0b4;font-weight:800}}
</style></head><body>
<svg width="{W}" height="{H}" viewBox="0 0 {W} {H}" xmlns="http://www.w3.org/2000/svg"><defs>
 <radialGradient id="bg" cx="50%" cy="58%" r="75%"><stop offset="0" stop-color="#0d4a34"/><stop offset=".35" stop-color="#06261b"/><stop offset=".75" stop-color="#02120c"/><stop offset="1" stop-color="#010805"/></radialGradient>
 <radialGradient id="halo"><stop offset="0" stop-color="#00f0b4" stop-opacity=".42"/><stop offset=".5" stop-color="#00f0b4" stop-opacity=".1"/><stop offset="1" stop-color="#00f0b4" stop-opacity="0"/></radialGradient>
 <pattern id="dots" width="18" height="18" patternUnits="userSpaceOnUse"><circle cx="9" cy="9" r="1.3" fill="#00f0b4" fill-opacity=".22"/></pattern>
 <radialGradient id="dm0" cx="50%" cy="50%" r="60%"><stop offset="0" stop-color="#fff" stop-opacity="0"/><stop offset=".45" stop-color="#fff" stop-opacity=".15"/><stop offset="1" stop-color="#fff" stop-opacity=".9"/></radialGradient>
 <mask id="dm"><rect width="{W}" height="{H}" fill="url(#dm0)"/></mask>
 <filter id="glow" x="-20%" y="-50" width="140%" height="200" filterUnits="userSpaceOnUse"><feGaussianBlur stdDeviation="3"/></filter>
 <filter id="big" x="-100%" y="-200%" width="300%" height="500%"><feGaussianBlur stdDeviation="18"/></filter>
</defs>
<rect width="{W}" height="{H}" fill="url(#bg)"/>{''.join(rays)}
<rect width="{W}" height="{H}" fill="url(#dots)" mask="url(#dm)"/>
<ellipse cx="{CX}" cy="{CY}" rx="520" ry="380" fill="url(#halo)"/>
{rings}<ellipse cx="{CX}" cy="{FLOOR}" rx="330" ry="30" fill="#00f0b4" opacity=".24" filter="url(#big)"/>
{lines.replace(' filter="url(#glow)"', '')}
</svg>
<div class="t g" style="{t1}">{c["title"]}</div><div class="t hl" style="{t1}">{c["title"]}</div>
<div class="t g" style="{t2}">{c["sub"]}</div><div class="t hl" style="{t2}">{c["sub"]}</div>
{pills}</body></html>'''


def traces():
    """From the edge behind each pill to the outer ring: (path, its first node)."""
    out = []
    for side in (-1, 1):
        for y in PILL_Y:
            py = y + 29
            ye = CY + (py - CY) * .5
            xe = CX + side * (math.sqrt((R + 16) ** 2 - (ye - CY) ** 2))
            x0, xn = (0 if side < 0 else W), CX + side * 332
            out.append((f"M{x0} {py} L{xn} {py} L{CX + side * 288} {ye:.0f} L{xe:.0f} {ye:.0f}", (xn, py)))
    return out


# ---- the card cover
def card_art(name):
    """The drawing under the description, along the whole width, no words in it."""
    y, out = CARD_ART, []
    if name == "krintegrity":                      # a certificate chain: hexagon links, every third one sealed
        step, a = 148, 84
        def link(x, r):
            return " ".join(f"{x + math.cos(math.radians(d)) * r:.1f},{y + math.sin(math.radians(d)) * r * .86:.1f}" for d in range(0, 360, 60))
        for i in range(-1, 13):
            x, gold = i * step + 30, i % 3 == 1
            out.append(f'<polygon points="{link(x, a)}" fill="#0c5a41" fill-opacity=".22" stroke="{"url(#gold)" if gold else "url(#mint)"}" '
                       f'stroke-width="{10 if gold else 8}" stroke-linejoin="round"/>')
            if gold:
                out.append(f'<path d="M{x - 24} {y + 1} l17 18 l32 -36" fill="none" stroke="url(#gold)" stroke-width="10" stroke-linecap="round" stroke-linejoin="round"/>')
    else:                                          # a line of eyes, each one more hidden than the one before
        w = 210
        for i in range(8):
            x, k = i * w, i / 7
            eye = f"M{x} {y} C{x + 60} {y - 98} {x + w - 60} {y - 98} {x + w} {y} C{x + w - 60} {y + 98} {x + 60} {y + 98} {x} {y} Z"
            dash = "" if i < 2 else f' stroke-dasharray="{26 - 2.6 * i:.0f} {4 + 2.6 * i:.0f}"'
            out.append(f'<path d="{eye}" fill="#0c5a41" fill-opacity="{.3 * (1 - k):.2f}" stroke="url(#mint)" stroke-opacity="{1 - .5 * k:.2f}" stroke-width="8" stroke-linecap="round"{dash}/>'
                       f'<circle cx="{x + w / 2}" cy="{y}" r="33" fill="none" stroke="url(#gold)" stroke-opacity="{1 - .55 * k:.2f}" stroke-width="9"{dash}/>'
                       f'<circle cx="{x + w / 2}" cy="{y}" r="11" fill="#ffe9ad" fill-opacity="{1 - k:.2f}"/>')
    return "".join(out)


def card(name, inter):
    mx, my, ms = CARD_MARK
    mark = module_mark(HERE / f"icon_{name}.svg")
    return card_scene(card_title(COVERS[name]["title"], COVERS[name]["card"], inter), card_art(name), (mx, my),
                      f'<g transform="translate({mx} {my}) scale({ms:.4f}) translate(-128 -128)">{mark}</g>')


def card_fit(text, inter, stretch=CARD_STRETCH, spacing=-1, size=100):
    """(kx, ky, width, height) of the name: as wide as its slot, the letters `stretch` times as tall as in the
    font, never taller than CARD_CAP."""
    width = inter.run(text, size, spacing)[1]
    cap = inter.font["OS/2"].sCapHeight / inter.em * size
    kx = min(CARD_NAME[1] / width, CARD_CAP / cap / stretch)
    return kx, kx * stretch, width * kx, cap * kx * stretch


def card_title(text, sub, inter, stretch=CARD_STRETCH, up=0):
    """The name and the line under it, in the glass lettering of the covers. A card with one line of description
    is lower: there both lines stand `up` px higher."""
    # drawn as outlines; the gradient runs from y 1 to y 0, because the outlines are upside down
    def line(text, kx, ky, w, base, spacing):
        def draw(attrs):
            x = CARD_NAME[0] + (CARD_NAME[1] - w) / 2
            return f'<g transform="translate({x:.1f} {base}) scale({kx:.4f} {ky:.4f})">{inter.line(text, 100, 0, 0, attrs, spacing, 0)}</g>'
        return (f'<g opacity=".5" filter="url(#lit)">{draw('fill="#19e6a8"')}</g>'
                + draw('fill="url(#glass)" stroke="#fff" stroke-opacity=".6" stroke-width="16"'))
    kx, ky, w, _ = card_fit(text, inter, stretch)
    k = CARD_SUB[1] / 100
    return line(text, kx, ky, w, CARD_BASE - up, -1) + line(sub, k, k, inter.run(sub, 100, 6)[1] * k, CARD_SUB[0] - up, 6)


def card_box(text, sub, inter, stretch=CARD_STRETCH, up=0):
    """The box of both lines, for preview.js."""
    _, _, w, h = card_fit(text, inter, stretch)
    w = max(w, inter.run(sub, 100, 6)[1] * CARD_SUB[1] / 100)
    return f"{CARD_NAME[0] + (CARD_NAME[1] - w) / 2:.0f},{CARD_BASE - up - h:.0f},{w:.0f},{CARD_SUB[0] + 10 - CARD_BASE + h:.0f}"


def card_scene(title, art, centre, mark):
    """The card cover: background, rays from the mark, the drawing under the description, name and mark.
    AutoSystemBoost's docs/banner/build_card.py builds banner2.png from it too."""
    mx, my = centre
    rays = "".join(f'<path d="M{mx} {my} L{mx + math.cos(a) * 1900:.0f} {my + math.sin(a) * 1900:.0f}" stroke="#00f0b4" stroke-opacity="{.05 + .05 * math.sin(i * 1.7):.3f}" stroke-width="2"/>'
                   for i, a in ((i, 2 * math.pi * i / 64) for i in range(64)))
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}"><defs>
 <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#020b08"/><stop offset=".55" stop-color="#05170f"/><stop offset="1" stop-color="#03100c"/></linearGradient>
 <radialGradient id="under" cx=".5" cy=".8" r=".6"><stop offset="0" stop-color="#0c5a41" stop-opacity=".6"/><stop offset="1" stop-color="#0c5a41" stop-opacity="0"/></radialGradient>
 <radialGradient id="aura"><stop offset="0" stop-color="#19e6a8" stop-opacity=".1"/><stop offset=".42" stop-color="#19e6a8" stop-opacity=".42"/><stop offset="1" stop-color="#19e6a8" stop-opacity="0"/></radialGradient>
 <linearGradient id="glass" x1="0" y1="1" x2="0" y2="0"><stop offset="0" stop-color="#fff"/><stop offset=".6" stop-color="#fff"/><stop offset="1" stop-color="#8dffdc"/></linearGradient>
 <linearGradient id="gold" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#ffefb8"/><stop offset="1" stop-color="#c8963f"/></linearGradient>
 <linearGradient id="mint" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#5ff0c2"/><stop offset="1" stop-color="#17a57a"/></linearGradient>
 <linearGradient id="gap" x1="0" y1="0" x2="1" y2="0"><stop offset=".28" stop-color="#fff"/><stop offset=".36" stop-color="#222"/><stop offset=".7" stop-color="#222"/><stop offset=".78" stop-color="#fff"/></linearGradient>
 <mask id="aside" maskUnits="userSpaceOnUse" x="0" y="0" width="{W}" height="{H}"><rect width="{W}" height="{H}" fill="url(#gap)"/></mask>
 <filter id="soft" x="-10%" y="-60%" width="120%" height="220%"><feGaussianBlur stdDeviation="9"/></filter>
 <!-- the veil of the manager leaves about a fifth of the light: the mark is lit up to stay readable under it -->
 <filter id="bright" x="-10%" y="-10%" width="120%" height="120%" color-interpolation-filters="sRGB"><feComponentTransfer><feFuncR type="linear" slope="1.3"/><feFuncG type="linear" slope="1.3"/><feFuncB type="linear" slope="1.3"/></feComponentTransfer></filter>
 <radialGradient id="shade"><stop offset="0" stop-color="#010604" stop-opacity=".9"/><stop offset=".6" stop-color="#010604" stop-opacity=".7"/><stop offset="1" stop-color="#010604" stop-opacity="0"/></radialGradient>
 <filter id="lit" x="-20%" y="-60%" width="140%" height="220%"><feGaussianBlur stdDeviation="7"/></filter>
</defs>
<rect width="{W}" height="{H}" fill="url(#bg)"/><rect width="{W}" height="{H}" fill="url(#under)"/>{rays}
<g mask="url(#aside)"><g filter="url(#soft)" opacity=".5">{art}</g>{art}</g>
<ellipse cx="{mx}" cy="{CARD_BASE - 45}" rx="430" ry="170" fill="url(#shade)"/>
<circle cx="{mx}" cy="{my}" r="235" fill="url(#aura)"/>
{title}
<g filter="url(#bright)">{mark}</g>
</svg>'''


def card_zones(name, inter):
    x, y, k = CARD_MARK
    w, h = 153 * k, 173 * k                        # the hexagon with its gold rim
    return ("Where the name and the mark stand on /banner.png (px of the 1672x941 cover), for KriZygisk docs/banner/preview.js.\n"
            f"name={card_box(COVERS[name]['title'], COVERS[name]['card'], inter)} icon={x - w / 2:.0f},{y - h / 2:.0f},{w:.0f},{h:.0f}\n")


# ---- motion
def key(name, frames, dur=CYCLE, ease="ease-in-out"):
    """A CSS class and its keyframes; frames: {seconds or (seconds, ...): declarations}."""
    body = " ".join(", ".join(f"{t / dur * 100:g}%" for t in (ts if isinstance(ts, tuple) else (ts,))) + f" {{ {d} }}"
                    for ts, d in frames.items())
    return f"    .{name} {{ animation: {name} {dur}s {ease} infinite; }}\n    @keyframes {name} {{ {body} }}\n"


SPIN = ("    .spin { animation: spin 70s linear infinite; }\n    .back { animation: spin 110s linear infinite reverse; }\n"
        "    .fast { animation: spin 7s linear infinite; }\n    @keyframes spin { to { transform: rotate(360deg); } }\n"
        "    @media (prefers-reduced-motion: reduce) { .mo { display: none; } }\n")


def ticks(n=72):
    out = []
    for i in range(n):
        a = 2 * math.pi * i / n
        r0 = R - (16 if i % 6 == 0 else 8)
        out.append(f"M{math.cos(a) * r0:.1f} {math.sin(a) * r0:.1f} L{math.cos(a) * R:.1f} {math.sin(a) * R:.1f}")
    return " ".join(out)


def rings(c, inter):
    """The ring around the mark: ticks one way, the words the other way."""
    return f'''<circle r="{R + 2}" fill="#03140e" fill-opacity=".45"/>
      <circle r="{R + 6}" fill="none" stroke="#34d399" stroke-opacity=".55" stroke-width="2.5"/>
      <g class="spin"><path d="{ticks()}" stroke="#6ee7b7" stroke-opacity=".75" stroke-width="2.5"/></g>
      <circle r="{R - 58}" fill="none" stroke="#34d399" stroke-opacity=".35" stroke-width="1.5"/>
      <g class="back">{inter.circle(c["ring"], 22, R - 46, 'fill="#a7f3d0" fill-opacity=".9"')}</g>'''


def gloss():
    """A band of light that crosses the hexagon of the mark."""
    return (f'<clipPath id="hex"><path d="M128 44 L202 86 L202 170 L128 212 L54 170 L54 86 Z"/></clipPath>'
            f'<g clip-path="url(#hex)"><rect class="shine" x="-70" y="20" width="56" height="220" fill="url(#band)" opacity=".5"/></g>')


SHINE = key("shine", {0: "transform: translateX(0) skewX(-18deg);", (3, 10): "transform: translateX(400px) skewX(-18deg);"})


def place_mark(body):
    return f'<g transform="scale({MARK}) translate(-128 -128)">{body}{gloss()}</g>'


def trace_dots():
    return '<g class="mo">' + "".join(motion_dot(re.sub(r"^M\d+ \d+ L", "M", d), 1.9, round(i * .77 % 4.6, 2), 7)
                                      for i, (d, _) in enumerate(traces())) + "</g>"   # from the node on, clear of the pill


def krintegrity_fx(c, inter, mono):
    css, seals, bolts = SPIN + SHINE, [], []
    names, sw, gap = ("BASIC", "DEVICE", "STRONG"), 212, 34
    x0 = CX - (3 * sw + 2 * gap) / 2
    gold = 'stroke="url(#mk-gold)"'
    for i, name in enumerate(names):
        t = 1.2 + i * 1.5                              # the moment this verdict is sealed
        off, on, end = "opacity: .38;", "opacity: 1;", CYCLE - .5
        css += key(f"seal{i}", {(0, t): off, (t + .3, end): on, CYCLE: off})
        css += key(f"tick{i}", {(0, t): "stroke-dashoffset: 34;", (t + .45, end): "stroke-dashoffset: 0;", CYCLE: "stroke-dashoffset: 34;"})
        css += key(f"wave{i}", {(0, t): "opacity: 0; transform: scale(1);", t + .15: "opacity: 1; transform: scale(1);",
                                (t + 1.1, CYCLE): "opacity: 0; transform: scale(1.22, 1.6);"}, ease="ease-out")
        css += f"    .wave{i} {{ transform-box: fill-box; transform-origin: center; }}\n"
        css += key(f"bolt{i}", {(0, t): "transform: translateX(13px); opacity: .45;", (t + .22, end): "transform: translateX(0); opacity: 1;",
                                CYCLE: "transform: translateX(13px); opacity: .45;"},
                   ease="cubic-bezier(.6,0,.2,1.3)")
        x, strong = x0 + i * (sw + gap), i == 2
        line = gold if strong else 'stroke="#34d399"'
        if i:
            seals.append(f'<path class="flow" d="M{x - gap + 3} {LANE} H{x - 3}" stroke="#6ee7b7" stroke-width="4"/>')
        seals.append(f'<rect class="wave{i}" x="{x}" y="{LANE - 32}" width="{sw}" height="64" rx="32" fill="none" {line} stroke-width="3" opacity="0"/>'
                     f'<rect x="{x}" y="{LANE - 32}" width="{sw}" height="64" rx="32" fill="#04180f"/>'
                     f'<g class="seal{i}"><rect x="{x}" y="{LANE - 32}" width="{sw}" height="64" rx="32" fill="url(#card)" {line} stroke-width="3"/>'
                     f'<circle cx="{x + 34}" cy="{LANE}" r="19" fill="{"url(#mk-gold)" if strong else "#34d399"}"/>'
                     f'<path class="tick{i}" d="M{x + 25} {LANE + 1} l7 7 l12 -14" fill="none" stroke="#032018" stroke-width="5" '
                     f'stroke-dasharray="34" stroke-linecap="round" stroke-linejoin="round"/>'
                     + inter.line(name, 29, x + 62, LANE + 10, f'fill="{"#ffefb8" if strong else "#ecfdf5"}"', 1.5, 0) + "</g>")
        # a pair of bolts of the lock, opposite each other
        for a in (i * 60 - 60, i * 60 + 120):
            bolts.append(f'<g transform="rotate({a + 30})"><g class="bolt{i}"><rect x="140" y="-13" width="34" height="26" rx="7" '
                         f'fill="url(#mk-gold)" stroke="#5b3f12" stroke-opacity=".6" stroke-width="1.5"/>'
                         f'<path d="M150 -6 V6 M158 -6 V6" stroke="#5b3f12" stroke-opacity=".55" stroke-width="2.5"/></g></g>')
    done = 4.2 + .2
    css += key("open", {(0, done): "opacity: 0; transform: scale(.7);", done + .25: "opacity: .95; transform: scale(.85);",
                        (done + 1.7, CYCLE): "opacity: 0; transform: scale(1.45);"}, ease="ease-out")
    css += key("lit", {(0, done): "opacity: 0;", (done + .3, CYCLE - .5): "opacity: 1;", CYCLE: "opacity: 0;"})
    hexagon = " ".join(f"{math.cos(math.radians(a)) * 152:.1f},{math.sin(math.radians(a)) * 152:.1f}" for a in range(30, 390, 60))
    body = [f'<g transform="translate({CX} {CY})">', rings(c, inter),
            f'<circle class="open" r="{R}" fill="none" stroke="#ffefb8" stroke-width="5" opacity="0" filter="url(#glow)"/>',
            f'<circle class="lit" r="{R + 6}" fill="none" {gold} stroke-width="4.5" filter="url(#glow)"/>',
            *bolts, f'<polygon class="flow" points="{hexagon}" fill="none" {gold} stroke-opacity=".7" stroke-width="2.5"/>',
            place_mark(module_mark(HERE / "icon_krintegrity.svg")), "</g>", *seals]
    return css, "\n    ".join(body)


def krisusfs_fx(c, inter, mono):
    words, size, gap = ("/data/adb", "mounts", "/proc/self/maps", "uname"), 23, 24
    widths = [mono.run(w, size)[1] + 52 for w in words]
    x = CX - (sum(widths) + gap * (len(words) - 1)) / 2
    ey = CY + 12 * MARK                                # the pupil: 12 units under the middle of the icon
    css, tags = SPIN + SHINE, []
    look, iris = {(0, .5): "transform: rotate(0deg); opacity: 0;"}, {(0, .5): "transform: translate(0, 0);"}
    for i, (word, w) in enumerate(zip(words, widths)):
        t, cx, end = 1.4 + i * 1.6, x + w / 2, CYCLE - .5    # the look rests on this trace from t to t + .9
        deg = -math.degrees(math.atan2(cx - CX, LANE - ey))
        look[(t, t + .9)] = f"transform: rotate({deg:.1f}deg); opacity: 1;"
        iris[(t, t + .9)] = f"transform: translate({-deg * .3:.1f}px, {5 - abs(deg) * .06:.1f}px);"
        gone = t + .75
        css += key(f"seen{i}", {(0, t): "opacity: 1; filter: blur(0);", (gone, end): "opacity: 0; filter: blur(5px);", CYCLE: "opacity: 1; filter: blur(0);"})
        css += key(f"gone{i}", {(0, t + .2): "opacity: 0;", (gone + .2, end): "opacity: 1;", CYCLE: "opacity: 0;"})
        css += key(f"puff{i}", {(0, t + .2): "opacity: 0; transform: translateY(0);", t + .5: "opacity: .95;",
                                (t + 2.2, CYCLE): "opacity: 0; transform: translateY(-70px);"}, ease="ease-out")
        box = f'x="{x:.1f}" y="{LANE - 30}" width="{w:.1f}" height="60" rx="18"'
        tags.append(f'<rect {box} fill="#03130d" fill-opacity=".82"/>'
                    f'<g class="gone{i}"><rect {box} fill="none" stroke="#6ee7b7" stroke-opacity=".75" stroke-width="2.5" stroke-dasharray="7 8"/>'
                    + mono.line(word, size, cx, LANE + 8, 'fill="#6ee7b7" fill-opacity=".3"') + "</g>"
                    f'<g class="seen{i}" opacity="0"><rect {box} fill="#3a1218" fill-opacity=".9" stroke="#fb7185" stroke-width="2.5"/>'
                    + mono.line(word, size, cx, LANE + 8, 'fill="#ffe4e6"') + "</g>"
                    f'<g class="puff{i}" opacity="0" fill="#a7f3d0">'
                    + "".join(f'<circle cx="{x + w * f:.0f}" cy="{LANE - 14 - 11 * (n % 3)}" r="{2.4 + n % 2 * 1.2:.1f}"/>'
                              for n, f in enumerate((.12, .27, .4, .52, .66, .79, .9))) + "</g>")
        x += w + gap
    look[(9, CYCLE)] = "transform: rotate(0deg); opacity: 0;"
    iris[(9, CYCLE)] = "transform: translate(0, 0);"
    css += key("look", look) + key("iris", iris)
    mark = module_mark(HERE / "icon_krisusfs.svg")
    assert mark.count('<g class="iris">') == 1, "the iris was not found in the mark"
    arc = f"M{R - 66} 0 A{R - 66} {R - 66} 0 0 0 {(R - 66) * math.cos(-1.1):.1f} {(R - 66) * math.sin(-1.1):.1f}"
    body = [f'''<linearGradient id="lk" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="0" y2="430">
      <stop offset="0" stop-color="#fff3cf" stop-opacity=".85"/><stop offset=".45" stop-color="#a7f3d0" stop-opacity=".42"/><stop offset=".8" stop-color="#6ee7b7" stop-opacity=".22"/><stop offset="1" stop-color="#6ee7b7" stop-opacity="0"/></linearGradient>
    <filter id="edge" x="-30%" y="-10%" width="160%" height="120%"><feGaussianBlur stdDeviation="4"/></filter>''',
            f'<g transform="translate({CX} {CY})">', rings(c, inter)]
    body += [f'<circle class="ring" style="animation-delay:{-i * 1.2}s" r="{R}" fill="none" stroke="#5eead4" stroke-width="2.5"/>' for i in range(3)]
    body += [f'<g class="fast"><path d="{arc}" fill="none" stroke="url(#mk-gold)" stroke-width="5" stroke-linecap="round" filter="url(#glow)"/></g>',
             f'<g transform="translate(0 {ey - CY:.1f})"><g class="look" opacity="0"><path d="M-9 0 H9 L84 430 H-84 Z" fill="url(#lk)" filter="url(#edge)"/></g></g>',
             place_mark(mark), "</g>", *tags]
    return css, "\n    ".join(body)


def cover(key_, picture):
    c = COVERS[key_]
    inter, mono = Letters("Inter Display:black"), Letters("DejaVu Sans Mono:bold")
    css, fx = {"krintegrity": krintegrity_fx, "krisusfs": krisusfs_fx}[key_](c, inter, mono)
    half = {"krintegrity": 500, "krisusfs": 330}[key_]
    light = [title_sweep(CX - half, 45, half * 2, 145), title_sweep(CX - 420, 185, 840, 55, 1.2)]
    dust = particles(((548, 830), (600, 760), (1124, 830), (1076, 770), (640, 330), (1040, 330)))
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="{c["label"] + SYSTEM}">
  <!-- generated by AutoSystemBoost docs/assets/brand/build_module_covers.py; edit the script, not this file -->{defs(picture)}{STYLE.replace("</style>", css + "  </style>")}
  <g clip-path="url(#frame)">
    <use href="#art"/>
    {"".join(light)}
    {trace_dots()}
    {fx}
    {"".join(dust)}
  </g>
  <rect x="1" y="1" width="{W - 2}" height="{H + 80}" rx="27" fill="none" stroke="#34d399" stroke-opacity=".28" stroke-width="2"/>
</svg>
"""


SHOT = r"""
const { chromium } = require('playwright'), fs = require('fs');
(async () => {
  const b = await chromium.launch(), p = await b.newPage({ viewport: { width: %d, height: %d } });
  for (const [src, out, at] of JSON.parse(process.argv[1])) {
    await p.goto('file://' + src); await p.evaluate(() => document.fonts.ready);
    if (at !== null) await p.evaluate((s) => { document.documentElement.pauseAnimations(); document.documentElement.setCurrentTime(s);
      for (const a of document.getAnimations()) { a.pause(); a.currentTime = s * 1000; } }, at);
    await p.waitForTimeout(250); await p.screenshot({ path: out });
  }
  await b.close();
})().catch((e) => { console.error(e); process.exit(1); });
""" % (W, H)


def shoot(jobs):
    subprocess.run(["node", "-e", SHOT, json.dumps([[str(a), str(b), t] for a, b, t in jobs])], check=True)


def main():
    args = sys.argv[1:]
    only = args[2:] == ["--card"]
    if not (only or len(args) in (2, 4)) or args[0] not in COVERS or (len(args) == 4 and args[2] != "--frames"):
        raise SystemExit(__doc__)
    name, root = args[0], Path(args[1]).resolve()
    assets, c, inter = root / "docs/assets", COVERS[name], Letters("Inter Display:black")
    if (root / "webroot/icon.svg").read_bytes() != (HERE / f"icon_{name}.svg").read_bytes():
        raise SystemExit(f"icon_{name}.svg is not the current webroot/icon.svg of {root}: run build_marks.py first")
    with tempfile.TemporaryDirectory() as tmp:
        t = Path(tmp)
        (t / "readme.html").write_text(scene(c), encoding="utf-8")
        (t / "card.svg").write_text(card(name, inter), encoding="utf-8")
        shoot(([] if only else [(t / "readme.html", t / "readme.png", None)]) + [(t / "card.svg", t / "still.png", None)])
        out = assets / "readme-cover.svg"
        if not only:
            out.write_text(cover(name, jpeg_uri(t / "readme.png", (W, H), 84)), encoding="utf-8")
        (root / "docs/banner/card-zones.txt").write_text(card_zones(name, inter), encoding="utf-8")
        still = Image.open(t / "still.png").convert("RGB")
        # Pillow dithers only towards a palette it is given, and without it the dark background breaks into steps
        # The mark is counted twice more: picked by area alone, the 256 colours would turn its gold grey
        mx, my, ms = CARD_MARK
        w, h = round(153 * ms), round(173 * ms)
        mark = still.crop((mx - w // 2, my - h // 2, mx - w // 2 + w, my - h // 2 + h))
        sheet = Image.new("RGB", (still.width, still.height + 2 * h))
        sheet.paste(still, (0, 0))
        for i in range(2 * (still.width // w + 1)):
            sheet.paste(mark, (i // 2 * w, still.height + i % 2 * h))
        palette = sheet.quantize(colors=256, method=Image.Quantize.MEDIANCUT, kmeans=2)
        still.quantize(palette=palette, dither=Image.Dither.FLOYDSTEINBERG).save(root / "banner.png", optimize=True)
        if len(args) == 4:
            d = Path(args[3]).resolve()
            d.mkdir(parents=True, exist_ok=True)
            shoot([(out, d / f"{name}-{s:04.1f}.png", s) for s in (.4, 1.9, 3.4, 5, 7.2, 9.8)])
    for f in (out, root / "banner.png"):
        print(f"{f}: {f.stat().st_size // 1024} KB")
    if not only:
        print(write_row(name, assets))


if __name__ == "__main__":
    main()
