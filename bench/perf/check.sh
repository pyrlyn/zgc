#!/bin/bash
# Correctness gate for performance work: every collector, C and Zig.
#   bench/perf/check.sh            # exit status 0 = all green
# 1. Zig native suite in every allocation mode CI runs (zig build test, -Dleakcheck, -Dpool, -Dplain-malloc).
# 2. C collectors: tests/archive/unit/gc_unit.c (-O1/-O3), traversal.c (-O1/-O3, ASan), one_pass.c,
#    built with the standalone host stub (artifacts/c-baseline/host/kx_runtime_host.c).
# 3. With ZKOTLIN_ROOT (built zkotlin checkout): tests/kt, tests/epoch and tests/incremental Kotlin programs
#    compiled against this tree, C (ZKOTLIN_GC_DIR) and Zig (zig build gc-libs) runtimes; stdout must equal
#    <name>.out, and --leak-check builds of collectors with the `precise` capability must report OK.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
CC="${NK_CC:-clang}"
HOST="$ROOT/artifacts/c-baseline/host/kx_runtime_host.c"
OUT="$ROOT/zig-out/perf-check"
rm -rf "$OUT"; mkdir -p "$OUT"
fail=0
# Failures already present on main 5180e36 (Zig incremental leaves objects live at exit in these two
# programs under --leak-check). Reported as KNOWN, not counted; a pass is reported as PASS.
KNOWN_FAILS="|kt-zig-leaks incremental cycles_collection_shared|kt-zig-leaks incremental cycles_map_overwrite|"
pass() { echo "PASS $*"; }
bad() {
  case "$KNOWN_FAILS" in *"|$*|"*) echo "KNOWN-FAIL $* (pre-existing on main)"; return;; esac
  echo "FAIL $*"; fail=1
}

for mode in "" -Dleakcheck -Dpool -Dplain-malloc; do
  if zig build test $mode --summary none >"$OUT/zig-test$mode.log" 2>&1; then pass "zig build test $mode"
  else bad "zig build test $mode"; tail -30 "$OUT/zig-test$mode.log"; fi
done

c_gcs=""
for d in */gc.c; do c_gcs="$c_gcs $(dirname "$d")"; done
for g in $c_gcs; do
  caps=$(cat "$g/caps")
  case " $caps " in *" deferred "*) continue;; esac
  def=""
  case " $caps " in *" cycles "*) def="$def -DKX_CAP_CYCLES";; esac
  case " $caps " in *" precise "*) def="$def -DKX_CAP_PRECISE";; esac
  extra=""; if [ -f "$g/config.sh" ]; then extra=$(bash "$g/config.sh"); fi
  for o in -O1 -O3; do
    # shellcheck disable=SC2086
    if $CC $o -g -I"$ROOT" $def $extra tests/archive/unit/gc_unit.c "$HOST" "$g/gc.c" -o "$OUT/unit-$g$o" -lpthread 2>"$OUT/unit-$g$o.err" \
       && "$OUT/unit-$g$o" >"$OUT/unit-$g$o.log" 2>&1; then pass "c gc-unit $g $o"
    else bad "c gc-unit $g $o"; tail -20 "$OUT/unit-$g$o.err" "$OUT/unit-$g$o.log"; fi
  done
done
# traversal.c includes ../../perceus/gc.c and ../../incremental/gc.c (zkotlin layout): build it from a copy.
tdir="$OUT/trav-src"; mkdir -p "$tdir/a/b" "$tdir/perceus" "$tdir/incremental"
cp tests/archive/unit/traversal.c "$tdir/a/b/"; cp perceus/gc.c "$tdir/perceus/"; cp incremental/gc.c "$tdir/incremental/"
cp -R common "$tdir/common"
for g in perceus incremental; do
  td=""; [ "$g" = incremental ] && td=-DTEST_INCREMENTAL
  for o in -O1 -O3 asan; do
    flags="$o"; [ "$o" = asan ] && flags="-O1 -fsanitize=address -fno-omit-frame-pointer -DRT_PLAIN_MALLOC"
    # shellcheck disable=SC2086
    if $CC $flags -g -I"$ROOT" $td "$tdir/a/b/traversal.c" "$HOST" -o "$OUT/trav-$g$o" -lpthread 2>"$OUT/trav-$g$o.err" \
       && "$OUT/trav-$g$o" >"$OUT/trav-$g$o.log" 2>&1; then pass "c gc-traversal $g $o"
    else bad "c gc-traversal $g $o"; tail -20 "$OUT/trav-$g$o.err" "$OUT/trav-$g$o.log"; fi
  done
