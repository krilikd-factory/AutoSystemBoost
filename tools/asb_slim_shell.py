#!/usr/bin/env python3
"""Remove comments and indentation from the shell scripts of a STAGED package (V66 test35).

Run by both packaging workflows on the staged package directory, never on the source tree:
the repository keeps every comment.

What is removed, line by line (the line structure is otherwise kept):
  - lines that hold only a comment, and blank lines;
  - a comment that ends a line of code (`cmd  # note` -> `cmd`);
  - leading indentation and trailing blanks.

Where a comment or a code line begins is decided by a real parser, shfmt (mvdan/sh), not by
a regular expression:
  - only `#` that shfmt reports as a comment is removed - `$#`, `${#v}`, `'#'`, `"a#b"`,
    a `#` in a case pattern or in a here-document are words or data, not comments;
  - nothing inside a multi-line quoted string or a here-document (body and terminator) is
    touched, and neither is a line that continues the previous one with a backslash;
  - the shebang line and the `# ASB:<CATEGORY>:BEGIN/END` markers stay: the installer
    (common/install.sh asb_drop_block_if_off) cuts whole blocks of service.sh and
    post-fs-data.sh by those comment lines;
  - a `MODPATH=` line keeps its indentation: the template's install_script rewrites
    `^MODPATH=` lines of service.sh, post-fs-data.sh and uninstall.sh.

Each slimmed file is then checked, and the build fails on any difference:
  - the syntax tree (shfmt --to-json, positions and comments dropped) must be identical to
    the original's in BOTH the bash and the mksh dialect;
  - the same holds after the template's own install-time strip (common/functions.sh deletes
    `^#` and `^ *$` lines of every *.sh), so what runs on the phone parses to the same tree
    as before, and whether "#!/system/bin/sh" is still present (install_script inserts a
    shebang when it is not) does not change;
  - `bash -n` and `mksh -n` must accept it whenever they accepted the original.

Files that are never touched:
  - profiles/*.sh and config/*: other scripts read them line by line (`grep '^VM_SWAPPINESS='`
    in smart_dynamic_tune.sh, `grep '^NET_TCP_KEEPIDLE='` in asb_lpm.sh, asbdiag reads
    config/profile_bounds.generated.sh);
  - any script that reads its own text ($0 or BASH_SOURCE passed to a reader, LINENO);
  - any script shfmt cannot parse in both dialects (reported, left as shipped).

Usage: asb_slim_shell.py <package-dir> [--shfmt PATH] [--check-only] [--list]
Exit 0 with a summary; 1 when a check failed (all files are restored first); 2 on a usage
error or when shfmt is missing or not the pinned version.
"""
import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

SHFMT_VERSION = "v3.15.0"
DIALECTS = ("bash", "mksh")
EXCLUDE_DIRS = ("profiles/", "config/")
# Readers that act on whole lines of shipped scripts (see the module docstring).
MARKER_RE = re.compile(rb"^\s*#\s*ASB:[A-Z0-9_]+:(BEGIN|END)\s*$")
KEEP_INDENT_RE = re.compile(rb"^\s+MODPATH=")
SELF_READ_PARAMS = ("LINENO", "BASH_SOURCE")
READERS = ("grep", "sed", "awk", "head", "tail", "cat", "cut", "wc", "sort", "tr", "cmp",
           "diff", "sha256sum", "md5sum", "cksum", "strings", "od", "xxd", "dd", "read")


def is_shell(path, rel):
    if rel.endswith(".sh"):
        return True
    try:
        with open(path, "rb") as f:
            first = f.readline(200)
    except OSError:
        return False
    return bool(re.match(rb"#!\s*/\S*/(env\s+)?(ba|mk|da|a)?sh\b", first))


def find_shfmt(argv):
    if "--shfmt" in argv:
        return argv[argv.index("--shfmt") + 1]
    return os.environ.get("ASB_SHFMT") or shutil.which("shfmt")


class Shfmt:
    def __init__(self, exe):
        self.exe = exe

    def json(self, data, dialect):
        r = subprocess.run([self.exe, "-ln", dialect, "--to-json"], input=data, capture_output=True)
        if r.returncode != 0:
            return None
        return json.loads(r.stdout.decode("utf-8"))


def is_pos(v):
    return isinstance(v, dict) and set(v) == {"Offset", "Line", "Col"}


def is_comment_list(v):
    return isinstance(v, list) and v and all(isinstance(c, dict) and is_pos(c.get("Hash")) for c in v)


def normalize(node):
    """The tree without positions and comments: what the shell executes."""
    if isinstance(node, dict):
        return {k: normalize(v) for k, v in node.items() if not is_pos(v) and not is_comment_list(v)}
    if isinstance(node, list):
        return [normalize(x) for x in node]
    return node


