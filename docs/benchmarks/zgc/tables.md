
### alloc_throughput

| config | time ms | Malloc/s | peak RSS MiB | avg RSS MiB | max pause ms | p99 pause ms | time vs Boehm | peak RSS vs Boehm |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| c-perceus | 80.6 | 248.3M | 1.3 | 1.0 | 0.000 | 0.000 | 0.64x | 0.74x |
| c-incremental | 81.2 | 246.4M | 1.3 | 1.0 | 0.000 | 0.000 | 0.64x | 0.74x |
| c-rc | 79.5 | 251.7M | 1.3 | 1.0 | 0.000 | 0.000 | 0.63x | 0.73x |
| c-boehm | 126.4 | 158.2M | 1.7 | 1.7 | 0.024 | 0.024 | 1.00x | 1.00x |
| zig-rc | 88.0 | 227.3M | 1.4 | 1.1 | 0.000 | 0.000 | 0.70x | 0.78x |
| zig-perceus | 88.5 | 225.9M | 1.4 | 1.1 | 0.000 | 0.000 | 0.70x | 0.78x |
| zig-incremental | 86.2 | 232.1M | 1.4 | 1.1 | 0.000 | 0.000 | 0.68x | 0.78x |
| zig-epoch | 87.1 | 229.7M | 1.6 | 1.3 | 0.186 | 0.186 | 0.69x | 0.94x |
| zig-compact | 86.7 | 230.7M | 1.4 | 1.1 | — | — | 0.69x | 0.78x |
| zig-rc-pool | 39.8 | 502.2M | 1.4 | 1.1 | 0.000 | 0.000 | 0.31x | 0.78x |
| zig-perceus-pool | 38.8 | 514.9M | 1.4 | 1.1 | 0.000 | 0.000 | 0.31x | 0.79x |
| zig-incremental-pool | 38.8 | 515.3M | 1.4 | 1.1 | 0.000 | 0.000 | 0.31x | 0.79x |
| zig-epoch-pool | 86.6 | 231.0M | 1.6 | 1.3 | 0.172 | 0.172 | 0.68x | 0.94x |
| zig-compact-pool | 38.9 | 513.6M | 1.4 | 1.1 | — | — | 0.31x | 0.78x |
| zig-rc-plain-malloc | 86.0 | 232.6M | 1.3 | 1.1 | 0.000 | 0.000 | 0.68x | 0.76x |
| zig-perceus-plain-malloc | 86.5 | 231.3M | 1.4 | 1.1 | 0.000 | 0.000 | 0.68x | 0.78x |
| zig-incremental-plain-malloc | 87.2 | 229.4M | 1.4 | 1.1 | 0.000 | 0.000 | 0.69x | 0.78x |
| zig-epoch-plain-malloc | 86.7 | 230.6M | 1.6 | 1.3 | 0.175 | 0.175 | 0.69x | 0.94x |
| zig-compact-plain-malloc | 87.3 | 229.1M | 1.4 | 1.1 | — | — | 0.69x | 0.78x |

### short_lived

