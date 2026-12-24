#!/usr/bin/env python3
"""ASB covers: one vector scene (HTML + SVG) rendered by Chromium (render.js).

usage: build_banner.py card|readme > banner.html     (run from this directory)
card   1672x941  module card cover (banner2.png); the title keeps the old cover's box exactly
readme 2560x1440 README hero (docs/assets/banner.png)

The saucer is not drawn here: it is the WebUI's own symbol #asbUfoArt, read from
webroot/index.html, so the covers, the header, the boot intro and the easter egg show one model.
phone.png is the phone of the first cover (banner2.png), cut out along its rounded outline.
Palette: ASB's theme - near-black green, emerald #00f0b4, mint #65efc9, cyan #00d4ff.
"""
import base64
import math
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
V = sys.argv[1] if len(sys.argv) > 1 else "card"
W, H = (1672, 941) if V == "card" else (2560, 1440)
S = W / 1672
CX = W / 2


def f(x):
    return f"{x:.1f}"


web = (HERE.parent.parent / "webroot" / "index.html").read_text(encoding="utf-8")
a = web.index('<svg class="asb-ufo-defs"')
UFO_DEFS = web[a:web.index("</svg>", a) + 6].replace('width="0" height="0"', 'width="0" height="0" style="position:absolute"')
PHONE = base64.b64encode((HERE / "phone.png").read_bytes()).decode()

# ---- scene geometry (shared layout at 1672x941, scaled by S)
SAUCER_W = 640 * S                       # the symbol's saucer is 82 of its 96 units
K = SAUCER_W / 82
ux, uy = CX, (H * 0.50 if V == "card" else H * 0.56)
ufo_left, ufo_top = ux - 48 * K, uy - 40 * K
lens_y = uy + 11.4 * K
fy = H * 0.905

rays = []
vx, vy = CX, uy
for i in range(64):
    ang = -math.pi / 2 + (i - 31.5) / 31.5 * math.pi * 0.98
    L = W * 1.2
    op = 0.05 + 0.10 * (0.5 + 0.5 * math.sin(i * 2.3)) * (1 - abs(i - 31.5) / 40)
    rays.append(f'<line x1="{f(vx)}" y1="{f(vy)}" x2="{f(vx+math.cos(ang)*L)}" y2="{f(vy+math.sin(ang)*L)}" stroke="#00f0b4" stroke-opacity="{op:.3f}" stroke-width="{f((0.8+(i%3)*0.6)*S)}"/>')
rings = "".join(f'<ellipse cx="{f(CX)}" cy="{f(fy)}" rx="{f(r*S)}" ry="{f(r*S*0.16)}" fill="none" stroke="#00f0b4" stroke-opacity="{o}" stroke-width="{f(w*S)}"/>'
                for r, o, w in ((200, .55, 3), (300, .35, 2.2), (420, .22, 1.6), (560, .14, 1.2), (720, .08, 1)))

# ---- feature tiles: one Liquid Glass style, an icon in an emerald ring, a title and a line
ICONS = {
    "smart": '<path d="M24 6l3.6 9.4L37 19l-9.4 3.6L24 32l-3.6-9.4L11 19l9.4-3.6z"/><path d="M36 30l1.6 4.2L42 36l-4.4 1.8L36 42l-1.6-4.2L30 36l4.4-1.8z"/>',
    "battery": '<rect x="7" y="15" width="30" height="18" rx="4"/><path d="M40 21v6"/><path d="M13 21v6M19 21v6M25 21v6" stroke-width="4"/>',
    "thermal": '<path d="M24 8a5 5 0 0 1 5 5v14.5a9 9 0 1 1-10 0V13a5 5 0 0 1 5-5z"/><path d="M24 20v12"/><circle cx="24" cy="35" r="3.2" fill="currentColor"/>',
    "network": '<path d="M8 20a23 23 0 0 1 32 0"/><path d="M14 26.5a14 14 0 0 1 20 0"/><path d="M20 33a5.5 5.5 0 0 1 8 0"/><circle cx="24" cy="38" r="2.4" fill="currentColor"/>',
    "dsp": '<path d="M8 24h4M14 16v16M20 10v28M26 18v12M32 13v22M38 21v6M42 24h-2"/>',
    "governor": '<rect x="13" y="13" width="22" height="22" rx="5"/><path d="M19 7v6M29 7v6M19 35v6M29 35v6M7 19h6M7 29h6M35 19h6M35 29h6"/><path d="M20 27l3-5 2.5 4 2.5-5"/>',
    "infirmary": '<rect x="8" y="8" width="32" height="32" rx="9"/><path d="M24 16v16M16 24h16" stroke-width="4"/>',
    "display": '<rect x="14" y="6" width="20" height="36" rx="5"/><path d="M21 11h6"/><path d="M24 19v10M19.5 24h9"/>',
    "log": '<path d="M24 24c-3.500-5-6.500-7.500-10-7.500a7.500 7.500 0 0 0 0 15c3.500 0 6.500-2.500 10-7.500s6.500-7.500 10-7.500a7.500 7.500 0 0 1 0 15c-3.500 0-6.500-2.500-10-7.500z"/>',
    "camera": '<rect x="7" y="13" width="34" height="25" rx="6"/><path d="M17 13l3-5h8l3 5"/><circle cx="24" cy="25.5" r="7.5"/><circle cx="24" cy="25.5" r="2.5" fill="currentColor"/>',
}
if V == "card":
    TILES = [("smart", "Smart", "adaptive mode", "l", 300), ("battery", "Battery", "&amp; sleep", "l", 560),
             ("network", "Network", "&amp; Wi-Fi", "r", 300), ("dsp", "DSP", "built-in audio", "r", 560)]
