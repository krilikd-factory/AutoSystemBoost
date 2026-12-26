#!/usr/bin/env python3
"""Builds stack.svg - the "One system" banner of the profile README.

The five projects are drawn as the layers they occupy on the phone, bottom to top:
KRILIKD Kernel in kernel space, KriSUSFS driving the kernel's SUSFS, KriZygisk in Zygote,
KRINTEGRITY as the owner of attestation, AutoSystemBoost as the system service under the
apps - with what passes between them and what each layer brings. Every hand-off is taken
from the repositories:
  kernel -> KriSUSFS       the kernel ships the SUSFS that KriSUSFS drives from user space
                          (KriSUSFS README, "One stack, one ecosystem"; kernel README, SUSFS row)
  kernel -> KriZygisk     the exec gate hands Zygote to KriZygisk (kernel docs/krilikd-exec-gate.md)
  KriSUSFS -> KriZygisk    sus_map of the stack's Zygisk libraries (KriSUSFS config.sh
                          cfg_hide_zygisk_maps, utils.sh hide_zygisk_maps)
  KriSUSFS -> KRINTEGRITY  attestation properties are left to KRINTEGRITY (KriSUSFS utils.sh
                          stack_props_owned)
  KriZygisk -> KRINTEGRITY  its Play Integrity part is a Zygisk module
                          (KRINTEGRITY krintegrity_backends/pif/zygisk)
  KriZygisk -> ASB        the Zygisk API carries ASB's in-app features
  ASB -> kernel           ASB steers the kernel's power features (kernel docs/asb-integration.md)
The install order is the order of the layers, from the bottom up: each card carries its number, and
the line under the cards repeats them from 1 to 5. Icons are the brand PNGs, downscaled and embedded so the SVG works from a raw URL.

    python3 docs/assets/brand/build_stack.py
"""
import base64
import io
import os

from PIL import Image

from projects import ORDER, ORG, PROJECTS, RAW

HERE = os.path.dirname(os.path.abspath(__file__))
W = 960
X0, X1 = 62, 898           # layer cards; a lane runs on the left of them, two on the right
GAP = 44                   # between cards, where the hand-off arrows sit
LANE_L, LANE_R, LANE_LOOP = X0 - 22, X1 + 14, X1 + 30


def icon(name, px=136):
    """A brand icon as a data URI: twice the size it is drawn at, as a JPEG on the page colour
    (the corners are cut by the clip path), a third of the PNG it replaces."""
    im = Image.open(os.path.join(HERE, name)).convert('RGBA').resize((px, px), Image.LANCZOS)
    flat = Image.new('RGB', im.size, (8, 22, 18))
    flat.paste(im, mask=im.split()[3])
    buf = io.BytesIO()
    flat.save(buf, 'JPEG', quality=88, optimize=True, progressive=True, subsampling=0)
    return 'data:image/jpeg;base64,' + base64.b64encode(buf.getvalue()).decode()


def esc(s):
    return s.replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;')


def text_w(s, size):
    """Rough advance width for the sans stack the banner uses."""
    w = 0.0
    for ch in s:
        if ch in 'ilI.,:;·|!\'1':
            w += 0.30
        elif ch in ' ':
            w += 0.28
        elif ch.isupper() or ch in 'mwMW@%+':
            w += 0.68
        elif ch.isdigit():
            w += 0.56
        else:
            w += 0.53
    return w * size


def chips(items, x, y, maxx, th):
    out, cx, cy = [], x, y
    for it in items:
        w = text_w(it, 12.5) + 26
        if cx + w > maxx:
            cx, cy = x, cy + 32
        out.append(f'<rect x="{cx:.1f}" y="{cy}" width="{w:.1f}" height="24" rx="12" fill="{th["tone"]}" fill-opacity=".10" stroke="{th["tone"]}" stroke-opacity=".40"/>')
        out.append(f'<text class="t c" x="{cx + w / 2:.1f}" y="{cy + 16.5}" text-anchor="middle" style="fill:{th["chip"]}">{esc(it)}</text>')
        cx += w + 10
    return '\n    '.join(out), cy + 24


# One hue per layer (projects.py): ASB keeps the brand emerald, KRINTEGRITY its pale gold,
# KriZygisk amber, KriSUSFS sky blue, the kernel a soft red. Each theme tints its card, chips,
# dot, role line and the arrows that leave that layer.
THEMES = {k: PROJECTS[k] for k in ORDER}