| config | time ms | Malloc/s | peak RSS MiB | avg RSS MiB | max pause ms | p99 pause ms | time vs Boehm | peak RSS vs Boehm |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| c-perceus | 196.7 | 51.9M | 1.3 | 1.1 | 0.000 | 0.000 | 1.32x | 0.74x |
| c-incremental | 196.0 | 52.2M | 1.3 | 1.1 | 0.000 | 0.000 | 1.31x | 0.74x |
| c-rc | 198.0 | 51.6M | 1.3 | 1.0 | 0.000 | 0.000 | 1.33x | 0.73x |
| c-boehm | 149.2 | 68.5M | 1.8 | 1.7 | 0.030 | 0.030 | 1.00x | 1.00x |
| zig-rc | 208.2 | 49.1M | 1.4 | 1.1 | 0.000 | 0.000 | 1.40x | 0.77x |
| zig-perceus | 213.3 | 47.9M | 1.4 | 1.1 | 0.000 | 0.000 | 1.43x | 0.78x |
| zig-incremental | 204.9 | 49.9M | 1.4 | 1.1 | 0.000 | 0.000 | 1.37x | 0.78x |
| zig-epoch | 212.0 | 48.2M | 1.7 | 1.4 | 0.192 | 0.192 | 1.42x | 0.94x |
| zig-compact | 209.7 | 48.7M | 1.4 | 1.1 | — | — | 1.41x | 0.77x |
| zig-rc-pool | 70.8 | 144.4M | 1.4 | 1.0 | 0.000 | 0.000 | 0.47x | 0.77x |
| zig-perceus-pool | 70.4 | 145.2M | 1.4 | 1.1 | 0.000 | 0.000 | 0.47x | 0.79x |
| zig-incremental-pool | 70.5 | 144.9M | 1.4 | 1.1 | 0.000 | 0.000 | 0.47x | 0.78x |
| zig-epoch-pool | 209.5 | 48.8M | 1.7 | 1.4 | 0.185 | 0.185 | 1.40x | 0.94x |
| zig-compact-pool | 71.2 | 143.5M | 1.4 | 1.1 | — | — | 0.48x | 0.78x |
| zig-rc-plain-malloc | 213.0 | 48.0M | 1.4 | 1.1 | 0.000 | 0.000 | 1.43x | 0.77x |
| zig-perceus-plain-malloc | 207.3 | 49.3M | 1.4 | 1.1 | 0.000 | 0.000 | 1.39x | 0.78x |
| zig-incremental-plain-malloc | 209.8 | 48.7M | 1.4 | 1.1 | 0.000 | 0.000 | 1.41x | 0.78x |
| zig-epoch-plain-malloc | 211.2 | 48.4M | 1.7 | 1.4 | 0.199 | 0.199 | 1.42x | 0.94x |
| zig-compact-plain-malloc | 212.6 | 48.1M | 1.4 | 1.1 | — | — | 1.42x | 0.77x |

### cyclic_garbage

| config | time ms | Malloc/s | peak RSS MiB | avg RSS MiB | max pause ms | p99 pause ms | time vs Boehm | peak RSS vs Boehm |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| c-perceus | 56.9 | 70.3M | 1.4 | 1.1 | 0.200 | 0.038 | 0.15x | 0.71x |
| c-incremental | 64.7 | 61.8M | 1.4 | 1.1 | 0.254 | 0.070 | 0.17x | 0.69x |
| c-rc | 12.8 | 311.4M | 124.5 | 66.2 | 0.000 | 0.000 | 0.03x | 61.53x |
| c-boehm | 388.3 | 10.3M | 2.0 | 2.0 | 0.417 | 0.085 | 1.00x | 1.00x |
| zig-rc | 26.9 | 148.5M | 123.7 | 56.6 | 0.000 | 0.000 | 0.07x | 61.12x |
| zig-perceus | 52.3 | 76.5M | 1.5 | 1.2 | 0.100 | 0.038 | 0.13x | 0.75x |
| zig-incremental | 96.9 | 41.3M | 1.5 | 1.2 | 0.135 | 0.082 | 0.25x | 0.72x |
| zig-epoch | 169.6 | 23.6M | 4.5 | 4.3 | 0.180 | 0.037 | 0.44x | 2.23x |
| zig-compact | 32.3 | 124.0M | 1.4 | 1.1 | — | — | 0.08x | 0.68x |
| zig-rc-pool | 27.2 | 147.0M | 123.7 | 55.6 | 0.000 | 0.000 | 0.07x | 61.12x |
| zig-perceus-pool | 53.3 | 75.0M | 1.5 | 1.2 | 0.114 | 0.046 | 0.14x | 0.76x |
| zig-incremental-pool | 97.5 | 41.0M | 1.5 | 1.2 | 0.145 | 0.083 | 0.25x | 0.73x |
| zig-epoch-pool | 176.2 | 22.7M | 4.5 | 4.3 | 0.311 | 0.040 | 0.45x | 2.24x |
| zig-compact-pool | 32.5 | 123.2M | 1.4 | 1.1 | — | — | 0.08x | 0.69x |
| zig-rc-plain-malloc | 51.5 | 77.7M | 184.9 | 81.6 | 0.000 | 0.000 | 0.13x | 91.40x |
| zig-perceus-plain-malloc | 123.6 | 32.4M | 1.6 | 1.3 | 0.366 | 0.074 | 0.32x | 0.77x |
| zig-incremental-plain-malloc | 169.6 | 23.6M | 1.5 | 1.2 | 0.185 | 0.109 | 0.44x | 0.74x |
| zig-epoch-plain-malloc | 185.0 | 21.6M | 4.5 | 5.9 | 0.175 | 0.057 | 0.48x | 2.20x |
| zig-compact-plain-malloc | 101.5 | 39.4M | 1.4 | 1.1 | — | — | 0.26x | 0.69x |

