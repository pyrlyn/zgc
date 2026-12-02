#!/usr/bin/env python3
"""Summary tables and SVG bar charts (stdlib only) from bench/workloads/run.py raw.jsonl.

  report.py RAW_JSONL OUT_DIR

Writes summary.csv, summary.json, tables.md and, per group (vs-boehm: main collectors and Boehm;
collectors: every zgc configuration, no Boehm), three charts:
  <group>-throughput-latency.svg  kernel time per case (lower is better) + ns per operation (ops.c)
  <group>-memory.svg              peak RSS (wait4) and average RSS (sampled) per case
  <group>-pauses.svg              max and p99 GC pause per case (collector's own KX_GC_STATS)
"""
import csv, json, os, statistics, sys
from collections import defaultdict

MIB = 2 ** 20
CASE_ALLOCS = {  # objects allocated per case (for allocations/s)
    "alloc_throughput": 20_000_000, "short_lived": 20_000 * 511, "cyclic_garbage": 4_000_000,
    "live_heap_churn": 4_200_000, "big_live_churn": 6_000_000, "huge_live_churn": 14_000_000,
    "wide_graph_churn": 14_000_000,
}
VS_BOEHM = ["zig-epoch", "c-perceus", "c-incremental", "c-rc", "zig-compact", "c-epoch", "c-boehm"]  # c-epoch only if it ran
COLORS = ["#2563eb", "#f59e0b", "#10b981", "#ef4444", "#8b5cf6", "#64748b", "#0ea5e9", "#d946ef",
          "#84cc16", "#f97316", "#14b8a6", "#a3a3a3", "#e11d48", "#4f46e5", "#ca8a04", "#059669",
          "#7c3aed", "#db2777", "#0891b2", "#65a30d", "#9333ea"]


def med(xs):
    xs = [x for x in xs if x is not None]
    return statistics.median(xs) if xs else None


def summarize(raw):
    w = defaultdict(list); s = {}; ops = defaultdict(list); bad = []
    for r in raw:
        if r.get("exit", 0) != 0:
            bad.append(r); continue
        if r["kind"] == "workload" and not r["warmup"]: w[(r["case"], r["config"])].append(r)
        elif r["kind"] == "rss_sample": s[(r["case"], r["config"])] = r
        elif r["kind"] == "ops": ops[r["config"]].append(r)
    rows = []
    for (case, cfg), rs in w.items():
        t = med([r.get("time_ms") for r in rs])
        nostats = cfg.startswith("zig-compact")   # compact keeps no statistics (docs): pauses unknown, not 0
        rows.append({
            "case": case, "config": cfg, "runs": len(rs), "time_ms": t,
            "time_min_ms": min(r["time_ms"] for r in rs), "time_max_ms": max(r["time_ms"] for r in rs),
            "mallocs_per_s": CASE_ALLOCS[case] / (t / 1e3) if t else None,
            "ns_per_alloc": t * 1e6 / CASE_ALLOCS[case] if t else None,
            "peak_rss_mib": med([r["peak_rss"] for r in rs]) / MIB,
            "avg_rss_mib": (s[(case, cfg)]["avg_rss"] / MIB) if (case, cfg) in s and s[(case, cfg)]["avg_rss"] else None,
            "rss_samples": s.get((case, cfg), {}).get("samples"),
            "pause_max_ms": None if nostats else med([r.get("pause_max") for r in rs]), "pause_p99_ms": None if nostats else med([r.get("pause_p99") for r in rs]),
            "pause_p50_ms": None if nostats else med([r.get("pause_p50") for r in rs]), "pause_total_ms": None if nostats else med([r.get("pause_total") for r in rs]),
            "collections": None if nostats else med([r.get("collections") for r in rs]),
            "checksum": rs[0].get("checksum"), "load_max": max(float(r["loadavg"]) for r in rs),
        })
    oprows = []
    for cfg, rs in ops.items():
        d = {"config": cfg, "rounds": len(rs)}
        for k in ("ns_rc_pair", "ns_field_store", "ns_alloc_drop", "ns_lru_move", "pause_ms_total", "pause_max", "pause_p99"):
            d[k] = med([r.get(k) for r in rs])
        oprows.append(d)
    return rows, oprows, bad


