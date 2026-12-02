#!/usr/bin/env python3
"""Summary tables (stdlib only) and SVG + PNG charts from bench/workloads/run.py raw.jsonl.

  report.py RAW_JSONL OUT_DIR

Writes summary.csv, summary.json, tables.md and then the charts, by calling
docs/benchmarks/charts/zgc_charts.py (pyrlyn-charts library, SVG + PNG; install it with
`python3 -m pip install -r docs/benchmarks/charts/requirements.txt`). Per group (vs-boehm: main
collectors and Boehm; collectors: every zgc configuration, no Boehm), three charts:
  <group>-throughput-latency  kernel time per case (lower is better) + ns per operation (ops.c)
  <group>-memory              peak RSS (wait4) and average RSS (sampled) per case
  <group>-pauses              max and p99 GC pause per case (collector's own KX_GC_STATS)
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

    sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "docs", "benchmarks", "charts"))
    import zgc_charts  # charts are drawn from the summary.json written above
    zgc_charts.main([out])
    print("\n".join(md))


if __name__ == "__main__":
    main()
