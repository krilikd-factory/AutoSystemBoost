#!/usr/bin/env python3
"""Social preview pictures for GitHub (Settings -> Social preview), one template for every project.

usage: python3 build_github_social.py [KEY ...]            the projects below -> social/github/<key>.png
       python3 build_github_social.py --spec SPEC.json OUT.png   any project, described in a JSON file

1280x640 PNG, under 1 MB, nothing important closer than 40 px to an edge (GitHub crops and
scales the picture in link cards). The composition is the one of the previews of KRILIKD Kernel,
KriZygisk and AutoSystemBoost: the glowing name on top, a small-caps subtitle under it, the
emblem in the middle, feature chips on both sides, on the same dark emerald scene (rays, dots).
What differs per project is data: the name and how it is filled (the white-to-mint of the three
older projects, or mint-to-gold for KRINTEGRITY and KriSUFS), the subtitle, the emblem, the
words on the ring around it, the chips, the accent of the chip keywords, the gold hairline and
the footer of the two newer modules.

The emblem is an SVG or PNG file. A module mark (webroot/icon.svg of KRINTEGRITY and KriSUFS,
copied to icon_<key>.svg by build_icons.py) is placed as it is drawn, only without the dark
square behind it, inside a ring with the module's words. Any other picture is shown as a
rounded tile.

A spec is a JSON object with the keys of PROJECTS below; "emblem" is a path relative to the spec.
Chips are [keyword, rest] pairs and say only what the project's README says; no version numbers.
Needs Pillow, node with playwright (Chromium), the Inter Display and JetBrains Mono fonts.
"""
import base64
import json
import math
import pathlib
import re
import subprocess
import sys
import tempfile

from PIL import Image

HERE = pathlib.Path(__file__).resolve().parent
W, H, SAFE = 1280, 640, 40

MINT = "linear-gradient(180deg,#fff 0%,#ecfff8 40%,#a8ffe0 74%,#5fe6bd 100%)"       # the three older projects
LODGE = "linear-gradient(90deg,#3EE6B0 0%,#C9FBE8 52%,#ffe9a8 100%)"                # KRINTEGRITY, KriSUFS

PROJECTS = {
    "krintegrity": {
        "name": "KRINTEGRITY", "name_size": 108, "name_fill": LODGE,
        "subtitle": "PLAY INTEGRITY · TEE · ROOT-HIDE",
        "emblem": "icon_krintegrity.svg", "ring": "INTEGRITY · ATTEST · STRONG · VOUCHED · ",
        "accent": "#2ff5c0", "hairline": "#ffe9a8", "foot": "packaged by krilikd · the lodge",
        "left": [["Play Integrity", "· STRONG"], ["Software TEE", "· TEESimulator"], ["Keystore", "· TrickyStoreOSS"],
                 ["Keybox", "management"], ["Fingerprint", "· PIF profile"]],
        "right": [["One module", "· four backends"], ["Target", "manager"], ["Widevine L1", "restore"],
                  ["Conflict", "resolution"], ["WebUI", "· RU / EN"]],
    },
    "krisufs": {
        "name": "KRISUFS", "name_size": 116, "name_fill": LODGE,
        "subtitle": "SUSFS · ROOT-HIDE · THE WARD",
        "emblem": "icon_krisufs.svg", "ring": "SUSFS · HIDE · WARD · UNSEEN · ",
        "accent": "#2ff5c0", "hairline": "#ffe9a8", "foot": "packaged by krilikd · the lodge",
        "left": [["sus-path", "· sus-path-loop"], ["sus-mount", "· module mounts"], ["sus-map", "· Zygisk libraries"],
                 ["uname", "spoof · KMI-consistent"], ["AVC-log", "spoof"]],
        "right": [["Hygiene", "· clean /sdcard"], ["su_compat", "· selinux_hide"], ["Light", "· inotify, no polling"],
                  ["KernelSU", "· Umount modules off"], ["WebUI", "· RU / EN"]],
    },
}