def walk(node, fn):
    if isinstance(node, dict):
        fn(node)
        for v in node.values():
            walk(v, fn)
    elif isinstance(node, list):
        for x in node:
            walk(x, fn)


def analyse(tree):
    """Comment start positions, lines that must stay byte-identical, self-reading."""
    comments = set()
    protect = set()
    open_eol = set()
    selfread = []

    def fn(n):
        if is_pos(n.get("Hash")):
            comments.add((n["Hash"]["Line"], n["Hash"]["Col"]))
        t = n.get("Type")
        if t in ("Lit", "SglQuoted", "DblQuoted") and is_pos(n.get("Pos")) and is_pos(n.get("End")):
            a, b = n["Pos"]["Line"], n["End"]["Line"]
            protect.update(range(a + 1, b + 1))
            open_eol.update(range(a, b))
        if is_pos(n.get("OpPos")) and str(n.get("Op", "")).startswith("<<") and n.get("Op") not in ("<<<",):
            last = n["OpPos"]["Line"]
            for k in ("ClosePos",):
                if is_pos(n.get(k)):
                    last = max(last, n[k]["Line"])
            hd = n.get("Hdoc")
            if isinstance(hd, dict) and is_pos(hd.get("End")):
                last = max(last, hd["End"]["Line"])
            protect.update(range(n["OpPos"]["Line"] + 1, last + 1))
        if t == "ParamExp" and isinstance(n.get("Param"), dict):
            p = n["Param"].get("Value")
            if p in SELF_READ_PARAMS:
                selfread.append(p)
        if t == "CallExpr":
            args = n.get("Args") or []
            words = []
            for a in args:
                parts = a.get("Parts") or []
                words.append(parts)
            if words:
                head = words[0]
                name = head[0].get("Value") if head and head[0].get("Type") == "Lit" else None
                if name in READERS:
                    for w in words[1:]:
                        def has0(x):
                            found = []
                            walk(x, lambda m: found.append(1) if m.get("Type") == "ParamExp"
                                 and isinstance(m.get("Param"), dict) and m["Param"].get("Value") == "0"
                                 else None)
                            return bool(found)
                        if has0(w):
                            selfread.append("$0 read by " + name)
        if is_pos(n.get("OpPos")) and n.get("Op") in ("<",) and isinstance(n.get("Word"), dict):
            found = []
            walk(n["Word"], lambda m: found.append(1) if m.get("Type") == "ParamExp"
                 and isinstance(m.get("Param"), dict) and m["Param"].get("Value") == "0" else None)
            if found:
                selfread.append("< $0")

    walk(tree, fn)
    return comments, protect, open_eol, selfread


def mmt_strip(data):
    """common/functions.sh: sed -e '/^#/d' -e '/^ *$/d' on every installed *.sh."""
    out = [ln for ln in data.split(b"\n") if not ln.startswith(b"#") and not re.fullmatch(rb" *", ln)]
    res = b"\n".join(out)
    return res + b"\n" if res and not res.endswith(b"\n") else res


def ends_with_continuation(line):
    s = line.rstrip(b"\r")
    n = len(s) - len(s.rstrip(b"\\"))
    return n % 2 == 1


def slim(data, comments, protect, open_eol):
    lines = data.split(b"\n")
    trailing_nl = data.endswith(b"\n")
    if trailing_nl:
        lines = lines[:-1]
    out = []
    for i, ln in enumerate(lines):
        no = i + 1
        cont = i > 0 and ends_with_continuation(lines[i - 1])
        if no in protect or cont:
            out.append(ln)
            continue
        if no == 1 and ln.startswith(b"#!"):
            out.append(ln)
            continue
        if MARKER_RE.match(ln):
            out.append(ln)
            continue
        body = ln.lstrip(b" \t")
        indent = len(ln) - len(body)
        if body.strip(b" \t\r") == b"":
            continue
        if body.startswith(b"#"):
            if (no, indent + 1) in comments:
                continue
            out.append(ln)          # a '#' the parser does not call a comment: keep as is
            continue
        cut = [c for (l, c) in comments if l == no and c > indent + 1]
        if cut:
            ln = ln[:min(cut) - 1]
            body = ln.lstrip(b" \t")
        keep = body
        stripped = keep.rstrip(b" \t")
        if no in open_eol or (stripped.endswith(b"\\") and stripped != keep):
            stripped = keep        # inside a string that goes on, or `\ ` (an escaped blank)
        if KEEP_INDENT_RE.match(ln):
            out.append(ln[:indent] + stripped)
        else:
            out.append(stripped)
    res = b"\n".join(out)
    if trailing_nl or out:
        res += b"\n"
    return res


