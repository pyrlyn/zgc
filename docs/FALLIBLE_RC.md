---
title: Optional fallible allocation for plain Zig RC
tags:
  - zgc
  - reference
---

# Optional fallible allocation for plain Zig RC

`rt_rc_try_alloc(int64_t size)` is an additive opt-in C ABI symbol in
the **Zig plain RC** library (`libgc-rc`). It is not a new contract for
every collector or for the historical C implementations. Existing code
does not need to use it; all existing `rt_alloc`, `rt_free`,
`rt_alloc_trace` and runtime-memory signatures remain unchanged.
Existing `rt_alloc` still takes the existing fast allocation route,
invokes the usual growth hook where applicable, and reports fatal OOM
through `rt_panic`.

The optional call accepts a positive, representable byte size.
It returns a block in the same acyclic region as `rt_alloc`, or NULL
if the request is invalid, unrepresentable, or a system allocation
fails. It does not invoke `rt_panic` for a returned failure. The
successful caller initializes the header/refcount/vtable as before and
releases the block through `rt_free(p,size)` with exactly the same
positive size. Never release a failed/NULL allocation. This is not a
general fallible object-construction/field-initialization protocol.

- Default native malloc (and large pool requests): return NULL directly
  from the system allocation edge.
- Leak-check mode: check addition of the tag prefix; acquire the block
  first, then tag and publish one object allocation/counter increment.
  Failure publishes neither. Existing free path removes the tag and
  decrements the same counters/hooks.
- Pooled RC (including default wasm RC): retain the free-list/bump
  representation. A denied chunk request produces NULL without
  publishing a new carved page or handed-out page. Existing free-list
  sorting/reclamation may still advance; valid existing free capacity
  remains usable. Fallible refill never calls the collector growth
  hook (plain RC has no collector hook); existing fatal allocation
  still does. No partial object allocation needs to be unwound.
  Native page allocation and wasm memory.grow are separate system
  boundaries returning NULL on failure; wasm execution is not yet
  verified by the native CI.
- Invalid/overflowing sizes fail before allocation. The successful
  pooled size is representable by the existing free-list classifier.

This API does not make tracing/epoch/other collector allocation,
runtime-memory allocation, or arbitrary host callbacks fallible.
Do not substitute it for an allocator with different region/ownership
semantics. A higher-level caller can map NULL to its own structured
allocation error before publishing ownership or entering its exception
boundary, without passing foreign longjmp/C++ exceptions through Zig.

## Verification

```sh
zig build test-fallible-rc -Dgc=rc -j1
zig build test-fallible-rc -Dgc=rc -Dleakcheck -j1
zig build test-fallible-rc -Dgc=rc -Dpool -j1
zig build test-fallible-rc -Dgc=rc -Dplain-malloc -j1
```

All four targeted configurations passed on Apple AArch64 using Zig
0.17.1. The same tests are part of existing `zig build test` in each
configuration. Tests use unit-only deterministic system-allocation
failure injection, no actual system OOM. They verify failed malloc
does not change counters/leak hook state, a successful retry yields
ordinary memory freed by the original API, failed initial chunk
does not reserve or count a page, real small pooled allocations
consume existing pages without acquiring new ones, then return NULL
and recover on a released block. A separately linked C caller uses
the header and real Zig static archive, verifies invalid sizes return
NULL, successful small/large allocations use existing rt_free, and
existing rt_alloc still succeeds. Other collectors intentionally
do not export this extension.
