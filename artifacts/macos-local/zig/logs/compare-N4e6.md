# C vs Zig ops comparison

- host_label: local Mac (Zig ReleaseFast NO-LTO provisional)
- c_raw: /Users/listepo/Grok/gc-local-bench/c-logs/ops-raw.txt
- zig_raw: /Users/listepo/Grok/gc-local-bench/zig-5032f60/artifacts/macos-local/zig/logs/ops-raw-N4e6.txt
- method: median of samples present in each raw file

| collector | op | C | Zig | Δ% |
|---|---|---:|---:|---:|
| perceus | rc_pair | 1.31 | 1.16 | -11.5% |
| perceus | field_store | 2.40 | 2.44 | +1.7% |
| perceus | alloc_drop | 3.60 | 3.43 | -4.7% |
| perceus | lru_move | 25.02 | 23.97 | -4.2% |
| perceus | pause_ms | 0.90 | 0.90 | +0.0% |
| perceus | peak_rss_kb | — | 5600.00 | — |
| incremental | rc_pair | 1.33 | 1.13 | -15.0% |
| incremental | field_store | 2.48 | 2.27 | -8.5% |
| incremental | alloc_drop | 3.63 | 3.35 | -7.7% |
| incremental | lru_move | 24.49 | 23.86 | -2.6% |
| incremental | pause_ms | 0.90 | 0.90 | +0.0% |
| incremental | peak_rss_kb | — | 5584.00 | — |
| epoch | rc_pair | 3.51 | 2.90 | -17.4% |
| epoch | field_store | 4.68 | 5.73 | +22.4% SLOWER |
| epoch | alloc_drop | 15.49 | 16.17 | +4.4% SLOWER |
| epoch | lru_move | 37.77 | 38.66 | +2.4% SLOWER |
| epoch | pause_ms | 131.40 | 268.60 | +104.4% SLOWER |
| epoch | peak_rss_kb | — | 9136.00 | — |
| rc | rc_pair | 0.99 | 1.00 | +1.0% |
| rc | field_store | 2.17 | 2.19 | +0.9% |
| rc | alloc_drop | 3.40 | 3.50 | +2.9% SLOWER |
| rc | lru_move | 25.48 | 23.17 | -9.1% |
| rc | pause_ms | 0.00 | 0.00 | — |
| rc | peak_rss_kb | — | 4944.00 | — |

raw samples (C):
  perceus rc_pair: [1.29, 1.32, 1.32, 1.31, 1.32, 1.31, 1.37, 1.29, 1.29, 1.3, 1.27, 1.3, 1.36, 1.34, 1.38] med=1.31
  perceus field_store: [2.42, 2.42, 2.25, 2.4, 2.38, 2.66, 2.55, 2.3, 2.46, 2.37, 2.35, 2.4, 2.46, 2.36, 2.43] med=2.40
  perceus alloc_drop: [3.7, 3.52, 3.44, 3.59, 3.51, 4.04, 3.98, 3.54, 3.62, 3.62, 3.59, 3.79, 3.6, 3.69, 3.58] med=3.60
  perceus lru_move: [34.08, 22.46, 22.71, 22.38, 22.88, 27.39, 27.1, 25.03, 25.02, 25.11, 25.03, 25.4, 24.93, 24.54, 24.96] med=25.02
  perceus pause_ms: [0.8, 0.9, 0.9, 0.9, 0.9, 0.9, 0.9, 0.9, 0.8, 0.9, 0.9, 0.9, 0.9, 0.9, 0.8] med=0.90
  incremental rc_pair: [1.34, 1.32, 1.32, 1.27, 1.32, 1.51, 1.36, 1.24, 1.33, 1.33, 1.31, 1.34, 1.31, 1.38, 1.36] med=1.33
  incremental field_store: [2.6, 2.43, 2.36, 2.36, 2.46, 2.69, 2.52, 2.54, 2.39, 2.35, 2.48, 2.51, 2.47, 2.59, 2.48] med=2.48
  incremental alloc_drop: [3.43, 3.67, 3.63, 3.51, 3.51, 3.95, 3.63, 3.56, 3.67, 3.63, 3.96, 3.97, 3.71, 3.75, 3.63] med=3.63
  incremental lru_move: [22.47, 23.33, 22.47, 22.78, 22.82, 26.71, 24.27, 25.55, 24.49, 24.45, 25.63, 26.33, 25.36, 26.06, 25.18] med=24.49
  incremental pause_ms: [1.0, 0.9, 0.9, 0.8, 0.8, 1.0, 0.9, 0.8, 1.3, 0.9, 1.4, 0.9, 0.9, 0.9, 0.9] med=0.90
  epoch rc_pair: [3.66, 2.97, 2.98, 2.94, 3.66, 3.72, 3.4, 3.46, 3.4, 3.44, 3.69, 3.53, 3.51, 4.02, 3.65] med=3.51
  epoch field_store: [5.33, 4.09, 4.72, 4.24, 4.34, 4.62, 4.48, 4.49, 4.6, 4.88, 5.1, 4.68, 4.86, 5.3, 5.22] med=4.68
  epoch alloc_drop: [15.12, 15.22, 14.38, 14.54, 15.49, 15.61, 15.5, 15.23, 15.26, 15.52, 15.35, 15.86, 15.7, 16.06, 15.99] med=15.49
  epoch lru_move: [31.82, 31.73, 30.78, 31.55, 35.72, 46.21, 35.73, 40.69, 55.44, 68.87, 37.77, 55.55, 36.84, 62.18, 70.49] med=37.77
  epoch pause_ms: [14.5, 16.4, 15.7, 16.6, 15.2, 131.4, 136.5, 131.7, 122.6, 121.0, 543.1, 517.1, 550.5, 520.9, 496.0] med=131.40
  rc rc_pair: [1.07, 0.99, 0.99, 0.98, 0.98, 1.02, 0.94, 1.0, 0.99, 0.94, 1.02, 0.99, 1.03, 1.0, 0.98] med=0.99
  rc field_store: [2.32, 2.11, 2.16, 2.05, 2.12, 2.34, 2.25, 2.22, 2.21, 2.2, 2.18, 2.14, 2.15, 2.16, 2.17] med=2.17
  rc alloc_drop: [4.04, 3.38, 3.4, 3.28, 3.44, 3.73, 3.38, 3.43, 3.4, 3.25, 3.6, 3.39, 3.44, 3.4, 3.37] med=3.40
  rc lru_move: [23.91, 24.21, 24.09, 24.5, 24.65, 28.23, 25.41, 25.56, 25.26, 26.6, 27.18, 25.48, 26.83, 25.68, 26.86] med=25.48
  rc pause_ms: [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0] med=0.00
