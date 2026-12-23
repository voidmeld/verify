# Gate API

`Gate` declares producers and turns their results into one verdict ([execution guide](../execution.md#declarative-gates)).

## Declarative gates

### `Gate.SCHEMA_VERSION`

Source: [src/gate/gate-define.luau](../../src/gate/gate-define.luau).
`SCHEMA_VERSION: number` — `1`, the gate definition schema version.

### `Gate.define`

Source: [src/gate/gate-define.luau](../../src/gate/gate-define.luau).
`define(draft) -> Definition` — normalizes producers, dependencies, policy, and digest; invalid producers, cycles, duplicates, or policy bounds raise.

### `Gate.run`

Source: [src/gate/gate.luau](../../src/gate/gate.luau).
`run(gate, executor, options) -> Outcome` — returns execution records, report, build identity, scope, and acceptance verdict (invalid selection raises; producer failures stay in outcome).

### `Gate.format`

Source: [src/gate/gate-format.luau](../../src/gate/gate-format.luau).
`format(outcome) -> string` — renders gate verdict and producer results.

### `Gate.explain`

Source: [src/gate/gate-format.luau](../../src/gate/gate-format.luau).
`explain(outcome, id) -> string?` — explains a producer or case outcome (`nil` for unknown ID).

### `Gate.list`

Source: [src/gate/gate-format.luau](../../src/gate/gate-format.luau).
`list(gate) -> string` — lists producers with kinds, tiers, and dependencies.

### `Gate.rerun`

Source: [src/gate/gate.luau](../../src/gate/gate.luau).
`rerun(outcome) -> Selection?` — returns selection for non-passing work, or `nil` when none failed.

### `Gate.testCases`

Source: [src/gate/gate.luau](../../src/gate/gate.luau).
`testCases(outcome) -> Report` — returns the execution report with test-producer summary rows removed (keeping individual case results).