TILE_BG = '<rect width="256" height="256" fill="url(#bg)"/>'
TILE_WAVES = re.compile(r'<g stroke="#1fe6ab" stroke-opacity=".14" stroke-width="2" fill="none">.*?</g>', re.S)
CX, CY = W / 2, 388          # centre of the emblem


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def emblem(path, ring):
    """(svg under the emblem, html of the emblem) around (CX, CY)."""
    path = pathlib.Path(path)
    under = [f'<circle cx="{CX}" cy="{CY}" r="210" fill="url(#hole)"/>']
    if path.suffix == ".svg" and TILE_BG in path.read_text(encoding="utf-8"):
        # a module mark: the drawing as it is, without its dark square and the two lines on it
        src = path.read_text(encoding="utf-8")
        body = src[src.index("<defs>"):src.rindex("</svg>")].replace(TILE_BG, "")
        body, n = TILE_WAVES.subn("", body)
        assert n == 1, "the mark's background lines were not found"
        body = re.sub(r'id="([^"]+)"', r'id="mk-\1"', body)
        body = re.sub(r"url\(#([^)]+)\)", r"url(#mk-\1)", body)
        size = 312
        top = (f'<svg viewBox="0 0 256 256" style="position:absolute;left:{CX - size / 2}px;top:{CY - size / 2}px;width:{size}px;'
               f'height:{size}px;overflow:visible;filter:drop-shadow(0 18px 30px rgba(0,0,0,.5))">{body}</svg>')
        r_text, r_dash, r_in = 143, 168, 122
    else:
        mime = "image/svg+xml" if path.suffix == ".svg" else "image/png"
        uri = f"data:{mime};base64,{base64.b64encode(path.read_bytes()).decode()}"
        size = 216
        top = (f'<img src="{uri}" style="position:absolute;left:{CX - size / 2}px;top:{CY - size / 2}px;width:{size}px;height:{size}px;'
               f'border-radius:{size * .21:.0f}px;box-shadow:0 0 0 2px rgba(200,255,240,.35),0 24px 60px rgba(0,0,0,.55),0 0 80px rgba(0,240,180,.32)">')
        r_text, r_dash, r_in = 150, 172, 0
    # the ring: a dashed circle with ticks, the words on a circle inside it
    under.append(f'<circle cx="{CX}" cy="{CY}" r="{r_dash}" fill="none" stroke="#3EE6B0" stroke-opacity=".55" stroke-width="1.6" stroke-dasharray="9 7"/>')
    if r_in:
        under.append(f'<circle cx="{CX}" cy="{CY}" r="{r_in}" fill="none" stroke="#3EE6B0" stroke-opacity=".16" stroke-width="1.2"/>')
    for i in range(12):
        a = math.radians(i * 30 + 15)
        long = i % 3 == 0
        r0, r1 = r_dash - (9 if long else 5), r_dash + (9 if long else 5)
        under.append(f'<line x1="{CX + r0 * math.cos(a):.1f}" y1="{CY + r0 * math.sin(a):.1f}" x2="{CX + r1 * math.cos(a):.1f}" '
                     f'y2="{CY + r1 * math.sin(a):.1f}" stroke="#5FF0C2" stroke-opacity=".7" stroke-width="1.6"/>')
    if ring:
        length = 2 * math.pi * r_text
        under.append(f'<path id="ringpath" d="M{CX} {CY - r_text} a{r_text} {r_text} 0 1 1 -0.1 0" fill="none"/>'
                     f'<text class="ring"><textPath href="#ringpath" textLength="{length - 6:.0f}" lengthAdjust="spacing">{esc(ring)}</textPath></text>')
    return "".join(under), top, r_dash