raw samples (Zig):
  perceus rc_pair: [1.25, 1.29, 1.1, 1.12, 1.16] med=1.16
  perceus field_store: [2.45, 2.5, 2.44, 2.26, 2.23] med=2.44
  perceus alloc_drop: [3.49, 3.78, 3.43, 3.36, 3.41] med=3.43
  perceus lru_move: [23.56, 25.53, 24.23, 23.23, 23.97] med=23.97
  perceus pause_ms: [0.8, 1.0, 0.9, 1.1, 0.9] med=0.90
  perceus peak_rss_kb: [5600.0, 5936.0, 5712.0, 5600.0, 5600.0] med=5600.00
  incremental rc_pair: [1.12, 1.13, 1.12, 1.2, 1.15] med=1.13
  incremental field_store: [2.22, 2.27, 2.34, 2.27, 2.26] med=2.27
  incremental alloc_drop: [3.34, 3.38, 3.36, 3.34, 3.35] med=3.35
  incremental lru_move: [23.86, 22.63, 24.26, 24.0, 22.95] med=23.86
  incremental pause_ms: [0.9, 1.0, 0.9, 0.9, 0.9] med=0.90
  incremental peak_rss_kb: [5584.0, 5616.0, 5600.0, 5584.0, 5584.0] med=5584.00
  epoch rc_pair: [3.15, 2.69, 2.93, 2.72, 2.9] med=2.90
  epoch field_store: [5.84, 5.41, 5.78, 5.35, 5.73] med=5.73
  epoch alloc_drop: [15.48, 14.7, 17.33, 16.39, 16.17] med=16.17
  epoch lru_move: [43.88, 36.07, 37.85, 52.78, 38.66] med=38.66
  epoch pause_ms: [275.1, 258.2, 266.6, 288.7, 268.6] med=268.60
  epoch peak_rss_kb: [9136.0, 9200.0, 9072.0, 8976.0, 9168.0] med=9136.00
  rc rc_pair: [1.0, 0.97, 0.98, 1.0, 1.02] med=1.00
  rc field_store: [2.25, 2.16, 2.19, 2.18, 2.35] med=2.19
  rc alloc_drop: [3.56, 3.5, 3.43, 3.37, 3.58] med=3.50
  rc lru_move: [23.79, 23.17, 22.41, 22.81, 24.01] med=23.17
  rc pause_ms: [0.0, 0.0, 0.0, 0.0, 0.0] med=0.00
  rc peak_rss_kb: [4944.0, 4944.0, 4944.0, 4944.0, 4944.0] med=4944.00

verdict: NOT READY (Zig is meaningfully slower in at least one category).
