#!/usr/bin/env python3
"""Builds stack.svg - the "One system" banner of the profile README.

The three projects are drawn as the layers they occupy on the phone, bottom to top:
KRILIKD Kernel in kernel space, KriZygisk in Zygote, AutoSystemBoost as the system
service under the apps - with what passes between them and what each layer brings.
Icons are the brand PNGs, downscaled and embedded so the SVG works from a raw URL.

    python3 docs/assets/brand/build_stack.py
"""
import base64
import io
import os

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
W = 960
X0, X1 = 44, 898           # layer cards; with the control loop (to X1 + 18) the content is centred
GAP = 40                   # between cards, where the hand-off arrows sit


def icon(name, px=96):
    im = Image.open(os.path.join(HERE, name)).convert('RGBA').resize((px, px), Image.LANCZOS)
    buf = io.BytesIO()
    im.save(buf, 'PNG', optimize=True)
    return 'data:image/png;base64,' + base64.b64encode(buf.getvalue()).decode()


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


# One hue per layer, so three cards of one green no longer read as one block: ASB keeps
# the brand emerald, KriZygisk is amber-gold, the kernel a soft red. Each theme tints its
# card, chips, dot, role line, rail marker and the arrow that leaves that layer.
THEMES = {
    'asb':    {'tone': '#34d399', 'chip': '#d1fae5', 'label': '#6ee7b7', 'card0': '#0e2c24', 'card1': '#071712'},
    'kz':     {'tone': '#f5b544', 'chip': '#fdeccb', 'label': '#fcd27b', 'card0': '#2b2110', 'card1': '#120d06'},
    'kernel': {'tone': '#f2706a', 'chip': '#fde1de', 'label': '#fca29c', 'card0': '#2e1413', 'card1': '#130808'},
}

# What each layer is worth having - features a user would pick it for, not internals.
LAYERS = [
    # icon, title, role, theme, delay, chips
    ('icon_asb.png', 'AutoSystemBoost', 'SYSTEM SERVICE', 'asb', '1.6s', [
        'Smart mode by time of day', 'native governor', 'thermal guard',
        'Hi-Res DSP · 192 kHz Bluetooth', 'LTPO refresh control', 'Doze · wakelock control',
        'TCP · qdisc per network', 'Evolution: measured tuning']),
    ('icon_krizygisk.png', 'KriZygisk', 'ZYGOTE RUNTIME', 'kz', '.8s', [
        'Zygisk API v5 + ZN API v4', 'PLT: YukiPLT · LSPlt · ByteHook',
        'hiding: mounts · maps · sockets', 'crash + boot guard', 'modules by app',
        'root settings at once', 'KernelSU · APatch · Magisk', '≈770 KB']),
    ('icon_kernel.png', 'KRILIKD Kernel', 'KERNEL SPACE', 'kernel', '0s', [
        'KernelSU-Next + SUSFS', 'NoMount', 'VPN Hide', 'BORE scheduler', 'ADIOS I/O',
        'calmer sleep', 'exec gate', 'Re-Kernel', 'wakeup blocker', 'boot check in every build']),
]


