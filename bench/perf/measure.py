#!/usr/bin/env python3
"""Run one benchmark process under `/usr/bin/time` and print TSV rows: wall time, peak RSS and the
bench's own metrics.

  measure.py <suite> <bench> <gc> <size> <run> <cmd...>

Wall time is measured here with a monotonic nanosecond clock (`/usr/bin/time` reports 10 ms steps);
peak RSS comes from `/usr/bin/time -l` (Darwin, bytes) or `-v` (Linux, KiB).

Every `<gc> <metric> <number>` or `<key> <number>` pair the bench prints becomes a row, so the
per-operation timings (ns/op) are kept next to wall time.
"""
import os
import platform
import re
import subprocess
import sys
import time

KIB = 1024
NS_PER_S = 1e9
# Only benchmark binaries this repository built (zig-out/), with numeric arguments: the command
# line never reaches a shell, and nothing else can be run through this script.
ROOT = os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
BUILD_DIR = os.path.join(ROOT, "zig-out")
NUMERIC_ARG = re.compile(r"^[0-9]+$")
suite, bench, gc, size, run = sys.argv[1:6]
if len(sys.argv) < 7:
    sys.exit("usage: measure.py <suite> <bench> <gc> <size> <run> <binary> [numeric args...]")
def built_binaries():
    """Executables under zig-out/, keyed by real path: the command is looked up here, so only a
    binary this repository built can run."""
    found = {}
    for d, _, names in os.walk(BUILD_DIR):
        for name in names:
            p = os.path.realpath(os.path.join(d, name))
            if os.access(p, os.X_OK):
                found[p] = p
    return found


exe = built_binaries().get(os.path.realpath(sys.argv[6]))
if exe is None:
    sys.exit(f"not a benchmark binary under {BUILD_DIR}: {sys.argv[6]}")
bad = [a for a in sys.argv[7:] if not NUMERIC_ARG.match(a)]
if bad:
    sys.exit(f"benchmark arguments must be numbers: {bad}")
cmd = [exe, *(str(int(a)) for a in sys.argv[7:])]
time_flag = "-l" if platform.system() == "Darwin" else "-v"
t0 = time.perf_counter_ns()
proc = subprocess.run(["/usr/bin/time", time_flag, *cmd], capture_output=True, text=True)
wall = (time.perf_counter_ns() - t0) / NS_PER_S
if proc.returncode != 0:
    sys.exit(f"{' '.join(cmd)} failed ({proc.returncode}):\n{proc.stdout}\n{proc.stderr}")
out, err = proc.stdout, proc.stderr

rss = None
m = re.search(r"(\d+)\s+maximum resident set size", err)
if m:
    rss = int(m.group(1))  # Darwin: bytes
m = re.search(r"Maximum resident set size \(kbytes\): (\d+)", err)
if m:
    rss = int(m.group(1)) * KIB
if rss is None:
    sys.exit(f"cannot parse /usr/bin/time output for {suite} {bench} {gc} {size}:\n{err}")

prefix = f"{suite}\t{bench}\t{gc}\t{size}\t{run}\t{wall:.6f}\t{rss}"
print(f"{prefix}\t-\t-")
num = re.compile(r"^-?[0-9]+(\.[0-9]+)?$")
for line in out.splitlines():
    # "key=value" pairs (Kotlin micro benches: checksum=..., nanos=...)
    pairs = [t.split("=", 1) for t in line.split() if "=" in t]
    if pairs:
        for k, v in pairs:
            if num.match(v):
                print(f"{prefix}\t{k}\t{v}")
        continue
    tok = line.split()
    # "<gc> <op> <value>" (ops) or "<gc> <bench> k1 v1 k2 v2 ..." (churn/phases/drop/cycles)
    if len(tok) == 3 and num.match(tok[2]):
        print(f"{prefix}\t{tok[1]}\t{tok[2]}")
        continue
    start = 2 if len(tok) > 2 and not num.match(tok[1]) else 1
    scen = tok[1] if start == 2 else ""
    for k, v in zip(tok[start::2], tok[start + 1::2]):
        if num.match(v):
            name = f"{scen}.{k}" if scen and scen != bench else k
            print(f"{prefix}\t{name}\t{v}")