else:
    # ten features, five tiles a side
    ys = (266, 384, 502, 620, 738)
    left = (("smart", "Smart mode", "learns your day"), ("governor", "Native governor", "limits from your chip"),
            ("battery", "Battery &amp; sleep", "Doze, wakelocks, night"), ("thermal", "Thermal", "cooler under load"),
            ("infirmary", "Infirmary", "one-tap repairs"))
    right = (("network", "Network", "TCP &amp; Wi-Fi tuning"), ("dsp", "Built-in DSP", "loudness, bass, clarity"),
             ("camera", "Camera", "grade &amp; sharpness"), ("display", "Display", "LTPO, DC dimming"),
             ("log", "Infinite Log", "survives reboots"))
    TILES = [(k, t, u, side, y) for side, col in (("l", left), ("r", right)) for y, (k, t, u) in zip(ys, col)]
TW, TH, TX = (300 if V == "card" else 344) * S, 104 * S, 64 * S
tiles, traces = [], []
for key, title, sub, side, ty in TILES:
    y = ty * S
    x = TX if side == "l" else W - TX - TW
    pos = f"left:{f(TX)}px" if side == "l" else f"right:{f(TX)}px"
    tiles.append(f'<div class="tile" style="{pos};top:{f(y)}px"><div class="ring"><svg viewBox="0 0 48 48">{ICONS[key]}</svg></div>'
                 f'<div class="tt"><b>{title}</b><span>{sub}</span></div></div>')
    # a trace from the tile's inner edge towards the saucer
    yy = y + TH / 2
    x0 = x + TW if side == "l" else x
    d = 1 if side == "l" else -1
    xm = x0 + d * 34 * S
    ye = uy + (yy - uy) * 0.22
    # the end stops short of the saucer's outline (an ellipse, 11.5 of 41 units high)
    xe = ux - d * (SAUCER_W / 2 * max(0.0, 1 - ((ye - uy) / (SAUCER_W * 0.16)) ** 2) ** 0.5 + 10 * S)
    traces.append(f'<polyline points="{f(x0)},{f(yy)} {f(xm)},{f(yy)} {f(xm + d*44*S)},{f(ye)} {f(xe)},{f(ye)}" fill="none" stroke="#00f0b4" stroke-opacity=".55" stroke-width="{f(2*S)}" filter="url(#glow)"/>')
    traces.append(f'<circle cx="{f(xm)}" cy="{f(yy)}" r="{f(5*S)}" fill="#04140e" stroke="#65efc9" stroke-width="{f(2*S)}"/>')
    traces.append(f'<circle cx="{f(xe)}" cy="{f(ye)}" r="{f(4*S)}" fill="#65efc9"/>')
# edge traces for depth
for side in (-1, 1):
    for k, yy in enumerate((0.18, 0.80)):
        y = H * yy
        x0 = 0 if side < 0 else W
        traces.append(f'<polyline points="{f(x0)},{f(y)} {f(x0 - side*40*S)},{f(y)}" fill="none" stroke="#00f0b4" stroke-opacity=".3" stroke-width="{f(1.6*S)}"/>')

ph_h = (fy - lens_y) * 0.84
ph_w = ph_h * 258 / 590
ph_x, ph_y = ux - ph_w / 2, lens_y + (fy - lens_y) * 0.12
beam_top, beam_bot = 140 * S, 460 * S