def fmt(v, nd=2):
    if v is None: return "—"
    if abs(v) >= 1000: return f"{v:,.0f}"
    if abs(v) >= 100: return f"{v:.1f}"
    return f"{v:.{nd}f}"


def svg_panels(title, subtitle, panels, configs, series, path, unit_note=""):
    """panels: [(panel title, {config: [v per series]}, unit)]; horizontal grouped bars."""
    bar_h, gap, label_w, plot_w, pad = 9, 5, 150, 330, 16
    ns = len(series)
    group_h = ns * bar_h + gap
    cols = 2
    panel_h = 26 + len(configs) * group_h + 10
    panel_w = label_w + plot_w + 70
    rows = (len(panels) + cols - 1) // cols
    W = pad * 2 + cols * panel_w + (cols - 1) * 20
    legend_h = 22
    H = 64 + legend_h + rows * (panel_h + 14) + pad
    o = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" font-family="Helvetica, Arial, sans-serif">',
         f'<rect width="{W}" height="{H}" fill="#ffffff"/>',
         f'<text x="{pad}" y="26" font-size="17" font-weight="bold" fill="#111">{esc(title)}</text>',
         f'<text x="{pad}" y="46" font-size="11.5" fill="#555">{esc(subtitle)}</text>']
    lx = pad
    for i, (sname, scol) in enumerate(series):
        o.append(f'<rect x="{lx}" y="58" width="12" height="10" fill="{scol}"/><text x="{lx + 16}" y="67" font-size="11" fill="#333">{esc(sname)}</text>')
        lx += 22 + 7 * len(sname)
    if unit_note:
        o.append(f'<text x="{lx + 10}" y="67" font-size="11" fill="#777">{esc(unit_note)}</text>')
    for pi, (ptitle, vals, unit) in enumerate(panels):
        px = pad + (pi % cols) * (panel_w + 20); py = 64 + legend_h + (pi // cols) * (panel_h + 14)
        o.append(f'<rect x="{px}" y="{py}" width="{panel_w}" height="{panel_h}" fill="#f8fafc" stroke="#e2e8f0"/>')
        o.append(f'<text x="{px + 8}" y="{py + 17}" font-size="12.5" font-weight="bold" fill="#111">{esc(ptitle)}</text>'
                 f'<text x="{px + panel_w - 8}" y="{py + 17}" font-size="11" fill="#777" text-anchor="end">{esc(unit)}</text>')
        vmax = max([v for c in configs for v in vals.get(c, []) if v is not None] or [1]) or 1
        for ci, c in enumerate(configs):
            gy = py + 26 + ci * group_h
            bold = ' font-weight="bold"' if c.endswith("boehm") else ""
            o.append(f'<text x="{px + label_w - 6}" y="{gy + ns * bar_h / 2 + 4}" font-size="11" text-anchor="end" fill="#222"{bold}>{esc(c)}</text>')
            for si, (sname, scol) in enumerate(series):
                v = (vals.get(c) or [None] * ns)[si]
                y = gy + si * bar_h
                if v is None:
                    o.append(f'<text x="{px + label_w + 2}" y="{y + bar_h - 1}" font-size="9" fill="#999">n/a</text>'); continue
                wbar = max(plot_w * v / vmax, 0.8)
                o.append(f'<rect x="{px + label_w}" y="{y}" width="{wbar:.1f}" height="{bar_h - 1}" fill="{scol}"/>'
                         f'<text x="{px + label_w + wbar + 3:.1f}" y="{y + bar_h - 1}" font-size="9" fill="#333">{fmt(v)}</text>')
    o.append("</svg>")
    open(path, "w").write("\n".join(o))


def esc(s):
    return str(s).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def main():
    raw = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
    out = sys.argv[2]; os.makedirs(out, exist_ok=True)
    rows, oprows, bad = summarize(raw)
    cases = [c for c in CASE_ALLOCS if any(r["case"] == c for r in rows)]
    allcfg = list(dict.fromkeys(r["config"] for r in raw if r.get("config")))
    by = {(r["case"], r["config"]): r for r in rows}
    opby = {r["config"]: r for r in oprows}
    json.dump({"workloads": rows, "ops": oprows, "failed_runs": bad}, open(os.path.join(out, "summary.json"), "w"), indent=1)
    with open(os.path.join(out, "summary.csv"), "w", newline="") as f:
        wr = csv.DictWriter(f, fieldnames=list(rows[0].keys())); wr.writeheader(); wr.writerows(rows)
    with open(os.path.join(out, "ops.csv"), "w", newline="") as f:
        wr = csv.DictWriter(f, fieldnames=list(oprows[0].keys())); wr.writeheader(); wr.writerows(oprows)

    md = []
    for case in cases:
        b = by.get((case, "c-boehm"))
        md.append(f"\n### {case}\n\n| config | time ms | Malloc/s | peak RSS MiB | avg RSS MiB | max pause ms | p99 pause ms | time vs Boehm | peak RSS vs Boehm |\n|---|---:|---:|---:|---:|---:|---:|---:|---:|")
        for c in allcfg:
            r = by.get((case, c))
            if not r: md.append(f"| {c} | failed/skipped | | | | | | | |"); continue
            rt = f"{r['time_ms'] / b['time_ms']:.2f}x" if b else "—"
            rr = f"{r['peak_rss_mib'] / b['peak_rss_mib']:.2f}x" if b else "—"
            md.append(f"| {c} | {fmt(r['time_ms'], 1)} | {fmt(r['mallocs_per_s'] / 1e6, 1)}M | {fmt(r['peak_rss_mib'], 1)} | {fmt(r['avg_rss_mib'], 1)} | {fmt(r['pause_max_ms'], 3)} | {fmt(r['pause_p99_ms'], 3)} | {rt} | {rr} |")
    md.append("\n### ops.c (ns per operation, median)\n\n| config | rc_pair | field_store | alloc_drop | lru_move | GC pause total ms |\n|---|---:|---:|---:|---:|---:|")
    for c in allcfg:
        r = opby.get(c)
        if r: md.append(f"| {c} | {fmt(r['ns_rc_pair'])} | {fmt(r['ns_field_store'])} | {fmt(r['ns_alloc_drop'])} | {fmt(r['ns_lru_move'])} | {fmt(r['pause_ms_total'], 1)} |")
    if bad:
        md.append("\n### Failed runs\n")
        for r in bad: md.append(f"- {r.get('kind')} {r.get('case', '')} {r.get('config')}: exit {r.get('exit')}")
    open(os.path.join(out, "tables.md"), "w").write("\n".join(md) + "\n")

    sub = "Lima VM zjit-bench (Ubuntu 26.04 aarch64, vz, 2 vCPU, 4 GiB); medians of timed runs; lower is better"
    groups = {"vs-boehm": [c for c in VS_BOEHM if c in allcfg],
              "collectors": [c for c in allcfg if c != "c-boehm"]}
    for g, cfgs in groups.items():
        what = "zgc collectors vs Boehm GC" if g == "vs-boehm" else "zgc collectors and modes compared"
        panels = [(case, {c: [by[(case, c)]["time_ms"]] for c in cfgs if (case, c) in by}, "ms") for case in cases]
        panels.append(("ops.c alloc_drop (allocation latency)", {c: [opby[c]["ns_alloc_drop"]] for c in cfgs if c in opby}, "ns/op"))
        panels.append(("ops.c lru_move", {c: [opby[c]["ns_lru_move"]] for c in cfgs if c in opby}, "ns/op"))
        svg_panels(f"Throughput and allocation latency: {what}", sub, panels, cfgs, [("time / latency", "#2563eb")],
                   os.path.join(out, f"{g}-throughput-latency.svg"))
        panels = [(case, {c: [by[(case, c)]["peak_rss_mib"], by[(case, c)]["avg_rss_mib"]] for c in cfgs if (case, c) in by}, "MiB") for case in cases]
        svg_panels(f"Memory: {what}", sub, panels, cfgs, [("peak RSS", "#ef4444"), ("average RSS", "#f59e0b")],
                   os.path.join(out, f"{g}-memory.svg"))
        panels = [(case, {c: [by[(case, c)]["pause_max_ms"], by[(case, c)]["pause_p99_ms"]] for c in cfgs if (case, c) in by}, "ms") for case in cases]
        svg_panels(f"GC pauses: {what}", sub, panels, cfgs, [("max pause", "#8b5cf6"), ("p99 pause", "#10b981")],
                   os.path.join(out, f"{g}-pauses.svg"), "epoch: pause = mutator time at epoch boundaries (frees + back-pressure); detection runs on its own thread")
    print("\n".join(md))


if __name__ == "__main__":
    main()
