# Lessons learned

## Double activation registers in the PE array

Each column boundary in `pe_array` used to hold two activation registers, so activations moved right one column every two cycles. The two registers were there to match the two-cycle partial sum hop down each row. The question came up while deriving when each cell samples its operands. An activation and a partial sum meet correctly in every column as long as the top partial sums are staggered by the same amount as the horizontal hop. The horizontal hop is therefore independent of the vertical one, and one register per column is enough.

Removing the second register saves `16*DIM*DIM` register bits, which is 256 at 4x4 and 1024 at 8x8. It also halves the idle gap between weight tiles from `2*(DIM-1)` to `DIM-1` cycles, because a weight row is free once the last activation has crossed all the columns. At 4x4 with 4 activation rows per tile, direct loading drops from 10 to 7 cycles per tile, and the standby tile drops from 7 to 4. The lesson is to ask what each pipeline register lines up with, and to remove it when the inputs can be staggered to match.

## Partial sum register in the PE pipeline

`fma_unit` used to register the incoming partial sum in `acc_q` while the multiplier worked, then add it in the second cycle. All three operands were sampled on the same edge, and each row had to start two cycles after the row above. The inefficiency showed up when tracing a partial sum from one cell to the next, edge by edge. The adder only needs the partial sum in the second cycle, so holding it for the first cycle adds a cycle of delay to every row.

`acc_i` now feeds the adder directly, and each row starts its multiply one cycle after the row above. The partial sum arrives just as the product is ready. This removes 32 register bits per cell and adds one 32-bit register per column at the top edge, for a net saving of 384 bits at 4x4 and 1792 at 8x8. The status flag pipeline also needs one register per row boundary, down from two, which saves another 24 and 112 bits. Each result leaves the array `DIM-1` cycles sooner. The lesson is to deliver each operand at the pipeline stage that uses it. The effect of both changes on clock speed is still unmeasured, since that needs a synthesis tool.
