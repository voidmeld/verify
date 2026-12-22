# Bdd API

`Bdd` registers cases with `describe` and `it` over a `Core` harness.

## Cases and sessions

### `Bdd.create`

Source: [src/bdd.luau](../../src/bdd.luau).

`create(harness) -> Bdd`

Returns: Registration and assertion verbs over the supplied harness.

Failures: Invalid registration follows the harness contract. `skip` outside a running case or hook raises.

`Bdd.create` provides registration verbs over the same harness and report model.

```luau
local test = Bdd.create(harness)

test.describe("selection", function()
    test.it("starts empty", function(own, context)
        local selection = {}
        own(function()
            table.clear(selection)
        end)
        context:expect(selection):toHaveLength(0)
    end)
end)
```

The surface contains `describe`, `it`, `itSkip`, `beforeEach`, `afterEach`, `expect`, `spy` and `skip`. Case and hook bodies receive `(own, context)`. `own` registers a cleanup function. Use `itSkip(name, reason, body?)` during registration and `skip(reason)` during a case or hook.

`it(name, { run, id?, requires?, tags?, limitations? })` passes the same case metadata as `harness:case`:

- `id` fixes the case identity.
- `requires` names capabilities. A missing capability makes the case `unsupported`.
- `tags` select cases.
- `limitations` appear in the report.

`Bdd.surface({executor, environment, capabilities, ambientSource, now?, selection?})` returns one session-backed surface. It holds the verbs above and these members: `load(source, register)`, `adoptReport`, `sourceReport`, `run`, `setSelection(selection?)`, `reset` and `useHarness`. `selection` and `setSelection` use the selection of the harness and the session. `load` opens the source and registers it. It adopts a registration error as a failed source report. `Bdd.formatResults(report, title?)`, `Bdd.formatFailures` and `Bdd.counts` print a report. A unit case, an engine-integration case and an end-to-end case use this one vocabulary. They differ in the capabilities that they require and the evidence that they attach, not in the runner.

### `Bdd.surface`

Source: [src/bdd.luau](../../src/bdd.luau).

`surface(options: SurfaceOptions) -> Surface`

Returns: A session-backed BDD surface with registration, report adoption, selection, execution and reset.

Failures: Registration errors in `load` become failed source reports. Session reentry and invalid state raise.

```luau
local surface = Bdd.surface { executor = "local", environment = {}, capabilities = {}, ambientSource = "inline" }
surface.it("passes", function() surface.expect(true):toBe(true) end)
local result = surface.run()
```

### `Bdd.counts`

Source: [src/bdd.luau](../../src/bdd.luau).

`counts(report: Report) -> (number, number, number)`

Returns: Passed, failed and skipped counts. The failed count includes unsupported, timed-out and cancelled results.

Failures: It expects a valid report.

```luau
local passed, failed, skipped = Bdd.counts(report)
```

### `Bdd.formatResults`

Source: [src/bdd.luau](../../src/bdd.luau).

`formatResults(report: Report, title: string?) -> string`

Returns: Readable results with an optional title.

Failures: It expects a valid report.

```luau
print(Bdd.formatResults(report, "local cases"))
```

### `Bdd.formatFailures`

Source: [src/bdd.luau](../../src/bdd.luau).

`formatFailures(report: Report, title: string?) -> string`

Returns: Formatted failure details.

Failures: It expects a valid report.

```luau
print(Bdd.formatFailures(report))
```
