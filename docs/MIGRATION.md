---
title: Migration to ZGC 0.1.0
tags:
  - zgc
  - guide
---

# Migration to ZGC 0.1.0

The pre-release repository used legacy language-specific names. The public source
interface is now language-neutral. This is a source/package naming break, not a
change to the object layout or the exported `rt_*` function ABI. ABI revision
remains 1 for that reason; the release version is independent.

| Old | New |
|---|---|
| Zig package and module `kxgc` | `zgc` |
| `kxgc.h`, `src/kxgc.zig` | `zgc.h`, `src/zgc.zig` |
| `KXGC_API_VERSION` | `ZGC_API_VERSION` |
| `KxVTab`, `KxGcStats`, `kx_visit_fn` | `ZgcVTab`, `ZgcStats`, `zgc_visit_fn` |
| `KX_CNT_MASK`, `KX_COLOR_SHIFT`, `KX_BUF_BIT` | `ZGC_CNT_MASK`, `ZGC_COLOR_SHIFT`, `ZGC_BUF_BIT` |
| `KX_GC_*` environment variables | `ZGC_*` (e.g. `ZGC_STATS=1`) |
| Standalone reference C host | `common/standalone_host.c` |

Update the exact Zig URL/hash pair using Zig's package resolver, not a textual
hash substitution. Update the consumer build's dependency/module names,
header and source references, C type names, and runtime environment variables
together. Keep consumer pins until their own integration tests pass; existing
pins to immutable legacy commits are unaffected by this change.

Kotlin-only programs, expected outputs and compiler-driven harnesses are
maintained in [ZKotlin native/gc/c](https://github.com/pyrlyn/zkotlin/tree/main/native/gc/c).
The native ZGC tests and C reference unit sources stay in ZGC. Frozen benchmark logs retain their names, hashes and environment settings. The
reference host source moved to common/standalone_host.c; its historical copy
remains available at the recorded git revision. Reproduce historical runs at
that revision rather than interpreting them as new measurements.
