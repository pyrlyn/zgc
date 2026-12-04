#!/bin/bash
# Reproducible wall-time / peak-RSS benchmark of every zgc collector (C and Zig), all sizes.
#   bench/perf/run.sh <out.tsv>
# Env: RUNS (measured runs per case, default 5), QUICK=1 (largest size only, for fast iteration),
#      GCS (collectors, default: every collector that has src/<gc>.zig or <gc>/gc.c),
#      ZKOTLIN_ROOT (a built zkotlin checkout, compiler/build/zkotlinc.kexe present): also runs the Kotlin
#      GC micro benches from ZKotlin native/gc/c/bench/micro/, linked against this tree's collectors: suite kt-c (C sources,
#      ZKOTLIN_GC_DIR=<root>) and kt-zig (Zig libs from `zig build gc-libs`, ZKOTLIN_GC_ZIG_LIB_DIR),
#      KT_GCS (collectors for the Kotlin benches, default "epoch perceus incremental"),
#      KT_RUNTIMES (default "c zig").
# Each case runs RUNS times under /usr/bin/time -l (Darwin) / -v (Linux), after one warm-up (measure.py).
# Output: one TSV row per measured run (see header). Summarise with bench/perf/summary.py.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT_TSV="${1:?usage: run.sh <out.tsv>}"
RUNS="${RUNS:-5}"
WARMUPS=1
QUICK="${QUICK:-0}"
CC="${NK_CC:-clang}"
C_OPT="${C_OPT:--O3 -flto}"
HOST="$ROOT/common/standalone_host.c"
BIN="$ROOT/zig-out/bin"
CBIN="$ROOT/zig-out/perf-c"
cd "$ROOT"

# Problem sizes. Small/medium/large per bench; QUICK keeps only the large one.
OPS_SIZES="100000 1000000 4000000"
CHURN_ITERS="10000000 50000000 100000000"
PHASES_LIVE="10000 100000 400000"
DROP_LIVE="100000 1000000 2000000"
CYCLES_N="100000 1000000 2000000"
KT_GCS="${KT_GCS:-epoch perceus incremental}"
# Kotlin micro benches that take minutes under the synchronous cycle collectors (wide_graph_churn ~100 s
# with perceus); they run with epoch only.
KT_EPOCH_ONLY="huge_live_churn wide_graph_churn"
if [ "$QUICK" = 1 ]; then
  OPS_SIZES="4000000"; CHURN_ITERS="100000000"; PHASES_LIVE="400000"; DROP_LIVE="2000000"; CYCLES_N="2000000"
fi

if [ -z "${GCS:-}" ]; then
  GCS=""
  for g in rc perceus incremental epoch compact; do
    if [ -f "src/$g.zig" ] || [ -f "$g/gc.c" ]; then GCS="$GCS $g"; fi
  done
fi

# Provenance next to the TSV: commit, machine, toolchain, load.
{
  echo "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "commit=$(git rev-parse HEAD)$(git diff --quiet HEAD -- . ':!bench/results' || echo -dirty)"
  echo "machine=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || uname -m) ncpu=$(getconf _NPROCESSORS_ONLN)"
  echo "os=$(uname -sr)"
  echo "zig=$(zig version) cc=$($CC --version | head -1)"
  echo "runs=$RUNS warmups=$WARMUPS quick=$QUICK gcs=$GCS kt_gcs=${ZKOTLIN_ROOT:+$KT_GCS}"
  echo "zkotlin=${ZKOTLIN_ROOT:+$(git -C "$ZKOTLIN_ROOT" rev-parse HEAD)}"
  echo "load_start=$(uptime | sed 's/.*load averages*: //')"
} >"$OUT_TSV.meta"

zig build --release=fast >&2
mkdir -p "$CBIN"
for g in $GCS; do
  [ -f "$g/gc.c" ] || continue
  extra=""
  if [ -f "$g/config.sh" ]; then extra=$(bash "$g/config.sh"); fi
  if grep -qw deferred "$g/caps" 2>/dev/null; then extra="$extra -DDEFERRED"; fi
  # shellcheck disable=SC2086
  $CC $C_OPT -I"$ROOT" $extra bench/ops/ops.c "$HOST" "$g/gc.c" -o "$CBIN/ops.$g" -lpthread
done

# measure <suite> <bench> <gc> <size> <cmd...>: prints TSV rows for RUNS measured runs.
measure() {
  local suite="$1" bench="$2" gc="$3" size="$4"; shift 4
  local i
  for i in $(seq "$WARMUPS"); do "$@" >/dev/null 2>&1; done
  for i in $(seq "$RUNS"); do
    python3 "$ROOT/bench/perf/measure.py" "$suite" "$bench" "$gc" "$size" "$i" "$@"
  done
}

{
  printf 'suite\tbench\tgc\tsize\trun\twall_s\tmaxrss_bytes\tmetric\tvalue\n'
  for g in $GCS; do
    for n in $OPS_SIZES; do
      [ -x "$CBIN/ops.$g" ] && measure c ops "$g" "$n" "$CBIN/ops.$g" "$n"
      [ -x "$BIN/gc-ops-$g" ] && measure zig ops "$g" "$n" "$BIN/gc-ops-$g" "$n"
    done
    [ -x "$BIN/gc-churn-$g" ] || continue
    for n in $CHURN_ITERS; do measure zig churn "$g" "$n" "$BIN/gc-churn-$g" 65536 "$n"; done
    for n in $PHASES_LIVE; do measure zig phases "$g" "$n" "$BIN/gc-phases-$g" "$n"; done
    if grep -qw deferred "$g/caps" 2>/dev/null || [ "$g" = epoch ]; then
      for n in $DROP_LIVE; do measure zig drop "$g" "$n" "$BIN/gc-drop-$g" "$n"; done
    fi
    if grep -qw cycles "$g/caps" 2>/dev/null && [ "$g" != epoch ]; then
      for n in $CYCLES_N; do measure zig cycles "$g" "$n" "$BIN/gc-cycles-$g" "$n"; done
    fi
  done
  if [ -n "${ZKOTLIN_ROOT:-}" ]; then
    KTBIN="$ROOT/zig-out/perf-kt"
    mkdir -p "$KTBIN"
    for rt in ${KT_RUNTIMES:-c zig}; do
      for g in $KT_GCS; do
        if [ "$rt" = zig ]; then zig build gc-libs -Dgc="$g" >&2; fi
        for src in "$ZKOTLIN_ROOT"/native/gc/c/bench/micro/*.kt; do
          [ -f "$src" ] || { echo "No ZKotlin GC microbench fixtures" >&2; exit 1; }
          b=$(basename "$src" .kt)
          case " $KT_EPOCH_ONLY " in *" $b "*) [ "$g" = epoch ] || continue;; esac
          ZKOTLIN_RUNTIME="$ZKOTLIN_ROOT/compiler/runtime/runtime.c" ZKOTLIN_GC_RUNTIME="$rt" \
            ZKOTLIN_GC_DIR="$ROOT" ZKOTLIN_GC_ZIG_LIB_DIR="$ROOT/zig-out/lib" \
            "$ZKOTLIN_ROOT/compiler/build/zkotlinc.kexe" --gc="$g" "$src" -o "$KTBIN/$b.$rt.$g" >/dev/null 2>&1
          measure "kt-$rt" "$b" "$g" 0 "$KTBIN/$b.$rt.$g"
        done
      done
    done
  fi
} >"$OUT_TSV"
echo "load_end=$(uptime | sed 's/.*load averages*: //')" >>"$OUT_TSV.meta"
echo "wrote $OUT_TSV" >&2
