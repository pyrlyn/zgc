# local Mac C vs Zig (PROVISIONAL)

Zig: 0.17.1 ReleaseFast **without LTO** (official `ops.lto=.full` blocked on Darwin).
C: unchanged `21f34a9`, Apple clang 21, `-O3 -flto`.
Not an apples-to-apples LTO match. Official script path still broken.
Verdict: use for signal only; parity gaps still matter.

## N=100,000 median (5 rounds)

| collector | op | C | Zig | Δ% |
|---|---|---:|---:|---:|
| perceus | rc_pair | 1.32 | 1.10 | -16.7% |
| perceus | field_store | 2.40 | 2.22 | -7.5% |
| perceus | alloc_drop | 3.52 | 3.42 | -2.8% |
| perceus | lru_move | 22.71 | 21.39 | -5.8% |
| perceus | pause_ms | 0.90 | 0.90 | +0.0% |
| perceus | peak_rss_kb | — | 5600.00 | — |
| incremental | rc_pair | 1.32 | 1.23 | -6.8% |
| incremental | field_store | 2.43 | 2.13 | -12.3% |
| incremental | alloc_drop | 3.51 | 3.27 | -6.8% |
| incremental | lru_move | 22.78 | 23.83 | +4.6% SLOWER |
| incremental | pause_ms | 0.90 | 1.00 | +11.1% SLOWER |
| incremental | peak_rss_kb | — | 5600.00 | — |
| epoch | rc_pair | 2.98 | 3.02 | +1.3% |
| epoch | field_store | 4.34 | 5.53 | +27.4% SLOWER |
| epoch | alloc_drop | 15.12 | 15.62 | +3.3% SLOWER |
| epoch | lru_move | 31.73 | 60.82 | +91.7% SLOWER |
| epoch | pause_ms | 15.70 | 9.10 | -42.0% |
| epoch | peak_rss_kb | — | 7152.00 | — |
| rc | rc_pair | 0.99 | 1.01 | +2.0% SLOWER |
| rc | field_store | 2.12 | 2.00 | -5.7% |
| rc | alloc_drop | 3.40 | 3.21 | -5.6% |
| rc | lru_move | 24.21 | 22.40 | -7.5% |
| rc | pause_ms | 0.00 | 0.00 | — |
| rc | peak_rss_kb | — | 4960.00 | — |

## N=1,000,000 median (5 rounds)

| collector | op | C | Zig | Δ% |
|---|---|---:|---:|---:|
| perceus | rc_pair | 1.30 | 1.15 | -11.5% |
| perceus | field_store | 2.46 | 2.20 | -10.6% |
| perceus | alloc_drop | 3.62 | 3.45 | -4.7% |
| perceus | lru_move | 25.11 | 23.93 | -4.7% |
| perceus | pause_ms | 0.90 | 0.90 | +0.0% |
| perceus | peak_rss_kb | — | 5600.00 | — |
| incremental | rc_pair | 1.33 | 1.14 | -14.3% |
| incremental | field_store | 2.52 | 2.30 | -8.7% |
| incremental | alloc_drop | 3.63 | 3.35 | -7.7% |
| incremental | lru_move | 24.49 | 23.18 | -5.3% |
| incremental | pause_ms | 0.90 | 0.90 | +0.0% |
| incremental | peak_rss_kb | — | 5584.00 | — |
| epoch | rc_pair | 3.44 | 2.82 | -18.0% |
| epoch | field_store | 4.60 | 5.65 | +22.8% SLOWER |
| epoch | alloc_drop | 15.50 | 15.66 | +1.0% |
| epoch | lru_move | 46.21 | 37.44 | -19.0% |
| epoch | pause_ms | 131.40 | 65.70 | -50.0% |
| epoch | peak_rss_kb | — | 7728.00 | — |
| rc | rc_pair | 0.99 | 0.98 | -1.0% |
| rc | field_store | 2.22 | 2.16 | -2.7% |
| rc | alloc_drop | 3.40 | 3.42 | +0.6% |
| rc | lru_move | 25.56 | 23.25 | -9.0% |
| rc | pause_ms | 0.00 | 0.00 | — |
| rc | peak_rss_kb | — | 4944.00 | — |

## N=4,000,000 median (5 rounds)

| collector | op | C | Zig | Δ% |
|---|---|---:|---:|---:|
| perceus | rc_pair | 1.34 | 1.16 | -13.4% |
| perceus | field_store | 2.40 | 2.44 | +1.7% |
| perceus | alloc_drop | 3.60 | 3.43 | -4.7% |
| perceus | lru_move | 24.96 | 23.97 | -4.0% |
| perceus | pause_ms | 0.90 | 0.90 | +0.0% |
| perceus | peak_rss_kb | — | 5600.00 | — |
| incremental | rc_pair | 1.34 | 1.13 | -15.7% |
| incremental | field_store | 2.48 | 2.27 | -8.5% |
| incremental | alloc_drop | 3.75 | 3.35 | -10.7% |
| incremental | lru_move | 25.63 | 23.86 | -6.9% |
| incremental | pause_ms | 0.90 | 0.90 | +0.0% |
| incremental | peak_rss_kb | — | 5584.00 | — |
| epoch | rc_pair | 3.65 | 2.90 | -20.5% |
| epoch | field_store | 5.10 | 5.73 | +12.4% SLOWER |
| epoch | alloc_drop | 15.86 | 16.17 | +2.0% |
| epoch | lru_move | 55.55 | 38.66 | -30.4% |
| epoch | pause_ms | 520.90 | 268.60 | -48.4% |
| epoch | peak_rss_kb | — | 9136.00 | — |
| rc | rc_pair | 1.00 | 1.00 | +0.0% |
| rc | field_store | 2.16 | 2.19 | +1.4% |
| rc | alloc_drop | 3.40 | 3.50 | +2.9% SLOWER |
| rc | lru_move | 26.83 | 23.17 | -13.6% |
| rc | pause_ms | 0.00 | 0.00 | — |
| rc | peak_rss_kb | — | 4944.00 | — |

## Peak RSS note
C extra-run peak_rss_bytes→KiB: perceus=5552, incremental=5552, epoch=9360, rc=4880
Zig prints peak_rss_kb each ops run (median in table when present).

verdict: NOT READY — official Mac Zig LTO path blocked; provisional no-LTO Zig still shows regressions where Δ% marked SLOWER.
