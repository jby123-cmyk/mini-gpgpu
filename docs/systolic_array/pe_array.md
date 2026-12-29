# PE array interface and timing

## Overview

`pe_array` is a `DIM x DIM` weight-stationary systolic array of `fma_unit`
instances. Each cell holds one BF16 weight. Activations move right, and FP32
partial sums move down. One activation row produces one result per column:

```text
acc_bottom[c] = acc_top[c] + sum over r of a_left[r] * weight[r][c]
```

The additions run in order from array row 0 to array row `DIM-1`, and each
addition rounds to FP32.

## Data timing

Each hop, right or down, takes two clock cycles. The controller staggers the
inputs to match. For an activation row that enters on clock edge `k`:

| Signal                                          | Clock edge                   |
| ----------------------------------------------- | ---------------------------- |
| `a_left_i[r]` is sampled                        | `k + 2*r`                    |
| `acc_top_i[c]` is sampled                       | `k + 2*c`                    |
| Cell `(r, c)` uses its weight                   | `k + 2*r + 2*c`              |
| `acc_bottom_o[c]` and its flags are registered  | `k + 2*(DIM-1) + 2*c + 1`    |

The array accepts one activation row per cycle.

## Weight loading

`weight_load_i` writes `weight_row_i` into array row `weight_row_idx_i` on the
rising edge. The new weights apply to operands sampled from the next edge
onward. An index of `DIM` or above selects no row.

The controller owns load timing (see
[ADR 0001](../adr/0001-controller-owns-weight-load-timing.md)). For a stream
whose last activation row enters on edge `k_last`, and a next stream that
starts on edge `k_next`, array row `r` loads within this window:

```text
k_last + 2*(DIM-1) + 2*r  <=  load edge  <=  k_next - 1 + 2*r
```

The smallest gap that keeps the window open is `2*(DIM-1)` idle cycles, which
is 6 at `DIM=4` and 14 at `DIM=8`. At that gap each row has exactly one legal
load edge, and consecutive rows load two cycles apart. A stream of `M`
activation rows then occupies `M + 2*(DIM-1)` cycles.

The first stream after reset has only the upper bound, `k_next - 1 + 2*r`. The
rows of a tile may load in any order inside their windows, one row per cycle.

An early load applies the new weights to the end of the previous stream. A late
or missing load applies the old weights to the start of the next stream, or to
all of it.

## Status flags

`overflow_bottom_o[c]` and `inexact_bottom_o[c]` cover every addition in column
`c` for one activation row, and appear in the same cycle as its result. The
controller combines them across weight tiles.

## Reset

Synchronous reset clears activations, weights, partial sums, and flags. Reset
takes priority over a weight load on the same edge.
