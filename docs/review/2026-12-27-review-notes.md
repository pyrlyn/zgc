---
title: Review notes (Dec 27)
tags:
  - zgc
  - research
---

# Review notes (Dec 27)

Remarks from a review of `main` at `dcfb780` (the C reference collectors, the shared C includes,
the Zig `incremental` collector and host helpers; `src/epoch.zig` and `build.zig` were left to the
open Spindle experiment). The one bug found, signed overflow in the C microsecond budgets, is
fixed in its own pull request.

## C and Zig read odd environment values differently

[[Usage#Environment variables]] says both the C and the Zig collectors read `ZGC_BUDGET_US`,
`ZGC_TARGET_PAUSE_US` and `ZGC_FREE_BUDGET_US`, and [[zig-port]] lists only the different
defaults. For values that are not plain non-negative numbers they disagree:

| Variable | C reference | Zig port |
|---|---|---|
| `ZGC_BUDGET_US` not a number (`abc`) | `atoll` gives 0: a zero budget | default 500 µs (`host_util.getenv_i64`) |
| `ZGC_BUDGET_US` negative | negative budget, and the `< 0` "not read yet" sentinel makes `incremental/gc.c` call `getenv` again on every step | clamped to 0 (`usToNs`) |
| `ZGC_FREE_BUDGET_US` negative | no limit at all (`process_returns` checks `budget_ns >= 0`), and `getenv` again at every boundary | the default (a quarter of the target pause) |
| `ZGC_TARGET_PAUSE_US` negative | stays negative | clamped to 0 |

A program that switches collectors, or compares the C and Zig builds, can get very different
pacing from the same environment. Suggestion: pick one rule (the Zig one is the safer: invalid
means default, negative means 0), apply it in the C files too, keep the "not read yet" sentinel
separate from the value so a negative input is read once, and document it in [[Usage]].

Done since ([issue 69](https://github.com/pyrlyn/zgc/issues/69)): the table shows the state before that
change, and [[Usage#Environment variables]] the rule both now follow.
