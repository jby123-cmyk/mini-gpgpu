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

| Parameter     | Default | Meaning                                                    |
| ------------- | ------- | ---------------------------------------------------------- |
| `DIM`         | 4       | Array rows and columns                                     |
| `StandbyTile` | 0       | 1 adds a second weight tile that loads during a stream     |

Both settings of `StandbyTile` have the same ports.

## Data timing

Activations move right one column per clock cycle, and partial sums move down
one row per clock cycle. The controller staggers the inputs to match. For an
activation row that enters on clock edge `k`:

| Signal                                         | Clock edge          |
| ---------------------------------------------- | ------------------- |
| `a_left_i[r]` is sampled                       | `k + r`             |
| `acc_top_i[c]` is sampled                      | `k + c`             |
| Cell `(r, c)` uses its activation and weight   | `k + r + c`         |
| Cell `(r, c)` adds the partial sum from above  | `k + r + c + 1`     |
| `acc_bottom_o[c]` and its flags are registered | `k + DIM + c`       |

Each cell multiplies in one cycle and adds in the next. Its partial sum arrives
from the row above in the cycle that adds it. In row 0, one register per column
delays `acc_top_i` to meet the product.

The array accepts one activation row per cycle.

## Weight loading

`weight_load_i` writes `weight_row_i` into array row `weight_row_idx_i` on the
rising edge. An index of `DIM` or above selects no row. The rows of a tile may
load in any order inside their windows, one row per cycle.

The controller owns load timing (see
[ADR 0001](../adr/0001-controller-owns-weight-load-timing.md)). In the windows
below, the last activation row of a stream enters on edge `k_last`, and the next
stream starts on edge `k_next`.

### Direct loading (`StandbyTile = 0`)

A load writes the current weight tile. The new weights apply to operands sampled
from the next edge onward. `weight_swap_i` is ignored. Array row `r` loads within
this window:

```text
k_last + (DIM-1) + r  <=  load edge  <=  k_next - 1 + r
```

The smallest gap that keeps the window open is `DIM-1` idle cycles, which is 3
at `DIM=4` and 7 at `DIM=8`. At that gap each row has exactly one legal load
edge, and the rows load in order on consecutive cycles.

The first stream after reset has only the upper bound, `k_next - 1 + r`.

An early load applies the new weights to the end of the previous stream. A late
or missing load applies the old weights to the start of the next stream, or to
all of it.

### Standby tile (`StandbyTile = 1`)

A load writes the standby tile while the current weight tile stays in use. A
one-cycle pulse on `weight_swap_i` copies the standby tile into the current
weight tile. The pulse moves through the array with the activations and reaches
cell `(r, c)` after `r + c` cycles.

The controller asserts `weight_swap_i` one cycle before the new stream starts.
The swap edge `s` can fall anywhere in this window:

```text
k_last  <=  s  <=  k_next - 1
```

At `s = k_last` the next stream follows with zero idle cycles.

A standby row is free once its last column has copied it. For consecutive swaps
at edges `s_prev` and `s`, array row `r` loads within this window:

```text
s_prev + (DIM-1) + r  <=  load edge  <=  s - 1 + r
```

Consecutive swaps with a load between them are at least `DIM` cycles apart. At
that spacing the load port is busy on every cycle. The first tile after reset
has only the upper bound, `s - 1 + r`.

The standby tile keeps its contents after a swap. A swap with a missing load
applies the previous standby tile again. A late load leaves the old weights in
the first columns of that row for the whole stream, and an early load puts the
new weights in the last columns of that row for the whole previous stream.

### Cycles per weight tile

A stream of `M` activation rows occupies this many cycles at full speed:

| `StandbyTile` | Cycles per tile     | `DIM=4`, `M` = 4 / 16 / 64 / 256 | `DIM=8`, `M` = 4 / 16 / 64 / 256 |
| ------------- | ------------------- | -------------------------------- | -------------------------------- |
| 0             | `M + DIM - 1`       | 7 / 19 / 67 / 259                | 11 / 23 / 71 / 263               |
| 1             | `max(M, DIM)`       | 4 / 16 / 64 / 256                | 8 / 16 / 64 / 256                |

`test_pe_array_standby` checks that every result is correct at these counts. It
also starts a stream one cycle earlier wherever the input port has an idle cycle
and checks that results become wrong.

The standby tile adds `16*DIM*DIM` weight bits and `2*(DIM-1)` swap pipeline
bits, which is 262 register bits at `DIM=4` and 1038 at `DIM=8`.

## Status flags

`overflow_bottom_o[c]` and `inexact_bottom_o[c]` cover every addition in column
`c` for one activation row, and appear in the same cycle as its result. The
controller combines them across weight tiles.

## Reset

Synchronous reset clears activations, both weight tiles, pending swaps, partial
sums, and flags. Reset takes priority over a weight load or swap on the same edge.
