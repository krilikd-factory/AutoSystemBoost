#!/usr/bin/env python3
"""Forum drafts for a published ASB release: a 4PDA update notice (BBCode, Russian) from
docs/TELEGRAM_RELEASE.txt and an XDA release post (BBCode, English) from CHANGELOG.md.

Drafts only: build-release.yml sends the file to the owner's private chat and the owner posts by
hand, in their own words (XDA forbids AI-written posts; the 4PDA catalog wants a short notice
that links to the original post). Usage: forum_drafts.py VER ZIP RELEASE_URL OUT
"""
import hashlib
import os
import re
import sys

# The ASB post in the 4PDA module catalog that every update notice links back to (catalog rule).
CATALOG_POST = "https://4pda.to/forum/index.php?showtopic=915158&view=findpost&p=141912911"
XDA_THREAD = "https://xdaforums.com/t/autosystemboost-asb-v66-smart-v8-evolution-engine-dsp-oneplus.4778800/"
GROUP = "https://t.me/KRILIKD"


def telegram_blocks(path):
    title, footer, blocks = "", "", []
    for raw in open(path, encoding="utf-8"):
        line = raw.strip()
        if not line or line.startswith("#") and not line.startswith("## "):
            continue
        if line.startswith("@title "):
            title = line[7:].strip()
        elif line.startswith("@footer "):
            footer = line[8:].strip()
        elif line.startswith("## "):
            blocks.append((line[3:].strip(), []))
        elif blocks:
            blocks[-1][1].append(line)
    return title, blocks, footer


def glance(changelog):
    """The lead line and the 'at a glance' table of CHANGELOG.md."""
    text = open(changelog, encoding="utf-8").read()
    lead = next((l[2:].strip() for l in text.splitlines() if l.startswith("> **")), "")
    m = re.search(r"^## [^\n]*at a glance\n+((?:\|[^\n]*\n)+)", text, re.M)
    rows = []
    for l in (m.group(1).splitlines() if m else []):
        cells = [c.strip() for c in l.strip().strip("|").split("|")]
        if not all(set(c) <= set("-: ") for c in cells):
            rows.append(cells)
    return lead, rows


def md(s):
    s = re.sub(r"\*\*(.+?)\*\*", r"[B]\1[/B]", s)
    s = re.sub(r"\*(.+?)\*", r"[I]\1[/I]", s)
    return re.sub(r"`([^`]+)`", r"[ICODE]\1[/ICODE]", s)


def build(ver, zip_path, url, root="."):
    size_kb = os.path.getsize(zip_path) / 1024
    sha = hashlib.sha256(open(zip_path, "rb").read()).hexdigest()
    title, blocks, footer = telegram_blocks(os.path.join(root, "docs/TELEGRAM_RELEASE.txt"))
    lead, rows = glance(os.path.join(root, "CHANGELOG.md"))
    ru = [f"[b]{title}[/b]", ""]
    for head, lines in blocks:
        ru += [f"[b]{head}[/b]", "[list]"] + [f"[*]{l}" for l in lines] + ["[/list]"]
    kb_ru = f"{size_kb:,.0f}".replace(",", " ")
    ru += ["", f"Скачать: [url={url}]GitHub, релиз {ver}[/url] · ZIP {kb_ru} КБ",
           f"SHA-256: [code]{sha}[/code]",
           f"Подробное описание и установка — в [url={CATALOG_POST}]основном посте[/url]. Обсуждение и логи — [url={GROUP}]группа KRILIKD[/url].",
           "", footer]
    xda = [f"[SIZE=5][B]AutoSystemBoost {ver} is out[/B][/SIZE]", ""]
    if lead:
        xda += [md(lead), ""]
    if rows:
        xda += ["[TABLE]"] + ["[TR]" + "".join(f"[{'TH' if i == 0 else 'TD'}]{md(c)}[/{'TH' if i == 0 else 'TD'}]" for c in r) + "[/TR]"
                              for i, r in enumerate(rows)] + ["[/TABLE]", ""]
    xda += [f"[B]Download:[/B] [URL='{url}']GitHub release {ver}[/URL] ({size_kb:,.0f} KB)",
            f"[B]SHA-256:[/B] [ICODE]{sha}[/ICODE]",
            f"Full changelog: [URL='{url}']release notes[/URL] · Support and logs: [URL='{GROUP}']Telegram group[/URL]"]
    note = ["# Черновики к релизу " + ver + ". Это заготовка, а не готовый пост:",
            "# • XDA запрещает тексты, написанные ИИ (правило 15) — перепишите своими словами;",
            "# • 4PDA, каталог модулей: короткое уведомление со ссылкой на основной пост, обновите и сам основной пост;",
            f"# • тема XDA: {XDA_THREAD}", ""]
    return "\n".join(note + ["===== 4PDA: уведомление в каталоге =====", ""] + ru +
                     ["", "", "===== XDA: пост в теме ASB =====", ""] + xda) + "\n"


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    ver, zip_path, url, out = sys.argv[1:]
    text = build(ver, zip_path, url)
    assert "[list]" in text and "[TABLE]" in text and ver in text, "draft sources are missing a section"
    open(out, "w", encoding="utf-8").write(text)
    print(f"Forum drafts written: {out} ({len(text)} chars)")
