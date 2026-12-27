#!/usr/bin/env python3
"""Still banners for places without animation: 4PDA (Russian), XDA (English), the Telegram group (Russian).

usage: python3 build_social.py [OUT_DIR]          (default docs/assets/brand/social)

Five projects x three places, PNG:
  <project>-4pda.png, <project>-xda.png   1600x640, for the head of a forum post: the emblem on the
                                          left, the name and the features on the right
  <project>-telegram.png                  1600x900, for a group post: the name on top, the emblem in
                                          the middle, the features on both sides
Same scene, palette and lettering as the project covers. Text says only what the READMEs say; no
version numbers. The Telegram picture of KRINTEGRITY and KriSUSFS is copied to docs/assets/banner-telegram.png of
the module: its release workflow puts it over the post in the group. The Social preview of a GitHub repository (1280x640) is built by build_github_social.py. Forum pictures carry no links (forum rules differ); the Telegram one names the group.
Needs Pillow, node with playwright (Chromium), the Inter Display and Noto Color Emoji fonts.
"""
import base64
import math
import pathlib
import subprocess
import sys
import tempfile

from PIL import Image

from projects import module_mark

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[2]
OUT = pathlib.Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else HERE / "social"

web = (ROOT / "webroot" / "index.html").read_text(encoding="utf-8")
_a = web.index('<svg class="asb-ufo-defs"')
UFO_DEFS = web[_a:web.index("</svg>", _a) + 6].replace('width="0" height="0"', 'width="0" height="0" style="position:absolute"')
PHONE = base64.b64encode((ROOT / "docs/banner/phone.png").read_bytes()).decode()

