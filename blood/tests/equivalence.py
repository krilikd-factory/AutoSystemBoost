#!/usr/bin/env python3
"""asb-digest against the awk and shell it stands in for.

    python3 -I blood/tests/equivalence.py PROGRAM [--cases N] [--awk AWK] [--run "qemu-aarch64-static ..."]

The originals are cut out of tools/logkit as they are now, so a change there that is not followed
in blood/ fails here. Inputs are made up (no phone data) and then damaged at random. The program
must print exactly what the original prints, or refuse (exit 3) and print nothing.
"""
import argparse, os, random, shlex, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DIGEST = (ROOT / "tools/logkit/asb_fullday_digest.sh").read_text(encoding="utf-8")
STACK = (ROOT / "tools/logkit/asb_log_stack.sh").read_text(encoding="utf-8")


def cut(text, start, end):
    i = text.index(start) + len(start)
    return text[i:text.index(end, i)]


RNET = cut(DIGEST, """awk -v A="$_fs0" -v MAP="$_DIR/uid_map.txt" '""", """' "$_rn_f\"""")
STACKX = cut(STACK, """awk -v sw="$_dg_b" '""", """' "$_dg_d/stack_timeline.txt\"""")
CFG = ("_h_cfg=''\nif " + cut(DIGEST, 'elif [ -f "$_CFG" ]; then', '_h_cfg="$_h_cfg,no_wifi:1"\nfi\n').join(
    ['[ -f "$_CFG" ]; then', '_h_cfg="$_h_cfg,no_wifi:1"\nfi\n']) + "printf 'fingerprint\\t%s\\n' \"$_h_cfg\"\n")

KEYS = cut(DIGEST, "  for _k in ", "; do\n    _v=").split()
T0 = 1790000000


def rnet_case(r):
    uids = r.sample([0, 1000, 1073, 10050, 10123, 10210, 10333, 99910123], 6)
    umap = "".join(f"{u} com.example.a{u}\n" for u in uids if r.random() < .7)
    out = [f"===== NETSTATS epoch={T0 + 90000} at=x", "Active interfaces:",
           "  iface=wlan0 ident=[{type=1, networkId=\"x\"}]", "Dev stats:", "UID stats:"]
    for u in uids:
        for tag in ("0x0", "0x0", "0x1a", "0x0f"):
            out.append(f"  ident=[{{type={r.choice([0, 0, 1])}, subType=COMBINED}}] uid={u} set={r.choice(['DEFAULT', 'FOREGROUND'])} tag={tag}")
            out.append("    NetworkStatsHistory: bucketDuration=7200")
            for _ in range(r.randint(0, 3)):
                n = r.choice([0, 500, 2**18, 2**20, 5 * 2**19, 2**23, 3 * 2**24, r.randint(0, 10**9)])
                out.append(f"      st={T0 + r.randint(-3, 14) * 7200} rb={n} rp={r.randint(0, 9)} tb={r.randint(0, 2**21)} tp=1 op=0")
    out += ["UID tag stats:", "  ident=[] uid=10123 set=DEFAULT tag=0x0", f"      st={T0} rb=999999999 rp=1 tb=1 tp=1 op=0",
            " users {uid=10333,package=com.example.late} {uid=5,package=a=b}"]
    return [str(T0 + r.randint(0, 9000)), umap, "\n".join(out) + r.choice(["\n", ""])]


def stack_case(r):
    out = []
    for i in range(r.randint(0, 4)):
        out.append(f"===== STACK T{i} boot={r.choice('abc')}1 epoch={T0 + i * 600} =====")
        lines = ["krilikd_marker=KRILIKD 1", "exec_gate_node=present", "monitor_mode=ptrace", "krizygisk_module=v5\t(5)",
                 "safe_mode=on", "zygote_64_status=not_injected", "zygote_32_status=injected", "daemon_32_status=crashed",
                 "crash_protection.suspended=1", "krilikd_stack_id=ab-12", "krilikd_tokens=BORE ADIOS FAIR", "krilikd_caps=absent",
                 "sched_bore=1", "io_scheduler.sda=adios", "io_scheduler.sdb=none", "io_scheduler.sdc", "zram.zram0=algo=lz4 size=1",
                 "zram.zram1=size=1 algo=zstd", "tcp_congestion=bbr", f"module_load_errors={r.randint(0, 12)}", "", "other=1",
                 "krizygisk_diag:\n  + one\n  x two\n  ! three\n  \u2713 Result: all good (3/4) \u00e9 and a long tail after forty characters",
                 "  not in the check"]
        out += r.sample(lines, r.randint(3, len(lines)))
    return [r.choice(["", f"{T0 + 5000} 1 0", f"{T0 - 5} 1 0", "x 1 0", "1 2"]), "\n".join(out) + "\n"]


