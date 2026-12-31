# Native Zig GC tests

These tests drive the **Zig collectors** in `src/`, not the C files.
They port `tests/archive/unit/gc_unit.c`, the historical compiler-integration API suite,
`tests/archive/unit/traversal.c`, `tests/archive/incremental/one_pass.c`, and the scenario of
the historical slice-black scenario (live root scanned black by an earlier slice, then released).

```sh
# Official Zig 0.17.1
zig build test                 # all collectors
zig build test -Dgc=epoch
zig build --release=fast && ./zig-out/bin/gc-test-perceus

# wasm32-wasi under a JS engine (rc, perceus, incremental; epoch needs threads)
zig build -Dtarget=wasm32-wasi
node scripts/wasm/run.mjs zig-out/bin/gc-test-incremental.wasm
```

The historical compiler integration harness lives in [ZKotlin](https://github.com/pyrlyn/zkotlin/tree/main/native/gc/c/tests/zig).

`epoch_c_address_space.c` drives the **C** epoch collector: it includes `epoch/gc.c`
and registers page addresses above 2^47 (Linux aarch64 maps user memory up to 2^48), a regression test for the
page bitmap that once covered only 47 bits. `zig build test` builds and runs it (not for wasm).

`epoch_c_env.c` also includes `epoch/gc.c`: it runs a process per environment and checks what the collector
made of each numeric `ZGC_*` variable. `src/epoch.zig` and `src/incremental.zig` end with the same test for
the Zig collectors.

`compact` is tested by `compact.zig` instead of `suite.zig` (it keeps no statistics). Allocation
modes (`-Dleakcheck`, `-Dpool`, `-Dplain-malloc`) are exercised by `zig build test` with those
flags. `runtime_host_link.zig` plus `runtime_host_stub.c` link one `gc-libs` archive to prove
`runtime_host.zig`'s externs resolve.
`rt_leak_obj_stub.c` supplies `rt_leak_obj` for the regions unit tests under `-Dleakcheck`.
