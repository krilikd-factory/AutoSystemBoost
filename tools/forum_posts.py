#!/usr/bin/env python3
"""Forum posts of a release, filled from the templates in docs/forum/.

usage: forum_posts.py VERSION ZIP RELEASE_URL OUT_DIR [--build N] [--date YYYY-MM-DD]
       forum_posts.py --check       fills every template for the version the changelog is about (CI)

4pda-main.txt, 4pda-update.txt   the post in the 4PDA module catalog and the update notice (Russian)
xda-main.txt, xda-update.txt     the first post of an XDA thread and a post in it (English)

In a template {{KEY}} is a value, {{IMG:x}} the attachments of docs/forum/attachments.json (xda_* on
XDA; without an id a marked place to put one at), and a line that starts with "@>=4.9 " or "@<67 " stays only for such
a version, so a post never promises what its release does not have. What is new comes from the
project's own files: docs/CHANGELOG.md (KriZygisk), or docs/TELEGRAM_RELEASE.txt and the table of
CHANGELOG.md (ASB); docs/forum/news-VERSION.txt (4PDA) and news-VERSION-xda.txt take its place when they exist. The owner reads and posts them by hand; for XDA in their own words, because the
forum does not accept texts written by an AI.

The same file is used by AutoSystemBoost and KriZygisk.
"""
import argparse
import datetime
import hashlib
import json
import os
import re
import sys
import tempfile

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
MONTHS = "January February March April May June July August September October November December".split()


def read(*path):
    with open(os.path.join(ROOT, *path), encoding="utf-8") as f:
        return f.read()


def attachments():
    return json.loads(read("docs", "forum", "attachments.json"))


def number(version):
    m = re.search(r"\d+(?:\.\d+)*", version)
    if not m:
        sys.exit(f"no number in the version: {version}")
    return tuple(int(x) for x in m.group().split("."))


def marks(text, forum):
    """The changelog's own marks as BBCode: **bold**, `code`, *italic*, [text](link)."""
    b, i = ("b", "i") if forum == "4pda" else ("B", "I")
    code = ("[i]", "[/i]") if forum == "4pda" else ("[ICODE]", "[/ICODE]")
    text = re.sub(r"\[([^\]]+)\]\((https?://[^)]+)\)", r'[url="\2"]\1[/url]' if forum == "4pda" else r"[URL='\2']\1[/URL]", text)
    text = re.sub(r"\*\*(.+?)\*\*", rf"[{b}]\1[/{b}]", text)
    text = re.sub(r"`([^`]+)`", lambda m: code[0] + m.group(1) + code[1], text)
    return re.sub(r"(?<![\w*])\*([^*\n]+)\*(?![\w*])", rf"[{i}]\1[/{i}]", text)


def news_list(version):
    """docs/CHANGELOG.md of KriZygisk: '## vX.Y', the English points, '---', the Russian ones."""
    m = re.search(rf"^## {re.escape(version)}\n(.*?)(?=^## v|\Z)", read("docs", "CHANGELOG.md"), re.M | re.S)
    if not m:
        sys.exit(f"docs/CHANGELOG.md has no section {version}")
    parts = [[l[2:].strip() for l in p.splitlines() if l.startswith("- ")] for p in re.split(r"^---$", m.group(1), flags=re.M)]
    if len(parts) < 2 or not parts[0] or not parts[1]:
        sys.exit(f"docs/CHANGELOG.md {version}: points in both languages expected")
    en, ru = parts[0], parts[1]
    return {"NEWS": "".join("\n[*]" + marks(l, "4pda") for l in ru),
            "NEWS_TOP": "".join("\n[*]" + marks(l, "4pda") for l in ru[:4]),
            "NEWS_REST": "".join("\n[*]" + marks(l, "4pda") for l in ru[4:]) or "\n[*]подробности в описании релиза",
            "NEWS_EN": "\n".join("[*]" + marks(l, "xda") for l in en)}


def news_blocks(version):
    """ASB: the blocks of docs/TELEGRAM_RELEASE.txt and the 'at a glance' table of CHANGELOG.md."""
    title, ru = "", []
    for line in map(str.strip, read("docs", "TELEGRAM_RELEASE.txt").splitlines()):
        if line.startswith("@title "):
            title = line
        elif line.startswith("## "):
            ru.append(f"[b]{line[3:]}[/b]")
        elif line and line[0] not in "#@":
            ru.append("• " + marks(line, "4pda"))
    text = read("CHANGELOG.md")
    glance = re.search(r"^## [^\n]*at a glance\n+((?:\|[^\n]*\n)+)", text, re.M)
    if version not in title or not glance or version not in text.split("\n", 1)[0]:
        sys.exit(f"docs/TELEGRAM_RELEASE.txt or CHANGELOG.md is not about {version}")
    lead = next((l[2:].strip() for l in text.splitlines() if l.startswith("> **")), "")
    rows = [[c.strip() for c in l.strip().strip("|").split("|")] for l in glance.group(1).splitlines()]
    rows = [r for r in rows if not all(set(c) <= set("-: ") for c in r)]
    en = ([marks(lead, "xda"), ""] if lead else []) + ["[TABLE]"]
    for n, r in enumerate(rows):
        t = "TD" if n else "TH"
        en.append("[TR]" + "".join(f"[{t}]{marks(c, 'xda')}[/{t}]" for c in r) + "[/TR]")
    return {"NEWS": "\n".join(ru), "NEWS_EN": "\n".join(en + ["[/TABLE]"])}


