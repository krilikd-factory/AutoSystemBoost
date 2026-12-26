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

HERE = os.path.dirname(os.path.abspath(__file__))
ORG = "https://github.com/krilikd-factory"
RAW = "https://raw.githubusercontent.com/krilikd-factory/AutoSystemBoost/main/docs/assets/brand"

ORDER = ("kernel", "krisufs", "krizygisk", "krintegrity", "asb")

PROJECTS = {
    "kernel": {
        "name": "KRILIKD Kernel", "short": "Kernel", "repo": ORG + "/KRILIKD-KERNEL", "icon": "icon_kernel.png",
        "role": "KERNEL SPACE", "word": "KERNEL", "install": 1,
        "en": "GKI kernels for OnePlus: KernelSU-Next, SUSFS, BORE + ADIOS, the exec gate",
        "ru": "GKI-ядра для OnePlus: KernelSU-Next, SUSFS, BORE + ADIOS, exec gate",
        "sub": "GKI · KernelSU-Next · SUSFS", "pill": "GKI · KernelSU-Next",
        "tone": "#f2706a", "chip": "#fde1de", "label": "#fca29c", "card0": "#2e1413", "card1": "#130808",
    },
    "krisufs": {
        "name": "KriSUFS", "short": "KriSUFS", "repo": ORG + "/KriSUFS", "icon": "icon_krisufs.png",
        "role": "ROOT HIDING", "word": "SUSFS", "install": 4,
        "en": "Lean SUSFS root hiding for KernelSU: mounts, paths, maps, uname",
        "ru": "Лёгкое скрытие root через SUSFS для KernelSU: mount'ы, пути, maps, uname",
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
        "en": "Adaptive tuning module: Smart mode that learns your day",
        "ru": "Модуль адаптивной настройки: Smart-режим, который учится на вашем дне",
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