TEXT = {
    "asb": {
        "name": "AutoSystemBoost", "fs": 104,
        "ru": ("Адаптивная настройка OnePlus", "Модуль для любого root-менеджера", (
            ("🧠", "Smart", "сам учится"), ("🔋", "Батарея", "и сон"), ("🌡️", "Нагрев", "под контролем"),
            ("⚙️", "Свой governor", ""), ("🎵", "DSP", "и эквалайзер"), ("📷", "Камера", "и экран"),
            ("🌐", "Сеть", "и Wi-Fi"), ("🩹", "Лечебница", "в один тап"))),
        "en": ("Adaptive tuning for OnePlus", "A module for any root manager", (
            ("🧠", "Smart", "learns your day"), ("🔋", "Battery", "& sleep"), ("🌡️", "Thermal", "control"),
            ("⚙️", "Native governor", ""), ("🎵", "DSP", "& equalizer"), ("📷", "Camera", "& display"),
            ("🌐", "Network", "& Wi-Fi"), ("🩹", "Infirmary", "one-tap fixes"))),
    },
    "krizygisk": {
        "name": "KriZygisk", "fs": 116,
        "ru": ("Zygisk для любого root", "KernelSU · APatch · Magisk", (
            ("🧩", "Zygisk API v5", "+ ZN API v4"), ("👻", "Скрытие", "своих следов"), ("🛟", "Защита", "от bootloop"),
            ("🎯", "Модули", "по приложениям"), ("⚡", "Настройки root", "сразу"), ("🍃", "≈770 КБ", "на телефоне"),
            ("💤", "Тихий", "в простое"), ("🚪", "Exec gate", "KRILIKD"))),
        "en": ("Zygisk for every root", "KernelSU · APatch · Magisk", (
            ("🧩", "Zygisk API v5", "+ ZN API v4"), ("👻", "Hiding", "of its own traces"), ("🛟", "Boot-loop", "guard"),
            ("🎯", "Modules", "by app"), ("⚡", "Root settings", "at once"), ("🍃", "≈770 KB", "on device"),
            ("💤", "Quiet", "when idle"), ("🚪", "Exec gate", "KRILIKD"))),
    },
    "kernel": {
        "name": "KRILIKD Kernel", "fs": 116,
        "ru": ("GKI-ядра для OnePlus", "15 · 15R · 13R · 12 · Ace 6T · Ace 6 · Ace 5", (
            ("🔑", "KernelSU Next", "+ SUSFS"), ("📂", "NoMount", "· VPN Hide"), ("⚙️", "BORE", "+ ADIOS"),
            ("😴", "Спокойный", "сон"), ("🔋", "Re-Kernel", "· SDP 900 мА"), ("🧱", "Baseband", "Guard"),
            ("🧪", "Проверка", "каждой сборки"), ("🚪", "Exec gate", "для KriZygisk"))),
        "en": ("GKI kernels for OnePlus", "15 · 15R · 13R · 12 · Ace 6T · Ace 6 · Ace 5", (
            ("🔑", "KernelSU Next", "+ SUSFS"), ("📂", "NoMount", "· VPN Hide"), ("⚙️", "BORE", "+ ADIOS"),
            ("😴", "Calmer", "sleep"), ("🔋", "Re-Kernel", "· SDP 900 mA"), ("🧱", "Baseband", "Guard"),
            ("🧪", "Boot check", "in every build"), ("🚪", "Exec gate", "for KriZygisk"))),
    },
    "krintegrity": {
        "name": "KRINTEGRITY", "fs": 116,
        "ru": ("Play Integrity и аттестация", "KernelSU · APatch · Magisk", (
            ("🏅", "Play Integrity", "· 3 уровня"), ("🔐", "Программный TEE", ""), ("🗝️", "Keybox", "и его проверка"),
            ("📱", "Профиль Pixel", "на выбор"), ("🧩", "Один модуль", "вместо 4"), ("🩹", "Дата патча", "из WebUI"),
            ("🎬", "Widevine L1", "· Qualcomm"), ("🧷", "Конфликты", "учтены"))),
        "en": ("Play Integrity and attestation", "KernelSU · APatch · Magisk", (
            ("🏅", "Play Integrity", "· 3 levels"), ("🔐", "Software TEE", "built in"), ("🗝️", "Keybox", "and its checks"),
            ("📱", "Pixel profile", "· your pick"), ("🧩", "One module", "instead of 4"), ("🩹", "Security patch", "in WebUI"),
            ("🎬", "Widevine L1", "· Qualcomm"), ("🧷", "Conflicts", "handled"))),
    },
    "krisusfs": {
        "name": "KriSUSFS", "fs": 116,
        "ru": ("Скрытие root через SUSFS", "KernelSU + ядро с SUSFS", (
            ("🗂️", "Монтирования", "модулей"), ("📁", "/data/adb", "и другие пути"), ("🗺️", "Maps", "библиотек Zygisk"),
            ("🧬", "uname", "под стать KMI"), ("🛡️", "SELinux", "и журнал AVC"), ("🧼", "/sdcard", "без следов"),
            ("🪶", "Без опросов", "в фоне"), ("🤝", "В паре", "с KRINTEGRITY"))),
        "en": ("SUSFS root hiding", "KernelSU + a kernel with SUSFS", (
            ("🗂️", "Mounts", "of modules"), ("📁", "/data/adb", "& other paths"), ("🗺️", "Maps", "of Zygisk libraries"),
            ("🧬", "uname", "matches the KMI"), ("🛡️", "SELinux", "& AVC log"), ("🧼", "/sdcard", "kept clean"),
            ("🪶", "No polling", "when idle"), ("🤝", "Pairs", "with KRINTEGRITY"))),
    },
}
PLACES = {"4pda": ("ru", 1600, 640), "xda": ("en", 1600, 640), "telegram": ("ru", 1600, 900)}



def mark(kind, cx, cy, height):
    """The project's mark with its hexagon `height` px high, the glow of its edge around it."""
    k = height / 173
    return (f'<svg viewBox="0 0 256 256" style="position:absolute;left:{cx - 128 * k}px;top:{cy - 128 * k}px;width:{256 * k}px;height:{256 * k}px;'
            f'overflow:visible;filter:drop-shadow(0 18px 30px rgba(0,0,0,.45))">{module_mark(HERE / f"icon_{kind}.svg")}</svg>')


