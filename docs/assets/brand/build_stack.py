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
W, H = 900, 614
X0, X1 = 124, 872          # layer column
RAIL = 98                  # x of the vertical stack rail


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
        if ch in 'il.,:;·|!\'1':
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
        w = text_w(it, 11.5) + 20
        if cx + w > maxx:
            cx, cy = x, cy + 26
        out.append(f'<rect x="{cx:.1f}" y="{cy}" width="{w:.1f}" height="20" rx="10" fill="{th["tone"]}" fill-opacity=".10" stroke="{th["tone"]}" stroke-opacity=".40"/>')
        out.append(f'<text class="t c" x="{cx + w / 2:.1f}" y="{cy + 14}" text-anchor="middle" style="fill:{th["chip"]}">{esc(it)}</text>')
        cx += w + 7
    return '\n    '.join(out), cy + 20


# One hue per layer, so three cards of one green no longer read as one block: ASB keeps
# the brand emerald, KriZygisk is amber-gold, the kernel a soft red. Each theme tints its
# card, chips, dot, role line, rail marker and the arrow that leaves that layer.
THEMES = {
    'asb':    {'tone': '#34d399', 'chip': '#d1fae5', 'label': '#6ee7b7', 'card0': '#0e2c24', 'card1': '#071712'},
    'kz':     {'tone': '#f5b544', 'chip': '#fdeccb', 'label': '#fcd27b', 'card0': '#2b2110', 'card1': '#120d06'},
    'kernel': {'tone': '#f2706a', 'chip': '#fde1de', 'label': '#fca29c', 'card0': '#2e1413', 'card1': '#130808'},
}

LAYERS = [
    # y, h, icon, title, role, theme, delay, chips
    (126, 138, 'icon_asb.png', 'AutoSystemBoost', 'SYSTEM SERVICE · WEBUI', 'asb', '1.6s', [
        '9 tweak categories', 'Smart mode · 12 day slots', 'native governor', 'thermal guard',
        'Doze · wakelocks', 'DSP · 192 kHz Bluetooth', 'LTPO refresh', 'Evolution A/A tests',
        'forever log', 'asbdiag', '13 languages']),
    (296, 104, 'icon_krizygisk.png', 'KriZygisk', 'ZYGOTE · RUNTIME', 'kz', '.8s', [
        'Zygisk API v5', 'ZN API v4', 'YukiPLT · LSPlt · ByteHook', 'crash + boot-loop guard',
        'SUSFS-aware', 'every root manager', '< 600 KB']),
    (432, 104, 'icon_kernel.png', 'KRILIKD Kernel', 'KERNEL SPACE', 'kernel', '0s', [
        'GKI', 'KernelSU-Next', 'SUSFS', 'BORE scheduler', 'ADIOS I/O', 'Re-Kernel',
        'exec gate', 'wakeup blocker', 'OnePlus builds']),
]

RAIL_LABELS = [(103, 'APPS', '#5eead4'), (199, 'SYSTEM', '#34d399'), (352, 'ZYGOTE', '#f5b544'),
               (488, 'KERNEL', '#f2706a'), (563, 'HARDWARE', '#94a3b8')]


