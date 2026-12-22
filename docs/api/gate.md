# Gate API

`Gate` declares producers and turns their results into one verdict.

## Declarative gates

A gate accounts for its declared producers and returns an acceptance verdict.
The [execution guide](../execution.md#declarative-gates) describes the procedure.

### `Gate.SCHEMA_VERSION`

Source: [src/gate/gate-define.luau](../../src/gate/gate-define.luau).

`SCHEMA_VERSION: number`

Returns: `1`, the gate definition schema version.

Failures: Reading the version never raises.

```luau
assert(Gate.SCHEMA_VERSION == 1)
```

### `Gate.define`

Source: [src/gate/gate-define.luau](../../src/gate/gate-define.luau).

`define(draft: Draft) -> Definition`

Returns: A normalized gate with ordered producers, validated dependencies, policy and digest.

Failures: Invalid producers, cycles, duplicate IDs and invalid policy bounds raise.

```luau
local gate = Gate.define { id = "checks", producers = { { id = "unit", kind = "command", argv = { "lute", "run", "check.luau" } } } }
```

### `Gate.run`

Source: [src/gate/gate.luau](../../src/gate/gate.luau).

`run(gate: Definition, executor: Executor, options: RunOptions) -> Outcome`

Returns: Execution records, report, build identity, scope and acceptance verdict.

Failures: Invalid selection raises. Producer failures stay in the outcome and affect acceptance.

```luau
local outcome = Gate.run(gate, gateExecutor, gateOptions)
```

### `Gate.format`

Source: [src/gate/gate-format.luau](../../src/gate/gate-format.luau).

`format(outcome: Outcome) -> string`

Returns: A readable gate verdict and producer results.

Failures: It expects a valid outcome.

```luau
print(Gate.format(outcome))
```

### `Gate.explain`

Source: [src/gate/gate-format.luau](../../src/gate/gate-format.luau).

`explain(outcome: Outcome, id: string) -> string?`

Returns: The producer or case explanation, or nil for an unknown ID.

Failures: It expects a valid outcome.

```luau
local explanation = Gate.explain(outcome, "unit")
```

### `Gate.list`

Source: [src/gate/gate-format.luau](../../src/gate/gate-format.luau).

`list(gate: Definition) -> string`

Returns: A readable producer list with kinds, tiers and dependencies.

Failures: It expects a defined gate.

```luau
print(Gate.list(gate))
```

### `Gate.rerun`

Source: [src/gate/gate.luau](../../src/gate/gate.luau).

`rerun(outcome: Outcome) -> Selection?`

Returns: Selection for unsuccessful work, or nil when there is none.

Failures: It expects a valid outcome.

```luau
local selection = Gate.rerun(outcome)
```

### `Gate.testCases`

Source: [src/gate/gate.luau](../../src/gate/gate.luau).

`testCases(outcome: Outcome) -> Report`

Returns: The execution report without test-producer summary rows. Individual case results remain.

Failures: It expects a valid gate outcome. It removes test-producer summary rows from the execution report.

```luau
print(Core.format(Gate.testCases(outcome)))
```