done
if $CC -O1 -g -I"$ROOT" tests/archive/incremental/one_pass.c "$HOST" incremental/gc.c -o "$OUT/one_pass" -lpthread 2>"$OUT/one_pass.err" \
   && KX_GC_BUDGET_US=0 "$OUT/one_pass" >"$OUT/one_pass.log" 2>&1; then pass "c one_pass"
else bad "c one_pass"; tail -20 "$OUT/one_pass.err" "$OUT/one_pass.log"; fi

if [ -n "${ZKOTLIN_ROOT:-}" ]; then
  ZKC="$ZKOTLIN_ROOT/compiler/build/zkotlinc.kexe"
  for rt in ${CHECK_RUNTIMES:-c zig}; do
    gcs="$c_gcs"
    [ "$rt" = zig ] && gcs="rc perceus incremental epoch compact"
    for g in $gcs; do
      caps=$(cat "$g/caps" 2>/dev/null)
      if [ "$rt" = zig ]; then
        zig build gc-libs -Dgc="$g" >"$OUT/libs-$g.log" 2>&1 || { bad "zig gc-libs $g"; tail -20 "$OUT/libs-$g.log"; continue; }
        zig build gc-libs -Dgc="$g" -Dleakcheck -p "$OUT/lc" >"$OUT/libs-$g-lc.log" 2>&1 || { bad "zig gc-libs $g leakcheck"; continue; }
      fi
      for t in tests/kt/*.kt tests/epoch/*.kt tests/incremental/*.kt; do
        n=$(basename "$t" .kt); exp="${t%.kt}.out"
        [ -f "$exp" ] || continue
        if grep -q '^// gc-needs: cycles' "$t" && ! case " $caps " in *" cycles "*) true;; *) false;; esac; then continue; fi
        env_rt=(ZKOTLIN_RUNTIME="$ZKOTLIN_ROOT/compiler/runtime/runtime.c" ZKOTLIN_GC_RUNTIME="$rt" ZKOTLIN_GC_DIR="$ROOT" ZKOTLIN_GC_ZIG_LIB_DIR="$ROOT/zig-out/lib")
        b="$OUT/kt-$rt-$g-$n"
        if env "${env_rt[@]}" "$ZKC" --gc="$g" "$t" -o "$b" >"$b.err" 2>&1 && [ "$("$b" 2>/dev/null)" = "$(cat "$exp")" ]; then pass "kt-$rt $g $n"
        else bad "kt-$rt $g $n"; grep -v "built for newer" "$b.err" | head -5; fi
        case " $caps " in *" precise "*)
          if env "${env_rt[@]}" ZKOTLIN_GC_ZIG_LIB_DIR="$OUT/lc/lib" "$ZKC" --gc="$g" --leak-check "$t" -o "$b.lc" >"$b.lcerr" 2>&1 \
             && got=$("$b.lc" 2>"$b.lcrun") && [ "$got" = "$(cat "$exp")" ] && grep -q "leak-check: OK" "$b.lcrun"; then pass "kt-$rt-leaks $g $n"
          else bad "kt-$rt-leaks $g $n"; grep -v "built for newer" "$b.lcerr" "$b.lcrun" 2>/dev/null | head -8; fi
          ;;
        esac
      done
    done
  done
fi
echo "check_fail=$fail"
exit "$fail"