### live_heap_churn

| config | time ms | Malloc/s | peak RSS MiB | avg RSS MiB | max pause ms | p99 pause ms | time vs Boehm | peak RSS vs Boehm |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| c-perceus | 166.2 | 25.3M | 17.8 | 15.9 | 7.189 | 0.148 | 0.11x | 0.45x |
| c-incremental | 170.9 | 24.6M | 30.4 | 24.9 | 11.414 | 0.703 | 0.12x | 0.77x |
| c-rc | 27.2 | 154.2M | 163.8 | 79.2 | 0.000 | 0.000 | 0.02x | 4.17x |
| c-boehm | 1,484 | 2.8M | 39.3 | 38.5 | 20.945 | 17.302 | 1.00x | 1.00x |
| zig-rc | 52.6 | 79.9M | 163.7 | 70.6 | 0.000 | 0.000 | 0.04x | 4.17x |
| zig-perceus | 99.8 | 42.1M | 17.5 | 15.3 | 5.306 | 0.095 | 0.07x | 0.45x |
| zig-incremental | 158.8 | 26.4M | 14.2 | 13.3 | 5.755 | 0.501 | 0.11x | 0.36x |
| zig-epoch | 221.8 | 18.9M | 14.7 | 16.3 | 5.040 | 0.078 | 0.15x | 0.37x |
| zig-compact | 180.1 | 23.3M | 21.2 | 20.2 | — | — | 0.12x | 0.54x |
| zig-rc-pool | 48.8 | 86.1M | 163.7 | 73.4 | 0.000 | 0.000 | 0.03x | 4.17x |
| zig-perceus-pool | 99.3 | 42.3M | 17.5 | 15.7 | 4.937 | 0.100 | 0.07x | 0.45x |
| zig-incremental-pool | 167.1 | 25.1M | 14.2 | 13.2 | 5.693 | 0.501 | 0.11x | 0.36x |
| zig-epoch-pool | 287.7 | 14.6M | 15.2 | 14.0 | 8.515 | 0.264 | 0.19x | 0.39x |
| zig-compact-pool | 212.7 | 19.7M | 20.7 | 20.1 | — | — | 0.14x | 0.53x |
| zig-rc-plain-malloc | 72.0 | 58.4M | 196.5 | 98.9 | 0.000 | 0.000 | 0.05x | 5.00x |
| zig-perceus-plain-malloc | 284.9 | 14.7M | 20.0 | 17.9 | 10.397 | 0.274 | 0.19x | 0.51x |
| zig-incremental-plain-malloc | 384.1 | 10.9M | 16.9 | 16.6 | 6.809 | 0.501 | 0.26x | 0.43x |
| zig-epoch-plain-malloc | 214.0 | 19.6M | 14.8 | 13.5 | 5.269 | 0.077 | 0.14x | 0.38x |
| zig-compact-plain-malloc | 317.4 | 13.2M | 24.3 | 22.8 | — | — | 0.21x | 0.62x |

### big_live_churn