def emblem(kind, cx, cy, s, w, h):
    """(svg under the glass, html on top) of the project's emblem around (cx, cy); s = its scale."""
    if kind == "asb":
        k = 5.0 * s
        lens, floor = cy - 52 * s + 11.4 * k, cy + 232 * s
        ph_h = (floor - lens) * .86
        under = (f'<path d="M{cx - 62 * s} {lens} H{cx + 62 * s} L{cx + 170 * s} {floor} H{cx - 170 * s} Z" fill="url(#beam)" filter="url(#soft)"/>'
                 + "".join(f'<ellipse cx="{cx}" cy="{floor}" rx="{r * s}" ry="{r * s * .15}" fill="none" stroke="#00f0b4" stroke-opacity="{o}" stroke-width="2.4"/>'
                           for r, o in ((130, .6), (195, .35), (265, .18))))
        top = (f'<img src="data:image/png;base64,{PHONE}" style="position:absolute;left:{cx - ph_h * 258 / 590 / 2}px;top:{lens + (floor - lens) * .1}px;height:{ph_h}px;filter:brightness(1.18) drop-shadow(0 0 16px rgba(0,240,180,.45))">'
               f'<svg viewBox="0 0 96 72" style="position:absolute;overflow:visible;left:{cx - 48 * k}px;top:{cy - 52 * s - 40 * k}px;width:{96 * k}px;height:{72 * k}px;filter:drop-shadow(0 16px 26px rgba(0,0,0,.55))"><use href="#asbUfoArt"/></svg>')
        return under, top
    if kind == "krizygisk":
        amp, per, g = 84 * s, 390 * s, 218 * s
        x0, x1 = (0, w) if h > 700 else (-20, cx + 330 * s)

        def y(x, ph):
            return cy + amp * math.sin(2 * math.pi * (x - cx) / per + ph)

        def strand(ph):
            return "M" + " L".join(f"{x} {y(x, ph):.1f}" for x in range(int(x0), int(x1) + 6, 6))
        rungs, x = [], float(x0)
        while x < x1:
            depth = abs(math.cos(2 * math.pi * (x - cx) / per + 0))
            rungs.append(f'<line x1="{x:.0f}" x2="{x:.0f}" y1="{y(x, 0):.1f}" y2="{y(x, math.pi):.1f}" opacity="{.2 + .55 * depth:.2f}"/>')
            x += 20 * s
        under = (f'<g mask="url(#fade)"><g stroke="#3FDDAA" stroke-width="{4.6 * s}" stroke-linecap="round">{"".join(rungs)}</g>'
                 f'<g fill="none" filter="url(#glow)"><path d="{strand(math.pi)}" stroke="#17A57A" stroke-width="{8 * s}"/><path d="{strand(0)}" stroke="#4fe8b8" stroke-width="{9 * s}"/></g></g>'
                 f'<circle cx="{cx}" cy="{cy}" r="{g * .92}" fill="url(#hole)"/><circle cx="{cx}" cy="{cy}" r="{g * .8}" fill="none" stroke="#3EE6B0" stroke-opacity=".3" stroke-width="2"/>')
        top = mark(kind, cx, cy, 262 * s)
        return under, top
    if kind in ("krintegrity", "krisusfs"):
        # the drawing of the card cover (build_module_covers.py card_art), going out from the mark to both sides
        g, step, out = 218 * s, (112 if kind == "krintegrity" else 150) * s, []
        for d in (-1, 1):
            for i in range(int(w / step) + 1):
                x = cx + d * (g * .8 + step * (.62 + i))
                if not -step < x < w + step:
                    continue
                if kind == "krintegrity":           # a chain of certificates, every third link sealed
                    gold, a = i % 3 == 0, step * .57
                    pts = " ".join(f"{x + math.cos(math.radians(q)) * a:.1f},{cy + math.sin(math.radians(q)) * a * .86:.1f}" for q in range(0, 360, 60))
                    out.append(f'<polygon points="{pts}" fill="#0c5a41" fill-opacity=".25" stroke="url(#{"gold" if gold else "mint"})" stroke-width="{(7 if gold else 5.6) * s}" stroke-linejoin="round"/>')
                    if gold:
                        out.append(f'<path d="M{x - 17 * s:.1f} {cy + s:.1f} l{12 * s:.1f} {13 * s:.1f} l{23 * s:.1f} {-26 * s:.1f}" fill="none" stroke="url(#gold)" stroke-width="{7 * s}" stroke-linecap="round" stroke-linejoin="round"/>')
                else:                               # eyes, each one more hidden than the one before
                    k, r = min(1, i / 3.4), step / 2
                    dash = "" if i == 0 else f' stroke-dasharray="{(19 - 3 * min(i, 4)) * s:.0f} {(4 + 2.5 * min(i, 4)) * s:.0f}"'
                    lid = f"M{x - r:.1f} {cy} C{x - r * .43:.1f} {cy - r * .93:.1f} {x + r * .43:.1f} {cy - r * .93:.1f} {x + r:.1f} {cy} C{x + r * .43:.1f} {cy + r * .93:.1f} {x - r * .43:.1f} {cy + r * .93:.1f} {x - r:.1f} {cy} Z"
                    out.append(f'<path d="{lid}" fill="#0c5a41" fill-opacity="{.35 * (1 - k):.2f}" stroke="url(#mint)" stroke-opacity="{1 - .6 * k:.2f}" stroke-width="{6 * s}" stroke-linecap="round"{dash}/>'
                               f'<circle cx="{x:.1f}" cy="{cy}" r="{24 * s}" fill="none" stroke="url(#gold)" stroke-opacity="{1 - .65 * k:.2f}" stroke-width="{6.5 * s}"{dash}/>'
                               f'<circle cx="{x:.1f}" cy="{cy}" r="{8 * s}" fill="#ffe9ad" fill-opacity="{1 - k:.2f}"/>')
        under = (f'<g filter="url(#glow)">{"".join(out)}</g><circle cx="{cx}" cy="{cy}" r="{g * .92}" fill="url(#hole)"/>'
                 f'<circle cx="{cx}" cy="{cy}" r="{g * .8}" fill="none" stroke="#3EE6B0" stroke-opacity=".3" stroke-width="2"/>')
        return under, mark(kind, cx, cy, 262 * s)
    # the kernel: circuit traces that leave the edges of the hexagon
    hh = 146 * s                            # half its height (a little inside the rim); its sides are upright
    hw = hh * 76.5 / 86.5
    under = []
    for k in range(-3, 4):
        o, op = k * 29 * s, .8 - abs(k) * .11
        for d in (-1, 1):
            sx, xe = cx + d * min(hw, (hh - abs(o)) * 2 * hw / hh), (0 if d < 0 else w) if h > 700 or d < 0 else cx + 330 * s
            xm, y2 = cx + d * (hw + (34 + abs(k) * 12) * s), cy + o + k * 20 * s
            under.append(f'<polyline points="{sx:.1f},{cy + o:.1f} {xm:.1f},{cy + o:.1f} {xm + d * 34 * s:.1f},{y2:.1f} {xe:.1f},{y2:.1f}" fill="none" stroke="#00f0b4" stroke-opacity="{op * .6:.2f}" stroke-width="2.4" filter="url(#glow)"/>'
                         f'<circle cx="{xm:.1f}" cy="{cy + o:.1f}" r="4.6" fill="#04140e" stroke="#65efc9" stroke-width="2"/>')
            sy, ye = cy + d * (hh - abs(o) * hh / 2 / hw), cy + d * (hh + (44 - 9 * abs(k)) * s)
            under.append(f'<line x1="{cx + o:.1f}" x2="{cx + o:.1f}" y1="{sy:.1f}" y2="{ye:.1f}" stroke="#00f0b4" stroke-opacity="{op:.2f}" stroke-width="2.4"/>'
                         f'<circle cx="{cx + o:.1f}" cy="{ye:.1f}" r="4.6" fill="#04140e" stroke="#65efc9" stroke-width="2"/>')
    top = mark(kind, cx, cy, 300 * s)
    return "".join(under), top


