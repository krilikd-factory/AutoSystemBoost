#!/usr/bin/env python3
"""The three passes of asb-digest against their originals, on made-up inputs of a real size.

    python3 -I blood/bench/bench.py PROGRAM [--awk AWK] [--runs N]

Old and new runs alternate. Median wall time, median CPU time (user + system, all child
processes) and the largest resident size of one process (measured apart, through "time", because
a child starts with the size of the Python that forked it). CPU time stands in for energy: the host
has no power counter, and a phone figure needs a phone.
"""
import argparse, importlib.util, os, random, re, shlex, shutil, statistics, subprocess, sys, tempfile, time
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("equivalence", HERE.parent / "tests/equivalence.py")
eq = importlib.util.module_from_spec(spec)
spec.loader.exec_module(eq)


def run(cmd, env):
    t = time.perf_counter()
    p = subprocess.Popen(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    out = p.stdout.read()
    _, status, own = os.wait4(p.pid, 0)
    p.returncode = status
    wall = time.perf_counter() - t
    return wall * 1e3, (own.ru_utime + own.ru_stime) * 1e3, out.rstrip(b"\n")


def peak(cmd, env):
    """MB of the largest process, or None without a "time" program that reports it."""
    timer = ["/usr/bin/time", "-v"] if os.path.exists("/usr/bin/time") else ["busybox", "time", "-v"]
    if not shutil.which(timer[0]):
        return None
    err = subprocess.run([*timer, *cmd], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True).stderr
    m = re.search(r"Maximum resident set size \(kbytes\): (\d+)", err)
    return int(m.group(1)) / 1024 if m else None


def main():
    p = argparse.ArgumentParser()
    p.add_argument("program")
    p.add_argument("--awk", default="awk")
    p.add_argument("--runs", type=int, default=31)
    a = p.parse_args()
    prog, awk, r = os.path.abspath(a.program), shlex.split(a.awk), random.Random(7)
    with tempfile.TemporaryDirectory(prefix="asb_bench_") as d:
        def put(name, text):
            f = os.path.join(d, name)
            Path(f).write_text(text, encoding="utf-8")
            return f
        since, umap, stats = eq.rnet_case(r)
        body = stats.split("UID stats:\n")
        big = body[0] + "UID stats:\n" + "".join(eq.rnet_case(r)[2].split("UID stats:\n")[1].split("UID tag stats:")[0] for _ in range(60))
        m, s = put("map", umap + "".join(f"{20000 + i} com.example.b{i}\n" for i in range(400))), put("stats", big)
        t = put("stack", "".join(eq.stack_case(r)[1] for _ in range(400)))
        c, n, h = put("conf", eq.cfg_case(r)[0] + "# note\n" * 1200), put("settings_snapshot.tsv", "governor\tdoze_level\t2\t1\n"), put("shipped", eq.cfg_case(r)[2] + "# note\n" * 1200)
        env = {"PATH": os.environ["PATH"], "LC_ALL": "C", "_CFG": c, "_DIR": d, "ASB_CFG_SHIPPED": h, "_MD": d, "_wifi_used": "1"}
        cases = [("rnet", "awk", [*awk, "-v", "A=" + since, "-v", "MAP=" + m, eq.RNET, s]), ("rnet", "blood", [prog, "rnet", since, m, s]),
                 ("stack", "awk", [*awk, "-v", "sw=", eq.STACKX, t]), ("stack", "blood", [prog, "stack", "", t]),
                 ("cfg", "shell loop", ["sh", "-c", eq.CFG]), ("cfg", "one awk", ["sh", str(HERE / "cfg_one_awk.sh"), c, n, h, "1"]),
                 ("cfg", "blood", [prog, "cfg", c, n, h, "1"])]
        got = {}
        for _ in range(a.runs):
            for kind, who, cmd in cases:
                got.setdefault((kind, who), []).append(run(cmd, env))
        ok = True
        print(f"inputs: rnet {os.path.getsize(s) // 1024} KiB, stack {os.path.getsize(t) // 1024} KiB, cfg {os.path.getsize(c) // 1024} KiB; {a.runs} runs, medians")
        for (kind, who), v in got.items():
            same = len({x[2] for k, w in got if k == kind for x in got[k, w]}) == 1
            ok &= same
            w, u = (statistics.median(x[i] for x in v) for i in range(2))
            mb = peak(next(c[2] for c in cases if c[:2] == (kind, who)), env)
            print(f"{kind:6s} {who:11s} wall {w:7.2f} ms   cpu {u:7.2f} ms   rss {'-' if mb is None else f'{mb:.1f}'} MB{'' if same else '   OUTPUT DIFFERS'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
