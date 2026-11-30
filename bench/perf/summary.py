#!/usr/bin/env python3
"""Medians of bench/perf/run.sh output, and before/after comparison.

  summary.py runs.tsv                 -> medians (markdown) on stdout
  summary.py --json runs.tsv          -> medians as JSON
  summary.py --compare before.tsv after.tsv [--markdown]
      per (suite, bench, gc, size): wall time and peak RSS before/after, ratio, and the
      geometric mean of the speedup / memory ratio over all cases.
"""
import csv
import json
import math
import os
import statistics
import sys
from collections import defaultdict

MIB = 1024 * 1024


def checked_path(path):
    """A .tsv result file under the current directory (the repository when run as documented).
    The path is looked up among the files found there, so nothing outside it is opened."""
    found = {}
    for d, _, names in os.walk(os.getcwd()):
        for name in names:
            if name.endswith(".tsv"):
                p = os.path.realpath(os.path.join(d, name))
                found[p] = p
    real = found.get(os.path.realpath(path))
    if real is None:
        sys.exit(f"not a .tsv result file under {os.getcwd()}: {path}")
    return real


def load(path):
    path = checked_path(path)
    wall = defaultdict(list)
    rss = defaultdict(list)
    metric = defaultdict(list)
    with open(path, encoding="utf-8") as f:
        for r in csv.DictReader(f, delimiter="\t"):
            key = (r["suite"], r["bench"], r["gc"], int(r["size"]))
            if r["metric"] == "-":
                wall[key].append(float(r["wall_s"]))
                rss[key].append(int(r["maxrss_bytes"]))
            else:
                metric[key + (r["metric"],)].append(float(r["value"]))
    med = {}
    for key in wall:
        med[key] = {
            "wall_s": statistics.median(wall[key]),
            "maxrss_mib": statistics.median(rss[key]) / MIB,
            "runs": len(wall[key]),
            "metrics": {},
        }
    for k, v in metric.items():
        med[k[:4]]["metrics"][k[4]] = statistics.median(v)
    return med


def key_str(k):
    return f"{k[0]} {k[1]} {k[2]} {k[3]}"


def geomean(xs):
    xs = [x for x in xs if x > 0]
    return math.exp(sum(math.log(x) for x in xs) / len(xs)) if xs else float("nan")


def main(argv):
    if argv[:1] == ["--compare"]:
        before, after = load(argv[1]), load(argv[2])
        keys = sorted(set(before) & set(after))
        print("| suite | bench | gc | size | wall before s | wall after s | speedup | RSS before MiB | RSS after MiB | RSS after/before |")
        print("|---|---|---|---:|---:|---:|---:|---:|---:|---:|")
        sp, mr = [], []
        for k in keys:
            b, a = before[k], after[k]
            s = b["wall_s"] / a["wall_s"] if a["wall_s"] else float("nan")
            m = a["maxrss_mib"] / b["maxrss_mib"]
            sp.append(s)
            mr.append(m)
            print(f"| {k[0]} | {k[1]} | {k[2]} | {k[3]} | {b['wall_s']:.3f} | {a['wall_s']:.3f} | {s:.2f}x | {b['maxrss_mib']:.2f} | {a['maxrss_mib']:.2f} | {m:.2f} |")
        print(f"\nGeometric mean over {len(keys)} cases: speedup {geomean(sp):.2f}x, peak RSS ratio {geomean(mr):.2f}")
        return
    if argv[:1] == ["--json"]:
        med = load(argv[1])
        print(json.dumps({key_str(k): v for k, v in sorted(med.items())}, indent=1))
        return
    med = load(argv[0])
    print("| suite | bench | gc | size | wall s | peak RSS MiB | runs |")
    print("|---|---|---|---:|---:|---:|---:|")
    for k, v in sorted(med.items()):
        print(f"| {k[0]} | {k[1]} | {k[2]} | {k[3]} | {v['wall_s']:.3f} | {v['maxrss_mib']:.2f} | {v['runs']} |")


if __name__ == "__main__":
    main(sys.argv[1:])
