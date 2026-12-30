# Core API

`Core` runs cases, judges values, and reads, combines, and compares reports on any host.

## Cases and sessions

### `Core.createHarness`

Source: [src/core/harness.luau](../../src/core/harness.luau).
`createHarness({ now, source?, prefixIds?, attachments? }) -> Harness`

Creates an isolated case registry (no global registry). Requires monotonic `now`; `source` binds source identity (`prefixIds` defaults true when `source` is set). Registration errors raise; execution failures stay in the report. `harness:run` does not set process exit codes; callers judge the report (see [repository gate](../running.md#repository-gate)).

```luau
local harness = Core.createHarness { now = clock }
harness:suite("inventory", function()
    harness:case("counts slots", function(ctx) ctx:expect({ 1, 2, 3 }):toHaveLength(3) end)
end)
local report = harness:run { executor = "local", environment = { revision = "working-tree" } }
```

### Registration and execution

| Method | Purpose |
| --- | --- |
| `harness:suite(name, register)` | Group cases registered by callback. |
| `harness:case(name, run \| options)` | Register a case (`run`, `id?`, `requires?`, `tags?`, `limitations?`, `timeoutSeconds?`, `cleanupTimeoutSeconds?`). |
| `harness:skip(name, reason, run?)` | Register a deliberate skip with reason. |
| `harness:beforeEach(run)` / `afterEach(run)` | Register per-case setup/teardown for the current suite. |
| `harness:run(options)` | Run selected cases and return a report. |

Run options require `executor` and accept `environment`, `capabilities`, `selection`, `invoke`, `bind`, `cancelled`, and `attachments`. Selection supports IDs, suite prefixes, sources, tags, capabilities, predicate, `nameContains`, and `shard = { index, count }` (`1 <= index <= count`); all specified fields must match. Missing required capabilities yield `unsupported`. The optional invoker owns interruption; see [execution](../execution.md).

### Case context

`context.id` is the registered case ID.

| Method | Purpose |
| --- | --- |
| `context:expect(value)` | Create an assertion. |
| `context:step(name, run \| { run, actor? })` | Record a named step and optional actor. |
| `context:artifact(name, reference, mediaType?)` | Attach an evidence reference (does not save/authenticate bytes). |
| `context:attach(name, mediaType, text)` | Attach inline UTF-8 text stored by the host. |
| `context:defer(cleanup)` / `context:own(resource)` | Register LIFO cleanup (`Core.Resource<T>`: function or `dispose`/`destroy` table). |
| `context:skip(reason)` | Stop case with a deliberate skip. |
| `context:perform(actor, operation, input)` | Execute a typed action or query. |
| `context:await(actor, query, input, predicate, pollSeconds)` | Poll a read-only query within the case deadline. |
| `context:checkpoint(actor, name)` / `context:judge(actor, checkpoint, criterion)` | Capture evidence and require explicit review. |
| `context:measure(actor, name, input, limits)` | Check performance against explicit limits. |
| `context:remainingSeconds()` | Read remaining body or cleanup budget. |

See [one case model](../experience.md#one-case-model) for host binding, deadlines, and evidence. Cleanup runs once, newest first; setup, body, teardown, and cleanup failures stay independent. `Artifact` and `Judgment` fields are read-only and frozen in checkpoints.

#### Inline attachments

`context:attach(name, mediaType, text)` records non-empty valid UTF-8 text (no binary) under a unique relative path `name` (no leading `/`, `\`, control chars, empty, `.`, or `..` segments). Host materializes it into an artifact with `reference`, `mediaType`, `size`, and `sha256` (data only, never proof of pass). Limits fail closed (run options override harness options):

| Limit | Default | Option |
| --- | --- | --- |
| Bytes per attachment | 1048576 | `maxBytes` |
| Attachments per case | 16 | `maxCount` |
| Bytes per report | 4194304 | `maxTotalBytes` |

`Lute.attachments.materialize(report, { directory, sink?, limits?, supported?, host? }) -> report, issues` re-checks limits and writes `<directory>/attachments/<case id>/<name>` (or invokes `sink(caseId, name, text, { mediaType, sha256, size }) -> reference, reason`). `Lute.platform.run` turns issues into a failed `verify:attachments` case. `Evidence.validate` re-hashes stored attachments.

### `Core.createSession`

Source: [src/core/session.luau](../../src/core/session.luau).
`createSession(options) -> Session`

Owns one harness per source for load-time registration. Requires `executor` and `environment`; accepts `capabilities`, `now`, `bind`, `cancelled`, `prefixCaseIds`, `selection`, and `surface`. Methods (call with `:`): `open(source)`/`close()`, `harness()`/`current()`, `active()`, `adoptReport(source, report)`, `sourceReport(id, source, status, detail)`, `setSelection(selection?)`, `run()`, `reset()`. Reentry/reset during `run()` and invalid transitions raise. See [Lute workers](../execution.md#lute-workers).

### `Core.createSurfaceSession`

Source: [src/core/session.luau](../../src/core/session.luau).
`createSurfaceSession(options) -> Session`

Like `Core.createSession`, but requires a `surface` factory and preserves its return type (`Core.SessionProvidedOptions<YourSurface>`). Missing factory or invalid transitions raise.

### `Core.runCase`

Source: [src/core/harness.luau](../../src/core/harness.luau).
`runCase(spec: NamedCase, host: CaseHost) -> Report`

Runs one case against `host` and returns a standard report. Invalid registration raises; case/cleanup failures stay in the report.

### `Core.runCases`

Source: [src/core/harness.luau](../../src/core/harness.luau).
`runCases(cases: { NamedCase }, options: RunOptions, now: () -> number, ids: { string }?) -> Report`

Runs all cases (or exact `ids`) with selection metadata. Empty collections/selections, duplicate/unknown IDs, and `options.selection` raise.

### `Core.syntheticReport`

Source: [src/core/harness.luau](../../src/core/harness.luau).
`syntheticReport(options: SyntheticOptions) -> Report` — one-result report for unreachable/refused work (`id`, `name`, `status`, `executor`, `environment`, `message`). Empty names/IDs or missing capability/skip reasons raise.

### `Core.waitUntil`

Source: [src/core/wait.luau](../../src/core/wait.luau).
`waitUntil(spec: Spec, ops: Ops) -> Result`

Returns `{ ok, reason, name, waitedSeconds, polls, observed, detail? }` (`satisfied`, `timeout`, `cancelled`, `refused`, `probe_threw`). Invalid bounds raise; clock/sleep errors propagate.

### `Core.awaitValue`

Source: [src/core/wait.luau](../../src/core/wait.luau).
`awaitValue<T>(predicate: () -> T?, seconds: number, poll: number, ops: Ops, truthy: boolean?) -> T?`

Returns first non-nil value (`false` counts unless `truthy` is true), or `nil` on timeout/cancellation. Invalid bounds and probe errors raise.

### `Core.steps`

Source: [src/core/steps.luau](../../src/core/steps.luau).
`new(options: Options) -> Runner`; `recovery(state: SubjectState) -> Recovery`

Runs dependent steps on one subject without hiding later failures: `runner.step(name, needs?, run) -> boolean`, `runner.passed(name)`, `runner.report()`, `runner.failureSummary()`.
- `collect = false`: errors propagate directly; report stays empty.
- `collect = true`: failures record `failed` and call `options.recover(message, name)` → `"continued"`, `"replaced"` (later rows get `unsafe = "replaced_after:<name>"`), or `"stop"` (later steps skip with `stopped:<name>`). Steps with failed needs skip with `blockedBy = "<need>:<status>"`.
- `report()` returns a copy `{ collect, rows, failed, skipped, passed, stoppedAt?, unsafeSince? }`. `recovery` maps `{ deadlineExceeded, subjectAlive, sameSubject, replaced }`.
- Repeated names raise; raising/unknown `recover` stops with `recover_failed:`/`recover_unknown:` in `recoveryDetail`; errors pass `options.traceback` and clip at 600 chars.

## Assertions and spies

### `Core.expect`

Source: [src/core/matchers.luau](../../src/core/matchers.luau).
`expect(value) -> Expectation` (chain `.never` to negate; failed matchers raise). Exact signatures in [matchers.luau](../../src/core/matchers.luau).

| Matchers | Compare |
| --- | --- |
| `toBe`, `toEqual` | Equality and deep equality. |
| `toBeNil`, `toBeOk` | Nil and non-nil (`false` is non-nil). |
| `toBeTruthy`, `toBeFalsy`, `toBeTrueWith(detail)` | Truthiness or exact `true` with detail. |
| `toBeCloseTo`, `toBeNear`, `toBeFloat32` | Numeric tolerance or float32 representation. |
| `toBeLessThan`, `toBeGreaterThan`, `toBeLessThanOrEqual`, `toBeGreaterThanOrEqual` | Numeric ordering. |
| `toContain`, `toContainExactly`, `toHaveLength` | Containment and length. |
| `toThrow(contains?)`, `toThrowMatching(pattern)` | Thrown error (plain text or Luau pattern). |

### `Core.spy`

Source: [src/core/spy.luau](../../src/core/spy.luau).
`spy(implementation?) -> Spy`

Records calls to `fn` and optionally delegates. Members: `calls`, `called()`, `callCount()`, `lastArgs()`, `lastReturn()`, `reset()`, `returnValue(value)`, `implementation(fn)`. Errors propagate after recording.

### `Core.float32`

Source: [src/core/matchers.luau](../../src/core/matchers.luau).
`float32(value: number) -> number` — rounds through a 4-byte float buffer; invalid types raise.

## Reports, plans and evidence

<a id="reports-and-transport"></a><a id="execution-plans"></a><a id="host-observations"></a><a id="evidence-provenance"></a><a id="validate-and-combine"></a><a id="coreschema_version"></a><a id="coredecode"></a><a id="coremissingcaseids"></a><a id="coremerge"></a><a id="corecompose"></a><a id="coreformat"></a><a id="move-reports-between-hosts"></a><a id="coreframe"></a><a id="coreextract"></a><a id="corereassemble"></a><a id="corereceipt"></a><a id="coresegment"></a><a id="corereassemblesegments"></a><a id="coreexecute"></a><a id="coreoperation"></a><a id="corebindoperation"></a><a id="coreobservationparity"></a><a id="coreprogress"></a><a id="coreperformance"></a><a id="coreshape"></a><a id="corescenarioresult"></a><a id="corecapturestream"></a><a id="corememorysink"></a>

[Core reports and execution](core-reports.md) owns [reports and transport](core-reports.md#reports-and-transport), [execution plans](core-reports.md#execution-plans), [host observations](core-reports.md#host-observations) and [evidence provenance](core-reports.md#evidence-provenance).