def build():
    icons = {n: icon(n) for n in ('icon_asb.png', 'icon_krizygisk.png', 'icon_kernel.png')}
    A, K, R = THEMES['asb'], THEMES['kz'], THEMES['kernel']
    cx = (X0 + X1 + 18) / 2          # centre of cards + loop = W / 2

    # Lay the cards out top to bottom; each card is as tall as its chips need.
    y, cards_svg, boxes = 132, [], []
    for ic, title, role, key, delay, items in LAYERS:
        th = THEMES[key]
        tw = text_w(title, 22)
        chip_svg, bottom = chips(items, X0 + 104, y + 54, X1 - 22, th)
        h = max(112, bottom - y + 20)
        boxes.append((y, h))
        cards_svg.append(f"""
  <g>
    <rect class="lit" x="{X0}" y="{y}" width="{X1 - X0}" height="{h}" rx="18" fill="url(#card_{key})" stroke="{th["tone"]}" stroke-width="1.3" style="animation-delay:{delay}"/>
    <g transform="translate({X0 + 20},{y + (h - 68) / 2:.0f})"><image width="68" height="68" clip-path="url(#ic)" href="{icons[ic]}" xlink:href="{icons[ic]}"/></g>
    <circle class="dot" cx="{X0 + 110}" cy="{y + 30}" r="5" fill="{th["tone"]}" filter="url(#glow)" style="animation-delay:{delay}"/>
    <text class="t h" x="{X0 + 124}" y="{y + 38}">{esc(title)}</text>
    <text class="t m r" x="{X0 + 124 + tw + 18:.1f}" y="{y + 37}" style="fill:{th["tone"]}">{esc(role)}</text>
    {chip_svg}
  </g>""")
        y += h + GAP
    hw_y = y - GAP + 18
    H = hw_y + 30 + 46
    (ay, ah), (zy, zh), (ky, kh) = boxes

    p = []
    p.append(f"""<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="One system, the full stack: KRILIKD Kernel in kernel space hands Zygote to KriZygisk through the exec gate; KriZygisk serves AutoSystemBoost's Zygisk features; AutoSystemBoost, the system service under your apps, steers the kernel's power features. Each works alone.">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#03100c"/><stop offset=".55" stop-color="#07131a"/><stop offset="1" stop-color="#0d0a0a"/>
    </linearGradient>
    {chr(10).join(f'<linearGradient id="card_{k}" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="{t["card0"]}"/><stop offset="1" stop-color="{t["card1"]}"/></linearGradient>' for k, t in THEMES.items())}
    <linearGradient id="loop" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="{A["tone"]}"/><stop offset="1" stop-color="{R["tone"]}"/>
    </linearGradient>
    <pattern id="grid" width="24" height="24" patternUnits="userSpaceOnUse">
      <path d="M24 0H0V24" fill="none" stroke="#34d399" stroke-opacity=".04"/>
    </pattern>
    <filter id="glow" x="-60%" y="-60%" width="220%" height="220%">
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
      .lit {{ animation: lit 3.6s ease-in-out infinite; }}
      @keyframes lit {{ 0%, 100% {{ stroke-opacity: .35; }} 18% {{ stroke-opacity: .95; }} 40% {{ stroke-opacity: .35; }} }}
      .dot {{ animation: dot 3.6s ease-in-out infinite; }}
      @keyframes dot {{ 0%, 100% {{ opacity: .45; }} 18% {{ opacity: 1; }} 40% {{ opacity: .45; }} }}
    </style>
  </defs>
  <rect width="{W}" height="{H}" rx="22" fill="url(#bg)"/>
  <rect width="{W}" height="{H}" rx="22" fill="url(#grid)"/>
  <rect x="1" y="1" width="{W - 2}" height="{H - 2}" rx="21" fill="none" stroke="#10b981" stroke-opacity=".28"/>

  <text class="t" x="{cx}" y="40" text-anchor="middle" style="font-size:15px;fill:#6ee7b7;font-weight:800;letter-spacing:4px">ONE SYSTEM <tspan style="fill:{K["tone"]}">·</tspan> ОДНА СИСТЕМА</text>
  <text class="t s" x="{cx}" y="63" text-anchor="middle">the full stack, from the kernel to your apps · полный стек — от ядра до приложений</text>

  <rect x="{X0}" y="84" width="{X1 - X0}" height="32" rx="12" fill="none" stroke="#5eead4" stroke-opacity=".35" stroke-dasharray="4 5"/>
  <text class="t s" x="{(X0 + X1) / 2}" y="105" text-anchor="middle">your apps · games · music · camera  —  ваши приложения работают поверх всего стека</text>
  <rect x="{X0}" y="{hw_y}" width="{X1 - X0}" height="30" rx="12" fill="#0e1416" stroke="#94a3b8" stroke-opacity=".25"/>
  <text class="t s" x="{(X0 + X1) / 2}" y="{hw_y + 20}" text-anchor="middle" style="fill:#aab6c3">OnePlus · Snapdragon · Android GKI — measured on real phones, no made-up numbers</text>""")
    p.extend(cards_svg)

    # Hand-offs between the layers (upwards, in the colour of the layer that gives) and ASB's
    # control path back into the kernel (emerald into red), each centred in its gap.
    ax = X0 + 54
    for top, bottom, tone, lab, text in ((zy + zh, ky, R["tone"], R["label"], 'exec gate hands Zygote to KriZygisk'),
                                         (ay + ah, zy, K["tone"], K["label"], "Zygisk API carries ASB's in-app features")):
        p.append(f"""
  <path class="dash" d="M{ax} {bottom - 3} V{top + 5}" stroke="{tone}" stroke-width="2.4" fill="none"/>
  <path d="M{ax - 6} {top + 11} L{ax} {top + 3} L{ax + 6} {top + 11}" fill="none" stroke="{tone}" stroke-width="2.4" stroke-linecap="round"/>
  <text class="t l" x="{ax + 18}" y="{(top + bottom) / 2 + 4}" style="fill:{lab}">{text}</text>""")
    l0, l1 = ay + ah / 2, ky + kh / 2
    gy = (zy + zh + ky) / 2
    p.append(f"""
  <path class="dash" d="M{X1} {l0} H{X1 + 12} Q{X1 + 18} {l0} {X1 + 18} {l0 + 6} V{l1 - 6} Q{X1 + 18} {l1} {X1 + 12} {l1} H{X1 + 2}" stroke="url(#loop)" stroke-width="2" fill="none" stroke-opacity=".9"/>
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

    # Linked pieces for the profile README: each layer card opens its repository.
    import slicer
    org = 'https://github.com/krilikd-factory'
    raw = 'https://raw.githubusercontent.com/krilikd-factory/AutoSystemBoost/main/docs/assets/brand/links'
    cut0, cut1, cut2 = ay - 8, ay + ah + 1, zy + zh + 1
    print(slicer.write(svg, [
        (0, cut0, [(0, W, 'top', org, 'One system: the full stack')]),
        (cut0, cut1, [(0, W, 'asb', org + '/AutoSystemBoost', 'AutoSystemBoost')]),
        (cut1, cut2, [(0, W, 'kz', org + '/KriZygisk', 'KriZygisk')]),
        (cut2, H, [(0, W, 'kernel', org + '/KRILIKD-KERNEL', 'KRILIKD Kernel')]),
    ], os.path.join(HERE, 'links'), 'stack', raw))


if __name__ == '__main__':
    build()