| config | time ms | Malloc/s | peak RSS MiB | avg RSS MiB | max pause ms | p99 pause ms | time vs Boehm | peak RSS vs Boehm |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| c-perceus | 336.2 | 17.8M | 111.7 | 100.1 | 184.0 | 0.613 | 0.16x | 0.24x |
| c-incremental | 331.7 | 18.1M | 115.2 | 98.2 | 179.8 | 0.938 | 0.16x | 0.25x |
| c-rc | 65.5 | 91.7M | 246.8 | 144.4 | 0.000 | 0.000 | 0.03x | 0.53x |
| c-boehm | 2,110 | 2.8M | 465.5 | 373.5 | 325.1 | 325.1 | 1.00x | 1.00x |
| zig-rc | 105.4 | 56.9M | 246.4 | 131.9 | 0.000 | 0.000 | 0.05x | 0.53x |
| zig-perceus | 254.2 | 23.6M | 108.3 | 96.2 | 171.3 | 0.529 | 0.12x | 0.23x |
| zig-incremental | 320.5 | 18.7M | 101.5 | 86.7 | 137.1 | 0.501 | 0.15x | 0.22x |
| zig-epoch | 269.0 | 22.3M | 99.3 | 95.5 | 136.3 | 0.079 | 0.13x | 0.21x |
| zig-compact | 2,062 | 2.9M | 121.1 | 116.8 | — | — | 0.98x | 0.26x |
| zig-rc-pool | 91.7 | 65.5M | 246.4 | 128.8 | 0.000 | 0.000 | 0.04x | 0.53x |
| zig-perceus-pool | 214.0 | 28.0M | 108.3 | 97.6 | 163.5 | 0.391 | 0.10x | 0.23x |
| zig-incremental-pool | 320.3 | 18.7M | 101.0 | 89.5 | 127.7 | 0.501 | 0.15x | 0.22x |
| zig-epoch-pool | 254.9 | 23.5M | 99.6 | 95.6 | 138.0 | 0.078 | 0.12x | 0.21x |
| zig-compact-pool | 2,085 | 2.9M | 121.9 | 118.3 | — | — | 0.99x | 0.26x |
| zig-rc-plain-malloc | 144.1 | 41.6M | 292.4 | 176.0 | 0.000 | 0.000 | 0.07x | 0.63x |
| zig-perceus-plain-malloc | 435.8 | 13.8M | 125.9 | 111.1 | 162.2 | 0.709 | 0.21x | 0.27x |
| zig-incremental-plain-malloc | 635.0 | 9.4M | 120.0 | 106.8 | 132.5 | 0.503 | 0.30x | 0.26x |
| zig-epoch-plain-malloc | 265.8 | 22.6M | 97.5 | 94.4 | 142.7 | 0.079 | 0.13x | 0.21x |
| zig-compact-plain-malloc | 2,371 | 2.5M | 138.0 | 133.2 | — | — | 1.12x | 0.30x |

### huge_live_churn

