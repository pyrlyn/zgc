#!/usr/bin/env python3
"""Regenerate the zgc benchmark charts with the pyrlyn-charts library.

    python3 docs/benchmarks/charts/zgc_charts.py [DIR] [--no-png]

DIR defaults to docs/benchmarks/zgc. Reads DIR/summary.json (written by bench/workloads/report.py:
per-workload medians and the ops.c rows) and writes, per group, three charts as SVG and PNG:

    vs-boehm-{throughput-latency,memory,pauses}      the main zgc collectors against Boehm GC (gray)
    collectors-{throughput-latency,memory,pauses}    every zgc collector and build mode

The look comes from the shared pyrlyn-charts library (https://github.com/pyrlyn/benchcharts, Python
standard library only); install it with `python3 -m pip install -r docs/benchmarks/charts/requirements.txt`.
PNG export needs Chrome/Chromium, rsvg-convert, resvg or cairosvg; without one only the SVG is written.
"""
import json
import os
import sys

try:
    from pyrlyn_charts import BASE, KEY, OURS, Bar, Chart, Group, MatrixPanel, Panel, save_png, time_unit
except ImportError:  # pragma: no cover
    sys.exit("pyrlyn-charts is not installed: python3 -m pip install -r docs/benchmarks/charts/requirements.txt")

HERE = os.path.dirname(os.path.abspath(__file__))
CASES = ["alloc_throughput", "short_lived", "cyclic_garbage", "live_heap_churn", "big_live_churn",
         "huge_live_churn", "wide_graph_churn"]
VS_BOEHM = ["zig-epoch", "c-perceus", "c-incremental", "c-rc", "zig-compact", "c-epoch", "c-boehm"]
ALGOS = ["rc", "perceus", "incremental", "epoch", "compact"]
FAMILIES = [("C reference", "c-{}"), ("Zig port", "zig-{}"), ("-Dpool", "zig-{}-pool"),
            ("-Dplain-malloc", "zig-{}-plain-malloc")]
SUBTITLE = "Lima VM zjit-bench (Ubuntu 26.04, aarch64, 2 vCPU, 4 GiB). Medians of timed runs; lower is better."
PAUSE_NOTE = ("epoch: pause = mutator time at epoch boundaries (frees + back-pressure); "
              "detection runs on its own thread.")


def role(cfg):
    return BASE if cfg.endswith("boehm") else OURS


def cfg_name(family, algo):
    return FAMILIES[family][1].format(algo)


def bar_panel(title, note, unit, configs, getter, paired=False, scale=1.0):
    """vs-boehm: one row per config (full name), Boehm in gray; getter(cfg) -> [value] / [larger, smaller] / None."""
    items = []
    for cfg in VS_BOEHM:
        vals = getter(cfg) if cfg in configs else None
        if vals is None:
            continue
        sc = lambda v: None if v is None else v * scale
        bar = (Bar(sc(vals[0]), role(cfg), paired=True, inner=sc(vals[1])) if paired
               else Bar(sc(vals[0]), role(cfg)))
        items.append(Group(cfg, [bar], bold=role(cfg) == BASE))
    return Panel(title, note, items, unit=unit, bar_h=14, title_mono=True)


def matrix_panel(title, note, unit, configs, getter, paired=False, scale=1.0):
    """collectors: algorithm rows x build-mode columns, a data bar in every cell."""
    sc = lambda v: None if v is None else v * scale
    cells = []
    for algo in ALGOS:
        row = []
        for fam in range(len(FAMILIES)):
            cfg = cfg_name(fam, algo)
            vals = getter(cfg) if cfg in configs else None
            row.append(None if vals is None else (tuple(sc(v) for v in vals) if paired else (sc(vals[0]),)))
        cells.append(row)
    # drop algorithms that no configuration has (e.g. c-epoch is not run)
    keep = [i for i, r in enumerate(cells) if any(c is not None for c in r)]
    return MatrixPanel(title, note, [ALGOS[i] for i in keep], [f[0] for f in FAMILIES],
                       [cells[i] for i in keep], unit=unit)


def build(data, group, kind):
    rows, ops = data["workloads"], data["ops"]
    by = {(r["case"], r["config"]): r for r in rows}
    opby = {r["config"]: r for r in ops}
    cases = [c for c in CASES if any(r["case"] == c for r in rows)]
    configs = set(r["config"] for r in rows) | set(opby)
    vsb = group == "vs-boehm"
    mk = bar_panel if vsb else (lambda t, n, u, cf, g, **kw: matrix_panel(t, n, u, cf, g, **kw))
    if vsb:
        what = "zgc vs Boehm GC"
        legend = [("zgc collectors", OURS), ("Boehm GC (c-boehm)", BASE)]
        foot = ["Badge: ratio to Boehm GC (c-boehm); for paired bars, to its peak / max value."]
    else:
        what = "zgc collectors and build modes"
        legend = [("zgc", OURS)]
        foot = ["Accent value: lowest in the panel. Every bar uses the panel's own scale; the full bar is its maximum."]

    def cells(case, *keys):
        return lambda c: [by[(case, c)][k] for k in keys] if (case, c) in by else None

    if kind == "throughput-latency":
        title = f"{what}: throughput and allocation latency"
        panels = [mk(c, "Time to run \u00b7 lower is better", "milliseconds", configs, cells(c, "time_ms"))
                  for c in cases]
        panels.append(mk("ops.c alloc_drop", "Allocate and drop one object \u00b7 lower is better", "nanoseconds",
                         configs, lambda c: [opby[c]["ns_alloc_drop"]] if c in opby else None))
        panels.append(mk("ops.c lru_move", "One list move \u00b7 lower is better", "nanoseconds", configs,
                         lambda c: [opby[c]["ns_lru_move"]] if c in opby else None))
    elif kind == "memory":
        title = f"{what}: memory"
        legend += [None, ("peak RSS", KEY, "outline"), ("average RSS (sampled)", KEY, "solid")]
        panels = [mk(c, "Peak / average RSS \u00b7 lower is better", "MiB", configs,
                     cells(c, "peak_rss_mib", "avg_rss_mib"), paired=True) for c in cases]
    else:
        title = f"{what}: GC pauses"
        legend += [None, ("max pause", KEY, "outline"), ("p99 pause", KEY, "solid")]
        panels = []
        for c in cases:
            vals = [by[(c, cfg)][k] for cfg in configs if (c, cfg) in by for k in ("pause_max_ms", "pause_p99_ms")]
            unit, k = time_unit(vals)
            panels.append(mk(c, "Max / p99 pause \u00b7 lower is better",
                             "milliseconds" if unit == "ms" else "microseconds", configs,
                             cells(c, "pause_max_ms", "pause_p99_ms"), paired=True, scale=k))
        foot = foot + [PAUSE_NOTE, "n/a: zig-compact keeps no pause statistics."]
    chart = Chart(title, SUBTITLE, legend=legend, footnote=foot, aria=title, kicker="zgc \u00b7 benchmarks")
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
