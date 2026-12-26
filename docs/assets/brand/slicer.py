"""Cuts a banner SVG into linked pieces for a GitHub README.

GitHub shows an SVG through <img>, so links drawn inside it never fire. To make a project's
icon in a banner open that project, the banner is cut into cells, each its own SVG (the same
drawing with a narrower viewBox), and the README wraps every cell in its own link. Cells of
one row sit side by side and rows stack with no gap: each <img> gets align="top", which
removes the strip a baseline-aligned image leaves under it. Embedded pictures that fall
outside a cell are dropped from that cell's file, so the pieces stay small. So is a drawing
marked <!--seal x0 y0 x1 y1-->...<!--/seal-->, and with it the fonts marked /*seal*/.../*/seal*/
that only it uses.
"""
import math
import os
import re

IMG_ABS = re.compile(r'<image href="data:[^"]*" x="([\d.\-]+)" y="([\d.\-]+)" width="([\d.]+)" height="([\d.]+)"[^>]*/>')
IMG_G = re.compile(r'<g transform="translate\(([\d.\-]+),([\d.\-]+)\)"><image width="([\d.]+)" height="([\d.]+)"[^>]*/></g>')
SEAL = re.compile(r'<!--seal ([\d.\-]+) ([\d.\-]+) ([\d.\-]+) ([\d.\-]+)-->.*?<!--/seal-->', re.S)
SEAL_FONTS = re.compile(r'/\*seal\*/.*?/\*/seal\*/', re.S)
ROOT = re.compile(r'<svg ([^>]*?)width="[\d.]+" height="[\d.]+" viewBox="[^"]*"')


def _images(svg):
    out = []
    for rx in (IMG_ABS, IMG_G):
        for m in rx.finditer(svg):
            x, y, w, h = (float(v) for v in m.groups())
            out.append((m.group(0), (x, y, x + w, y + h)))
    for m in SEAL.finditer(svg):
        out.append((m.group(0), tuple(float(v) for v in m.groups())))
    return out


def _fmt(v):
    return f'{v:.3f}'.rstrip('0').rstrip('.')


def write(svg, rows, outdir, prefix, raw_base, pad=12):
    """rows: [(y0, y1, [(x0, x1, name, href, alt), ...]), ...] covering the whole banner.

    Writes one SVG per cell into outdir and returns the README markup for all of them.
    """
    os.makedirs(outdir, exist_ok=True)
    width = max(c[1] for _, _, cells in rows for c in cells)
    images = _images(svg)
    lines = []
    for y0, y1, cells in rows:
        row = []
        for x0, x1, name, href, alt in cells:
            s = svg
            for el, (ix0, iy0, ix1, iy1) in images:
                if ix1 + pad < x0 or ix0 - pad > x1 or iy1 + pad < y0 or iy0 - pad > y1:
                    s = s.replace(el, '')
            if '<!--seal ' not in s:
                s = SEAL_FONTS.sub('', s)
            s = ROOT.sub(lambda m: f'<svg {m.group(1)}width="{_fmt(x1 - x0)}" height="{_fmt(y1 - y0)}" '
                                   f'viewBox="{_fmt(x0)} {_fmt(y0)} {_fmt(x1 - x0)} {_fmt(y1 - y0)}" preserveAspectRatio="none"', s, count=1)
            fn = f'{prefix}_{name}.svg'
            with open(os.path.join(outdir, fn), 'w', encoding='utf-8') as f:
                f.write(s)
            # cut, not rounded: rounded shares can add up to 100.001% and push the last cell to a new line
            pct = _fmt(math.floor((x1 - x0) * 100000 / width) / 1000)
            row.append(f'<a href="{href}"><img src="{raw_base}/{fn}" alt="{alt}" width="{pct}%" align="top"></a>')
        lines.append(''.join(row))
    return '\n'.join(lines)
