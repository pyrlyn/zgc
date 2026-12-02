#!/bin/bash
# Builds every collector configuration for bench/workloads/run.py (Linux, run from the repo root):
#   C reference collectors (clang -O3 -flto, collector compiled with the program as zkotlinc does):
#     c-perceus c-incremental c-epoch c-rc, c-boehm (bench/third_party/boehm + bdwgc)
#   Zig port (zig build gc-libs, ReleaseFast static libs linked into the same C drivers; no cross-language LTO):
#     zig-<gc> for rc perceus incremental epoch compact, in modes: default, -Dpool, -Dplain-malloc
#   Runtime knob: c-epoch-t1 (KX_GC_THREADS=1; default min(cores, 4); the Zig epoch has one collector thread).
#   BDWGC_DIR=<prefix of bdwgc>  OUT=<bin dir>  ZIG=<zig 0.17.1 binary>
set -eu
ROOT=$(pwd)
OUT=${OUT:-$ROOT/bench-bin}; CC=${CC:-clang}; ZIG=${ZIG:-zig}; OPT=${OPT:--O3 -flto}
HOST=$ROOT/artifacts/c-baseline/host/kx_runtime_host.c
mkdir -p "$OUT"
[ "$($ZIG version)" = 0.17.1 ] || { echo "need Zig 0.17.1, got $($ZIG version)" >&2; exit 1; }
cfg='{'
add() { cfg="$cfg\"$1\": {\"env\": $2},"; }
build_c() {  # name, gc dir, extra flags, lib source(s)
  local n=$1 dir=$2 extra=$3
  grep -qw deferred "$dir/caps" && extra="$extra -DDEFERRED"
  # shellcheck disable=SC2086
  $CC $OPT -I"$ROOT" $extra bench/workloads/workloads.c "$HOST" "$dir/gc.c" -o "$OUT/workloads.$n" -lpthread $4
  # shellcheck disable=SC2086
  $CC $OPT -I"$ROOT" $extra bench/ops/ops.c "$HOST" "$dir/gc.c" -o "$OUT/ops.$n" -lpthread $4
}
for g in perceus incremental epoch rc; do build_c "c-$g" "$ROOT/$g" "" ""; add "c-$g" '{}'; done
cp "$OUT/workloads.c-epoch" "$OUT/workloads.c-epoch-t1"; cp "$OUT/ops.c-epoch" "$OUT/ops.c-epoch-t1"
add c-epoch-t1 '{"KX_GC_THREADS": "1"}'
B=${BDWGC_DIR:?set BDWGC_DIR}
build_c c-boehm "$ROOT/bench/third_party/boehm" "-I$B/include" "-L$B/lib -lgc -Wl,-rpath,$B/lib"
add c-boehm '{}'
for mode in default pool plain-malloc; do
  flag=""; sfx=""; [ $mode != default ] && { flag="-D$mode"; sfx="-$mode"; }
  pre="$ROOT/zig-out-$mode"
  # shellcheck disable=SC2086
  $ZIG build gc-libs $flag --prefix "$pre"
  for g in rc perceus incremental epoch compact; do
    extra=""; grep -qw deferred "$ROOT/$g/caps" && extra="-DDEFERRED"
    n="zig-$g$sfx"
    # shellcheck disable=SC2086
    $CC -O3 -I"$ROOT" $extra bench/workloads/workloads.c "$HOST" "$pre/lib/libgc-$g.a" -o "$OUT/workloads.$n" -lpthread -lm
    # shellcheck disable=SC2086
    $CC -O3 -I"$ROOT" $extra bench/ops/ops.c "$HOST" "$pre/lib/libgc-$g.a" -o "$OUT/ops.$n" -lpthread -lm
    add "$n" '{}'
  done
done
echo "${cfg%,}}" | python3 -m json.tool > "$OUT/configs.json"
ls "$OUT"