def page(p, base):
    under, top, r_dash = emblem((base / p["emblem"]).resolve(), p.get("ring", ""))
    accent, hair = p.get("accent", "#2ff5c0"), p.get("hairline")
    rays = "".join(f'<line x1="{CX}" y1="{CY}" x2="{CX + math.cos(i * math.pi / 32) * 1800:.0f}" y2="{CY + math.sin(i * math.pi / 32) * 1800:.0f}" '
                   f'stroke="#00f0b4" stroke-opacity="{.03 + .05 * (.5 + .5 * math.sin(i * 2.3)):.3f}" stroke-width="{1 + i % 3 * .5}"/>' for i in range(64))
    bullet = ('<svg class="hx" viewBox="0 0 20 22"><path d="M10 1.5 L18 6 V16 L10 20.5 L2 16 V6 Z" fill="none" stroke="#ffe9a8" stroke-width="2" stroke-linejoin="round"/></svg>'
              if hair else '<span class="dot"></span>')

    def chip(c):
        return f'<div class="chip">{bullet}<span><b>{esc(c[0])}</b> {esc(c[1])}</span></div>'
    foot = f'<div class="foot">{bullet}<span>{esc(p["foot"])}</span></div>' if p.get("foot") else ""
    hairline = (f'<div style="left:0;top:0;width:{W}px;height:3px;background:linear-gradient(90deg,transparent,{hair} 50%,transparent);opacity:.9"></div>'
                if hair else "")
    fs = p.get("name_size", 108)
    return f'''<!doctype html><html><head><meta charset="utf-8"><style>
html,body{{margin:0;width:{W}px;height:{H}px;overflow:hidden;background:#010805;font-family:"Inter Display"}}
body>*{{position:absolute}}
.g{{color:transparent;background:{p.get("name_fill", MINT)};-webkit-background-clip:text;background-clip:text;
  filter:drop-shadow(0 calc(var(--fs)*.05) calc(var(--fs)*.12) rgba(0,0,0,.6)) drop-shadow(0 0 calc(var(--fs)*.2) rgba(0,240,180,.32))}}
.name{{left:0;right:0;top:{SAFE + 5 - fs * .227:.0f}px;text-align:center;font-weight:900;font-size:var(--fs);line-height:1.18;letter-spacing:{p.get("name_spacing", 1)}px;white-space:nowrap}}
.name span{{display:inline-block;padding:0 12px}}
.tag{{left:0;right:0;top:{SAFE + 5 + fs * .727 + 20:.0f}px;text-align:center;font-weight:800;font-size:30px;line-height:1.2;letter-spacing:3px;color:#eafff8;white-space:nowrap;
  text-shadow:0 2px 10px rgba(0,0,0,.6)}}
.col{{top:{CY - 184}px;height:372px;display:flex;flex-direction:column;justify-content:space-between}}
.chip{{display:flex;align-items:center;gap:11px;box-sizing:border-box;height:52px;padding:0 20px 0 15px;border-radius:26px;color:#eafff8;white-space:nowrap;
  font-size:23px;font-weight:600;background:linear-gradient(180deg,rgba(255,255,255,.14),rgba(255,255,255,.04)),rgba(3,30,21,.74);
  box-shadow:inset 0 1.5px 0 rgba(255,255,255,.38),inset 0 0 0 1.5px rgba(255,255,255,.18),0 10px 26px rgba(0,0,0,.4)}}
.chip b{{color:{accent};font-weight:800}}
.hx{{width:19px;height:21px;flex:none}} .dot{{width:10px;height:10px;border-radius:50%;background:{accent};flex:none;box-shadow:0 0 10px {accent}}}
.foot{{left:0;right:0;bottom:{SAFE + 2}px;display:flex;justify-content:center;align-items:center;gap:10px;font:700 19px/1 "JetBrains Mono";letter-spacing:.5px;color:#ffe9a8;white-space:nowrap}}
.ring{{font:700 16px "JetBrains Mono";fill:#7ff6d2;fill-opacity:.9}}
</style></head><body>
<svg id="scene" width="{W}" height="{H}" viewBox="0 0 {W} {H}" style="left:0;top:0"><defs>
<radialGradient id="bg" gradientUnits="userSpaceOnUse" cx="{CX}" cy="{CY}" r="{W * .72}"><stop offset="0" stop-color="#0f5a40"/><stop offset=".32" stop-color="#072c20"/><stop offset=".72" stop-color="#03160f"/><stop offset="1" stop-color="#010805"/></radialGradient>
<radialGradient id="hole"><stop offset="0" stop-color="#0c5a41" stop-opacity=".9"/><stop offset=".6" stop-color="#06261b" stop-opacity=".8"/><stop offset="1" stop-color="#06261b" stop-opacity="0"/></radialGradient>
<pattern id="dots" width="20" height="20" patternUnits="userSpaceOnUse"><circle cx="10" cy="10" r="1.3" fill="#00f0b4" fill-opacity=".13"/></pattern>
<filter id="glow" x="-20%" y="-50%" width="140%" height="200%"><feGaussianBlur stdDeviation="3" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge></filter></defs>
<rect width="{W}" height="{H}" fill="url(#bg)"/>{rays}<rect width="{W}" height="{H}" fill="url(#dots)"/>
<g id="wires" fill="none" stroke="#00f0b4" stroke-opacity=".5" stroke-width="2" filter="url(#glow)"></g>{under}
<rect x="1.5" y="1.5" width="{W - 3}" height="{H - 3}" fill="none" stroke="#34d399" stroke-opacity=".3" stroke-width="3"/></svg>
{hairline}{top}
<div class="g name" style="--fs:{fs}px"><span>{esc(p["name"])}</span></div>
<div class="tag">{esc(p["subtitle"])}</div>
<div class="col" style="left:{SAFE + 6}px;align-items:flex-start">{"".join(map(chip, p["left"]))}</div>
<div class="col" style="right:{SAFE + 6}px;align-items:flex-end">{"".join(map(chip, p["right"]))}</div>
{foot}
<script>
// a wire from every chip to the ring around the emblem, as the traces of the older previews
document.fonts.ready.then(() => {{
  const g = document.getElementById('wires'), ns = 'http://www.w3.org/2000/svg', R = {r_dash + 20}, cx = {CX}, cy = {CY};
  document.querySelectorAll('.col').forEach((col, side) => {{
    const d = side ? 1 : -1, chips = [...col.children];
    chips.forEach((c, i) => {{
      const r = c.getBoundingClientRect(), y = r.top + r.height / 2, x = side ? r.left - 8 : r.right + 8;
      const a = (i - (chips.length - 1) / 2) * 0.33, ex = cx + d * R * Math.cos(a), ey = cy + R * Math.sin(a);
      const bend = ex + d * (26 + Math.abs(y - ey) * .55);
      const p = document.createElementNS(ns, 'path');
      p.setAttribute('d', `M${{x}} ${{y}} H${{bend}} L${{ex}} ${{ey}}`); g.appendChild(p);
      for (const [px, py] of [[x, y], [ex, ey]]) {{
        const k = document.createElementNS(ns, 'circle');
        k.setAttribute('cx', px); k.setAttribute('cy', py); k.setAttribute('r', 4.2); k.setAttribute('fill', '#04140e');
        k.setAttribute('stroke', '#65efc9'); k.setAttribute('stroke-opacity', 1); g.appendChild(k);
      }}
    }});
  }});
  document.body.dataset.ready = 1;
}});
</script></body></html>'''