# What each layer is worth having - features a user would pick it for, not internals; top to bottom.
LAYERS = [
    ('asb', '2.4s', [
        'Smart mode by time of day', 'native governor', 'thermal guard',
        'Hi-Res DSP · 192 kHz Bluetooth', 'LTPO refresh control', 'Doze · wakelock control',
        'TCP · qdisc per network', 'Evolution: measured tuning']),
    ('krintegrity', '1.8s', [
        'Play Integrity: BASIC · DEVICE · STRONG', 'software TEE: TEESimulator', 'TrickyStoreOSS keystore',
        'keybox management', 'PIF device profile', 'auto targets', 'Widevine L1 · Qualcomm', 'WebUI: RU / EN']),
    ('krizygisk', '1.2s', [
        'Zygisk API v5 + ZN API v4', 'PLT: YukiPLT · LSPlt · ByteHook',
        'hiding: mounts · maps · sockets', 'crash + boot guard', 'modules by app',
        'root settings at once', 'KernelSU · APatch · Magisk', '≈770 KB']),
    ('krisusfs', '.6s', [
        'sus-path · sus-path-loop', 'sus mounts hidden', 'sus-map: libraries on disk', 'uname spoof',
        'AVC-log spoof', 'su_compat · selinux_hide', '/sdcard hygiene', 'inotify, no idle polling', 'WebUI: RU / EN']),
    ('kernel', '0s', [
        'KernelSU-Next + SUSFS', 'NoMount', 'VPN Hide', 'BORE scheduler', 'ADIOS I/O',
        'calmer sleep', 'exec gate', 'Re-Kernel', 'wakeup blocker', 'boot check in every build']),
]
assert [k for k, _, _ in LAYERS] == list(reversed(ORDER))


def up_arrow(x, bottom, top, tone):
    """A dashed arrow rising through a gap at x, from the card below into the card above."""
    return (f'<path class="dash" d="M{x} {bottom - 3} V{top + 5}" stroke="{tone}" stroke-width="2.4" fill="none"/>'
            f'<path d="M{x - 6} {top + 11} L{x} {top + 3} L{x + 6} {top + 11}" fill="none" stroke="{tone}" stroke-width="2.4" stroke-linecap="round"/>')


def lane_arrow(side, y_from, lane, gy, x, top, tone):
    """A hand-off that skips a layer: out of the giving card's side, along a lane, into the gap
    under the receiving card and up into it at x."""
    edge = X0 if side == 'l' else X1
    d = 1 if lane > edge else -1          # +1: the lane is right of the cards
    return (f'<path class="dash" d="M{edge} {y_from} H{lane - d * 8} Q{lane} {y_from} {lane} {y_from - 8} V{gy + 8} '
            f'Q{lane} {gy} {lane - d * 8} {gy} H{x + d * 8} Q{x} {gy} {x} {gy - 8} V{top + 5}" stroke="{tone}" stroke-width="2.2" fill="none"/>'
            f'<path d="M{x - 6} {top + 11} L{x} {top + 3} L{x + 6} {top + 11}" fill="none" stroke="{tone}" stroke-width="2.2" stroke-linecap="round"/>'
            f'<circle cx="{edge}" cy="{y_from}" r="3.2" fill="{tone}"/>')


