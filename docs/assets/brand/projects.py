"""The five KRILIKD Factory projects, as every generator of the brand kit names them.

One place for the order, the names, the one-line descriptions, the role labels, the accents
and the links, so the organization banner, the profile header, the stack diagram, the README
link rows and the Social previews all repeat the same words.

The order is the order of the layers on the phone, bottom to top:
KRILIKD Kernel -> KriSUFS -> KriZygisk -> KRINTEGRITY -> AutoSystemBoost.
The install order is another thing and comes from the READMEs of KRINTEGRITY and KriSUFS:
kernel, KriZygisk, AutoSystemBoost, KriSUFS, KRINTEGRITY last (the owner of the attestation
properties settles over a finished base).

Accents: AutoSystemBoost keeps the brand emerald, KriZygisk amber, the kernel coral red.
KRINTEGRITY takes the pale gold of its own rim and hairlines (--gold in its WebUI); KriSUFS
takes the cool end of its mint HUD pushed to sky blue, far enough from the emerald to tell the two apart.
"""
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
ORG = "https://github.com/krilikd-factory"
RAW = "https://raw.githubusercontent.com/krilikd-factory/AutoSystemBoost/main/docs/assets/brand"

ORDER = ("kernel", "krisufs", "krizygisk", "krintegrity", "asb")

PROJECTS = {
    "kernel": {
        "name": "KRILIKD Kernel", "short": "Kernel", "repo": ORG + "/KRILIKD-KERNEL", "icon": "icon_kernel.png",
        "role": "KERNEL SPACE", "word": "KERNEL", "install": 1,
        "en": "Custom GKI kernels for OnePlus: KernelSU-Next, SUSFS, BORE + ADIOS, the exec gate",
        "ru": "Кастомные GKI-ядра для OnePlus: KernelSU-Next, SUSFS, BORE + ADIOS, exec gate",
        "sub": "GKI · KernelSU-Next · SUSFS", "pill": "GKI · KernelSU-Next",
        "tone": "#f2706a", "chip": "#fde1de", "label": "#fca29c", "card0": "#2e1413", "card1": "#130808",
    },
    "krisufs": {
        "name": "KriSUFS", "short": "KriSUFS", "repo": ORG + "/KriSUFS", "icon": "icon_krisufs.png",
        "role": "ROOT HIDING", "word": "SUSFS", "install": 4,
        "en": "Lean SUSFS root hiding for KernelSU: mounts, paths, maps, uname",
        "ru": "Лёгкое скрытие root на SUSFS для KernelSU: монтирования, пути, maps, uname",
        "sub": "SUSFS root hiding", "pill": "SUSFS root hiding",
        "tone": "#60b6fb", "chip": "#deeffe", "label": "#9dd0fc", "card0": "#0f2438", "card1": "#060f19",
    },
    "krizygisk": {
        "name": "KriZygisk", "short": "KriZygisk", "repo": ORG + "/KriZygisk", "icon": "icon_krizygisk.png",
        "role": "ZYGOTE RUNTIME", "word": "ZYGISK", "install": 2,
        "en": "One Zygisk for both module APIs on every root manager",
        "ru": "Один Zygisk для обоих API модулей на любом root-менеджере",
        "sub": "Zygisk API v5 + ZN v4", "pill": "Zygisk for every root",
        "tone": "#f5b544", "chip": "#fdeccb", "label": "#fcd27b", "card0": "#2b2110", "card1": "#120d06",
    },
    "krintegrity": {
        "name": "KRINTEGRITY", "short": "KRINTEGRITY", "repo": ORG + "/KRINTEGRITY", "icon": "icon_krintegrity.png",
        "role": "ATTESTATION", "word": "INTEGRITY", "install": 5,
        "en": "Play Integrity, keystore attestation and root hiding in one module",
        "ru": "Play Integrity, аттестация keystore и скрытие root одним модулем",
        "sub": "Play Integrity · TEE", "pill": "Play Integrity · TEE",
        "tone": "#f4e3a1", "chip": "#fdf7e0", "label": "#fbeebc", "card0": "#29281a", "card1": "#11110a",
    },
    "asb": {
        "name": "AutoSystemBoost", "short": "ASB", "repo": ORG + "/AutoSystemBoost", "icon": "icon_asb.png",
        "role": "SYSTEM SERVICE", "word": "ASB", "install": 3,
        "en": "Adaptive tuning for OnePlus: Smart mode that learns your day",
        "ru": "Адаптивная настройка OnePlus: режим «Смарт», который учится на вашем дне",
        "sub": "Smart mode · DSP · thermal", "pill": "learns how you use it",
        "tone": "#34d399", "chip": "#d1fae5", "label": "#6ee7b7", "card0": "#0e2c24", "card1": "#071712",
    },
}

EYEBROW = " ✶ ".join(PROJECTS[k]["word"] for k in ORDER)          # KERNEL ✶ SUSFS ✶ ZYGISK ✶ INTEGRITY ✶ ASB
NAMES = [PROJECTS[k]["name"] for k in ORDER]
NAMES_EN = ", ".join(NAMES[:-1]) + " and " + NAMES[-1]
INSTALL_ORDER = sorted(ORDER, key=lambda k: PROJECTS[k]["install"])


def icon_path(key):
    return os.path.join(HERE, PROJECTS[key]["icon"])


# The mark of KRINTEGRITY and KriSUFS (icon_<key>.svg, a copy of the module's webroot/icon.svg) is
# an emerald hexagon with a gold rim on a dark square with two faint lines. Where the mark is the
# emblem of a bigger picture it is placed as drawn, only without that square.
TILE_BG = '<rect width="256" height="256" fill="url(#bg)"/>'
TILE_WAVES = re.compile(r'<g stroke="#1fe6ab" stroke-opacity=".14" stroke-width="2" fill="none">.*?</g>', re.S)


def is_module_mark(path):
    return str(path).endswith(".svg") and TILE_BG in open(path, encoding="utf-8").read()


def module_mark(path, prefix="mk-"):
    """The inside of a module mark's <svg> (viewBox 0 0 256 256) without its dark square; ids get
    the prefix, so several marks and the host picture do not share ids."""
    src = open(path, encoding="utf-8").read()
    body = src[src.index("<defs>"):src.rindex("</svg>")]
    assert TILE_BG in body, "not a module mark: " + str(path)
    body, n = TILE_WAVES.subn("", body.replace(TILE_BG, ""))
    assert n == 1, "the mark's background lines were not found: " + str(path)
    body = re.sub(r'id="([^"]+)"', lambda m: f'id="{prefix}{m.group(1)}"', body)
    return re.sub(r"url\(#([^)]+)\)", lambda m: f"url(#{prefix}{m.group(1)})", body)