def cfg_case(r):
    def conf():
        out = ["# settings", "other=1"]
        for k in KEYS:
            for _ in range(r.choice([0, 1, 1, 2])):
                out.append(r.choice(["", " ", "\t", "#"]) + k + "=" + r.choice(["1", "off", "", "a:b,c", "live # note", " 9 \r", "a=b"]))
        r.shuffle(out)
        return "\n".join(out) + "\n"
    snap = "".join(f"{r.choice(['governor', 'governor', 'other'])}\t{k}\t{r.choice(['1', '', 'x y', '1,2:3'])}\t0\n" for k in KEYS if r.random() < .6)
    return [conf(), r.choice([snap, "", "# schema=1\n" + snap]), conf(), r.choice("01")]


def damage(r, text):
    b = bytearray(text.encode())
    for _ in range(r.choice([0, 0, 1, 2, 5])):
        if not b:
            break
        i = r.randrange(len(b))
        what = r.randrange(5)
        if what == 0:
            del b[i:i + r.randint(1, 30)]
        elif what == 1:
            b[i:i] = r.choice([b"\n", b" ", b"\t", b"=", b"uid=", b"st=", b"epoch=", b"}", b"\r", b"-", b"0x", b"1e5", b"#", b"Result"])
        elif what == 2:
            b[i] = r.choice(b"09afxz .,:=\n\t{}")
        elif what == 3:
            del b[i:]
        else:
            b[i:i] = b[max(0, i - 80):i]
    return bytes(b)


def one(a, seed):
    r = random.Random(seed)
    kind = ("rnet", "stack", "cfg")[seed % 3]
    with tempfile.TemporaryDirectory(prefix="asb_eq_") as d:
        def put(name, text):
            p = os.path.join(d, name)
            Path(p).write_bytes(damage(r, text))
            return p
        if kind == "rnet":
            since, m, s = rnet_case(r)
            m, s = put("map", m), put("stats", s)
            want = [*a.awk, "-v", "A=" + since, "-v", "MAP=" + m, RNET, s]
            args = [since, m, s]
        elif kind == "stack":
            sw, t = stack_case(r)
            t = put("stack", t)
            want = [*a.awk, "-v", "sw=" + sw, STACKX, t]
            args = [sw, t]
        else:
            conf, snap, shipped, wifi = cfg_case(r)
            args = [put("conf", conf), put("settings_snapshot.tsv", snap), put("shipped", shipped), wifi]
            want = ["sh", "-c", CFG]
        env = {"PATH": a.path, "LC_ALL": "C", "_CFG": args[0], "_DIR": d, "ASB_CFG_SHIPPED": args[-2], "_MD": d, "_wifi_used": args[-1]}
        old = subprocess.run(want, env=env, capture_output=True)
        new = subprocess.run([*a.run, a.program, kind, *args], capture_output=True)
        if new.returncode == 3 and not new.stdout:
            return kind, "refused", ""
        # $(...) in the digest drops the line ends at the end of both.
        if new.returncode == 0 and new.stdout.rstrip(b"\n") == old.stdout.rstrip(b"\n"):
            return kind, "same", ""
        return kind, "DIFFERENT", f"seed {seed} {kind} exit {new.returncode}\n  awk  {old.stdout!r}\n  blood {new.stdout!r} {new.stderr!r}"


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    p.add_argument("program")
    p.add_argument("--cases", type=int, default=3000)
    p.add_argument("--first", type=int, default=0)
    p.add_argument("--awk", default="awk")
    p.add_argument("--run", default="")
    a = p.parse_args()
    a.program, a.awk, a.run = os.path.abspath(a.program), shlex.split(a.awk), shlex.split(a.run)
    a.path = os.environ.get("PATH", "/usr/bin:/bin")
    n, bad = {}, []
    with ThreadPoolExecutor(os.cpu_count()) as pool:
        for kind, what, why in pool.map(lambda s: one(a, s), range(a.first, a.first + a.cases)):
            n[kind, what] = n.get((kind, what), 0) + 1
            if why:
                bad.append(why)
    print(" ".join(f"{k}:{w}={c}" for (k, w), c in sorted(n.items())))
    print("\n".join(bad[:5]))
    # A program that refuses everything would pass the comparison and help nobody.
    weak = [k for k in ("rnet", "stack", "cfg") if n.get((k, "same"), 0) * 2 < a.cases // 3]
    if weak:
        print("refused too often:", *weak)
    return 1 if bad or weak else 0


if __name__ == "__main__":
    sys.exit(main())