def build():
    icons = {k: icon(PROJECTS[k]['icon']) for k in ORDER}
    A, R = THEMES['asb'], THEMES['kernel']
    cx = W / 2

    # Lay the cards out top to bottom; each card is as tall as its chips need.
    y, cards_svg, box = 132, [], {}
    for key, delay, items in LAYERS:
        th = THEMES[key]
        title, role = th['name'], th['role']
        chip_svg, bottom = chips(items, X0 + 104, y + 54, X1 - 22, th)
        h = max(112, bottom - y + 20)
        box[key] = (y, h)
        cards_svg.append(f"""
  <g>
    <rect class="lit" x="{X0}" y="{y}" width="{X1 - X0}" height="{h}" rx="18" fill="url(#card_{key})" stroke="{th["tone"]}" stroke-width="1.3" style="animation-delay:{delay}"/>
    <g transform="translate({X0 + 20},{y + (h - 68) / 2:.0f})"><image width="68" height="68" clip-path="url(#ic)" href="{icons[key]}"/></g>
    <circle class="dot" cx="{X0 + 117}" cy="{y + 30}" r="12" fill="{th["tone"]}" filter="url(#glow)" style="animation-delay:{delay}"/>
    <circle cx="{X0 + 117}" cy="{y + 30}" r="12" fill="{th["tone"]}"/>
    <text class="t" x="{X0 + 117}" y="{y + 35}" text-anchor="middle" style="font-size:14px;font-weight:800;fill:#07131a">{ORDER.index(key) + 1}</text>
    <text class="t h" x="{X0 + 139}" y="{y + 38}">{esc(title)}<tspan class="m r" dx="14" style="fill:{th["tone"]}">{esc(role)}</tspan></text>
    {chip_svg}
  </g>""")
        y += h + GAP
    in_y = y - GAP + 18                 # the install order, 1 to 5
    hw_y = in_y + 88
    H = hw_y + 30 + 46
    top_of = lambda k: box[k][0]
    bot_of = lambda k: box[k][0] + box[k][1]
    mid_of = lambda k: box[k][0] + box[k][1] / 2
    gap_under = lambda k: bot_of(k) + GAP / 2       # the middle of the gap under card k

    p = []
    p.append(f"""<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="One system, the full stack of five. KRILIKD Kernel in kernel space ships the SUSFS that KriSUSFS drives and hands Zygote to KriZygisk through the exec gate. KriSUSFS hides mounts, paths and traces, hides module libraries on disk and leaves the attestation properties to KRINTEGRITY. KriZygisk loads KRINTEGRITY's Play Integrity part and carries AutoSystemBoost's in-app features. AutoSystemBoost, the system service under your apps, steers the kernel's power features. Each works alone. Install order, from the bottom up: KRILIKD Kernel, KriSUSFS, KriZygisk, KRINTEGRITY, AutoSystemBoost.">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#03100c"/><stop offset=".55" stop-color="#07131a"/><stop offset="1" stop-color="#0d0a0a"/>
    </linearGradient>
    {chr(10).join(f'<linearGradient id="card_{k}" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="{t["card0"]}"/><stop offset="1" stop-color="{t["card1"]}"/></linearGradient>' for k, t in THEMES.items())}
    <linearGradient id="loop" gradientUnits="userSpaceOnUse" x1="0" y1="{mid_of('asb')}" x2="0" y2="{mid_of('kernel')}">
      <stop offset="0" stop-color="{A["tone"]}"/><stop offset="1" stop-color="{R["tone"]}"/>
    </linearGradient>
    <pattern id="grid" width="24" height="24" patternUnits="userSpaceOnUse">
      <path d="M24 0H0V24" fill="none" stroke="#34d399" stroke-opacity=".04"/>
    </pattern>
    <filter id="glow" x="-300%" y="-300%" width="700%" height="700%">
      <feGaussianBlur stdDeviation="5" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge>
    </filter>
    <clipPath id="ic"><rect width="68" height="68" rx="17"/></clipPath>
    <style>
      .t {{ font-family: 'Segoe UI', Roboto, Helvetica, Arial, sans-serif; fill: #ecfdf5; }}
      .m {{ font-family: 'JetBrains Mono', 'Fira Code', Consolas, 'Courier New', monospace; }}
      .h {{ font-size: 22px; font-weight: 800; }}
      .r {{ font-size: 10.5px; font-weight: 700; letter-spacing: 1.8px; }}
      .c {{ font-size: 12.5px; }}
      .s {{ font-size: 13px; fill: #9fc9bb; }}
      .l {{ font-size: 12px; font-weight: 700; }}
      .dash {{ stroke-dasharray: 5 7; animation: run 1.4s linear infinite; }}
      @keyframes run {{ to {{ stroke-dashoffset: -24; }} }}
      .lit {{ animation: lit 4.8s ease-in-out infinite; }}
      @keyframes lit {{ 0%, 100% {{ stroke-opacity: .35; }} 14% {{ stroke-opacity: .95; }} 32% {{ stroke-opacity: .35; }} }}
      .dot {{ animation: dot 4.8s ease-in-out infinite; }}
      @keyframes dot {{ 0%, 100% {{ opacity: .45; }} 14% {{ opacity: 1; }} 32% {{ opacity: .45; }} }}
    </style>
  </defs>
  <rect width="{W}" height="{H}" rx="22" fill="url(#bg)"/>
  <rect width="{W}" height="{H}" rx="22" fill="url(#grid)"/>
  <rect x="1" y="1" width="{W - 2}" height="{H - 2}" rx="21" fill="none" stroke="#10b981" stroke-opacity=".28"/>

  <text class="t" x="{cx}" y="40" text-anchor="middle" style="font-size:15px;fill:#6ee7b7;font-weight:800;letter-spacing:4px">ONE SYSTEM <tspan style="fill:{THEMES["krizygisk"]["tone"]}">·</tspan> ОДНА СИСТЕМА</text>
  <text class="t s" x="{cx}" y="63" text-anchor="middle">the full stack, from the kernel to your apps · полный стек — от ядра до приложений</text>

  <rect x="{X0}" y="84" width="{X1 - X0}" height="32" rx="12" fill="none" stroke="#5eead4" stroke-opacity=".35" stroke-dasharray="4 5"/>
  <text class="t s" x="{(X0 + X1) / 2}" y="105" text-anchor="middle">your apps · games · music · camera  —  ваши приложения работают поверх всего стека</text>
  <rect x="{X0}" y="{hw_y}" width="{X1 - X0}" height="30" rx="12" fill="#0e1416" stroke="#94a3b8" stroke-opacity=".25"/>
  <text class="t s" x="{(X0 + X1) / 2}" y="{hw_y + 20}" text-anchor="middle" style="fill:#aab6c3">OnePlus · Snapdragon · Android GKI — measured on real phones, no made-up numbers</text>""")
    p.extend(cards_svg)

    # The install order: five steps of one width across the cards, each in the colour of its layer.
    gap = 20
    sw = (X1 - X0 - gap * (len(ORDER) - 1)) / len(ORDER)
    p.append(f'<text class="t" x="{cx}" y="{in_y + 16}" text-anchor="middle" style="font-size:13px;font-weight:700;fill:#aab6c3">'
             'install from the bottom up · ставьте снизу вверх</text>')
    for i, k in enumerate(ORDER):
        th, x = THEMES[k], X0 + i * (sw + gap)
        if i:
            p.append(f'<path d="M{x - gap + 4:.1f} {in_y + 50} H{x - 5:.1f} m-5 -4.5 l5 4.5 l-5 4.5" fill="none" stroke="#94a3b8" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>')
        p.append(f'<rect x="{x:.1f}" y="{in_y + 32}" width="{sw:.1f}" height="36" rx="18" fill="url(#card_{k})" stroke="{th["tone"]}" stroke-opacity=".7" stroke-width="1.3"/>'
                 f'<circle cx="{x + 18:.1f}" cy="{in_y + 50}" r="11" fill="{th["tone"]}"/>'
                 f'<text class="t" x="{x + 18:.1f}" y="{in_y + 54.5}" text-anchor="middle" style="font-size:13px;font-weight:800;fill:#07131a">{i + 1}</text>'
                 f'<text class="t" x="{x + 35:.1f}" y="{in_y + 54.3}" style="font-size:12.5px;font-weight:700">{esc(th["name"])}</text>')

    # Hand-offs, each drawn in the colour of the layer that gives and ending in the gap under
    # the layer that receives. Left of a gap: what comes up the left side; right: the right side.
    ax, bx = X0 + 54, X1 - 54
    left = lambda k, src, text: (f'<text class="t l" x="{ax + 18}" y="{gap_under(k) + 4}" style="fill:{THEMES[src]["label"]}">{esc(text)}</text>')
    right = lambda k, src, text: (f'<text class="t l" x="{bx - 18}" y="{gap_under(k) + 4}" text-anchor="end" style="fill:{THEMES[src]["label"]}">{esc(text)}</text>')
    tone = lambda k: THEMES[k]['tone']
    # kernel -> KriSUSFS, next to each other
    p.append(up_arrow(ax, top_of('kernel'), bot_of('krisusfs'), tone('kernel')))
    p.append(left('krisusfs', 'kernel', 'KriSUSFS drives the SUSFS built into the kernel'))
    # kernel -> KriZygisk, past KriSUSFS on the left lane
    p.append(lane_arrow('l', mid_of('kernel'), LANE_L, gap_under('krizygisk'), ax, bot_of('krizygisk'), tone('kernel')))
    p.append(left('krizygisk', 'kernel', 'exec gate hands Zygote to KriZygisk'))
    # KriSUSFS -> KriZygisk, next to each other, on the right
    p.append(up_arrow(bx, top_of('krisusfs'), bot_of('krizygisk'), tone('krisusfs')))
    p.append(right('krizygisk', 'krisusfs', "sus-map hides module libraries on disk"))
    # KriZygisk -> KRINTEGRITY, next to each other
    p.append(up_arrow(ax, top_of('krizygisk'), bot_of('krintegrity'), tone('krizygisk')))
    p.append(left('krintegrity', 'krizygisk', "Zygisk loads KRINTEGRITY's Play Integrity part"))
    # KriSUSFS -> KRINTEGRITY, past KriZygisk on the right lane
    p.append(lane_arrow('r', mid_of('krisusfs'), LANE_R, gap_under('krintegrity'), bx, bot_of('krintegrity'), tone('krisusfs')))
    p.append(right('krintegrity', 'krisusfs', 'KriSUSFS yields attestation properties to KRINTEGRITY'))
    # KriZygisk -> ASB, past KRINTEGRITY on the left lane
    p.append(lane_arrow('l', box['krizygisk'][0] + 30, LANE_L, gap_under('asb'), ax, bot_of('asb'), tone('krizygisk')))
    p.append(left('asb', 'krizygisk', "Zygisk API carries ASB's in-app features"))
    rule = 'one owner per surface · один владелец на поверхность'
    rw = text_w(rule, 12) * 1.1 + 36     # bold, half of it Cyrillic: wider than the estimate
    p.append(f'<rect x="{X1 - 12 - rw:.1f}" y="{gap_under("asb") - 12}" width="{rw:.1f}" height="24" rx="12" fill="#0b1210" stroke="#94a3b8" stroke-opacity=".3"/>'
             f'<text class="t l" x="{X1 - 12 - rw / 2:.1f}" y="{gap_under("asb") + 4}" text-anchor="middle" style="fill:#aab6c3;font-weight:600">{rule}</text>')
    # ASB's control path back into the kernel (emerald into red), on the outer right lane
    l0, l1 = mid_of('asb'), mid_of('kernel')
    gy = gap_under('krisusfs')
    p.append(f"""
  <path class="dash" d="M{X1} {l0} H{LANE_LOOP - 6} Q{LANE_LOOP} {l0} {LANE_LOOP} {l0 + 6} V{l1 - 6} Q{LANE_LOOP} {l1} {LANE_LOOP - 6} {l1} H{X1 + 2}" stroke="url(#loop)" stroke-width="2" fill="none" stroke-opacity=".9"/>
  <path d="M{X1 + 9} {l1 - 6} L{X1 + 1} {l1} L{X1 + 9} {l1 + 6}" fill="none" stroke="{R["tone"]}" stroke-width="2" stroke-linecap="round"/>
  <rect x="{X1 - 352}" y="{gy - 12}" width="340" height="24" rx="12" fill="#0b1210" stroke="{A["tone"]}" stroke-opacity=".55"/>
  <text class="t l" x="{X1 - 182}" y="{gy + 4}" text-anchor="middle" style="fill:{A["label"]}">ASB steers the kernel: wakeup blocker · Re-Kernel</text>

  <text class="t s" x="{cx}" y="{H - 18}" text-anchor="middle" style="fill:#8fb3a8">each works alone · together they cover the whole stack — каждый работает и отдельно · вместе — весь стек</text>
</svg>
""")
    svg = '\n'.join(p)
    with open(os.path.join(HERE, 'stack.svg'), 'w', encoding='utf-8') as f:
        f.write(svg)
    print('stack.svg', len(svg), 'bytes', f'{W}x{H}')

    # Linked pieces for the profile README: each layer card opens its repository. A cut runs
    # right under a card, so the gap above a card (what it hands up) stays in its piece.
    import slicer
    rows = [(0, top_of('asb') - 8, [(0, W, 'top', ORG, 'One system: the full stack')])]
    keys = [k for k, _, _ in LAYERS]
    for i, k in enumerate(keys):
        y0 = rows[-1][1]
        y1 = bot_of(k) + 1 if i < len(keys) - 1 else H
        rows.append((y0, y1, [(0, W, {'krizygisk': 'kz'}.get(k, k), PROJECTS[k]['repo'], PROJECTS[k]['name'])]))
    print(slicer.write(svg, rows, os.path.join(HERE, 'links'), 'stack6', RAW + '/links'))


if __name__ == '__main__':
    build()