if V == "card":
    # The old cover's box: "ASB" ink 666..1003 x 62..161, "for ONEPLUS" 663..1003 x 183..219.
    title = '''<div class="t g" id="t1" style="top:46px;font-size:132px;font-weight:900;letter-spacing:6px;padding-left:6px;transform:scaleX(1.19);--fs:132px;--sw:1.2px">ASB</div>
<div class="t hl" style="top:46px;font-size:132px;font-weight:900;letter-spacing:6px;padding-left:6px;transform:scaleX(1.19)">ASB</div>
<div class="t g" id="t2" style="top:177px;font-size:50px;font-weight:700;letter-spacing:4px;--fs:50px;--sw:.9px">for ONEPLUS</div>
<div class="t hl" style="top:177px;font-size:50px;font-weight:700;letter-spacing:4px">for ONEPLUS</div>'''
else:
    title = f'''<div class="t g" id="t1" style="top:{f(58*S)}px;font-size:{f(112*S)}px;font-weight:900;letter-spacing:{f(2*S)}px;--fs:{f(112*S)}px;--sw:{f(1.6*S)}px">AutoSystemBoost</div>
<div class="t hl" style="top:{f(58*S)}px;font-size:{f(112*S)}px;font-weight:900;letter-spacing:{f(2*S)}px">AutoSystemBoost</div>
<div class="t g" id="t2" style="top:{f(186*S)}px;font-size:{f(44*S)}px;font-weight:700;letter-spacing:{f(5*S)}px;--fs:{f(44*S)}px;--sw:{f(.9*S)}px">for ONEPLUS</div>
<div class="t hl" style="top:{f(186*S)}px;font-size:{f(44*S)}px;font-weight:700;letter-spacing:{f(5*S)}px">for ONEPLUS</div>'''