def fill(text, version, values, attach):
    out = []
    for line in text.splitlines():
        m = re.match(r"@(>=|<)([\d.]+) ", line)
        if m:
            new = number(version) >= number(m.group(2))
            if new != (m.group(1) == ">="):
                continue
            line = line[m.end():]
        out.append(line)
    text = "\n".join(out) + "\n"

    def image(m):
        kind = m.group(1)
        ids = attach["versions"].get(version, {}).get(kind) or attach["all"].get(kind) or []
        ids = [i for i in ids if kind == "zip" or not i.endswith(":" + values["ZIP_NAME"])]
        if ids and kind.startswith("xda_"):
            return " ".join(f'[ATTACH type="full"]{i}[/ATTACH]' for i in ids)
        if ids:
            return " ".join(f'[attachment="{i}"]' for i in ids)
        return f"[b][color=red]>>> ВСТАВЬТЕ СЮДА ВЛОЖЕНИЕ: {attach['files'].get(kind, kind)} <<<[/color][/b]"
    text = re.sub(r"\{\{IMG:(\w+)\}\}", image, text)
    for key, value in values.items():
        text = text.replace("{{" + key + "}}", value)
    return text


def check(name, text):
    """Every tag closed in order, nothing left to fill, nothing the project does not say."""
    bad = re.findall(r"\{\{[^}]*\}\}|^@[<>].*", text, re.M)
    stack = []
    for m in re.finditer(r"\[(/?)([A-Za-z]+)(?:=[^\[\]\n]*(?:\[[^\[\]\n]*\][^\[\]\n]*)*)?\]", text):
        close, tag = m.group(1), m.group(2).lower()
        if tag == "attachment" or tag not in KNOWN:
            continue
        if not close:
            stack.append(tag)
        elif not stack or stack.pop() != tag:
            bad.append(f"[/{tag}] at line {text[:m.start()].count(chr(10)) + 1}")
            break
    if stack:
        bad.append("not closed: " + ", ".join(stack))
    if bad:
        sys.exit(f"{name}: " + "; ".join(bad))


KNOWN = set("b i u s size color center url list spoiler code icode img table tr th td".split())


def main():
    if sys.argv[1:] == ["--check"]:
        with tempfile.TemporaryDirectory() as tmp:
            log = "docs/CHANGELOG.md" if attachments()["project"] == "KriZygisk" else "CHANGELOG.md"
            version = re.search(r"\bv\d[\d.]*", read(*log.split("/")), re.I).group()
            sys.argv[1:] = [version, os.path.join(tmp, "x-release.zip"), "https://github.com/o/r/releases/tag/x", tmp]
            open(sys.argv[2], "wb").close()
            return main()
    ap = argparse.ArgumentParser()
    ap.add_argument("version"), ap.add_argument("zip"), ap.add_argument("release_url"), ap.add_argument("out")
    ap.add_argument("--build", default=""), ap.add_argument("--date", default="")
    a = ap.parse_args()
    data = open(a.zip, "rb").read()
    day = datetime.date.fromisoformat(a.date) if a.date else datetime.datetime.now(datetime.timezone.utc).date()
    name = os.path.basename(a.zip)
    kb = len(data) / 1024
    attach = attachments()
    is_asb = attach["project"] == "ASB"
    values = {"VERSION": a.version, "BUILD": a.build, "DATE": day.strftime("%d.%m.%Y"), "DATE_EN": f"{MONTHS[day.month - 1]} {day.day}, {day.year}",
              "ZIP_NAME": name, "ZIP_URL": a.release_url.replace("/releases/tag/", "/releases/download/") + "/" + name, "RELEASE_URL": a.release_url,
              "SHA256": hashlib.sha256(data).hexdigest(), "SMART": "Smart V9" if number(a.version) >= (67,) else "Smart V8"}
    size = f"{kb / 1024:.1f}" if kb >= 1000 else f"{kb:.0f}"
    unit = ("МБ", "MB") if kb >= 1000 else ("КБ", "KB")
    values.update((news_blocks if is_asb else news_list)(a.version))
    for key, own in (("NEWS", f"news-{a.version}.txt"), ("NEWS_EN", f"news-{a.version}-xda.txt")):
        if os.path.exists(os.path.join(ROOT, "docs", "forum", own)):
            values[key] = read("docs", "forum", own).strip()
    os.makedirs(a.out, exist_ok=True)
    for forum in ("4pda", "xda"):
        values["SIZE"] = f"{size.replace('.', ',')} {unit[0]}" if forum == "4pda" else f"{size} {unit[1]}"
        for kind in ("main", "update"):
            f = f"{forum}-{kind}.txt"
            text = fill(read("docs", "forum", f), a.version, values, attach)
            check(f, text)
            out = os.path.join(a.out, f"{attach['project']}-{a.version}-{f}")
            with open(out, "w", encoding="utf-8") as w:
                w.write(text)
            print(f"{out}: {len(text)} characters")


if __name__ == "__main__":
    main()
