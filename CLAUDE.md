# Workspace instructions

## Project workflow

- Build and run SystemVerilog testbenches with Verilator. Run Make targets from the repository root.
- `TB` selects a testbench by its top module and filename stem. `TB_DIR` selects its directory under `tb/`. Use the defaults defined in the Makefile unless a different test is needed.
- Add RTL sources to `rtl/design.f` using paths relative to the repository root.
- Resolve testbench includes from the repository root. Put reusable reporting and reference helpers in shared include files under `tb/`.

## Build and simulation

```bash
make sim
make TB=<testbench> TB_DIR=<directory> sim
make TB=<testbench> TB_DIR=<directory> view
make clean TB=<testbench>
make clean-all
```

Each simulation builds under `build/sim-$(TB)/`. The testbench writes `report.txt` and `dump.fst` there. Reports list failing cases and show a passed/total summary. A testbench should run all scheduled cases, close its report, then return a failing simulator status if any cases failed.

When adding a testbench, place it under an appropriate `tb/<directory>/` folder and name the top module to match the file stem. Use the shared reporting tasks and emit `dump.fst` so the Makefile's waveform check and `view` target work.

## Reference checks

- Match each reference model to the RTL's documented arithmetic contract, including special encodings, saturation, and underflow behavior where applicable.
- For floating point units, use the rounding mode specified by the design or standard and add exact boundary cases when changing rounding logic.
- Keep references independent enough to catch RTL errors. Investigate mismatches before changing result tolerances.

## Generated files

`build/` contains generated output and is removed by `make clean-all`. Do not commit Verilator artifacts, reports, or waveforms.

## Agent skills

### Issue tracker

Issues and specs live as local markdown files under `.scratch/<feature-slug>/`. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default triage roles, recorded as a `Status:` line in each issue file. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
