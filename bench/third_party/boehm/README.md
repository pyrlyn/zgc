# Boehm (bdwgc) collector — third-party, benchmark baseline only

The former `--gc=boehm` collector (RC + [bdwgc](https://github.com/bdwgc/bdwgc) 8.2.12 for cycles), kept
here as a comparison baseline only. The compiler, runtime, and GC tests do not reference or link it:
`zkotlinc` only looks for collectors in `ZKOTLIN_GC_DIR` (C: `<name>/gc.c` / `<name>/caps`). Only the GC
benchmarks use it, through [`../../gcdir.sh`](../../gcdir.sh) (a `ZKOTLIN_GC_DIR` with this directory
added). That script still contains pre-extraction path strings (`compiler/gc`, `bench/gc`).
bdwgc: `mise install` here (`mise.toml`), or set `ZKOTLIN_BDWGC_DIR` (the deprecated `NEWKOTLIN_BDWGC_DIR`
is still read when that name is unset or empty).
