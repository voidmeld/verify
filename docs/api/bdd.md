# Bdd API

`Bdd` registers cases with `describe` and `it` over a `Core` harness.

## Cases and sessions

### `Bdd.create`

Source: [src/bdd.luau](../../src/bdd.luau).
`create(harness) -> Bdd` — exposes `describe`, `it`, `itSkip`, `beforeEach`, `afterEach`, `expect`, `spy`, and `skip` over the harness. Case/hook bodies receive `(own, context)` (`own` registers cleanup). `it(name, { run, id?, requires?, tags?, limitations? })` accepts the same metadata as `harness:case`. Calling `skip` outside a running case/hook raises.

### `Bdd.surface`

Source: [src/bdd.luau](../../src/bdd.luau).
`surface({ executor, environment, capabilities, ambientSource, now?, selection? }) -> Surface` — session-backed BDD surface adding `load(source, register)`, `adoptReport`, `sourceReport`, `run`, `setSelection`, `reset`, and `useHarness`. Registration errors in `load` become failed source reports; reentry or invalid state raises.

### `Bdd.counts`

Source: [src/bdd.luau](../../src/bdd.luau).
`counts(report) -> (number, number, number)` — returns `(passed, failed, skipped)` where `failed` includes `unsupported`, `timed_out`, and `cancelled`.

### `Bdd.formatResults`

Source: [src/bdd.luau](../../src/bdd.luau).
`formatResults(report, title?) -> string` — renders readable results with an optional title.

### `Bdd.formatFailures`

Source: [src/bdd.luau](../../src/bdd.luau).
`formatFailures(report, title?) -> string` — renders formatted failure details.