def page(kind, place):
    lang, w, h = PLACES[place]
    t = TEXT[kind]
    tag, sub, feats = t[lang]
    tall = h > 700
    cx, cy, s = (w / 2, 545, 1.12) if tall else (290, 322, .98)
    if kind == "asb":
        cy, s = (cy + 4, 1.14) if tall else (cy + 6, .92)
    under, top = emblem(kind, cx, cy, s, w, h)
    rays = "".join(f'<line x1="{cx}" y1="{cy}" x2="{cx + math.cos(i * math.pi / 32) * 2200:.0f}" y2="{cy + math.sin(i * math.pi / 32) * 2200:.0f}" stroke="#00f0b4" stroke-opacity="{.03 + .05 * (.5 + .5 * math.sin(i * 2.3)):.3f}" stroke-width="{1 + i % 3 * .5}"/>'
                   for i in range(64))

    def chip(f):
        return f'<div class="chip"><i>{f[0]}</i><span><b>{f[1]}</b>{" " + f[2].replace("&", "&amp;") if f[2] else ""}</span></div>'
    if tall:
        body = (f'<div class="g name" style="--fs:{t["fs"] * 1.18}px;left:0;right:0;top:46px;text-align:center">{t["name"]}</div>'
                f'<div class="tag" style="left:0;right:0;top:{58 + t["fs"] * 1.3:.0f}px;text-align:center">{tag}</div>'
                f'<div class="col" style="left:46px;align-items:flex-start">{"".join(map(chip, feats[:4]))}</div>'
                f'<div class="col" style="right:46px;align-items:flex-end">{"".join(map(chip, feats[4:]))}</div>'
                f'<div class="foot" style="left:46px">{sub}</div><div class="foot" style="right:46px"><b>t.me/KRILIKD</b></div>')
    else:
        body = (f'<div class="g name" style="--fs:{t["fs"]}px;left:596px;top:{102 - t["fs"] / 2:.0f}px">{t["name"]}</div>'
                f'<div class="tag" style="left:600px;top:180px">{tag}</div>'
                f'<div class="sub" style="left:600px;top:238px">{sub}</div>'
                f'<div class="grid">{"".join(map(chip, feats))}</div>'
                '<div class="foot" style="right:40px;bottom:20px;font-size:20px;letter-spacing:3px">KRILIKD FACTORY</div>')
    return f'''<!doctype html><html><head><meta charset="utf-8"><style>
html,body{{margin:0;width:{w}px;height:{h}px;overflow:hidden;background:#010805;font-family:"Inter Display"}}
body>*{{position:absolute}}
.g{{color:transparent;background:linear-gradient(180deg,#fff 0%,#ecfff8 40%,#a8ffe0 74%,#5fe6bd 100%);-webkit-background-clip:text;background-clip:text;
  filter:drop-shadow(0 calc(var(--fs)*.05) calc(var(--fs)*.12) rgba(0,0,0,.6)) drop-shadow(0 0 calc(var(--fs)*.2) rgba(0,240,180,.32))}}
.name{{font-weight:900;font-size:var(--fs);line-height:1.18;letter-spacing:-1px;white-space:nowrap}}
.tag{{font-weight:800;font-size:{46 if tall else 44}px;line-height:1.15;color:#eafff8;white-space:nowrap}}
.sub{{font-weight:600;font-size:30px;line-height:1.2;color:#7ff0cf;white-space:nowrap}}
.grid{{left:600px;width:960px;top:304px;display:grid;grid-template-columns:1fr 1fr;gap:12px 16px}}
.col{{top:{300 if tall else 0}px;display:flex;flex-direction:column;gap:26px}}
.chip{{display:flex;align-items:center;gap:14px;box-sizing:border-box;height:{76 if tall else 60}px;padding:0 {24 if tall else 20}px 0 {18 if tall else 16}px;border-radius:{26 if tall else 22}px;color:#eafff8;white-space:nowrap;
  font-size:{31 if tall else 30}px;font-weight:600;background:linear-gradient(180deg,rgba(255,255,255,.16),rgba(255,255,255,.05)),rgba(3,30,21,{.94 if kind in ("krintegrity", "krisusfs") else .72});
  box-shadow:inset 0 2px 0 rgba(255,255,255,.42),inset 0 0 0 1.5px rgba(255,255,255,.2),0 12px 30px rgba(0,0,0,.4)}}
.chip i{{font-style:normal;font-size:{34 if tall else 31}px}} .chip b{{color:#2ff5c0;font-weight:800}}
.foot{{bottom:34px;font-weight:700;font-size:28px;color:#9ff5dc;white-space:nowrap}} .foot b{{color:#eafff8}}
</style></head><body>{UFO_DEFS if kind == "asb" else ""}
<svg width="{w}" height="{h}" viewBox="0 0 {w} {h}" style="left:0;top:0"><defs>
<radialGradient id="bg" gradientUnits="userSpaceOnUse" cx="{cx}" cy="{cy}" r="{w * .72}"><stop offset="0" stop-color="#0f5a40"/><stop offset=".32" stop-color="#072c20"/><stop offset=".72" stop-color="#03160f"/><stop offset="1" stop-color="#010805"/></radialGradient>
<radialGradient id="hole"><stop offset="0" stop-color="#0c5a41" stop-opacity=".9"/><stop offset=".6" stop-color="#06261b" stop-opacity=".8"/><stop offset="1" stop-color="#06261b" stop-opacity="0"/></radialGradient>
<linearGradient id="beam" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#65efc9" stop-opacity=".55"/><stop offset="1" stop-color="#00f0b4" stop-opacity=".06"/></linearGradient>
<linearGradient id="gold" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#ffefb8"/><stop offset="1" stop-color="#c8963f"/></linearGradient>
<linearGradient id="mint" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#5ff0c2"/><stop offset="1" stop-color="#17a57a"/></linearGradient>
<linearGradient id="fg" x1="0" x2="1" y1="0" y2="0"><stop offset="0" stop-color="#fff"/><stop offset="{1 if tall else .9 * (cx + 330 * s) / w - .1:.3f}" stop-color="#fff"/><stop offset="{1 if tall else (cx + 320 * s) / w:.3f}" stop-color="{"#fff" if tall else "#000"}"/></linearGradient>
<mask id="fade" maskUnits="userSpaceOnUse" x="0" y="0" width="{w}" height="{h}"><rect width="{w}" height="{h}" fill="url(#fg)"/></mask>
<pattern id="dots" width="20" height="20" patternUnits="userSpaceOnUse"><circle cx="10" cy="10" r="1.3" fill="#00f0b4" fill-opacity=".13"/></pattern>
<filter id="glow" filterUnits="userSpaceOnUse" x="0" y="0" width="1672" height="941"><feGaussianBlur stdDeviation="3.500" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge></filter>
<filter id="soft" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="9"/></filter></defs>
<rect width="{w}" height="{h}" fill="url(#bg)"/>{rays}<rect width="{w}" height="{h}" fill="url(#dots)"/><g{"" if kind == "krizygisk" or tall else ' mask="url(#fade)"'}>{under}</g>
<rect x="1.5" y="1.5" width="{w - 3}" height="{h - 3}" fill="none" stroke="#34d399" stroke-opacity=".3" stroke-width="3"/></svg>
{top}{body}</body></html>'''