| config | time ms | Malloc/s | peak RSS MiB | avg RSS MiB | max pause ms | p99 pause ms | time vs Boehm | peak RSS vs Boehm |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| c-perceus | 753.6 | 18.6M | 484.0 | 377.5 | 508.9 | 4.693 | 0.19x | 0.26x |
| c-incremental | 779.7 | 18.0M | 489.7 | 384.6 | 538.4 | 4.732 | 0.19x | 0.26x |
| c-rc | 125.3 | 111.8M | 612.8 | 407.3 | 0.000 | 0.000 | 0.03x | 0.33x |
| c-boehm | 4,008 | 3.5M | 1,861 | 1,384 | 1,303 | 1,303 | 1.00x | 1.00x |
| zig-rc | 212.4 | 65.9M | 613.8 | 361.5 | 0.000 | 0.000 | 0.05x | 0.33x |
| zig-perceus | 632.3 | 22.1M | 473.6 | 388.0 | 477.2 | 2.694 | 0.16x | 0.25x |
| zig-incremental | 1,037 | 13.5M | 469.2 | 362.8 | 456.3 | 0.502 | 0.26x | 0.25x |
| zig-epoch | 445.5 | 31.4M | 470.6 | 423.0 | 420.2 | 0.072 | 0.11x | 0.25x |
| zig-compact | 17,521 | 0.8M | 546.7 | 523.0 | — | — | 4.37x | 0.29x |
| zig-rc-pool | 231.0 | 60.6M | 613.8 | 368.1 | 0.000 | 0.000 | 0.06x | 0.33x |
| zig-perceus-pool | 596.9 | 23.5M | 473.2 | 387.2 | 416.8 | 2.673 | 0.15x | 0.25x |
| zig-incremental-pool | 1,028 | 13.6M | 470.6 | 355.3 | 461.4 | 0.502 | 0.26x | 0.25x |
| zig-epoch-pool | 458.9 | 30.5M | 469.5 | 425.4 | 437.2 | 0.071 | 0.11x | 0.25x |
| zig-compact-pool | 17,293 | 0.8M | 547.6 | 522.2 | — | — | 4.31x | 0.29x |
| zig-rc-plain-malloc | 303.7 | 46.1M | 718.7 | 471.4 | 0.000 | 0.000 | 0.08x | 0.39x |
| zig-perceus-plain-malloc | 1,149 | 12.2M | 548.1 | 425.9 | 472.1 | 4.565 | 0.29x | 0.29x |
| zig-incremental-plain-malloc | 1,661 | 8.4M | 548.4 | 442.8 | 528.4 | 0.509 | 0.41x | 0.29x |
| zig-epoch-plain-malloc | 466.9 | 30.0M | 468.9 | 424.7 | 428.3 | 0.075 | 0.12x | 0.25x |
| zig-compact-plain-malloc | 20,477 | 0.7M | 623.3 | 585.2 | — | — | 5.11x | 0.33x |

### ops.c (ns per operation, median)

| config | rc_pair | field_store | alloc_drop | lru_move | GC pause total ms |
|---|---:|---:|---:|---:|---:|
| c-perceus | 2.80 | 3.69 | 9.29 | 29.04 | 1.2 |
| c-incremental | 2.27 | 3.23 | 9.30 | 28.97 | 1.3 |
| c-rc | 2.30 | 2.44 | 5.65 | 27.38 | 0.0 |
| c-boehm | 1.37 | 2.14 | 55.60 | 26.52 | 482.4 |
| zig-rc | 1.68 | 2.22 | 4.91 | 26.70 | 0.0 |
| zig-perceus | 1.18 | 2.08 | 4.78 | 26.47 | 0.9 |
| zig-incremental | 1.21 | 2.06 | 4.74 | 25.84 | 2.1 |
| zig-epoch | 2.84 | 4.58 | 13.73 | 79.34 | 556.4 |
| zig-compact | 1.18 | 2.05 | 4.90 | 26.51 | 0.0 |
| zig-rc-pool | 1.59 | 2.17 | 4.76 | 26.82 | 0.0 |
| zig-perceus-pool | 1.18 | 2.07 | 4.79 | 25.97 | 0.9 |
| zig-incremental-pool | 1.25 | 2.13 | 4.77 | 25.69 | 2.2 |
| zig-epoch-pool | 3.06 | 4.65 | 13.70 | 71.94 | 529.4 |
| zig-compact-pool | 1.18 | 1.98 | 4.72 | 25.98 | 0.0 |
| zig-rc-plain-malloc | 3.36 | 3.63 | 10.23 | 27.16 | 0.0 |
| zig-perceus-plain-malloc | 2.31 | 2.54 | 10.84 | 26.24 | 1.5 |
| zig-incremental-plain-malloc | 1.95 | 2.43 | 10.36 | 26.23 | 2.7 |
| zig-epoch-plain-malloc | 3.12 | 5.18 | 14.20 | 73.03 | 548.9 |
| zig-compact-plain-malloc | 2.02 | 2.51 | 10.68 | 26.74 | 0.0 |