def syntax_ok(shell, data):
    exe = shutil.which(shell)
    if not exe:
        return None
    with tempfile.NamedTemporaryFile(suffix=".sh", delete=False) as f:
        f.write(data)
        name = f.name
    try:
        return subprocess.run([exe, "-n", name], capture_output=True).returncode == 0
    finally:
        os.unlink(name)


def process(shfmt, path, rel):
    data = open(path, "rb").read()
    trees = {}
    for d in DIALECTS:
        t = shfmt.json(data, d)
        if t is None:
            return data, "skip: shfmt cannot parse it as %s" % d
        trees[d] = t
    info = [analyse(trees[d]) for d in DIALECTS]
    if info[0][0] != info[1][0]:
        return data, "skip: bash and mksh disagree on where comments are"
    selfread = info[0][3] + info[1][3]
    if selfread:
        return data, "skip: reads its own text (%s)" % ", ".join(sorted(set(selfread)))
    protect = info[0][1] | info[1][1]
    new = slim(data, info[0][0], protect, info[0][2] | info[1][2])
    if new == data:
        return data, "unchanged"
    checks = [(data, new, trees, "")]
    if rel.endswith(".sh"):
        a, b = mmt_strip(data), mmt_strip(new)
        if (b"#!/system/bin/sh" in a) != (b"#!/system/bin/sh" in b):
            raise ValueError("%s: presence of '#!/system/bin/sh' after the install-time strip changed" % rel)
        checks.append((a, b, None, ", after the install-time strip"))
    for a, b, ta_all, label in checks:
        for d in DIALECTS:
            ta = ta_all[d] if ta_all else shfmt.json(a, d)
            tb = shfmt.json(b, d)
            if ta is None or tb is None or normalize(ta) != normalize(tb):
                raise ValueError("%s: syntax tree differs (%s dialect%s)" % (rel, d, label))
    for sh in ("bash", "mksh"):
        before = syntax_ok(sh, data)
        if before and not syntax_ok(sh, new):
            raise ValueError("%s: %s -n rejects the slimmed copy" % (rel, sh))
    return new, "slimmed"


def process_safe(shfmt, path, rel):
    try:
        data = open(path, "rb").read()
        new, why = process(shfmt, path, rel)
        return data, new, why
    except ValueError as e:
        return e


def main(argv):
    if len(argv) < 2 or argv[1].startswith("-"):
        print(__doc__.split("\n\n")[-2], file=sys.stderr)
        return 2
    root = argv[1]
    check_only = "--check-only" in argv
    exe = find_shfmt(argv)
    if not exe or not os.path.isfile(exe):
        print("asb_slim_shell: shfmt not found (install %s)" % SHFMT_VERSION, file=sys.stderr)
        return 2
    ver = subprocess.run([exe, "--version"], capture_output=True, text=True).stdout.strip()
    if ver != SHFMT_VERSION and os.environ.get("ASB_SHFMT_ANY") != "1":
        print("asb_slim_shell: shfmt %s, expected the pinned %s" % (ver or "?", SHFMT_VERSION), file=sys.stderr)
        return 2
    shfmt = Shfmt(exe)
    files = []
    for dp, dn, fn in os.walk(root):
        dn.sort()
        for f in sorted(fn):
            p = os.path.join(dp, f)
            rel = os.path.relpath(p, root).replace(os.sep, "/")
            if os.path.islink(p) or not os.path.isfile(p):
                continue
            if rel.startswith(EXCLUDE_DIRS) or not is_shell(p, rel):
                continue
            files.append((p, rel))
    backup = {}
    stats = {}
    before = after = 0
    try:
        workers = max(1, min(8, os.cpu_count() or 1))
        with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
            results = list(pool.map(lambda f: process_safe(shfmt, *f), files))
        failed = [r for r in results if isinstance(r, ValueError)]
        if failed:
            raise failed[0]
        for (p, rel), (data, new, why) in zip(files, results):
            stats.setdefault(why.split(" (")[0], []).append(rel)
            if "--list" in argv:
                print("%-58s %8d -> %8d  %s" % (rel, len(data), len(new), why))
            before += len(data)
            after += len(new)
            if new != data and not check_only:
                backup[p] = data
                st = os.stat(p)
                with open(p, "wb") as f:
                    f.write(new)
                os.chmod(p, st.st_mode & 0o7777)
    except ValueError as e:
        for p, data in backup.items():
            with open(p, "wb") as f:
                f.write(data)
        print("asb_slim_shell: FAILED - %s; originals restored" % e, file=sys.stderr)
        return 1
    skipped = sorted(k for k in stats if k.startswith("skip"))
    print("asb_slim_shell: %d shell files, %d slimmed, -%d bytes (%d -> %d)%s"
          % (len(files), len(stats.get("slimmed", [])), before - after, before, after,
             "".join("; %s: %s" % (k, " ".join(stats[k])) for k in skipped)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
