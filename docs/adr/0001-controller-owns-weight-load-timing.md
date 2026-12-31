# The controller owns weight load timing

`pe_array` loads weights on the cycle the controller requests, and the controller schedules each load around the activation rows still moving through the array. The controller already staggers activations and top partial sums, so it holds the timing knowledge that a safe load requires. This keeps `pe_array` a plain datapath, and simulation-only assertions in the controller will check the schedule.

## Considered Options

- **Interlock inside `pe_array`**: protects results from a faulty controller. It requires `valid` signals through the array interface and duplicates timing state that the controller holds.

## Consequences

- An early load mixes two weight tiles in the same result, and `pe_array` raises no error.
- Controller integration tests must cover a missing load before the first stream and a missing load between streams. The second case silently reuses the previous weight tile.
- With a standby tile, the controller also owns swap timing. Controller integration tests must cover missing, early, and late swaps.
