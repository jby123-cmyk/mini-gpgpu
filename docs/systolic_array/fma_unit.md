# FMA unit microarchitecture

## Overview

`fma_unit` multiplies two BF16 operands and adds the product to an FP32
accumulator. The BF16 multiplier and FP32 accumulator adder are combinational
datapath blocks. Registers after each block form a two-stage pipeline.

Each operand arrives at the stage that uses it. For an operation that samples
`a_i` and `b_i` on clock edge `k`:

| Signal                          | Clock edge |
| ------------------------------- | ---------- |
| `a_i` and `b_i` are sampled     | `k`        |
| `acc_i` is sampled              | `k + 1`    |
| Result and flags are registered | `k + 1`    |

The unit accepts a new operation on every rising edge.

## Datapath

### BF16 multiply

Each BF16 operand is split into a sign bit, an 8-bit biased exponent, and a
7-bit fraction. For finite normal operands, the multiplier restores the hidden
leading one, multiplies the resulting 8-bit significands, and XORs the signs.
The exponent calculation is `exp_a + exp_b - 127`. The product significand is
normalized to have its leading one at bit 15; the exponent increments when
the unnormalized product has bit 15 set.

The multiplier sends the accumulator stage an intermediate tuple containing
the product sign, a 9-bit exponent, and a 16-bit normalized significand. This
retains more product precision than a rounded BF16 result.

### FP32 accumulation

The accumulator stage converts the FP32 accumulator and intermediate product
to fixed-point magnitudes with three low rounding bits. It compares exponents,
selects the larger magnitude, and right-shifts the smaller magnitude to align
the binary points. Bits discarded during alignment are folded into a sticky
bit.

Both aligned magnitudes are converted to signed 30-bit values and added. The
sign of the sum selects its absolute magnitude. A leading-one detector finds
the magnitude's most significant set bit, and the result is shifted to the
normalization position while the exponent is adjusted by the same shift.

The normalized significand is rounded to FP32 using round-to-nearest, ties to
even. The guard, round, and sticky bits determine the increment. A rounding
carry renormalizes the significand and increments the exponent. The final
result is assembled from the sign, adjusted exponent, and 23-bit fraction.

## Pipeline and control

At each rising edge, the unit captures the combinational BF16 product tuple
into the intermediate registers.

`acc_i` feeds the adder directly, together with the registered product tuple.
On the next rising edge, the unit captures the adder result and its `overflow`
and `inexact` flags into the output registers. Consecutive operations produce
consecutive results.

In a chain of units, `acc_o` of one unit drives `acc_i` of the next. The next
unit samples its `a_i` and `b_i` one cycle after the previous unit.

Synchronous reset clears the pipeline state, result, and flags. After reset is
deasserted, the pipeline advances on every rising edge.

## Special values and exceptions

### BF16 multiplier handling

- Exponent-zero operands, including BF16 subnormals and signed zeros, are
  treated as signed zero.
- NaN inputs produce a canonical positive quiet NaN marker for the next stage.
- Infinity multiplied by zero produces the canonical NaN marker.
- Other infinite products retain the XOR sign and use an infinity encoding.
- Finite products that underflow the BF16 exponent range are flushed to zero.
- Finite products that exceed the BF16 exponent range are represented with an
  out-of-range exponent for the accumulator stage to classify as overflow.

### FP32 accumulator handling

- FP32 NaNs and product NaN markers produce canonical positive quiet NaN.
- Opposite-signed accumulator and product infinities produce canonical NaN.
- A single infinity, or same-signed infinities, pass through with their sign.
- FP32 accumulator subnormals are treated as signed zero.
- Two zero inputs produce negative zero only when both signs are negative.
- Adding a zero product to a finite accumulator preserves the accumulator.
- A finite result with exponent below the normal FP32 range is flushed to
  signed zero and sets `inexact`.
- A finite result with exponent at or above 255 becomes signed infinity and
  sets both `overflow` and `inexact`.
- For finite normal results, `inexact` indicates discarded nonzero rounding
  bits. NaN results and infinities propagated from the inputs leave both
  status flags clear.
- `inexact` covers rounding, overflow, and underflow in the FP32 adder. Values
  flushed to zero before the addition leave it clear. These are BF16 subnormal
  operands, products below the normal exponent range, and FP32 accumulator
  subnormals.

The output flags are registered with the result and update every cycle after
reset is deasserted.