SHOT = r"""
const { chromium } = require('playwright'); const fs = require('fs');
(async () => {
  const b = await chromium.launch(); let bad = 0;
  for (const j of JSON.parse(fs.readFileSync(process.argv[1], 'utf8'))) {
    const p = await b.newPage({ viewport: { width: j.w, height: j.h }, deviceScaleFactor: 1 });
    await p.setContent(fs.readFileSync(j.html, 'utf8')); await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(150);
    // no text may leave the picture, its chip or meet another text
    const r = await p.evaluate(() => {
      const out = [], box = (e) => { const g = document.createRange(); g.selectNodeContents(e); return g.getBoundingClientRect(); };
      const all = [...document.querySelectorAll('.name,.tag,.sub,.foot,.chip')].map((e) => [e.textContent, e.classList.contains('chip') ? e.getBoundingClientRect() : box(e), e]);
      for (const [t, q] of all) if (q.left < 20 || q.right > innerWidth - 20 || q.top < 0 || q.bottom > innerHeight - 8) out.push('outside: ' + t);
      for (const c of document.querySelectorAll('.chip')) if (c.scrollWidth > c.clientWidth + 1) out.push('chip overflow: ' + c.textContent);
      for (let i = 0; i < all.length; i++) for (let k = i + 1; k < all.length; k++) {
        const a = all[i][1], c = all[k][1];
        if (a.left < c.right - 1 && c.left < a.right - 1 && a.top < c.bottom - 6 && c.top < a.bottom - 6) out.push('overlap: ' + all[i][0] + ' / ' + all[k][0]);
      }
      return out; });
    if (r.length) { bad = 1; console.log(j.png, r); }
    await p.screenshot({ path: j.png }); await p.close();
  }
  await b.close(); process.exit(bad);
})();"""


def main():
    import json
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        tmp, jobs = pathlib.Path(tmp), []
        for kind in TEXT:
            for place, (_, w, h) in PLACES.items():
                f = tmp / f"{kind}-{place}.html"
                f.write_text(page(kind, place), encoding="utf-8")
                jobs.append({"html": str(f), "png": str(f.with_suffix(".png")), "w": w, "h": h})
        (tmp / "jobs.json").write_text(json.dumps(jobs))
        code = subprocess.run(["node", "-e", SHOT, str(tmp / "jobs.json")]).returncode
        for j in jobs:
            dst = OUT / pathlib.Path(j["png"]).name
            Image.open(j["png"]).convert("RGB").save(dst, optimize=True)
            print(dst.name, f'{j["w"]}x{j["h"]}', dst.stat().st_size // 1024, "KB")
    raise SystemExit(code)


if __name__ == "__main__":
    main()