SHOT = r"""
const { chromium } = require('playwright'); const fs = require('fs');
(async () => {
  const b = await chromium.launch(); let bad = 0;
  for (const j of JSON.parse(fs.readFileSync(process.argv[1], 'utf8'))) {
    const p = await b.newPage({ viewport: { width: j.w, height: j.h }, deviceScaleFactor: 1 });
    await p.setContent(fs.readFileSync(j.html, 'utf8')); await p.waitForSelector('body[data-ready]'); await p.waitForTimeout(150);
    // no text may leave the safe area or its chip, meet another text or run under the emblem's ring
    const r = await p.evaluate(([safe, cx, cy, ring]) => {
      const out = [], box = (e) => { const g = document.createRange(); g.selectNodeContents(e); return g.getBoundingClientRect(); };
      const all = [...document.querySelectorAll('.name span,.tag,.foot span,.chip')].map((e) => [e.textContent, e.classList.contains('chip') ? e.getBoundingClientRect() : box(e), e]);
      // a line box is taller than its letters: count from the top of the capitals to a little under the baseline
      for (const a of all) if (!a[2].classList.contains('chip')) {
        const fs = parseFloat(getComputedStyle(a[2]).fontSize), q = a[1];
        a[1] = { left: q.left, right: q.right, top: q.top + fs * .24, bottom: q.bottom - fs * .12 };
      }
      for (const [t, q] of all) if (q.left < safe || q.right > innerWidth - safe || q.top < safe || q.bottom > innerHeight - safe) out.push('outside the safe area: ' + t);
      for (const c of document.querySelectorAll('.chip')) {
        if (c.scrollWidth > c.clientWidth + 1) out.push('chip overflow: ' + c.textContent);
        const q = c.getBoundingClientRect(), nx = Math.max(q.left, Math.min(cx, q.right)), ny = Math.max(q.top, Math.min(cy, q.bottom));
        if (Math.hypot(nx - cx, ny - cy) < ring + 34) out.push('chip too close to the emblem: ' + c.textContent);
      }
      for (let i = 0; i < all.length; i++) for (let k = i + 1; k < all.length; k++) {
        const a = all[i][1], c = all[k][1];
        if (a.left < c.right - 1 && c.left < a.right - 1 && a.top < c.bottom - 4 && c.top < a.bottom - 4) out.push('overlap: ' + all[i][0] + ' / ' + all[k][0]);
      }
      return out; }, [j.safe, j.cx, j.cy, j.ring]);
    if (r.length) { bad = 1; console.log(j.png, r); }
    await p.screenshot({ path: j.png }); await p.close();
  }
  await b.close(); process.exit(bad);
})();"""


