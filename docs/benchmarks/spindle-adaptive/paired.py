import argparse,json,os,pathlib,random,re,subprocess,time
parser=argparse.ArgumentParser()
parser.add_argument("--base", required=True, type=pathlib.Path)
parser.add_argument("--parallel", required=True, type=pathlib.Path)
parser.add_argument("--candidate", required=True, type=pathlib.Path)
parser.add_argument("--bulk", type=pathlib.Path)
parser.add_argument("--out", required=True, type=pathlib.Path)
parser.add_argument("--cpus", default="2-6")
parser.add_argument("--rounds", type=int, default=3)
parser.add_argument("--seed", type=int, default=20261230)
args=parser.parse_args()
if args.out.exists() or args.rounds < 1:
    parser.error("output exists or invalid rounds")
rng=random.Random(args.seed)
results=[]
bins={"base":args.base,"parallel":args.parallel,"adaptive":args.candidate}
if args.bulk: bins["bulk"]=args.bulk
for case in ("alloc_throughput","short_lived","cyclic_garbage","live_heap_churn","big_live_churn","huge_live_churn","wide_graph_churn"):
 for r in range(args.rounds):
  names=list(bins)
  rng.shuffle(names)
  checks={}
  for v in names:
   cmd=["taskset","-c",args.cpus,str(bins[v]),case]
   env={**os.environ,"ZGC_THREADS":"4","ZGC_STATS":"1","ZGC_DEBUG":"1"}
   start=time.monotonic_ns()
   p=subprocess.run(cmd,env=env,capture_output=True,text=True,timeout=180,check=True)
   wall=time.monotonic_ns()-start
   kv={k:float(val) if "." in val else int(val) for k,val in re.findall(r"([A-Za-z0-9_]+)=(-?[0-9]+(?:\.[0-9]+)?)",p.stdout+"\n"+p.stderr)}
   assert all(k in kv for k in ("checksum","nanos","final_collect_ns","phase_workload_p99_ms","phase_workload_max_ms","phase_final_max_ms","reclaimed","final_vmhwm_kib")),p.stdout+p.stderr
   if v in ("adaptive","bulk") and case in ("big_live_churn","huge_live_churn","wide_graph_churn"): assert kv["serial_full_detections"]>0,kv
   checks[v]=(kv["checksum"],kv["reclaimed"])
   results.append({**kv,"variant":v,"case":case,"round":r,"wall_ns":wall,"stdout":p.stdout,"stderr":p.stderr})
   args.out.write_text(json.dumps(results,indent=2)+"\n")
   print(case,r,v,"workload_ms",round(kv["nanos"]/1e6),"exit_ms",round(kv["final_collect_ns"]/1e6),"wall_ms",round(wall/1e6),"p99",kv["phase_workload_p99_ms"],"reclaimed",kv["reclaimed"],flush=True)
  assert len(set(checks.values()))==1,checks
