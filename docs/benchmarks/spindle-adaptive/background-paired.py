"""Pair the focused, correctness-checking forced-major stress fixture."""
import argparse
import json
import os
import pathlib
import random
import re
import subprocess
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--base", type=pathlib.Path, required=True)
parser.add_argument("--hybrid", type=pathlib.Path)
parser.add_argument("--bulk", type=pathlib.Path, required=True)
parser.add_argument("--adaptive", type=pathlib.Path)
parser.add_argument("--out", type=pathlib.Path, required=True)
parser.add_argument("--cpus", default="2-6")
parser.add_argument("--rounds", type=int, default=7)
parser.add_argument("--seed", type=int, default=20261230)
args = parser.parse_args()
if args.out.exists() or args.rounds < 1:
    parser.error("output exists or rounds invalid")
bins = {k: v for k, v in (("base", args.base), ("hybrid", args.hybrid),
                        ("bulk", args.bulk), ("adaptive", args.adaptive)) if v}
rng = random.Random(args.seed)
samples = []
for r in range(args.rounds):
    names = list(bins)
    rng.shuffle(names)
    checks = {}
    for v in names:
        cmd = ["taskset", "-c", args.cpus, str(bins[v])]
        start = time.monotonic_ns()
        proc = subprocess.run(
            cmd, env={**os.environ, "ZGC_THREADS": "4", "ZGC_DEBUG": "1", "ZGC_STATS": "1"},
            capture_output=True, text=True, check=True, timeout=120,
        )
        wall = time.monotonic_ns() - start
        values = {k: int(val) for k, val in re.findall(
            r"([a-zA-Z0-9_]+)=([0-9]+)", proc.stdout + "\n" + proc.stderr
        )}
        assert values["ids"] == values["freed"] and values["bad"] == 0 and values["fails"] == 0
        if v in ("hybrid", "bulk"):
            assert values["background_batches"] > 0 and values["background_workers"] > 1
        if v == "adaptive":
            assert values["policy_serial_detections"] > 0
        checks[v] = (values["ids"], values["freed"], values["reclaimed"])
        samples.append({**values, "variant": v, "round": r, "wall_ns": wall,
                        "stdout": proc.stdout, "stderr": proc.stderr})
        args.out.write_text(json.dumps(samples, indent=2) + "\n")
        print(r, v, values["background_total_ns"], values.get("background_batches"), flush=True)
    assert len(set(checks.values())) == 1, checks
