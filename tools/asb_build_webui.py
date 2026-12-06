#!/usr/bin/env python3
"""Build the shipped WebUI from the readable source (webui-perf S1, S2, N6).

Run by both packaging workflows on the staged package directory, never on the source tree.
The repository keeps the readable index.html with its comments; the module zip gets:

  - webroot/app.js: the main script, minified by esbuild and loaded with `defer`, so the
    page is parsed and painted without waiting for 1.7 MB of script (S2).
  - webroot/index.html: every other inline script and every style block minified, HTML
    comments removed from the markup (S1). The settings registry (CFG_ITEMS, CFG_GROUP_OF,
    APPLY_MODE) stays readable in a non-executed <script type="text/plain"> block, line for
    line as in the source, because asbdiag, the installer and the lint read it from
    index.html line by line.
  - one build tag (module version + a hash of the source page and the translations) in the
    page (<meta name="asb-build">), in app.js (ASB_WEBUI_TAG), in every translation
    ("_asb_build") and in the URLs of app.js and the translations (?v=). The page compares
    them at start and asks to reopen it when a WebView mixed two builds (N6).

esbuild is pinned: ASB_ESBUILD (a path to the binary) or `npx --yes esbuild@0.25.0`.
Checks before anything is kept: `node --check` of app.js and of every remaining script,
the registry rows read the way asbdiag reads them are the same as in the source, every
top-level function of the source is still a top-level function of app.js (the markup's
onclick handlers call them by name), and the tag is in all three places. On any failure
the originals are restored and the exit code is 1.

Usage: asb_build_webui.py <package-dir>
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ESBUILD_VERSION = "0.25.0"
TOKEN = "@ASB_WEBUI_TAG@"
I18N_V = re.compile(r"(i18n/'?\s*\+\s*[A-Za-z_]+\s*\+\s*'\.json\?v=|i18n/'\+w\+'\.json\?v=)([A-Za-z0-9._-]+)")
MARKER = re.compile(r"ASB_UI_BUILD=[A-Za-z0-9._-]+")
REGISTRY = (("CFG_ITEMS", "\n];"), ("CFG_GROUP_OF", "\n};"), ("APPLY_MODE", "\n};"))

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from asb_slim_package import registry_rows  # noqa: E402  (the same reader asbdiag mirrors)


def esbuild_cmd():
    exe = os.environ.get("ASB_ESBUILD", "").strip()
    if exe:
        return [exe]
    npx = shutil.which("npx")
    if not npx:
        return None
    return [npx, "--yes", "esbuild@" + ESBUILD_VERSION]


def esbuild(cmd, code, loader, minify=True):
    r = subprocess.run(cmd + (["--minify"] if minify else []) + ["--charset=utf8", "--loader=" + loader, "--log-level=error"],
                       input=code.encode("utf-8"), capture_output=True, timeout=300)
    if r.returncode != 0:
        raise RuntimeError("esbuild (%s): %s" % (loader, r.stderr.decode("utf-8", "replace")[:400]))
    return r.stdout.decode("utf-8").rstrip("\n")


def node_check(path):
    node = shutil.which("node")
    if not node:
        raise RuntimeError("node not found: the build cannot check its output")
    r = subprocess.run([node, "--check", path], capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError("node --check %s: %s" % (os.path.basename(path), (r.stderr or r.stdout).strip()[:300]))


def module_version(root):
    try:
        for ln in open(os.path.join(root, "module.prop"), encoding="utf-8"):
            if ln.startswith("version="):
                return re.sub(r"[^A-Za-z0-9._-]", "", ln.split("=", 1)[1].strip()) or "dev"
    except OSError:
        pass
    return "dev"


def registry_text(main):
    out = []
    for name, end in REGISTRY:
        i = main.find("\nconst %s = " % name)
        if i < 0:
            raise RuntimeError("registry block %s not found" % name)
        j = main.index(end, i + 1) + len(end)
        out.append(main[i + 1:j])
    return "\n".join(out)


def top_functions(code):
    return set(re.findall(r"(?m)^(?:async )?function\*? ?([A-Za-z_$][A-Za-z0-9_$]*)\(", code))


def build(root):
    cmd = esbuild_cmd()
    if not cmd:
        raise RuntimeError("esbuild not available (set ASB_ESBUILD or install node/npx)")
    ver = subprocess.run(cmd + ["--version"], capture_output=True, text=True, timeout=300)
    if ver.returncode != 0 or ver.stdout.strip() != ESBUILD_VERSION:
        raise RuntimeError("esbuild %s required, got %r" % (ESBUILD_VERSION, (ver.stdout or ver.stderr).strip()[:80]))
    web = os.path.join(root, "webroot")
    idx = os.path.join(web, "index.html")
    i18n = os.path.join(web, "i18n")
    html = open(idx, encoding="utf-8").read()
    names = sorted(n for n in os.listdir(i18n) if n.endswith(".json"))
    h = hashlib.sha256(html.encode("utf-8"))
    for n in names:
        h.update(open(os.path.join(i18n, n), "rb").read())
    tag = module_version(root) + "-" + h.hexdigest()[:10]

    blocks = list(re.finditer(r"<script([^>]*)>([\s\S]*?)</script>", html))
    mains = [m for m in blocks if TOKEN in m.group(2) and "const ASB_WEBUI_TAG" in m.group(2)]
    if len(mains) != 1:
        raise RuntimeError("expected one main script with the build tag placeholder, found %d" % len(mains))
    main = mains[0]
    src_main = main.group(2)
    reg = registry_text(src_main)
    src_rows = registry_rows(html)

    def stamp(code):
        return I18N_V.sub(lambda m: m.group(1) + tag, code.replace(TOKEN, tag))

    app = esbuild(cmd, stamp(src_main), "js")

    out, pos = [], 0
    for m in blocks:
        out.append(html[pos:m.start()])
        if m is main:
            out.append('<script type="text/plain" id="asbRegistry">\n/* The settings registry, read line by line by asbdiag, the installer and the lint.\n'
                       ' * Not executed: app.js carries the same tables. */\n' + reg + '\n</script>\n'
                       '<script src="app.js?v=' + tag + '" defer></script>')
        else:
            attrs, code = m.group(1), m.group(2)
            if code.strip() and "src=" not in attrs:
                code = esbuild(cmd, stamp(code), "js")
            out.append("<script" + attrs + ">" + code + "</script>")
        pos = m.end()
    out.append(html[pos:])
    page = "".join(out)

    def style(m):
        markers = sorted(set(MARKER.findall(m.group(2))))
        css = esbuild(cmd, m.group(2), "css")
        keep = "".join("/* %s */" % x for x in markers)
        return m.group(1) + keep + css + m.group(3)
    page = re.sub(r"(<style[^>]*>)([\s\S]*?)(</style>)", style, page)

    # HTML comments in the markup only (scripts and styles are already done).
    parts = re.split(r"(<script[\s\S]*?</script>|<style[\s\S]*?</style>)", page)
    page = "".join(p if i % 2 else re.sub(r"<!--(?!\[)[\s\S]*?-->", "", p) for i, p in enumerate(parts))
    if '<meta name="asb-build"' in page:
        raise RuntimeError("the source already carries a build meta tag")
    meta = '<meta name="asb-build" content="' + tag + '">'
    cs = re.search(r'<meta charset="[^"]*">', page)
    page = page[:cs.end()] + "\n" + meta + page[cs.end():] if cs else page.replace("<head>", "<head>\n" + meta, 1)
    if '<meta name="asb-build"' not in page:
        raise RuntimeError("no <head> to carry the build tag")

    # Checks before anything is written.
    with tempfile.TemporaryDirectory() as td:
        f = os.path.join(td, "app.js")
        open(f, "w", encoding="utf-8").write(app)
        node_check(f)
        for n, m in enumerate(re.finditer(r"<script([^>]*)>([\s\S]*?)</script>", page)):
            if "text/plain" in m.group(1) or not m.group(2).strip():
                continue
            g = os.path.join(td, "s%d.js" % n)
            open(g, "w", encoding="utf-8").write(m.group(2))
            node_check(g)
    if registry_rows(page) != src_rows or not src_rows:
        raise RuntimeError("registry rows differ from the source")
    # The top-level set is read from esbuild's own unminified reprint, not from the source text:
    # tools/asb_slim_package.py runs first in CI and strips indentation, which puts nested
    # functions at column 0 too (CI run 47702438930: boot, calm, chain, ... are nested helpers
    # that minification may rename).
    lost = sorted(top_functions(esbuild(cmd, src_main, "js", minify=False)) - set(re.findall(r"function\*? ?([A-Za-z_$][A-Za-z0-9_$]*)\(", app)))
    if lost:
        raise RuntimeError("top-level functions renamed or lost: %s" % ", ".join(lost[:8]))
    if app.count(tag) < 1 or ("?v=" + tag) not in page or TOKEN in app or TOKEN in page:
        raise RuntimeError("the build tag is not stamped everywhere")

    before = len(html.encode("utf-8"))
    open(os.path.join(web, "app.js"), "w", encoding="utf-8").write(app + "\n")
    open(idx, "w", encoding="utf-8").write(page)
    jbefore = jafter = 0
    for n in names:
        p = os.path.join(i18n, n)
        raw = open(p, "rb").read()
        obj = json.loads(raw.decode("utf-8"))
        obj["_asb_build"] = tag
        new = (json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
        open(p, "wb").write(new)
        jbefore += len(raw)
        jafter += len(new)
    after = len(page.encode("utf-8")) + len(app.encode("utf-8")) + 1
    return "tag %s; page+script %d -> %d bytes (%.0f%%), index.html %d, app.js %d; translations %d -> %d" % (
        tag, before, after, 100.0 * after / before, len(page.encode("utf-8")), len(app.encode("utf-8")) + 1, jbefore, jafter)


def main():
    if len(sys.argv) != 2:
        print("usage: asb_build_webui.py <package-dir>", file=sys.stderr)
        return 2
    root = sys.argv[1]
    web = os.path.join(root, "webroot")
    if not os.path.isfile(os.path.join(web, "index.html")):
        print("asb_build_webui: no webroot/index.html under %s" % root, file=sys.stderr)
        return 2
    backup = tempfile.mkdtemp(prefix="asb_build_")
    try:
        shutil.copytree(web, os.path.join(backup, "webroot"))
        try:
            print("asb_build_webui: " + build(root))
            return 0
        except Exception as e:  # restore the readable files on any failure
            shutil.rmtree(web)
            shutil.copytree(os.path.join(backup, "webroot"), web)
            print("asb_build_webui: FAILED (%s) - originals restored" % e, file=sys.stderr)
            return 1
    finally:
        shutil.rmtree(backup, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