def build():
    icons = {n: icon(n) for n in ('icon_asb.png', 'icon_krizygisk.png', 'icon_kernel.png')}
    A, K, R = THEMES['asb'], THEMES['kz'], THEMES['kernel']
    cards = '\n    '.join(
        f'<linearGradient id="card_{k}" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="{t["card0"]}"/><stop offset="1" stop-color="{t["card1"]}"/></linearGradient>'
        for k, t in THEMES.items())
    p = []
    p.append(f'''<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="One system, the full stack: KRILIKD Kernel in kernel space hands Zygote to KriZygisk through the exec gate; KriZygisk serves AutoSystemBoost's Zygisk features; AutoSystemBoost, the system service under your apps, steers the kernel's power features. Each works alone.">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#03100c"/><stop offset=".55" stop-color="#07131a"/><stop offset="1" stop-color="#0d0a0a"/>
    </linearGradient>
    {cards}
    <linearGradient id="rail" x1="0" y1="1" x2="0" y2="0">
      <stop offset="0" stop-color="{R["tone"]}" stop-opacity=".35"/><stop offset=".45" stop-color="{K["tone"]}" stop-opacity=".8"/><stop offset=".8" stop-color="{A["tone"]}" stop-opacity=".85"/><stop offset="1" stop-color="#5eead4" stop-opacity=".2"/>
    </linearGradient>
    <linearGradient id="loop" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="{A["tone"]}"/><stop offset="1" stop-color="{R["tone"]}"/>
    </linearGradient>
    <pattern id="grid" width="24" height="24" patternUnits="userSpaceOnUse">
      <path d="M24 0H0V24" fill="none" stroke="#34d399" stroke-opacity=".04"/>
    </pattern>
    <filter id="glow" x="-60%" y="-60%" width="220%" height="220%">
      <feGaussianBlur stdDeviation="5" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge>
    </filter>
    <clipPath id="ic"><rect width="64" height="64" rx="16"/></clipPath>
    <style>
      .t {{ font-family: 'Segoe UI', Roboto, Helvetica, Arial, sans-serif; fill: #ecfdf5; }}
      .m {{ font-family: 'JetBrains Mono', 'Fira Code', Consolas, 'Courier New', monospace; }}
      .h {{ font-size: 21px; font-weight: 800; }}
      .r {{ font-size: 10.5px; font-weight: 700; letter-spacing: 1.6px; }}
      .c {{ font-size: 11.5px; }}
      .s {{ font-size: 12.5px; fill: #9fc9bb; }}
      .l {{ font-size: 11.5px; font-weight: 700; }}
      .rl {{ font-size: 10px; font-weight: 700; letter-spacing: 1.4px; }}
      .dash {{ stroke-dasharray: 5 7; animation: run 1.4s linear infinite; }}
      .dashr {{ stroke-dasharray: 5 7; animation: run 1.4s linear infinite reverse; }}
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

  <text class="t" x="{W / 2}" y="38" text-anchor="middle" style="font-size:14px;fill:#6ee7b7;font-weight:800;letter-spacing:4px">ONE SYSTEM <tspan style="fill:{K["tone"]}">·</tspan> ОДНА СИСТЕМА</text>
  <text class="t s" x="{W / 2}" y="60" text-anchor="middle">the full stack, from the kernel to your apps · полный стек — от ядра до приложений</text>''')

    # Stack rail: one signal climbing from the hardware to the apps, through each layer's hue.
    p.append(f'''
  <path d="M{RAIL} 559 V96" stroke="url(#rail)" stroke-width="2" fill="none"/>
  <circle cx="{RAIL}" cy="559" r="4.5" fill="#fde68a" filter="url(#glow)">
    <animate attributeName="cy" values="559;96" dur="3.6s" repeatCount="indefinite"/>
    <animate attributeName="fill" values="{R["tone"]};{K["tone"]};{A["tone"]};#5eead4" dur="3.6s" repeatCount="indefinite"/>
    <animate attributeName="opacity" values="0;1;1;0" keyTimes="0;.1;.85;1" dur="3.6s" repeatCount="indefinite"/>
  </circle>''')
    for y, lab, col in RAIL_LABELS:
        p.append(f'  <circle cx="{RAIL}" cy="{y - 4}" r="3" fill="#0b1714" stroke="{col}" stroke-opacity=".85"/>')
        p.append(f'  <text class="t m rl" x="{RAIL - 12}" y="{y}" text-anchor="end" style="fill:{col};fill-opacity:.8">{lab}</text>')

    # Apps on top, hardware at the bottom.
    p.append(f'''
  <rect x="{X0}" y="84" width="{X1 - X0}" height="30" rx="10" fill="none" stroke="#5eead4" stroke-opacity=".35" stroke-dasharray="4 5"/>
  <text class="t s" x="{(X0 + X1) / 2}" y="103" text-anchor="middle">your apps · games · music · camera  —  ваши приложения работают поверх всего стека</text>
  <rect x="{X0}" y="544" width="{X1 - X0}" height="28" rx="10" fill="#0e1416" stroke="#94a3b8" stroke-opacity=".25"/>
  <text class="t s" x="{(X0 + X1) / 2}" y="562" text-anchor="middle" style="fill:#aab6c3">OnePlus · Snapdragon · Android GKI — measured on real phones, no made-up numbers</text>''')

    for y, h, ic, title, role, key, delay, items in LAYERS:
        th = THEMES[key]
        tw = text_w(title, 21)
        chip_svg, bottom = chips(items, X0 + 96, y + 50, X1 - 14, th)
        assert bottom <= y + h - 8, f'{title}: chips end at {bottom}, card at {y + h}'
        p.append(f'''
  <g>
    <rect class="lit" x="{X0}" y="{y}" width="{X1 - X0}" height="{h}" rx="16" fill="url(#card_{key})" stroke="{th["tone"]}" stroke-width="1.3" style="animation-delay:{delay}"/>
    <g transform="translate({X0 + 16},{y + 16})"><image width="64" height="64" clip-path="url(#ic)" href="{icons[ic]}" xlink:href="{icons[ic]}"/></g>
    <circle class="dot" cx="{X0 + 100}" cy="{y + 30}" r="5" fill="{th["tone"]}" filter="url(#glow)" style="animation-delay:{delay}"/>
    <text class="t h" x="{X0 + 113}" y="{y + 37}">{esc(title)}</text>
    <text class="t m r" x="{X0 + 113 + tw + 16:.1f}" y="{y + 36}" style="fill:{th["tone"]}">{esc(role)}</text>
    {chip_svg}
  </g>''')

    # Hand-offs between the layers (upwards, in the colour of the layer that gives) and ASB's
    # control path back into the kernel (emerald into red).
    p.append(f'''
  <path class="dash" d="M{X0 + 48} 430 V402" stroke="{R["tone"]}" stroke-width="2.4" fill="none"/>
  <path d="M{X0 + 42} 408 L{X0 + 48} 400 L{X0 + 54} 408" fill="none" stroke="{R["tone"]}" stroke-width="2.4" stroke-linecap="round"/>
  <text class="t l" x="{X0 + 64}" y="420" style="fill:{R["label"]}">exec gate hands Zygote to KriZygisk</text>
  <path class="dash" d="M{X0 + 48} 294 V266" stroke="{K["tone"]}" stroke-width="2.4" fill="none"/>
  <path d="M{X0 + 42} 272 L{X0 + 48} 264 L{X0 + 54} 272" fill="none" stroke="{K["tone"]}" stroke-width="2.4" stroke-linecap="round"/>
  <text class="t l" x="{X0 + 64}" y="284" style="fill:{K["label"]}">Zygisk API carries ASB's in-app features</text>
  <path class="dashr" d="M{X1} 195 H{X1 + 12} Q{X1 + 18} 195 {X1 + 18} 201 V478 Q{X1 + 18} 484 {X1 + 12} 484 H{X1 + 2}" stroke="url(#loop)" stroke-width="2" fill="none" stroke-opacity=".9"/>
  <path d="M{X1 + 9} 478 L{X1 + 1} 484 L{X1 + 9} 490" fill="none" stroke="{R["tone"]}" stroke-width="2" stroke-linecap="round"/>
  <rect x="{X1 - 330}" y="406" width="318" height="22" rx="11" fill="#0b1210" stroke="{A["tone"]}" stroke-opacity=".55"/>
  <text class="t l" x="{X1 - 171}" y="421" text-anchor="middle" style="fill:{A["label"]}">ASB steers the kernel: wakeup blocker · Re-Kernel</text>''')

    p.append(f'''
  <text class="t s" x="{W / 2}" y="{H - 16}" text-anchor="middle" style="fill:#8fb3a8">each works alone · together they cover the whole stack — каждый работает и отдельно · вместе — весь стек</text>
</svg>
''')
    svg = '\n'.join(p)
    with open(os.path.join(HERE, 'stack.svg'), 'w', encoding='utf-8') as f:
        f.write(svg)
    print('stack.svg', len(svg), 'bytes')


if __name__ == '__main__':
    build()
