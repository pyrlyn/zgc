#!/usr/bin/env python3
"""Regenerate the zgc benchmark charts (Python standard library only).

    python3 docs/benchmarks/charts/zgc_charts.py [DIR] [--no-png]

DIR defaults to docs/benchmarks/zgc. Reads DIR/summary.json (written by bench/workloads/report.py:
per-workload medians and the ops.c rows) and writes, per group, three charts as SVG and PNG:

    vs-boehm-{throughput-latency,memory,pauses}      the main zgc collectors against Boehm GC (gray)
    collectors-{throughput-latency,memory,pauses}    every zgc collector and build mode

The look is defined by pyrlyn_style.py in this directory (shared by all Pyrlyn benchmark
repositories). PNG export needs Chrome/Chromium, rsvg-convert, resvg or cairosvg; without one only the
SVG is written.
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from pyrlyn_style import BASE, KEY, OURS, Bar, Chart, Group, Header, Panel, save_png, time_unit  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
CASES = ["alloc_throughput", "short_lived", "cyclic_garbage", "live_heap_churn", "big_live_churn",
         "huge_live_churn", "wide_graph_churn"]
VS_BOEHM = ["zig-epoch", "c-perceus", "c-incremental", "c-rc", "zig-compact", "c-epoch", "c-boehm"]
ALGOS = ["rc", "perceus", "incremental", "epoch", "compact"]
FAMILIES = [("C reference", "c-{}"), ("Zig port", "zig-{}"), ("Zig port · -Dpool", "zig-{}-pool"),
            ("Zig port · -Dplain-malloc", "zig-{}-plain-malloc")]
SUBTITLE = "Lima VM zjit-bench (Ubuntu 26.04 aarch64, vz, 2 vCPU, 4 GiB) · medians of timed runs · lower is better"
PAUSE_NOTE = ("epoch: pause = mutator time at epoch boundaries (frees + back-pressure); "
              "detection runs on its own thread.")


def role(cfg):
    return BASE if cfg.endswith("boehm") else OURS


def layout(group, configs):
    """vs-boehm: one row per config, full name. collectors: grouped by family, short names."""
    if group == "vs-boehm":
        return [(None, [(c, c) for c in VS_BOEHM if c in configs])]
    out = []
    for head, pat in FAMILIES:
        rows = [(a, pat.format(a)) for a in ALGOS if pat.format(a) in configs]
        if rows:
            out.append((head, rows))
    return out


def panel(title, note, unit, group, configs, getter, bar_h, paired=False, scale=1.0):
    """getter(cfg) -> [value] or [larger, smaller] (paired) or None."""
    items = []
    for head, rows in layout(group, configs):
        if head:
            items.append(Header(head))
        for label, cfg in rows:
            vals = getter(cfg)
            if vals is None:
                continue
            sc = lambda v: None if v is None else v * scale
            bars = [Bar(sc(vals[0]), role(cfg), paired=True, inner=sc(vals[1])) if paired
                    else Bar(sc(vals[0]), role(cfg))]
            items.append(Group(label, bars, bold=role(cfg) == BASE))
    return Panel(title, note, items, unit=unit, bar_h=bar_h, bar_gap=2, group_gap=7 if group == "vs-boehm" else 5)


def build(data, group, kind):
    rows, ops = data["workloads"], data["ops"]
    by = {(r["case"], r["config"]): r for r in rows}
    opby = {r["config"]: r for r in ops}
    cases = [c for c in CASES if any(r["case"] == c for r in rows)]
    configs = set(r["config"] for r in rows) | set(opby)
    if group == "vs-boehm":
        what = "zgc vs Boehm GC"
        legend = [("zgc collectors", OURS), ("Boehm GC (c-boehm)", BASE)]
    else:
        what = "zgc collectors and build modes"
        legend = [("zgc", OURS)]
    dense = group != "vs-boehm"
    bh = 11 if dense else 14

    def cells(case, *keys):
        return lambda c: [by[(case, c)][k] for k in keys] if (case, c) in by else None

    foot = None
    if kind == "throughput-latency":
        title = f"{what} · throughput and allocation latency"
        panels = [panel(c, "time to run the workload, lower is better", "milliseconds", group, configs,
                        cells(c, "time_ms"), bh) for c in cases]
        panels.append(panel("ops.c alloc_drop", "allocation latency (allocate and drop one object)",
                            "nanoseconds per operation", group, configs,
                            lambda c: [opby[c]["ns_alloc_drop"]] if c in opby else None, bh))
        panels.append(panel("ops.c lru_move", "mutator cost of one list move",
                            "nanoseconds per operation", group, configs,
                            lambda c: [opby[c]["ns_lru_move"]] if c in opby else None, bh))
    elif kind == "memory":
        title = f"{what} · memory"
        legend += [None, ("peak RSS", KEY, "outline"), ("average RSS (sampled)", KEY, "solid")]
        panels = [panel(c, "peak / average resident set size, lower is better", "MiB", group, configs,
                        cells(c, "peak_rss_mib", "avg_rss_mib"), bh, paired=True) for c in cases]
    else:
        title = f"{what} · GC pauses"
        legend += [None, ("max pause", KEY, "outline"), ("p99 pause", KEY, "solid")]
        panels = []
        for c in cases:
            vals = [by[(c, cfg)][k] for cfg in configs if (c, cfg) in by for k in ("pause_max_ms", "pause_p99_ms")]
            unit, k = time_unit(vals)
            panels.append(panel(c, "max / p99 pause, lower is better",
                                "milliseconds" if unit == "ms" else "microseconds", group, configs,
                                cells(c, "pause_max_ms", "pause_p99_ms"), bh, paired=True, scale=k))
        foot = [PAUSE_NOTE, "n/a: zig-compact keeps no pause statistics."]
    chart = Chart(title, SUBTITLE, legend=legend, footnote=foot, aria=title)
    for p in panels:
        chart.add(p)
    return chart


def main(argv):
    args = [a for a in argv if not a.startswith("--")]
    out = args[0] if args else os.path.join(os.path.dirname(HERE), "zgc")
    data = json.load(open(os.path.join(out, "summary.json")))
    for group in ("vs-boehm", "collectors"):
        for kind in ("throughput-latency", "memory", "pauses"):
            svg = os.path.join(out, f"{group}-{kind}.svg")
            build(data, group, kind).save(svg)
            if "--no-png" not in argv:
                save_png(svg, os.path.join(out, f"{group}-{kind}.png"))
            print("wrote", os.path.relpath(svg))


if __name__ == "__main__":
    main(sys.argv[1:])