def render(jobs):
    """jobs: [(project dict, directory its emblem path is relative to, output PNG path)]."""
    with tempfile.TemporaryDirectory() as tmp:
        tmp, todo = pathlib.Path(tmp), []
        for i, (p, base, out) in enumerate(jobs):
            html = tmp / f"{i}.html"
            html.write_text(page(p, pathlib.Path(base)), encoding="utf-8")
            ring = 168 if str(p["emblem"]).endswith(".svg") else 172
            todo.append({"html": str(html), "png": str(tmp / f"{i}.png"), "w": W, "h": H, "safe": SAFE, "cx": CX, "cy": CY, "ring": ring})
        (tmp / "jobs.json").write_text(json.dumps(todo))
        code = subprocess.run(["node", "-e", SHOT, str(tmp / "jobs.json")]).returncode
        for (p, _, out), j in zip(jobs, todo):
            out = pathlib.Path(out)
            out.parent.mkdir(parents=True, exist_ok=True)
            im = Image.open(j["png"]).convert("RGB")
            assert im.size == (W, H)
            im.save(out, optimize=True)
            if out.stat().st_size > 1000 * 1000:      # GitHub takes up to 1 MB: fall back to a palette
                im.quantize(colors=256, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.FLOYDSTEINBERG).save(out, optimize=True)
            print(out, f"{W}x{H}", out.stat().st_size // 1024, "KB")
            assert out.stat().st_size < 1000 * 1000, out
    return code


def main():
    args = sys.argv[1:]
    if args[:1] == ["--spec"] and len(args) == 3:
        spec = pathlib.Path(args[1]).resolve()
        raise SystemExit(render([(json.loads(spec.read_text(encoding="utf-8")), spec.parent, args[2])]))
    keys = args or list(PROJECTS)
    if any(k not in PROJECTS for k in keys):
        raise SystemExit(__doc__)
    raise SystemExit(render([(PROJECTS[k], HERE, HERE / "social" / "github" / f"{k}.png") for k in keys]))


if __name__ == "__main__":
    main()
