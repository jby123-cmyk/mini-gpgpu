# mini-gpgpu

WIP minimal GPGPU with a systolic array tensor accelerator.

## Simulation setup

The project uses **Verilator** to compile and run SystemVerilog testbenches.
Test stimulus, reference calculations, and assertions live in the testbench
files under `tb/`.

On macOS, install Verilator and LZ4 with Homebrew:

```bash
brew install verilator lz4
```

Surfer is optional and is used to open waveform files:

```bash
brew install surfer
```

The Makefile asks Homebrew for the LZ4 include and library paths. On Apple
Silicon, make sure `/opt/homebrew/bin` is on `PATH` so it finds the native
Homebrew installation.

## Directory layout

```text
rtl/
  design.f                 RTL file list, with paths relative to the repo root
  counter.sv               Counter example RTL
  sys_array/fma_unit.sv    BF16 multiplier, FP32 adder, and FMA RTL
  sys_array/pe_array.sv    Weight-stationary systolic array of FMA units
tb/
  report.svh               Shared per-test reporting tasks
  fma_test/
    fp_ref.svh             Shared floating point reference helpers
    test_add_fp32.sv       Adder testbench
    test_mul_bf16.sv       Multiplier testbench
    test_fma_unit.sv       FMA testbench
    test_counter.sv        Counter testbench
  pe_array_test/
    array_ref.svh          Shared operand helpers for the array testbenches
    test_pe_array.sv       Systolic array testbench
    test_pe_array_standby.sv  Direct loading and standby tile comparison
build/
  sim-<TB>/                Verilator outputs, waveform, and test report
Makefile                   Build, run, waveform, and cleanup targets
```

`rtl/design.f` lists the RTL modules compiled for every test. Add RTL sources
there using paths relative to the repository root. The shared testbench include
files are resolved from the repository root as well.

## Running tests

Run `make` or `make sim` from the repository root. By default, it builds and
runs `test_add_fp32` from `tb/fma_test/test_add_fp32.sv`.

Select a testbench by setting `TB` to its module and filename stem. `TB_DIR`
selects the directory below `tb/` and defaults to `fma_test`:

```bash
make TB=test_mul_bf16 sim
make TB=test_fma_unit sim
make TB=test_counter TB_DIR=fma_test sim
make TB=test_pe_array TB_DIR=pe_array_test sim
make TB=test_pe_array_standby TB_DIR=pe_array_test sim
```

The source file must be `tb/$(TB_DIR)/$(TB).sv`, and its top module must be
named `$(TB)`. Every run compiles into its own `build/sim-$(TB)/` directory,
runs the resulting `Vsim`, and writes a waveform and test report there.

## Reports and waveforms

Each testbench writes `build/sim-$(TB)/report.txt`. The report lists failed
cases and ends with a passed/total summary; it omits individual passing cases.
The simulator runs all scheduled cases before returning an error if any case
failed, so the report contains the full result.

Each bench writes `dump.fst` in its run directory. Open a waveform directly:

```bash
surfer build/sim-test_fma_unit/dump.fst
```

Or use the Make target, which rebuilds and reruns the selected test before
opening its waveform:

```bash
make TB=test_fma_unit view
```

## Cleanup

`make clean` removes the selected testbench’s run directory. By default this is
`build/sim-test_add_fp32/`; select another test with `TB`:

```bash
make clean TB=test_fma_unit
```

Remove all generated build output with:

```bash
make clean-all
```
