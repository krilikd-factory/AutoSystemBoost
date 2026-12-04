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
W, H = 900, 604
X0, X1 = 150, 872          # layer column
RAIL = 120                 # x of the vertical stack rail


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


def chips(items, x, y, maxx, tone):
    out, cx, cy = [], x, y
    for it in items:
        w = text_w(it, 11.5) + 20
        if cx + w > maxx:
            cx, cy = x, cy + 26
        out.append(f'<rect x="{cx:.1f}" y="{cy}" width="{w:.1f}" height="20" rx="10" fill="{tone}" fill-opacity=".10" stroke="{tone}" stroke-opacity=".38"/>')
        out.append(f'<text class="t c" x="{cx + w / 2:.1f}" y="{cy + 14}" text-anchor="middle">{esc(it)}</text>')
        cx += w + 7
    return '\n    '.join(out)


LAYERS = [
    # y, h, icon, title, role, tone, delay, chips
    (126, 128, 'icon_asb.png', 'AutoSystemBoost', 'SYSTEM SERVICE · WEBUI', '#34d399', '1.6s', [
        '9 tweak categories', 'Smart mode · 12 day slots', 'native governor', 'thermal guard',
        'Doze · wakelocks', 'DSP · 192 kHz Bluetooth', 'LTPO refresh', 'Evolution A/A tests',
        'forever log', 'asbdiag', '13 languages']),
    (286, 104, 'icon_krizygisk.png', 'KriZygisk', 'ZYGOTE · RUNTIME', '#2dd4bf', '.8s', [
        'Zygisk API v5', 'ZN API v4', 'YukiPLT · LSPlt · ByteHook', 'crash + boot-loop guard',
        'SUSFS-aware', 'every root manager', '< 600 KB']),
    (422, 104, 'icon_kernel.png', 'KRILIKD Kernel', 'KERNEL SPACE', '#10b981', '0s', [
        'GKI', 'KernelSU-Next', 'SUSFS', 'BORE scheduler', 'ADIOS I/O', 'Re-Kernel',
        'exec gate', 'wakeup blocker', 'OnePlus builds']),
]

RAIL_LABELS = [(103, 'APPS'), (194, 'SYSTEM'), (342, 'ZYGOTE'), (478, 'KERNEL'), (553, 'HARDWARE')]