html = f'''<!doctype html><html><head><meta charset="utf-8"><style>
html,body{{margin:0;width:{W}px;height:{H}px;overflow:hidden;background:#010805}}
.layer{{position:absolute;inset:0}}
.t{{position:absolute;left:0;right:0;text-align:center;font-family:"Inter Display";white-space:nowrap;line-height:1}}
.g{{color:transparent;background:linear-gradient(180deg,rgba(255,255,255,.98) 0%,rgba(236,255,248,.88) 40%,rgba(160,255,220,.66) 72%,rgba(0,240,180,.55) 100%);-webkit-background-clip:text;background-clip:text;
  -webkit-text-stroke:var(--sw) rgba(255,255,255,.6);filter:drop-shadow(0 1px 0 rgba(255,255,255,.35)) drop-shadow(0 calc(var(--fs)*.05) calc(var(--fs)*.14) rgba(0,0,0,.6)) drop-shadow(0 0 calc(var(--fs)*.22) rgba(0,240,180,.32))}}
.hl{{color:transparent;background:linear-gradient(180deg,rgba(255,255,255,.9),rgba(255,255,255,0) 40%);-webkit-background-clip:text;background-clip:text;mix-blend-mode:screen}}
.ufo{{position:absolute;left:{f(ufo_left)}px;top:{f(ufo_top)}px;width:{f(96*K)}px;height:{f(72*K)}px;overflow:visible;filter:drop-shadow(0 {f(18*S)}px {f(30*S)}px rgba(0,0,0,.55))}}
.phone{{position:absolute;left:{f(ph_x)}px;top:{f(ph_y)}px;width:{f(ph_w)}px;height:{f(ph_h)}px;filter:brightness(1.18) saturate(1.1) drop-shadow(0 0 {f(18*S)}px rgba(0,240,180,.45))}}
.tile{{position:absolute;width:max-content;min-width:{f(TW)}px;height:{f(TH)}px;box-sizing:border-box;padding:0 {f(26*S)}px 0 {f(18*S)}px;display:flex;align-items:center;gap:{f(16*S)}px;border-radius:{f(28*S)}px;
  backdrop-filter:blur({f(16*S)}px) saturate(165%) brightness(1.06);background:linear-gradient(180deg,rgba(255,255,255,.15),rgba(255,255,255,.04) 60%,rgba(0,240,180,.06));
  box-shadow:inset 0 {f(2*S)}px 0 rgba(255,255,255,.5),inset 0 0 0 {f(1.5*S)}px rgba(255,255,255,.2),0 {f(18*S)}px {f(44*S)}px rgba(0,0,0,.45),0 0 {f(40*S)}px rgba(0,240,180,.10)}}
.ring{{flex:none;width:{f(68*S)}px;height:{f(68*S)}px;border-radius:50%;display:grid;place-items:center;color:#65efc9;
  background:radial-gradient(circle at 50% 35%,rgba(0,240,180,.28),rgba(2,20,13,.85) 70%);box-shadow:0 0 0 {f(2.2*S)}px #00f0b4,0 0 {f(18*S)}px rgba(0,240,180,.55),inset 0 {f(2*S)}px 0 rgba(255,255,255,.35)}}
.ring svg{{width:{f(40*S)}px;height:{f(40*S)}px;fill:none;stroke:currentColor;stroke-width:3.2;stroke-linecap:round;stroke-linejoin:round;filter:drop-shadow(0 0 {f(4*S)}px rgba(101,239,201,.8))}}
.tt{{display:flex;flex-direction:column;gap:{f(4*S)}px;font-family:"Inter Display";white-space:nowrap}}
.tt b{{font-weight:800;font-size:{f(28*S)}px;color:#f2fffa;letter-spacing:{f(.4*S)}px}}
.tt span{{font-weight:500;font-size:{f(19*S)}px;color:#9ff5dc;letter-spacing:{f(.3*S)}px}}
</style></head><body>
{UFO_DEFS}
<svg class="layer" width="{W}" height="{H}" viewBox="0 0 {W} {H}" xmlns="http://www.w3.org/2000/svg">
<defs>
 <radialGradient id="bg" cx="50%" cy="52%" r="75%"><stop offset="0" stop-color="#0d4a34"/><stop offset=".35" stop-color="#06261b"/><stop offset=".75" stop-color="#02120c"/><stop offset="1" stop-color="#010805"/></radialGradient>
 <radialGradient id="halo" cx="50%" cy="50%" r="50%"><stop offset="0" stop-color="#00f0b4" stop-opacity=".40"/><stop offset=".5" stop-color="#00f0b4" stop-opacity=".09"/><stop offset="1" stop-color="#00f0b4" stop-opacity="0"/></radialGradient>
 <pattern id="dots" width="{f(18*S)}" height="{f(18*S)}" patternUnits="userSpaceOnUse"><circle cx="{f(9*S)}" cy="{f(9*S)}" r="{f(1.3*S)}" fill="#00f0b4" fill-opacity=".22"/></pattern>
 <radialGradient id="dotMask" cx="50%" cy="45%" r="60%"><stop offset="0" stop-color="#fff" stop-opacity="0"/><stop offset=".45" stop-color="#fff" stop-opacity=".15"/><stop offset="1" stop-color="#fff" stop-opacity=".9"/></radialGradient>
 <mask id="dm"><rect width="{W}" height="{H}" fill="url(#dotMask)"/></mask>
 <linearGradient id="beam" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#65efc9" stop-opacity=".55"/><stop offset=".55" stop-color="#00f0b4" stop-opacity=".18"/><stop offset="1" stop-color="#00f0b4" stop-opacity=".03"/></linearGradient>
 <filter id="glow" x="-20%" y="-50%" width="140%" height="200%"><feGaussianBlur stdDeviation="{f(3*S)}" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge></filter>
 <filter id="bigGlow" x="-100%" y="-100%" width="300%" height="300%"><feGaussianBlur stdDeviation="{f(14*S)}"/></filter>
 <filter id="soft" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="{f(10*S)}"/></filter>
</defs>
<rect width="{W}" height="{H}" fill="url(#bg)"/>
<g>{''.join(rays)}</g>
<rect width="{W}" height="{H}" fill="url(#dots)" mask="url(#dm)"/>
<ellipse cx="{f(ux)}" cy="{f(uy)}" rx="{f(560*S)}" ry="{f(330*S)}" fill="url(#halo)"/>
<g>{''.join(traces)}</g>
<g>{rings}</g>
<ellipse cx="{f(CX)}" cy="{f(fy)}" rx="{f(260*S)}" ry="{f(44*S)}" fill="#00f0b4" opacity=".25" filter="url(#bigGlow)"/>
<path d="M{f(ux-beam_top/2)} {f(lens_y)} L{f(ux+beam_top/2)} {f(lens_y)} L{f(ux+beam_bot/2)} {f(fy)} L{f(ux-beam_bot/2)} {f(fy)} Z" fill="url(#beam)" filter="url(#soft)"/>
</svg>
<img class="phone" src="data:image/png;base64,{PHONE}">
<svg class="layer" width="{W}" height="{H}" viewBox="0 0 {W} {H}" style="mix-blend-mode:screen"><path d="M{f(ux-beam_top*0.3)} {f(lens_y)} L{f(ux+beam_top*0.3)} {f(lens_y)} L{f(ux+beam_bot*0.24)} {f(fy)} L{f(ux-beam_bot*0.24)} {f(fy)} Z" fill="#b5fff0" opacity=".10"/></svg>
<svg class="ufo" viewBox="0 0 96 72"><use href="#asbUfoArt"/></svg>
{''.join(tiles)}
{title}
</body></html>
'''
sys.stdout.write(html)
