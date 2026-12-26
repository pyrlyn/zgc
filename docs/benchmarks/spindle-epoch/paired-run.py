"""Run a recorded ZGC experiment from a fresh directory of trusted binaries.

The input layout uses fixed executable names; choose affinity externally
(e.g. taskset -c 2-6). No arbitrary executable, shell, or output path arguments.
"""
from __future__ import annotations

import argparse
import json
import os
import random
import subprocess
import tempfile
import time

CASES = ("alloc_throughput", "short_lived", "cyclic_garbage", "live_heap_churn",
         "big_live_churn", "huge_live_churn", "wide_graph_churn")
LARGE = CASES[3:]
BINARIES = ("./workloads-repo", "./workloads-candidate", "./workloads-v2",
            "./workloads-hybrid", "./workloads-bulk", "./workloads-adaptive")


def fields(text: str) -> dict[str, int | float]:
    result = {}
    for token in text.split():
        key, sep, value = token.partition("=")
        if sep and key and value:
            try:
                result[key] = int(value)
            except ValueError:
                try:
                    result[key] = float(value)
                except ValueError:
                    continue
    return result


def run(binary: str, case: str, threads: int) -> dict:
    if binary not in BINARIES or case not in CASES or threads not in (1, 4):
        raise ValueError("expected a fixed benchmark entry")
    env = {**os.environ, "ZGC_THREADS": str(threads), "ZGC_STATS": "1", "ZGC_DEBUG": "1"}
    cmd = [binary, case]
    start = time.monotonic_ns()
    with tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
        proc = subprocess.Popen(cmd, stdout=stdout, stderr=stderr, env=env)
        while True:
            pid, status, usage = os.wait4(proc.pid, os.WNOHANG)
            if pid:
                break
            if time.monotonic_ns() - start > 180_000_000_000:
                proc.kill()
                os.wait4(proc.pid, 0)
                proc.returncode = -9
                raise TimeoutError(f"{binary}: {case}")
            time.sleep(.001)
        proc.returncode = os.waitstatus_to_exitcode(status)
        wall = time.monotonic_ns() - start
        stdout.seek(0)
        stderr.seek(0)
        out, err = stdout.read().decode(), stderr.read().decode()
    if proc.returncode:
        raise RuntimeError(f"{binary}: {case}: {err}")
    data = fields(out + "\n" + err)
    required = {"checksum", "nanos", "vmhwm_kib", "pause_max", "pause_p99"}
    if not required <= data.keys():
        raise RuntimeError("missing benchmark values")
    return {**data, "wall_ns": wall, "process_rss_kib": usage.ru_maxrss,
            "user_cpu": usage.ru_utime, "sys_cpu": usage.ru_stime,
            "stdout": out, "stderr": err}


def run_experiment(cases, variants, seed: int, rounds: int, output) -> None:
    rng = random.Random(seed)
    samples = []
    for case in cases:
        for round_index in range(rounds):
            order = list(variants)
            rng.shuffle(order)
            checks = {}
            for name, binary, threads in order:
                row = run(binary, case, threads)
                checks[name] = (row["checksum"], row.get("reclaimed"))
                samples.append({**row, "case": case, "variant": name, "round": round_index,
                                "threads": threads})
                output.seek(0)
                json.dump(samples, output, indent=2)
                output.truncate()
                output.flush()
                print(case, round_index, name, row["nanos"], row["wall_ns"], flush=True)
            if len(set(checks.values())) != 1:
                raise RuntimeError(f"checksum or reclaimed mismatch: {checks}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("v1", "v2", "four", "adaptive"))
    parser.add_argument("--rounds", type=int, default=3)
    args = parser.parse_args()
    if not 1 <= args.rounds <= 30:
        parser.error("rounds must be in 1..30")
    baseline = ("base", "./workloads-repo", 4)
    original = ("parallel", "./workloads-candidate", 4)
    if args.mode == "v1":
        with open("paired-v1.json", "x", encoding="utf-8") as output:
            run_experiment(CASES, [baseline, original, ("spindle_1", "./workloads-candidate", 1)],
                           20261225, args.rounds, output)
    elif args.mode == "v2":
        with open("paired-v2.json", "x", encoding="utf-8") as output:
            run_experiment(LARGE, [baseline, original, ("v2", "./workloads-v2", 4)],
                           20261226, args.rounds, output)
    elif args.mode == "four":
        with open("paired-four.json", "x", encoding="utf-8") as output:
            run_experiment(CASES, [baseline, original, ("hybrid", "./workloads-hybrid", 4),
                                  ("bulk", "./workloads-bulk", 4)], 20261228, args.rounds, output)
    else:
        with open("paired-adaptive.json", "x", encoding="utf-8") as output:
            run_experiment(CASES, [baseline, original, ("adaptive", "./workloads-adaptive", 4)],
                           20261230, args.rounds, output)


if __name__ == "__main__":
    main()
