# Mini GPGPU

A minimal GPGPU with a systolic array that accelerates matrix multiplication.

## Language

**Weight tile**:
The `DIM x DIM` block of the weight matrix that the array holds and applies at one time.
_Avoid_: Weight set, kernel

**Standby tile**:
The next weight tile, held in the array while the current weight tile is still in use.
_Avoid_: Shadow weights, double buffer

**Activation row**:
The `DIM` activation values, one per array row, that together produce one output value in every array column.
_Avoid_: Vector, input vector

**Stream**:
The consecutive activation rows multiplied by the same weight tile.
_Avoid_: Batch, run

**Partial sum**:
The FP32 running total that moves down an array column and gains one product per array row.
_Avoid_: Accumulator value, psum