def build():
    icons = {n: icon(n) for n in ('icon_asb.png', 'icon_krizygisk.png', 'icon_kernel.png')}
    p = []
    p.append(f'''<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-label="One system, the full stack: KRILIKD Kernel in kernel space hands Zygote to KriZygisk through the exec gate; KriZygisk serves AutoSystemBoost's Zygisk features; AutoSystemBoost, the system service under your apps, steers the kernel's power features. Each works alone.">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#03100c"/><stop offset=".55" stop-color="#06151a"/><stop offset="1" stop-color="#04110d"/>
    </linearGradient>
    <linearGradient id="card" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#0e2c24"/><stop offset="1" stop-color="#071712"/>
    </linearGradient>
    <linearGradient id="rail" x1="0" y1="1" x2="0" y2="0">
      <stop offset="0" stop-color="#10b981" stop-opacity=".15"/><stop offset=".5" stop-color="#34d399" stop-opacity=".8"/><stop offset="1" stop-color="#5eead4" stop-opacity=".2"/>
    </linearGradient>
    <pattern id="grid" width="24" height="24" patternUnits="userSpaceOnUse">
      <path d="M24 0H0V24" fill="none" stroke="#34d399" stroke-opacity=".045"/>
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
      .c {{ font-size: 11.5px; fill: #c9f3e4; }}
      .s {{ font-size: 12.5px; fill: #8fcfb8; }}
      .l {{ font-size: 11.5px; font-weight: 700; fill: #6ee7b7; }}
      .rl {{ font-size: 10px; font-weight: 700; letter-spacing: 1.4px; fill: #5f9c86; }}
      .dash {{ stroke-dasharray: 5 7; animation: run 1.4s linear infinite; }}
      .dashr {{ stroke-dasharray: 5 7; animation: run 1.4s linear infinite reverse; }}
      @keyframes run {{ to {{ stroke-dashoffset: -24; }} }}
      .lit {{ animation: lit 3.6s ease-in-out infinite; }}
      @keyframes lit {{ 0%, 100% {{ stroke-opacity: .28; }} 18% {{ stroke-opacity: .95; }} 40% {{ stroke-opacity: .28; }} }}
      .dot {{ animation: dot 3.6s ease-in-out infinite; }}
      @keyframes dot {{ 0%, 100% {{ opacity: .45; }} 18% {{ opacity: 1; }} 40% {{ opacity: .45; }} }}
    </style>
  </defs>
  <rect width="{W}" height="{H}" rx="22" fill="url(#bg)"/>
  <rect width="{W}" height="{H}" rx="22" fill="url(#grid)"/>
  <rect x="1" y="1" width="{W - 2}" height="{H - 2}" rx="21" fill="none" stroke="#10b981" stroke-opacity=".28"/>

  <text class="t" x="{W / 2}" y="38" text-anchor="middle" style="font-size:14px;fill:#6ee7b7;font-weight:800;letter-spacing:4px">ONE SYSTEM · ОДНА СИСТЕМА</text>
  <text class="t s" x="{W / 2}" y="60" text-anchor="middle">the full stack, from the kernel to your apps · полный стек — от ядра до приложений</text>''')

    # Stack rail: one signal climbing from the hardware to the apps.
    p.append(f'''
  <path d="M{RAIL} 549 V96" stroke="url(#rail)" stroke-width="2" fill="none"/>
  <circle cx="{RAIL}" cy="549" r="4.5" fill="#5eead4" filter="url(#glow)">
    <animate attributeName="cy" values="549;96" dur="3.6s" repeatCount="indefinite"/>
    <animate attributeName="opacity" values="0;1;1;0" keyTimes="0;.1;.85;1" dur="3.6s" repeatCount="indefinite"/>
  </circle>''')
    for y, lab in RAIL_LABELS:
        p.append(f'  <circle cx="{RAIL}" cy="{y - 4}" r="3" fill="#0b2a21" stroke="#34d399" stroke-opacity=".7"/>')
        p.append(f'  <text class="t m rl" x="{RAIL - 12}" y="{y}" text-anchor="end">{lab}</text>')

    # Apps on top, hardware at the bottom.
    p.append(f'''
  <rect x="{X0}" y="84" width="{X1 - X0}" height="30" rx="10" fill="none" stroke="#5eead4" stroke-opacity=".35" stroke-dasharray="4 5"/>
  <text class="t s" x="{(X0 + X1) / 2}" y="103" text-anchor="middle">your apps · games · music · camera  —  ваши приложения работают поверх всего стека</text>
  <rect x="{X0}" y="534" width="{X1 - X0}" height="28" rx="10" fill="#0a1f19" stroke="#34d399" stroke-opacity=".22"/>
  <text class="t s" x="{(X0 + X1) / 2}" y="552" text-anchor="middle">OnePlus · Snapdragon · Android GKI — measured on real phones, no made-up numbers</text>''')

    for y, h, ic, title, role, tone, delay, items in LAYERS:
        tw = text_w(title, 21)
        p.append(f'''
  <g>
    <rect class="lit" x="{X0}" y="{y}" width="{X1 - X0}" height="{h}" rx="16" fill="url(#card)" stroke="{tone}" stroke-width="1.3" style="animation-delay:{delay}"/>
    <g transform="translate({X0 + 16},{y + 16})"><image width="64" height="64" clip-path="url(#ic)" href="{icons[ic]}" xlink:href="{icons[ic]}"/></g>
    <circle class="dot" cx="{X0 + 100}" cy="{y + 30}" r="5" fill="{tone}" filter="url(#glow)" style="animation-delay:{delay}"/>
    <text class="t h" x="{X0 + 113}" y="{y + 37}">{esc(title)}</text>
    <text class="t m r" x="{X0 + 113 + tw + 16:.1f}" y="{y + 36}" style="fill:{tone}">{esc(role)}</text>
    {chips(items, X0 + 96, y + 50, X1 - 14, tone)}
  </g>''')

    # Hand-offs between the layers (upwards) and ASB's control path back into the kernel.
    p.append(f'''
  <path class="dash" d="M{X0 + 48} 420 V392" stroke="#34d399" stroke-width="2.4" fill="none"/>
  <path d="M{X0 + 42} 398 L{X0 + 48} 390 L{X0 + 54} 398" fill="none" stroke="#34d399" stroke-width="2.4" stroke-linecap="round"/>
  <text class="t l" x="{X0 + 64}" y="410">exec gate hands Zygote to KriZygisk</text>
  <path class="dash" d="M{X0 + 48} 284 V256" stroke="#2dd4bf" stroke-width="2.4" fill="none"/>
  <path d="M{X0 + 42} 262 L{X0 + 48} 254 L{X0 + 54} 262" fill="none" stroke="#2dd4bf" stroke-width="2.4" stroke-linecap="round"/>
  <text class="t l" x="{X0 + 64}" y="274">Zygisk API carries ASB's in-app features</text>
  <path class="dashr" d="M{X1} 190 H{X1 + 12} Q{X1 + 18} 190 {X1 + 18} 196 V468 Q{X1 + 18} 474 {X1 + 12} 474 H{X1 + 2}" stroke="#5eead4" stroke-width="2" fill="none" stroke-opacity=".85"/>
  <path d="M{X1 + 9} 468 L{X1 + 1} 474 L{X1 + 9} 480" fill="none" stroke="#5eead4" stroke-width="2" stroke-linecap="round"/>
  <rect x="{X1 - 330}" y="396" width="318" height="22" rx="11" fill="#06151a" stroke="#5eead4" stroke-opacity=".5"/>
  <text class="t l" x="{X1 - 171}" y="411" text-anchor="middle" style="fill:#5eead4">ASB steers the kernel: wakeup blocker · Re-Kernel</text>''')

    p.append(f'''
  <text class="t s" x="{W / 2}" y="{H - 16}" text-anchor="middle" style="fill:#7fb5a3">each works alone · together they cover the whole stack — каждый работает и отдельно · вместе — весь стек</text>
</svg>
''')
    svg = '\n'.join(p)
    with open(os.path.join(HERE, 'stack.svg'), 'w', encoding='utf-8') as f:
        f.write(svg)
    print('stack.svg', len(svg), 'bytes')


if __name__ == '__main__':
    build()
