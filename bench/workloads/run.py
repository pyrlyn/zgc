#!/usr/bin/env python3
"""Interleaved runner for bench/workloads (Linux only: /proc sampling, wait4).

  run.py --bin-dir DIR --out DIR [--runs 5] [--cases a,b] [--configs a,b] [--ops-rounds 5] [--ops-n N]

DIR holds workloads.<config> and ops.<config> binaries plus configs.json: {config: {"env": {...}}}.
Per (case, config): one warm-up, then --runs timed runs interleaved over configs (KX_GC_STATS=1: time from
the program's nanos=, peak RSS from the program's own VmHWM (wait4 ru_maxrss kept as wait4_maxrss: it includes
this runner's memory from before exec), gc-stats line), then one extra run sampled every
SAMPLE_S for the average RSS (kept out of the timed runs so the sampler does not steal a core).
Writes raw.jsonl (one line per run) and summary.json / summary.csv (medians).
"""
import argparse, json, os, re, statistics, subprocess, time

SAMPLE_S = 0.002
PAGE = os.sysconf("SC_PAGE_SIZE")
STATS_RE = re.compile(r"(\w+)=([0-9.]+)")


def run_once(cmd, env, sample=False):
    p = subprocess.Popen(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    samples = []
    if sample:
        path = f"/proc/{p.pid}/statm"
        while p.poll() is None:
            try:
                with open(path) as f:
                    samples.append(int(f.read().split()[1]) * PAGE)
            except (OSError, IndexError, ValueError):
                pass
            time.sleep(SAMPLE_S)
    out, err = p.communicate()
    # Popen already reaped the child: its rusage comes from RUSAGE_CHILDREN deltas instead.
    return p.returncode, out.decode(), err.decode(), samples


def peak_rss_run(cmd, env):
    """Run via fork/exec + wait4 to get this child's ru_maxrss (KiB on Linux)."""
    r_out, w_out = os.pipe(); r_err, w_err = os.pipe()
    pid = os.fork()
    if pid == 0:
        os.dup2(w_out, 1); os.dup2(w_err, 2)
        for fd in (r_out, r_err, w_out, w_err): os.close(fd)
        os.execve(cmd[0], cmd, env)
    os.close(w_out); os.close(w_err)
    out = b""; err = b""
    import selectors
    sel = selectors.DefaultSelector()
    sel.register(r_out, selectors.EVENT_READ); sel.register(r_err, selectors.EVENT_READ)
    open_fds = 2
    while open_fds:
        for key, _ in sel.select():
            chunk = os.read(key.fd, 65536)
            if not chunk:
                sel.unregister(key.fd); os.close(key.fd); open_fds -= 1
            elif key.fd == r_out: out += chunk
            else: err += chunk
    _, status, ru = os.wait4(pid, 0)
    return os.waitstatus_to_exitcode(status), out.decode(), err.decode(), ru.ru_maxrss * 1024


def parse(out, err):
    rec = {}
    m = re.search(r"checksum=(-?\d+) nanos=(\d+)", out)
    if m: rec["checksum"] = int(m.group(1)); rec["time_ms"] = int(m.group(2)) / 1e6
    m = re.search(r"vmhwm_kib=(\d+)", out)
    if m: rec["vmhwm"] = int(m.group(1)) * 1024
    for line in err.splitlines():
        if line.startswith("gc-stats:"):
            for k, v in STATS_RE.findall(line):
                rec[k] = float(v)
    return rec


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin-dir", required=True); ap.add_argument("--out", required=True)
    ap.add_argument("--runs", type=int, default=5)
    ap.add_argument("--cases", default="alloc_throughput,short_lived,cyclic_garbage,live_heap_churn,big_live_churn,huge_live_churn")
    ap.add_argument("--configs", default="")
    ap.add_argument("--ops-rounds", type=int, default=5); ap.add_argument("--ops-n", type=int, default=4000000)
    ap.add_argument("--skip", default="", help="config:case pairs to skip, comma separated")
    a = ap.parse_args()
    cfgs = json.load(open(os.path.join(a.bin_dir, "configs.json")))
    names = a.configs.split(",") if a.configs else list(cfgs)
    cases = a.cases.split(",")
    skip = set(filter(None, a.skip.split(",")))
    os.makedirs(a.out, exist_ok=True)
    raw = open(os.path.join(a.out, "raw.jsonl"), "a")

    def env_of(c, stats=True):
        e = dict(os.environ); e.update(cfgs[c].get("env", {}))
        if stats: e["KX_GC_STATS"] = "1"
        return e

    def log(rec):
        rec["unix_time"] = time.time(); rec["loadavg"] = open("/proc/loadavg").read().split()[0]
        raw.write(json.dumps(rec) + "\n"); raw.flush()

    # workloads: warm-up (round 0) + timed rounds, configs interleaved within each case
    for case in cases:
        for rnd in range(a.runs + 1):
            for c in names:
                if f"{c}:{case}" in skip: continue
                code, out, err, peak = peak_rss_run([os.path.join(a.bin_dir, f"workloads.{c}"), case], env_of(c))
                rec = {"kind": "workload", "case": case, "config": c, "round": rnd, "warmup": rnd == 0,
                       "exit": code, "wait4_maxrss": peak, **parse(out, err)}
                rec["peak_rss"] = rec.get("vmhwm", peak)
                if code != 0: rec["stderr"] = err[-2000:]
                log(rec)
                print(case, c, rnd, rec.get("time_ms"), round(rec["peak_rss"] / 2**20, 1), rec.get("pause_max"), "exit", code, flush=True)
        for c in names:
            if f"{c}:{case}" in skip: continue
            code, out, err, samples = run_once([os.path.join(a.bin_dir, f"workloads.{c}"), case], env_of(c, False), sample=True)
            rec = {"kind": "rss_sample", "case": case, "config": c, "exit": code, **parse(out, err),
                   "avg_rss": statistics.mean(samples) if samples else None,
                   "max_sampled_rss": max(samples) if samples else None, "samples": len(samples)}
            log(rec)
            print(case, c, "avg-rss", round((rec["avg_rss"] or 0) / 2**20, 1), "samples", len(samples), flush=True)

    # ops: per-operation mutator cost, configs interleaved per round
    for rnd in range(a.ops_rounds):
        for c in names:
            exe = os.path.join(a.bin_dir, f"ops.{c}")
            if not os.path.exists(exe) or f"{c}:ops" in skip: continue
            code, out, err, peak = peak_rss_run([exe, str(a.ops_n)], env_of(c))
            rec = {"kind": "ops", "config": c, "round": rnd, "exit": code, "wait4_maxrss": peak}
            for line in out.splitlines():
                f = line.split()
                if len(f) == 3:
                    rec["pause_ms_total" if f[1] == "pause_ms" else f"ns_{f[1]}"] = float(f[2])
            rec.update({k: v for k, v in parse(out, err).items() if k.startswith("pause") or k == "collections"})
            log(rec)
            print("ops", c, rnd, {k: v for k, v in rec.items() if k.startswith("ns_")}, flush=True)


if __name__ == "__main__":
    main()
