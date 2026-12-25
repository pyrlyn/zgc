import argparse,json,random,re,subprocess,os,time,pathlib,tempfile
parser = argparse.ArgumentParser()
parser.add_argument("--bin-dir", type=pathlib.Path, required=True)
parser.add_argument("--out", type=pathlib.Path, required=True)
parser.add_argument("--cpus", default="2-6")
parser.add_argument("--rounds", type=int, default=3)
args = parser.parse_args()
if args.rounds < 1:
    parser.error("rounds must be positive")
if args.out.exists():
    parser.error("output already exists")
cases=["alloc_throughput","short_lived","cyclic_garbage","live_heap_churn","big_live_churn","huge_live_churn","wide_graph_churn"]
variants=[("baseline","repo",4),("spindle_1","candidate",1),("spindle_4","candidate",4)]
rng=random.Random(20261225); samples=[]; checks={}
out=args.out
for case in cases:
    for round in range(args.rounds):
        order=variants.copy();rng.shuffle(order)
        for name,bin,n in order:
            env={**os.environ,"ZGC_STATS":"1","ZGC_DEBUG":"1","ZGC_THREADS":str(n)}
            cmd=["taskset","-c",args.cpus,str(args.bin_dir/("workloads-"+bin)),case]
            start=time.monotonic_ns()
            with tempfile.TemporaryFile() as so,tempfile.TemporaryFile() as se:
                proc=subprocess.Popen(cmd,env=env,stdout=so,stderr=se)
                while True:
                    pid,status,usage=os.wait4(proc.pid,os.WNOHANG)
                    if pid: break
                    if (time.monotonic_ns()-start)>180_000_000_000:
                        proc.kill(); os.wait4(proc.pid,0); proc.returncode=-9
                        raise RuntimeError(f"{case} {name}: timeout")
                    time.sleep(.001)
                proc.returncode=os.waitstatus_to_exitcode(status)
                elapsed=time.monotonic_ns()-start
                so.seek(0);se.seek(0)
                p=subprocess.CompletedProcess(cmd,proc.returncode,so.read().decode(),se.read().decode())
            if p.returncode: raise RuntimeError(f"{case} {name}: {p.returncode} {p.stderr} {p.stdout}")
            x={k:float(v) if "." in v else int(v) for k,v in re.findall(r"(checksum|nanos|vmhwm_kib|collections|reclaimed|pause_total|pause_max|pause_p99|process_wall|process_rss_kib|user_cpu|sys_cpu)=(-?[0-9]+(?:\.[0-9]+)?)",p.stdout+"\n"+p.stderr)}
            x.update(process_rss_kib=usage.ru_maxrss,user_cpu=usage.ru_utime,sys_cpu=usage.ru_stime)
            m=re.search(r"spindle mark batches=(\d+) workers_seen=(\d+)",p.stdout)
            if m: x.update(batches=int(m.group(1)),workers_seen=int(m.group(2)))
            if not {"checksum","nanos","vmhwm_kib","pause_p99","pause_max"} <= x.keys(): raise RuntimeError((case,name,p.stdout,p.stderr))
            if case in checks and checks[case]!=x["checksum"]: raise RuntimeError((case,name,"checksum mismatch"))
            checks[case]=x["checksum"]
            samples.append({**x,"case":case,"variant":name,"threads":n,"round":round,"actual_elapsed_ns":elapsed,"stdout":p.stdout,"stderr":p.stderr})
            out.write_text(json.dumps({"host":os.uname().machine,"affinity":args.cpus,"rounds":args.rounds,"samples":samples},indent=2)+"\n")
            print(case,name,round, "ns",x["nanos"],"p99",x["pause_p99"],"rss",x["vmhwm_kib"],"batches",x.get("batches"),flush=True)
